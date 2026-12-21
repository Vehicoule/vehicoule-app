import '../playback.g.dart';
import 'artwork_source.dart';

/// [ArtworkByteSource] backed by the Pigeon [ArtworkApi] host bridge.
class PigeonArtworkSource implements ArtworkByteSource {
  const PigeonArtworkSource(this._api);

  final ArtworkApi _api;

  @override
  Future<ArtworkPayload?> loadMediaArtwork(String mediaId) async {
    final result = await _api.artworkBytes(mediaId);
    if (result == null || result.bytes.isEmpty) return null;
    return ArtworkPayload(
      bytes: result.bytes,
      accentR: result.accentR,
      accentG: result.accentG,
      accentB: result.accentB,
      accentIsFallback: result.accentIsFallback,
    );
  }
}
