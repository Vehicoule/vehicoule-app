import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../downloads/downloads_flow.dart';
import '../explore/explore_flow.dart';
import '../home/banner_progress.dart';
import '../home/music_home.dart' show MusicHome;
import '../music/library_flow.dart';
import '../music/media_card.dart';
import '../music/media_row.dart';
import '../music/track_actions.dart';
import '../player/queue_pane.dart' show buildQueueRowContent;
import '../playback.g.dart';
import '../playback_clock.dart';
import '../plugins/first_run_sheet.dart';
import '../plugins/plugins_controller.dart';
import '../plugins/sources_plugins_page.dart';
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
/// Follows the Zinc/Graphite tokens with zero hardcoded colors, zero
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
    this.pendingPluginUpdates = 0,
    this.onOpenSources,
    // ── Desktop player bar (all optional) ──
    this.progress,
    this.onToggle,
    this.onLike,
    this.onSeek,
    this.onNext,
    this.onPrevious,
    this.queue,
    this.lyrics,
    this.lyricsLoading = false,
    this.onRequestLyrics,
    this.onRetryLyrics,
  });

  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play, favorite;
  final Object? playbackIdentity;
  final String? message;
  final AppSettingsController? settings;
  final PluginsController? pluginsController;
  final int pendingPluginUpdates;
  final VoidCallback? onOpenSources;

  /// Live playback position for the seek bar.
  final ValueListenable<Position?>? progress;

  /// Play/pause toggle for the current track.
  final VoidCallback? onToggle;

  /// Like toggle for the current track.
  final VoidCallback? onLike;

  /// Seek request callback.
  final ValueChanged<PlaybackSeek>? onSeek;

  /// Skip to next / previous track.
  final VoidCallback? onNext, onPrevious;

  /// Current queue snapshot for the side pane.
  final QueueSnapshot? queue;

  /// Current lyrics result for the side pane.
  final LyricsResult? lyrics;
  final bool lyricsLoading;
  final VoidCallback? onRequestLyrics, onRetryLyrics;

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

  /// Height of the persistent bottom player bar.
  static const double playerBarHeight = 88;
}

enum _SidePane { none, queue, lyrics }

class _ExpandedShellState extends State<ExpandedShell> with TickerProviderStateMixin {
  // ── Navigation state ──
  int _world = 0;
  int _tab = 0; // 0=Home, 1=Explore, 2=Library, 3=Downloads
  bool _settingsOpen = false;
  bool _sourcesOpen = false;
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

  // ── Pointer cancellation ──
  final _homePointers = PagePointers();
  final _settingsPointers = PagePointers();
  final _sourcesPointers = PagePointers();
  final _worldLibraryPointers = PagePointers();

  // ── Banner progress for MusicHome ──
  late final _homeFade = AnimationController(vsync: this, value: 1);
  late final _homeCurve = CurvedAnimation(parent: _homeFade, curve: Easing.standard);
  late final _banner = BannerProgress(_homeCurve, featured: widget.tracks.length >= 5);

  // ── Plugins observation ──
  PluginsController? _observedPlugins;
  bool _firstRunSheetShown = false;

  PluginsController? get _pluginsController =>
      widget.pluginsController ?? PluginsScope.maybeOf(context);

  int get _effectivePendingUpdates {
    if (widget.pendingPluginUpdates > 0) return widget.pendingPluginUpdates;
    return _pluginsController?.pendingUpdateCount ?? 0;
  }

  // ── Destination visibility ──
  bool get _isHome => !_settingsOpen && !_sourcesOpen && _world == 0 && _tab == 0;
  bool get _isExplore => !_settingsOpen && !_sourcesOpen && _world == 0 && _tab == 1;
  bool get _isLibrary => !_settingsOpen && !_sourcesOpen && _world == 0 && _tab == 2;
  bool get _isWorldLibrary => !_settingsOpen && !_sourcesOpen && _world != 0 && _tab == 2;
  bool get _isDownloads => !_settingsOpen && !_sourcesOpen && _tab == 3;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
  void didUpdateWidget(ExpandedShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    _banner.featured = widget.tracks.length >= 5;
    if (_settingsOpen && (widget.settings ?? AppSettingsScope.maybeOf(context)) == null) {
      _settingsOpen = false;
    }
    if (_sourcesOpen && _pluginsController == null) {
      _sourcesOpen = false;
    }
  }

  void _onPluginsChanged() {
    final plugins = _observedPlugins;
    if (plugins == null || !mounted) return;
    setState(() {});
    if (!_firstRunSheetShown && plugins.needsFirstRunPrompt && !_sourcesOpen && !_settingsOpen) {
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

  void _cancelPointers() {
    _homePointers.cancel();
    _settingsPointers.cancel();
    _sourcesPointers.cancel();
    _worldLibraryPointers.cancel();
    _explore.currentState?.cancelPointers();
    _library.currentState?.cancelPointers();
    _downloads.currentState?.cancelPointers();
  }

  // ── Navigation actions ──

  void _selectWorld(int index) {
    if (index == _world) return;
    _cancelPointers();
    setState(() {
      _world = index;
      _settingsOpen = false;
      _sourcesOpen = false;
      _sidePane = _SidePane.none;
      if (_tab == 3) _tab = 2; // Downloads is shared; return to Library per-universe.
      _visitedExplore |= _isExplore;
      if (_isWorldLibrary) _visitedWorldLibrary[_world - 1] = true;
    });
  }

  void _selectTab(int index) {
    if (_settingsOpen || _sourcesOpen) {
      _cancelPointers();
      setState(() {
        _settingsOpen = false;
        _sourcesOpen = false;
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

  void _openSettings() {
    if (_settingsOpen) return;
    _cancelPointers();
    setState(() {
      _settingsOpen = true;
      _sourcesOpen = false;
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
      _visitedSources = true;
    });
  }

  void _exitSources() {
    if (!_sourcesOpen) return;
    _cancelPointers();
    setState(() => _sourcesOpen = false);
  }

  void _toggleSidePane(_SidePane pane) {
    setState(() {
      _sidePane = _sidePane == pane ? _SidePane.none : pane;
      if (_sidePane == _SidePane.lyrics) widget.onRequestLyrics?.call();
    });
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

    // Desktop content header: modest fixed clearance (no floating top bar).
    const header = 24.0;

    final actions = TrackActions(
      current: widget.current,
      playbackIdentity: widget.playbackIdentity,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
    );

    final sidebar = _Sidebar(
      extended: extended,
      width: navWidth,
      world: _world,
      tab: _tab,
      settingsOpen: _settingsOpen,
      sourcesOpen: _sourcesOpen,
      pendingUpdates: pendingUpdates,
      universes: s.universes,
      onSelectWorld: _selectWorld,
      onSelectTab: _selectTab,
      onOpenSettings: settingsController != null ? _openSettings : null,
    );

    final content = _buildContent(header, actions, settingsController, pluginsController);

    final playerBar = _DesktopPlayerBar(
      current: widget.current,
      playing: widget.playing,
      progress: widget.progress,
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
    );

    Widget? sidePane;
    if (showSidePane) {
      sidePane = switch (_sidePane) {
        _SidePane.queue => _QueueSidePane(
          queue: widget.queue,
          onClose: () => setState(() => _sidePane = _SidePane.none),
        ),
        _SidePane.lyrics => _LyricsSidePane(
          lyrics: widget.lyrics,
          loading: widget.lyricsLoading,
          onRetry: widget.onRetryLyrics,
          onClose: () => setState(() => _sidePane = _SidePane.none),
        ),
        _SidePane.none => null,
      };
    }

    return PopScope(
      canPop: _tab == 0 && !_settingsOpen && !_sourcesOpen && _sidePane == _SidePane.none,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (_sidePane != _SidePane.none) {
          setState(() => _sidePane = _SidePane.none);
          return;
        }
        if (_sourcesOpen) {
          _exitSources();
          return;
        }
        if (_settingsOpen) {
          _exitSettings();
          return;
        }
        if (_isDownloads) {
          if (_downloads.currentState?.pop() == true) return;
          _selectTab(2);
          return;
        }
        if (_isLibrary && _library.currentState?.pop() == true) return;
        if (_isExplore && _explore.currentState?.pop() == true) return;
        if (_tab != 0) _selectTab(0);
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
                      SizedBox(width: ExpandedShellBreakpoints.sidePanePanelWidth, child: sidePane),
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

    return LayoutBuilder(
      builder: (context, contentBounds) {
        final contentWidth = contentBounds.maxWidth;
        final featured = widget.tracks.length >= 5;
        final lead = featured ? widget.tracks.first : null;

        final bannerHeight = featured
            ? MusicHome.bannerHeightFor(context, header: header, width: contentWidth, lead: lead!)
            : 0.0;
        _banner.resize(featured ? bannerHeight - header : 0);

        final home = _homePointers.listen(
          MusicHome(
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
          ),
        );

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
            if (_world != 0 && !_settingsOpen && !_sourcesOpen && (_tab == 0 || _tab == 1))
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
                    play: widget.play,
                    favorite: widget.favorite,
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
                visible: _settingsOpen && !_sourcesOpen,
                interactive: _settingsOpen && !_sourcesOpen,
                child: ColoredBox(
                  color: canvas,
                  child: _settingsPointers.listen(
                    SettingsPage(
                      scroll: _settingsScroll,
                      header: header,
                      controller: settingsController,
                      pendingPluginUpdates: pendingUpdates,
                      onOpenSources:
                          widget.onOpenSources ?? (pluginsController != null ? _openSources : null),
                    ),
                  ),
                ),
              ),
            // ── Sources & Plugins (shared) ──
            if (_visitedSources && pluginsController != null)
              _Pane(
                visible: _sourcesOpen,
                interactive: _sourcesOpen,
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
    required this.pendingUpdates,
    required this.universes,
    required this.onSelectWorld,
    required this.onSelectTab,
    required this.onOpenSettings,
  });

  final bool extended;
  final double width;
  final int world;
  final int tab;
  final bool settingsOpen;
  final bool sourcesOpen;
  final int pendingUpdates;
  final List<String> universes;
  final ValueChanged<int> onSelectWorld;
  final ValueChanged<int> onSelectTab;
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

    final navActive = !settingsOpen && !sourcesOpen;

    return SizedBox(
      width: width,
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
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

class _DesktopPlayerBar extends StatelessWidget {
  const _DesktopPlayerBar({
    required this.current,
    required this.playing,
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
  });

  final Track? current;
  final bool playing;
  final ValueListenable<Position?>? progress;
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
        child: SizedBox(
          height: ExpandedShellBreakpoints.playerBarHeight,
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
    final position = progress?.value;
    final hasDuration = position != null && position.durationMs > 0;
    final fraction = position.fraction;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        // ── Seek bar ──
        SizedBox(
          height: 16,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              activeTrackColor: colors.primary,
              inactiveTrackColor: colors.outlineVariant,
              thumbColor: colors.primary,
              overlayColor: colors.primary.withValues(alpha: 0.12),
            ),
            child: Slider(
              key: const ValueKey('player-seek'),
              value: fraction,
              onChanged: hasDuration && onSeek != null ? (_) {} : null,
            ),
          ),
        ),
        // ── Controls row ──
        Expanded(
          child: Row(
            children: [
              Cover(asset: track.artworkAsset, size: 56, radius: AppRadius.thumbInner),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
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
  const _QueueSidePane({required this.queue, required this.onClose});

  final QueueSnapshot? queue;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final theme = Theme.of(context);
    final entries = queue?.entries ?? const <QueueEntry>[];
    final currentIndex = queue?.currentIndex ?? -1;

    final upcoming = currentIndex >= 0 && currentIndex + 1 < entries.length
        ? entries.sublist(currentIndex + 1)
        : entries;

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
                    padding: const EdgeInsets.all(8),
                    itemCount: upcoming.length,
                    itemBuilder: (context, index) {
                      final entry = upcoming[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.groupGap),
                        child: Material(
                          color: colors.surface,
                          shape: g2Border(BorderRadius.circular(AppRadius.card)),
                          clipBehavior: Clip.antiAlias,
                          child: buildQueueRowContent(
                            track: entry.track,
                            index: index,
                            count: upcoming.length,
                            theme: theme,
                            strings: s,
                            interactive: false,
                          ),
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
    required this.onRetry,
    required this.onClose,
  });

  final LyricsResult? lyrics;
  final bool loading;
  final VoidCallback? onRetry;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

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
          Expanded(child: _buildBody(context, s, colors, text)),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, Strings s, ColorScheme colors, TextTheme text) {
    if (loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox.square(
              dimension: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(height: 12),
            Text(s.loadingLyrics, style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
          ],
        ),
      );
    }

    final result = lyrics;
    if (result == null || result.status != LyricsStatus.text) {
      final message = switch (result?.status) {
        LyricsStatus.instrumental => s.lyricsInstrumental,
        LyricsStatus.offline => s.lyricsOffline,
        LyricsStatus.failed => s.lyricsFailed,
        _ => s.lyricsUnavailable,
      };
      final canRetry =
          result?.status == LyricsStatus.failed || result?.status == LyricsStatus.offline;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lyrics_outlined, size: 32, color: colors.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
              ),
              if (canRetry && onRetry != null) ...[
                const SizedBox(height: 16),
                FilledButton.tonal(
                  key: const ValueKey('lyrics-pane-retry'),
                  onPressed: onRetry,
                  style: FilledButton.styleFrom(minimumSize: const Size(88, 48)),
                  child: Text(s.retry),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final lines = result.synced != null && result.synced!.trim().isNotEmpty
        ? result.synced!.split('\n')
        : (result.plain ?? '').split('\n');

    return ListView.builder(
      key: const ValueKey('lyrics-pane-list'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      itemCount: lines.length,
      itemBuilder: (context, index) {
        final line = lines[index].trim();
        final display = line.replaceFirst(RegExp(r'^\[\d{2}:\d{2}\.\d{2,3}\]\s*'), '');
        if (display.isEmpty) return const SizedBox(height: 12);
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(display, style: text.titleMedium?.copyWith(height: 1.3)),
        );
      },
    );
  }
}
