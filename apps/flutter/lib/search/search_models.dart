/// Unified search domain models for M3.4 Track B.
///
/// Security invariant: these models never carry raw remote URLs
/// (`artworkUrl`, `previewUrl`) or local file paths. Artwork travels as an
/// opaque `artworkAsset` resolved by the host and rendered through `Cover`;
/// remote identity stays behind opaque `id` / `providerId` / `pluginId`.
library;

/// Typed failure reasons surfaced by a search or save round-trip.
enum SearchProblem { disconnected, offline, timeout, revoked, noProvider, storage, failed }

/// Result-kind filter applied to a query.
enum SearchKind { all, tracks, albums, artists, playlists, lyrics }

/// The three media universes sharing one library model.
enum SearchUniverse { music, video, books }

/// One search result row, local or remote-transient.
///
/// Remote hits stay transient until saved; `isLocal` distinguishes rows that
/// already live in the library. `artworkAsset` is an opaque host-resolved
/// asset key, never a URL or file path.
final class SearchHitItem {
  const SearchHitItem({
    required this.id,
    required this.providerId,
    required this.pluginId,
    required this.providerName,
    required this.kind,
    required this.title,
    this.subtitle = '',
    this.artists = '',
    this.album = '',
    this.durationMs,
    this.artworkAsset,
    this.explicit = false,
    this.isLocal = false,
  });

  final String id;
  final String providerId;
  final String pluginId;
  final String providerName;
  final SearchKind kind;
  final String title;
  final String subtitle;
  final String artists;
  final String album;
  final int? durationMs;
  final String? artworkAsset;
  final bool explicit;
  final bool isLocal;

  /// Stable key for widget identity and save-state tracking.
  ///
  /// Local hits carry empty `pluginId`/`providerId` from the host bridge and
  /// are uniquely keyed by their opaque library `id`; remote hits use
  /// `(pluginId, providerId)`.
  String get hitKey => isLocal && id.isNotEmpty ? 'local/$id' : '$pluginId/$providerId';
}

/// A lyrics provider match for the query, with provider attribution.
final class SearchLyricMatch {
  const SearchLyricMatch({
    required this.pluginId,
    required this.providerName,
    required this.providerId,
    required this.title,
    this.artists = '',
    this.album = '',
    this.durationMs,
  });

  final String pluginId;
  final String providerName;
  final String providerId;
  final String title;
  final String artists;
  final String album;
  final int? durationMs;
}

/// Result of one unified or local-only search round-trip.
final class SearchResponse {
  const SearchResponse({
    required this.query,
    this.localHits = const [],
    this.remoteHits = const [],
    this.lyricMatches = const [],
    this.failedProviders = const [],
    this.kindGapProviders = const [],
    this.problem,
  });

  final String query;
  final List<SearchHitItem> localHits;
  final List<SearchHitItem> remoteHits;
  final List<SearchLyricMatch> lyricMatches;

  /// Display names of providers that failed while others succeeded.
  final List<String> failedProviders;

  /// Display names of providers that rejected the selected result kind as
  /// unsupported. This is a capability gap, not an outage: it never lands in
  /// [failedProviders], but it is surfaced so an empty kind screen still
  /// explains itself instead of silently showing nothing.
  final List<String> kindGapProviders;

  /// Set when the whole round-trip failed (no partial results).
  final SearchProblem? problem;

  bool get isEmpty => localHits.isEmpty && remoteHits.isEmpty && lyricMatches.isEmpty;
}

/// Result of saving one transient remote hit into the library.
final class SaveSearchHitResult {
  const SaveSearchHitResult({this.savedId, this.problem});

  /// Opaque library identity assigned on success.
  final String? savedId;

  final SearchProblem? problem;
}

/// Optional ordered playback context for a track tapped in search results.
abstract interface class SearchPlaybackContext {
  List<String>? contextForTrack(String trackId);
}

/// Backend contract for unified and local-only search plus hit saving.
///
/// The M3.4 integration commit wires a Pigeon-backed implementation; tests
/// and previews inject fakes. Implementations must honor cancellation via
/// [cancelSearch] and must never expose raw remote URLs or file paths.
abstract interface class SearchBackend {
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  );

  Future<SearchResponse> searchLocal(String query, SearchUniverse universe, SearchKind kind);

  Future<void> cancelSearch();

  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit);
}
