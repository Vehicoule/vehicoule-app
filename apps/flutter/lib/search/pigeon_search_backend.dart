import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import 'search_history.dart';
import 'search_models.dart';

/// Pigeon-backed [SearchBackend] bridging Flutter search to the host [SearchApi].
///
/// Security invariant: only opaque identities (`id`, `pluginId`, `providerId`,
/// `artworkAsset`) cross the channel — never raw URLs or file paths.
final class PigeonSearchBackend implements SearchBackend {
  PigeonSearchBackend(this._api);

  final SearchApi _api;

  @override
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  ) async {
    final result = await _api.searchUnified(
      query,
      _toHostUniverse(universe),
      _toHostKind(kind),
      includeLyrics,
    );
    return _fromHostResults(result);
  }

  @override
  Future<SearchResponse> searchLocal(String query, SearchUniverse universe, SearchKind kind) async {
    final result = await _api.searchLocal(query, _toHostUniverse(universe), _toHostKind(kind));
    return _fromHostResults(result);
  }

  @override
  Future<void> cancelSearch() async {
    await _api.cancelSearch();
  }

  @override
  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit) async {
    final result = await _api.saveSearchHit(hit.pluginId, hit.providerId);
    return SaveSearchHitResult(savedId: result.savedId, problem: _fromHostProblem(result.problem));
  }

  static HostSearchUniverse _toHostUniverse(SearchUniverse u) => switch (u) {
    SearchUniverse.music => HostSearchUniverse.music,
    SearchUniverse.video => HostSearchUniverse.video,
    SearchUniverse.books => HostSearchUniverse.books,
  };

  static HostSearchKind _toHostKind(SearchKind k) => switch (k) {
    SearchKind.all => HostSearchKind.all,
    SearchKind.tracks => HostSearchKind.tracks,
    SearchKind.albums => HostSearchKind.albums,
    SearchKind.artists => HostSearchKind.artists,
    SearchKind.playlists => HostSearchKind.playlists,
    SearchKind.lyrics => HostSearchKind.lyrics,
  };

  static SearchKind _fromHostKind(HostSearchKind k) => switch (k) {
    HostSearchKind.all => SearchKind.all,
    HostSearchKind.tracks => SearchKind.tracks,
    HostSearchKind.albums => SearchKind.albums,
    HostSearchKind.artists => SearchKind.artists,
    HostSearchKind.playlists => SearchKind.playlists,
    HostSearchKind.lyrics => SearchKind.lyrics,
  };

  static SearchProblem? _fromHostProblem(HostSearchProblem? p) => switch (p) {
    null => null,
    HostSearchProblem.disconnected => SearchProblem.disconnected,
    HostSearchProblem.offline => SearchProblem.offline,
    HostSearchProblem.timeout => SearchProblem.timeout,
    HostSearchProblem.revoked => SearchProblem.revoked,
    HostSearchProblem.noProvider => SearchProblem.noProvider,
    HostSearchProblem.storage => SearchProblem.storage,
    HostSearchProblem.failed => SearchProblem.failed,
  };

  static SearchResponse _fromHostResults(HostSearchResults r) => SearchResponse(
    query: r.query,
    localHits: [for (final h in r.localHits) _fromHostHit(h)],
    remoteHits: [for (final h in r.remoteHits) _fromHostHit(h)],
    lyricMatches: [
      for (final m in r.lyricMatches)
        SearchLyricMatch(
          pluginId: m.pluginId,
          providerName: m.providerName,
          providerId: m.providerId,
          title: m.title,
          artists: m.artists,
          album: m.album ?? '',
          durationMs: m.durationMs,
        ),
    ],
    failedProviders: r.failedProviders,
    problem: _fromHostProblem(r.problem),
  );

  static SearchHitItem _fromHostHit(HostSearchHit h) => SearchHitItem(
    id: h.id,
    providerId: h.providerId,
    pluginId: h.pluginId,
    providerName: h.providerName,
    kind: _fromHostKind(h.kind),
    title: h.title,
    subtitle: h.subtitle ?? '',
    artists: h.artists,
    album: h.album ?? '',
    durationMs: h.durationMs,
    artworkAsset: h.artworkAsset,
    explicit: h.explicit,
    isLocal: h.isLocal,
  );
}

/// Exposes the host [SearchBackend] to descendants and notifies subscribers
/// if the host engine reconnects with a fresh backend instance.
class SearchScope extends InheritedWidget {
  const SearchScope({
    super.key,
    required this.backend,
    this.history,
    required super.child,
  });

  final SearchBackend backend;
  final SearchHistoryStore? history;

  static SearchBackend? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SearchScope>()?.backend;

  static SearchBackend? readMaybe(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SearchScope>()?.backend;

  static SearchHistoryStore? readHistoryMaybe(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SearchScope>()?.history;

  @override
  bool updateShouldNotify(SearchScope oldWidget) =>
      oldWidget.backend != backend || oldWidget.history != history;
}
