import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../playback.g.dart';

/// Method channel name registered by the host (macOS and Android) for
/// user-picked local audio imports.
const String bloodLocalAudioMethodChannelName = 'org.vehicoule/blood_local_audio';

/// Maximum accepted size of one picked audio file: 256 MiB.
const int bloodLocalAudioMaxPickBytes = 256 * 1024 * 1024;

/// One user-picked local audio file staged by the host under
/// `offline-v1/incoming` inside the app support directory.
///
/// The caller takes ownership of [file] and is responsible for deleting it
/// once the import completes or is abandoned; the picker never deletes
/// staged files. [sha256] is the host-declared digest of the file content;
/// callers that persist the import should re-verify it against [file]
/// before publication, exactly like the offline store verifies downloads.
@immutable
final class PickedLocalAudio {
  const PickedLocalAudio({
    required this.file,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.size,
    required this.sha256,
  });

  /// The staged regular file under `supportDirectory/offline-v1/incoming`.
  final File file;

  final String title;
  final String artist;
  final String album;

  /// Declared duration in milliseconds; always positive.
  final int durationMs;

  /// Declared size in bytes; matches the on-disk length of [file].
  final int size;

  /// Declared SHA-256 of the file content as 64 lowercase hex characters.
  final String sha256;
}

/// Typed adapter over the `org.vehicoule/blood_local_audio` method channel.
///
/// The host shows the platform document picker, copies the user's selection
/// into `supportDirectory/offline-v1/incoming/<uuid>.part`, and replies with
/// a metadata map. [pick] validates that reply defensively before handing
/// out a [PickedLocalAudio]:
///
/// - a null reply means the user cancelled and yields null;
/// - a [PlatformException] from the host (`invalid_audio`, `failed`)
///   propagates unchanged, as does [MissingPluginException] when no host
///   registered the channel;
/// - any other reply must be a map with `fileName` (a UUID plus the literal
///   `.part` suffix, hex in either case), `title` (non-empty string),
///   `artist` and `album` (strings, possibly empty), `durationMs` (positive
///   int), `size` (int in `1..256 MiB`) and `sha256` (64 lowercase hex
///   characters); anything else throws `PlatformException(code:
///   'invalid_audio')`;
/// - the staged file must resolve to a regular file directly inside
///   `supportDirectory/offline-v1/incoming` — the strict `fileName` shape
///   excludes path separators and `..` so no traversal is possible — must
///   not be a symlink, and its on-disk length must equal the declared
///   `size`; violations also throw `PlatformException(code:
///   'invalid_audio')`.
///
/// The picker performs no deletion and no digest computation; ownership of
/// the staged file passes to the caller.
final class LocalAudioPicker {
  LocalAudioPicker({required String supportDirectory, MethodChannel? channel})
    : _incomingDirectory = '$supportDirectory/offline-v1/incoming',
      _channel = channel ?? const MethodChannel(bloodLocalAudioMethodChannelName) {
    if (supportDirectory.isEmpty) {
      throw ArgumentError.value(supportDirectory, 'supportDirectory', 'must not be empty');
    }
  }

  final String _incomingDirectory;
  final MethodChannel _channel;

  /// Directory the host stages picked files into, exposed for diagnostics
  /// and tests.
  String get incomingDirectory => _incomingDirectory;

  static final _fileNamePattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.part$',
  );
  static final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

  /// Shows the platform picker through the host and returns the validated
  /// pick, or null when the user cancelled.
  ///
  /// Throws [PlatformException] with code `invalid_audio` when the host
  /// reply or the staged file fails validation; host-thrown
  /// [PlatformException]s (`invalid_audio`, `failed`) propagate unchanged.
  Future<PickedLocalAudio?> pick() async {
    final raw = await _channel.invokeMethod<Object?>('pickAudio');
    if (raw == null) return null;
    if (raw is! Map) {
      throw PlatformException(
        code: 'invalid_audio',
        message: 'pickAudio reply is not a map: ${raw.runtimeType}',
      );
    }
    final fileName = raw['fileName'];
    if (fileName is! String || !_fileNamePattern.hasMatch(fileName)) {
      throw PlatformException(code: 'invalid_audio', message: 'invalid fileName: $fileName');
    }
    final title = raw['title'];
    if (title is! String || title.isEmpty) {
      throw PlatformException(code: 'invalid_audio', message: 'invalid title: $title');
    }
    final artist = raw['artist'];
    if (artist is! String) {
      throw PlatformException(code: 'invalid_audio', message: 'invalid artist: $artist');
    }
    final album = raw['album'];
    if (album is! String) {
      throw PlatformException(code: 'invalid_audio', message: 'invalid album: $album');
    }
    final durationMs = raw['durationMs'];
    if (durationMs is! int || durationMs <= 0) {
      throw PlatformException(code: 'invalid_audio', message: 'invalid durationMs: $durationMs');
    }
    final size = raw['size'];
    if (size is! int || size < 1 || size > bloodLocalAudioMaxPickBytes) {
      throw PlatformException(code: 'invalid_audio', message: 'invalid size: $size');
    }
    final sha256 = raw['sha256'];
    if (sha256 is! String || !_sha256Pattern.hasMatch(sha256)) {
      throw PlatformException(code: 'invalid_audio', message: 'invalid sha256: $sha256');
    }
    // The strict fileName shape cannot contain separators or `..`, so this
    // path is always a direct child of the incoming directory.
    final file = File('$_incomingDirectory/$fileName');
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.file) {
      throw PlatformException(
        code: 'invalid_audio',
        message: 'staged file is not a regular file: $fileName ($type)',
      );
    }
    final length = await file.length();
    if (length != size) {
      throw PlatformException(
        code: 'invalid_audio',
        message: 'staged file length $length does not match declared size $size',
      );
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

/// Exposes an injected user-picked audio import callback to descendants
/// without triggering ancestor rebuilds.
///
/// The local-audio pickers in `lib/music/audio_import.dart` and
/// `lib/music/local_files_flow.dart` call [maybeOf] before falling back to
/// the default Pigeon `AudioImportApi`: when a scope is present its
/// callback is invoked exactly once and the default channel is never
/// touched. Pass a stable callback instance (a field or tear-off, not an
/// inline closure rebuilt on every frame) so dependents are not notified
/// needlessly.
///
/// The callback returns the same [AudioImportResult] the default picker
/// produces, so callers keep their existing result handling unchanged.
class LocalAudioImportScope extends InheritedWidget {
  const LocalAudioImportScope({super.key, required this.pickAudio, required super.child});

  /// Runs one user-picked audio import and reports the outcome.
  final Future<AudioImportResult> Function() pickAudio;

  /// The injected pick callback from the nearest enclosing scope, or null
  /// when no scope is present.
  static Future<AudioImportResult> Function()? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LocalAudioImportScope>()?.pickAudio;

  @override
  bool updateShouldNotify(LocalAudioImportScope oldWidget) => pickAudio != oldWidget.pickAudio;
}
