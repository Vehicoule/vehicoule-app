import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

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

  Widget button(
    int i, {
    required String tooltip,
    required VoidCallback? onPressed,
    required Size size,
    required BorderRadiusGeometry radius,
    required Widget icon,
    double? iconSize,
    Color? background,
    Color? foreground,
  }) {
    return PressGuard(
      identity: (widget.identities?[i], onPressed != null),
      onDown: (e) {
        if (onPressed == null || _active[i] != null) return;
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
      child: IconButton.filled(
        statesController: _states[i],
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          minimumSize: Size.zero,
          fixedSize: size,
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          iconSize: iconSize,
          backgroundColor: background,
          foregroundColor: foreground,
          shape: RoundedRectangleBorder(borderRadius: radius),
          animationDuration: Duration.zero,
        ),
        icon: icon,
      ),
    );
  }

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
