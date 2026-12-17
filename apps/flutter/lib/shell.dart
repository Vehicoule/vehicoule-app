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
    this.playbackIdentity,
    required this.current,
    required this.playing,
    required this.play,
    required this.favorite,
    this.miniPlayer,
    this.onPlayerBack,
    this.message,
  });

  final List<Track> tracks;
  final Object? playbackIdentity;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;
  final Widget? miniPlayer;
  final bool Function()? onPlayerBack;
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
        : 0.0;
    final home = _world == 0 && _tab == 0;
    final dark = theme.brightness == Brightness.dark;
    final motion = media.disableAnimations ? Duration.zero : Durations.medium2;
    final miniPlayer = widget.miniPlayer ?? const SizedBox(width: double.infinity);
    var labelWidth = 0.0;
    var labelHeight = 0.0;
    for (final name in s.universes) {
      final size = measureText(context, name, theme.textTheme.labelLarge!);
      labelWidth = math.max(labelWidth, size.width);
      labelHeight = math.max(labelHeight, size.height);
    }
    // Keep the 64 dp standard pill, grow it when the scaled label needs
    // more room, and only show it when the two groups stay 16 dp apart.
    final pillWidth = math.max(64.0, (labelWidth + 4).ceilToDouble());
    final extra = labelHeight <= 48 && bodyWidth - 2 * gutter >= 252 + pillWidth + 16
        ? pillWidth
        : 0.0;
    final colors = theme.colorScheme;
    // Build the header once per layout; only its tint follows the scroll.
    final headerBar = _header(s, colors, extra);
    final feed = MusicHome(
      scroll: _scroll,
      header: header,
      bannerHeight: bannerHeight,
      tracks: widget.tracks,
      playbackIdentity: widget.playbackIdentity,
      current: widget.current,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
    );
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && widget.onPlayerBack?.call() != true) _navigate(0);
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          bottom: false,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: home ? 1 : 0),
            duration: motion,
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
                    child: ExcludeSemantics(
                      excluding: !home,
                      child: ExcludeFocus(
                        excluding: !home,
                        child: IgnorePointer(
                          ignoring: !home,
                          child: Opacity(opacity: amount, child: feed),
                        ),
                      ),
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
                        child: _HeaderTint(solid, child: headerBar),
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
              if (media.disableAnimations)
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
                    for (final (index, (label, icon, selected)) in [
                      (s.home, Icons.home_outlined, Icons.home_rounded),
                      (s.explore, Icons.explore_outlined, Icons.explore_rounded),
                      (s.library, Icons.library_books_outlined, Icons.library_books_rounded),
                    ].indexed)
                      NavigationDestination(
                        key: _destinationKeys[index],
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

  Widget _header(Strings s, ColorScheme colors, double extra) {
    Widget group(Widget child) => ClipRSuperellipse(
      borderRadius: BorderRadius.circular(26),
      child: Builder(
        builder: (context) {
          final solid = context.dependOnInheritedWidgetOfExactType<_HeaderTint>()!.solid;
          return BackdropFilter.grouped(
            enabled: solid < 1,
            filter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
            child: Material(
              animationDuration: Duration.zero,
              color: colors.primary.withValues(alpha: .70 + .30 * solid),
              child: Padding(padding: const EdgeInsets.all(3), child: child),
            ),
          );
        },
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
                  disabledColor: colors.onPrimary.withValues(alpha: .60),
                  icon: const Icon(Icons.search_rounded),
                ),
                IconButton(
                  tooltip: s.settings,
                  onPressed: null,
                  disabledColor: colors.onPrimary.withValues(alpha: .60),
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

class _HeaderTint extends InheritedWidget {
  const _HeaderTint(this.solid, {required super.child});

  final double solid;

  @override
  bool updateShouldNotify(_HeaderTint oldWidget) => solid != oldWidget.solid;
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
  static const _icons = [
    Icons.music_note_rounded,
    Icons.smart_display_rounded,
    Icons.auto_stories_rounded,
  ];
  static final _pillStyle = ButtonStyle(
    shape: WidgetStatePropertyAll(
      RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(23)),
    ),
    padding: const WidgetStatePropertyAll(EdgeInsets.zero),
    animationDuration: Duration.zero,
    minimumSize: const WidgetStatePropertyAll(Size.square(48)),
    splashFactory: NoSplash.splashFactory,
    overlayColor: const WidgetStateProperty.fromMap({WidgetState.pressed: Colors.transparent}),
  );

  int? _pointer;
  double? _drag;
  bool _sliding = false;

  @override
  Widget build(BuildContext context) {
    final held = _pointer != null;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final position = _drag ?? widget.selected.toDouble();
    return AbsorbPointer(
      absorbing: held,
      child: Listener(
        onPointerDown: (e) {
          if (_pointer == null) setState(() => _pointer = e.pointer);
        },
        onPointerUp: (e) {
          if (e.pointer == _pointer) setState(() => _pointer = null);
        },
        onPointerCancel: (e) {
          if (e.pointer != _pointer) return;
          setState(() {
            _pointer = null;
            _drag = null;
          });
        },
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: held && !reduced ? 1.0 : 0.0),
          duration: reduced ? Duration.zero : (held ? Durations.short4 : Durations.medium3),
          curve: held ? Curves.easeOutCubic : Curves.easeOutBack,
          builder: (_, lift, _) => TweenAnimationBuilder<Offset>(
            tween: Tween(end: Offset(math.max(0, 1 - position), math.max(0, position - 1))),
            duration: _drag != null || reduced ? Duration.zero : Durations.medium2,
            curve: Easing.standard,
            builder: (_, shares, _) => Transform.scale(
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
    final progress = 1 - shares.dx + shares.dy;
    final nearest = progress.round();
    final delta = _sliding ? progress - nearest : 0.0;
    Widget button(int i, double share) {
      // Carry the selected pill under the finger and fade adjacent icons before contact.
      final carried = _sliding && nearest == i;
      if (_sliding) share = carried ? 1 : 0;
      // Skip mid-grey fills where the icon loses contrast over artwork.
      final fill = share < .5 ? 0.0 : .55 + .45 * const Interval(.5, .82).transform(share);
      final overlap = (i - nearest).abs() == 1 ? (i - nearest) * delta : 0.0;
      final fade = carried
          ? const Interval(.12, 1, curve: Curves.easeIn).transform(2 * delta.abs())
          : const Interval(.12, .32).transform(overlap.clamp(0, 1));
      final label = widget.extra > 0
          ? ExcludeSemantics(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: widget.extra * share * share),
                child: Opacity(
                  opacity: const Interval(.66, 1).transform(share),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Text(widget.names[i], maxLines: 1),
                    ),
                  ),
                ),
              ),
            )
          : null;
      return Transform(
        alignment: Alignment.center,
        transform: Matrix4.diagonal3Values(1 + .035 * lift * share, 1 + .075 * lift * share, 1)
          ..setTranslationRaw(carried ? 48 * delta : 0, 0, 0),
        child: Semantics(
          selected: widget.selected == i,
          child: TextButton(
            style: _pillStyle.copyWith(
              foregroundColor: WidgetStatePropertyAll(fill > 0 ? colors.primary : colors.onPrimary),
              backgroundColor: WidgetStatePropertyAll(colors.onPrimary.withValues(alpha: fill)),
              fixedSize: WidgetStatePropertyAll(Size(48 + widget.extra * share, 48)),
            ),
            onPressed: () {
              if (_drag != null) return;
              _sliding = false;
              widget.onSelected(i);
            },
            child: Opacity(
              opacity: 1 - fade,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(_icons[i], size: 22, semanticLabel: widget.names[i]),
                  ?label,
                ],
              ),
            ),
          ),
        ),
      );
    }

    return MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 5)),
      child: GestureDetector(
        excludeFromSemantics: true,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (_) => setState(() {
          _sliding = true;
          // Start from the destination, even halfway through a Music ↔ Books tap.
          _drag = widget.selected.toDouble();
        }),
        onHorizontalDragUpdate: (e) {
          if (_drag != null) setState(() => _drag = (_drag! + e.delta.dx / 48).clamp(0.0, 2.0));
        },
        onHorizontalDragEnd: (_) {
          final drag = _drag;
          if (drag == null) return;
          setState(() => _drag = null);
          widget.onSelected(drag.round());
        },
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
