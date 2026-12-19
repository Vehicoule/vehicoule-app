import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// Shared G2 continuous-corner shape used across Vehicoule controls and halos.
RoundedSuperellipseBorder g2Border(
  BorderRadiusGeometry radius, {
  BorderSide side = BorderSide.none,
}) => RoundedSuperellipseBorder(borderRadius: radius, side: side);

/// IgnorePointer only blocks new hit tests. Cancel existing gestures when
/// their retained page stops accepting input.
class PagePointers {
  final _held = <int>{};

  Widget listen(Widget child) => Listener(
    onPointerDown: (event) => _held.add(event.pointer),
    onPointerUp: (event) => _held.remove(event.pointer),
    onPointerCancel: (event) => _held.remove(event.pointer),
    child: child,
  );

  void cancel() {
    for (final pointer in _held) {
      GestureBinding.instance.cancelPointer(pointer);
    }
    _held.clear();
  }
}

/// Keep Material in charge of taps, focus and semantics. Replace its recognizer
/// only if the action under a held pointer changed. Re-keying every update
/// would also discard keyboard focus on ordinary playback confirmations.
class PressGuard extends StatefulWidget {
  const PressGuard({
    super.key,
    required this.identity,
    required this.child,
    this.onDown,
    this.onMove,
    this.onRelease,
  });

  final Object identity;
  final Widget child;
  final PointerDownEventListener? onDown;
  final PointerMoveEventListener? onMove;
  final void Function(PointerEvent)? onRelease;

  @override
  State<PressGuard> createState() => _PressGuardState();
}

class _PressGuardState extends State<PressGuard> {
  final _pointers = <int>{};
  int _generation = 0;

  @override
  void didUpdateWidget(PressGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pointers.isNotEmpty && widget.identity != oldWidget.identity) {
      _pointers.clear();
      _generation++;
    }
  }

  @override
  void dispose() {
    _pointers.clear();
    super.dispose();
  }

  void _down(PointerDownEvent event) {
    if (!mounted || event.buttons != kPrimaryButton) return;
    _pointers.add(event.pointer);
    widget.onDown?.call(event);
  }

  void _move(PointerMoveEvent event) {
    if (!mounted) return;
    widget.onMove?.call(event);
  }

  void _up(PointerEvent event) {
    if (!mounted) return;
    if (_pointers.remove(event.pointer)) widget.onRelease?.call(event);
  }

  @override
  Widget build(BuildContext context) => Listener(
    key: ValueKey(_generation),
    behavior: HitTestBehavior.translucent,
    onPointerDown: _down,
    onPointerMove: _move,
    onPointerUp: _up,
    onPointerCancel: _up,
    child: widget.child,
  );
}

/// Drives an M3E press spring across one or more Material buttons, starting on
/// pointer down instead of waiting for Material's tap deadline.
class PressSpring extends StatefulWidget {
  const PressSpring({
    super.key,
    required this.weights,
    this.identities,
    required this.builder,
    this.childBuilder,
  }) : assert(identities == null || identities.length == weights.length);

  /// Non-zero weight enables a slot and contributes to the spring target while
  /// pressed; zero disables the slot and releases any active press.
  final List<double> weights;

  /// Optional per-slot action identity. Changing a slot's identity while a
  /// pointer is down releases the spring and cancels the in-flight button tap.
  final List<Object?>? identities;
  final Widget Function(BuildContext context, double value, PressSpringState scope, Widget? child)
  builder;
  final Widget Function(BuildContext context, PressSpringState scope)? childBuilder;

  @override
  State<PressSpring> createState() => PressSpringState();
}

class PressSpringState extends State<PressSpring> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  final _states = <WidgetStatesController>[];
  final _active = <(int, Offset)?>[];

  bool _reduced = false;
  bool _snapped = false;
  double _target = 0;
  double _slop = kTouchSlop;

  double get _value => _snapped ? 0.0 : (_controller?.value ?? 0.0);

  /// Exposes the [WidgetStatesController] bound to slot [index].
  WidgetStatesController statesFor(int index) => _states[index];

  void _onStatesChanged() => _sync();

  void _release(int i) {
    if (!mounted) return;
    _active[i] = null;
    _states[i].update(WidgetState.pressed, false);
  }

  AnimationController _ensureController({required bool rebuild}) {
    final existing = _controller;
    if (existing != null) return existing;
    final created = AnimationController.unbounded(vsync: this);
    _controller = created;
    if (rebuild && mounted) setState(() {});
    return created;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _slop = MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reduced) return;
    _reduced = reduced;
    if (reduced) {
      _controller?.stop();
      _target = 0;
      _snapped = true;
    } else {
      _sync(rebuild: false);
    }
  }

  @override
  void initState() {
    super.initState();
    _resizeSlots();
  }

  int _resizeSlots() {
    final length = widget.weights.length;
    while (_states.length > length) {
      _states.removeLast().dispose();
      _active.removeLast();
    }
    final retained = _states.length;
    while (_states.length < length) {
      _states.add(WidgetStatesController()..addListener(_onStatesChanged));
      _active.add(null);
    }
    return retained;
  }

  @override
  void didUpdateWidget(PressSpring oldWidget) {
    super.didUpdateWidget(oldWidget);
    final retained = _resizeSlots();
    for (var i = 0; i < retained; i++) {
      if (widget.weights[i] == 0 || widget.identities?[i] != oldWidget.identities?[i]) {
        _release(i);
      }
    }
    _sync(rebuild: false);
  }

  void _sync({bool rebuild = true}) {
    if (!mounted) return;
    if (_reduced) {
      _target = 0;
      return;
    }
    var target = 0.0;
    for (var i = 0; i < _states.length; i++) {
      if (_states[i].value.contains(WidgetState.pressed)) target += widget.weights[i];
    }
    if (target == _target) return;
    _target = target;
    final from = _value;
    final velocity = _snapped ? 0.0 : (_controller?.velocity ?? 0.0);
    if (from == target && velocity == 0) {
      _controller?.stop();
      return;
    }
    _snapped = false;
    final controller = _ensureController(rebuild: rebuild);
    controller.animateWith(
      SpringSimulation(
        target == 0 ? AppMotion.pressRelease : AppMotion.pressDown,
        from,
        target,
        velocity,
        snapToEnd: true,
      ),
    );
  }

  /// Wraps [child] in a [PressGuard] that tracks pointer down/slop/release for slot [index].
  Widget trackPointer(int index, {required bool enabled, required Widget child}) {
    return PressGuard(
      identity: (widget.identities?[index], enabled),
      onDown: (e) {
        if (!mounted || !enabled || _active[index] != null) return;
        _active[index] = (e.pointer, e.position);
        _states[index].update(WidgetState.pressed, true);
      },
      onMove: (e) {
        if (!mounted) return;
        if (_active[index] case (final id, final origin) when id == e.pointer) {
          if (e.buttons != kPrimaryButton || (e.position - origin).distance > _slop) {
            _release(index);
          }
        }
      },
      onRelease: (e) {
        if (!mounted) return;
        if (_active[index]?.$1 == e.pointer) _release(index);
      },
      child: child,
    );
  }

  Widget button(
    int i, {
    required String tooltip,
    required VoidCallback? onPressed,
    required Size size,
    required BorderRadiusGeometry radius,
    required Widget icon,
    bool? isSelected,
    double? iconSize,
    Color? background,
    Color? foreground,
    Color? disabledBackground,
    Color? disabledForeground,
  }) => trackPointer(
    i,
    enabled: onPressed != null,
    child: IconButton.filled(
      statesController: statesFor(i),
      tooltip: tooltip,
      isSelected: isSelected,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        minimumSize: Size.zero,
        fixedSize: size,
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        iconSize: iconSize,
        backgroundColor: background,
        foregroundColor: foreground,
        disabledBackgroundColor: disabledBackground,
        disabledForegroundColor: disabledForeground,
        shape: g2Border(radius),
        animationDuration: Duration.zero,
      ),
      icon: icon,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final child = widget.childBuilder?.call(context, this);
    return AnimatedBuilder(
      animation: _controller ?? kAlwaysDismissedAnimation,
      child: child,
      builder: (context, child) => widget.builder(context, _value, this, child),
    );
  }

  @override
  void dispose() {
    for (final states in _states) {
      states
        ..removeListener(_onStatesChanged)
        ..dispose();
    }
    _controller?.dispose();
    super.dispose();
  }
}

/// Wraps [child] in a concentric G2 halo (`outerRadius = radius + inset`) when
/// [color] and [inset] are provided, keeping margins uniform across morphs.
Widget _withConcentricHalo({
  required double radius,
  required Color? color,
  required double inset,
  required Widget child,
}) {
  if (color == null || inset <= 0) return child;
  return DecoratedBox(
    decoration: ShapeDecoration(
      color: color,
      shape: g2Border(BorderRadius.circular(radius + inset)),
    ),
    child: Padding(padding: EdgeInsets.all(inset), child: child),
  );
}

double _morphRadius(double rest, double pressed, double press, {required double maxRadius}) {
  final lo = math.min(rest, pressed);
  final hi = math.max(rest, pressed);
  final pad = (hi - lo) * .15;
  final raw = rest + (pressed - rest) * press;
  return raw.clamp(math.max(0.0, lo - pad), math.min(maxRadius, hi + pad));
}

class ExpressiveIconButton extends StatelessWidget {
  const ExpressiveIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.actionIdentity,
    this.itemScope,
    this.selectedIcon,
    this.selected,
    this.popKey,
    this.size = const Size.square(48),
    this.iconSize,
    this.background,
    this.foreground,
    this.disabledBackground,
    this.disabledForeground,
    this.restingRadius = 24,
    this.selectedRadius = 15,
    this.pressedRadius = 11,
  });

  final String tooltip;
  final Widget icon;
  final Widget? selectedIcon;
  final VoidCallback? onPressed;
  final Object? actionIdentity;

  /// Reset Material state when a recycled row changes tracks.
  final Object? itemScope;
  final bool? selected;

  /// Distinguish modes of a multi-state toggle such as repeat.
  final Object? popKey;
  final Size size;
  final double? iconSize;
  final Color? background;
  final Color? foreground;
  final Color? disabledBackground;
  final Color? disabledForeground;
  final double restingRadius;
  final double selectedRadius;
  final double pressedRadius;

  @override
  Widget build(BuildContext context) {
    final style = IconButton.styleFrom(
      sizeVariant: ButtonSizeVariant.small,
      shapeVariant: ButtonShapeVariant.round,
      minimumSize: const Size.square(48),
      fixedSize: size,
      padding: EdgeInsets.zero,
      iconSize: iconSize,
      backgroundColor: background,
      foregroundColor: foreground,
      disabledBackgroundColor: disabledBackground,
      disabledForegroundColor: disabledForeground,
      animationDuration: Duration.zero,
    );
    final selected = this.selected;
    final glyph = selected == null
        ? icon
        : _ToggleGlyph(
            mode: popKey ?? selected,
            selected: selected,
            child: selected ? selectedIcon ?? icon : icon,
          );

    // Keep selection and pointer progress independent so either can reverse mid-press.
    Widget button(double rest, Widget? child) => PressSpring(
      weights: [onPressed == null ? 0 : 1],
      identities: [(itemScope, actionIdentity, popKey ?? selected)],
      childBuilder: (_, _) => child!,
      builder: (_, press, scope, glyph) {
        final radius = _morphRadius(rest, pressedRadius, press, maxRadius: size.shortestSide / 2);
        return Transform.scale(
          scale: (1 - .06 * press).clamp(.86, 1.06),
          transformHitTests: false,
          child: scope.trackPointer(
            0,
            enabled: onPressed != null,
            child: IconButton.filledTonal(
              statesController: scope.statesFor(0),
              tooltip: tooltip,
              isSelected: selected,
              onPressed: onPressed,
              icon: glyph!,
              style: style.copyWith(
                shape: WidgetStatePropertyAll(g2Border(BorderRadius.circular(radius))),
              ),
            ),
          ),
        );
      },
    );

    if (selected == null) return button(restingRadius, glyph);
    final target = selected ? selectedRadius : restingRadius;
    final reduced = AppMotion.isReduced(context);
    return TweenAnimationBuilder<double>(
      key: ValueKey(itemScope),
      tween: Tween(end: target),
      duration: reduced ? Duration.zero : AppMotion.short,
      curve: AppMotion.shapeCurve,
      child: glyph,
      builder: (_, radius, child) => button(reduced ? target : radius, child),
    );
  }
}

/// Animate only a change of mode, never the first frame of a recycled track.
class _ToggleGlyph extends StatefulWidget {
  const _ToggleGlyph({required this.mode, required this.selected, required this.child});
  final Object mode;
  final bool selected;
  final Widget child;
  @override
  State<_ToggleGlyph> createState() => _ToggleGlyphState();
}

class _ToggleGlyphState extends State<_ToggleGlyph> with SingleTickerProviderStateMixin {
  AnimationController? _pop;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.isReduced(context)) _pop?.value = 0;
  }

  @override
  void didUpdateWidget(_ToggleGlyph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.mode == oldWidget.mode || AppMotion.isReduced(context)) return;
    final pop = _pop ??= AnimationController.unbounded(vsync: this);
    pop.animateWith(
      SpringSimulation(AppMotion.pressRelease, 0, 0, widget.selected ? 5.2 : -3.4, snapToEnd: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pop = _pop;
    if (pop == null || AppMotion.isReduced(context)) return widget.child;
    return AnimatedBuilder(
      animation: pop,
      child: widget.child,
      builder: (_, child) =>
          Transform.scale(scale: (1 + pop.value * .09).clamp(.82, 1.28), child: child),
    );
  }

  @override
  void dispose() {
    _pop?.dispose();
    super.dispose();
  }
}

/// Tonal pill or primary action with a spring-driven concentric G2 halo.
class ExpressivePillButton extends StatelessWidget {
  const ExpressivePillButton({
    super.key,
    required this.onPressed,
    this.actionIdentity,
    required this.child,
    this.size,
    this.minimumSize,
    this.padding,
    this.background,
    this.foreground,
    this.disabledBackground,
    this.disabledForeground,
    this.textStyle,
    this.selected,
    this.haloColor,
    this.haloInset = 0,
    this.restingRadius = 24,
    this.pressedRadius = 12,
  });

  final VoidCallback? onPressed;
  final Object? actionIdentity;
  final Widget child;
  final Size? size;
  final Size? minimumSize;
  final EdgeInsetsGeometry? padding;
  final Color? background;
  final Color? foreground;
  final Color? disabledBackground;
  final Color? disabledForeground;
  final TextStyle? textStyle;
  final bool? selected;
  final Color? haloColor;
  final double haloInset;
  final double restingRadius;
  final double pressedRadius;

  @override
  Widget build(BuildContext context) {
    final style = FilledButton.styleFrom(
      sizeVariant: ButtonSizeVariant.small,
      shapeVariant: ButtonShapeVariant.round,
      minimumSize: minimumSize ?? const Size.square(48),
      fixedSize: size,
      padding: padding ?? EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: background,
      foregroundColor: foreground,
      disabledBackgroundColor: disabledBackground,
      disabledForegroundColor: disabledForeground,
      textStyle: textStyle,
    );
    final buildButton = haloColor == null || haloInset <= 0 ? FilledButton.tonal : FilledButton.new;
    // Both outlines must sample the same spring, including during release.
    final maxRadius = math.max(restingRadius, pressedRadius);
    return PressSpring(
      weights: [onPressed != null ? 1 : 0],
      identities: [(actionIdentity, selected)],
      childBuilder: (_, _) => child,
      builder: (_, press, scope, content) {
        final radius = _morphRadius(restingRadius, pressedRadius, press, maxRadius: maxRadius);
        return Transform.scale(
          scale: (1 - 0.04 * press).clamp(0.90, 1.04),
          transformHitTests: false,
          child: _withConcentricHalo(
            radius: radius,
            color: haloColor,
            inset: haloInset,
            child: scope.trackPointer(
              0,
              enabled: onPressed != null,
              child: buildButton(
                isSelected: selected,
                statesController: scope.statesFor(0),
                onPressed: onPressed,
                style: style.copyWith(
                  animationDuration: Duration.zero,
                  shape: WidgetStatePropertyAll(g2Border(BorderRadius.circular(radius))),
                ),
                child: content!,
              ),
            ),
          ),
        );
      },
    );
  }
}
