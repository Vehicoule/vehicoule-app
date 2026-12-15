import 'package:flutter/gestures.dart';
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
