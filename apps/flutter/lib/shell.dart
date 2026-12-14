import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show DragStartBehavior;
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
                  if (amount < .5)
                    Center(
                      child: Opacity(opacity: 1 - 2 * amount, child: Text(s.noContent)),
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
                  animationDuration: media.disableAnimations ? Duration.zero : Durations.medium2,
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
              _Universes(
                group: group,
                names: s.universes,
                label: label,
                selected: _world,
                onSelected: (index) => setState(() => _world = index),
              ),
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
}

class _Universes extends StatefulWidget {
  const _Universes({
    required this.group,
    required this.names,
    required this.label,
    required this.selected,
    required this.onSelected,
  });
  final Widget Function(Widget) group;
  final List<String> names;
  final bool label;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  State<_Universes> createState() => _UniversesState();
}

class _UniversesState extends State<_Universes> {
  int? _pointer;
  double? _drag;
  bool _sliding = false;

  void _finish({bool cancel = false}) {
    final drag = _drag;
    if (drag == null) return;
    setState(() => _drag = null);
    if (!cancel) widget.onSelected(drag.round().clamp(0, 2));
  }

  @override
  Widget build(BuildContext context) {
    final held = _pointer != null;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final position = (_drag ?? widget.selected.toDouble()).clamp(0.0, 2.0);
    // Animate the outer labels' shares. A direct Music–Books switch skips Video's label.
    return Listener(
      onPointerDown: (event) {
        if (_pointer == null) setState(() => _pointer = event.pointer);
      },
      onPointerUp: (event) {
        if (event.pointer == _pointer) setState(() => _pointer = null);
      },
      // A pointer cancel after the drag wins the arena also reports dragEnd.
      onPointerCancel: (event) {
        if (event.pointer != _pointer) return;
        setState(() => _pointer = null);
        _finish(cancel: true);
      },
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: held && !reduced ? 1.0 : 0.0),
        duration: reduced
            ? Duration.zero
            : held
            ? Durations.short4
            : Durations.medium3,
        curve: held ? Curves.easeOutCubic : Curves.easeOutBack,
        builder: (_, lift, _) => Transform.scale(
          scale: 1 + .035 * lift,
          transformHitTests: false,
          child: widget.group(
            TweenAnimationBuilder<Offset>(
              tween: Tween(end: Offset(math.max(0, 1 - position), math.max(0, position - 1))),
              duration: _drag != null || reduced ? Duration.zero : Durations.medium2,
              curve: Easing.standard,
              builder: (_, shares, _) => _buttons(shares, lift),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buttons(Offset shares, double lift) {
    final label = widget.label;
    final names = widget.names;
    const icons = [
      Icons.music_note_rounded,
      Icons.smart_display_rounded,
      Icons.auto_stories_rounded,
    ];
    final extra = label ? 64.0 : 0.0;
    final progress = 1 - shares.dx + shares.dy;
    final nearest = progress.round();
    final delta = _sliding ? progress - nearest : 0.0;
    Widget button(int i, double share) {
      // Carry the entire selected button under the finger. Adjacent icons
      // make room before its edge reaches them.
      final carried = _sliding && nearest == i;
      if (_sliding) share = carried ? 1 : 0;
      // Skip mid-grey fills where the icon loses contrast over artwork.
      final fill = share < .5 ? 0.0 : .55 + .45 * const Interval(.5, .82).transform(share);
      final overlap = (i - nearest).abs() == 1 ? (i - nearest) * delta : 0.0;
      return Transform.translate(
        offset: Offset(carried ? 48 * delta : 0, 0),
        child: Transform.scale(
          scaleX: 1 + .035 * lift * share,
          scaleY: 1 + .075 * lift * share,
          child: Semantics(
            selected: widget.selected == i,
            child: TextButton(
              style:
                  TextButton.styleFrom(
                    foregroundColor: fill > 0 ? Colors.black : Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: fill),
                    padding: EdgeInsets.zero,
                    fixedSize: Size(48 + extra * share, 48),
                    animationDuration: Duration.zero,
                    minimumSize: const Size.square(48),
                    splashFactory: NoSplash.splashFactory,
                  ).copyWith(
                    overlayColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.pressed) ? Colors.transparent : null,
                    ),
                  ),
              onPressed: () {
                if (_drag != null) return;
                _sliding = false;
                widget.onSelected(i);
              },
              child: Opacity(
                opacity: carried
                    ? 1 - .8 * Curves.easeIn.transform(2 * delta.abs())
                    : 1 - const Interval(.12, .32).transform(overlap.clamp(0, 1)),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icons[i], size: 22, semanticLabel: names[i]),
                    if (label)
                      ExcludeSemantics(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: extra * share * share),
                          child: Opacity(
                            opacity: const Interval(.66, 1).transform(share),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: Text(names[i], maxLines: 1),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return GestureDetector(
      excludeFromSemantics: true,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (_) => setState(() {
        _sliding = true;
        _drag = progress;
      }),
      onHorizontalDragUpdate: (event) {
        if (_drag != null) setState(() => _drag = _drag! + event.delta.dx / 48);
      },
      onHorizontalDragCancel: () => _finish(cancel: true),
      onHorizontalDragEnd: (_) => _finish(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          button(0, shares.dx),
          button(1, (1 - shares.dx - shares.dy).clamp(0, 1)),
          button(2, shares.dy),
        ],
      ),
    );
  }
}
