import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show DeviceGestureSettings, DragStartBehavior;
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
    this.playerOpen,
    this.message,
  });

  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;
  final Widget? miniPlayer;
  final bool Function()? playerOpen;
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

  // Material switches ink immediately but fades the old indicator for 100 ms.
  // Refresh both indicators on touch. Keep the incoming focus node when
  // navigating by keyboard so traversal continues from the new selection.
  final _destinationKeys = List<Key>.generate(3, (_) => UniqueKey());
  void _navigate(int index) {
    if (index == _tab) return;
    setState(() {
      _destinationKeys[_tab] = UniqueKey();
      if (FocusManager.instance.highlightMode == FocusHighlightMode.touch) {
        _destinationKeys[index] = UniqueKey();
      }
      _tab = index;
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _layout);

  Widget _layout(BuildContext context, BoxConstraints bounds) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final media = MediaQuery.of(context);
    final bodyWidth = bounds.maxWidth - media.padding.horizontal;
    final gutter = compactGutter(bodyWidth);
    final top = media.padding.top + 6;
    final header = top + 65;
    final featured = widget.tracks.length >= 5;
    final bannerHeight = featured
        ? MusicHome.bannerHeightFor(
            context,
            header: header,
            width: bodyWidth,
            lead: widget.tracks.first,
          )
        : math.max(320.0, header + 64 + 8 * media.textScaler.scale(16));
    final home = _world == 0 && _tab == 0;
    final dark = theme.brightness == Brightness.dark;
    final style = measuredStyle(context, theme.textTheme.labelLarge!);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    Size measureLabel(String name) {
      final painter = TextPainter(
        text: TextSpan(text: name, style: style),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final size = painter.size;
      painter.dispose();
      return size;
    }

    final labels = s.universes.map(measureLabel).toList();
    final labelWidth = labels.map((size) => size.width).reduce(math.max);
    final labelHeight = labels.map((size) => size.height).reduce(math.max);
    // Keep the 64 dp standard pill, grow it when the scaled label needs
    // more room, and only show it when the two groups stay 16 dp apart.
    final extra = math.max(64.0, (labelWidth + 4).ceilToDouble());
    final label = labelHeight <= 48 && bodyWidth - 2 * gutter >= 252 + extra + 16;
    // Measure once per layout, outside the scroll listener.
    final glassHeader = _header(context, 0, label ? extra : 0);
    final solidHeader = _header(context, 1, label ? extra : 0);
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
        if (!popped && widget.playerOpen?.call() != true) _navigate(0);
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
                        left: gutter,
                        right: gutter,
                        child: switch (solid) {
                          0 => glassHeader,
                          1 => solidHeader,
                          _ => _header(context, solid, label ? extra : 0),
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
              FractionallySizedBox(
                widthFactor: .80,
                child: NavigationBar(
                  animationDuration: media.disableAnimations ? Duration.zero : Durations.medium2,
                  selectedIndex: _tab,
                  onDestinationSelected: _navigate,
                  destinations: [
                    NavigationDestination(
                      key: _destinationKeys[0],
                      icon: const Icon(Icons.home_outlined),
                      selectedIcon: const Icon(Icons.home_rounded),
                      label: s.home,
                    ),
                    NavigationDestination(
                      key: _destinationKeys[1],
                      icon: const Icon(Icons.explore_outlined),
                      selectedIcon: const Icon(Icons.explore_rounded),
                      label: s.explore,
                    ),
                    NavigationDestination(
                      key: _destinationKeys[2],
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

  Widget _header(BuildContext context, double solid, double extra) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    Widget group(Widget child) => ClipRSuperellipse(
      borderRadius: BorderRadius.circular(26),
      child: BackdropFilter.grouped(
        enabled: solid < 1,
        filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
        child: Material(
          animationDuration: Duration.zero,
          color: colors.primary.withValues(alpha: .70 + .30 * solid),
          child: Padding(padding: const EdgeInsets.all(3), child: child),
        ),
      ),
    );
    return BackdropGroup(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _Universes(
            group: group,
            names: s.universes,
            extra: extra,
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
                  disabledColor: colors.onPrimary,
                  icon: const Icon(Icons.search_rounded),
                ),
                IconButton(
                  tooltip: s.settings,
                  onPressed: null,
                  disabledColor: colors.onPrimary,
                  icon: const Icon(Icons.settings_outlined, size: 22),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Universes extends StatefulWidget {
  const _Universes({
    required this.group,
    required this.names,
    required this.extra,
    required this.selected,
    required this.onSelected,
  });
  final Widget Function(Widget) group;
  final List<String> names;
  final double extra;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  State<_Universes> createState() => _UniversesState();
}

class _UniversesState extends State<_Universes> {
  int? _pointer;
  double? _drag;
  bool _sliding = false;

  void _finish(DragEndDetails _) {
    final drag = _drag;
    if (drag == null) return;
    setState(() => _drag = null);
    widget.onSelected(drag.round());
  }

  @override
  Widget build(BuildContext context) {
    final held = _pointer != null;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final position = _drag ?? widget.selected.toDouble();
    // Subsequent fingers must not take over a drag or commit a cancelled preview.
    return AbsorbPointer(
      absorbing: held,
      child: Listener(
        onPointerDown: (event) {
          if (_pointer == null) setState(() => _pointer = event.pointer);
        },
        onPointerUp: (event) {
          if (event.pointer == _pointer) setState(() => _pointer = null);
        },
        // A pointer cancel after the drag wins the arena also reports dragEnd.
        onPointerCancel: (event) {
          if (event.pointer != _pointer) return;
          setState(() {
            _pointer = null;
            _drag = null;
          });
        },
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: held && !reduced ? 1.0 : 0.0),
          duration: reduced
              ? Duration.zero
              : held
              ? Durations.short4
              : Durations.medium3,
          curve: held ? Curves.easeOutCubic : Curves.easeOutBack,
          // Animate the outer labels' shares so Music–Books skips the Video label.
          builder: (_, lift, _) => TweenAnimationBuilder<Offset>(
            tween: Tween(end: Offset(math.max(0, 1 - position), math.max(0, position - 1))),
            duration: _drag != null || reduced ? Duration.zero : Durations.medium2,
            curve: Easing.standard,
            builder: (_, shares, _) => Transform.scale(
              // Grow around the moving pill so a long press doesn't push it sideways.
              origin: Offset(48 * (shares.dy - shares.dx), 0),
              scale: 1 + .035 * lift,
              transformHitTests: false,
              child: widget.group(_buttons(shares, lift)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buttons(Offset shares, double lift) {
    final colors = Theme.of(context).colorScheme;
    final label = widget.extra > 0;
    final names = widget.names;
    const icons = [
      Icons.music_note_rounded,
      Icons.smart_display_rounded,
      Icons.auto_stories_rounded,
    ];
    final extra = widget.extra;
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
                    foregroundColor: fill > 0 ? colors.primary : colors.onPrimary,
                    backgroundColor: colors.onPrimary.withValues(alpha: fill),
                    shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(23)),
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
                    ? 1 - const Interval(.12, 1, curve: Curves.easeIn).transform(2 * delta.abs())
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

    // A standard drag threshold can skip most of the first 24 dp to the midpoint.
    return MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 5)),
      child: GestureDetector(
        excludeFromSemantics: true,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (_) => setState(() {
          _sliding = true;
          _drag = progress;
        }),
        onHorizontalDragUpdate: (event) {
          final drag = _drag;
          if (drag != null) setState(() => _drag = (drag + event.delta.dx / 48).clamp(0.0, 2.0));
        },
        onHorizontalDragEnd: _finish,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            button(0, shares.dx),
            button(1, (1 - shares.dx - shares.dy).clamp(0, 1)),
            button(2, shares.dy),
          ],
        ),
      ),
    );
  }
}
