import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'home.dart';
import 'playback.g.dart';
import 'strings.dart';

class CompactShell extends StatefulWidget {
  const CompactShell({
    super.key,
    required this.tracks,
    required this.current,
    required this.playing,
    required this.play,
    required this.favorite,
    this.miniPlayer,
    this.message,
  });

  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;
  final Widget? miniPlayer;
  final String? message;

  @override
  State<CompactShell> createState() => _CompactShellState();
}

class _CompactShellState extends State<CompactShell> {
  int _tab = 0;
  int _world = 0;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _navigate(int index) => setState(() => _tab = index);

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final media = MediaQuery.of(context);
    final top = media.padding.top + 6;
    final header = top + 65;
    final bannerHeight = math.max(320.0, header + 64 + 8 * media.textScaler.scale(16));
    final home = _world == 0 && _tab == 0;
    final featured = widget.tracks.length >= 5;
    final dark = theme.brightness == Brightness.dark;
    // Outside the banner fade, scrolling only moves the feed.
    final glassHeader = _header(context, 0);
    final solidHeader = _header(context, 1);
    final feed = MusicHome(
      scroll: _scroll,
      header: header,
      bannerHeight: bannerHeight,
      tracks: widget.tracks,
      current: widget.current,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
    );
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _navigate(0);
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          bottom: false,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: home ? 1 : 0),
            duration: media.disableAnimations ? Duration.zero : Durations.medium2,
            curve: Easing.standard,
            child: feed,
            builder: (context, amount, feed) => ListenableBuilder(
              listenable: _scroll,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Visibility(
                    visible: amount > 0,
                    maintainState: true,
                    child: IgnorePointer(
                      ignoring: !home,
                      child: Opacity(opacity: amount, child: feed),
                    ),
                  ),
                  if (amount < 1)
                    Center(
                      child: Opacity(opacity: 1 - amount, child: Text(s.noContent)),
                    ),
                ],
              ),
              builder: (context, child) {
                final offset = _scroll.hasClients ? _scroll.offset : 0.0;
                final solid = featured
                    ? 1 - amount * MusicHome.bannerOpacity(bannerHeight - header - offset)
                    : 1.0;
                return AnnotatedRegion<SystemUiOverlayStyle>(
                  value:
                      (dark || solid < .35 ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
                          .copyWith(
                            statusBarColor: Colors.transparent,
                            systemNavigationBarColor: Colors.transparent,
                            systemNavigationBarIconBrightness: dark
                                ? Brightness.light
                                : Brightness.dark,
                          ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      child!,
                      Positioned(
                        top: top,
                        left: 14,
                        right: 14,
                        child: switch (solid) {
                          0 => glassHeader,
                          1 => solidHeader,
                          _ => _header(context, solid),
                        },
                      ),
                    ],
                  ),
                );
              },
            ),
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
              AnimatedSize(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : Durations.medium2,
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: widget.miniPlayer ?? const SizedBox(width: double.infinity),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: NavigationBar(
                  height: 72,
                  animationDuration: media.disableAnimations ? Duration.zero : Durations.medium2,
                  labelTextStyle: WidgetStateProperty.resolveWith((states) {
                    final selected = states.contains(WidgetState.selected);
                    return theme.textTheme.labelLarge!.copyWith(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected
                          ? theme.colorScheme.onSurface
                          : theme.colorScheme.onSurfaceVariant,
                    );
                  }),
                  indicatorColor: theme.colorScheme.surface,
                  elevation: 0,
                  backgroundColor: theme.scaffoldBackgroundColor,
                  selectedIndex: _tab,
                  onDestinationSelected: _navigate,
                  destinations: [
                    NavigationDestination(
                      icon: const Icon(Icons.home_outlined),
                      selectedIcon: const Icon(Icons.home_rounded),
                      label: s.home,
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.explore_outlined),
                      selectedIcon: const Icon(Icons.explore_rounded),
                      label: s.explore,
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.library_books_outlined),
                      selectedIcon: const Icon(Icons.library_books_rounded),
                      label: s.library,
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

  Widget _header(BuildContext context, double solid) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final smoke = colors.brightness == Brightness.dark
        ? colors.surfaceContainerLow
        : colors.onSurfaceVariant;
    Widget group(Widget child) => ClipRSuperellipse(
      borderRadius: BorderRadius.circular(26),
      child: BackdropFilter.grouped(
        enabled: solid < 1,
        filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
        child: Material(
          animationDuration: Duration.zero,
          color: Color.lerp(const Color(0x94080a0e), smoke, solid),
          child: Padding(padding: const EdgeInsets.all(3), child: child),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final label = bounds.maxWidth >= 332 && MediaQuery.textScalerOf(context).scale(14) <= 17;
        return BackdropGroup(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              group(_universes(s.universes, label)),
              group(
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: s.search,
                      onPressed: null,
                      disabledColor: Colors.white,
                      icon: const Icon(Icons.search_rounded),
                    ),
                    IconButton(
                      tooltip: s.settings,
                      onPressed: null,
                      disabledColor: Colors.white,
                      icon: const Icon(Icons.settings_outlined, size: 22),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _universes(List<String> names, bool label) {
    const icons = [
      Icons.music_note_rounded,
      Icons.smart_display_rounded,
      Icons.auto_stories_rounded,
    ];
    final extra = label ? 64.0 : 0.0;
    // Animate the outer labels' shares. A direct Music–Books switch skips Video's label.
    return TweenAnimationBuilder<Offset>(
      tween: Tween(end: Offset(_world == 0 ? 1 : 0, _world == 2 ? 1 : 0)),
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : Durations.medium2,
      curve: Easing.standard,
      builder: (context, shares, _) {
        // Dim the capsule as it crosses an unselected middle destination.
        final strength = 1.0 - 2.0 * math.min(shares.dx, shares.dy);
        final left = 48 * (1 - shares.dx + shares.dy);
        Widget button(int i, double before, double share) {
          final width = 48 + extra * share;
          final center = 48 * i + 24 + extra * before;
          final overPill = strength > .5 && center >= left && center <= left + 48 + extra;
          return Semantics(
            selected: _world == i,
            child: TextButton(
              style: TextButton.styleFrom(
                foregroundColor: overPill ? Colors.black : Colors.white,
                padding: EdgeInsets.zero,
                fixedSize: Size(width, 48),
                animationDuration: Duration.zero,
                minimumSize: const Size.square(48),
              ),
              onPressed: () => setState(() => _world = i),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icons[i], size: 22, semanticLabel: names[i]),
                  if (label)
                    ExcludeSemantics(
                      child: SizedBox(
                        width: extra * share,
                        child: Opacity(
                          opacity: const Interval(.84, 1).transform(share),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(names[i], maxLines: 1),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        }

        return Stack(
          children: [
            Positioned(
              left: left,
              width: 48 + extra,
              top: 0,
              bottom: 0,
              child: Ink(
                decoration: ShapeDecoration(
                  color: Colors.white.withValues(alpha: strength),
                  shape: const StadiumBorder(),
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                button(0, 0, shares.dx),
                button(1, shares.dx, (1 - shares.dx - shares.dy).clamp(0, 1)),
                button(2, 1 - shares.dy, shares.dy),
              ],
            ),
          ],
        );
      },
    );
  }
}
