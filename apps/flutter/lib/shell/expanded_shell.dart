import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../downloads/downloads_flow.dart';
import '../explore/explore_flow.dart';
import '../explore/explore_repository.dart' show ExploreCatalogSource, useLocalExplore;
import '../explore/host_catalog_gateway.dart';
import '../explore/host_catalog_source.dart';
import '../explore/pigeon_explore_gateway.dart';
import '../home/banner_progress.dart';
import '../home/home_controller.dart';
import '../home/home_models.dart';
import '../home/home_strings.dart';
import '../home/music_home.dart' show MusicHome;
import '../home/pigeon_home_gateway.dart';
import '../home/remote_detail_view.dart';
import '../music/library_flow.dart';
import '../music/media_card.dart';
import '../music/media_row.dart';
import '../music/track_actions.dart';
import '../music_library.dart';
import '../playback.g.dart';
import '../playback_clock.dart';
import '../player/lyrics_pane.dart' show SyncedLyricsView;
import '../player/player_actions.dart';
import '../player/player_actions_strings.dart';
import '../player/playlist_picker_sheet.dart';
import '../player/queue_pane.dart' show buildQueueRowContent;
import '../plugins/first_run_sheet.dart';
import '../plugins/plugins_controller.dart';
import '../plugins/sources_plugins_page.dart';
import '../search/pigeon_search_backend.dart';
import '../search/search_controller.dart';
import '../search/search_models.dart';
import '../search/search_page.dart';
import '../settings/settings_controller.dart';
import '../settings/settings_page.dart';
import '../strings.dart';
import '../theme.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';

/// Desktop / expanded shell for widths `>= 600dp`.
///
/// Provides a responsive left navigation (compact icon rail at `600–839dp`,
/// full labelled sidebar at `>= 840dp`), a main content pane reusing the
/// shared destination flows, and a persistent bottom transport bar. On wide
/// viewports (`>= 1080dp`) a toggleable right-hand side pane shows the queue
/// or synced lyrics.
///
/// The public API is a superset of `CompactShell`'s so `main.dart` can swap
/// shells via [LayoutBuilder] without restructuring the caller. Player-bar
/// callbacks are optional; when absent the bar renders a clean idle state.
///
/// Follows the Zinc/Graphite tokens with zero hardcoded palette colors, zero
/// [BackdropFilter], >= 48 dp touch targets, and EN/FR localization.
class ExpandedShell extends StatefulWidget {
  const ExpandedShell({
    super.key,
    required this.tracks,
    required this.current,
    required this.playing,
    required this.play,
    required this.favorite,
    this.playbackIdentity,
    this.message,
    this.settings,
    this.pluginsController,
    this.searchBackend,
    this.onSearchHitSaved,
    this.pendingPluginUpdates = 0,
    this.onOpenSources,
    // ── Desktop player bar (all optional) ──
    this.progress,
    this.onToggle,
    this.onLike,
    this.seekEpoch = 0,
    this.onSeek,
    this.onNext,
    this.onPrevious,
    this.queue,
    this.jumpToEntry,
    this.lyrics,
    this.lyricsLoading = false,
    this.onRequestLyrics,
    this.onRetryLyrics,
    this.actionsController,
  });

  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play, favorite;
  final Object? playbackIdentity;
  final String? message;
  final AppSettingsController? settings;
  final PluginsController? pluginsController;
  final SearchBackend? searchBackend;
  final ValueChanged<String>? onSearchHitSaved;
  final int pendingPluginUpdates;
  final VoidCallback? onOpenSources;

  /// Live playback position for the seek bar and synced lyrics pane.
  final ValueListenable<Position?>? progress;

  /// Play/pause toggle for the current track.
  final VoidCallback? onToggle;

  /// Like toggle for the current track.
  final VoidCallback? onLike;

  /// Monotonic seek epoch bumped by the shell on track/load transitions.
  final int seekEpoch;

  /// Seek request callback.
  final ValueChanged<PlaybackSeek>? onSeek;

  /// Skip to next / previous track.
  final VoidCallback? onNext, onPrevious;

  /// Current queue snapshot for the side pane.
  final QueueSnapshot? queue;

  /// Jump callback for upcoming queue entries in the side pane.
  final VoidCallback? Function(QueueEntry)? jumpToEntry;

  /// Current lyrics result for the side pane.
  final LyricsResult? lyrics;
  final bool lyricsLoading;
  final VoidCallback? onRequestLyrics, onRetryLyrics;

  /// Optional controller for player release actions (add to playlist, download).
  final PlayerActionsController? actionsController;

  @override
  State<ExpandedShell> createState() => _ExpandedShellState();
}

/// Breakpoints for the responsive layout.
abstract final class ExpandedShellBreakpoints {
  /// Below this width the shell is not applicable (compact shell handles it).
  static const double minWidth = 600;

  /// At or above this width the full labelled sidebar replaces the icon rail.
  static const double fullSidebarWidth = 840;

  /// At or above this width the right-hand Queue/Lyrics side pane is available.
  static const double sidePaneWidth = 1080;

  /// Width of the full desktop sidebar.
  static const double sidebarWidth = 240;

  /// Width of the compact navigation rail.
  static const double railWidth = 72;

  /// Width of the right-hand side pane when open.
  static const double sidePanePanelWidth = 360;

  /// Height of the persistent bottom player bar (48dp seek hit area + 56dp controls).
  static const double playerBarHeight = 104;
}

enum _SidePane { none, queue, lyrics }

class _ExpandedShellState extends State<ExpandedShell> with TickerProviderStateMixin {
  // ── Navigation state ──
  int _world = 0;
  int _tab = 0; // 0=Home, 1=Explore, 2=Library, 3=Downloads
  bool _settingsOpen = false;
  bool _sourcesOpen = false;
  bool _searchOpen = false;
  RemoteDetailRequest? _remoteDetailRequest;
  UnifiedSearchController? _searchController;
  _SidePane _sidePane = _SidePane.none;

  // ── Lazy mount flags ──
  bool _visitedExplore = false;
  bool _visitedDownloads = false;
  bool _visitedSettings = false;
  bool _visitedSources = false;
  final _visitedWorldLibrary = [false, false];

  // ── Scroll controllers ──
  final _homeScroll = ScrollController();
  final _settingsScroll = ScrollController();
  final _sourcesScroll = ScrollController();
  final _worldLibraryScrolls = [ScrollController(), ScrollController()];

  // ── Flow state keys ──
  final _library = GlobalKey<LibraryFlowState>();
  final _explore = GlobalKey<ExploreFlowState>();
  final _downloads = GlobalKey<DownloadsFlowState>();
  final _remoteDetail = GlobalKey<RemoteDetailFlowState>();

  // ── Pointer cancellation ──
  final _homePointers = PagePointers();
  final _settingsPointers = PagePointers();
  final _sourcesPointers = PagePointers();
  final _searchPointers = PagePointers();
  final _worldLibraryPointers = PagePointers();

  // ── Banner progress for MusicHome ──
  late final _homeFade = AnimationController(vsync: this, value: 1);
  late final _homeCurve = CurvedAnimation(parent: _homeFade, curve: Easing.standard);
  late final _banner = BannerProgress(_homeCurve, featured: widget.tracks.length >= 5);

  // ── Shared playback clock for seek bar and synced lyrics pane ──
  final ValueNotifier<Position?> _fallbackProgress = ValueNotifier<Position?>(null);
  late final PlaybackClock _clock = PlaybackClock(
    vsync: this,
    progress: widget.progress ?? _fallbackProgress,
    active: widget.playing,
    trackId: widget.current?.id,
  );
  bool _reducedMotion = false;

  // ── Plugins / Home / Explore observation ──
  PluginsController? _observedPlugins;
  HomeController? _observedHome;
  String? _autoRefreshedCatalogKey;
  String _lastCatalogKey = '';
  ExploreCatalogSource? _exploreSource;
  (bool, HostExploreGateway?, String)? _exploreSourceKey;
  Object? _explorePlayKey;
  VoidCallback? Function(Track)? _cachedExplorePlay;
  final Set<(String, String)> _ingestingTracks = {};
  final Set<String> _playingRemoteSearchHits = {};
  bool _firstRunSheetShown = false;

  ValueListenable<Position?> get _effectiveProgress => widget.progress ?? _fallbackProgress;

  PluginsController? get _pluginsController =>
      widget.pluginsController ?? PluginsScope.maybeOf(context);

  SearchBackend? get _searchBackend => widget.searchBackend ?? SearchScope.readMaybe(context);

  SearchUniverse get _currentSearchUniverse => switch (_world) {
    1 => SearchUniverse.video,
    2 => SearchUniverse.books,
    _ => SearchUniverse.music,
  };

  int get _effectivePendingUpdates {
    if (widget.pendingPluginUpdates > 0) return widget.pendingPluginUpdates;
    return _pluginsController?.pendingUpdateCount ?? 0;
  }

  // ── Destination visibility ──
  bool get _remoteDetailOpen => _remoteDetailRequest != null;
  bool get _isHome =>
      !_settingsOpen &&
      !_sourcesOpen &&
      !_searchOpen &&
      !_remoteDetailOpen &&
      _world == 0 &&
      _tab == 0;
  bool get _isExplore =>
      !_settingsOpen &&
      !_sourcesOpen &&
      !_searchOpen &&
      !_remoteDetailOpen &&
      _world == 0 &&
      _tab == 1;
  bool get _isLibrary =>
      !_settingsOpen &&
      !_sourcesOpen &&
      !_searchOpen &&
      !_remoteDetailOpen &&
      _world == 0 &&
      _tab == 2;
  bool get _isWorldLibrary =>
      !_settingsOpen &&
      !_sourcesOpen &&
      !_searchOpen &&
      !_remoteDetailOpen &&
      _world != 0 &&
      _tab == 2;
  bool get _isDownloads =>
      !_settingsOpen && !_sourcesOpen && !_searchOpen && !_remoteDetailOpen && _tab == 3;

  void _syncBannerFeatured() {
    _banner.featured =
        MusicHome.resolveBannerLead(widget.tracks, _observedHome?.shelves ?? const []) != null;
  }

  void _disposeSearchController() {
    _searchController?.dispose();
    _searchController = null;
    _searchOpen = false;
  }

  void _syncClock({bool cancelPendingSeek = false}) {
    if (cancelPendingSeek) _clock.cancelPendingSeek();
    _clock.update(
      progress: _effectiveProgress,
      active: widget.playing,
      trackId: widget.current?.id,
      reduced: _reducedMotion,
    );
  }

  void _syncObservedPlugins() {
    final plugins = _pluginsController;
    if (!identical(plugins, _observedPlugins)) {
      _observedPlugins?.removeListener(_onPluginsChanged);
      _observedPlugins = plugins;
      plugins?.addListener(_onPluginsChanged);
    }
    if (plugins != null && !_firstRunSheetShown && plugins.needsFirstRunPrompt) {
      _firstRunSheetShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !plugins.needsFirstRunPrompt) return;
        showFirstRunConsentSheet(context, controller: plugins);
      });
    }
  }

  @override
  void initState() {
    super.initState();
    widget.actionsController?.setTrack(widget.current?.id);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    _syncClock();
    final scopedSearch = SearchScope.maybeOf(context);
    final activeSearchBackend = widget.searchBackend ?? scopedSearch;
    if (_settingsOpen && (widget.settings ?? AppSettingsScope.maybeOf(context)) == null) {
      _settingsOpen = false;
    }
    if (_sourcesOpen && _pluginsController == null) {
      _sourcesOpen = false;
    }
    if (_searchOpen && !identical(_searchController?.backend, activeSearchBackend)) {
      _disposeSearchController();
    }
    if (_remoteDetailOpen && HomeGatewayScope.maybeOf(context) == null) {
      _remoteDetailRequest = null;
    }
    _syncObservedPlugins();
    final home = HomeScope.maybeOf(context);
    if (!identical(home, _observedHome)) {
      _observedHome?.removeListener(_onHomeChanged);
      _observedHome = home;
      _autoRefreshedCatalogKey = null;
      home?.addListener(_onHomeChanged);
      if (home != null && !home.loaded) {
        // Offline local snapshot read only; auto-refresh waits for load completion
        // and only runs when an active catalog plugin exists and shelves are empty.
        unawaited(home.load());
      }
    }
    _syncBannerFeatured();
    _maybeAutoRefreshHome();
  }

  @override
  void didUpdateWidget(ExpandedShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncBannerFeatured();
    final trackChanged = widget.current?.id != oldWidget.current?.id;
    final epochChanged = widget.seekEpoch != oldWidget.seekEpoch;
    _syncClock(cancelPendingSeek: epochChanged || trackChanged);
    if (widget.actionsController != oldWidget.actionsController || trackChanged) {
      widget.actionsController?.setTrack(widget.current?.id);
    }
    if (widget.pluginsController != oldWidget.pluginsController) {
      _syncObservedPlugins();
      _maybeAutoRefreshHome();
    }
    if (trackChanged && _sidePane == _SidePane.lyrics && widget.current != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _sidePane != _SidePane.lyrics || widget.current == null) return;
        widget.onRequestLyrics?.call();
      });
    }
    if (_settingsOpen && (widget.settings ?? AppSettingsScope.maybeOf(context)) == null) {
      _settingsOpen = false;
    }
    if (_sourcesOpen && _pluginsController == null) {
      _sourcesOpen = false;
    }
    if (_searchOpen && !identical(_searchController?.backend, _searchBackend)) {
      _disposeSearchController();
    }
  }

  static String _activeCatalogKey(PluginsController? plugins) {
    if (plugins == null) return '';
    final ids = [
      for (final p in plugins.plugins)
        if (p.active && p.capabilities.contains('catalog')) p.id,
    ]..sort();
    return ids.join(',');
  }

  void _maybeAutoRefreshHome() {
    final home = _observedHome;
    if (home == null || !mounted) return;
    final catalogKey = _activeCatalogKey(_observedPlugins);
    if (catalogKey != _lastCatalogKey) {
      _lastCatalogKey = catalogKey;
      if (catalogKey.isEmpty) {
        _autoRefreshedCatalogKey = null;
        if (home.loaded && home.shelves.isNotEmpty) {
          unawaited(home.load());
        }
        return;
      }
    }
    if (catalogKey.isEmpty) return;
    if (home.loaded &&
        home.shelves.isEmpty &&
        !home.refreshing &&
        _autoRefreshedCatalogKey != catalogKey) {
      _autoRefreshedCatalogKey = catalogKey;
      unawaited(home.refresh());
    }
  }

  void _onHomeChanged() {
    if (!mounted) return;
    _syncBannerFeatured();
    _maybeAutoRefreshHome();
    setState(() {});
  }

  void _onPluginsChanged() {
    final plugins = _observedPlugins;
    if (plugins == null || !mounted) return;
    _maybeAutoRefreshHome();
    setState(() {});
    if (!_firstRunSheetShown &&
        plugins.needsFirstRunPrompt &&
        !_sourcesOpen &&
        !_settingsOpen &&
        !_searchOpen &&
        !_remoteDetailOpen) {
      _firstRunSheetShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !plugins.needsFirstRunPrompt) return;
        showFirstRunConsentSheet(context, controller: plugins);
      });
    }
  }

  @override
  void dispose() {
    _observedPlugins?.removeListener(_onPluginsChanged);
    _observedPlugins = null;
    _observedHome?.removeListener(_onHomeChanged);
    _observedHome = null;
    _disposeSearchController();
    _clock.dispose();
    _fallbackProgress.dispose();
    _banner.dispose();
    _homeScroll.dispose();
    _settingsScroll.dispose();
    _sourcesScroll.dispose();
    for (final c in _worldLibraryScrolls) {
      c.dispose();
    }
    _homeCurve.dispose();
    _homeFade.dispose();
    super.dispose();
  }

  ExploreCatalogSource _resolveExploreSource(
    PluginsController? pluginsController,
    HostExploreGateway? exploreGateway,
  ) {
    final activeCatalogIds = [
      for (final p in pluginsController?.plugins ?? const <PluginInfo>[])
        if (p.active && p.capabilities.contains('catalog')) p.id,
    ]..sort();
    final hasActiveCatalogPlugin = activeCatalogIds.isNotEmpty;
    final key = (hasActiveCatalogPlugin, exploreGateway, activeCatalogIds.join(','));
    if (_exploreSource == null || _exploreSourceKey != key) {
      _exploreSourceKey = key;
      _exploreSource = resolveExploreCatalogSource(
        debugLocal: useLocalExplore,
        hasActiveCatalogPlugin: hasActiveCatalogPlugin,
        gateway: exploreGateway,
      );
    }
    return _exploreSource!;
  }

  void _openRemoteDetail(RemoteDetailRequest request) {
    _cancelPointers();
    setState(() {
      _remoteDetailRequest = request;
      _sidePane = _SidePane.none;
    });
  }

  void _exitRemoteDetail() {
    if (_remoteDetailRequest == null) return;
    _cancelPointers();
    setState(() => _remoteDetailRequest = null);
  }

  void _handleHomeShelfItemTap(HomeShelfItem item) {
    final gateway = HomeGatewayScope.readMaybe(context);
    if (gateway == null) return;
    if (item.kind == HomeItemKind.track) {
      unawaited(_ingestAndPlayCatalogTrack(gateway, item));
      return;
    }
    String? providerName;
    for (final shelf in _observedHome?.shelves ?? const <AttributedHomeShelf>[]) {
      if (shelf.pluginId == item.pluginId) {
        providerName = shelf.providerName;
        break;
      }
    }
    _openRemoteDetail(
      RemoteDetailRequest(
        pluginId: item.pluginId,
        providerId: item.providerId,
        kind: item.kind,
        title: item.title,
        subtitle: item.subtitle,
        artworkAsset: item.artworkAsset,
        providerName: providerName,
      ),
    );
  }

  Future<void> _refreshHome(HomeController controller) async {
    await controller.refresh();
    if (!mounted) return;
    final problem = controller.problem;
    if (problem == null) return;
    final s = Strings.of(context);
    final hs = HomeStrings.of(context);
    final message = switch (problem) {
      HomeProblem.offline => s.offline,
      HomeProblem.disconnected => s.disconnected,
      HomeProblem.failed => hs.refreshFailed,
    };
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _ingestAndPlayCatalogTrack(HomeCatalogGateway gateway, HomeShelfItem item) async {
    final key = (item.pluginId, item.providerId);
    if (!_ingestingTracks.add(key)) return;
    try {
      final problem = await gateway.ingestAndPlayTrack(item);
      if (!mounted || problem == null || problem.isEmpty) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(problem)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(Strings.of(context).failed)));
    } finally {
      _ingestingTracks.remove(key);
    }
  }

  VoidCallback? Function(Track) _explorePlayFor(
    ExploreCatalogSource source,
    HomeCatalogGateway? homeGateway,
  ) {
    if (source is! HostExploreCatalogSource || homeGateway == null) {
      return widget.play;
    }
    final key = (source, homeGateway, widget.play, widget.tracks);
    if (_cachedExplorePlay != null && _explorePlayKey == key) {
      return _cachedExplorePlay!;
    }
    _explorePlayKey = key;
    final localIds = {for (final t in widget.tracks) t.id};
    return _cachedExplorePlay = (track) {
      if (localIds.contains(track.id)) return widget.play(track);
      final ref = source.remoteRefForTrack(track.id);
      if (ref == null) return widget.play(track);
      return () => unawaited(
        _ingestAndPlayCatalogTrack(
          homeGateway,
          HomeShelfItem(
            pluginId: ref.pluginId,
            providerId: ref.providerId,
            kind: HomeItemKind.track,
            title: track.title,
            subtitle: track.artist,
            artworkAsset: track.artworkAsset,
          ),
        ),
      );
    };
  }

  void _cancelPointers() {
    _homePointers.cancel();
    _settingsPointers.cancel();
    _sourcesPointers.cancel();
    _searchPointers.cancel();
    _worldLibraryPointers.cancel();
    _explore.currentState?.cancelPointers();
    _library.currentState?.cancelPointers();
    _downloads.currentState?.cancelPointers();
    _remoteDetail.currentState?.cancelPointers();
  }

  // ── Navigation actions ──

  void _selectWorld(int index) {
    if (index == _world) return;
    _cancelPointers();
    setState(() {
      _world = index;
      _settingsOpen = false;
      _sourcesOpen = false;
      _remoteDetailRequest = null;
      if (_searchOpen) _disposeSearchController();
      _sidePane = _SidePane.none;
      if (_tab == 3) _tab = 2; // Downloads is shared; return to Library per-universe.
      _visitedExplore |= _isExplore;
      if (_isWorldLibrary) _visitedWorldLibrary[_world - 1] = true;
    });
  }

  void _selectTab(int index) {
    if (_settingsOpen || _sourcesOpen || _searchOpen || _remoteDetailOpen) {
      _cancelPointers();
      setState(() {
        _settingsOpen = false;
        _sourcesOpen = false;
        _remoteDetailRequest = null;
        if (_searchOpen) _disposeSearchController();
        _tab = index;
        if (index == 1) _visitedExplore = true;
        if (index == 3) _visitedDownloads = true;
      });
      return;
    }
    if (index == _tab) {
      // Re-tap: pop to root or scroll to top.
      if (_isLibrary) _library.currentState?.popToRootOrScrollTop();
      if (_isExplore) _explore.currentState?.popToRootOrScrollTop();
      return;
    }
    _cancelPointers();
    setState(() {
      _tab = index;
      if (index == 1) _visitedExplore = true;
      if (index == 3) _visitedDownloads = true;
      _visitedExplore |= _isExplore;
      if (_isWorldLibrary) _visitedWorldLibrary[_world - 1] = true;
    });
  }

  void _openSearch() {
    final backend = _searchBackend;
    if (backend == null || _searchOpen) return;
    _cancelPointers();
    _searchController?.dispose();
    final unified = _tab != 2;
    _searchController = UnifiedSearchController(
      backend: backend,
      history: SearchScope.readHistoryMaybe(context),
      universe: _currentSearchUniverse,
      unified: unified,
    );
    setState(() {
      _searchOpen = true;
      _settingsOpen = false;
      _sourcesOpen = false;
      _remoteDetailRequest = null;
      _sidePane = _SidePane.none;
    });
  }

  void _exitSearch() {
    if (!_searchOpen) return;
    _cancelPointers();
    setState(_disposeSearchController);
  }

  Future<void> _playTrackViaHost(Track track) async {
    final libraryScope = context.getInheritedWidgetOfExactType<MusicLibraryScope>();
    final playCatalog = libraryScope?.playCatalogTrack;
    if (playCatalog != null) {
      final backend = _searchController?.backend;
      final problem = await playCatalog(
        track,
        queueContext: backend is SearchPlaybackContext
            ? (backend as SearchPlaybackContext).contextForTrack(track.id)
            : null,
      );
      if (!mounted || problem == null || problem.isEmpty) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    final reader = libraryScope?.notifier?.value;
    if (libraryScope != null && reader != null) {
      await libraryScope.command(reader, PlaybackAction.start, track);
      return;
    }
    widget.play(track)?.call();
  }

  void _playLocalSearchHit(SearchHitItem hit) {
    if (!mounted || hit.id.isEmpty || hit.kind != SearchKind.tracks) return;
    for (final existing in widget.tracks) {
      if (existing.id == hit.id) {
        if (_searchController?.backend is SearchPlaybackContext) {
          unawaited(_playTrackViaHost(existing));
        } else {
          widget.play(existing)?.call();
        }
        return;
      }
    }
    final track = Track(
      id: hit.id,
      title: hit.title,
      artist: hit.artists,
      liked: false,
      artworkAsset: hit.artworkAsset,
    );
    unawaited(_playTrackViaHost(track));
  }

  Future<void> _playRemoteSearchHit(SearchHitItem hit) async {
    final controller = _searchController;
    if (!mounted || controller == null || hit.isLocal || hit.kind != SearchKind.tracks) return;
    if (!_playingRemoteSearchHits.add(hit.hitKey)) return;
    try {
      var savedId = controller.savedIdFor(hit);
      if (savedId == null) {
        await controller.saveHit(hit);
        savedId = controller.savedIdFor(hit);
        if (savedId != null) {
          widget.onSearchHitSaved?.call(savedId);
        }
      }
      if (!mounted || savedId == null) return;
      await _playTrackViaHost(
        Track(
          id: savedId,
          title: hit.title,
          artist: hit.artists,
          liked: false,
          artworkAsset: hit.artworkAsset,
        ),
      );
    } finally {
      _playingRemoteSearchHits.remove(hit.hitKey);
    }
  }

  void _openLocalSearchHit(SearchHitItem hit) {
    if (!mounted || !_searchOpen || _world != 0 || !hit.isLocal || hit.id.isEmpty) return;
    _selectTab(2);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isLibrary) _library.currentState?.openLocalSearchHit(hit);
    });
  }

  void _openRemoteSearchHit(SearchHitItem hit) {
    final gateway = HomeGatewayScope.readMaybe(context);
    if (!mounted || gateway == null || hit.isLocal) return;
    final HomeItemKind? kind = switch (hit.kind) {
      SearchKind.albums => HomeItemKind.album,
      SearchKind.artists => HomeItemKind.artist,
      SearchKind.playlists => HomeItemKind.playlist,
      _ => null,
    };
    if (kind == null) return;
    final subtitle = hit.artists.isNotEmpty
        ? hit.artists
        : (hit.album.isNotEmpty ? hit.album : null);
    _openRemoteDetail(
      RemoteDetailRequest(
        pluginId: hit.pluginId,
        providerId: hit.providerId,
        kind: kind,
        title: hit.title,
        subtitle: subtitle,
        artworkAsset: hit.artworkAsset,
        providerName: hit.providerName,
      ),
    );
  }

  void _openSettings() {
    if (_settingsOpen) return;
    _cancelPointers();
    setState(() {
      _settingsOpen = true;
      _sourcesOpen = false;
      _remoteDetailRequest = null;
      if (_searchOpen) _disposeSearchController();
      _visitedSettings = true;
      _sidePane = _SidePane.none;
    });
  }

  void _exitSettings() {
    if (!_settingsOpen) return;
    _cancelPointers();
    setState(() => _settingsOpen = false);
  }

  void _openSources() {
    if (_sourcesOpen || _pluginsController == null) return;
    _cancelPointers();
    setState(() {
      _sourcesOpen = true;
      _remoteDetailRequest = null;
      if (_searchOpen) _disposeSearchController();
      _visitedSources = true;
      _sidePane = _SidePane.none;
    });
  }

  void _exitSources() {
    if (!_sourcesOpen) return;
    _cancelPointers();
    setState(() => _sourcesOpen = false);
  }

  void _toggleSidePane(_SidePane pane) {
    final next = _sidePane == pane ? _SidePane.none : pane;
    setState(() => _sidePane = next);
    if (next == _SidePane.lyrics) widget.onRequestLyrics?.call();
  }

  bool _handleDismiss() {
    if (_sidePane != _SidePane.none) {
      setState(() => _sidePane = _SidePane.none);
      return true;
    }
    if (_remoteDetailOpen) {
      _exitRemoteDetail();
      return true;
    }
    if (_searchOpen) {
      _exitSearch();
      return true;
    }
    if (_sourcesOpen) {
      _exitSources();
      return true;
    }
    if (_settingsOpen) {
      _exitSettings();
      return true;
    }
    if (_isDownloads) {
      if (_downloads.currentState?.pop() == true) return true;
      _selectTab(2);
      return true;
    }
    if (_isLibrary && _library.currentState?.pop() == true) return true;
    if (_isExplore && _explore.currentState?.pop() == true) return true;
    if (_tab != 0) {
      _selectTab(0);
      return true;
    }
    return false;
  }

  // ── Build ──

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, bounds) => RepaintBoundary(child: _layout(context, bounds)));

  Widget _layout(BuildContext context, BoxConstraints bounds) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final width = bounds.maxWidth;
    final extended = width >= ExpandedShellBreakpoints.fullSidebarWidth;
    final showSidePane =
        width >= ExpandedShellBreakpoints.sidePaneWidth && _sidePane != _SidePane.none;
    final navWidth = extended
        ? ExpandedShellBreakpoints.sidebarWidth
        : ExpandedShellBreakpoints.railWidth;
    final settingsController = widget.settings ?? AppSettingsScope.maybeOf(context);
    final pluginsController = _pluginsController;
    final pendingUpdates = _effectivePendingUpdates;
    final hasSearch = _searchBackend != null;

    // Desktop content header: modest fixed clearance (no floating top bar).
    const header = 24.0;

    final actions = TrackActions(
      current: widget.current,
      playbackIdentity: widget.playbackIdentity,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
    );

    final sidebar = RepaintBoundary(
      child: _Sidebar(
        extended: extended,
        width: navWidth,
        world: _world,
        tab: _tab,
        settingsOpen: _settingsOpen,
        sourcesOpen: _sourcesOpen,
        searchOpen: _searchOpen,
        pendingUpdates: pendingUpdates,
        universes: s.universes,
        onSelectWorld: _selectWorld,
        onSelectTab: _selectTab,
        onOpenSearch: hasSearch ? _openSearch : null,
        onOpenSettings: settingsController != null ? _openSettings : null,
      ),
    );

    final content = _buildContent(header, actions, settingsController, pluginsController);

    final playerBar = RepaintBoundary(
      child: _DesktopPlayerBar(
        current: widget.current,
        playing: widget.playing,
        clock: _clock,
        seekEpoch: widget.seekEpoch,
        progress: _effectiveProgress,
        onToggle: widget.onToggle,
        onLike: widget.onLike,
        onSeek: widget.onSeek,
        onNext: widget.onNext,
        onPrevious: widget.onPrevious,
        queueOpen: _sidePane == _SidePane.queue,
        lyricsOpen: _sidePane == _SidePane.lyrics,
        onToggleQueue: widget.queue != null ? () => _toggleSidePane(_SidePane.queue) : null,
        onToggleLyrics: widget.current != null ? () => _toggleSidePane(_SidePane.lyrics) : null,
        showSidePaneToggles: width >= ExpandedShellBreakpoints.sidePaneWidth,
        message: widget.message,
        actionsController: widget.actionsController,
      ),
    );

    Widget? sidePane;
    if (showSidePane) {
      sidePane = switch (_sidePane) {
        _SidePane.queue => _QueueSidePane(
          queue: widget.queue,
          jumpToEntry: widget.jumpToEntry,
          onClose: () => setState(() => _sidePane = _SidePane.none),
        ),
        _SidePane.lyrics => _LyricsSidePane(
          lyrics: widget.lyrics,
          loading: widget.lyricsLoading,
          seekEpoch: widget.seekEpoch,
          progress: _effectiveProgress,
          clock: _clock,
          reduced: _reducedMotion,
          onSeek: widget.onSeek,
          onRetry: widget.onRetryLyrics,
          onClose: () => setState(() => _sidePane = _SidePane.none),
        ),
        _SidePane.none => null,
      };
    }

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _handleDismiss},
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop:
              _tab == 0 &&
              !_settingsOpen &&
              !_sourcesOpen &&
              !_searchOpen &&
              !_remoteDetailOpen &&
              _sidePane == _SidePane.none,
          onPopInvokedWithResult: (popped, _) {
            if (popped) return;
            _handleDismiss();
          },
          child: Scaffold(
            backgroundColor: theme.scaffoldBackgroundColor,
            body: SafeArea(
              child: Column(
                children: [
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        sidebar,
                        VerticalDivider(width: 1, thickness: 1, color: colors.outlineVariant),
                        Expanded(
                          child: ColoredBox(color: colors.surface, child: content),
                        ),
                        if (sidePane != null) ...[
                          VerticalDivider(width: 1, thickness: 1, color: colors.outlineVariant),
                          SizedBox(
                            width: ExpandedShellBreakpoints.sidePanePanelWidth,
                            child: sidePane,
                          ),
                        ],
                      ],
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: colors.outlineVariant),
                  playerBar,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(
    double header,
    TrackActions actions,
    AppSettingsController? settingsController,
    PluginsController? pluginsController,
  ) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final canvas = Theme.of(context).scaffoldBackgroundColor;
    final pendingUpdates = _effectivePendingUpdates;
    final homeController = _observedHome;
    final homeGateway = HomeGatewayScope.maybeOf(context);
    final exploreGateway = ExploreGatewayScope.maybeOf(context);
    final remoteShelves = homeController?.shelves ?? const <AttributedHomeShelf>[];
    final openSourcesCallback =
        widget.onOpenSources ?? (pluginsController != null ? _openSources : null);
    final hasCatalogSource = _activeCatalogKey(pluginsController).isNotEmpty;
    final homeRefreshing =
        homeController?.refreshing == true ||
        (homeController != null && !homeController.loaded && hasCatalogSource);
    final homeRefreshFailed = homeController?.problem != null;
    final searchController = _searchController;
    final showSearch = _searchOpen && searchController != null;
    final showRemoteDetail = _remoteDetailRequest != null && homeGateway != null;

    return LayoutBuilder(
      builder: (context, contentBounds) {
        final contentWidth = contentBounds.maxWidth;
        final bannerLead = MusicHome.resolveBannerLead(widget.tracks, remoteShelves);
        final featured = bannerLead != null;

        final bannerHeight = featured
            ? MusicHome.bannerHeightForLead(
                context,
                header: header,
                width: contentWidth,
                lead: bannerLead,
              )
            : 0.0;
        _banner.resize(featured ? bannerHeight - header : 0);

        Widget homeWidget = MusicHome(
          progress: _banner,
          scroll: _homeScroll,
          header: header,
          bannerHeight: bannerHeight,
          tracks: widget.tracks,
          playbackIdentity: widget.playbackIdentity,
          current: widget.current,
          playing: widget.playing,
          play: widget.play,
          favorite: widget.favorite,
          remoteShelves: remoteShelves,
          onShelfItemTap: homeGateway != null ? _handleHomeShelfItemTap : null,
          onManageSources: openSourcesCallback,
          refreshing: homeRefreshing,
          hasCatalogSource: hasCatalogSource,
          refreshFailed: homeRefreshFailed,
          onRetryRefresh: homeController != null
              ? () => unawaited(_refreshHome(homeController))
              : null,
          pullToRefresh: homeController != null,
        );
        if (homeController != null) {
          homeWidget = RefreshIndicator(
            edgeOffset: header,
            onRefresh: () => _refreshHome(homeController),
            child: homeWidget,
          );
        }
        final home = _homePointers.listen(homeWidget);

        final exploreSource = _visitedExplore
            ? _resolveExploreSource(pluginsController, exploreGateway)
            : null;

        return Stack(
          fit: StackFit.expand,
          children: [
            // ── Home (Music universe) ──
            _Pane(
              visible: _isHome,
              interactive: _isHome,
              child: ColoredBox(color: canvas, child: home),
            ),
            // ── Empty universe notice (Video/Books Home & Explore) ──
            if (_world != 0 &&
                !_settingsOpen &&
                !_sourcesOpen &&
                !_searchOpen &&
                !_remoteDetailOpen &&
                (_tab == 0 || _tab == 1))
              ColoredBox(
                color: canvas,
                child: Center(
                  child: Text(s.noContent, style: TextStyle(color: colors.onSurface)),
                ),
              ),
            // ── Explore (Music universe, lazily mounted) ──
            if (_visitedExplore)
              _Pane(
                visible: _isExplore,
                interactive: _isExplore,
                child: ColoredBox(
                  color: canvas,
                  child: ExploreFlow(
                    key: _explore,
                    builder: (navigator, _) => navigator,
                    header: header,
                    isActive: () => _isExplore,
                    tracks: widget.tracks,
                    playbackIdentity: widget.playbackIdentity,
                    current: widget.current,
                    playing: widget.playing,
                    play: _explorePlayFor(exploreSource!, homeGateway),
                    favorite: widget.favorite,
                    catalogSource: exploreSource,
                    hostGateway: exploreGateway,
                    onOpenSources: openSourcesCallback,
                  ),
                ),
              ),
            // ── Library (Music universe) ──
            _Pane(
              visible: _isLibrary,
              interactive: _isLibrary,
              child: ColoredBox(
                color: canvas,
                child: LibraryFlow(
                  key: _library,
                  header: header,
                  isActive: () => _isLibrary,
                  tracks: widget.tracks,
                  actions: actions,
                  onOpenDownloads: () => _selectTab(3),
                  builder: (library, _) => library,
                ),
              ),
            ),
            // ── World Library (Video/Books) ──
            for (var world = 1; world <= 2; world++)
              if (_visitedWorldLibrary[world - 1] || (_isWorldLibrary && _world == world))
                _Pane(
                  visible: _isWorldLibrary && _world == world,
                  interactive: _isWorldLibrary && _world == world,
                  child: ColoredBox(
                    color: canvas,
                    child: _worldLibraryPointers.listen(_buildWorldLibrary(s, world, header)),
                  ),
                ),
            // ── Downloads (shared, lazily mounted) ──
            if (_visitedDownloads)
              _Pane(
                visible: _isDownloads,
                interactive: _isDownloads,
                child: ColoredBox(
                  color: canvas,
                  child: DownloadsFlow(
                    key: _downloads,
                    open: _isDownloads,
                    header: header,
                    actions: actions,
                    isTabActive: () => _isDownloads,
                    onExit: () => _selectTab(2),
                    onCancelPointers: _cancelPointers,
                    builder: (page, _) => page ?? const SizedBox.shrink(),
                  ),
                ),
              ),
            // ── Settings (shared) ──
            if (_visitedSettings && settingsController != null)
              _Pane(
                visible: _settingsOpen && !_sourcesOpen && !showSearch && !showRemoteDetail,
                interactive: _settingsOpen && !_sourcesOpen && !showSearch && !showRemoteDetail,
                child: ColoredBox(
                  color: canvas,
                  child: _settingsPointers.listen(
                    SettingsPage(
                      scroll: _settingsScroll,
                      header: header,
                      controller: settingsController,
                      pendingPluginUpdates: pendingUpdates,
                      installedPluginCount: pluginsController?.plugins.length ?? 0,
                      activePluginCount:
                          pluginsController?.plugins.where((p) => p.active).length ?? 0,
                      onOpenSources: openSourcesCallback,
                    ),
                  ),
                ),
              ),
            // ── Sources & Plugins (shared) ──
            if (_visitedSources && pluginsController != null)
              _Pane(
                visible: _sourcesOpen && !showSearch && !showRemoteDetail,
                interactive: _sourcesOpen && !showSearch && !showRemoteDetail,
                child: ColoredBox(
                  color: canvas,
                  child: _sourcesPointers.listen(
                    SourcesPluginsPage(
                      scroll: _sourcesScroll,
                      header: header,
                      controller: pluginsController,
                    ),
                  ),
                ),
              ),
            // ── Unified Search (shared overlay) ──
            if (showSearch)
              _Pane(
                visible: !showRemoteDetail,
                interactive: !showRemoteDetail,
                child: ColoredBox(
                  color: canvas,
                  child: _searchPointers.listen(
                    SearchPage(
                      controller: searchController,
                      topPadding: 0,
                      onBack: _exitSearch,
                      onPlayLocal: _playLocalSearchHit,
                      onPlayRemote: _playRemoteSearchHit,
                      onOpenLocal: _openLocalSearchHit,
                      onOpenRemote: homeGateway != null ? _openRemoteSearchHit : null,
                      onHitSaved: widget.onSearchHitSaved,
                    ),
                  ),
                ),
              ),
            // ── Remote album / artist / playlist detail (in-shell overlay) ──
            if (showRemoteDetail)
              _Pane(
                visible: true,
                interactive: true,
                child: ColoredBox(
                  color: canvas,
                  child: RemoteDetailFlow(
                    key: _remoteDetail,
                    request: _remoteDetailRequest!,
                    gateway: homeGateway,
                    header: header,
                    showInlineTopBar: true,
                    playbackIdentity: widget.playbackIdentity,
                    current: widget.current,
                    playing: widget.playing,
                    localTracks: widget.tracks,
                    favoriteLocal: widget.favorite,
                    onExit: _exitRemoteDetail,
                    builder: (child, _) => child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildWorldLibrary(Strings s, int world, double header) {
    final scroll = _worldLibraryScrolls[world - 1];
    final keyName = world == 1 ? 'video-library-open-downloads' : 'books-library-open-downloads';
    return Feed(
      key: PageStorageKey(('world', world, 'library')),
      scroll: scroll,
      header: header,
      top: header + 4,
      slivers: [
        FeedInset(
          sliver: SliverToBoxAdapter(
            child: TileMediaRow(
              first: true,
              last: true,
              tileMinHeight: 64,
              titleMaxLines: 2,
              item: MediaCardItem(
                key: ValueKey(keyName),
                title: s.downloads,
                subtitle: s.downloadsEntrySubtitle,
                semanticLabel: '${s.downloads}, ${s.downloadsEntrySubtitle}',
                icon: Icons.download_rounded,
                pressIdentity: ('world-library', world, 'downloads'),
                onTap: () => _selectTab(3),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ─── Sidebar / navigation rail ───

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.extended,
    required this.width,
    required this.world,
    required this.tab,
    required this.settingsOpen,
    required this.sourcesOpen,
    required this.searchOpen,
    required this.pendingUpdates,
    required this.universes,
    required this.onSelectWorld,
    required this.onSelectTab,
    required this.onOpenSearch,
    required this.onOpenSettings,
  });

  final bool extended;
  final double width;
  final int world;
  final int tab;
  final bool settingsOpen;
  final bool sourcesOpen;
  final bool searchOpen;
  final int pendingUpdates;
  final List<String> universes;
  final ValueChanged<int> onSelectWorld;
  final ValueChanged<int> onSelectTab;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenSettings;

  static const _universeIcons = [
    Icons.music_note_rounded,
    Icons.smart_display_rounded,
    Icons.auto_stories_rounded,
  ];

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;

    final destinations = [
      (s.home, Icons.home_outlined, Icons.home_rounded),
      (s.explore, Icons.explore_outlined, Icons.explore_rounded),
      (s.library, Icons.library_books_outlined, Icons.library_books_rounded),
      (s.downloads, Icons.download_outlined, Icons.download_rounded),
    ];

    final navActive = !settingsOpen && !sourcesOpen && !searchOpen;

    return SizedBox(
      width: width,
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            primary: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 16),
                    // ── Universe switcher ──
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: extended ? 12 : 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < universes.length; i++)
                            _SidebarTile(
                              key: ValueKey('shell-world-$i'),
                              icon: _universeIcons[i],
                              label: universes[i],
                              selected: world == i,
                              extended: extended,
                              onTap: () => onSelectWorld(i),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: colors.outlineVariant,
                      indent: 16,
                      endIndent: 16,
                    ),
                    const SizedBox(height: 8),
                    // ── Destinations ──
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: extended ? 12 : 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (onOpenSearch != null)
                            _SidebarTile(
                              key: const ValueKey('shell-search'),
                              icon: Icons.search_rounded,
                              label: s.search,
                              selected: searchOpen,
                              extended: extended,
                              onTap: onOpenSearch,
                            ),
                          for (var i = 0; i < destinations.length; i++)
                            _SidebarTile(
                              key: ValueKey('shell-dest-$i'),
                              icon: navActive && tab == i ? destinations[i].$3 : destinations[i].$2,
                              label: destinations[i].$1,
                              selected: navActive && tab == i,
                              extended: extended,
                              onTap: () => onSelectTab(i),
                            ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: colors.outlineVariant,
                      indent: 16,
                      endIndent: 16,
                    ),
                    const SizedBox(height: 8),
                    // ── Settings (shared, with badge) ──
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: extended ? 12 : 8),
                      child: _SidebarTile(
                        key: const ValueKey('shell-settings'),
                        icon: settingsOpen || sourcesOpen
                            ? Icons.settings_rounded
                            : Icons.settings_outlined,
                        label: pendingUpdates > 0 ? '${s.settings} ($pendingUpdates)' : s.settings,
                        selected: settingsOpen || sourcesOpen,
                        extended: extended,
                        badge: pendingUpdates > 0,
                        onTap: onOpenSettings,
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarTile extends StatelessWidget {
  const _SidebarTile({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.extended,
    required this.onTap,
    this.badge = false,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool extended;
  final VoidCallback? onTap;
  final bool badge;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final background = selected ? colors.primary : Colors.transparent;
    final foreground = selected ? colors.onPrimary : colors.onSurfaceVariant;

    final iconWidget = Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(icon, size: 24, color: foreground),
        if (badge)
          PositionedDirectional(
            top: -2,
            end: -2,
            child: IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('shell-settings-badge'),
                decoration: BoxDecoration(color: colors.primary, shape: BoxShape.circle),
                child: const SizedBox.square(dimension: 8),
              ),
            ),
          ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Semantics(
        selected: selected,
        button: true,
        label: label,
        child: Material(
          color: background,
          shape: g2Border(BorderRadius.circular(AppRadius.chip)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: extended ? 16 : 0, vertical: 8),
                child: extended
                    ? Row(
                        children: [
                          iconWidget,
                          const SizedBox(width: 16),
                          Expanded(
                            child: ellipsizedText(
                              label,
                              text.labelLarge?.copyWith(color: foreground),
                            ),
                          ),
                        ],
                      )
                    : Center(child: iconWidget),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Destination pane (offstage visibility gate) ───

class _Pane extends StatelessWidget {
  const _Pane({required this.visible, required this.interactive, required this.child});

  final bool visible;
  final bool interactive;
  final Widget child;

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: !visible,
    child: TickerMode(
      enabled: interactive,
      child: ExcludeFocus(
        excluding: !interactive,
        child: ExcludeSemantics(
          excluding: !interactive,
          child: IgnorePointer(
            ignoring: !interactive,
            child: RepaintBoundary(child: child),
          ),
        ),
      ),
    ),
  );
}

// ─── Desktop bottom player bar ───

class _DesktopSeekBar extends StatefulWidget {
  const _DesktopSeekBar({
    required this.trackId,
    required this.seekEpoch,
    required this.clock,
    required this.progress,
    required this.onSeek,
  });

  final String trackId;
  final int seekEpoch;
  final PlaybackClock clock;
  final ValueListenable<Position?> progress;
  final ValueChanged<PlaybackSeek>? onSeek;

  @override
  State<_DesktopSeekBar> createState() => _DesktopSeekBarState();
}

class _DesktopSeekBarState extends State<_DesktopSeekBar> {
  double? _draggingFraction;
  bool _dragInvalidated = false;

  @override
  void didUpdateWidget(_DesktopSeekBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trackId != oldWidget.trackId ||
        widget.seekEpoch != oldWidget.seekEpoch ||
        widget.onSeek == null) {
      if (_draggingFraction != null) {
        _draggingFraction = null;
        _dragInvalidated = true;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: Listenable.merge([widget.clock, widget.progress]),
      builder: (context, _) {
        final position = widget.progress.value;
        final hasDuration = position != null && position.durationMs > 0;
        final canSeek = hasDuration && widget.onSeek != null;
        final liveFraction = hasDuration ? widget.clock.value : 0.0;
        final fraction = canSeek ? (_draggingFraction ?? liveFraction) : liveFraction;

        return SizedBox(
          height: 48,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              activeTrackColor: colors.primary,
              inactiveTrackColor: colors.outlineVariant,
              thumbColor: colors.primary,
              overlayColor: colors.primary.withValues(alpha: 0.12),
            ),
            child: Slider(
              key: const ValueKey('player-seek'),
              value: fraction.clamp(0.0, 1.0),
              onChangeStart: canSeek
                  ? (value) => setState(() {
                      _dragInvalidated = false;
                      _draggingFraction = value;
                    })
                  : null,
              onChanged: canSeek
                  ? (value) {
                      if (_dragInvalidated) return;
                      setState(() => _draggingFraction = value);
                    }
                  : null,
              onChangeEnd: canSeek
                  ? (value) {
                      final invalidated = _dragInvalidated;
                      _dragInvalidated = false;
                      setState(() => _draggingFraction = null);
                      if (invalidated) return;
                      final durationMs = position.durationMs;
                      final targetMs = (value.clamp(0.0, 1.0) * durationMs).round();
                      widget.onSeek?.call(PlaybackSeek(widget.clock, targetMs));
                    }
                  : null,
            ),
          ),
        );
      },
    );
  }
}

class _DesktopPlayerBar extends StatelessWidget {
  const _DesktopPlayerBar({
    required this.current,
    required this.playing,
    required this.clock,
    required this.seekEpoch,
    required this.progress,
    required this.onToggle,
    required this.onLike,
    required this.onSeek,
    required this.onNext,
    required this.onPrevious,
    required this.queueOpen,
    required this.lyricsOpen,
    required this.onToggleQueue,
    required this.onToggleLyrics,
    required this.showSidePaneToggles,
    required this.message,
    this.actionsController,
  });

  final Track? current;
  final bool playing;
  final PlaybackClock clock;
  final int seekEpoch;
  final ValueListenable<Position?> progress;
  final VoidCallback? onToggle;
  final VoidCallback? onLike;
  final ValueChanged<PlaybackSeek>? onSeek;
  final VoidCallback? onNext;
  final VoidCallback? onPrevious;
  final bool queueOpen;
  final bool lyricsOpen;
  final VoidCallback? onToggleQueue;
  final VoidCallback? onToggleLyrics;
  final bool showSidePaneToggles;
  final String? message;
  final PlayerActionsController? actionsController;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final track = current;
    final dark = theme.brightness == Brightness.dark;
    final barSurface = dark ? colors.surfaceContainerHigh : colors.surface;

    return Semantics(
      container: true,
      label: s.playing,
      child: Material(
        color: barSurface,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: ExpandedShellBreakpoints.playerBarHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: track == null
                ? _buildIdle(context, s, colors, text)
                : _buildActive(context, s, colors, text, track),
          ),
        ),
      ),
    );
  }

  Widget _buildIdle(BuildContext context, Strings s, ColorScheme colors, TextTheme text) {
    return Row(
      children: [
        Cover(asset: null, size: 56, radius: AppRadius.thumbInner),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            message ?? s.empty,
            style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        _transportButton(
          context,
          key: const ValueKey('player-previous'),
          tooltip: s.previous,
          icon: Icons.skip_previous_rounded,
        ),
        const SizedBox(width: 4),
        _transportButton(
          context,
          key: const ValueKey('player-toggle'),
          tooltip: s.play,
          icon: Icons.play_arrow_rounded,
          filled: true,
        ),
        const SizedBox(width: 4),
        _transportButton(
          context,
          key: const ValueKey('player-next'),
          tooltip: s.next,
          icon: Icons.skip_next_rounded,
        ),
        const SizedBox(width: 16),
      ],
    );
  }

  Widget _buildActive(
    BuildContext context,
    Strings s,
    ColorScheme colors,
    TextTheme text,
    Track track,
  ) {
    final liked = track.liked;
    final controller = actionsController;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // ── Live seek bar (48dp touch height) ──
        _DesktopSeekBar(
          trackId: track.id,
          seekEpoch: seekEpoch,
          clock: clock,
          progress: progress,
          onSeek: onSeek,
        ),
        // ── Controls row ──
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              Cover(asset: track.artworkAsset, size: 56, radius: AppRadius.thumbInner),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ellipsizedText(track.title, text.titleSmall),
                    const SizedBox(height: 2),
                    ellipsizedText(
                      track.artist,
                      text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              // Like
              _transportButton(
                context,
                key: const ValueKey('player-like'),
                tooltip: liked ? s.removeFavorite : s.addFavorite,
                icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                onPressed: onLike,
                selected: liked,
              ),
              if (controller != null) ...[
                const SizedBox(width: 4),
                _transportButton(
                  context,
                  key: const ValueKey('player-add-to-playlist'),
                  tooltip: s.playerAddToPlaylist,
                  icon: Icons.playlist_add_rounded,
                  onPressed: () {
                    unawaited(
                      showPlayerPlaylistPicker(
                        context: context,
                        controller: controller,
                        trackTitle: track.title,
                        onAdded: (name) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.maybeOf(
                            context,
                          )?.showSnackBar(SnackBar(content: Text(s.playerAddedToPlaylist(name))));
                        },
                      ),
                    );
                  },
                ),
              ],
              const SizedBox(width: 8),
              // Transport: prev / play-pause / next
              _transportButton(
                context,
                key: const ValueKey('player-previous'),
                tooltip: s.previous,
                icon: Icons.skip_previous_rounded,
                onPressed: onPrevious,
              ),
              const SizedBox(width: 4),
              _transportButton(
                context,
                key: const ValueKey('player-toggle'),
                tooltip: playing ? s.pause : s.play,
                icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                onPressed: onToggle,
                filled: true,
              ),
              const SizedBox(width: 4),
              _transportButton(
                context,
                key: const ValueKey('player-next'),
                tooltip: s.next,
                icon: Icons.skip_next_rounded,
                onPressed: onNext,
              ),
              const SizedBox(width: 8),
              // Side pane toggles (wide viewports only)
              if (showSidePaneToggles) ...[
                _transportButton(
                  context,
                  key: const ValueKey('player-queue-toggle'),
                  tooltip: s.coming,
                  icon: Icons.queue_music_rounded,
                  onPressed: onToggleQueue,
                  selected: queueOpen,
                ),
                const SizedBox(width: 4),
                _transportButton(
                  context,
                  key: const ValueKey('player-lyrics-toggle'),
                  tooltip: s.lyrics,
                  icon: lyricsOpen ? Icons.lyrics_rounded : Icons.lyrics_outlined,
                  onPressed: onToggleLyrics,
                  selected: lyricsOpen,
                ),
              ],
              const SizedBox(width: 8),
            ],
          ),
        ),
      ],
    );
  }

  Widget _transportButton(
    BuildContext context, {
    Key? key,
    required String tooltip,
    required IconData icon,
    VoidCallback? onPressed,
    bool filled = false,
    bool selected = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    return ExpressiveIconButton(
      key: key,
      tooltip: tooltip,
      icon: Icon(icon, size: 24),
      onPressed: onPressed,
      selected: selected ? true : null,
      background: filled ? colors.primary : Colors.transparent,
      foreground: filled ? colors.onPrimary : colors.onSurfaceVariant,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      size: const Size.square(48),
    );
  }
}

// ─── Queue side pane ───

class _QueueSidePane extends StatelessWidget {
  const _QueueSidePane({required this.queue, required this.onClose, this.jumpToEntry});

  final QueueSnapshot? queue;
  final VoidCallback? Function(QueueEntry)? jumpToEntry;
  final VoidCallback onClose;

  List<QueueEntry> _resolveUpcoming() {
    final q = queue;
    if (q == null || q.entries.isEmpty) return const [];
    var idx = q.currentIndex ?? -1;
    if (idx < 0 || idx >= q.entries.length) {
      final eid = q.currentEntryId;
      idx = eid == null ? -1 : q.entries.indexWhere((e) => e.entryId == eid);
    }
    if (idx < 0 || idx + 1 >= q.entries.length) return const [];
    return q.entries.sublist(idx + 1);
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final theme = Theme.of(context);
    final upcoming = _resolveUpcoming();

    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
            child: Row(
              children: [
                Expanded(child: Text(s.coming, style: text.titleLarge)),
                IconButton(
                  key: const ValueKey('queue-pane-close'),
                  tooltip: s.back,
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.outlineVariant),
          Expanded(
            child: upcoming.isEmpty
                ? Center(
                    child: Text(
                      s.noContent,
                      style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                    ),
                  )
                : ListView.builder(
                    key: const ValueKey('queue-pane-list'),
                    addAutomaticKeepAlives: false,
                    padding: const EdgeInsets.all(8),
                    itemCount: upcoming.length,
                    itemBuilder: (context, index) {
                      final entry = upcoming[index];
                      final onTap = jumpToEntry?.call(entry);
                      final row = buildQueueRowContent(
                        track: entry.track,
                        index: index,
                        count: upcoming.length,
                        theme: theme,
                        strings: s,
                        interactive: onTap != null,
                      );
                      return Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.groupGap),
                        child: Material(
                          color: colors.surface,
                          shape: g2Border(BorderRadius.circular(AppRadius.card)),
                          clipBehavior: Clip.antiAlias,
                          child: onTap != null ? InkWell(onTap: onTap, child: row) : row,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

// ─── Lyrics side pane ───

class _LyricsSidePane extends StatelessWidget {
  const _LyricsSidePane({
    required this.lyrics,
    required this.loading,
    required this.seekEpoch,
    required this.progress,
    required this.clock,
    required this.reduced,
    required this.onSeek,
    required this.onRetry,
    required this.onClose,
  });

  final LyricsResult? lyrics;
  final bool loading;
  final int seekEpoch;
  final ValueListenable<Position?> progress;
  final PlaybackClock clock;
  final bool reduced;
  final ValueChanged<PlaybackSeek>? onSeek;
  final VoidCallback? onRetry;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final result = lyrics;
    final hasTextContent =
        !loading &&
        result != null &&
        result.status == LyricsStatus.text &&
        ((result.synced?.trim().isNotEmpty ?? false) || (result.plain?.trim().isNotEmpty ?? false));

    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
            child: Row(
              children: [
                Expanded(child: Text(s.lyrics, style: text.titleLarge)),
                IconButton(
                  key: const ValueKey('lyrics-pane-close'),
                  tooltip: s.closeLyrics,
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.outlineVariant),
          Expanded(
            child: KeyedSubtree(
              key: hasTextContent ? const ValueKey('lyrics-pane-list') : null,
              child: SyncedLyricsView(
                lyrics: lyrics,
                loading: loading,
                onRetry: onRetry,
                retryButtonKey: const ValueKey('lyrics-pane-retry'),
                seekEpoch: seekEpoch,
                progress: progress,
                clock: clock,
                words: 1.0,
                settled: true,
                dragging: false,
                short: true,
                reduced: reduced,
                baseStyle: text.titleMedium ?? const TextStyle(),
                onSeek: onSeek,
                foregroundColor: colors.onSurface,
                edgeFade: false,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
