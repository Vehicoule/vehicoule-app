import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Method channel name registered by the native download adapters
/// (`BloodDownloads.kt` on Android, `BloodDownloadsBridge` in
/// `MainFlutterWindow.swift` on macOS) for provider downloads.
const String bloodDownloadsMethodChannelName = 'org.vehicoule/blood_downloads';

/// Event channel name carrying native transfer events for provider downloads.
const String bloodDownloadsEventChannelName = 'org.vehicoule/blood_download_events';

/// Upper bound the native adapters apply to `retryAfterMs` (60 s).
const int bloodDownloadMaxRetryAfterMs = 60000;

/// Low-level channel seam under [BloodDownloadClient].
///
/// Production code uses [MethodChannelBloodDownloadDriver]; tests inject a
/// fake driver to control replies and events deterministically without
/// platform channels.
abstract interface class BloodDownloadChannelDriver {
  /// Invokes one method-channel call and returns the raw reply value.
  ///
  /// Implementations throw [PlatformException] for native error replies and
  /// [MissingPluginException] when no native adapter registered the channel.
  Future<Object?> invoke(String method, Map<String, Object?> arguments);

  /// Raw event maps arriving from the native event channel.
  Stream<Object?> get events;
}

/// Production [BloodDownloadChannelDriver] over [MethodChannel] and
/// [EventChannel].
final class MethodChannelBloodDownloadDriver implements BloodDownloadChannelDriver {
  MethodChannelBloodDownloadDriver({MethodChannel? methodChannel, EventChannel? eventChannel})
    : _methodChannel = methodChannel ?? const MethodChannel(bloodDownloadsMethodChannelName),
      _eventChannel = eventChannel ?? const EventChannel(bloodDownloadsEventChannelName);

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  @override
  Future<Object?> invoke(String method, Map<String, Object?> arguments) =>
      _methodChannel.invokeMethod<Object?>(method, arguments);

  @override
  Stream<Object?> get events => _eventChannel.receiveBroadcastStream();
}

/// A failure reported by [BloodDownloadClient]: either a native error reply
/// (carrying the native `code`/`message`) or a local validation failure
/// (`invalid_reply`) / unavailable channel (`channel_unavailable`).
final class BloodDownloadException implements Exception {
  const BloodDownloadException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() =>
      message == null ? 'BloodDownloadException($code)' : 'BloodDownloadException($code: $message)';
}

/// Validated reply of a native download method call.
final class BloodDownloadJobReply {
  const BloodDownloadJobReply({required this.jobId, required this.state, this.bytes});

  /// Canonical u64 decimal job identity.
  final String jobId;

  /// One of `downloading`, `paused`, `published`, `failed`, `revoked`,
  /// `cancelled`, `removed`.
  final String state;

  /// Canonical u64 decimal byte count when the reply carries one.
  final String? bytes;
}

/// One validated row of a native `listDownloads` reply.
final class BloodDownloadRow {
  const BloodDownloadRow({
    required this.jobId,
    required this.sourceId,
    required this.state,
    required this.bytes,
    this.totalBytes,
    this.sha256,
    this.error,
  });

  final String jobId;
  final String sourceId;

  /// One of `downloading`, `paused`, `published`, `failed`, `revoked`.
  final String state;

  /// Canonical u64 decimal byte count.
  final String bytes;

  /// Canonical u64 decimal total byte count when measured.
  final String? totalBytes;

  /// Lowercase 64-hex SHA-256 of a published copy when reported.
  final String? sha256;

  /// Native error token for `failed`/`revoked` rows.
  final String? error;
}

/// One validated native transfer event.
final class BloodDownloadEvent {
  const BloodDownloadEvent({
    required this.jobId,
    required this.attempt,
    required this.action,
    required this.bytes,
    this.totalBytes,
    this.error,
    this.retryAfterMs,
  });

  final String jobId;

  /// Canonical u64 decimal attempt serial the event is fenced on (D34).
  final String attempt;

  /// One of `progress`, `paused`, `resumed`, `complete`, `verified`,
  /// `failed`, `cancelled`.
  final String action;

  /// Canonical u64 decimal byte count.
  final String bytes;

  final String? totalBytes;
  final String? error;

  /// Bounded millisecond retry hint (0..[bloodDownloadMaxRetryAfterMs]).
  final int? retryAfterMs;
}

/// Typed, defensively-validating adapter over the native provider-download
/// channels `org.vehicoule/blood_downloads` (methods) and
/// `org.vehicoule/blood_download_events` (events).
///
/// Security invariant: stream URLs, headers, credentials and filesystem paths
/// are resolved exclusively inside native code. Every reply and event map is
/// validated before use, and any map containing a `url`, `headers`, `path`,
/// `uri` or `credentials` key — at any nesting depth — is rejected with
/// [BloodDownloadException] code `invalid_reply`. All u64 values must be
/// canonical decimal strings; `retryAfterMs` must be a number bounded by
/// [bloodDownloadMaxRetryAfterMs].
///
/// Native error replies surface as [BloodDownloadException] carrying the
/// native code (`invalid_args`, `unsupported_stream`, `resolve_failed`,
/// `quota_exceeded`, `failed`) and message token; a missing native adapter
/// surfaces as code `channel_unavailable` so hosts can degrade cleanly (e.g.
/// headless tests without a native bridge).
final class BloodDownloadClient {
  BloodDownloadClient({BloodDownloadChannelDriver? driver})
    : _driver = driver ?? MethodChannelBloodDownloadDriver();

  final BloodDownloadChannelDriver _driver;

  StreamController<BloodDownloadEvent>? _eventController;
  StreamSubscription<Object?>? _eventSubscription;
  bool _disposed = false;

  static final RegExp _canonicalU64 = RegExp(r'^(0|[1-9][0-9]*)$');
  static final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _errorToken = RegExp(r'^[a-z0-9_]{1,64}$');
  static final BigInt _maxU64 = BigInt.parse('18446744073709551615');

  /// Reply states accepted on method replies.
  static const Set<String> _replyStates = <String>{
    'downloading',
    'paused',
    'published',
    'failed',
    'revoked',
    'cancelled',
    'removed',
  };

  /// Row states accepted on `listDownloads` rows.
  static const Set<String> _rowStates = <String>{
    'downloading',
    'paused',
    'published',
    'failed',
    'revoked',
  };

  /// Event actions accepted on the event channel.
  static const Set<String> _eventActions = <String>{
    'progress',
    'paused',
    'resumed',
    'complete',
    'verified',
    'failed',
    'cancelled',
  };

  /// Keys that must never appear in any reply or event map, at any depth.
  static const Set<String> _forbiddenKeys = <String>{
    'url',
    'headers',
    'path',
    'uri',
    'credentials',
  };

  /// Validated native transfer events. Listening starts lazily on first
  /// subscription and stops cleanly on [dispose]; malformed events are
  /// logged and skipped, never thrown into the stream.
  Stream<BloodDownloadEvent> get events {
    if (_disposed) return const Stream<BloodDownloadEvent>.empty();
    final controller = _eventController ??= StreamController<BloodDownloadEvent>.broadcast(
      onListen: _startEventListening,
      onCancel: _stopEventListening,
    );
    return controller.stream;
  }

  void _startEventListening() {
    if (_disposed || _eventSubscription != null) return;
    _eventSubscription = _driver.events.listen(
      _handleRawEvent,
      onError: (Object error) {
        // A missing native adapter raises MissingPluginException as a stream
        // error; headless environments must not crash the host.
        if (!_disposed && error is! MissingPluginException) {
          debugPrint('[BloodDownloads] event stream error: $error');
        }
      },
    );
  }

  void _stopEventListening() {
    final subscription = _eventSubscription;
    _eventSubscription = null;
    subscription?.cancel();
  }

  void _handleRawEvent(Object? raw) {
    if (_disposed) return;
    BloodDownloadEvent? event;
    try {
      event = _decodeEvent(raw);
    } on BloodDownloadException catch (error) {
      debugPrint('[BloodDownloads] ignoring invalid event: ${error.message}');
      return;
    }
    if (event == null) return;
    final controller = _eventController;
    if (controller != null && !controller.isClosed) controller.add(event);
  }

  /// Cancels the event subscription and releases the client. Subsequent
  /// method calls throw [BloodDownloadException] code `disposed`.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stopEventListening();
    final controller = _eventController;
    _eventController = null;
    if (controller != null && !controller.isClosed) await controller.close();
  }

  /// Starts a native transfer job. [jobId], [attempt] and [sourceId] are
  /// host-minted canonical u64 decimal strings; [providerHandle] is the opaque
  /// native provider-session pointer (non-zero).
  Future<BloodDownloadJobReply> startDownload({
    required String jobId,
    required String attempt,
    required String sourceId,
    required String pluginId,
    required String providerId,
    required int providerHandle,
  }) async {
    _validateU64Arg(jobId, 'jobId');
    _validateU64Arg(attempt, 'attempt');
    _validateU64Arg(sourceId, 'sourceId');
    if (pluginId.isEmpty || providerId.isEmpty) {
      throw ArgumentError('pluginId and providerId must be non-empty');
    }
    if (providerHandle == 0) {
      throw ArgumentError.value(providerHandle, 'providerHandle', 'must be non-zero');
    }
    final raw = await _invoke('startDownload', <String, Object?>{
      'jobId': jobId,
      'attempt': attempt,
      'sourceId': sourceId,
      'pluginId': pluginId,
      'providerId': providerId,
      'providerHandle': providerHandle,
    });
    return _decodeJobReply(raw, 'startDownload');
  }

  /// Pauses the job, keeping the staged partial. Sends only `jobId` and
  /// `attempt` so both native adapters accept the call.
  Future<BloodDownloadJobReply> pauseDownload(String jobId, String attempt) =>
      _jobAttemptCall('pauseDownload', jobId, attempt);

  /// Resumes the job with a fresh attempt serial. Sends only `jobId` and
  /// `attempt`; the native side re-resolves the stream URL itself.
  Future<BloodDownloadJobReply> resumeDownload(String jobId, String attempt) =>
      _jobAttemptCall('resumeDownload', jobId, attempt);

  /// Cancels the job and deletes the staged partial. Idempotent natively.
  Future<BloodDownloadJobReply> cancelDownload(String jobId, String attempt) =>
      _jobAttemptCall('cancelDownload', jobId, attempt);

  Future<BloodDownloadJobReply> _jobAttemptCall(String method, String jobId, String attempt) async {
    _validateU64Arg(jobId, 'jobId');
    _validateU64Arg(attempt, 'attempt');
    final raw = await _invoke(method, <String, Object?>{'jobId': jobId, 'attempt': attempt});
    return _decodeJobReply(raw, method);
  }

  /// Removes the job's staging artifacts and — only when the job is tied to
  /// [sourceId] — the published copy. Idempotent natively.
  Future<BloodDownloadJobReply> removeDownload(String jobId, String sourceId) async {
    _validateU64Arg(jobId, 'jobId');
    _validateU64Arg(sourceId, 'sourceId');
    final raw = await _invoke('removeDownload', <String, Object?>{
      'jobId': jobId,
      'sourceId': sourceId,
    });
    return _decodeJobReply(raw, 'removeDownload');
  }

  /// Cold-start reconciliation snapshot of staging and published copies.
  ///
  /// Throws [BloodDownloadException] code `channel_unavailable` when no
  /// native adapter is registered, so hosts can keep catalog state without
  /// crashing.
  Future<List<BloodDownloadRow>> listDownloads() async {
    final raw = await _invoke('listDownloads', <String, Object?>{});
    _rejectForbiddenKeys(raw, 'listDownloads reply');
    if (raw is! Map) {
      throw BloodDownloadException(
        'invalid_reply',
        'listDownloads reply is not a map: ${raw.runtimeType}',
      );
    }
    final map = raw.cast<String, Object?>();
    final downloads = map['downloads'];
    if (downloads is! List) {
      throw const BloodDownloadException(
        'invalid_reply',
        'listDownloads reply carries no downloads list',
      );
    }
    final rows = <BloodDownloadRow>[];
    for (var i = 0; i < downloads.length; i++) {
      rows.add(_decodeRow(downloads[i], 'listDownloads.downloads[$i]'));
    }
    return List<BloodDownloadRow>.unmodifiable(rows);
  }

  Future<Object?> _invoke(String method, Map<String, Object?> arguments) async {
    if (_disposed) {
      throw const BloodDownloadException('disposed', 'client is disposed');
    }
    try {
      return await _driver.invoke(method, arguments);
    } on MissingPluginException {
      throw BloodDownloadException(
        'channel_unavailable',
        'no native adapter registered for $bloodDownloadsMethodChannelName',
      );
    } on PlatformException catch (error) {
      throw BloodDownloadException(error.code, error.message);
    }
  }

  void _validateU64Arg(String value, String name) {
    if (!_isCanonicalU64(value)) {
      throw ArgumentError.value(value, name, 'must be a canonical u64 decimal string');
    }
  }

  static bool _isCanonicalU64(String value) {
    if (value.isEmpty || value.length > 20 || !_canonicalU64.hasMatch(value)) return false;
    final parsed = BigInt.tryParse(value);
    return parsed != null && parsed <= _maxU64;
  }

  /// Recursively rejects any map carrying a forbidden key (`url`, `headers`,
  /// `path`, `uri`, `credentials`) at any nesting depth.
  static void _rejectForbiddenKeys(Object? value, String path) {
    if (value is Map) {
      for (final key in value.keys) {
        if (key is String && _forbiddenKeys.contains(key)) {
          throw BloodDownloadException('invalid_reply', '$path contains forbidden key "$key"');
        }
        _rejectForbiddenKeys(value[key], path);
      }
    } else if (value is List) {
      for (final item in value) {
        _rejectForbiddenKeys(item, path);
      }
    }
  }

  static String _expectU64(Object? value, String path) {
    if (value is! String || !_isCanonicalU64(value)) {
      throw BloodDownloadException(
        'invalid_reply',
        '$path is not a canonical u64 decimal string: $value',
      );
    }
    return value;
  }

  static String? _expectOptionalU64(Object? value, String path) {
    if (value == null) return null;
    return _expectU64(value, path);
  }

  static String? _expectSha256(Object? value, String path) {
    if (value == null) return null;
    if (value is! String || !_sha256Hex.hasMatch(value)) {
      throw BloodDownloadException('invalid_reply', '$path is not 64 lowercase hex: $value');
    }
    return value;
  }

  static String? _expectErrorToken(Object? value, String path) {
    if (value == null) return null;
    if (value is! String || !_errorToken.hasMatch(value)) {
      throw BloodDownloadException('invalid_reply', '$path is not an error token: $value');
    }
    return value;
  }

  static int? _expectRetryAfterMs(Object? value, String path) {
    if (value == null) return null;
    if (value is! num || value < 0 || value > bloodDownloadMaxRetryAfterMs) {
      throw BloodDownloadException(
        'invalid_reply',
        '$path is not a bounded millisecond number: $value',
      );
    }
    return value.toInt();
  }

  BloodDownloadJobReply _decodeJobReply(Object? raw, String method) {
    _rejectForbiddenKeys(raw, '$method reply');
    if (raw is! Map) {
      throw BloodDownloadException(
        'invalid_reply',
        '$method reply is not a map: ${raw.runtimeType}',
      );
    }
    final map = raw.cast<String, Object?>();
    final jobId = _expectU64(map['jobId'], '$method reply.jobId');
    final state = map['state'];
    if (state is! String || !_replyStates.contains(state)) {
      throw BloodDownloadException('invalid_reply', '$method reply has bad state: $state');
    }
    return BloodDownloadJobReply(
      jobId: jobId,
      state: state,
      bytes: _expectOptionalU64(map['bytes'], '$method reply.bytes'),
    );
  }

  BloodDownloadRow _decodeRow(Object? raw, String path) {
    _rejectForbiddenKeys(raw, path);
    if (raw is! Map) {
      throw BloodDownloadException('invalid_reply', '$path is not a map');
    }
    final map = raw.cast<String, Object?>();
    final state = map['state'];
    if (state is! String || !_rowStates.contains(state)) {
      throw BloodDownloadException('invalid_reply', '$path has bad state: $state');
    }
    return BloodDownloadRow(
      jobId: _expectU64(map['jobId'], '$path.jobId'),
      sourceId: _expectU64(map['sourceId'], '$path.sourceId'),
      state: state,
      bytes: _expectU64(map['bytes'], '$path.bytes'),
      totalBytes: _expectOptionalU64(map['totalBytes'], '$path.totalBytes'),
      sha256: _expectSha256(map['sha256'], '$path.sha256'),
      error: _expectErrorToken(map['error'], '$path.error'),
    );
  }

  BloodDownloadEvent? _decodeEvent(Object? raw) {
    if (raw == null) return null;
    _rejectForbiddenKeys(raw, 'event');
    if (raw is! Map) {
      throw BloodDownloadException('invalid_reply', 'event is not a map: ${raw.runtimeType}');
    }
    final map = raw.cast<String, Object?>();
    final action = map['action'];
    if (action is! String || !_eventActions.contains(action)) {
      throw BloodDownloadException('invalid_reply', 'event has bad action: $action');
    }
    return BloodDownloadEvent(
      jobId: _expectU64(map['jobId'], 'event.jobId'),
      attempt: _expectU64(map['attempt'], 'event.attempt'),
      action: action,
      bytes: _expectU64(map['bytes'], 'event.bytes'),
      totalBytes: _expectOptionalU64(map['totalBytes'], 'event.totalBytes'),
      error: _expectErrorToken(map['error'], 'event.error'),
      retryAfterMs: _expectRetryAfterMs(map['retryAfterMs'], 'event.retryAfterMs'),
    );
  }
}
