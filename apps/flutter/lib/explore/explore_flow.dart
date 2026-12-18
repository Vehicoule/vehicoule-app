import 'package:material_ui/material_ui.dart';

import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/retained_page.dart';
import '../ui/top_bar.dart';
import 'charts_page.dart';
import 'explore_hub.dart';
import 'explore_model.dart';
import 'genre_page.dart';
import 'genre_ranker.dart';
import 'moods_genres_page.dart';
import 'releases_page.dart';

/// Controls the nested navigation stack inside [ExploreFlow].
class ExploreFlowController extends ChangeNotifier {
  ExploreFlowState? _state;
  bool _disposed = false;

  /// Whether a sub-page is currently pushed above [ExploreHub].
  bool get canPop => _state?._canPop ?? false;

  /// Alias for [canPop] used by the shell to toggle the compact header.
  bool get isSubpage => canPop;

  /// Identity key of the active top route entry in [ExploreFlow].
  Key? get topRouteKey => _state?._entries.last.key;

  /// Builds the pinned floating top-bar descriptor for the active sub-page, or
  /// `null` when [ExploreHub] is at the top of the stack.
  TopBarOverride? buildTopBar(
    BuildContext context, {
    required Track? current,
    required bool playing,
    required Object? playbackIdentity,
    required VoidCallback? Function(Track) play,
  }) => _state?._buildTopBar(
    context,
    current: current,
    playing: playing,
    playbackIdentity: playbackIdentity,
    play: play,
  );

  /// Cancel held gestures immediately, before the next shell build.
  void cancelPointers() => _state?._cancelPointers();

  /// Pops the top sub-page if one is active; returns `false` at [ExploreHub].
  bool pop() => _state?._pop() ?? false;

  /// Pops all sub-pages back to [ExploreHub], or scrolls the hub to the top.
  void popToRootOrScrollTop() => _state?._popToRootOrScrollTop();

  void _attach(ExploreFlowState state) {
    _state = state;
  }

  void _detach(ExploreFlowState state) {
    if (identical(_state, state)) _state = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _state = null;
    super.dispose();
  }
}

enum _RouteKind { hub, category, moodsGenres, releases, charts }

typedef _ExploreRoute = (_RouteKind kind, String? categoryId);

const _ExploreRoute _hubRoute = (_RouteKind.hub, null);
const _ExploreRoute _moodsGenresRoute = (_RouteKind.moodsGenres, null);
const _ExploreRoute _releasesRoute = (_RouteKind.releases, null);
const _ExploreRoute _chartsRoute = (_RouteKind.charts, null);

final class _RouteEntry {
  _RouteEntry(this.route)
    : key = UniqueKey(),
      scroll = ScrollController(),
      pointers = PagePointers();

  final _ExploreRoute route;
  final Key key;
  final ScrollController scroll;
  final PagePointers pointers;
  ChartKind chartKind = ChartKind.tracks;
  ReleaseFilter releaseFilter = const ReleaseFilter.all();

  void dispose() {
    pointers.cancel();
    scroll.dispose();
  }
}

/// Hosts the Music Explore hub and its nested calm-canvas sub-pages.
class ExploreFlow extends StatefulWidget {
  const ExploreFlow({
    super.key,
    this.controller,
    this.catalogSource,
    required this.header,
    required this.active,
    required this.tracks,
    required this.current,
    this.playbackIdentity,
    required this.playing,
    required this.play,
    required this.favorite,
  });

  final ExploreFlowController? controller;
  final ExploreCatalogSource? catalogSource;
  final double header;
  final bool active;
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
  final _entries = <_RouteEntry>[_RouteEntry(_hubRoute)];

  late ExploreCatalog _catalog;
  late GenreRanker _ranker;
  late List<Track> _syncedTracks;
  late int _syncedTrackCount;
  ExploreRegion _region = ExploreRegion.france;
  int _likedRevision = 0;
  int _catalogRevision = 0;
  bool _displayed = false;
  bool _disableAnimations = false;

  ExploreRegion get _effectiveRegion => _catalog.resolveRegion(_region);
  bool get _canPop => _entries.length > 1;
  bool get _isHubDisplayed => widget.active && !_canPop && _catalog.tracks.isNotEmpty;

  @visibleForTesting
  List<String> get rankedGenres => _ranker.ranked;

  void _setHubDisplayed(bool displayed) {
    _displayed = displayed;
    _ranker.setDisplayed(displayed);
  }

  void _cancelPointers() {
    for (final entry in _entries) {
      entry.pointers.cancel();
    }
  }

  bool _syncCatalogAndFavorites({required bool frozen}) {
    final result = _repository.syncCatalog(widget.tracks);
    _syncedTracks = widget.tracks;
    _syncedTrackCount = widget.tracks.length;
    if (result.catalogChanged) {
      _catalogRevision++;
      _catalog = result.catalog;
      _region = _catalog.resolveRegion(_region);
      _ranker.syncCatalogOrder(_catalog.genreIds, frozen: frozen);
    }
    if (result.catalogChanged || result.likedChanged) {
      _likedRevision++;
      _syncFavorites(frozen: frozen);
    }
    return result.catalogChanged;
  }

  @override
  void initState() {
    super.initState();
    _catalog = _repository.getCatalog(widget.tracks);
    _region = _catalog.defaultRegion;
    _syncedTracks = widget.tracks;
    _syncedTrackCount = widget.tracks.length;
    _ranker = GenreRanker(_catalog.genreIds);
    _syncFavorites(frozen: false);
    _observePlayback();
    _ranker.commitPending();
    _setHubDisplayed(_isHubDisplayed);
    widget.controller?._attach(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  @override
  void didUpdateWidget(covariant ExploreFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (oldWidget.catalogSource != widget.catalogSource) {
      _repository = CachedExploreRepository(source: widget.catalogSource);
    }

    if (oldWidget.active && !widget.active) _cancelPointers();

    final wasDisplayed = _displayed;
    final tracksListChanged =
        !identical(widget.tracks, _syncedTracks) || widget.tracks.length != _syncedTrackCount;

    if (!widget.active) {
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
    final catalogChanged = _syncCatalogAndFavorites(frozen: wasDisplayed);
    _observePlayback();

    final nextDisplayed = _isHubDisplayed;
    if (!wasDisplayed && nextDisplayed) {
      _ranker.commitPending();
    }
    _setHubDisplayed(nextDisplayed);

    final topKind = _entries.last.route.$1;
    if (catalogChanged &&
        _canPop &&
        (topKind == _RouteKind.category ||
            topKind == _RouteKind.releases ||
            topKind == _RouteKind.charts)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.controller?._notify();
      });
    }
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

  @override
  void dispose() {
    widget.controller?._detach(this);
    for (final entry in _entries) {
      entry.dispose();
    }
    super.dispose();
  }

  bool _isCurrent(_RouteEntry entry) => mounted && widget.active && identical(_entries.last, entry);

  VoidCallback? _guardAction(_RouteEntry entry, VoidCallback? action) {
    if (action == null) return null;
    final revision = _catalogRevision;
    return () {
      if (_isCurrent(entry) && _catalogRevision == revision) action();
    };
  }

  VoidCallback? Function(Track) _playFor(_RouteEntry entry) =>
      (track) => _guardAction(entry, widget.play(track));

  VoidCallback? Function(Track) _favoriteFor(_RouteEntry entry) =>
      (track) => _guardAction(entry, widget.favorite(track));

  void _back(_RouteEntry entry) {
    if (_isCurrent(entry)) _pop();
  }

  void _setRegion(_RouteEntry entry, ExploreRegion next) {
    final resolved = _catalog.resolveRegion(next);
    if (!_isCurrent(entry) || _effectiveRegion == resolved) return;
    setState(() => _region = resolved);
    widget.controller?._notify();
  }

  void _setChartsKind(_RouteEntry entry, ChartKind next) {
    if (!_isCurrent(entry) || entry.chartKind == next) return;
    setState(() => entry.chartKind = next);
    widget.controller?._notify();
  }

  void _setReleaseFilter(_RouteEntry entry, ReleaseFilter next) {
    if (!_isCurrent(entry) || entry.releaseFilter == next) return;
    setState(() => entry.releaseFilter = next);
    widget.controller?._notify();
  }

  ReleaseFilter _resolveReleaseFilter(ReleaseFilter filter) =>
      _catalog.resolveFilter(filter, _effectiveRegion);

  TopBarOverride? _buildTopBar(
    BuildContext context, {
    required Track? current,
    required bool playing,
    required Object? playbackIdentity,
    required VoidCallback? Function(Track) play,
  }) {
    if (!_canPop) return null;
    final entry = _entries.last;
    final region = _effectiveRegion;
    final s = Strings.of(context);
    return switch (entry.route.$1) {
      _RouteKind.hub => null,
      _RouteKind.moodsGenres => TopBarOverride(onBack: () => _back(entry)),
      _RouteKind.category => _playableTopBar(
        entry,
        s,
        scope: ('category', entry.route.$2, region),
        pool: _catalog.categoryFor(entry.route.$2!, region: region)?.tracks ?? const <Track>[],
        current: current,
        playing: playing,
        playbackIdentity: playbackIdentity,
        play: play,
      ),
      _RouteKind.releases => () {
        final filter = _resolveReleaseFilter(entry.releaseFilter);
        final singles = _catalog.filteredSingles(filter, region: region);
        final pool = singles.isNotEmpty
            ? singles
            : <Track>[
                for (final a in _catalog.filteredAlbums(filter, region: region)) ?a.leadTrack,
              ];
        return _playableTopBar(
          entry,
          s,
          scope: ('releases', filter, region),
          pool: pool,
          current: current,
          playing: playing,
          playbackIdentity: playbackIdentity,
          play: play,
        );
      }(),
      _RouteKind.charts => () {
        final List<Track> pool = entry.chartKind == ChartKind.tracks
            ? <Track>[for (final e in _catalog.topTracksFor(region)) e.track]
            : <Track>[for (final a in _catalog.topAlbumsFor(region)) ?a.leadTrack];
        return _playableTopBar(
          entry,
          s,
          scope: ('charts', region, entry.chartKind),
          pool: pool,
          current: current,
          playing: playing,
          playbackIdentity: playbackIdentity,
          play: play,
        );
      }(),
    };
  }

  TopBarOverride _playableTopBar(
    _RouteEntry entry,
    Strings s, {
    required Object scope,
    required List<Track> pool,
    required Track? current,
    required bool playing,
    required Object? playbackIdentity,
    required VoidCallback? Function(Track) play,
  }) {
    final lead = pool.firstOrNull;
    final leadPlay = lead != null ? _guardAction(entry, play(lead)) : null;
    final leadActive = lead != null && playing && current?.id == lead.id;
    final excludedId = playing ? current?.id : null;
    final canShuffle = leadPlay != null && pool.any((t) => t.id != excludedId);
    final shuffleAction = !canShuffle
        ? null
        : _guardAction(entry, () {
            final pick = _catalog.shuffleFrom(pool, excludingTrackId: excludedId);
            if (pick != null) play(pick)?.call();
          });
    return TopBarOverride(
      onBack: () => _back(entry),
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

  void _disposeLater(List<_RouteEntry> removed) {
    if (removed.isEmpty) return;
    // Scrollables detach during frame finalization, after this state change.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final entry in removed) {
        entry.dispose();
      }
    });
  }

  void _push(_RouteEntry entry, _ExploreRoute route) {
    if (!_isCurrent(entry)) return;
    if (_entries.last.route == route) {
      _scrollEntryToTop(_entries.last);
      return;
    }
    final existing = _entries.indexWhere((e) => e.route == route);
    if (existing >= 0) {
      _popToLength(existing + 1);
      return;
    }
    _cancelPointers();
    final evicted = <_RouteEntry>[];
    setState(() {
      if (_entries.length >= _maxStackDepth) {
        evicted.add(_entries.removeAt(1));
      }
      _entries.add(_RouteEntry(route));
    });
    _setHubDisplayed(false);
    _disposeLater(evicted);
    widget.controller?._notify();
  }

  bool _pop() {
    if (!_canPop) return false;
    _popToLength(_entries.length - 1);
    return true;
  }

  void _popToRootOrScrollTop() {
    if (_canPop) {
      _popToLength(1);
    } else {
      _scrollEntryToTop(_entries.first);
    }
  }

  void _popToLength(int length) {
    _cancelPointers();
    final removed = _entries.sublist(length);
    setState(() {
      _entries.length = length;
    });
    if (!_canPop) {
      _ranker.commitPending();
      // Wait for frame finalization before re-freezing so playback updates
      // delivered in the same frame as returning to the hub are included.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _setHubDisplayed(_isHubDisplayed);
      });
    }
    _disposeLater(removed);
    widget.controller?._notify();
  }

  void _scrollEntryToTop(_RouteEntry entry) {
    _cancelPointers();
    final scroll = entry.scroll;
    if (!scroll.hasClients || scroll.offset == 0) return;
    if (_disableAnimations) {
      scroll.jumpTo(0);
    } else {
      scroll.animateTo(0, duration: Durations.medium2, curve: Easing.standard);
    }
  }

  Object _pageInputs(_RouteEntry entry, List<String> rankedGenres) {
    final base = (widget.header, _effectiveRegion, _catalog);
    if (entry.route.$1 == _RouteKind.moodsGenres) return (base, rankedGenres);
    final playback = (
      _likedRevision,
      widget.current?.id,
      widget.current?.liked,
      widget.playbackIdentity,
      widget.playing,
      widget.play,
      widget.favorite,
    );
    final detail = switch (entry.route) {
      (_RouteKind.category, final id) => id,
      (_RouteKind.releases, _) => (rankedGenres, _resolveReleaseFilter(entry.releaseFilter)),
      (_RouteKind.charts, _) => (rankedGenres, entry.chartKind),
      _ => rankedGenres,
    };
    return (base, playback, detail);
  }

  @override
  Widget build(BuildContext context) {
    final rankedGenres = _ranker.ranked;
    final topIndex = _entries.length - 1;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (var i = 0; i < _entries.length; i++)
          _RetainedRouteLayer(
            key: _entries[i].key,
            visible: i == topIndex,
            interactive: widget.active && i == topIndex,
            pointers: _entries[i].pointers,
            inputs: _pageInputs(_entries[i], rankedGenres),
            buildPage: () => _page(_entries[i], rankedGenres),
          ),
      ],
    );
  }

  Widget _page(_RouteEntry entry, List<String> rankedGenres) {
    final region = _effectiveRegion;
    void openCategory(String id) => _push(entry, (_RouteKind.category, id));
    void changeRegion(ExploreRegion next) => _setRegion(entry, next);
    late final actions = TrackActions(
      current: widget.current,
      playbackIdentity: widget.playbackIdentity,
      playing: widget.playing,
      play: _playFor(entry),
      favorite: _favoriteFor(entry),
    );
    return switch (entry.route) {
      (_RouteKind.hub, _) => ExploreHub.actions(
        scroll: entry.scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenres: rankedGenres,
        actions: actions,
        onOpenCategory: openCategory,
        onOpenMoodsGenres: () => _push(entry, _moodsGenresRoute),
        onOpenReleases: () => _push(entry, _releasesRoute),
        onOpenCharts: () => _push(entry, _chartsRoute),
        region: region,
        onRegionChanged: changeRegion,
      ),
      (_RouteKind.moodsGenres, _) => MoodsGenresPage(
        scroll: entry.scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenreIds: rankedGenres,
        onOpenCategory: openCategory,
        region: region,
        onRegionChanged: changeRegion,
      ),
      (_RouteKind.category, final categoryId) => GenrePage.actions(
        scroll: entry.scroll,
        header: widget.header,
        catalog: _catalog,
        categoryId: categoryId!,
        actions: actions,
        onOpenCategory: openCategory,
        region: region,
        onRegionChanged: changeRegion,
      ),
      (_RouteKind.releases, _) => ReleasesPage.actions(
        scroll: entry.scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenres: rankedGenres,
        actions: actions,
        filter: _resolveReleaseFilter(entry.releaseFilter),
        onFilterChanged: (next) => _setReleaseFilter(entry, next),
        region: region,
        onRegionChanged: changeRegion,
      ),
      (_RouteKind.charts, _) => ChartsPage.actions(
        scroll: entry.scroll,
        header: widget.header,
        catalog: _catalog,
        rankedGenres: rankedGenres,
        actions: actions,
        onOpenCategory: openCategory,
        region: region,
        kind: entry.chartKind,
        onRegionChanged: changeRegion,
        onKindChanged: (next) => _setChartsKind(entry, next),
      ),
    };
  }
}

/// Retains a mounted route subtree while deferring its initial build until
/// interactive and skipping offstage or unchanged-input rebuilds without
/// mutating state in `build`.
class _RetainedRouteLayer extends StatefulWidget {
  const _RetainedRouteLayer({
    super.key,
    required this.visible,
    required this.interactive,
    required this.pointers,
    required this.inputs,
    required this.buildPage,
  });

  final bool visible;
  final bool interactive;
  final PagePointers pointers;
  final Object inputs;
  final Widget Function() buildPage;

  @override
  State<_RetainedRouteLayer> createState() => _RetainedRouteLayerState();
}

class _RetainedRouteLayerState extends State<_RetainedRouteLayer> {
  Widget? _page;
  Object? _builtInputs;

  @override
  void initState() {
    super.initState();
    if (widget.interactive) {
      _page = widget.buildPage();
      _builtInputs = widget.inputs;
    }
  }

  @override
  void didUpdateWidget(_RetainedRouteLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.interactive && !widget.interactive) {
      oldWidget.pointers.cancel();
    }
    if (widget.interactive && (_page == null || _builtInputs != widget.inputs)) {
      _page = widget.buildPage();
      _builtInputs = widget.inputs;
    }
  }

  @override
  Widget build(BuildContext context) => RetainedPage(
    visible: widget.visible,
    interactive: widget.interactive,
    child: widget.pointers.listen(_page ?? const SizedBox.shrink()),
  );
}
