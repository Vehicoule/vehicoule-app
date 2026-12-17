import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

/// Shared G2 continuous-corner shape used across Vehicoule controls and halos.
RoundedSuperellipseBorder g2Border(
  BorderRadiusGeometry radius, {
  BorderSide side = BorderSide.none,
}) => RoundedSuperellipseBorder(borderRadius: radius, side: side);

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

  void _up(PointerEvent event) {
    if (_pointers.remove(event.pointer)) widget.onRelease?.call(event);
  }

  @override
  Widget build(BuildContext context) => Listener(
    key: ValueKey(_generation),
    behavior: HitTestBehavior.translucent,
    onPointerDown: (event) {
      if (event.buttons != kPrimaryButton) return;
      _pointers.add(event.pointer);
      widget.onDown?.call(event);
    },
    onPointerMove: widget.onMove,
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
  late final _controller = AnimationController.unbounded(vsync: this);
  late final _states = List.generate(
    widget.weights.length,
    (_) => WidgetStatesController()..addListener(_sync),
  );
  late final _active = List<(int, Offset)?>.filled(widget.weights.length, null);
  bool _reduced = false;
  bool _snapped = false;
  double _target = 0;
  double _slop = kTouchSlop;

  double get _value => _snapped ? 0.0 : _controller.value;

  void _release(int i) {
    _active[i] = null;
    _states[i].update(WidgetState.pressed, false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _slop = MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reduced) return;
    _reduced = reduced;
    if (reduced) {
      _controller.stop();
      _target = 0;
      _snapped = true;
    } else {
      _sync();
    }
  }

  @override
  void didUpdateWidget(PressSpring oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (var i = 0; i < _states.length; i++) {
      if (widget.weights[i] == 0 || widget.identities?[i] != oldWidget.identities?[i]) {
        _release(i);
      }
    }
    _sync();
  }

  void _sync() {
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
    final velocity = _snapped ? 0.0 : _controller.velocity;
    if (from == target && velocity == 0) return _controller.stop();
    _snapped = false;
    _controller.animateWith(
      SpringSimulation(
        target == 0 ? Springs.expressiveFastSpatial : Springs.standardFastSpatial,
        from,
        target,
        velocity,
        snapToEnd: true,
      ),
    );
  }

  Widget _trackPointer(int i, {required bool enabled, required Widget child}) {
    return PressGuard(
      identity: (widget.identities?[i], enabled),
      onDown: (e) {
        if (!enabled || _active[i] != null) return;
        _active[i] = (e.pointer, e.position);
        _states[i].update(WidgetState.pressed, true);
      },
      onMove: (e) {
        if (_active[i] case (final id, final origin) when id == e.pointer) {
          if (e.buttons != kPrimaryButton || (e.position - origin).distance > _slop) _release(i);
        }
      },
      onRelease: (e) {
        if (_active[i]?.$1 == e.pointer) _release(i);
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
  }) => _trackPointer(
    i,
    enabled: onPressed != null,
    child: IconButton.filled(
      statesController: _states[i],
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
      animation: _controller,
      child: child,
      builder: (context, child) => widget.builder(context, _value, this, child),
    );
  }

  @override
  void dispose() {
    for (final states in _states) {
      states
        ..removeListener(_sync)
        ..dispose();
    }
    _controller.dispose();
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

/// M3E icon button with immediate pointer-down spring press, bidirectional G2
/// shape morphing, optional concentric halo, and expressive toggle bounce.
class ExpressiveIconButton extends StatefulWidget {
  const ExpressiveIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.actionIdentity,
    this.selectedIcon,
    this.selected,
    this.popKey,
    this.size = const Size.square(48),
    this.iconSize,
    this.background,
    this.foreground,
    this.haloColor,
    this.haloInset = 0,
    this.restingRadius = 24,
    this.selectedRadius = 15,
    this.pressedRadius = 11,
    this.scaleDelta = 0.06,
  });

  final String tooltip;
  final Widget icon;
  final Widget? selectedIcon;
  final VoidCallback? onPressed;
  final Object? actionIdentity;
  final bool? selected;

  /// Optional identity for multi-state toggles (e.g. 3-state repeat). Changes
  /// fire the expressive pop spring; defaults to [selected] when omitted.
  final Object? popKey;
  final Size size;
  final double? iconSize;
  final Color? background;
  final Color? foreground;
  final Color? haloColor;
  final double haloInset;
  final double restingRadius;
  final double selectedRadius;
  final double pressedRadius;
  final double scaleDelta;

  @override
  State<ExpressiveIconButton> createState() => _ExpressiveIconButtonState();
}

class _ExpressiveIconButtonState extends State<ExpressiveIconButton>
    with SingleTickerProviderStateMixin {
  late final _pop = AnimationController.unbounded(vsync: this, value: 0);
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced && (_pop.isAnimating || _pop.value != 0)) {
      _pop.stop();
      _pop.value = 0;
    }
  }

  @override
  void didUpdateWidget(ExpressiveIconButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_reduced) return;
    final changed = widget.popKey != null || oldWidget.popKey != null
        ? oldWidget.popKey != widget.popKey
        : oldWidget.selected != null &&
              widget.selected != null &&
              oldWidget.selected != widget.selected;
    if (changed) {
      final positive = widget.selected ?? true;
      _pop.animateWith(
        SpringSimulation(
          Springs.expressiveFastSpatial,
          0,
          0,
          positive ? 5.2 : -3.4,
          snapToEnd: true,
        ),
      );
    }
  }

  @override
  void dispose() {
    _pop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isSelected = widget.selected == true;
    final targetRadius = isSelected ? widget.selectedRadius : widget.restingRadius;
    final shapeDuration = _reduced ? Duration.zero : Durations.short4;
    final maxRadius = math.min(widget.size.width, widget.size.height) / 2;

    return PressSpring(
      weights: [widget.onPressed != null ? 1 : 0],
      identities: [widget.actionIdentity],
      builder: (_, press, scope, _) {
        final scale = (1 - widget.scaleDelta * press).clamp(0.86, 1.06);
        return TweenAnimationBuilder<double>(
          tween: Tween(end: targetRadius),
          duration: shapeDuration,
          curve: Curves.easeOutCubic,
          builder: (_, rest, _) {
            final radius = _morphRadius(rest, widget.pressedRadius, press, maxRadius: maxRadius);
            return Transform.scale(
              scale: scale,
              transformHitTests: false,
              child: _withConcentricHalo(
                radius: radius,
                color: widget.haloColor,
                inset: widget.haloInset,
                child: scope.button(
                  0,
                  tooltip: widget.tooltip,
                  isSelected: widget.selected,
                  onPressed: widget.onPressed,
                  size: widget.size,
                  radius: BorderRadius.circular(radius),
                  iconSize: widget.iconSize,
                  background: widget.background,
                  foreground: widget.foreground,
                  icon: AnimatedBuilder(
                    animation: _pop,
                    child: isSelected && widget.selectedIcon != null
                        ? widget.selectedIcon!
                        : widget.icon,
                    builder: (_, child) => _pop.value == 0
                        ? child!
                        : Transform.scale(
                            scale: (1 + _pop.value * .09).clamp(0.82, 1.28),
                            child: child,
                          ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// M3E filled pill button with immediate pointer-down spring compression, G2
/// superellipse corner morphing, and optional concentric G2 canvas halo.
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
    this.haloColor,
    this.haloInset = 0,
    this.restingRadius = 24,
    this.pressedRadius = 12,
    this.scaleDelta = 0.04,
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
  final Color? haloColor;
  final double haloInset;
  final double restingRadius;
  final double pressedRadius;
  final double scaleDelta;

  @override
  Widget build(BuildContext context) {
    final maxRadius = math.max(restingRadius, pressedRadius);
    return PressSpring(
      weights: [onPressed != null ? 1 : 0],
      identities: [actionIdentity],
      childBuilder: (_, _) => child,
      builder: (_, press, scope, content) {
        final radius = _morphRadius(restingRadius, pressedRadius, press, maxRadius: maxRadius);
        return Transform.scale(
          scale: (1 - scaleDelta * press).clamp(0.90, 1.04),
          transformHitTests: false,
          child: _withConcentricHalo(
            radius: radius,
            color: haloColor,
            inset: haloInset,
            child: scope._trackPointer(
              0,
              enabled: onPressed != null,
              child: FilledButton(
                statesController: scope._states[0],
                onPressed: onPressed,
                style: FilledButton.styleFrom(
                  minimumSize: minimumSize ?? Size.zero,
                  fixedSize: size,
                  padding: padding ?? EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  backgroundColor: background,
                  foregroundColor: foreground,
                  disabledBackgroundColor: disabledBackground,
                  disabledForegroundColor: disabledForeground,
                  textStyle: textStyle,
                  animationDuration: Duration.zero,
                  shape: g2Border(BorderRadius.circular(radius)),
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
