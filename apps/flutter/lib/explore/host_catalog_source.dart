import '../playback.g.dart';
import 'explore_model.dart';
import 'explore_repository.dart';
import 'host_catalog_gateway.dart';

/// Opaque remote reference for a browsable catalog collection (album, playlist,
/// or artist) supplied by a remote provider plugin.
typedef HostCollectionRef = ({
  String pluginId,
  String providerId,
  HostCatalogItemKind kind,
  String providerName,
});

/// [ExploreCatalogSource] backed by a remote [HostExploreGateway].
///
/// Shelves fetched from active provider plugins are mapped into the shared
/// [ExploreCatalog] structure with provider attribution preserved on every
/// category, album, artist, and carousel card (docs/PLAN.md §2). Regions
/// collapse to the global region when plugins do not supply region taxonomy.
///
/// The gateway is asynchronous; call [load] before the first [build] to
/// populate the cache. [build] never throws: gateway errors are captured in
/// [lastError] and yield an empty catalog so the existing Retry UX can
/// recover without crashing.
final class HostExploreCatalogSource implements ExploreCatalogSource {
  HostExploreCatalogSource(this._gateway);

  final HostExploreGateway _gateway;

  List<HostCatalogShelf> _shelves = const [];
  final Map<String, ({String pluginId, String providerId})> _trackRefs = {};
  final Map<String, ({String pluginId, String providerId})> _detailTrackRefs = {};
  final Map<String, HostCollectionRef> _collectionRefs = {};

  /// The most recent gateway error, or `null` after a successful [load].
  Object? lastError;

  /// Whether [load] has completed at least once (successfully or not).
  bool get isLoaded => _loaded;
  bool _loaded = false;

  /// Returns the exact `(pluginId, providerId)` for a remote catalog track
  /// produced by [build] or loaded via a remote detail page, or `null` if
  /// [trackId] is not a remote track from this source. Avoids fragile delimiter
  /// splitting when IDs contain `:`.
  ({String pluginId, String providerId})? remoteRefForTrack(String trackId) =>
      _trackRefs[trackId] ?? _detailTrackRefs[trackId];

  /// Returns the exact remote collection reference for an album, playlist, or
  /// artist card produced by [build], or `null` if [id] is not a remote
  /// collection.
  HostCollectionRef? remoteRefForCollection(String id) => _collectionRefs[id];

  /// Registers tracks returned by a remote [HostCatalogDetail] load so tapping
  /// any track inside an album, playlist, or artist detail page resolves its
  /// exact `(pluginId, providerId)` without fragile delimiter splitting.
  void registerDetailTracks(HostCatalogDetail detail) {
    for (final item in detail.tracks) {
      final trackId = '${item.pluginId}:${item.providerId}';
      _detailTrackRefs[trackId] = (pluginId: item.pluginId, providerId: item.providerId);
    }
  }

  /// Fetches home catalog shelves from the gateway and caches them.
  /// Errors are captured in [lastError] rather than thrown.
  Future<void> load() async {
    _detailTrackRefs.clear();
    try {
      _shelves = await _gateway.loadCatalogHome();
      lastError = null;
    } catch (error) {
      _shelves = const [];
      lastError = error;
    }
    _loaded = true;
  }

  /// Fetches detail metadata for a single album, or `null` when unavailable.
  Future<HostCatalogDetail?> loadAlbum(String pluginId, String providerId) =>
      _gateway.loadCatalogAlbum(pluginId, providerId);

  /// Fetches detail metadata for a single artist, or `null` when unavailable.
  Future<HostCatalogDetail?> loadArtist(String pluginId, String providerId) =>
      _gateway.loadCatalogArtist(pluginId, providerId);

  /// Fetches detail metadata for a single playlist, or `null` when unavailable.
  Future<HostCatalogDetail?> loadPlaylist(String pluginId, String providerId) =>
      _gateway.loadCatalogPlaylist(pluginId, providerId);

  @override
  ExploreCatalog build(List<Track> tracks) {
    _trackRefs.clear();
    _collectionRefs.clear();
    if (_shelves.isEmpty) {
      return ExploreCatalog(
        tracks: const [],
        categories: const [],
        primaryGenreByTrackId: const {},
        discoverCarousel: const [],
        newAlbums: const [],
        newSingles: const [],
        topTracks: const {},
        topAlbums: const {},
        regions: const [],
      );
    }

    final categories = <ExploreCategory>[];
    final allTracks = <Track>[];
    final primaryByTrackId = <String, String>{};
    final discoverCards = <ExploreCurrent>[];
    final firstShelfAlbums = <ExploreAlbum>[];
    final collectionAlbums = <ExploreAlbum>[];
    final seenCollectionAlbumIds = <String>{};
    final topTrackEntries = <ExploreChartEntry>[];
    final seenTopTrackIds = <String>{};
    final regions = <ExploreRegion>{};

    for (final (shelfIndex, shelf) in _shelves.indexed) {
      final region = _regionFor(shelf.regionCode);
      regions.add(region);
      final categoryId = 'host-shelf-$shelfIndex';
      final shelfTracks = <Track>[];
      final shelfAlbums = <ExploreAlbum>[];
      final shelfArtists = <ExploreArtist>[];
      final seenArtists = <String>{};

      for (final (itemIndex, item) in shelf.items.indexed) {
        final itemId = '${item.pluginId}:${item.providerId}';
        final artistName = item.subtitle ?? item.providerName;

        if (item.kind == HostCatalogItemKind.track) {
          _trackRefs[itemId] = (pluginId: item.pluginId, providerId: item.providerId);
          final track = Track(
            id: itemId,
            title: item.title,
            artist: artistName,
            liked: false,
            artworkAsset: item.artworkAsset,
          );
          shelfTracks.add(track);
          allTracks.add(track);
          primaryByTrackId[itemId] = categoryId;
          if (seenTopTrackIds.add(itemId)) {
            topTrackEntries.add(
              ExploreChartEntry(
                rank: topTrackEntries.length + 1,
                delta: 0,
                track: track,
                categoryId: categoryId,
              ),
            );
          }

          if (seenArtists.add(artistName)) {
            shelfArtists.add(
              ExploreArtist(
                id: '${item.pluginId}:artist:$artistName',
                name: artistName,
                followed: false,
                tracks: [track],
                artworkAsset: item.artworkAsset,
                providerName: item.providerName,
              ),
            );
          }

          final trackCard = ExploreAlbum(
            id: itemId,
            title: item.title,
            artist: artistName,
            kind: ExploreAlbumKind.album,
            categoryId: categoryId,
            tracks: [track],
            artworkAsset: item.artworkAsset,
            providerName: item.providerName,
          );
          shelfAlbums.add(trackCard);

          if (shelfIndex == 0 && discoverCards.length < 6) {
            discoverCards.add(
              ExploreCurrent.fromAlbum(
                trackCard,
                badge: ExploreBadge.values[itemIndex % ExploreBadge.values.length],
                cardId: 'host-discover-$itemIndex',
                providerName: item.providerName,
              ),
            );
          }
          if (shelfIndex == 0) {
            firstShelfAlbums.add(trackCard);
          }
          continue;
        }

        _collectionRefs[itemId] = (
          pluginId: item.pluginId,
          providerId: item.providerId,
          kind: item.kind,
          providerName: item.providerName,
        );

        if (item.kind == HostCatalogItemKind.artist) {
          if (seenArtists.add(item.title)) {
            shelfArtists.add(
              ExploreArtist(
                id: itemId,
                name: item.title,
                followed: false,
                tracks: const [],
                artworkAsset: item.artworkAsset,
                providerName: item.providerName,
              ),
            );
          }
          if (shelfIndex == 0 && discoverCards.length < 6) {
            final artistCard = ExploreAlbum(
              id: itemId,
              title: item.title,
              artist: artistName,
              kind: ExploreAlbumKind.album,
              categoryId: categoryId,
              tracks: const [],
              artworkAsset: item.artworkAsset,
              providerName: item.providerName,
            );
            discoverCards.add(
              ExploreCurrent.fromAlbum(
                artistCard,
                badge: ExploreBadge.values[itemIndex % ExploreBadge.values.length],
                cardId: 'host-discover-$itemIndex',
                providerName: item.providerName,
              ),
            );
          }
          continue;
        }

        // Album or playlist: keep tracks empty until detail is fetched on open.
        final album = ExploreAlbum(
          id: itemId,
          title: item.title,
          artist: artistName,
          kind: ExploreAlbumKind.album,
          categoryId: categoryId,
          tracks: const [],
          artworkAsset: item.artworkAsset,
          providerName: item.providerName,
        );
        shelfAlbums.add(album);
        if (seenCollectionAlbumIds.add(itemId)) {
          collectionAlbums.add(album);
        }
        if (shelfIndex == 0 && discoverCards.length < 6) {
          discoverCards.add(
            ExploreCurrent.fromAlbum(
              album,
              badge: ExploreBadge.values[itemIndex % ExploreBadge.values.length],
              cardId: 'host-discover-$itemIndex',
              providerName: item.providerName,
            ),
          );
        }
        if (shelfIndex == 0) {
          firstShelfAlbums.add(album);
        }
      }

      if (shelfTracks.isEmpty && shelfAlbums.isEmpty && shelfArtists.isEmpty) continue;

      categories.add(
        ExploreCategory(
          id: categoryId,
          kind: ExploreCategoryKind.genre,
          labelKey: shelf.title,
          title: shelf.title,
          artworkAsset: shelf.items.firstOrNull?.artworkAsset,
          tracks: shelfTracks,
          highlights: [
            for (final album in shelfAlbums.take(5))
              ExploreCurrent.fromAlbum(album, providerName: album.providerName),
          ],
          albums: shelfAlbums,
          artists: shelfArtists,
          relatedCategoryIds: const [],
          providerName: shelf.providerName,
        ),
      );
    }

    final regionList = regions.isEmpty ? [ExploreRegion.world] : regions.toList();
    final newAlbums = collectionAlbums.isNotEmpty ? collectionAlbums : firstShelfAlbums;
    return ExploreCatalog(
      tracks: allTracks,
      categories: categories,
      primaryGenreByTrackId: primaryByTrackId,
      discoverCarousel: discoverCards,
      newAlbums: newAlbums,
      newSingles: const [],
      topTracks: {for (final r in regionList) r: topTrackEntries},
      topAlbums: {for (final r in regionList) r: collectionAlbums},
      regions: regionList,
    );
  }

  /// Maps an optional ISO region code to an [ExploreRegion]. Plugins that do
  /// not supply region taxonomy collapse into the global region.
  static ExploreRegion _regionFor(String? code) {
    if (code == null || code.isEmpty || code.toLowerCase() == 'world') {
      return ExploreRegion.world;
    }
    return ExploreRegion.country(code.toUpperCase());
  }
}

/// Release-safe catalog source for builds with no active catalog plugin.
///
/// Produces a zero-content catalog identical in shape to
/// [EmptyExploreCatalogSource] but distinguishable by type so [ExploreHub]
/// can render the offline/no-plugins empty state with a Sources & Plugins
/// call-to-action.
final class OfflineExploreCatalogSource implements ExploreCatalogSource {
  const OfflineExploreCatalogSource();

  @override
  ExploreCatalog build(List<Track> tracks) => ExploreCatalog(
    tracks: const [],
    categories: const [],
    primaryGenreByTrackId: const {},
    discoverCarousel: const [],
    newAlbums: const [],
    newSingles: const [],
    topTracks: const {},
    topAlbums: const {},
    regions: const [],
  );
}

/// Picks the catalog source for the current build configuration.
///
/// - Active catalog plugin with a gateway → [HostExploreCatalogSource]
/// - No plugin, debug local flag set → [LocalDebugExploreSource]
/// - No plugin, release build → [OfflineExploreCatalogSource]
///
/// [useLocalExplore] is a compile-time constant that is `false` in release
/// AOT builds, so the [LocalDebugExploreSource] branch is dead code and the
/// class is tree-shaken (enforced by `apk_evidence.py` FORBIDDEN_AOT_SYMBOLS).
ExploreCatalogSource resolveExploreCatalogSource({
  required bool debugLocal,
  required bool hasActiveCatalogPlugin,
  HostExploreGateway? gateway,
}) {
  if (hasActiveCatalogPlugin && gateway != null) {
    return HostExploreCatalogSource(gateway);
  }
  if (useLocalExplore && debugLocal) {
    return const LocalDebugExploreSource();
  }
  return const OfflineExploreCatalogSource();
}
