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
  late final _states = List.generate(
    widget.weights.length,
    (_) => WidgetStatesController()..addListener(_onStatesChanged),
  );
  late final _active = List<(int, Offset)?>.filled(widget.weights.length, null);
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
  void didUpdateWidget(PressSpring oldWidget) {
    super.didUpdateWidget(oldWidget);
    assert(widget.weights.length == _states.length);
    for (var i = 0; i < _states.length; i++) {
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

/// M3E icon button with immediate pointer-down spring press, bidirectional G2
/// shape morphing, and expressive toggle bounce.
///
/// Allocates zero [AnimationController]s / [Ticker]s at rest; press, shape, and
/// toggle pop controllers are created lazily on first interaction.
class ExpressiveIconButton extends StatefulWidget {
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

  /// Optional logical item identity (e.g. track ID). When [itemScope] changes
  /// across builds on a recycled row, selection state snaps without firing the
  /// expressive toggle pop or shape transition.
  final Object? itemScope;
  final bool? selected;

  /// Optional identity for multi-state toggles (e.g. 3-state repeat). Changes
  /// fire the expressive pop spring; defaults to [selected] when omitted.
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
  State<ExpressiveIconButton> createState() => _ExpressiveIconButtonState();
}

class _ExpressiveIconButtonState extends State<ExpressiveIconButton> with TickerProviderStateMixin {
  AnimationController? _pop;
  AnimationController? _shape;
  late double _shapeFrom = _targetRadius;
  late double _shapeTo = _targetRadius;
  bool _reduced = false;

  double get _targetRadius =>
      widget.selected == true ? widget.selectedRadius : widget.restingRadius;

  double get _restingRadius {
    final shape = _shape;
    if (shape == null || !shape.isAnimating) return _shapeTo;
    final t = AppMotion.shapeCurve.transform(shape.value);
    return _shapeFrom + (_shapeTo - _shapeFrom) * t;
  }

  /// Stops the pop/shape controllers and snaps both to the rest radius. Used
  /// when reduced motion is enabled or the logical item scope changes.
  void _snapToRest() {
    if (_pop != null && (_pop!.isAnimating || _pop!.value != 0)) {
      _pop!
        ..stop()
        ..value = 0;
    }
    _shape?.stop();
    _shapeFrom = _shapeTo = _targetRadius;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced) _snapToRest();
  }

  @override
  void didUpdateWidget(ExpressiveIconButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextRadius = _targetRadius;
    final oldRadius = oldWidget.selected == true
        ? oldWidget.selectedRadius
        : oldWidget.restingRadius;
    final sameScope = widget.itemScope == oldWidget.itemScope;

    if (!sameScope || _reduced) {
      _snapToRest();
      return;
    }

    if (nextRadius != oldRadius) {
      _shapeFrom = _restingRadius;
      _shapeTo = nextRadius;
      final shape = _shape ??= AnimationController(vsync: this, duration: AppMotion.short);
      shape
        ..duration = AppMotion.short
        ..forward(from: 0);
    }

    final changed = widget.popKey != null || oldWidget.popKey != null
        ? oldWidget.popKey != widget.popKey
        : oldWidget.selected != null &&
              widget.selected != null &&
              oldWidget.selected != widget.selected;
    if (changed) {
      final positive = widget.selected ?? true;
      final pop = _pop ??= AnimationController.unbounded(vsync: this, value: 0);
      pop.animateWith(
        SpringSimulation(AppMotion.pressRelease, 0, 0, positive ? 5.2 : -3.4, snapToEnd: true),
      );
    }
  }

  @override
  void dispose() {
    _pop?.dispose();
    _shape?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isSelected = widget.selected == true;
    final maxRadius = math.min(widget.size.width, widget.size.height) / 2;
    final iconWidget = isSelected && widget.selectedIcon != null
        ? widget.selectedIcon!
        : widget.icon;

    return PressSpring(
      weights: [widget.onPressed != null ? 1 : 0],
      identities: [widget.actionIdentity],
      builder: (_, press, scope, _) {
        final scale = (1 - 0.06 * press).clamp(0.86, 1.06);
        return AnimatedBuilder(
          animation: _shape ?? kAlwaysCompleteAnimation,
          builder: (_, _) {
            final radius = _morphRadius(
              _restingRadius,
              widget.pressedRadius,
              press,
              maxRadius: maxRadius,
            );
            return Transform.scale(
              scale: scale,
              transformHitTests: false,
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
                disabledBackground: widget.disabledBackground,
                disabledForeground: widget.disabledForeground,
                icon: AnimatedBuilder(
                  animation: _pop ?? kAlwaysDismissedAnimation,
                  child: iconWidget,
                  builder: (_, child) {
                    final popValue = _pop?.value ?? 0.0;
                    return popValue == 0.0
                        ? child!
                        : Transform.scale(
                            scale: (1 + popValue * .09).clamp(0.82, 1.28),
                            child: child,
                          );
                  },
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
            child: scope.trackPointer(
              0,
              enabled: onPressed != null,
              child: FilledButton(
                statesController: scope.statesFor(0),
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
