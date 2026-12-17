import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show DeviceGestureSettings, DragStartBehavior;
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'button_press.dart';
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
  int _tab = 0, _world = 0;
  final _scroll = ScrollController();
  final _solid = ValueNotifier<double>(1);
  late final _homeFade = AnimationController(vsync: this, value: 1, duration: Durations.medium2);
  late final _homeCurve = CurvedAnimation(parent: _homeFade, curve: Easing.standard);
  // Material switches ink immediately but fades the old indicator for 100 ms.
  // Refresh both indicators on touch; keep keyboard focus on the new item.
  final _destinationKeys = List<Key>.generate(3, (_) => UniqueKey());

  bool _featured = false;
  double _header = 0, _bannerHeight = 0;
  Object? _bannerKey, _extraKey, _homeKey;
  double _cachedBannerHeight = 0, _cachedExtra = 0;
  Widget? _cachedHome;
  static final _pillBlur = ImageFilter.blur(sigmaX: 5, sigmaY: 5);

  bool get _isHome => _world == 0 && _tab == 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_syncSolid);
    _homeFade.addListener(_syncSolid);
  }

  @override
  void dispose() {
    _scroll
      ..removeListener(_syncSolid)
      ..dispose();
    _homeCurve.dispose();
    _homeFade
      ..removeListener(_syncSolid)
      ..dispose();
    _solid.dispose();
    super.dispose();
  }

  double _computeSolid() {
    if (!_featured) return 1;
    final offset = _scroll.hasClients ? _scroll.offset : 0.0;
    return 1 - _homeCurve.value * MusicHome.bannerOpacity(_bannerHeight - _header - offset);
  }

  void _syncSolid() {
    final next = _computeSolid();
    if (_solid.value != next) _solid.value = next;
  }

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
    final locale = Localizations.maybeLocaleOf(context);
    final bodyWidth = bounds.maxWidth - media.padding.horizontal;
    final gutter = compactGutter(bodyWidth);
    final top = media.padding.top + 6;
    final header = top + 65;
    final featured = widget.tracks.length >= 5;
    final lead = featured ? widget.tracks.first : null;
    final textEnv = (
      media.textScaler,
      media.boldText,
      media.lineHeightScaleFactorOverride,
      media.letterSpacingOverride,
      media.wordSpacingOverride,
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
    final motion = media.disableAnimations ? Duration.zero : Durations.medium2;
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;

    _featured = featured;
    _header = header;
    _bannerHeight = bannerHeight;
    final target = _isHome ? 1.0 : 0.0;
    if (motion == Duration.zero) {
      _homeFade.value = target;
    } else if (_homeFade.value != target) {
      _homeFade.animateTo(target, duration: motion);
    }
    _solid.value = _computeSolid();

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
      _cachedExtra = labelHeight <= 48 && bodyWidth - 2 * gutter >= 252 + pillWidth + 16
          ? pillWidth
          : 0.0;
    }
    final extra = _cachedExtra;

    final homeKey = (
      header,
      bannerHeight,
      widget.tracks,
      widget.playbackIdentity,
      widget.current,
      widget.playing,
      widget.play,
      widget.favorite,
    );
    if (_homeKey != homeKey || _cachedHome == null) {
      _homeKey = homeKey;
      _cachedHome = MusicHome(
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
    }

    final miniPlayer = widget.miniPlayer ?? const SizedBox(width: double.infinity);
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && widget.onPlayerBack?.call() != true) _navigate(0);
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
                      Visibility(
                        visible: amount > 0,
                        maintainState: true,
                        child: ExcludeSemantics(
                          excluding: !_isHome,
                          child: ExcludeFocus(
                            excluding: !_isHome,
                            child: IgnorePointer(ignoring: !_isHome, child: homeChild!),
                          ),
                        ),
                      ),
                      if (amount > 0 && amount < 1)
                        IgnorePointer(
                          child: ColoredBox(color: canvas.withValues(alpha: 1 - amount)),
                        ),
                      if (amount < .5)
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
              // System bar style & invisible header tap shield once banner scrolls off.
              ValueListenableBuilder<double>(
                valueListenable: _solid,
                builder: (_, solid, _) => AnnotatedRegion<SystemUiOverlayStyle>(
                  value:
                      (dark || solid < .35 ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
                          .copyWith(
                            statusBarColor: Colors.transparent,
                            systemNavigationBarColor: Colors.transparent,
                            systemNavigationBarIconBrightness: dark
                                ? Brightness.light
                                : Brightness.dark,
                          ),
                  child: solid >= .95
                      ? Align(
                          alignment: Alignment.topCenter,
                          child: SizedBox(
                            height: header,
                            width: double.infinity,
                            child: const AbsorbPointer(child: SizedBox.expand()),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              Positioned(
                top: top,
                left: gutter,
                right: gutter,
                child: _headerRow(s, colors, extra),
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

  Widget _headerRow(Strings s, ColorScheme colors, double extra) {
    Widget capsule(Widget child) => ClipRSuperellipse(
      borderRadius: BorderRadius.circular(27),
      child: ValueListenableBuilder<double>(
        valueListenable: _solid,
        child: Padding(padding: const EdgeInsets.all(3), child: child),
        builder: (_, solid, content) => BackdropFilter.grouped(
          enabled: solid < .98,
          filter: _pillBlur,
          child: Material(
            animationDuration: Duration.zero,
            color: colors.primary.withValues(alpha: .70 + .30 * solid),
            child: content,
          ),
        ),
      ),
    );

    final disabled = colors.onPrimary.withValues(alpha: .60);
    return BackdropGroup(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _UniverseSelector(
            capsule: capsule,
            names: s.universes,
            extra: extra,
            selected: _world,
            onSelected: (index) => setState(() => _world = index),
          ),
          capsule(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: s.search,
                  onPressed: null,
                  disabledColor: disabled,
                  icon: const Icon(Icons.search_rounded),
                ),
                IconButton(
                  tooltip: s.settings,
                  onPressed: null,
                  disabledColor: disabled,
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

class _UniverseSelector extends StatefulWidget {
  const _UniverseSelector({
    required this.capsule,
    required this.names,
    required this.extra,
    required this.selected,
    required this.onSelected,
  });

  final Widget Function(Widget) capsule;
  final List<String> names;
  final double extra;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  State<_UniverseSelector> createState() => _UniverseSelectorState();
}

class _UniverseSelectorState extends State<_UniverseSelector> with TickerProviderStateMixin {
  static const _icons = [
    Icons.music_note_rounded,
    Icons.smart_display_rounded,
    Icons.auto_stories_rounded,
  ];
  static final _pillStyle = ButtonStyle(
    shape: WidgetStatePropertyAll(g2Border(BorderRadius.circular(24))),
    padding: const WidgetStatePropertyAll(EdgeInsets.zero),
    animationDuration: Duration.zero,
    minimumSize: const WidgetStatePropertyAll(Size.square(48)),
    backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
    splashFactory: NoSplash.splashFactory,
    overlayColor: const WidgetStateProperty.fromMap({WidgetState.pressed: Colors.transparent}),
  );

  late final _pos = AnimationController.unbounded(vsync: this, value: widget.selected.toDouble());
  late final _press = AnimationController.unbounded(vsync: this, value: 0.0);
  late final _merged = Listenable.merge([_pos, _press]);

  int? _pointer;
  bool _dragging = false;
  bool _reduced = false;
  int? _tapFrom, _tapTo;
  double _dragTravel = 0.0;
  late double _springTarget = widget.selected.toDouble();

  @override
  void initState() {
    super.initState();
    _pos.addStatusListener(_onPosStatus);
  }

  @override
  void dispose() {
    _pos
      ..removeStatusListener(_onPosStatus)
      ..dispose();
    _press.dispose();
    super.dispose();
  }

  void _onPosStatus(AnimationStatus status) {
    if (!_pos.isAnimating && !_dragging) {
      _tapFrom = _tapTo = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reduced) return;
    _reduced = reduced;
    if (_reduced) {
      _pos
        ..stop()
        ..value = widget.selected.toDouble();
      _press
        ..stop()
        ..value = 0.0;
      _tapFrom = _tapTo = null;
      _springTarget = widget.selected.toDouble();
    }
  }

  @override
  void didUpdateWidget(_UniverseSelector old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected && !_dragging) {
      final target = widget.selected.toDouble();
      if (_springTarget != target) {
        _tapFrom = old.selected;
        _tapTo = widget.selected;
        _animatePos(target, velocity: _pos.velocity);
      }
    }
  }

  void _animatePos(double target, {double velocity = 0.0}) {
    _springTarget = target;
    if (_reduced) {
      _pos
        ..stop()
        ..value = target;
      _tapFrom = _tapTo = null;
      return;
    }
    final from = _pos.value;
    if ((from - target).abs() < 1e-4 && velocity.abs() < 1e-4) {
      _pos
        ..stop()
        ..value = target;
      _tapFrom = _tapTo = null;
      return;
    }
    _pos.animateWith(
      SpringSimulation(
        Springs.expressiveFastSpatial,
        from,
        target,
        velocity.clamp(-18.0, 18.0),
        snapToEnd: true,
      ),
    );
  }

  void _animatePress(double target) {
    if (_reduced) {
      _press
        ..stop()
        ..value = 0.0;
      return;
    }
    final from = _press.value;
    if ((from - target).abs() < 1e-4 && _press.velocity.abs() < 1e-4) {
      _press
        ..stop()
        ..value = target;
      return;
    }
    _press.animateWith(
      SpringSimulation(
        target > 0 ? Springs.standardFastSpatial : Springs.expressiveFastSpatial,
        from,
        target,
        _press.velocity,
        snapToEnd: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final held = _pointer != null;
    final maxIndex = widget.names.length - 1;

    // Keep widget.capsule outside any Transform.scale so BackdropFilter never
    // reallocates blur surfaces during spring press or drag frames.
    return AbsorbPointer(
      absorbing: held,
      child: Listener(
        onPointerDown: (e) {
          if (_pointer == null) {
            setState(() => _pointer = e.pointer);
            _animatePress(1.0);
          }
        },
        onPointerUp: (e) {
          if (e.pointer == _pointer) {
            setState(() => _pointer = null);
            _animatePress(0.0);
          }
        },
        onPointerCancel: (e) {
          if (e.pointer == _pointer) {
            setState(() => _pointer = null);
            _animatePress(0.0);
            if (_dragging) {
              _dragging = false;
              _tapFrom = _tapTo = null;
              _animatePos(widget.selected.toDouble());
            }
          }
        },
        child: widget.capsule(
          AnimatedBuilder(
            animation: _merged,
            builder: (context, _) {
              final rawPos = _pos.value;
              final p = rawPos.clamp(0.0, maxIndex.toDouble());
              final press = _press.value.clamp(-0.2, 1.25);
              return _buttons(rawPos, p, press);
            },
          ),
        ),
      ),
    );
  }

  Widget _buttons(double rawPos, double p, double press) {
    final colors = Theme.of(context).colorScheme;
    final maxIndex = widget.names.length - 1;
    final skipMiddle =
        !_dragging && _tapFrom != null && _tapTo != null && (_tapTo! - _tapFrom!).abs() == 2;
    final shares = skipMiddle
        ? [1.0 - p / 2.0, 0.0, p / 2.0]
        : [
            (1.0 - p).clamp(0.0, 1.0),
            (1.0 - (p - 1.0).abs()).clamp(0.0, 1.0),
            (p - 1.0).clamp(0.0, 1.0),
          ];

    final basePillWidth = 48.0 + widget.extra;
    final overshoot = rawPos - p;
    final double pillLeft, pillWidth;
    if (overshoot < 0) {
      final squish = (-overshoot * 14.0).clamp(0.0, 6.0);
      pillLeft = 0.0;
      pillWidth = basePillWidth - squish;
    } else if (overshoot > 0) {
      final squish = (overshoot * 14.0).clamp(0.0, 6.0);
      pillLeft = 48.0 * maxIndex + squish;
      pillWidth = basePillWidth - squish;
    } else {
      pillLeft = 48.0 * p;
      pillWidth = basePillWidth;
    }
    final pillRight = pillLeft + pillWidth;
    // Inward M3E press compression keeps the concentric 3 dp capsule margin intact.
    final pillScale = (1.0 - 0.03 * press).clamp(0.94, 1.015);

    final widths = [
      48.0 + widget.extra * shares[0],
      48.0 + widget.extra * shares[1],
      48.0 + widget.extra * shares[2],
    ];
    final lefts = [0.0, widths[0], widths[0] + widths[1]];

    Widget button(int i) {
      final share = shares[i];
      final center = lefts[i] + widths[i] / 2;
      final cover = ((math.min(pillRight, center + 14) - math.max(pillLeft, center - 14)) / 28.0)
          .clamp(0.0, 1.0);
      final fg = Color.lerp(colors.onPrimary, colors.primary, cover)!;
      // Open the label slot to full width before opacity ramps so letters never clip mid-glyph.
      final fullAt = widget.extra > 0
          ? math.max(0.68, 1.0 - 22.0 / widget.extra).clamp(0.68, 0.96)
          : 1.0;
      final labelWidthFactor = (share / fullAt).clamp(0.0, 1.0);
      // Non-overlapping handoff: outgoing label exits before midpoint, incoming enters after.
      final labelAlpha = Interval(fullAt - 0.04, 0.96, curve: Curves.easeOut).transform(share);
      final itemScale = (1.0 - 0.03 * press * cover).clamp(0.94, 1.015);

      return Transform.scale(
        scale: itemScale,
        transformHitTests: false,
        child: Semantics(
          selected: widget.selected == i,
          child: TextButton(
            style: _pillStyle.copyWith(
              foregroundColor: WidgetStatePropertyAll(fg),
              fixedSize: WidgetStatePropertyAll(Size(widths[i], 48)),
            ),
            onPressed: () {
              if (_dragging) return;
              _tapFrom = widget.selected;
              _tapTo = i;
              _animatePos(i.toDouble(), velocity: _pos.velocity);
              if (i != widget.selected) widget.onSelected(i);
            },
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(_icons[i], size: 22, semanticLabel: widget.names[i]),
                if (widget.extra > 0 && share > .01)
                  ExcludeSemantics(
                    child: ClipRect(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: labelWidthFactor,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Text(
                            widget.names[i],
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(color: fg.withValues(alpha: fg.a * labelAlpha)),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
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
        onHorizontalDragStart: (_) {
          _dragging = true;
          _tapFrom = _tapTo = null;
          _dragTravel = 0.0;
          _pos.stop();
          _pos.value = _pos.value.clamp(0.0, maxIndex.toDouble());
        },
        onHorizontalDragUpdate: (e) {
          if (!_dragging) return;
          _dragTravel += e.delta.dx;
          final step = e.delta.dx / 48.0;
          final cur = _pos.value;
          final maxD = maxIndex.toDouble();
          if (cur >= maxD && step > 0) {
            _pos.value = maxD + ((cur - maxD) + step * 0.22).clamp(0.0, 0.28);
          } else if (cur <= 0.0 && step < 0) {
            _pos.value = -((-cur) - step * 0.22).clamp(0.0, 0.28);
          } else if (cur > maxD && step < 0) {
            _pos.value = (maxD + step).clamp(0.0, maxD);
          } else if (cur < 0.0 && step > 0) {
            _pos.value = step.clamp(0.0, maxD);
          } else {
            _pos.value = (cur + step).clamp(-0.28, maxD + 0.28);
          }
        },
        onHorizontalDragEnd: (details) {
          if (!_dragging) return;
          _dragging = false;
          final vUnits = details.velocity.pixelsPerSecond.dx / 48.0;
          final int target;
          if (_dragTravel.abs() < 24.0 && vUnits.abs() <= 4.5) {
            target = widget.selected;
          } else {
            final clamped = _pos.value.clamp(0.0, maxIndex.toDouble());
            final projected = vUnits.abs() > 4.5
                ? clamped + (vUnits * 0.075).clamp(-1.2, 1.2)
                : clamped;
            target = projected.round().clamp(0, maxIndex);
          }
          _tapFrom = _tapTo = null;
          _animatePos(target.toDouble(), velocity: vUnits);
          if (target != widget.selected) widget.onSelected(target);
        },
        onHorizontalDragCancel: () {
          if (!_dragging) return;
          _dragging = false;
          _tapFrom = _tapTo = null;
          _animatePos(widget.selected.toDouble());
        },
        child: Stack(
          children: [
            Positioned(
              left: pillLeft,
              top: 0,
              bottom: 0,
              width: pillWidth,
              child: IgnorePointer(
                child: Transform.scale(
                  scale: pillScale,
                  transformHitTests: false,
                  child: DecoratedBox(
                    key: const ValueKey('universe-indicator'),
                    decoration: ShapeDecoration(
                      color: colors.onPrimary,
                      shape: g2Border(BorderRadius.circular(24)),
                    ),
                  ),
                ),
              ),
            ),
            Row(mainAxisSize: MainAxisSize.min, children: [button(0), button(1), button(2)]),
          ],
        ),
      ),
    );
  }
}

/// Applies opacity without spawning an idle [OpacityLayer] at rest (0 or 1),
/// while keeping the child mounted with a stable element identity across fades.
class ZeroIdleOpacity extends SingleChildRenderObjectWidget {
  const ZeroIdleOpacity({super.key, required this.opacity, required super.child});
  final double opacity;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderZeroIdleOpacity(opacity);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderZeroIdleOpacity).opacity = opacity;
  }
}

class _RenderZeroIdleOpacity extends RenderProxyBox {
  _RenderZeroIdleOpacity(double opacity) : _alpha = _toAlpha(opacity);
  static int _toAlpha(double opacity) => (opacity.clamp(0.0, 1.0) * 255).round();
  int _alpha;

  set opacity(double value) {
    final next = _toAlpha(value);
    if (_alpha == next) return;
    final wasPartial = alwaysNeedsCompositing;
    _alpha = next;
    if (wasPartial != alwaysNeedsCompositing) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _alpha > 0 && _alpha < 255;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || _alpha == 0) {
      layer = null;
      return;
    }
    if (_alpha == 255) {
      layer = null;
      context.paintChild(child!, offset);
      return;
    }
    layer = context.pushOpacity(offset, _alpha, super.paint, oldLayer: layer as OpacityLayer?);
  }
}
