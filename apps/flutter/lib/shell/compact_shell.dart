import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../explore/explore_flow.dart';
import '../home/music_home.dart' show MusicHome;
import '../playback.g.dart';
import '../strings.dart';
import '../theme.dart';
import '../ui/press.dart';
import '../ui/retained_page.dart';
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
  });

  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play, favorite;
  final Widget? miniPlayer;
  final Object? playbackIdentity;
  final bool Function()? onPlayerBack;
  final String? message;

  @override
  State<CompactShell> createState() => _CompactShellState();
}

class _CompactShellState extends State<CompactShell> with SingleTickerProviderStateMixin {
  // Three universe controls and two disabled utilities, plus both capsule insets.
  static const _headerWidthWithUtilities = 5 * 48 + 2 * 6;
  static const _headerGap = 12.0;

  int _tab = 0, _world = 0;
  final _scroll = ScrollController();
  late final _solid = ValueNotifier<double>(widget.tracks.length >= 5 ? 0 : 1);
  late final _chromeFlags = ValueNotifier((
    darkIcons: _solid.value >= .35,
    shield: _solid.value >= .95,
  ));
  final _homePointers = PagePointers();
  final _headerPointers = PagePointers();
  final _exploreController = ExploreFlowController();
  late final _homeFade = AnimationController(vsync: this, value: 1, duration: Durations.medium2);
  late final _homeCurve = CurvedAnimation(parent: _homeFade, curve: Easing.standard);
  // Material switches ink immediately but fades the old indicator for 100 ms.
  // Refresh both indicators on touch; keep keyboard focus on the new item.
  final _destinationKeys = List<Key>.generate(3, (_) => UniqueKey());

  bool _featured = false, _exploreSubpage = false;
  Key? _exploreRouteKey;
  double _header = 0, _bannerHeight = 0;
  Object? _bannerKey, _extraKey, _homeKey, _exploreKey;
  double _cachedBannerHeight = 0, _cachedExtra = 0;
  Widget? _cachedHome, _cachedExplore;
  bool _reduced = false;
  double _fadeTarget = 1;

  bool get _isHome => _world == 0 && _tab == 0;
  bool get _isExplore => _world == 0 && _tab == 1;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_syncSolid);
    _homeFade.addListener(_syncSolid);
    _exploreController.addListener(_syncExploreSubpage);
  }

  @override
  void didUpdateWidget(CompactShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Parent updates may pass new playback state or mutate Track.liked in place.
    _cachedHome = null;
    _cachedExplore = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    _syncHomeFade();
  }

  void _syncHomeFade() {
    final target = _isHome ? 1.0 : 0.0;
    if (_reduced || _isExplore) {
      if (_homeFade.isAnimating || _homeFade.value != target) _homeFade.value = target;
    } else if (_fadeTarget != target) {
      _homeFade.animateTo(target);
    }
    _fadeTarget = target;
  }

  @override
  void dispose() {
    _exploreController
      ..removeListener(_syncExploreSubpage)
      ..dispose();
    _scroll
      ..removeListener(_syncSolid)
      ..dispose();
    _homeCurve.dispose();
    _homeFade
      ..removeListener(_syncSolid)
      ..dispose();
    _solid.dispose();
    _chromeFlags.dispose();
    super.dispose();
  }

  void _syncExploreSubpage() {
    final nextSubpage = _exploreController.isSubpage;
    final nextRouteKey = _exploreController.topRouteKey;
    if (_isExplore && (_exploreSubpage != nextSubpage || _exploreRouteKey != nextRouteKey)) {
      _headerPointers.cancel();
    }
    setState(() {
      _exploreSubpage = nextSubpage;
      _exploreRouteKey = nextRouteKey;
    });
  }

  double _computeSolid() {
    if (!_featured) return 1;
    final offset = _scroll.hasClients ? _scroll.offset : 0.0;
    return 1 - _homeCurve.value * MusicHome.bannerOpacity(_bannerHeight - _header - offset);
  }

  void _syncSolid() {
    final next = _computeSolid();
    _solid.value = next;
    _chromeFlags.value = (darkIcons: next >= .35, shield: next >= .95);
  }

  void _cancelPagePointers() {
    _homePointers.cancel();
    _exploreController.cancelPointers();
  }

  void _navigate(int index) {
    if (index == _tab) {
      if (_isExplore) _exploreController.popToRootOrScrollTop();
      return;
    }
    final wasSubpageBar = _isExplore && _exploreSubpage;
    _cancelPagePointers();
    setState(() {
      _destinationKeys[_tab] = UniqueKey();
      if (FocusManager.instance.highlightMode == FocusHighlightMode.touch) {
        _destinationKeys[index] = UniqueKey();
      }
      _tab = index;
    });
    if (wasSubpageBar != (_isExplore && _exploreSubpage)) _headerPointers.cancel();
    _syncHomeFade();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _layout);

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
    final featured = widget.tracks.length >= 5;
    final lead = featured ? widget.tracks.first : null;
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
      lead?.id,
      lead?.title,
      lead?.artist,
      textEnv,
      theme.textTheme.displayMedium,
      theme.textTheme.titleMedium,
      theme.textTheme.labelSmall,
    );
    if (_bannerKey != bannerKey) {
      _bannerKey = bannerKey;
      _cachedBannerHeight = featured
          ? MusicHome.bannerHeightFor(context, header: header, width: bodyWidth, lead: lead!)
          : 0.0;
    }
    final bannerHeight = _cachedBannerHeight;
    final dark = theme.brightness == Brightness.dark;
    final motion = _reduced ? Duration.zero : Durations.medium2;
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;

    if (_featured != featured || _header != header || _bannerHeight != bannerHeight) {
      _featured = featured;
      _header = header;
      _bannerHeight = bannerHeight;
      // Layout may change the banner extent. Publish after layout, never during it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncSolid();
      });
    }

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

    final homeKey = (header, bannerHeight);
    if (_cachedHome == null || _homeKey != homeKey) {
      _homeKey = homeKey;
      _cachedHome = _homePointers.listen(
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) {
            if (notification.depth == 0 && notification.metrics.axis == Axis.vertical) {
              _syncSolid();
            }
            return false;
          },
          child: MusicHome(
            scroll: _scroll,
            header: header,
            bannerHeight: bannerHeight,
            tracks: widget.tracks,
            playbackIdentity: widget.playbackIdentity,
            current: widget.current,
            playing: widget.playing,
            play: widget.play,
            favorite: widget.favorite,
          ),
        ),
      );
    }

    final exploreKey = (header, _isExplore, canvas);
    if (_cachedExplore == null || _exploreKey != exploreKey) {
      _exploreKey = exploreKey;
      _cachedExplore = ColoredBox(
        color: canvas,
        child: ExploreFlow(
          controller: _exploreController,
          header: header,
          active: _isExplore,
          tracks: widget.tracks,
          playbackIdentity: widget.playbackIdentity,
          current: widget.current,
          playing: widget.playing,
          play: widget.play,
          favorite: widget.favorite,
        ),
      );
    }

    final miniPlayer = widget.miniPlayer ?? const SizedBox(width: double.infinity);
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (widget.onPlayerBack?.call() == true) return;
        if (_isExplore && _exploreController.pop()) return;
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
              AnimatedBuilder(
                animation: _homeCurve,
                child: _cachedHome,
                builder: (_, homeChild) {
                  final amount = _homeCurve.value;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      RetainedPage(visible: amount > 0, interactive: _isHome, child: homeChild!),
                      if (amount > 0 && amount < 1)
                        IgnorePointer(
                          child: ColoredBox(color: canvas.withValues(alpha: 1 - amount)),
                        ),
                      if (!_isHome && !_isExplore && amount < .5)
                        Center(
                          child: Text(
                            s.noContent,
                            style: TextStyle(
                              color: colors.onSurface.withValues(
                                alpha: (1 - 2 * amount).clamp(0.0, 1.0),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              RetainedPage(visible: _isExplore, interactive: _isExplore, child: _cachedExplore!),
              ValueListenableBuilder<({bool darkIcons, bool shield})>(
                valueListenable: _chromeFlags,
                builder: (_, flags, _) {
                  return AnnotatedRegion<SystemUiOverlayStyle>(
                    value:
                        (dark || !flags.darkIcons
                                ? SystemUiOverlayStyle.light
                                : SystemUiOverlayStyle.dark)
                            .copyWith(
                              statusBarColor: Colors.transparent,
                              systemNavigationBarColor: Colors.transparent,
                              systemNavigationBarIconBrightness: dark
                                  ? Brightness.light
                                  : Brightness.dark,
                            ),
                    child: flags.shield
                        ? Align(
                            alignment: Alignment.topCenter,
                            child: SizedBox(
                              height: header,
                              width: double.infinity,
                              child: const AbsorbPointer(child: SizedBox.expand()),
                            ),
                          )
                        : const SizedBox.shrink(),
                  );
                },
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
                    showUtilities: headerWidth >= _headerWidthWithUtilities + _headerGap,
                  ),
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.message != null)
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
                        icon: Icon(icon),
                        selectedIcon: Icon(selected),
                        label: label,
                      ),
                  ],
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
    required bool showUtilities,
  }) {
    final chrome = shellChromeColors(colors);
    Widget capsule(Widget child) => TopBarCapsule(
      materialKey: const ValueKey('shell-capsule'),
      chrome: chrome,
      solid: _solid,
      child: child,
    );

    Widget utilitiesCapsule() => capsule(
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TopBarIconButton(
            tooltip: s.search,
            icon: Icons.search_rounded,
            chrome: chrome,
            onPressed: null,
          ),
          TopBarIconButton(
            tooltip: s.settings,
            icon: Icons.settings_rounded,
            chrome: chrome,
            onPressed: null,
          ),
        ],
      ),
    );

    if (_isExplore && _exploreSubpage) {
      final override = _exploreController.buildTopBar(
        context,
        current: widget.current,
        playing: widget.playing,
        playbackIdentity: widget.playbackIdentity,
        play: widget.play,
      );
      if (override != null) {
        final trailing = switch (override.trailingActions) {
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
              onPressed: override.onBack,
            ),
          ),
          trailing: trailing,
        );
      }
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
          final wasSubpageBar = _isExplore && _exploreSubpage;
          _cancelPagePointers();
          setState(() => _world = index);
          if (wasSubpageBar != (_isExplore && _exploreSubpage)) _headerPointers.cancel();
          _syncHomeFade();
        },
      ),
      trailing: showUtilities ? utilitiesCapsule() : null,
    );
  }
}
