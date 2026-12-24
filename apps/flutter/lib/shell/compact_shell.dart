import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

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
import '../ui/top_bar.dart';
import 'universe_selector.dart';

class CompactShell extends StatefulWidget {
  const CompactShell({
    super.key,
    required this.tracks,
    required this.current,
    required this.playing,
    required this.play,
    required this.favorite,
    this.playbackIdentity,
    this.miniPlayer,
    this.onPlayerBack,
    this.message,
    this.settings,
    this.pluginsController,
    this.searchBackend,
    this.onSearchHitSaved,
    this.pendingPluginUpdates = 0,
    this.onOpenSources,
  });

  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play, favorite;
  final Widget? miniPlayer;
  final Object? playbackIdentity;
  final bool Function()? onPlayerBack;
  final String? message;
  final AppSettingsController? settings;
  final PluginsController? pluginsController;
  final SearchBackend? searchBackend;
  final ValueChanged<String>? onSearchHitSaved;
  final int pendingPluginUpdates;
  final VoidCallback? onOpenSources;

  @override
  State<CompactShell> createState() => _CompactShellState();
}

class _CompactShellState extends State<CompactShell> with SingleTickerProviderStateMixin {
  // Three universe controls and two utilities, plus both capsule insets.
  static const _headerWidthWithUtilities = 5 * 48 + 2 * 6;
  static const _headerGap = 12.0;

  int _tab = 0, _world = 0;
  final _scroll = ScrollController();
  final _worldLibraryScrolls = [ScrollController(), ScrollController()];
  final _settingsScroll = ScrollController();
  final _sourcesScroll = ScrollController();
  final _settingsSolid = ValueNotifier<double>(1.0);
  final _sourcesSolid = ValueNotifier<double>(1.0);
  late final _banner = BannerProgress(_homeCurve, featured: widget.tracks.length >= 5);
  final _homePointers = PagePointers();
  final _headerPointers = PagePointers();
  final _worldLibraryPointers = PagePointers();
  final _settingsPointers = PagePointers();
  final _sourcesPointers = PagePointers();
  final _searchPointers = PagePointers();
  final _library = GlobalKey<LibraryFlowState>();
  final _explore = GlobalKey<ExploreFlowState>();
  final _downloads = GlobalKey<DownloadsFlowState>();
  final _remoteDetail = GlobalKey<RemoteDetailFlowState>();
  final _downloadsOpen = [false, false, false];
  final _visitedWorldLibrary = [false, false];
  bool _visitedExplore = false;
  bool _settingsOpen = false;
  bool _sourcesOpen = false;
  bool _searchOpen = false;
  RemoteDetailRequest? _remoteDetailRequest;
  UnifiedSearchController? _searchController;
  bool _firstRunSheetShown = false;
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
  late final _homeFade = AnimationController(vsync: this, value: 1, duration: Durations.medium2);
  late final _homeCurve = CurvedAnimation(parent: _homeFade, curve: Easing.standard);
  // Material switches ink immediately but fades the old indicator for 100 ms.
  // Refresh both indicators on touch and for reduced motion. Rebuilds that
  // would drop keyboard focus restore it only to the already-focused destination.
  final _destinationKeys = List<Key>.generate(3, (_) => UniqueKey());
  final _destinationIconKeys = List.generate(3, (_) => (GlobalKey(), GlobalKey()));
  var _destinationFocusGeneration = 0;

  Object? _bannerKey, _extraKey, _homeKey;
  double _cachedBannerHeight = 0, _cachedExtra = 0;
  Widget? _cachedHome;
  bool _reduced = false;
  double _fadeTarget = 1;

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
  bool get _isDownloads =>
      !_settingsOpen &&
      !_sourcesOpen &&
      !_searchOpen &&
      !_remoteDetailOpen &&
      _tab == 2 &&
      _downloadsOpen[_world];
  bool get _isLibrary =>
      !_settingsOpen &&
      !_sourcesOpen &&
      !_searchOpen &&
      !_remoteDetailOpen &&
      _world == 0 &&
      _tab == 2 &&
      !_downloadsOpen[0];
  bool get _isWorldLibrary =>
      !_settingsOpen &&
      !_sourcesOpen &&
      !_searchOpen &&
      !_remoteDetailOpen &&
      _world != 0 &&
      _tab == 2 &&
      !_downloadsOpen[_world];

  SearchBackend? get _searchBackend => widget.searchBackend ?? SearchScope.readMaybe(context);

  SearchUniverse get _currentSearchUniverse => switch (_world) {
    1 => SearchUniverse.video,
    2 => SearchUniverse.books,
    _ => SearchUniverse.music,
  };

  void _syncBannerFeatured() {
    _banner.featured =
        MusicHome.resolveBannerLead(widget.tracks, _observedHome?.shelves ?? const []) != null;
  }

  void _disposeSearchController() {
    _searchController?.dispose();
    _searchController = null;
    _searchOpen = false;
  }

  @override
  void didUpdateWidget(CompactShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Cold-start library loads toggle the banner action on the same frame.
    _syncBannerFeatured();
    if (_settingsOpen && (widget.settings ?? AppSettingsScope.maybeOf(context)) == null) {
      _settingsOpen = false;
      _syncHomeFade();
    }
    if (_sourcesOpen && _pluginsController == null) {
      _sourcesOpen = false;
      _syncHomeFade();
    }
    if (_searchOpen && !identical(_searchController?.backend, _searchBackend)) {
      _disposeSearchController();
      _syncHomeFade();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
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
    final plugins = _pluginsController;
    if (!identical(plugins, _observedPlugins)) {
      _observedPlugins?.removeListener(_onPluginsChanged);
      _observedPlugins = plugins;
      plugins?.addListener(_onPluginsChanged);
    }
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
    _syncHomeFade();
    // Check immediately in case the controller hydrated before the shell mounted.
    if (plugins != null && !_firstRunSheetShown && plugins.needsFirstRunPrompt) {
      _firstRunSheetShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !plugins.needsFirstRunPrompt) return;
        showFirstRunConsentSheet(context, controller: plugins);
      });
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
    // Refresh badge + sources visibility when plugin state changes.
    if (mounted) setState(() {});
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

  PluginsController? get _pluginsController =>
      widget.pluginsController ?? PluginsScope.maybeOf(context);

  int get _effectivePendingUpdates {
    if (widget.pendingPluginUpdates > 0) return widget.pendingPluginUpdates;
    return _pluginsController?.pendingUpdateCount ?? 0;
  }

  void _syncHomeFade() {
    final target = _isHome ? 1.0 : 0.0;
    if (_reduced ||
        _settingsOpen ||
        _sourcesOpen ||
        _searchOpen ||
        _remoteDetailOpen ||
        _isExplore ||
        _isLibrary ||
        _isWorldLibrary ||
        _isDownloads) {
      if (_homeFade.isAnimating || _homeFade.value != target) _homeFade.value = target;
    } else if (_fadeTarget != target) {
      _homeFade.animateTo(target);
    }
    _fadeTarget = target;
  }

  @override
  void dispose() {
    _observedPlugins?.removeListener(_onPluginsChanged);
    _observedPlugins = null;
    _observedHome?.removeListener(_onHomeChanged);
    _observedHome = null;
    _disposeSearchController();
    _banner.dispose();
    _scroll.dispose();
    for (final controller in _worldLibraryScrolls) {
      controller.dispose();
    }
    _settingsScroll.dispose();
    _sourcesScroll.dispose();
    _settingsSolid.dispose();
    _sourcesSolid.dispose();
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
    _cancelPagePointers();
    setState(() => _remoteDetailRequest = request);
    _syncHomeFade();
  }

  void _exitRemoteDetail() {
    if (_remoteDetailRequest == null) return;
    _cancelPagePointers();
    setState(() => _remoteDetailRequest = null);
    _syncHomeFade();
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

  void _cancelPagePointers() {
    _headerPointers.cancel();
    _homePointers.cancel();
    _worldLibraryPointers.cancel();
    _settingsPointers.cancel();
    _sourcesPointers.cancel();
    _searchPointers.cancel();
    _explore.currentState?.cancelPointers();
    _library.currentState?.cancelPointers();
    _downloads.currentState?.cancelPointers();
    _remoteDetail.currentState?.cancelPointers();
  }

  void _openSearch() {
    final backend = _searchBackend;
    if (backend == null || _searchOpen) return;
    _cancelPagePointers();
    _searchController?.dispose();
    // Library tab scopes search to local FTS5 only; Home/Explore search unified
    // across local library + active remote plugins + lyrics.
    final unified = _tab != 2;
    _searchController = UnifiedSearchController(
      backend: backend,
      history: SearchScope.readHistoryMaybe(context),
      universe: _currentSearchUniverse,
      unified: unified,
    );
    setState(() => _searchOpen = true);
    _syncHomeFade();
  }

  void _exitSearch() {
    if (!_searchOpen) return;
    _cancelPagePointers();
    setState(_disposeSearchController);
    _syncHomeFade();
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
    _downloadsOpen[0] = false;
    _navigate(2);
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
    _cancelPagePointers();
    setState(() => _settingsOpen = true);
    _syncHomeFade();
  }

  void _exitSettings() {
    if (!_settingsOpen) return;
    _cancelPagePointers();
    setState(() => _settingsOpen = false);
    _syncHomeFade();
  }

  void _openSources() {
    if (_sourcesOpen || _pluginsController == null) return;
    _cancelPagePointers();
    setState(() => _sourcesOpen = true);
    _syncHomeFade();
  }

  void _exitSources() {
    if (!_sourcesOpen) return;
    _cancelPagePointers();
    setState(() => _sourcesOpen = false);
    _syncHomeFade();
  }

  void _openDownloadsFor(int world) {
    if (_tab != 2 || _world != world || _downloadsOpen[world]) return;
    _cancelPagePointers();
    setState(() => _downloadsOpen[world] = true);
    _syncHomeFade();
  }

  void _exitDownloads() {
    if (!_isDownloads) return;
    _cancelPagePointers();
    setState(() {
      _downloadsOpen[_world] = false;
      if (_isWorldLibrary) _visitedWorldLibrary[_world - 1] = true;
    });
    _syncHomeFade();
  }

  void _scrollWorldLibraryToTop(int world) {
    final controller = _worldLibraryScrolls[world - 1];
    if (!controller.hasClients || controller.offset == 0) return;
    if (_reduced) {
      controller.jumpTo(0);
    } else {
      controller.animateTo(0, duration: Durations.medium2, curve: Easing.standard);
    }
  }

  BuildContext? _destinationIconContext(int index) {
    final keys = _destinationIconKeys[index];
    return keys.$1.currentContext ?? keys.$2.currentContext;
  }

  bool _destinationHasPrimaryFocus(int index) {
    final context = _destinationIconContext(index);
    return context != null &&
        (Focus.maybeOf(context, createDependency: false)?.hasPrimaryFocus ?? false);
  }

  void _restoreDestinationFocus(int index, int generation) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _destinationFocusGeneration ||
          _tab != index ||
          FocusManager.instance.highlightMode == FocusHighlightMode.touch) {
        return;
      }
      final primary = FocusManager.instance.primaryFocus;
      if (primary != null &&
          !identical(primary, FocusManager.instance.rootScope) &&
          primary.context?.mounted == true) {
        return;
      }
      final context = _destinationIconContext(index);
      if (context != null) {
        Focus.maybeOf(context, createDependency: false)?.requestFocus();
      }
    });
  }

  void _selectTabState(int index) {
    final generation = ++_destinationFocusGeneration;
    final touch = FocusManager.instance.highlightMode == FocusHighlightMode.touch;
    final restoreFocus = _reduced && !touch && _destinationHasPrimaryFocus(index);
    _destinationKeys[_tab] = UniqueKey();
    if (touch || _reduced) {
      _destinationKeys[index] = UniqueKey();
    }
    _tab = index;
    _visitedExplore |= _isExplore;
    if (_isWorldLibrary) _visitedWorldLibrary[_world - 1] = true;
    if (restoreFocus) _restoreDestinationFocus(index, generation);
  }

  void _navigate(int index) {
    if (_remoteDetailOpen) {
      _cancelPagePointers();
      setState(() {
        _remoteDetailRequest = null;
        if (_searchOpen) _disposeSearchController();
        if (index != _tab) _selectTabState(index);
      });
      _syncHomeFade();
      return;
    }
    if (_searchOpen) {
      _cancelPagePointers();
      setState(() {
        _disposeSearchController();
        if (index != _tab) _selectTabState(index);
      });
      _syncHomeFade();
      return;
    }
    if (_sourcesOpen) {
      _cancelPagePointers();
      setState(() {
        _sourcesOpen = false;
        _settingsOpen = false;
        if (index != _tab) _selectTabState(index);
      });
      _syncHomeFade();
      return;
    }
    if (_settingsOpen) {
      _cancelPagePointers();
      setState(() {
        _settingsOpen = false;
        if (index != _tab) _selectTabState(index);
      });
      _syncHomeFade();
      return;
    }
    if (index == _tab) {
      if (_isDownloads) {
        _exitDownloads();
        return;
      }
      if (_isLibrary) _library.currentState?.popToRootOrScrollTop();
      if (_isWorldLibrary) _scrollWorldLibraryToTop(_world);
      if (_isExplore) _explore.currentState?.popToRootOrScrollTop();
      return;
    }
    _cancelPagePointers();
    setState(() => _selectTabState(index));
    _syncHomeFade();
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, bounds) => RepaintBoundary(child: _layout(context, bounds)));

  Widget _layout(BuildContext context, BoxConstraints bounds) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final padding = MediaQuery.paddingOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final bodyWidth = bounds.maxWidth - padding.horizontal;
    final gutter = compactGutter(bodyWidth);
    final headerWidth = bodyWidth - 2 * gutter;
    final top = padding.top + AppSpace.topChromeOffset;
    final header = top + AppSpace.topHeaderClearance;
    final homeController = _observedHome;
    final homeGateway = HomeGatewayScope.maybeOf(context);
    final exploreGateway = ExploreGatewayScope.maybeOf(context);
    final remoteShelves = homeController?.shelves ?? const <AttributedHomeShelf>[];
    final bannerLead = MusicHome.resolveBannerLead(widget.tracks, remoteShelves);
    final featured = bannerLead != null;
    final textEnv = (
      MediaQuery.textScalerOf(context),
      MediaQuery.boldTextOf(context),
      MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
      MediaQuery.maybeLetterSpacingOverrideOf(context),
      MediaQuery.maybeWordSpacingOverrideOf(context),
      locale,
    );
    final bannerKey = (
      featured,
      header,
      bodyWidth,
      bannerLead?.id,
      bannerLead?.title,
      bannerLead?.subtitle,
      bannerLead?.providerName,
      textEnv,
      theme.textTheme.displayMedium,
      theme.textTheme.titleMedium,
      theme.textTheme.labelSmall,
    );
    if (_bannerKey != bannerKey) {
      _bannerKey = bannerKey;
      _cachedBannerHeight = featured
          ? MusicHome.bannerHeightForLead(
              context,
              header: header,
              width: bodyWidth,
              lead: bannerLead,
            )
          : 0.0;
    }
    final bannerHeight = _cachedBannerHeight;
    final dark = theme.brightness == Brightness.dark;
    final motion = _reduced ? Duration.zero : Durations.medium2;
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;

    _banner.resize(featured ? bannerHeight - header : 0);

    final extraKey = (bodyWidth, gutter, textEnv, theme.textTheme.labelLarge);
    if (_extraKey != extraKey) {
      _extraKey = extraKey;
      var labelWidth = 0.0, labelHeight = 0.0;
      for (final name in s.universes) {
        final size = measureText(context, name, theme.textTheme.labelLarge!);
        labelWidth = math.max(labelWidth, size.width);
        labelHeight = math.max(labelHeight, size.height);
      }
      final pillWidth = math.max(64.0, (labelWidth + 4).ceilToDouble());
      _cachedExtra = labelHeight <= 48 && headerWidth >= _headerWidthWithUtilities + pillWidth + 16
          ? pillWidth
          : 0.0;
    }
    final extra = _cachedExtra;

    final settingsController = widget.settings ?? AppSettingsScope.maybeOf(context);
    final showSettings = _settingsOpen && settingsController != null;
    final pluginsController = _pluginsController;
    final showSources = _sourcesOpen && pluginsController != null;
    final searchController = _searchController;
    final showSearch = _searchOpen && searchController != null;
    final showRemoteDetail = _remoteDetailRequest != null && homeGateway != null;
    final hasSearch = _searchBackend != null;
    final effectivePendingUpdates = _effectivePendingUpdates;
    final openSourcesCallback =
        widget.onOpenSources ?? (pluginsController != null ? _openSources : null);
    final hasCatalogSource = _activeCatalogKey(pluginsController).isNotEmpty;
    final homeRefreshing =
        homeController?.refreshing == true ||
        (homeController != null && !homeController.loaded && hasCatalogSource);
    final homeRefreshFailed = homeController?.problem != null;

    final homeKey = (
      header,
      bannerHeight,
      widget.tracks,
      Object.hashAll([
        for (final track in widget.tracks)
          Object.hash(track.id, track.title, track.artist, track.liked, track.artworkAsset),
      ]),
      widget.current?.id,
      widget.playing,
      widget.playbackIdentity,
      widget.play,
      widget.favorite,
      homeController,
      homeController?.snapshot,
      homeRefreshing,
      homeRefreshFailed,
      hasCatalogSource,
      homeGateway,
      openSourcesCallback != null,
    );
    if (_cachedHome == null || _homeKey != homeKey) {
      _homeKey = homeKey;
      Widget homeWidget = MusicHome(
        progress: _banner,
        scroll: _scroll,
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
      _cachedHome = _homePointers.listen(homeWidget);
    }

    final actions = TrackActions(
      current: widget.current,
      playbackIdentity: widget.playbackIdentity,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
    );

    Widget overlay(Widget navigator, TopBarSpec? spec) => LibraryFlow(
      key: _library,
      header: header,
      isActive: () => _isLibrary,
      tracks: widget.tracks,
      actions: actions,
      onOpenDownloads: () => _openDownloadsFor(0),
      builder: (library, libraryBar) => DownloadsFlow(
        key: _downloads,
        open: _downloadsOpen[_world],
        header: header,
        actions: actions,
        isTabActive: () => _isDownloads,
        onExit: _exitDownloads,
        onCancelPointers: _cancelPagePointers,
        builder: (downloadsLayer, downloadsBar) => RemoteDetailFlow(
          key: _remoteDetail,
          request: showRemoteDetail ? _remoteDetailRequest : null,
          gateway: homeGateway,
          header: header,
          current: widget.current,
          playbackIdentity: widget.playbackIdentity,
          playing: widget.playing,
          localTracks: widget.tracks,
          favoriteLocal: widget.favorite,
          onExit: _exitRemoteDetail,
          builder: (remoteDetailLayer, remoteDetailBar) {
            final activeSpec = showRemoteDetail
                ? remoteDetailBar
                : showSources
                ? TopBarSpec(onBack: _exitSources, solid: _sourcesSolid, hideTrailing: true)
                : showSettings
                ? TopBarSpec(onBack: _exitSettings, solid: _settingsSolid, hideTrailing: true)
                : _isDownloads
                ? downloadsBar
                : _isLibrary
                ? libraryBar
                : _isExplore
                ? spec
                : null;
            return Stack(
              fit: StackFit.expand,
              children: [
                _Destination(
                  visible: _isExplore,
                  interactive: _isExplore,
                  child: ColoredBox(color: canvas, child: navigator),
                ),
                _Destination(
                  visible: _isLibrary,
                  interactive: _isLibrary,
                  child: ColoredBox(color: canvas, child: library),
                ),
                for (var world = 1; world <= 2; world++)
                  if (_visitedWorldLibrary[world - 1])
                    _Destination(
                      visible: _isWorldLibrary && _world == world,
                      interactive: _isWorldLibrary && _world == world,
                      child: ColoredBox(
                        color: canvas,
                        child: _worldLibraryPointers.listen(_buildWorldLibrary(s, world, header)),
                      ),
                    ),
                if (downloadsLayer != null)
                  _Destination(
                    visible: _isDownloads,
                    interactive: _isDownloads,
                    child: ColoredBox(color: canvas, child: downloadsLayer),
                  ),
                if (showSettings)
                  _Destination(
                    visible: !showSources && !showSearch && !showRemoteDetail,
                    interactive: !showSources && !showSearch && !showRemoteDetail,
                    child: ColoredBox(
                      color: canvas,
                      child: _settingsPointers.listen(
                        SettingsPage(
                          scroll: _settingsScroll,
                          header: header,
                          controller: settingsController,
                          pendingPluginUpdates: effectivePendingUpdates,
                          installedPluginCount: pluginsController?.plugins.length ?? 0,
                          activePluginCount:
                              pluginsController?.plugins.where((p) => p.active).length ?? 0,
                          onOpenSources:
                              widget.onOpenSources ??
                              (pluginsController != null ? _openSources : null),
                        ),
                      ),
                    ),
                  ),
                if (showSources)
                  _Destination(
                    visible: !showSearch && !showRemoteDetail,
                    interactive: !showSearch && !showRemoteDetail,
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
                if (showSearch)
                  _Destination(
                    visible: !showRemoteDetail,
                    interactive: !showRemoteDetail,
                    child: ColoredBox(
                      color: canvas,
                      child: _searchPointers.listen(
                        SearchPage(
                          controller: searchController,
                          topPadding: padding.top,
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
                if (showRemoteDetail && remoteDetailLayer != null)
                  _Destination(
                    visible: true,
                    interactive: true,
                    child: ColoredBox(color: canvas, child: remoteDetailLayer),
                  ),
                if (!showSearch || showRemoteDetail) ...[
                  _TopBarChromeOverlay(
                    bannerFlags: _banner.flags,
                    overrideSolid: activeSpec?.solid,
                    dark: dark,
                    header: header,
                  ),
                  Positioned(
                    top: top,
                    left: gutter,
                    right: gutter,
                    child: _headerPointers.listen(
                      _headerRow(
                        context,
                        s,
                        colors,
                        extra,
                        spec: activeSpec,
                        showUtilities: headerWidth >= _headerWidthWithUtilities + _headerGap,
                        hasSettings: settingsController != null,
                        hasSearch: hasSearch,
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );

    final miniPlayer = widget.miniPlayer ?? const SizedBox(width: double.infinity);
    final hideEmptyNotice =
        widget.message == s.empty &&
        (_tab != 0 ||
            showSettings ||
            showSources ||
            showSearch ||
            showRemoteDetail ||
            remoteShelves.isNotEmpty ||
            hasCatalogSource);
    return PopScope(
      canPop: _tab == 0 && !showSettings && !showSources && !showSearch && !showRemoteDetail,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (widget.onPlayerBack?.call() == true) return;
        if (showRemoteDetail) {
          _exitRemoteDetail();
          return;
        }
        if (showSearch) {
          _exitSearch();
          return;
        }
        if (showSources) {
          _exitSources();
          return;
        }
        if (showSettings) {
          _exitSettings();
          return;
        }
        if (_isDownloads) {
          if (_downloads.currentState?.pop() == true) return;
          _exitDownloads();
          return;
        }
        if (_isLibrary && _library.currentState?.pop() == true) return;
        if (_isExplore && _explore.currentState?.pop() == true) return;
        _navigate(0);
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Feed / empty destination with zero saveLayers and stable mount identity.
              _HomeDestination(animation: _homeCurve, interactive: _isHome, child: _cachedHome!),
              RepaintBoundary(
                child: IgnorePointer(
                  child: CustomPaint(painter: _HomeFadeScrimPainter(_homeCurve, canvas)),
                ),
              ),
              if (!showSettings &&
                  !showSources &&
                  !showSearch &&
                  !showRemoteDetail &&
                  _world != 0 &&
                  _tab != 2)
                _EmptyUniverseNotice(
                  animation: _homeCurve,
                  label: s.noContent,
                  color: colors.onSurface,
                ),
              if (_visitedExplore)
                () {
                  final exploreSource = _resolveExploreSource(pluginsController, exploreGateway);
                  return ExploreFlow(
                    key: _explore,
                    builder: overlay,
                    catalogSource: exploreSource,
                    hostGateway: exploreGateway,
                    onOpenSources: openSourcesCallback,
                    header: header,
                    isActive: () => _isExplore,
                    tracks: widget.tracks,
                    playbackIdentity: widget.playbackIdentity,
                    current: widget.current,
                    playing: widget.playing,
                    play: _explorePlayFor(exploreSource, homeGateway),
                    favorite: widget.favorite,
                  );
                }()
              else
                overlay(const SizedBox.shrink(), null),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.message != null && !hideEmptyNotice)
                Semantics(
                  liveRegion: true,
                  child: Padding(padding: const EdgeInsets.all(8), child: Text(widget.message!)),
                ),
              if (_reduced)
                miniPlayer
              else
                AnimatedSize(
                  duration: motion,
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: miniPlayer,
                ),
              FractionallySizedBox(
                widthFactor: .80,
                child: RepaintBoundary(
                  child: NavigationBar(
                    animationDuration: motion,
                    selectedIndex: _tab,
                    onDestinationSelected: _navigate,
                    destinations: [
                      for (final (i, (label, icon, selected)) in [
                        (s.home, Icons.home_outlined, Icons.home_rounded),
                        (s.explore, Icons.explore_outlined, Icons.explore_rounded),
                        (s.library, Icons.library_books_outlined, Icons.library_books_rounded),
                      ].indexed)
                        NavigationDestination(
                          key: _destinationKeys[i],
                          icon: Icon(icon, key: _destinationIconKeys[i].$1),
                          selectedIcon: Icon(selected, key: _destinationIconKeys[i].$2),
                          label: label,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _headerRow(
    BuildContext context,
    Strings s,
    ColorScheme colors,
    double extra, {
    required TopBarSpec? spec,
    required bool showUtilities,
    required bool hasSettings,
    required bool hasSearch,
  }) {
    final chrome = shellChromeColors(colors);
    Widget capsule(Widget child) => TopBarCapsule(
      materialKey: const ValueKey('shell-capsule'),
      chrome: chrome,
      solid: spec?.solid ?? _banner.solid,
      child: child,
    );

    Widget utilitiesCapsule() {
      final pendingUpdates = _effectivePendingUpdates;
      final settingsButton = TopBarIconButton(
        key: const ValueKey('shell-settings'),
        tooltip: pendingUpdates > 0 ? '${s.settings} ($pendingUpdates)' : s.settings,
        icon: Icons.settings_rounded,
        actionIdentity: 'shell-settings',
        chrome: chrome,
        onPressed: hasSettings ? _openSettings : null,
      );
      return capsule(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TopBarIconButton(
              key: const ValueKey('shell-search'),
              tooltip: s.search,
              icon: Icons.search_rounded,
              actionIdentity: 'shell-search',
              chrome: chrome,
              onPressed: hasSearch ? _openSearch : null,
            ),
            if (pendingUpdates > 0)
              Stack(
                clipBehavior: Clip.none,
                children: [
                  settingsButton,
                  PositionedDirectional(
                    top: 10,
                    end: 10,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        key: const ValueKey('shell-settings-badge'),
                        decoration: BoxDecoration(color: colors.primary, shape: BoxShape.circle),
                        child: const SizedBox.square(dimension: 8),
                      ),
                    ),
                  ),
                ],
              )
            else
              settingsButton,
          ],
        ),
      );
    }

    if (spec != null) {
      final trailing = spec.hideTrailing
          ? null
          : switch (spec.trailingActions) {
              final actions? when actions.isNotEmpty => capsule(
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final a in actions)
                      TopBarIconButton(
                        key: a.key,
                        chrome: chrome,
                        tooltip: a.tooltip,
                        icon: a.icon,
                        actionIdentity: a.actionIdentity,
                        onPressed: a.onPressed,
                      ),
                  ],
                ),
              ),
              _ => utilitiesCapsule(),
            };
      return FloatingTopBar(
        leading: capsule(
          TopBarIconButton(
            chrome: chrome,
            tooltip: s.back,
            icon: Icons.arrow_back_rounded,
            actionIdentity: 'shell-back',
            onPressed: spec.onBack,
          ),
        ),
        trailing: trailing,
      );
    }

    return FloatingTopBar(
      leading: UniverseSelector(
        capsule: capsule,
        chrome: chrome,
        names: s.universes,
        extra: extra,
        selected: _world,
        onSelected: (index) {
          if (index == _world) return;
          _cancelPagePointers();
          setState(() {
            _world = index;
            _visitedExplore |= _isExplore;
            if (_isWorldLibrary) _visitedWorldLibrary[_world - 1] = true;
          });
          _syncHomeFade();
        },
      ),
      trailing: showUtilities ? utilitiesCapsule() : null,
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
                onTap: () => _openDownloadsFor(world),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TopBarChromeOverlay extends StatefulWidget {
  const _TopBarChromeOverlay({
    required this.bannerFlags,
    required this.overrideSolid,
    required this.dark,
    required this.header,
  });

  final ValueListenable<({bool darkIcons, bool shield})> bannerFlags;
  final ValueListenable<double>? overrideSolid;
  final bool dark;
  final double header;

  @override
  State<_TopBarChromeOverlay> createState() => _TopBarChromeOverlayState();
}

class _TopBarChromeOverlayState extends State<_TopBarChromeOverlay> {
  late ({bool darkIcons, bool shield}) _flags;

  ({bool darkIcons, bool shield}) _readFlags() {
    if (widget.overrideSolid case final solid?) {
      final value = solid.value;
      return (darkIcons: value >= .35, shield: value >= .95);
    }
    return widget.bannerFlags.value;
  }

  Listenable get _source => widget.overrideSolid ?? widget.bannerFlags;

  void _onChanged() {
    final next = _readFlags();
    if (next != _flags) setState(() => _flags = next);
  }

  @override
  void initState() {
    super.initState();
    _flags = _readFlags();
    _source.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(_TopBarChromeOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldSource = oldWidget.overrideSolid ?? oldWidget.bannerFlags;
    final newSource = _source;
    if (oldSource != newSource) {
      oldSource.removeListener(_onChanged);
      newSource.addListener(_onChanged);
    }
    _flags = _readFlags();
  }

  @override
  void dispose() {
    _source.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          (widget.dark || !_flags.darkIcons
                  ? SystemUiOverlayStyle.light
                  : SystemUiOverlayStyle.dark)
              .copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarIconBrightness: widget.dark ? Brightness.light : Brightness.dark,
              ),
      child: _flags.shield
          ? Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                height: widget.header,
                width: double.infinity,
                child: const AbsorbPointer(child: SizedBox.expand()),
              ),
            )
          : const SizedBox.shrink(),
    ),
  );
}

class _HomeDestination extends StatefulWidget {
  const _HomeDestination({required this.animation, required this.interactive, required this.child});

  final Animation<double> animation;
  final bool interactive;
  final Widget child;

  @override
  State<_HomeDestination> createState() => _HomeDestinationState();
}

class _HomeDestinationState extends State<_HomeDestination> {
  late bool _visible = widget.animation.value > 0;

  void _onTick() {
    final next = widget.animation.value > 0;
    if (next != _visible) setState(() => _visible = next);
  }

  @override
  void initState() {
    super.initState();
    widget.animation.addListener(_onTick);
  }

  @override
  void didUpdateWidget(_HomeDestination oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_onTick);
      widget.animation.addListener(_onTick);
    }
    _visible = widget.animation.value > 0;
  }

  @override
  void dispose() {
    widget.animation.removeListener(_onTick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _Destination(visible: _visible, interactive: widget.interactive, child: widget.child);
}

class _HomeFadeScrimPainter extends CustomPainter {
  _HomeFadeScrimPainter(this.animation, this.color) : super(repaint: animation);

  final Animation<double> animation;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final amount = animation.value;
    if (amount <= 0 || amount >= 1) return;
    canvas.drawRect(Offset.zero & size, Paint()..color = color.withValues(alpha: 1 - amount));
  }

  @override
  bool shouldRepaint(_HomeFadeScrimPainter oldDelegate) =>
      animation != oldDelegate.animation || color != oldDelegate.color;
}

class _EmptyUniverseNotice extends StatefulWidget {
  const _EmptyUniverseNotice({required this.animation, required this.label, required this.color});

  final Animation<double> animation;
  final String label;
  final Color color;

  @override
  State<_EmptyUniverseNotice> createState() => _EmptyUniverseNoticeState();
}

class _EmptyUniverseNoticeState extends State<_EmptyUniverseNotice> {
  late bool _visible = widget.animation.value < .5;

  void _onTick() {
    final next = widget.animation.value < .5;
    if (next || _visible) {
      _visible = next;
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    widget.animation.addListener(_onTick);
  }

  @override
  void didUpdateWidget(_EmptyUniverseNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_onTick);
      widget.animation.addListener(_onTick);
    }
    _visible = widget.animation.value < .5;
  }

  @override
  void dispose() {
    widget.animation.removeListener(_onTick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final alpha = (1 - 2 * widget.animation.value).clamp(0.0, 1.0);
    return RepaintBoundary(
      child: Center(
        child: Text(
          widget.label,
          style: TextStyle(color: widget.color.withValues(alpha: alpha)),
        ),
      ),
    );
  }
}

class _Destination extends StatelessWidget {
  const _Destination({required this.visible, required this.interactive, required this.child});

  final bool visible, interactive;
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
