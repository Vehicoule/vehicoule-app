import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../music/destination_detail.dart';
import '../music/destination_detail_strings.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/top_bar.dart';
import 'charts_page.dart';
import 'explore_hub.dart';
import 'explore_model.dart';
import 'explore_repository.dart';
import 'genre_page.dart';
import 'genre_ranker.dart';
import 'host_catalog_gateway.dart';
import 'host_catalog_source.dart';
import 'moods_genres_page.dart';
import 'releases_page.dart';

enum _RouteKind { hub, category, moodsGenres, releases, charts, album, artist }

typedef _Destination = (_RouteKind kind, String? id);

const _Destination _hubRoute = (_RouteKind.hub, null);
const _Destination _moodsGenresRoute = (_RouteKind.moodsGenres, null);
const _Destination _releasesRoute = (_RouteKind.releases, null);
const _Destination _chartsRoute = (_RouteKind.charts, null);

/// Page identity lasts until removal, even when a destination is revisited later.
final class _ExploreRoute extends Page<void> {
  _ExploreRoute(this.destination, {this.fallback}) : super(key: UniqueKey());

  final _Destination destination;
  final MusicDestination? fallback;

  @override
  Route<void> createRoute(BuildContext context) => PageRouteBuilder<void>(
    settings: this,
    // Preserve the instant canvas change for both motion preferences.
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    pageBuilder: (context, _, _) {
      final view = InheritedModel.inheritFrom<_ExploreView>(context, aspect: this)!;
      final page = view.buildPage(this, PrimaryScrollController.of(context));
      // Excluding the covered controls alone leaves Tab in their empty route
      // scope. Give pushed pages a traversal target, but keep the initial
      // focus on the shell when Explore first mounts.
      return Builder(
        builder: (context) => ExcludeFocus(
          excluding: ModalRoute.isCurrentOf(context) != true,
          child: FocusScope(autofocus: destination != _hubRoute, child: page),
        ),
      );
    },
  );
}

/// Only the visible route consumes catalog and playback updates. Navigator
/// retains the other routes, including their primary controllers and offsets.
class _ExploreView extends InheritedModel<_ExploreRoute> {
  const _ExploreView({required this.active, required this.buildPage, required super.child});

  final _ExploreRoute? active;
  final Widget Function(_ExploreRoute, ScrollController) buildPage;

  @override
  bool updateShouldNotify(_ExploreView oldWidget) => active != null;

  @override
  bool updateShouldNotifyDependent(_ExploreView oldWidget, Set<_ExploreRoute> dependencies) =>
      dependencies.contains(active);
}

/// Hosts the Music Explore hub and its nested calm-canvas sub-pages.
class ExploreFlow extends StatefulWidget {
  const ExploreFlow({
    super.key,
    required this.builder,
    this.catalogSource,
    required this.header,
    required this.isActive,
    required this.tracks,
    required this.current,
    this.playbackIdentity,
    required this.playing,
    required this.play,
    required this.favorite,
    this.hostGateway,
    this.onOpenSources,
  });

  final Widget Function(Widget navigator, TopBarSpec? bar) builder;
  final ExploreCatalogSource? catalogSource;
  final double header;

  /// Read synchronously so a tab change invalidates actions before the next frame.
  final bool Function() isActive;
  final List<Track> tracks;
  final Track? current;
  final Object? playbackIdentity;
  final bool playing;
  final VoidCallback? Function(Track) play, favorite;

  /// Optional gateway to a remote host catalog plugin. When provided alongside
  /// [catalogSource], the gateway is used for detail loads (album, artist,
  /// playlist). Does not replace [catalogSource]; use
  /// `resolveExploreCatalogSource` to construct the effective source.
  final HostExploreGateway? hostGateway;

  /// Optional callback to open the Sources & Plugins settings page. Forwarded
  /// to [ExploreHub] to render the offline/no-plugins empty state with a
  /// call-to-action pill when the catalog is empty.
  final VoidCallback? onOpenSources;

  @override
  State<ExploreFlow> createState() => ExploreFlowState();
}

class ExploreFlowState extends State<ExploreFlow> {
  static const _maxStackDepth = 8;

  late CachedExploreRepository _repository = CachedExploreRepository(source: widget.catalogSource);
  final _navigator = GlobalKey<NavigatorState>();
  final _hub = GlobalKey();
  final _routes = [_ExploreRoute(_hubRoute)];
  final _routeSolids = <_ExploreRoute, ValueNotifier<double>>{};
  final _routeSelectedDiscs = <_ExploreRoute, int>{};
  final _pointers = PagePointers();
  ChartKind _chartKind = ChartKind.tracks;
  ReleaseFilter _releaseFilter = const ReleaseFilter.all();
  Object _generation = Object();

  late ExploreCatalog _catalog;
  late GenreRanker _ranker;
  late ExploreRegion _region;
  bool _regionChosen = false;
  bool _displayed = false;
  bool _pruneSolidsScheduled = false;
  late bool _wasActive;
  int _hostLoadSeq = 0;
  bool _hostLoading = false;
  final Map<String, _RemoteDetailState> _remoteDetails = {};
  final Map<String, int> _remoteDetailSeq = {};
  final Map<String, _CategoryDrillDownState> _categoryDrillDowns = {};
  final Map<String, int> _categoryDrillDownSeq = {};

  HostExploreCatalogSource? get _hostSource => widget.catalogSource is HostExploreCatalogSource
      ? widget.catalogSource! as HostExploreCatalogSource
      : null;

  void _maybeLoadHostCatalog({bool force = false}) {
    final source = _hostSource;
    if (source == null) return;
    if (!force && source.isLoaded) return;
    final seq = ++_hostLoadSeq;
    _hostLoading = true;
    if (force && mounted) {
      setState(() {});
    }
    unawaited(
      source.load().then((_) {
        if (!mounted || seq != _hostLoadSeq || !identical(widget.catalogSource, source)) return;
        _repository.invalidate();
        setState(() {
          _hostLoading = false;
          _syncCatalogAndFavorites(frozen: false);
          _observePlayback();
          _setHubDisplayed(_isHubDisplayed);
        });
      }),
    );
  }

  void _retryHostCatalog() => _maybeLoadHostCatalog(force: true);

  void _loadRemoteDetail(String id, HostCollectionRef ref, {bool force = false}) {
    final source = _hostSource;
    if (source == null) return;
    final existing = _remoteDetails[id];
    if (!force && existing != null && (existing.loading || existing.detail != null)) return;
    final seq = (_remoteDetailSeq[id] ?? 0) + 1;
    _remoteDetailSeq[id] = seq;
    setState(() {
      _remoteDetails[id] = const _RemoteDetailState(loading: true);
    });
    final gateway = widget.hostGateway;
    final Future<HostCatalogDetail?> future = switch (ref.kind) {
      HostCatalogItemKind.album =>
        gateway != null
            ? gateway.loadCatalogAlbum(ref.pluginId, ref.providerId)
            : source.loadAlbum(ref.pluginId, ref.providerId),
      HostCatalogItemKind.playlist =>
        gateway != null
            ? gateway.loadCatalogPlaylist(ref.pluginId, ref.providerId)
            : source.loadPlaylist(ref.pluginId, ref.providerId),
      HostCatalogItemKind.artist =>
        gateway != null
            ? gateway.loadCatalogArtist(ref.pluginId, ref.providerId)
            : source.loadArtist(ref.pluginId, ref.providerId),
      HostCatalogItemKind.track => Future<HostCatalogDetail?>.value(null),
    };
    unawaited(
      future
          .then((detail) {
            if (!mounted ||
                _remoteDetailSeq[id] != seq ||
                !identical(widget.catalogSource, source)) {
              return;
            }
            if (detail != null) {
              source.registerDetailTracks(detail);
              setState(() {
                _remoteDetails[id] = _RemoteDetailState(detail: detail);
              });
            } else {
              setState(() {
                _remoteDetails[id] = const _RemoteDetailState(failed: true);
              });
            }
          })
          .catchError((Object _) {
            if (!mounted ||
                _remoteDetailSeq[id] != seq ||
                !identical(widget.catalogSource, source)) {
              return;
            }
            setState(() {
              _remoteDetails[id] = const _RemoteDetailState(failed: true);
            });
          }),
    );
  }

  /// Loads a wire-1.2 category drill-down page for a navigation-button
  /// category (`hasDrillDown == true`). Uses a per-category sequence guard
  /// so rapid navigation between categories never applies a stale result.
  ///
  /// Surfaced domain errors (`rate_limited`, `transient`/`BROWSE_TOO_LARGE`)
  /// are captured in the state's `error` field for the retry UX.
  void _loadCategoryDrillDown(ExploreCategory category, {bool force = false}) {
    final source = _hostSource;
    if (source == null) return;
    final categoryId = category.id;
    final pluginId = category.pluginId;
    final params = category.params;
    if (pluginId == null || params == null || params.isEmpty) return;
    final existing = _categoryDrillDowns[categoryId];
    if (!force && existing != null && (existing.loading || existing.category != null)) return;
    final seq = (_categoryDrillDownSeq[categoryId] ?? 0) + 1;
    _categoryDrillDownSeq[categoryId] = seq;
    setState(() {
      _categoryDrillDowns[categoryId] = const _CategoryDrillDownState(loading: true);
    });
    unawaited(
      source
          .loadCategory(pluginId, params)
          .then((page) {
            if (!mounted ||
                _categoryDrillDownSeq[categoryId] != seq ||
                !identical(widget.catalogSource, source)) {
              return;
            }
            if (page != null) {
              final drilled = source.categoryFromPage(
                page,
                categoryId: categoryId,
                kind: category.kind,
                colorArgb: category.colorArgb,
                browseId: category.browseId,
                params: category.params,
                pluginId: category.pluginId,
              );
              setState(() {
                _categoryDrillDowns[categoryId] = _CategoryDrillDownState(category: drilled);
              });
            } else {
              setState(() {
                _categoryDrillDowns[categoryId] = _CategoryDrillDownState(
                  errorKind: classifyCategoryError(source.lastCategoryError),
                );
              });
            }
          })
          .catchError((Object error) {
            if (!mounted ||
                _categoryDrillDownSeq[categoryId] != seq ||
                !identical(widget.catalogSource, source)) {
              return;
            }
            setState(() {
              _categoryDrillDowns[categoryId] = _CategoryDrillDownState(
                errorKind: classifyCategoryError(error),
              );
            });
          }),
    );
  }

  static String _cleanSubtitle(String? subtitle, String providerName) {
    final trimmed = subtitle?.trim();
    if (trimmed == null || trimmed.isEmpty) return '';
    if (trimmed.toLowerCase() == providerName.trim().toLowerCase()) return '';
    return trimmed;
  }

  static List<Track> _tracksFromDetail(HostCatalogDetail detail) => [
    for (final item in detail.tracks)
      Track(
        id: '${item.pluginId}:${item.providerId}',
        title: item.title,
        artist: _cleanSubtitle(item.subtitle, item.providerName),
        liked: false,
        artworkAsset: item.artworkAsset ?? detail.artworkAsset,
      ),
  ];

  List<Track> _tracksForAlbumRoute(ExploreView view, String albumId) {
    final detail = _remoteDetails[albumId]?.detail;
    if (detail != null) return _tracksFromDetail(detail);
    return _resolveAlbum(view, albumId)?.tracks ?? const <Track>[];
  }

  List<Track> _tracksForArtistRoute(ExploreView view, String artistId) {
    final detail = _remoteDetails[artistId]?.detail;
    if (detail != null) return _tracksFromDetail(detail);
    return _resolveArtist(view, artistId)?.tracks ?? const <Track>[];
  }

  ExploreRegion get _effectiveRegion => _catalog.resolveRegion(_region);
  bool get _canPop => _routes.length > 1;
  bool get _catalogHasContent =>
      _catalog.tracks.isNotEmpty ||
      _catalog.newAlbums.isNotEmpty ||
      _catalog.discoverCarousel.isNotEmpty ||
      _catalog.categories.any(
        (c) => c.tracks.isNotEmpty || c.albums.isNotEmpty || c.artists.isNotEmpty,
      );
  bool get _isHubDisplayed => widget.isActive() && !_canPop && _catalogHasContent;

  static int _trackDisc(Track track) {
    final raw = track.discNumber;
    return raw != null && raw > 0 ? raw : 0;
  }

  static List<int> _albumDiscs(List<Track> tracks) {
    if (tracks.isEmpty) return const [];
    final positive = <int>{};
    var hasUntagged = false;
    for (final track in tracks) {
      final raw = track.discNumber;
      if (raw != null && raw > 0) {
        positive.add(raw);
      } else {
        hasUntagged = true;
      }
    }
    if (positive.length < 2) return const [];
    final sorted = positive.toList()..sort();
    return [...sorted, if (hasUntagged) 0];
  }

  int? _effectiveSelectedDisc(_ExploreRoute entry, List<int> discs) {
    final selected = _routeSelectedDiscs[entry];
    if (selected == null || !discs.contains(selected)) return null;
    return selected;
  }

  void _pruneRouteSelectedDiscs() {
    if (_routeSelectedDiscs.isEmpty) return;
    final active = _routes.toSet();
    _routeSelectedDiscs.removeWhere((route, _) => !active.contains(route));
  }

  void _pruneInvalidDiscSelections() {
    if (_routeSelectedDiscs.isEmpty) return;
    final active = _routes.toSet();
    final view = _catalog.forRegion(_effectiveRegion);
    _routeSelectedDiscs.removeWhere((route, selected) {
      if (!active.contains(route) || route.destination.$1 != _RouteKind.album) return true;
      final tracks = _tracksForAlbumRoute(view, route.destination.$2!);
      if (tracks.isEmpty) return true;
      return !_albumDiscs(tracks).contains(selected);
    });
  }

  ValueNotifier<double> _solidFor(_ExploreRoute route) =>
      _routeSolids.putIfAbsent(route, () => ValueNotifier<double>(0.0));

  void _schedulePruneRouteSolids() {
    if (_pruneSolidsScheduled || _routeSolids.isEmpty) return;
    _pruneSolidsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pruneSolidsScheduled = false;
      if (!mounted) return;
      final active = _routes.toSet();
      final stale = [
        for (final route in _routeSolids.keys)
          if (!active.contains(route)) route,
      ];
      for (final route in stale) {
        _routeSolids.remove(route)?.dispose();
      }
    });
  }

  @override
  void dispose() {
    for (final notifier in _routeSolids.values) {
      notifier.dispose();
    }
    _routeSolids.clear();
    _routeSelectedDiscs.clear();
    super.dispose();
  }

  @visibleForTesting
  List<String> get rankedGenres => _ranker.ranked;

  void _setHubDisplayed(bool displayed) {
    _displayed = displayed;
    _ranker.setDisplayed(displayed);
  }

  void cancelPointers() => _pointers.cancel();

  void _syncCatalogAndFavorites({required bool frozen}) {
    final result = _repository.syncCatalog(widget.tracks);
    if (result.catalogChanged) {
      _generation = Object();
      cancelPointers();
      _catalog = result.catalog;
      final fallback = _catalog.defaultRegionFor(Localizations.maybeLocaleOf(context));
      _region = _catalog.resolveRegion(
        _regionChosen && _catalog.regions.contains(_region) ? _region : fallback,
      );
      _pruneInvalidDiscSelections();
      _ranker.syncCatalogOrder(_catalog.genreIds, frozen: frozen);
    }
    if (result.catalogChanged || result.likedChanged) {
      _syncFavorites(frozen: frozen);
    }
  }

  @override
  void initState() {
    super.initState();
    _wasActive = widget.isActive();
    _catalog = _repository.getCatalog(widget.tracks);
    _ranker = GenreRanker(_catalog.genreIds);
    _syncFavorites(frozen: false);
    _observePlayback();
    _ranker.commitPending();
    _setHubDisplayed(_isHubDisplayed);
    _maybeLoadHostCatalog();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_regionChosen) {
      _region = _catalog.resolveRegion(
        _catalog.defaultRegionFor(Localizations.maybeLocaleOf(context)),
      );
    }
  }

  @override
  void didUpdateWidget(covariant ExploreFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.catalogSource != widget.catalogSource) {
      _hostLoadSeq++;
      _hostLoading = false;
      _remoteDetails.clear();
      _remoteDetailSeq.clear();
      _categoryDrillDowns.clear();
      _categoryDrillDownSeq.clear();
      _repository = CachedExploreRepository(source: widget.catalogSource);
      _maybeLoadHostCatalog();
    }

    final wasDisplayed = _displayed;
    // Both widgets can read the same live shell state through isActive.
    final active = widget.isActive();
    if (_wasActive && !active) cancelPointers();
    _wasActive = active;

    // Keep the cached catalog, ranker and favorites coherent even while
    // Explore is hidden; repository cache hits are cheap metadata scans.
    _syncCatalogAndFavorites(frozen: active && wasDisplayed);
    _observePlayback();
    if (!active) {
      _setHubDisplayed(false);
      return;
    }

    final nextDisplayed = _isHubDisplayed;
    if (!wasDisplayed && nextDisplayed) {
      _ranker.commitPending();
    }
    _setHubDisplayed(nextDisplayed);
  }

  void _syncFavorites({required bool frozen}) {
    _ranker.syncFavorites([
      for (final track in _catalog.tracks)
        if (track.liked) ?_catalog.primaryGenreIdForTrack(track.id),
    ], frozen: frozen);
  }

  void _observePlayback() {
    _ranker.observePlayback(
      current: widget.current,
      playing: widget.playing,
      genreOf: _catalog.primaryGenreIdForTrack,
    );
  }

  void _change(VoidCallback update) {
    cancelPointers();
    _generation = Object();
    setState(update);
  }

  void _popTo(int length) {
    _change(() {
      _routes.length = length;
      _pruneRouteSelectedDiscs();
    });
    _schedulePruneRouteSolids();
    if (length == 1) {
      // Include playback delivered during this frame before freezing the hub.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _setHubDisplayed(_isHubDisplayed);
      });
    }
  }

  ExploreAlbum? _resolveAlbum(ExploreView view, String id) =>
      view.albumsById[id] ?? _catalog.forRegion(null).albumsById[id];

  ExploreArtist? _resolveArtist(ExploreView view, String id) =>
      view.artistsById[id] ?? _catalog.forRegion(null).artistsById[id];

  MusicDestination _albumDestination(Strings s, ExploreAlbum album) => MusicDestination(
    id: album.id,
    title: album.title,
    artist: false,
    liked: false,
    subtitle: album.artist.isEmpty
        ? s.albumKindLabel(album.kind.name)
        : s.artistMeta(album.artist, s.albumKindLabel(album.kind.name)),
    artworkAsset: album.artworkAsset,
  );

  MusicDestination _artistDestination(ExploreArtist artist) => MusicDestination(
    id: artist.id,
    title: artist.name,
    artist: true,
    liked: false,
    subtitle: null,
    artworkAsset: artist.artworkAsset,
  );

  TopBarSpec? _buildTopBar(BuildContext context, _Guard guard) {
    final entry = _routes.last;
    final region = _effectiveRegion;
    final view = _catalog.forRegion(region);
    final s = Strings.of(context);
    return switch (entry.destination.$1) {
      _RouteKind.hub => null,
      _RouteKind.moodsGenres => TopBarSpec(onBack: guard.bind(pop)),
      _RouteKind.category => () {
        final categoryId = entry.destination.$2!;
        final drilled = _categoryDrillDowns[categoryId]?.category;
        final pool = drilled?.tracks ?? view.categoriesById[categoryId]?.tracks ?? const <Track>[];
        return _playableTopBar(guard, s, scope: ('category', categoryId, region), pool: pool);
      }(),
      _RouteKind.releases => () {
        final filter = view.resolveFilter(_releaseFilter);
        final singles = view.filteredSingles(filter);
        final pool = singles.isNotEmpty
            ? singles
            : <Track>[for (final a in view.filteredAlbums(filter)) ?a.leadTrack];
        return _playableTopBar(guard, s, scope: ('releases', filter, region), pool: pool);
      }(),
      _RouteKind.charts => () {
        final List<Track> pool = _chartKind == ChartKind.tracks
            ? <Track>[for (final e in view.topTracks) e.track]
            : <Track>[for (final a in view.topAlbums) ?a.leadTrack];
        return _playableTopBar(guard, s, scope: ('charts', region, _chartKind), pool: pool);
      }(),
      _RouteKind.album => () {
        final albumId = entry.destination.$2!;
        final album = _resolveAlbum(view, albumId);
        final remoteDetail = _remoteDetails[albumId]?.detail;
        final tracks = _tracksForAlbumRoute(view, albumId);
        final discs = _albumDiscs(tracks);
        final selectedDisc = _effectiveSelectedDisc(entry, discs);
        final pool = selectedDisc == null
            ? tracks
            : [
                for (final track in tracks)
                  if (_trackDisc(track) == selectedDisc) track,
              ];
        final artworkAsset =
            remoteDetail?.artworkAsset ??
            (album != null ? album.artworkAsset : entry.fallback?.artworkAsset);
        return _playableTopBar(
          guard,
          s,
          scope: ('album', albumId, region, selectedDisc, album != null || remoteDetail != null),
          pool: pool,
          solid: artworkAsset != null ? _solidFor(entry) : null,
        );
      }(),
      _RouteKind.artist => () {
        final artistId = entry.destination.$2!;
        final artist = _resolveArtist(view, artistId);
        final remoteDetail = _remoteDetails[artistId]?.detail;
        final tracks = _tracksForArtistRoute(view, artistId);
        return _playableTopBar(
          guard,
          s,
          scope: ('artist', artistId, region, artist != null || remoteDetail != null),
          pool: tracks,
        );
      }(),
    };
  }

  TopBarSpec _playableTopBar(
    _Guard guard,
    Strings s, {
    required Object scope,
    required List<Track> pool,
    ValueListenable<double>? solid,
  }) {
    final current = widget.current;
    final playing = widget.playing;
    final playbackIdentity = widget.playbackIdentity;
    final play = widget.play;
    final lead = pool.firstOrNull;
    final leadPlay = lead != null ? guard.playback(play(lead)) : null;
    final leadActive = lead != null && playing && current?.id == lead.id;
    final excludedId = playing ? current?.id : null;
    final canShuffle = leadPlay != null && pool.any((t) => t.id != excludedId);
    final shuffleAction = !canShuffle
        ? null
        : guard.playback(() {
            final pick = _catalog.shuffleFrom(pool, excludingTrackId: excludedId);
            if (pick != null) play(pick)?.call();
          });
    return TopBarSpec.playable(
      s,
      onBack: guard.bind(pop),
      playbackIdentity: playbackIdentity,
      scope: scope,
      leadId: lead?.id,
      leadActive: leadActive,
      excludedId: excludedId,
      leadPlay: leadPlay,
      shuffleAction: shuffleAction,
      solid: solid,
    );
  }

  void _open(_Destination destination, ScrollController scroll, {MusicDestination? fallback}) {
    if (_routes.last.destination == destination) {
      _scrollToTop(scroll);
      return;
    }
    final index = _routes.indexWhere((page) => page.destination == destination);
    if (index >= 0) {
      _popTo(index + 1);
      return;
    }
    _change(() {
      if (_routes.length == _maxStackDepth) {
        _routes.removeAt(1);
        _pruneRouteSelectedDiscs();
      }
      if (destination == _chartsRoute) _chartKind = ChartKind.tracks;
      if (destination == _releasesRoute) _releaseFilter = const ReleaseFilter.all();
      _routes.add(_ExploreRoute(destination, fallback: fallback));
      _setHubDisplayed(false);
    });
    _schedulePruneRouteSolids();
  }

  bool pop() {
    if (!_canPop) return false;
    _popTo(_routes.length - 1);
    return true;
  }

  void popToRootOrScrollTop() {
    if (_canPop) {
      _popTo(1);
    } else if (_hub.currentContext case final context?) {
      _scrollToTop(PrimaryScrollController.of(context));
    }
  }

  void _scrollToTop(ScrollController scroll) {
    cancelPointers();
    if (!scroll.hasClients || scroll.offset == 0) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      scroll.jumpTo(0);
    } else {
      scroll.animateTo(0, duration: Durations.medium2, curve: Easing.standard);
    }
  }

  @override
  Widget build(BuildContext context) {
    final top = _routes.last;
    final generation = _generation;
    final playback = (widget.playbackIdentity, widget.current?.id, widget.playing);
    _Guard guardFor(_ExploreRoute route) => _Guard(
      () =>
          mounted &&
          widget.isActive() &&
          route == _routes.last &&
          identical(generation, _generation),
      () => playback == (widget.playbackIdentity, widget.current?.id, widget.playing),
    );

    final navigator = _ExploreView(
      active: widget.isActive() ? top : null,
      buildPage: (route, scroll) => _page(route, scroll, guardFor(route)),
      child: Navigator(
        key: _navigator,
        // Keep keyboard focus on the destination that opened Explore.
        requestFocus: false,
        pages: List.of(_routes),
        onDidRemovePage: (page) {
          if (page == _routes.last) pop();
        },
      ),
    );
    return _pointers.listen(
      widget.builder(
        navigator,
        widget.isActive() && _canPop ? _buildTopBar(context, guardFor(top)) : null,
      ),
    );
  }

  Widget _page(_ExploreRoute entry, ScrollController scroll, _Guard guard) {
    final region = _effectiveRegion;
    final view = _catalog.forRegion(region);
    final s = Strings.of(context);
    final rankedGenres = _ranker.ranked;
    void open(_Destination destination, {MusicDestination? fallback}) {
      if (guard.valid()) _open(destination, scroll, fallback: fallback);
    }

    void openCategory(String id) {
      if (!guard.valid()) return;
      final category = view.categoriesById[id];
      open((_RouteKind.category, id));
      if (category != null && category.hasDrillDown) {
        _loadCategoryDrillDown(category);
      }
    }

    final hostSource = _hostSource;
    final drilledCategory = entry.destination.$1 == _RouteKind.category
        ? _categoryDrillDowns[entry.destination.$2!]?.category
        : null;

    ExploreAlbum? drilledAlbum(String id) {
      final category = drilledCategory;
      if (category == null) return null;
      for (final album in category.albums) {
        if (album.id == id) return album;
      }
      return null;
    }

    ExploreArtist? drilledArtist(String id) {
      final category = drilledCategory;
      if (category == null) return null;
      for (final artist in category.artists) {
        if (artist.id == id) return artist;
      }
      return null;
    }

    void openArtist(String id) {
      if (!guard.valid()) return;
      final remoteRef = hostSource?.remoteRefForCollection(id);
      // Drilled rows live outside the root view. Without an exact provider ref,
      // a synthetic row must not fabricate a parent collection destination.
      final artist = _resolveArtist(view, id) ?? (remoteRef != null ? drilledArtist(id) : null);
      if (artist == null && remoteRef == null) return;
      final fallback = artist != null
          ? _artistDestination(artist)
          : MusicDestination(id: id, title: s.destinationArtist, artist: true, liked: false);
      _open((_RouteKind.artist, id), scroll, fallback: fallback);
      if (remoteRef != null) {
        _loadRemoteDetail(id, remoteRef);
      }
    }

    void openAlbum(String id) {
      if (!guard.valid()) return;
      final remoteRef = hostSource?.remoteRefForCollection(id);
      if (remoteRef != null && remoteRef.kind == HostCatalogItemKind.artist) {
        openArtist(id);
        return;
      }
      final trackRef = hostSource?.remoteRefForTrack(id);
      final album =
          _resolveAlbum(view, id) ??
          (remoteRef != null || trackRef != null ? drilledAlbum(id) : null);
      if (hostSource != null && remoteRef == null && trackRef != null) {
        final lead = album?.leadTrack;
        if (lead != null) {
          guard.playback(widget.play(lead))?.call();
          return;
        }
      }
      if (album == null && remoteRef == null) return;
      final fallback = album != null
          ? _albumDestination(s, album)
          : MusicDestination(id: id, title: s.kindAlbum, artist: false, liked: false);
      _open((_RouteKind.album, id), scroll, fallback: fallback);
      if (remoteRef != null) {
        _loadRemoteDetail(id, remoteRef);
      }
    }

    void changeRegion(ExploreRegion next) {
      if (guard.valid() && _effectiveRegion != next) {
        _change(() {
          _regionChosen = true;
          _region = _catalog.resolveRegion(next);
          _pruneInvalidDiscSelections();
        });
      }
    }

    late final actions = TrackActions(
      current: widget.current,
      playbackIdentity: widget.playbackIdentity,
      playing: widget.playing,
      play: (track) => guard.playback(widget.play(track)),
      favorite: (track) => guard.playback(widget.favorite(track)),
    );
    TrackActions actionsFor({required bool unavailable}) => unavailable
        ? TrackActions(
            current: widget.current,
            playbackIdentity: widget.playbackIdentity,
            playing: widget.playing,
            play: (_) => null,
            favorite: (_) => null,
          )
        : actions;
    return switch (entry.destination) {
      (_RouteKind.hub, _) => ExploreHub.actions(
        key: _hub,
        scroll: scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenres: rankedGenres,
        actions: actions,
        onOpenCategory: openCategory,
        onOpenMoodsGenres: () => open(_moodsGenresRoute),
        onOpenReleases: () => open(_releasesRoute),
        onOpenCharts: () => open(_chartsRoute),
        onOpenAlbum: openAlbum,
        region: region,
        onRegionChanged: changeRegion,
        onOpenSources: widget.onOpenSources,
        loading: hostSource != null && (_hostLoading || !hostSource.isLoaded),
        failed: hostSource != null && hostSource.lastError != null,
        onRetry: hostSource != null ? _retryHostCatalog : null,
      ),
      (_RouteKind.moodsGenres, _) => MoodsGenresPage(
        scroll: scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenreIds: rankedGenres,
        onOpenCategory: openCategory,
        region: region,
        onRegionChanged: changeRegion,
      ),
      (_RouteKind.category, final categoryId) => () {
        final baseCategory = view.categoriesById[categoryId!];
        final drillDown = _categoryDrillDowns[categoryId];
        final drilledCategory = drillDown?.category;
        // When the base category supports drill-down but no content is loaded
        // yet, surface loading/error states instead of an empty page.
        final needsDrillDown =
            baseCategory != null &&
            baseCategory.hasDrillDown &&
            drilledCategory == null &&
            (baseCategory.tracks.isEmpty &&
                baseCategory.albums.isEmpty &&
                baseCategory.artists.isEmpty);
        final retryCategory = needsDrillDown ? baseCategory : null;
        return GenrePage.actions(
          scroll: scroll,
          header: widget.header,
          catalog: _catalog,
          categoryId: categoryId,
          actions: actions,
          onOpenCategory: openCategory,
          onOpenAlbum: openAlbum,
          onOpenArtist: openArtist,
          region: region,
          onRegionChanged: changeRegion,
          drillDownCategory: drilledCategory,
          drillDownLoading: needsDrillDown && (drillDown?.loading ?? false),
          drillDownErrorKind: needsDrillDown ? drillDown?.errorKind : null,
          onRetryDrillDown: retryCategory != null
              ? () => _loadCategoryDrillDown(retryCategory, force: true)
              : null,
        );
      }(),
      (_RouteKind.releases, _) => ReleasesPage.actions(
        scroll: scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenres: rankedGenres,
        actions: actions,
        onOpenAlbum: openAlbum,
        onOpenArtist: openArtist,
        filter: view.resolveFilter(_releaseFilter),
        onFilterChanged: (next) {
          if (guard.valid() && _releaseFilter != next) _change(() => _releaseFilter = next);
        },
        region: region,
        onRegionChanged: changeRegion,
      ),
      (_RouteKind.charts, _) => ChartsPage.actions(
        scroll: scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenres: rankedGenres,
        actions: actions,
        onOpenCategory: openCategory,
        onOpenAlbum: openAlbum,
        region: region,
        kind: _chartKind,
        onRegionChanged: changeRegion,
        onKindChanged: (next) {
          if (guard.valid() && _chartKind != next) _change(() => _chartKind = next);
        },
      ),
      (_RouteKind.album, final albumId) => () {
        final album = _resolveAlbum(view, albumId!);
        final remoteRef = hostSource?.remoteRefForCollection(albumId);
        final remoteState = remoteRef != null ? _remoteDetails[albumId] : null;
        final remoteDetail = remoteState?.detail;
        final tracks = _tracksForAlbumRoute(view, albumId);
        final loading = remoteState?.loading ?? false;
        final failed = remoteRef != null ? (remoteState?.failed ?? false) : album == null;
        final unavailable = !loading && failed && tracks.isEmpty;
        final discs = unavailable ? const <int>[] : _albumDiscs(tracks);
        final selectedDisc = unavailable ? null : _effectiveSelectedDisc(entry, discs);
        final cleanDetailSubtitle = remoteDetail != null
            ? _cleanSubtitle(remoteDetail.subtitle, remoteDetail.providerName)
            : '';
        final fallbackAlbumArtist = album?.artist ?? '';
        final destination = remoteDetail != null
            ? MusicDestination(
                id: albumId,
                title: remoteDetail.title,
                artist: false,
                liked: false,
                subtitle: cleanDetailSubtitle.isNotEmpty
                    ? cleanDetailSubtitle
                    : (fallbackAlbumArtist.isNotEmpty ? fallbackAlbumArtist : null),
                artworkAsset: remoteDetail.artworkAsset ?? album?.artworkAsset,
              )
            : album != null
            ? _albumDestination(s, album)
            : (entry.fallback ??
                  MusicDestination(id: albumId, title: s.kindAlbum, artist: false, liked: false));
        return DestinationDetail(
          key: PageStorageKey(('music', 'explore', 'album', albumId)),
          destination: destination,
          tracks: tracks,
          discs: unavailable ? null : discs,
          selectedDisc: selectedDisc,
          onDiscChanged: unavailable
              ? null
              : (next) {
                  if (!guard.valid()) return;
                  if (next != null && !discs.contains(next)) return;
                  if (_effectiveSelectedDisc(entry, discs) == next) return;
                  _change(() {
                    if (next == null) {
                      _routeSelectedDiscs.remove(entry);
                    } else {
                      _routeSelectedDiscs[entry] = next;
                    }
                  });
                },
          actions: actionsFor(unavailable: unavailable),
          header: widget.header,
          scroll: scroll,
          topBarSolid: destination.artworkAsset != null ? _solidFor(entry) : null,
          onFavorite: null,
          onLoadMore: null,
          loading: loading,
          failed: failed,
          onRetry: remoteRef != null
              ? () => _loadRemoteDetail(albumId, remoteRef, force: true)
              : null,
        );
      }(),
      (_RouteKind.artist, final artistId) => () {
        final artist = _resolveArtist(view, artistId!);
        final remoteRef = hostSource?.remoteRefForCollection(artistId);
        final remoteState = remoteRef != null ? _remoteDetails[artistId] : null;
        final remoteDetail = remoteState?.detail;
        final tracks = _tracksForArtistRoute(view, artistId);
        final loading = remoteState?.loading ?? false;
        final failed = remoteRef != null ? (remoteState?.failed ?? false) : artist == null;
        final unavailable = !loading && failed && tracks.isEmpty;
        final cleanArtistSubtitle = remoteDetail != null
            ? _cleanSubtitle(remoteDetail.subtitle, remoteDetail.providerName)
            : '';
        final destination = remoteDetail != null
            ? MusicDestination(
                id: artistId,
                title: remoteDetail.title,
                artist: true,
                liked: false,
                subtitle: cleanArtistSubtitle.isNotEmpty ? cleanArtistSubtitle : null,
                artworkAsset: remoteDetail.artworkAsset ?? artist?.artworkAsset,
              )
            : artist != null
            ? _artistDestination(artist)
            : (entry.fallback ??
                  MusicDestination(
                    id: artistId,
                    title: s.destinationArtist,
                    artist: true,
                    liked: false,
                  ));
        return DestinationDetail(
          key: PageStorageKey(('music', 'explore', 'artist', artistId)),
          destination: destination,
          tracks: tracks,
          actions: actionsFor(unavailable: unavailable),
          header: widget.header,
          scroll: scroll,
          onFavorite: null,
          onLoadMore: null,
          loading: loading,
          failed: failed,
          onRetry: remoteRef != null
              ? () => _loadRemoteDetail(artistId, remoteRef, force: true)
              : null,
        );
      }(),
    };
  }
}

final class _RemoteDetailState {
  const _RemoteDetailState({this.loading = false, this.failed = false, this.detail});

  final bool loading;
  final bool failed;
  final HostCatalogDetail? detail;
}

/// State of a wire-1.2 category drill-down load (`catalogCategory`).
///
/// [category] is the [ExploreCategory] built from the loaded
/// [HostCatalogCategoryPage] shelves; [errorKind] classifies surfaced domain
/// errors (`rate_limited`, `transient`/`BROWSE_TOO_LARGE`) for the retry UX.
final class _CategoryDrillDownState {
  const _CategoryDrillDownState({this.loading = false, this.category, this.errorKind});

  final bool loading;
  final ExploreCategory? category;
  final ExploreCategoryErrorKind? errorKind;
}

/// Bind at render time so even a deferred action factory keeps its original generation.
final class _Guard {
  const _Guard(this.valid, this._samePlayback);

  final bool Function() valid, _samePlayback;

  VoidCallback bind(VoidCallback action) => () {
    if (valid()) action();
  };

  VoidCallback? playback(VoidCallback? action) => action == null
      ? null
      : () {
          if (valid() && _samePlayback()) action();
        };
}
