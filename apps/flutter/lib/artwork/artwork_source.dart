import 'dart:typed_data';

/// Prefix marking an artwork reference that resolves through the host artwork
/// pipeline instead of the bundled asset bundle.
///
/// Media IDs are opaque: Rust owns file paths, source URLs and playback
/// tokens, and only the opaque ID crosses into Dart.
const String mediaArtworkPrefix = 'media:';

/// Returns the non-empty media ID after [mediaArtworkPrefix], or null when
/// [ref] is null, does not carry the prefix, or has an empty ID.
String? parseMediaArtworkId(String? ref) {
  if (ref == null || !ref.startsWith(mediaArtworkPrefix)) return null;
  final id = ref.substring(mediaArtworkPrefix.length);
  return id.isEmpty ? null : id;
}

/// Encoded artwork bytes plus the accent color extracted by the host.
///
/// Instances are immutable; [bytes] must not be mutated after construction.
class ArtworkPayload {
  const ArtworkPayload({
    required this.bytes,
    required this.accentR,
    required this.accentG,
    required this.accentB,
    required this.accentIsFallback,
  });

  /// Encoded image bytes (PNG/JPEG) as delivered by the host.
  final Uint8List bytes;

  /// Accent color channels (0-255) extracted by the Rust palette extractor.
  final int accentR;
  final int accentG;
  final int accentB;

  /// Whether the accent color is a fallback rather than extracted from [bytes].
  final bool accentIsFallback;
}

/// Host boundary supplying encoded artwork for opaque media IDs.
///
/// Implementations live on the integration side (Pigeon host API); the artwork
/// engine only depends on this interface, so widget tests can substitute a
/// fake source without any platform channel.
abstract interface class ArtworkByteSource {
  /// Returns the encoded artwork for [mediaId], or null when the host has no
  /// artwork for it. Throws when the host read itself fails.
  Future<ArtworkPayload?> loadMediaArtwork(String mediaId);
}
