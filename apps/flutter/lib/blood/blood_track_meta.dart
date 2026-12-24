import 'package:flutter/foundation.dart' show immutable;

/// Canonical track metadata held by the playback host.
///
/// Security invariant: carries only opaque identifiers (`id`, `albumId`,
/// `artistId`, `artworkAsset`, `pluginId`, `providerId`) — never raw URLs or
/// local filesystem paths.
@immutable
final class BloodTrackMeta {
  const BloodTrackMeta({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.albumId,
    required this.artistId,
    required this.durationMs,
    this.discNumber = 1,
    this.trackNumber = 1,
    this.artworkAsset,
    this.explicit = false,
    this.pluginId,
    this.providerId,
  });

  /// Canonical unsigned 64-bit decimal string matching Blood Core recording IDs.
  final String id;
  final String title;
  final String artist;
  final String album;
  final String albumId;
  final String artistId;
  final int durationMs;
  final int discNumber;
  final int trackNumber;
  final String? artworkAsset;
  final bool explicit;
  final String? pluginId;
  final String? providerId;
}
