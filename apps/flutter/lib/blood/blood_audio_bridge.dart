import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../artwork/artwork_source.dart';
import '../artwork/artwork_store.dart';

/// Method channel name registered by `MainFlutterWindow.swift` (macOS) and
/// `BloodAudioBridge.kt` (Android).
const String bloodAudioMethodChannelName = 'org.vehicoule/blood_audio';

/// Event channel name registered by `MainFlutterWindow.swift` (macOS) and
/// `BloodAudioBridge.kt` (Android).
const String bloodAudioEventChannelName = 'org.vehicoule/blood_audio_events';

/// Default bound on how long [BloodAudioBridge.play] waits for cached artwork
/// bytes before sending the native play without a cover.
const Duration bloodAudioArtworkLoadTimeout = Duration(milliseconds: 500);

/// Maximum encoded artwork bytes sent on play. Matches the native input cap
/// (8 MiB) in `BloodAudioBridge.kt` and `MainFlutterWindow.swift`, so an
/// oversized payload is dropped here instead of reaching the platform.
const int bloodAudioMaxArtworkBytes = 8 * 1024 * 1024;

/// Maximum accepted length of an artwork asset reference on play; longer
/// references are ignored without touching the artwork store.
const int bloodAudioMaxArtworkAssetLength = 1024;

final BigInt _bloodAudioMaxU64 = BigInt.parse('18446744073709551615');

void _validateLocalFileId(String value) {
  if (value.isEmpty ||
      (value.length > 1 && value.startsWith('0')) ||
      value.length > 20 ||
      value.codeUnits.any((unit) => unit < 48 || unit > 57) ||
      BigInt.parse(value) > _bloodAudioMaxU64) {
    throw ArgumentError.value(
      value,
      'localFileId',
      'must be a canonical unsigned 64-bit decimal string',
    );
  }
}

/// OS remote transport command emitted by `MPRemoteCommandCenter` or
/// playback completion on the native audio bridge.
enum BloodAudioRemoteAction { play, pause, seek, skipNext, skipPrevious, ended }

/// One remote transport event received from the native audio bridge.
@immutable
final class BloodAudioRemoteCommand {
  const BloodAudioRemoteCommand({required this.action, this.positionMs, this.error});

  final BloodAudioRemoteAction action;
  final int? positionMs;

  /// Optional engine error message attached to the event (e.g. an async
  /// stream-resolve or ExoPlayer failure delivered with `action: pause`).
  final String? error;

  @override
  bool operator ==(Object other) =>
      other is BloodAudioRemoteCommand &&
      other.action == action &&
      other.positionMs == positionMs &&
      other.error == error;

  @override
  int get hashCode => Object.hash(action, positionMs, error);

  @override
  String toString() =>
      'BloodAudioRemoteCommand(action: $action, positionMs: $positionMs, error: $error)';
}

/// Snapshot of the native audio backend reported by `org.vehicoule/blood_audio`.
@immutable
final class BloodAudioStatus {
  const BloodAudioStatus({
    required this.playing,
    required this.sessionActive,
    required this.playbackState,
    required this.playState,
    required this.framesWritten,
    required this.positionMs,
    required this.durationMs,
    required this.gain,
    required this.title,
    required this.artist,
    required this.nowPlayingTitle,
    required this.mode,
    this.engineError,
  });

  factory BloodAudioStatus.fromMap(Map<Object?, Object?> raw) {
    return BloodAudioStatus(
      playing: raw['playing'] as bool? ?? false,
      sessionActive: raw['sessionActive'] as bool? ?? false,
      playbackState: (raw['playbackState'] as num?)?.toInt() ?? 1,
      playState: (raw['playState'] as num?)?.toInt() ?? 1,
      framesWritten: (raw['framesWritten'] as num?)?.toInt() ?? 0,
      positionMs: (raw['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
      gain: (raw['gain'] as num?)?.toDouble() ?? 1.0,
      title: raw['title'] as String? ?? '',
      artist: raw['artist'] as String? ?? '',
      nowPlayingTitle: raw['nowPlayingTitle'] as String? ?? '',
      mode: raw['mode'] as String? ?? 'tone',
      engineError: raw['engineError'] as String?,
    );
  }

  final bool playing;
  final bool sessionActive;
  final int playbackState;
  final int playState;
  final int framesWritten;
  final int positionMs;
  final int durationMs;
  final double gain;
  final String title;
  final String artist;
  final String nowPlayingTitle;
  final String mode;
  final String? engineError;
}

/// Abstract audio output & OS media-session port used by `BloodCoreHost`.
///
/// Injectable so unit and widget tests can verify audio synchronization and OS
/// remote command handling without platform channels.
abstract interface class BloodAudioPort {
  Stream<BloodAudioRemoteCommand> get remoteCommands;

  void startListening();

  /// Starts playback of the current track natively.
  ///
  /// [artworkAsset] carries the track's artwork reference (an opaque `media:`
  /// ID or a bundled asset path). Implementations resolve its cached encoded
  /// bytes and send them as `artworkBytes` on the native play call when
  /// available; an unresolvable reference sends an explicit null so the native
  /// side clears any previous cover instead of leaving a stale one.
  /// Implementations may ignore the reference entirely (see
  /// [NoopBloodAudioBridge]).
  Future<BloodAudioStatus?> play({
    String? title,
    String? artist,
    int? durationMs,
    int? positionMs,
    String? pluginId,
    String? providerId,
    int? providerHandle,
    String? artworkAsset,
  });

  Future<BloodAudioStatus?> pause({int? positionMs});

  Future<int?> seek(int positionMs);

  Future<void> updateTrack({
    required String title,
    required String artist,
    required int durationMs,
    int positionMs = 0,
  });

  Future<BloodAudioStatus?> duck(double gain);

  Future<BloodAudioStatus?> status();

  Future<BloodAudioStatus?> stop();

  Future<void> dispose();
}

/// Optional local-file playback capability, separate from [BloodAudioPort].
///
/// Implementations receive only the canonical local file identity and track
/// metadata; provider identities, paths and URLs never cross this port.
abstract interface class LocalAudioPort {
  Future<BloodAudioStatus?> playLocal({
    required String localFileId,
    required String title,
    required String artist,
    required int durationMs,
    required int positionMs,
    String? artworkAsset,
  });
}

/// Platform-channel [BloodAudioPort] and [LocalAudioPort] wired to
/// `org.vehicoule/blood_audio` and `org.vehicoule/blood_audio_events` in
/// `MainFlutterWindow.swift` (macOS) and `BloodAudioBridge.kt` (Android).
///
/// Degrades cleanly when the native channel is unavailable (e.g. headless test
/// environments).
final class BloodAudioBridge implements BloodAudioPort, LocalAudioPort {
  BloodAudioBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    this.artworkLoadTimeout = bloodAudioArtworkLoadTimeout,
  }) : _methodChannel = methodChannel ?? const MethodChannel(bloodAudioMethodChannelName),
       _eventChannel = eventChannel ?? const EventChannel(bloodAudioEventChannelName);

  /// Shared artwork cache whose encoded bytes supply the opaque `media:` cover
  /// sent on [play].
  ///
  /// `BloodCoreHost` assigns its own store here after construction, so a play
  /// reuses the exact bytes the UI already loaded — no extra host or network
  /// calls. When null, `media:` references resolve to an explicit null
  /// `artworkBytes` (no cover) instead of failing the play.
  ArtworkStore? artworkStore;

  /// Bound on how long [play] waits for cached artwork bytes before sending
  /// the native play without a cover.
  final Duration artworkLoadTimeout;

  /// Queries the Android host (`BloodAudioBridge.kt`) for the app's private
  /// non-backed-up support directory (`Context.noBackupFilesDir`).
  ///
  /// Returns `null` when the channel is unavailable, yields an empty path, or
  /// the result cannot be decoded as a string. Callers must treat `null` as a
  /// hard failure: silently falling back to a guessed or shared directory
  /// would split the checkpoint namespace and orphan existing user data.
  static Future<String?> resolveAndroidSupportDirectory({MethodChannel? channel}) async {
    final target = channel ?? const MethodChannel(bloodAudioMethodChannelName);
    try {
      final path = await target.invokeMethod<String>('supportDir');
      if (path == null || !path.startsWith('/') || path.contains('\u0000')) return null;
      return path;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }
  }

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final StreamController<BloodAudioRemoteCommand> _remoteController =
      StreamController<BloodAudioRemoteCommand>.broadcast();
  StreamSubscription<Object?>? _eventSubscription;
  bool _disposed = false;

  @override
  Stream<BloodAudioRemoteCommand> get remoteCommands => _remoteController.stream;

  @override
  void startListening() {
    if (_disposed || _eventSubscription != null) return;
    try {
      _eventSubscription = _eventChannel.receiveBroadcastStream().listen(
        _handleNativeEvent,
        onError: (Object _) {
          // Ignore channel-unavailable errors so non-macOS hosts remain healthy.
        },
        cancelOnError: false,
      );
    } on MissingPluginException {
      // Platform audio bridge not registered on this platform.
    } on PlatformException {
      // Platform audio bridge failed to attach; degrade gracefully.
    }
  }

  void _handleNativeEvent(Object? raw) {
    if (_disposed || _remoteController.isClosed || raw is! Map) return;
    final actionName = raw['action'];
    if (actionName is! String) return;
    final action = switch (actionName) {
      'play' => BloodAudioRemoteAction.play,
      'pause' => BloodAudioRemoteAction.pause,
      'seek' => BloodAudioRemoteAction.seek,
      'skip_next' => BloodAudioRemoteAction.skipNext,
      'skip_previous' => BloodAudioRemoteAction.skipPrevious,
      'ended' => BloodAudioRemoteAction.ended,
      _ => null,
    };
    if (action == null) return;
    final positionMs = (raw['positionMs'] as num?)?.toInt();
    final error = raw['error'] as String?;
    _remoteController.add(
      BloodAudioRemoteCommand(action: action, positionMs: positionMs, error: error),
    );
  }

  @override
  Future<BloodAudioStatus?> play({
    String? title,
    String? artist,
    int? durationMs,
    int? positionMs,
    String? pluginId,
    String? providerId,
    int? providerHandle,
    String? artworkAsset,
  }) async {
    if (_disposed) return null;
    final artworkBytes = await _resolveArtworkBytes(artworkAsset);
    final map = await _invokeMap('play', <String, Object?>{
      'title': ?title,
      'artist': ?artist,
      'durationMs': ?durationMs,
      'positionMs': ?positionMs,
      'pluginId': ?pluginId,
      'providerId': ?providerId,
      'providerHandle': ?providerHandle,
      if (artworkAsset != null) 'artworkBytes': artworkBytes,
    });
    return map == null ? null : BloodAudioStatus.fromMap(map);
  }

  @override
  Future<BloodAudioStatus?> playLocal({
    required String localFileId,
    required String title,
    required String artist,
    required int durationMs,
    required int positionMs,
    String? artworkAsset,
  }) async {
    if (_disposed) return null;
    _validateLocalFileId(localFileId);
    final artworkBytes = await _resolveArtworkBytes(artworkAsset);
    final map = await _invokeMap('play', <String, Object?>{
      'localFileId': localFileId,
      'title': title,
      'artist': artist,
      'durationMs': durationMs,
      'positionMs': positionMs,
      if (artworkAsset != null) 'artworkBytes': artworkBytes,
    });
    return map == null ? null : BloodAudioStatus.fromMap(map);
  }

  /// Resolves the encoded cover bytes for [asset] from the shared
  /// [artworkStore] cache, so a play reuses bytes the UI already loaded instead
  /// of hitting the host artwork pipeline again.
  ///
  /// Returns null when [asset] is null, is not an opaque `media:` reference,
  /// is longer than [bloodAudioMaxArtworkAssetLength], has no store attached,
  /// or when the load fails, exceeds the configured timeout, or yields empty
  /// or oversized (over [bloodAudioMaxArtworkBytes]) bytes. Failures never
  /// throw: [play] continues without a cover, and the explicit null
  /// `artworkBytes` clears any previous cover natively instead of leaving a
  /// stale one. Bytes are resolved per call for this exact reference and are
  /// never retained across plays.
  Future<Uint8List?> _resolveArtworkBytes(String? asset) async {
    if (asset == null || asset.length > bloodAudioMaxArtworkAssetLength) return null;
    final mediaId = parseMediaArtworkId(asset);
    if (mediaId == null) return null;
    final store = artworkStore;
    if (store == null) return null;
    try {
      final payload = await store.load(mediaId).timeout(artworkLoadTimeout);
      final bytes = payload?.bytes;
      if (bytes == null || bytes.isEmpty || bytes.lengthInBytes > bloodAudioMaxArtworkBytes) {
        return null;
      }
      return bytes;
    } on TimeoutException {
      return null;
    } catch (_) {
      // Artwork is best-effort: a host read failure never blocks playback.
      return null;
    }
  }

  @override
  Future<BloodAudioStatus?> pause({int? positionMs}) async {
    final map = await _invokeMap('pause', <String, Object?>{'positionMs': ?positionMs});
    return map == null ? null : BloodAudioStatus.fromMap(map);
  }

  @override
  Future<int?> seek(int positionMs) async {
    final clamped = positionMs < 0 ? 0 : positionMs;
    final map = await _invokeMap('seek', <String, Object?>{'positionMs': clamped});
    return (map?['positionMs'] as num?)?.toInt();
  }

  @override
  Future<void> updateTrack({
    required String title,
    required String artist,
    required int durationMs,
    int positionMs = 0,
  }) async {
    await _invokeMap('updateTrack', <String, Object?>{
      'title': title,
      'artist': artist,
      'durationMs': durationMs < 0 ? 0 : durationMs,
      'positionMs': positionMs < 0 ? 0 : positionMs,
    });
  }

  @override
  Future<BloodAudioStatus?> duck(double gain) async {
    final clamped = gain.clamp(0.0, 1.0);
    final map = await _invokeMap('duck', <String, Object?>{'gain': clamped});
    return map == null ? null : BloodAudioStatus.fromMap(map);
  }

  @override
  Future<BloodAudioStatus?> status() async {
    final map = await _invokeMap('status');
    return map == null ? null : BloodAudioStatus.fromMap(map);
  }

  @override
  Future<BloodAudioStatus?> stop() async {
    final map = await _invokeMap('stop');
    return map == null ? null : BloodAudioStatus.fromMap(map);
  }

  Future<Map<Object?, Object?>?> _invokeMap(String method, [Map<String, Object?>? args]) async {
    if (_disposed) return null;
    try {
      final result = await _methodChannel.invokeMethod<Object?>(method, args);
      if (result is Map) return result;
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    await _remoteController.close();
  }
}

/// No-op [BloodAudioPort] for headless environments or unit tests that do not
/// require native audio channel interactions.
final class NoopBloodAudioBridge implements BloodAudioPort {
  final StreamController<BloodAudioRemoteCommand> _remoteController =
      StreamController<BloodAudioRemoteCommand>.broadcast();

  @override
  Stream<BloodAudioRemoteCommand> get remoteCommands => _remoteController.stream;

  /// Injects a synthetic OS remote command for tests.
  void emitRemoteCommand(BloodAudioRemoteCommand command) {
    if (!_remoteController.isClosed) _remoteController.add(command);
  }

  @override
  void startListening() {}

  @override
  Future<BloodAudioStatus?> play({
    String? title,
    String? artist,
    int? durationMs,
    int? positionMs,
    String? pluginId,
    String? providerId,
    int? providerHandle,
    String? artworkAsset,
  }) async => null;

  @override
  Future<BloodAudioStatus?> pause({int? positionMs}) async => null;

  @override
  Future<int?> seek(int positionMs) async => positionMs < 0 ? 0 : positionMs;

  @override
  Future<void> updateTrack({
    required String title,
    required String artist,
    required int durationMs,
    int positionMs = 0,
  }) async {}

  @override
  Future<BloodAudioStatus?> duck(double gain) async => null;

  @override
  Future<BloodAudioStatus?> status() async => null;

  @override
  Future<BloodAudioStatus?> stop() async => null;

  @override
  Future<void> dispose() => _remoteController.close();
}
