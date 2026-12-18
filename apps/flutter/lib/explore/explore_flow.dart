import 'package:material_ui/material_ui.dart';

import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/top_bar.dart';
import 'charts_page.dart';
import 'explore_hub.dart';
import 'explore_model.dart';
import 'genre_page.dart';
import 'genre_ranker.dart';
import 'moods_genres_page.dart';
import 'releases_page.dart';

enum _RouteKind { hub, category, moodsGenres, releases, charts }

typedef _Destination = (_RouteKind kind, String? categoryId);

const _Destination _hubRoute = (_RouteKind.hub, null);
const _Destination _moodsGenresRoute = (_RouteKind.moodsGenres, null);
const _Destination _releasesRoute = (_RouteKind.releases, null);
const _Destination _chartsRoute = (_RouteKind.charts, null);

/// Page identity lasts until removal, even when a destination is revisited later.
final class _ExploreRoute extends Page<void> {
  _ExploreRoute(this.destination) : super(key: UniqueKey());

  final _Destination destination;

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

  @override
  State<ExploreFlow> createState() => ExploreFlowState();
}

class ExploreFlowState extends State<ExploreFlow> {
  static const _maxStackDepth = 8;

  late CachedExploreRepository _repository = CachedExploreRepository(source: widget.catalogSource);
  final _navigator = GlobalKey<NavigatorState>();
  final _hub = GlobalKey();
  final _routes = [_ExploreRoute(_hubRoute)];
  final _pointers = PagePointers();
  ChartKind _chartKind = ChartKind.tracks;
  ReleaseFilter _releaseFilter = const ReleaseFilter.all();
  Object _generation = Object();

  late ExploreCatalog _catalog;
  late GenreRanker _ranker;
  late List<Track> _syncedTracks;
  late int _syncedTrackCount;
  ExploreRegion _region = ExploreRegion.france;
  bool _displayed = false;
  late bool _wasActive;

  ExploreRegion get _effectiveRegion => _catalog.resolveRegion(_region);
  bool get _canPop => _routes.length > 1;
  bool get _isHubDisplayed => widget.isActive() && !_canPop && _catalog.tracks.isNotEmpty;

  @visibleForTesting
  List<String> get rankedGenres => _ranker.ranked;

  void _setHubDisplayed(bool displayed) {
    _displayed = displayed;
    _ranker.setDisplayed(displayed);
  }

  void cancelPointers() => _pointers.cancel();

  void _syncCatalogAndFavorites({required bool frozen}) {
    final result = _repository.syncCatalog(widget.tracks);
    _syncedTracks = widget.tracks;
    _syncedTrackCount = widget.tracks.length;
    if (result.catalogChanged) {
      _generation = Object();
      cancelPointers();
      _catalog = result.catalog;
      _region = _catalog.resolveRegion(_region);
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
    _region = _catalog.defaultRegion;
    _syncedTracks = widget.tracks;
    _syncedTrackCount = widget.tracks.length;
    _ranker = GenreRanker(_catalog.genreIds);
    _syncFavorites(frozen: false);
    _observePlayback();
    _ranker.commitPending();
    _setHubDisplayed(_isHubDisplayed);
  }

  @override
  void didUpdateWidget(covariant ExploreFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.catalogSource != widget.catalogSource) {
      _repository = CachedExploreRepository(source: widget.catalogSource);
    }

    final wasDisplayed = _displayed;
    final tracksListChanged =
        !identical(widget.tracks, _syncedTracks) || widget.tracks.length != _syncedTrackCount;

    // Both widgets can read the same live shell state through isActive.
    final active = widget.isActive();
    if (_wasActive && !active) cancelPointers();
    _wasActive = active;
    if (!active) {
      // Keep playback ranking accurate if a newly added track starts playing
      // while Explore is hidden, without scanning unchanged catalogs.
      if (tracksListChanged &&
          widget.playing &&
          widget.current != null &&
          _catalog.primaryGenreIdForTrack(widget.current!.id) == null) {
        _syncCatalogAndFavorites(frozen: false);
      }
      _observePlayback();
      _setHubDisplayed(false);
      return;
    }

    // Always synchronize cached catalog & in-place Track.liked mutations while
    // active, even if playback or chrome changed in the same host rebuild.
    _syncCatalogAndFavorites(frozen: wasDisplayed);
    _observePlayback();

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
    _change(() => _routes.length = length);
    if (length == 1) {
      // Include playback delivered during this frame before freezing the hub.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _setHubDisplayed(_isHubDisplayed);
      });
    }
  }

  TopBarSpec? _buildTopBar(BuildContext context, _Guard guard) {
    final entry = _routes.last;
    final region = _effectiveRegion;
    final s = Strings.of(context);
    return switch (entry.destination.$1) {
      _RouteKind.hub => null,
      _RouteKind.moodsGenres => TopBarSpec(onBack: guard.bind(pop)),
      _RouteKind.category => _playableTopBar(
        guard,
        s,
        scope: ('category', entry.destination.$2, region),
        pool:
            _catalog.categoryFor(entry.destination.$2!, region: region)?.tracks ?? const <Track>[],
      ),
      _RouteKind.releases => () {
        final filter = _catalog.resolveFilter(_releaseFilter, region);
        final singles = _catalog.filteredSingles(filter, region: region);
        final pool = singles.isNotEmpty
            ? singles
            : <Track>[
                for (final a in _catalog.filteredAlbums(filter, region: region)) ?a.leadTrack,
              ];
        return _playableTopBar(guard, s, scope: ('releases', filter, region), pool: pool);
      }(),
      _RouteKind.charts => () {
        final List<Track> pool = _chartKind == ChartKind.tracks
            ? <Track>[for (final e in _catalog.topTracksFor(region)) e.track]
            : <Track>[for (final a in _catalog.topAlbumsFor(region)) ?a.leadTrack];
        return _playableTopBar(guard, s, scope: ('charts', region, _chartKind), pool: pool);
      }(),
    };
  }

  TopBarSpec _playableTopBar(
    _Guard guard,
    Strings s, {
    required Object scope,
    required List<Track> pool,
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
    return TopBarSpec(
      onBack: guard.bind(pop),
      trailingActions: [
        TopBarIconAction(
          key: const ValueKey('top-bar-play'),
          tooltip: leadActive ? s.pause : s.listen,
          icon: leadActive ? Icons.pause_rounded : Icons.play_arrow_rounded,
          actionIdentity: lead != null
              ? (playbackIdentity, 'top-bar-play', scope, lead.id, leadActive)
              : (playbackIdentity, 'top-bar-play', scope),
          onPressed: leadPlay,
        ),
        TopBarIconAction(
          key: const ValueKey('top-bar-shuffle'),
          tooltip: s.shufflePlay,
          icon: Icons.shuffle_rounded,
          actionIdentity: (playbackIdentity, 'top-bar-shuffle', scope, excludedId),
          onPressed: shuffleAction,
        ),
      ],
    );
  }

  void _open(_Destination destination, ScrollController scroll) {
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
      if (_routes.length == _maxStackDepth) _routes.removeAt(1);
      if (destination == _chartsRoute) _chartKind = ChartKind.tracks;
      if (destination == _releasesRoute) _releaseFilter = const ReleaseFilter.all();
      _routes.add(_ExploreRoute(destination));
      _setHubDisplayed(false);
    });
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
    final rankedGenres = _ranker.ranked;
    void open(_Destination destination) {
      if (guard.valid()) _open(destination, scroll);
    }

    void openCategory(String id) => open((_RouteKind.category, id));
    void changeRegion(ExploreRegion next) {
      if (guard.valid() && region != next) _change(() => _region = _catalog.resolveRegion(next));
    }

    late final actions = TrackActions(
      current: widget.current,
      playbackIdentity: widget.playbackIdentity,
      playing: widget.playing,
      play: (track) => guard.playback(widget.play(track)),
      favorite: (track) => guard.playback(widget.favorite(track)),
    );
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
        region: region,
        onRegionChanged: changeRegion,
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
      (_RouteKind.category, final categoryId) => GenrePage.actions(
        scroll: scroll,
        header: widget.header,
        catalog: _catalog,
        categoryId: categoryId!,
        actions: actions,
        onOpenCategory: openCategory,
        region: region,
        onRegionChanged: changeRegion,
      ),
      (_RouteKind.releases, _) => ReleasesPage.actions(
        scroll: scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenres: rankedGenres,
        actions: actions,
        filter: _catalog.resolveFilter(_releaseFilter, region),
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
        region: region,
        kind: _chartKind,
        onRegionChanged: changeRegion,
        onKindChanged: (next) {
          if (guard.valid() && _chartKind != next) _change(() => _chartKind = next);
        },
      ),
    };
  }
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
