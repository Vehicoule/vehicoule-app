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

/// User-facing classification of a category drill-down error, used by the
/// Explore UI to pick the right error copy without coupling to any specific
/// exception type from the host/blood layer.
enum ExploreCategoryErrorKind { rateLimited, browseTooLarge, generic }

/// Classifies a drill-down error for display. Matches on the error's
/// `toString()` output so it works with any error type (`ProviderHostException`
/// from Blood mode, `StateError` from Pigeon mode, or test fakes) without
/// importing host-layer types into the Explore module.
///
/// `ProviderHostException.toString()` embeds `errorCode=<code>` and
/// `providerCode=<code>` segments, so `rate_limited` and `BROWSE_TOO_LARGE`
/// are reliably detectable across both wire modes.
ExploreCategoryErrorKind classifyCategoryError(Object? error) {
  if (error == null) return ExploreCategoryErrorKind.generic;
  final str = error.toString().toLowerCase();
  if (str.contains('rate_limited') ||
      str.contains('rate limited') ||
      str.contains('http_429') ||
      str.contains('429')) {
    return ExploreCategoryErrorKind.rateLimited;
  }
  if (str.contains('browse_too_large') || str.contains('too large')) {
    return ExploreCategoryErrorKind.browseTooLarge;
  }
  return ExploreCategoryErrorKind.generic;
}

/// [ExploreCatalogSource] backed by a remote [HostExploreGateway].
///
/// Shelves fetched from active provider plugins are mapped into the shared
/// [ExploreCatalog] structure with provider metadata preserved on data models.
/// Regions collapse to the global region when plugins do not supply region
/// taxonomy.
///
/// The gateway is asynchronous; call [load] before the first [build] to
/// populate the cache. [build] never throws: gateway errors are captured in
/// [lastError] and yield an empty catalog so the existing Retry UX can
/// recover without crashing.
final class HostExploreCatalogSource implements ExploreCatalogSource {
  HostExploreCatalogSource(this._gateway);

  final HostExploreGateway _gateway;

  List<HostCatalogShelf> _shelves = const [];

  /// Wire-1.2 Explore / Moods & Genres shelves whose real navigation
  /// `buttons` become authentic mood/genre category tiles. Kept separate
  /// from [_shelves] so pre-1.2 home catalog behavior is unchanged.
  List<HostCatalogShelf> _navShelves = const [];

  /// The optional wire-1.2 extension of the gateway, or `null` when the
  /// gateway predates it (e.g. Pigeon mode): explore/moods/category then
  /// degrade gracefully to empty.
  HostExploreCatalogGateway? get _catalogGateway =>
      _gateway is HostExploreCatalogGateway ? _gateway : null;

  final Map<String, ({String pluginId, String providerId})> _trackRefs = {};
  final Map<String, ({String pluginId, String providerId})> _detailTrackRefs = {};
  final Map<String, HostCollectionRef> _collectionRefs = {};

  /// Refs registered by [categoryFromPage] drill-down pages. Kept separate
  /// from [_trackRefs] and [_collectionRefs] because [build] clears those on
  /// every catalog rebuild (the repository re-runs it whenever the track list
  /// changes, e.g. after a drilled track is ingested into the library).
  /// Drilled refs must survive rebuilds so drilled track cards stay playable
  /// and real drilled collection rows keep their exact provider refs. They
  /// live as long as this source instance, mirroring the drill-down state the
  /// Explore flow clears only when the source instance changes.
  final Map<String, ({String pluginId, String providerId})> _categoryTrackRefs = {};
  final Map<String, HostCollectionRef> _categoryCollectionRefs = {};

  /// The most recent gateway error, or `null` after a successful [load].
  Object? lastError;

  /// The most recent category drill-down error, or `null` after a successful
  /// [loadCategory].
  Object? lastCategoryError;

  /// Whether [load] has completed at least once (successfully or not).
  bool get isLoaded => _loaded;
  bool _loaded = false;

  /// Returns the exact `(pluginId, providerId)` for a remote catalog track
  /// produced by [build], loaded via a remote detail page, or surfaced by a
  /// [categoryFromPage] drill-down page, or `null` if [trackId] is not a
  /// remote track from this source. Avoids fragile delimiter splitting when
  /// IDs contain `:`.
  ({String pluginId, String providerId})? remoteRefForTrack(String trackId) =>
      _trackRefs[trackId] ?? _detailTrackRefs[trackId] ?? _categoryTrackRefs[trackId];

  /// Returns the exact remote collection reference for an album, playlist, or
  /// artist row produced by [build] or by a [categoryFromPage] drill-down
  /// page, or `null` if [id] is not a remote collection. Synthetic rows
  /// (track cards, display-name artists) are never registered here, so a
  /// track ID or display name can never resolve as a collection browse ID.
  HostCollectionRef? remoteRefForCollection(String id) =>
      _collectionRefs[id] ?? _categoryCollectionRefs[id];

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
  ///
  /// When the gateway implements the wire-1.2 [HostExploreCatalogGateway]
  /// extension, Explore and Moods & Genres shelves are fetched alongside and
  /// cached for navigation-button categories. Gateways without the extension
  /// (or plugins/dylibs without wire-1.2 support, which the gateway absorbs
  /// as empty) leave the nav shelves empty — never fake fallback content.
  Future<void> load() async {
    _detailTrackRefs.clear();
    try {
      final home = await _gateway.loadCatalogHome();
      var nav = const <HostCatalogShelf>[];
      final catalogGateway = _catalogGateway;
      if (catalogGateway != null) {
        final explore = await catalogGateway.loadCatalogExplore();
        final moodsGenres = await catalogGateway.loadCatalogMoodsGenres();
        nav = [...explore, ...moodsGenres];
      }
      _shelves = home;
      _navShelves = nav;
      lastError = null;
    } catch (error) {
      _shelves = const [];
      _navShelves = const [];
      lastError = error;
    }
    _loaded = true;
  }

  /// Loads a wire-1.2 category page (mood/genre drill-down) for the [params]
  /// token of an originating navigation button, or `null` when the gateway
  /// predates wire 1.2, [params] is empty, or the plugin absorbed the
  /// request as unsupported.
  ///
  /// Surfaced domain errors (`rate_limited`, `transient`/`BROWSE_TOO_LARGE`)
  /// are captured in [lastCategoryError] and yield `null` rather than
  /// throwing, so drill-down UI can show a clean retry state.
  Future<HostCatalogCategoryPage?> loadCategory(
    String pluginId,
    String params, {
    String? continuation,
  }) async {
    final catalogGateway = _catalogGateway;
    if (catalogGateway == null || params.isEmpty) return null;
    try {
      final page = await catalogGateway.loadCatalogCategory(
        pluginId,
        params,
        continuation: continuation,
      );
      lastCategoryError = null;
      return page;
    } catch (error) {
      lastCategoryError = error;
      return null;
    }
  }

  /// Converts a wire-1.2 [HostCatalogCategoryPage] into an [ExploreCategory]
  /// whose tracks, albums, and artists are populated from the page shelves.
  ///
  /// Track and collection refs are registered so playback and detail
  /// navigation resolve opaque `(pluginId, providerId)` pairs exactly like
  /// [build] does for home shelves. The returned category reuses [categoryId]
  /// and [kind] from the originating navigation-button category so the
  /// drill-down page renders through the existing [GenrePage] path.
  ExploreCategory categoryFromPage(
    HostCatalogCategoryPage page, {
    required String categoryId,
    required ExploreCategoryKind kind,
    String? colorArgbLabel,
    int? colorArgb,
    String? browseId,
    String? params,
    String? pluginId,
  }) {
    final allTracks = <Track>[];
    final shelfAlbums = <ExploreAlbum>[];
    final shelfArtists = <ExploreArtist>[];
    // Artist rows dedup by display name, but synthetic track-subtitle rows
    // and real provider artist rows are tracked separately so a real row is
    // never dropped (or shadowed) by a synthetic one: a real row replaces a
    // same-name synthetic row in place, keeping list completeness while
    // preserving the actual provider ref.
    final syntheticArtistIndexByName = <String, int>{};
    final realArtistNames = <String>{};
    final primaryByTrackId = <String, String>{};

    for (final shelf in page.shelves) {
      for (final item in shelf.items) {
        final itemId = '${item.pluginId}:${item.providerId}';
        final artistName = _cleanSubtitle(item.subtitle, item.providerName);

        if (item.kind == HostCatalogItemKind.track) {
          _categoryTrackRefs[itemId] = (pluginId: item.pluginId, providerId: item.providerId);
          final track = Track(
            id: itemId,
            title: item.title,
            artist: artistName,
            liked: false,
            artworkAsset: item.artworkAsset,
          );
          allTracks.add(track);
          primaryByTrackId[itemId] = categoryId;

          if (artistName.isNotEmpty &&
              !realArtistNames.contains(artistName) &&
              !syntheticArtistIndexByName.containsKey(artistName)) {
            syntheticArtistIndexByName[artistName] = shelfArtists.length;
            shelfArtists.add(
              ExploreArtist(
                id: _syntheticArtistId(item.pluginId, artistName),
                name: artistName,
                followed: false,
                tracks: [track],
                artworkAsset: item.artworkAsset,
                providerName: item.providerName,
              ),
            );
          }

          shelfAlbums.add(
            ExploreAlbum(
              id: itemId,
              title: item.title,
              artist: artistName,
              kind: ExploreAlbumKind.album,
              categoryId: categoryId,
              tracks: [track],
              artworkAsset: item.artworkAsset,
              providerName: item.providerName,
            ),
          );
          continue;
        }

        _categoryCollectionRefs[itemId] = (
          pluginId: item.pluginId,
          providerId: item.providerId,
          kind: item.kind,
          providerName: item.providerName,
        );

        if (item.kind == HostCatalogItemKind.artist) {
          if (realArtistNames.add(item.title)) {
            final realArtist = ExploreArtist(
              id: itemId,
              name: item.title,
              followed: false,
              tracks: const [],
              artworkAsset: item.artworkAsset,
              providerName: item.providerName,
            );
            final syntheticIndex = syntheticArtistIndexByName.remove(item.title);
            if (syntheticIndex != null) {
              shelfArtists[syntheticIndex] = realArtist;
            } else {
              shelfArtists.add(realArtist);
            }
          }
          continue;
        }

        // Album or playlist: keep tracks empty until detail is fetched on open.
        shelfAlbums.add(
          ExploreAlbum(
            id: itemId,
            title: item.title,
            artist: artistName,
            kind: ExploreAlbumKind.album,
            categoryId: categoryId,
            tracks: const [],
            artworkAsset: item.artworkAsset,
            providerName: item.providerName,
          ),
        );
      }
    }

    return ExploreCategory(
      id: categoryId,
      kind: kind,
      labelKey: page.title,
      title: page.title,
      moodIcon: kind == ExploreCategoryKind.mood ? _moodIconForShelf(page.title) : null,
      artworkAsset: shelfAlbums.firstOrNull?.artworkAsset,
      tracks: allTracks,
      highlights: [
        for (final album in shelfAlbums.take(5))
          ExploreCurrent.fromAlbum(album, providerName: album.providerName),
      ],
      albums: shelfAlbums,
      artists: shelfArtists,
      relatedCategoryIds: const [],
      providerName: page.providerName,
      colorArgb: colorArgb,
      browseId: browseId,
      params: params,
      pluginId: pluginId,
    );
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

  static String _cleanSubtitle(String? subtitle, String providerName) {
    final trimmed = subtitle?.trim();
    if (trimmed == null || trimmed.isEmpty) return '';
    if (trimmed.toLowerCase() == providerName.trim().toLowerCase()) return '';
    return trimmed;
  }

  /// Synthetic identity for an artist row derived from a track subtitle when
  /// the provider supplied no real artist row for that name.
  ///
  /// Deliberately namespaced under `synthetic-artist:` instead of the
  /// `pluginId:providerId` shape real rows use, and never registered in the
  /// collection ref registries: a display name must never be mistaken for (or
  /// sent as) a real parent collection browse ID.
  static String _syntheticArtistId(String pluginId, String artistName) =>
      'synthetic-artist:$pluginId:$artistName';

  @override
  ExploreCatalog build(List<Track> tracks) {
    _trackRefs.clear();
    _collectionRefs.clear();
    if (_shelves.isEmpty && _navShelves.isEmpty) {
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

    final allTracks = <Track>[];
    final primaryByTrackId = <String, String>{};
    final firstShelfAlbums = <ExploreAlbum>[];
    final topTrackEntries = <ExploreChartEntry>[];
    final seenTopTrackIds = <String>{};
    final regions = <ExploreRegion>{};
    final processed = <_ProcessedShelf>[];

    for (final (shelfIndex, shelf) in _shelves.indexed) {
      final region = _regionFor(shelf.regionCode);
      regions.add(region);
      final categoryId = 'host-shelf-$shelfIndex';
      final shelfBadge = _badgeForShelf(shelf.title);
      final moodIcon = _moodIconForShelf(shelf.title);
      final isReleaseShelf = _isAlbumReleaseShelf(shelf.title);
      final shelfTracks = <Track>[];
      final shelfAlbums = <ExploreAlbum>[];
      final shelfArtists = <ExploreArtist>[];
      // Per-shelf artist dedup: synthetic track-subtitle rows and real
      // provider artist rows are tracked separately so a real row is never
      // dropped by a same-name synthetic row (it replaces it in place).
      final syntheticArtistIndexByName = <String, int>{};
      final realArtistNames = <String>{};
      final collectionEntries = <_CollectionEntry>[];
      final fallbackCards = <ExploreAlbum>[];

      for (final item in shelf.items) {
        final itemId = '${item.pluginId}:${item.providerId}';
        final artistName = _cleanSubtitle(item.subtitle, item.providerName);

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

          if (artistName.isNotEmpty &&
              !realArtistNames.contains(artistName) &&
              !syntheticArtistIndexByName.containsKey(artistName)) {
            syntheticArtistIndexByName[artistName] = shelfArtists.length;
            shelfArtists.add(
              ExploreArtist(
                id: _syntheticArtistId(item.pluginId, artistName),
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
          fallbackCards.add(trackCard);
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
          if (realArtistNames.add(item.title)) {
            final realArtist = ExploreArtist(
              id: itemId,
              name: item.title,
              followed: false,
              tracks: const [],
              artworkAsset: item.artworkAsset,
              providerName: item.providerName,
            );
            final syntheticIndex = syntheticArtistIndexByName.remove(item.title);
            if (syntheticIndex != null) {
              shelfArtists[syntheticIndex] = realArtist;
            } else {
              shelfArtists.add(realArtist);
            }
          }
          fallbackCards.add(
            ExploreAlbum(
              id: itemId,
              title: item.title,
              artist: artistName,
              kind: ExploreAlbumKind.album,
              categoryId: categoryId,
              tracks: const [],
              artworkAsset: item.artworkAsset,
              providerName: item.providerName,
            ),
          );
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
        fallbackCards.add(album);
        collectionEntries.add(
          _CollectionEntry(
            album: album,
            isAlbum: item.kind == HostCatalogItemKind.album,
            fromReleaseShelf: isReleaseShelf,
          ),
        );
        if (shelfIndex == 0) {
          firstShelfAlbums.add(album);
        }
      }

      if (shelfTracks.isEmpty && shelfAlbums.isEmpty && shelfArtists.isEmpty) continue;

      processed.add(
        _ProcessedShelf(
          shelfIndex: shelfIndex,
          shelf: shelf,
          categoryId: categoryId,
          badge: shelfBadge,
          moodIcon: moodIcon,
          tracks: shelfTracks,
          albums: shelfAlbums,
          artists: shelfArtists,
          collectionEntries: collectionEntries,
          fallbackCards: fallbackCards,
          isDiscoverPreferred: _isDiscoverPreferredShelf(shelf.title),
          isGenuineGenre: moodIcon == null && _isGenuineGenreShelf(shelf.title),
        ),
      );
    }

    // Pick discoverCards without duplicating Home's shelf 0 item 0 hero banner
    // whenever >= 2 collection shelves exist, while preserving album-kind
    // shelves for New albums & singles.
    final discoverCards = <ExploreCurrent>[];
    final collectionShelves = [
      for (final s in processed)
        if (s.collectionEntries.isNotEmpty) s,
    ];
    if (collectionShelves.length >= 2) {
      final albumShelfCount = collectionShelves.where((s) => s.hasRealAlbums).length;
      bool keepsAlbumsForReleases(_ProcessedShelf s) => !s.hasRealAlbums || albumShelfCount > 1;

      _ProcessedShelf? pickWhere(bool Function(_ProcessedShelf) test) {
        for (final s in collectionShelves) {
          if (test(s)) return s;
        }
        return null;
      }

      final chosen =
          pickWhere(
            (s) =>
                s.shelfIndex > 0 &&
                s.collectionEntries.length >= 2 &&
                s.isDiscoverPreferred &&
                keepsAlbumsForReleases(s),
          ) ??
          pickWhere(
            (s) => s.shelfIndex > 0 && s.collectionEntries.length >= 2 && s.isDiscoverPreferred,
          ) ??
          pickWhere(
            (s) => s.shelfIndex > 0 && s.collectionEntries.length >= 2 && keepsAlbumsForReleases(s),
          ) ??
          pickWhere((s) => s.shelfIndex > 0 && s.collectionEntries.length >= 2) ??
          pickWhere((s) => s.shelfIndex > 0 && keepsAlbumsForReleases(s)) ??
          pickWhere((s) => s.shelfIndex > 0) ??
          collectionShelves.first;

      final entries = chosen.collectionEntries;
      final ordered = chosen.shelfIndex == 0 && entries.length >= 2
          ? [...entries.skip(1), entries.first]
          : entries;
      final seenDiscoverIds = <String>{};
      for (final entry in ordered) {
        if (discoverCards.length >= 6) break;
        if (!seenDiscoverIds.add(entry.album.id)) continue;
        discoverCards.add(
          ExploreCurrent.fromAlbum(
            entry.album,
            badge: chosen.badge,
            cardId: 'host-discover-${discoverCards.length}',
            providerName: entry.album.providerName,
          ),
        );
      }
    } else if (processed.isNotEmpty) {
      final first = processed.first;
      final seenDiscoverIds = <String>{};
      for (final card in first.fallbackCards) {
        if (discoverCards.length >= 6) break;
        if (!seenDiscoverIds.add(card.id)) continue;
        discoverCards.add(
          ExploreCurrent.fromAlbum(
            card,
            badge: first.badge,
            cardId: 'host-discover-${discoverCards.length}',
            providerName: card.providerName,
          ),
        );
      }
    }

    // Partition New albums & singles: prefer actual albums (release-titled
    // shelves first) ahead of playlists, keeping items disjoint from Discover.
    final discoverIds = {for (final card in discoverCards) card.albumId};
    List<ExploreAlbum> prioritizeCollections({required Set<String> excludeIds}) {
      final releaseAlbums = <ExploreAlbum>[];
      final otherAlbums = <ExploreAlbum>[];
      final releasePlaylists = <ExploreAlbum>[];
      final otherPlaylists = <ExploreAlbum>[];
      final seen = <String>{};
      for (final shelf in processed) {
        for (final entry in shelf.collectionEntries) {
          final id = entry.album.id;
          if (excludeIds.contains(id) || !seen.add(id)) continue;
          if (entry.isAlbum) {
            (entry.fromReleaseShelf ? releaseAlbums : otherAlbums).add(entry.album);
          } else {
            (entry.fromReleaseShelf ? releasePlaylists : otherPlaylists).add(entry.album);
          }
        }
      }
      return [...releaseAlbums, ...otherAlbums, ...releasePlaylists, ...otherPlaylists];
    }

    final freshCollections = prioritizeCollections(excludeIds: discoverIds);
    final allCollections = prioritizeCollections(excludeIds: const {});
    final newAlbums = freshCollections.isNotEmpty ? freshCollections : firstShelfAlbums;

    // Build categories: mood shelves populate Moods & moments; genuine genre
    // shelves populate Genres. When no genuine genre shelves exist, Genres
    // stays empty — non-genre shelves (Featured picks, Quick picks, etc.)
    // are never disguised as genre categories. They still surface in
    // Discover, Trending, and New albums & singles.
    ExploreCategory toCategory(_ProcessedShelf s, ExploreCategoryKind kind) => ExploreCategory(
      id: s.categoryId,
      kind: kind,
      labelKey: s.shelf.title,
      title: s.shelf.title,
      moodIcon: kind == ExploreCategoryKind.mood ? s.moodIcon : null,
      artworkAsset: s.shelf.items.firstOrNull?.artworkAsset,
      tracks: s.tracks,
      highlights: [
        for (final album in s.albums.take(5))
          ExploreCurrent.fromAlbum(album, providerName: album.providerName),
      ],
      albums: s.albums,
      artists: s.artists,
      relatedCategoryIds: const [],
      providerName: s.shelf.providerName,
    );

    final categories = <ExploreCategory>[
      for (final s in processed)
        if (s.moodIcon != null) toCategory(s, ExploreCategoryKind.mood),
    ];

    for (final s in processed) {
      if (s.isGenuineGenre) {
        categories.add(toCategory(s, ExploreCategoryKind.genre));
      }
    }

    // Wire-1.2 navigation buttons (real YTM musicNavigationButtonRenderer
    // tiles): each classifiable button becomes an authentic mood/genre
    // category carrying the real provider label (EN/FR), the real YTM ARGB
    // color, and the browseId/params preserved for catalogCategory
    // drill-down. Buttons that classify as neither mood nor genre (hub
    // links, ambiguous labels) are skipped entirely — never disguised as
    // fake categories.
    final navShelfList = [..._shelves, ..._navShelves];
    for (final (shelfIndex, shelf) in navShelfList.indexed) {
      if (shelf.buttons.isEmpty) continue;
      final shelfKind = _navShelfKind(shelf.title);
      for (final (buttonIndex, button) in shelf.buttons.indexed) {
        final kind = _classifyNavButton(shelfKind: shelfKind, label: button.label);
        if (kind == null) continue;
        categories.add(
          ExploreCategory(
            id: 'host-nav-$shelfIndex-$buttonIndex',
            kind: kind,
            labelKey: button.label,
            title: button.label,
            moodIcon: kind == ExploreCategoryKind.mood
                ? (_moodIconForShelf(button.label) ?? _moodIconForShelf(shelf.title))
                : null,
            artworkAsset: null,
            tracks: const [],
            highlights: const [],
            albums: const [],
            artists: const [],
            relatedCategoryIds: const [],
            providerName: shelf.providerName,
            colorArgb: button.colorArgb,
            browseId: button.browseId,
            params: button.params,
            pluginId: shelf.pluginId,
          ),
        );
      }
    }

    final regionList = regions.isEmpty ? [ExploreRegion.world] : regions.toList();
    return ExploreCatalog(
      tracks: allTracks,
      categories: categories,
      primaryGenreByTrackId: primaryByTrackId,
      discoverCarousel: discoverCards,
      newAlbums: newAlbums,
      newSingles: const [],
      topTracks: {for (final r in regionList) r: topTrackEntries},
      topAlbums: {for (final r in regionList) r: allCollections},
      regions: regionList,
    );
  }

  /// Lowercase word tokens of a shelf title. Unicode-aware so accented FR
  /// keywords (`détente`, `soirée`, `énergie`) stay intact.
  static List<String> _titleWords(String title) => [
    for (final match in RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(title.toLowerCase()))
      match.group(0)!,
  ];

  /// Whether any title word matches a keyword, allowing simple EN/FR
  /// inflections: plural `s` (`hits` → `hit`) and prefix extensions for
  /// keywords of five letters or more (`chillin'` → `chill`, `nouveautés` →
  /// `nouveau`). Short keywords only match whole words so `white` never
  /// reads as `hit` and `saddle` never reads as `sad`.
  static bool _matchesAnyKeyword(List<String> words, List<String> keywords) {
    for (final word in words) {
      for (final keyword in keywords) {
        if (word == keyword || word == '${keyword}s') return true;
        if (keyword.length >= 5 && word.startsWith(keyword)) return true;
      }
    }
    return false;
  }

  static bool _isAlbumReleaseShelf(String title) => _matchesAnyKeyword(_titleWords(title), const [
    'album',
    'single',
    'ep',
    'release',
    'new',
    'nouveau',
    'nouvelle',
    'sortie',
    'latest',
    'fresh',
    'fraîche',
    'fraiche',
    'drop',
    'ajout',
    'addition',
  ]);

  static bool _isDiscoverPreferredShelf(String title) {
    final badge = _badgeForShelf(title);
    if (badge == ExploreBadge.newRelease || badge == ExploreBadge.trending) return true;
    return _matchesAnyKeyword(_titleWords(title), const [
      'album',
      'single',
      'discover',
      'découvrir',
      'decouvrir',
      'featured',
      'highlight',
      'spotlight',
    ]);
  }

  static const List<String> _genreKeywords = [
    'pop',
    'rock',
    'hip',
    'hop',
    'rap',
    'rnb',
    'electronic',
    'electro',
    'jazz',
    'classical',
    'classique',
    'metal',
    'indie',
    'folk',
    'soul',
    'funk',
    'blues',
    'reggae',
    'country',
    'latin',
    'latino',
    'afro',
    'afrobeats',
    'kpop',
    'jpop',
    'synthwave',
    'house',
    'techno',
    'trance',
    'dubstep',
    'punk',
    'grunge',
    'alternative',
    'alternatif',
    'disco',
    'gospel',
    'soundtrack',
    'chanson',
    'variété',
    'variete',
    'opera',
    'opéra',
    'acoustic',
    'acoustique',
    'instrumental',
    'samba',
    'bossa',
    'flamenco',
    'celtic',
    'celtique',
    'bluegrass',
    'ska',
    'grime',
    'drill',
    'trap',
    'shoegaze',
    'psychedelic',
    'edm',
    'dancehall',
    'world',
  ];

  static bool _isGenuineGenreShelf(String title) {
    final lower = title.toLowerCase();
    if (lower.contains('r&b') ||
        lower.contains('hip-hop') ||
        lower.contains('k-pop') ||
        lower.contains('j-pop') ||
        lower.contains('lo-fi')) {
      return true;
    }
    final words = _titleWords(title);
    if (words.isEmpty) return false;
    if (_matchesAnyKeyword(words, _genreKeywords)) return true;
    return false;
  }

  /// Coherent [ExploreBadge] for a shelf title: `newRelease` only when the
  /// title suggests new releases, `trending` for charts/hits, `essential`
  /// for essentials/classics collections, and `curated` otherwise. Badges
  /// never cycle arbitrarily across unrelated values.
  static ExploreBadge _badgeForShelf(String title) {
    final words = _titleWords(title);
    if (_matchesAnyKeyword(words, const [
      'new',
      'nouveau',
      'nouvelle',
      'release',
      'sortie',
      'latest',
      'fraîche',
      'fraiche',
      'fresh',
      'ajout',
      'addition',
    ])) {
      return ExploreBadge.newRelease;
    }
    if (_matchesAnyKeyword(words, const [
      'chart',
      'hit',
      'trending',
      'top',
      'palmarès',
      'palmares',
      'tube',
      'biggest',
      'best',
      'popular',
      'viral',
    ])) {
      return ExploreBadge.trending;
    }
    if (_matchesAnyKeyword(words, const ['essential', 'incontournable', 'classic', 'collection'])) {
      return ExploreBadge.essential;
    }
    return ExploreBadge.curated;
  }

  /// Mood/moment keyword groups mapped to [ExploreMoodIcon], checked in
  /// order (first match wins). Case-insensitive EN + FR.
  static const List<(List<String>, ExploreMoodIcon)> _moodKeywordGroups = [
    (['focus', 'study', 'studying', 'concentration', 'travail', 'deep'], ExploreMoodIcon.focus),
    (
      ['workout', 'gym', 'sport', 'fitness', 'running', 'training', 'muscu', 'run'],
      ExploreMoodIcon.workout,
    ),
    (['sleep', 'sommeil', 'dormir', 'bedtime', 'night', 'nuit'], ExploreMoodIcon.sleep),
    (
      ['party', 'parties', 'fête', 'fete', 'soirée', 'soiree', 'dance', 'club'],
      ExploreMoodIcon.party,
    ),
    (['energy', 'énergie', 'energie', 'boost', 'pump', 'power'], ExploreMoodIcon.energy),
    (
      ['commute', 'trajet', 'travel', 'voyage', 'route', 'driving', 'drive'],
      ExploreMoodIcon.commute,
    ),
    (
      [
        'chill',
        'relax',
        'détente',
        'detente',
        'calme',
        'calm',
        'douceur',
        'sweet',
        'winter',
        'hiver',
        'sad',
        'triste',
        'mellow',
        'ambient',
        'lofi',
      ],
      ExploreMoodIcon.chill,
    ),
    (
      [
        'happy',
        'feel',
        'feeling',
        'mood',
        'summer',
        'été',
        'ete',
        'sun',
        'sunny',
        'soleil',
        'romance',
        'amour',
        'love',
        'joie',
        'good',
      ],
      ExploreMoodIcon.feelGood,
    ),
  ];

  /// Returns the [ExploreMoodIcon] for a shelf whose title matches mood,
  /// moment, or seasonal keywords (case-insensitive EN + FR), or `null`
  /// when the shelf is not a mood. Mood shelves populate the M3E monochrome
  /// Moods & moments chip rail.
  static ExploreMoodIcon? _moodIconForShelf(String title) {
    final words = _titleWords(title);
    for (final (keywords, icon) in _moodKeywordGroups) {
      if (_matchesAnyKeyword(words, keywords)) return icon;
    }
    return null;
  }

  /// Whether [title] explicitly names moods (EN/FR), e.g. "Moods",
  /// "Moods & moments", "Humeurs". Used to classify wire-1.2 navigation
  /// buttons under an unambiguous shelf title.
  static bool _isMoodTitleWords(String title) =>
      _matchesAnyKeyword(_titleWords(title), const ['mood', 'humeur', 'ambiance']);

  /// Whether [title] explicitly names genres (EN/FR), e.g. "Genres".
  static bool _isGenreTitleWords(String title) =>
      _matchesAnyKeyword(_titleWords(title), const ['genre']);

  /// The unambiguous category kind implied by a shelf title, or `null` when
  /// the title names both (e.g. "Moods & genres") or neither.
  static ExploreCategoryKind? _navShelfKind(String title) {
    final mood = _isMoodTitleWords(title);
    final genre = _isGenreTitleWords(title);
    if (mood && !genre) return ExploreCategoryKind.mood;
    if (genre && !mood) return ExploreCategoryKind.genre;
    return null;
  }

  /// Classifies a wire-1.2 navigation button into an authentic mood/genre
  /// category kind, or `null` when it must not become a category.
  ///
  /// An unambiguous shelf title wins ("Moods" shelf → all its buttons are
  /// moods, "Genres" shelf → all genres) because the provider's page
  /// structure is authoritative. Otherwise the button label must classify
  /// unambiguously via the existing EN/FR keyword classifiers; hub-style
  /// labels naming both moods and genres ("Moods & genres") or matching
  /// neither are skipped so no pseudo-category is ever fabricated.
  static ExploreCategoryKind? _classifyNavButton({
    required ExploreCategoryKind? shelfKind,
    required String label,
  }) {
    if (shelfKind != null) return shelfKind;
    if (_isMoodTitleWords(label) && _isGenreTitleWords(label)) return null;
    final mood = _moodIconForShelf(label);
    final genre = _isGenuineGenreShelf(label);
    if (mood != null && !genre) return ExploreCategoryKind.mood;
    if (genre && mood == null) return ExploreCategoryKind.genre;
    return null;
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

final class _CollectionEntry {
  const _CollectionEntry({
    required this.album,
    required this.isAlbum,
    required this.fromReleaseShelf,
  });

  final ExploreAlbum album;
  final bool isAlbum;
  final bool fromReleaseShelf;
}

final class _ProcessedShelf {
  const _ProcessedShelf({
    required this.shelfIndex,
    required this.shelf,
    required this.categoryId,
    required this.badge,
    required this.moodIcon,
    required this.tracks,
    required this.albums,
    required this.artists,
    required this.collectionEntries,
    required this.fallbackCards,
    required this.isDiscoverPreferred,
    required this.isGenuineGenre,
  });

  final int shelfIndex;
  final HostCatalogShelf shelf;
  final String categoryId;
  final ExploreBadge badge;
  final ExploreMoodIcon? moodIcon;
  final List<Track> tracks;
  final List<ExploreAlbum> albums;
  final List<ExploreArtist> artists;
  final List<_CollectionEntry> collectionEntries;
  final List<ExploreAlbum> fallbackCards;
  final bool isDiscoverPreferred;
  final bool isGenuineGenre;

  bool get hasRealAlbums => collectionEntries.any((entry) => entry.isAlbum);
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
