import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../playback.g.dart';
import 'local_audio_import.dart';

/// Method channel registered by the Android and macOS folder adapters.
const String bloodLocalFoldersMethodChannelName = 'org.vehicoule/blood_local_folders';

/// Event channel carrying staged files and scan progress/terminal events.
const String bloodLocalFoldersEventChannelName = 'org.vehicoule/blood_local_folder_events';

/// Singular aliases kept for callers that use the adapter name as the prefix.
const String bloodLocalFolderMethodChannelName = bloodLocalFoldersMethodChannelName;
const String bloodLocalFolderEventChannelName = bloodLocalFoldersEventChannelName;

/// Folder scans use the same per-file bound as single local-audio picks.
const int bloodLocalFolderMaxPickBytes = bloodLocalAudioMaxPickBytes;

/// Low-level injectable seam under [BloodLocalFolderPicker].
abstract interface class BloodLocalFolderChannelDriver {
  Future<Object?> invoke(String method, Map<String, Object?> arguments);

  Stream<Object?> get events;
}

/// Short alias for the channel driver seam.
typedef BloodLocalFolderDriver = BloodLocalFolderChannelDriver;

/// Production driver over Flutter method and event channels.
final class MethodChannelBloodLocalFolderDriver implements BloodLocalFolderChannelDriver {
  MethodChannelBloodLocalFolderDriver({MethodChannel? methodChannel, EventChannel? eventChannel})
    : _methodChannel = methodChannel ?? const MethodChannel(bloodLocalFoldersMethodChannelName),
      _eventChannel = eventChannel ?? const EventChannel(bloodLocalFoldersEventChannelName);

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  @override
  Future<Object?> invoke(String method, Map<String, Object?> arguments) =>
      _methodChannel.invokeMethod<Object?>(method, arguments);

  @override
  Stream<Object?> get events => _eventChannel.receiveBroadcastStream();
}

/// A native error or a locally detected malformed channel value.
final class BloodLocalFolderException implements Exception {
  const BloodLocalFolderException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() => message == null
      ? 'BloodLocalFolderException($code)'
      : 'BloodLocalFolderException($code: $message)';
}

/// Validated reply shared by pick/scan/cancel/stop calls. Fields that do not
/// apply to a particular method are null.
final class BloodLocalFolderReply {
  const BloodLocalFolderReply({
    required this.folderId,
    required this.state,
    this.scanId,
    this.title,
  });

  final String folderId;
  final String? scanId;
  final String state;
  final String? title;
}

typedef BloodLocalFolderPickReply = BloodLocalFolderReply;
typedef BloodLocalFolderScanReply = BloodLocalFolderReply;

/// One native grant row returned by `listFolders`.
final class BloodLocalFolderGrant {
  const BloodLocalFolderGrant({required this.folderId, required this.grantValid});

  final String folderId;
  final bool grantValid;
}

typedef BloodLocalFolderRow = BloodLocalFolderGrant;

/// One validated native folder event.
///
/// `kind` is `fileStaged`, `scanProgress`, or `scanComplete`. Counter values
/// remain canonical decimal strings, just as they are on the channel. A
/// fileStaged event carries a [PickedLocalAudio] whose file has already been
/// checked as a direct, non-symlink regular file in the incoming directory.
final class BloodLocalFolderEvent {
  const BloodLocalFolderEvent({
    required this.kind,
    required this.folderId,
    required this.scanId,
    this.staged,
    this.state,
    this.seen,
    this.imported,
    this.skipped,
    this.bytes,
  });

  final String kind;
  final String folderId;
  final String scanId;
  final PickedLocalAudio? staged;
  final String? state;
  final String? seen;
  final String? imported;
  final String? skipped;
  final String? bytes;

  String get event => kind;
  String get action => kind;
  String get type => kind;
  PickedLocalAudio? get file => staged;
}

/// Typed, defensively validating adapter for the native local-folder
/// channels. Native grant material never enters this API: any `uri`, `path`,
/// `url`, or `bookmark` key at any nesting depth invalidates the value.
final class BloodLocalFolderPicker {
  BloodLocalFolderPicker({
    String? supportDirectory,
    BloodLocalFolderChannelDriver? driver,
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _supportDirectory = supportDirectory,
       _incomingDirectory = supportDirectory == null
           ? null
           : '$supportDirectory/offline-v1/incoming',
       _driver =
           driver ??
           MethodChannelBloodLocalFolderDriver(
             methodChannel: methodChannel,
             eventChannel: eventChannel,
           ) {
    if (supportDirectory != null && supportDirectory.isEmpty) {
      throw ArgumentError.value(supportDirectory, 'supportDirectory', 'must not be empty');
    }
  }

  String? _supportDirectory;
  String? _incomingDirectory;
  final BloodLocalFolderChannelDriver _driver;

  /// Supplies the host support directory to an injected adapter that was
  /// constructed with only a fake driver. A different non-null directory is
  /// rejected rather than silently mixing staging roots.
  void attachSupportDirectory(String supportDirectory) {
    if (supportDirectory.isEmpty) {
      throw ArgumentError.value(supportDirectory, 'supportDirectory', 'must not be empty');
    }
    final existing = _supportDirectory;
    if (existing != null && existing != supportDirectory) {
      throw StateError('folder picker is bound to a different support directory');
    }
    _supportDirectory = supportDirectory;
    _incomingDirectory = '$supportDirectory/offline-v1/incoming';
  }

  StreamController<BloodLocalFolderEvent>? _eventController;
  StreamSubscription<Object?>? _eventSubscription;
  Future<void> _eventChain = Future<void>.value();
  bool _disposed = false;

  static final RegExp _canonicalU64 = RegExp(r'^(0|[1-9][0-9]*)$');
  static final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _partName = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.part$',
  );
  static final BigInt _maxU64 = BigInt.parse('18446744073709551615');
  static final BigInt _maxInt = BigInt.parse('9223372036854775807');
  static const Set<String> _forbiddenKeys = <String>{'uri', 'path', 'url', 'bookmark'};

  /// Directory in which native stages folder candidates, when supplied.
  String? get incomingDirectory => _incomingDirectory;

  /// Validated events. Malformed events are logged and skipped, rather than
  /// being thrown into a host event pump. Listening starts lazily.
  Stream<BloodLocalFolderEvent> get events {
    if (_disposed) return const Stream<BloodLocalFolderEvent>.empty();
    final controller = _eventController ??= StreamController<BloodLocalFolderEvent>.broadcast(
      sync: true,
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
        if (!_disposed && error is! MissingPluginException) {
          debugPrint('[BloodLocalFolders] event stream error: $error');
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
    // Decode and file-check in arrival order. In particular, a terminal event
    // cannot overtake the fileStaged event immediately before it.
    _eventChain = _eventChain.then((_) async {
      if (_disposed) return;
      try {
        final event = await _decodeEvent(raw);
        final controller = _eventController;
        if (event != null && !_disposed && controller != null && !controller.isClosed) {
          controller.add(event);
        }
      } on BloodLocalFolderException catch (error) {
        debugPrint('[BloodLocalFolders] ignoring invalid event: ${error.message}');
      } catch (error) {
        debugPrint('[BloodLocalFolders] ignoring invalid event: $error');
      }
    });
  }

  /// Cancels event listening and releases the adapter. Method calls after
  /// disposal fail with code `disposed`.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stopEventListening();
    try {
      await _eventChain;
    } catch (_) {
      // The chain handles its own validation errors; teardown is best-effort.
    }
    final controller = _eventController;
    _eventController = null;
    if (controller != null && !controller.isClosed) await controller.close();
  }

  Future<BloodLocalFolderReply?> pickFolder({required String folderId}) async {
    _validateU64Arg(folderId, 'folderId');
    final raw = await _invoke('pickFolder', <String, Object?>{'folderId': folderId});
    if (raw == null) return null;
    return _decodeReply(
      raw,
      'pickFolder',
      states: const <String>{'granted', 'regranted'},
      includeTitle: true,
    );
  }

  Future<BloodLocalFolderReply> scanFolder(String folderId, String scanId) async {
    _validateU64Arg(folderId, 'folderId');
    _validateU64Arg(scanId, 'scanId');
    final raw = await _invoke('scanFolder', <String, Object?>{
      'folderId': folderId,
      'scanId': scanId,
    });
    final reply = _decodeReply(
      raw,
      'scanFolder',
      states: const <String>{'started', 'scanning', 'revoked'},
      includeScanId: true,
    );
    if (reply.folderId != folderId || reply.scanId != scanId) {
      _invalid('scanFolder reply identity does not match the request');
    }
    return reply;
  }

  Future<BloodLocalFolderReply> cancelScan(String folderId, String scanId) async {
    _validateU64Arg(folderId, 'folderId');
    _validateU64Arg(scanId, 'scanId');
    final raw = await _invoke('cancelScan', <String, Object?>{
      'folderId': folderId,
      'scanId': scanId,
    });
    final reply = _decodeReply(
      raw,
      'cancelScan',
      states: const <String>{'cancelled'},
      includeScanId: true,
    );
    if (reply.folderId != folderId || reply.scanId != scanId) {
      _invalid('cancelScan reply identity does not match the request');
    }
    return reply;
  }

  Future<BloodLocalFolderReply> stopFolder(String folderId) async {
    _validateU64Arg(folderId, 'folderId');
    final raw = await _invoke('stopFolder', <String, Object?>{'folderId': folderId});
    final reply = _decodeReply(raw, 'stopFolder', states: const <String>{'stopped'});
    if (reply.folderId != folderId) {
      _invalid('stopFolder reply identity does not match the request');
    }
    return reply;
  }

  Future<List<BloodLocalFolderGrant>> listFolders() async {
    final raw = await _invoke('listFolders', <String, Object?>{});
    _rejectForbiddenKeys(raw, 'listFolders reply');
    final map = _expectMap(raw, 'listFolders reply');
    final rows = map['folders'];
    if (rows is! List) {
      throw const BloodLocalFolderException(
        'invalid_reply',
        'listFolders reply carries no folders list',
      );
    }
    final result = <BloodLocalFolderGrant>[];
    for (var i = 0; i < rows.length; i++) {
      final path = 'listFolders.folders[$i]';
      final row = _expectMap(rows[i], path);
      final grantValid = row['grantValid'];
      if (grantValid is! bool) {
        throw BloodLocalFolderException('invalid_reply', '$path.grantValid is not a bool');
      }
      result.add(
        BloodLocalFolderGrant(
          folderId: _expectU64(row['folderId'], '$path.folderId'),
          grantValid: grantValid,
        ),
      );
    }
    return List<BloodLocalFolderGrant>.unmodifiable(result);
  }

  Future<Object?> _invoke(String method, Map<String, Object?> arguments) async {
    if (_disposed) {
      throw const BloodLocalFolderException('disposed', 'client is disposed');
    }
    try {
      return await _driver.invoke(method, arguments);
    } on MissingPluginException {
      throw BloodLocalFolderException(
        'channel_unavailable',
        'no native adapter registered for $bloodLocalFoldersMethodChannelName',
      );
    } on PlatformException catch (error) {
      throw BloodLocalFolderException(error.code, error.message);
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

  static Never _invalid(String message) {
    throw BloodLocalFolderException('invalid_reply', message);
  }

  static Map<String, Object?> _expectMap(Object? value, String path) {
    if (value is! Map) _invalid('$path is not a map: ${value.runtimeType}');
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) _invalid('$path contains a non-string key');
      result[key] = entry.value;
    }
    return result;
  }

  static void _rejectForbiddenKeys(Object? value, String path) {
    if (value is Map) {
      for (final entry in value.entries) {
        final key = entry.key;
        if (key is! String) _invalid('$path contains a non-string key');
        if (_forbiddenKeys.contains(key)) {
          _invalid('$path contains forbidden key "$key"');
        }
        _rejectForbiddenKeys(entry.value, path);
      }
    } else if (value is List) {
      for (final item in value) {
        _rejectForbiddenKeys(item, path);
      }
    }
  }

  static String _expectU64(Object? value, String path) {
    if (value is! String || !_isCanonicalU64(value)) {
      _invalid('$path is not a canonical u64 decimal string: $value');
    }
    return value;
  }

  static int _expectBoundedInt(
    Object? value,
    String path, {
    required int minimum,
    required int maximum,
  }) {
    final text = _expectU64(value, path);
    final parsed = BigInt.parse(text);
    if (parsed > _maxInt || parsed < BigInt.from(minimum) || parsed > BigInt.from(maximum)) {
      _invalid('$path is outside $minimum..$maximum: $text');
    }
    return parsed.toInt();
  }

  static String _expectString(Object? value, String path, {required bool allowEmpty}) {
    if (value is! String || (!allowEmpty && value.isEmpty)) {
      _invalid('$path is not a ${allowEmpty ? 'string' : 'non-empty string'}: $value');
    }
    return value;
  }

  BloodLocalFolderReply _decodeReply(
    Object? raw,
    String method, {
    required Set<String> states,
    bool includeScanId = false,
    bool includeTitle = false,
  }) {
    _rejectForbiddenKeys(raw, '$method reply');
    final map = _expectMap(raw, '$method reply');
    final state = map['state'];
    if (state is! String || !states.contains(state)) {
      _invalid('$method reply has bad state: $state');
    }
    return BloodLocalFolderReply(
      folderId: _expectU64(map['folderId'], '$method reply.folderId'),
      scanId: includeScanId ? _expectU64(map['scanId'], '$method reply.scanId') : null,
      state: state,
      title: includeTitle
          ? _expectString(map['title'], '$method reply.title', allowEmpty: false)
          : null,
    );
  }

  Future<BloodLocalFolderEvent?> _decodeEvent(Object? raw) async {
    if (raw == null) return null;
    _rejectForbiddenKeys(raw, 'event');
    final map = _expectMap(raw, 'event');
    final kind = map['event'];
    if (kind is! String ||
        (kind != 'fileStaged' && kind != 'scanProgress' && kind != 'scanComplete')) {
      _invalid('event has bad discriminator: $kind');
    }
    final folderId = _expectU64(map['folderId'], 'event.folderId');
    final scanId = _expectU64(map['scanId'], 'event.scanId');
    switch (kind) {
      case 'fileStaged':
        return BloodLocalFolderEvent(
          kind: kind,
          folderId: folderId,
          scanId: scanId,
          staged: await _decodeStaged(map),
        );
      case 'scanProgress':
        return BloodLocalFolderEvent(
          kind: kind,
          folderId: folderId,
          scanId: scanId,
          seen: _expectU64(map['seen'], 'event.seen'),
          imported: _expectU64(map['imported'], 'event.imported'),
          skipped: _expectU64(map['skipped'], 'event.skipped'),
          bytes: _expectU64(map['bytes'], 'event.bytes'),
        );
      case 'scanComplete':
        final state = map['state'];
        if (state is! String ||
            (state != 'completed' &&
                state != 'revoked' &&
                state != 'failed' &&
                state != 'cancelled')) {
          _invalid('event has bad terminal state: $state');
        }
        return BloodLocalFolderEvent(
          kind: kind,
          folderId: folderId,
          scanId: scanId,
          state: state,
          seen: _expectU64(map['seen'], 'event.seen'),
          imported: _expectU64(map['imported'], 'event.imported'),
          skipped: _expectU64(map['skipped'], 'event.skipped'),
        );
    }
    return null;
  }

  Future<PickedLocalAudio> _decodeStaged(Map<String, Object?> map) async {
    final incoming = _incomingDirectory;
    if (incoming == null || _supportDirectory == null) {
      _invalid('fileStaged requires a supportDirectory');
    }
    final fileName = _expectString(map['fileName'], 'event.fileName', allowEmpty: false);
    if (!_partName.hasMatch(fileName)) _invalid('invalid fileName: $fileName');
    final title = _expectString(map['title'], 'event.title', allowEmpty: false);
    final artist = _expectString(map['artist'], 'event.artist', allowEmpty: true);
    final album = _expectString(map['album'], 'event.album', allowEmpty: true);
    final durationMs = _expectBoundedInt(
      map['durationMs'],
      'event.durationMs',
      minimum: 1,
      maximum: 9223372036854775807,
    );
    final size = _expectBoundedInt(
      map['size'],
      'event.size',
      minimum: 1,
      maximum: bloodLocalFolderMaxPickBytes,
    );
    final sha256 = _expectString(map['sha256'], 'event.sha256', allowEmpty: false);
    if (!_sha256Hex.hasMatch(sha256)) _invalid('invalid sha256: $sha256');

    // The strict UUID.part shape excludes separators and traversal. Check the
    // parent as well so a caller cannot substitute a crafted File path.
    final file = File('$incoming/$fileName');
    if (file.absolute.parent.path != Directory(incoming).absolute.path) {
      _invalid('staged file is outside the incoming directory');
    }
    final FileSystemEntityType type;
    try {
      type = await FileSystemEntity.type(
        file.path,
        followLinks: false,
      ).timeout(const Duration(seconds: 10));
    } on TimeoutException {
      _invalid('staged file type check timed out');
    } on FileSystemException catch (error) {
      _invalid('staged file type check failed: ${error.message}');
    }
    if (type != FileSystemEntityType.file) {
      _invalid('staged file is not a regular file: $fileName ($type)');
    }
    final int length;
    try {
      length = await file.length().timeout(const Duration(seconds: 10));
    } on TimeoutException {
      _invalid('staged file length check timed out');
    } on FileSystemException catch (error) {
      _invalid('staged file length check failed: ${error.message}');
    }
    if (length != size) {
      _invalid('staged file length $length does not match declared size $size');
    }
    return PickedLocalAudio(
      file: file,
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      size: size,
      sha256: sha256,
    );
  }
}

/// Inherited scope for the future Blood-mode folder UI. The callbacks return
/// the same [FolderResult] values as the legacy Pigeon API.
class LocalFolderImportScope extends InheritedWidget {
  const LocalFolderImportScope({
    super.key,
    required this.pickFolder,
    required this.rescanFolder,
    required this.stopFolder,
    required super.child,
  });

  final Future<FolderResult> Function() pickFolder;
  final Future<FolderResult> Function(String folderId) rescanFolder;
  final Future<FolderResult> Function(String folderId) stopFolder;

  static LocalFolderImportScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LocalFolderImportScope>();

  @override
  bool updateShouldNotify(LocalFolderImportScope oldWidget) =>
      pickFolder != oldWidget.pickFolder ||
      rescanFolder != oldWidget.rescanFolder ||
      stopFolder != oldWidget.stopFolder;
}
