import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Tracks the active pointer so press feedback starts immediately on pointer
/// down instead of waiting for Material's tap deadline.
class ButtonPress {
  final WidgetStatesController states = WidgetStatesController();
  int? _pointer;
  Offset? _origin;

  bool get pressed => states.value.contains(WidgetState.pressed);

  void down(PointerDownEvent event) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event.pointer;
    _origin = event.position;
    states.update(WidgetState.pressed, true);
  }

  void move(PointerMoveEvent event, double touchSlop) {
    if (_pointer != event.pointer) return;
    if (event.buttons != kPrimaryButton || (event.position - _origin!).distance > touchSlop) {
      release();
    }
  }

  void up(PointerEvent event) {
    if (_pointer == event.pointer) release();
  }

  void release() {
    _pointer = null;
    _origin = null;
    states.update(WidgetState.pressed, false);
  }

  void dispose() => states.dispose();
}

/// Shared spring, reduced-motion, lifecycle and pointer wiring for [ButtonPress]
/// controls backed by Material buttons.
mixin ButtonPressSpring<T extends StatefulWidget> on State<T>, TickerProvider {
  late final AnimationController _pressController = AnimationController.unbounded(vsync: this);
  bool _reducedMotion = false;
  double _pressTarget = 0;
  double _touchSlop = kTouchSlop;

  Iterable<ButtonPress> get buttonPresses;
  double get pressTarget;

  Listenable get pressAnimation => _pressController;
  double get pressValue => _reducedMotion ? 0.0 : _pressController.value;
  bool get reducedMotion => _reducedMotion;

  @override
  void initState() {
    super.initState();
    for (final press in buttonPresses) {
      press.states.addListener(_syncPressSpring);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _touchSlop = MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reducedMotion) return;
    _reducedMotion = reduced;
    if (_reducedMotion) {
      _pressController.stop();
      _pressTarget = 0;
      if (_pressController.value != 0) {
        if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
          SchedulerBinding.instance.addPostFrameCallback((_) {
            if (mounted && _reducedMotion) _pressController.value = 0;
          });
        } else {
          _pressController.value = 0;
        }
      }
    } else {
      _syncPressSpring();
    }
  }

  void _syncPressSpring() {
    if (_reducedMotion) {
      _pressTarget = 0;
      return;
    }
    final target = pressTarget;
    if (target == _pressTarget) return;
    _pressTarget = target;
    if (_pressController.value == target && _pressController.velocity == 0) {
      // A release can precede the first tick of the press spring.
      _pressController.stop();
      return;
    }
    _pressController.animateWith(
      SpringSimulation(
        target == 0 ? Springs.expressiveFastSpatial : Springs.standardFastSpatial,
        _pressController.value,
        target,
        _pressController.velocity,
        snapToEnd: true,
      ),
    );
  }

  Widget buildPressListener({
    required ButtonPress press,
    required bool enabled,
    required Widget child,
  }) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: enabled ? press.down : null,
      onPointerMove: (event) => press.move(event, _touchSlop),
      onPointerUp: press.up,
      onPointerCancel: press.up,
      child: child,
    );
  }

  @override
  void dispose() {
    for (final press in buttonPresses) {
      press.states.removeListener(_syncPressSpring);
      press.dispose();
    }
    _pressController.dispose();
    super.dispose();
  }
}
