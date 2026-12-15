import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'button_press.dart';

/// Connected Previous / Next transport controls for the expanded player.
///
/// Built from native Material 3 Expressive [IconButton.filled] controls. Their
/// [WidgetStatesController]s drive the connected geometry: a [Listener] reports
/// pointer down immediately (before Material's tap deadline), while Material
/// keeps ownership of activation, cancellation, keyboard focus and semantics.
class TransportGroup extends StatefulWidget {
  const TransportGroup({
    super.key,
    this.previous,
    this.next,
    required this.previousLabel,
    required this.nextLabel,
  });

  /// Outer layout width, including the 4 px canvas halo on each side.
  static const double width = 149;

  /// Outer layout height, including the 4 px canvas halo on top and bottom.
  static const double height = 62;

  final VoidCallback? previous;
  final VoidCallback? next;
  final String previousLabel;
  final String nextLabel;

  @override
  State<TransportGroup> createState() => _TransportGroupState();
}

class _TransportGroupState extends State<TransportGroup> with SingleTickerProviderStateMixin {
  static const double _halo = 4;
  static const double _gap = 4;
  static const double _buttonHeight = TransportGroup.height - 2 * _halo;
  static const double _restButtonWidth = (TransportGroup.width - 2 * _halo - _gap) / 2;
  static const double _outerRadius = _buttonHeight / 2;
  static const double _restInnerRadius = 8;
  static const double _expandPx = 10;
  static const double _maxShift = 18;
  static const double _innerRadiusShift = 3.5;
  static const double _minInnerRadius = 4;
  static const double _maxInnerRadius = 12;
  static const double _iconSize = 28;

  late final AnimationController _bias = AnimationController.unbounded(vsync: this);
  final ButtonPress _previous = ButtonPress();
  final ButtonPress _next = ButtonPress();
  bool _reduced = false;
  double _target = 0;
  double _touchSlop = kTouchSlop;

  @override
  void initState() {
    super.initState();
    _previous.states.addListener(_syncTarget);
    _next.states.addListener(_syncTarget);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _touchSlop = MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reduced) return;
    _reduced = reduced;
    if (_reduced) {
      _bias.stop();
      _target = 0;
      if (_bias.value != 0) {
        if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
          SchedulerBinding.instance.addPostFrameCallback((_) {
            if (mounted && _reduced) _bias.value = 0;
          });
        } else {
          _bias.value = 0;
        }
      }
    } else {
      _syncTarget();
    }
  }

  @override
  void didUpdateWidget(TransportGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.previous == null) _previous.release();
    if (widget.next == null) _next.release();
  }

  void _syncTarget() {
    if (_reduced) {
      _target = 0;
      return;
    }
    final target = _previous.pressed == _next.pressed ? 0.0 : (_previous.pressed ? 1.0 : -1.0);
    if (target == _target) return;
    _target = target;
    if (_bias.value == target && _bias.velocity == 0) {
      // A release can precede the first tick of the press spring.
      _bias.stop();
      return;
    }
    _bias.animateWith(
      SpringSimulation(
        target == 0 ? Springs.expressiveFastSpatial : Springs.standardFastSpatial,
        _bias.value,
        target,
        _bias.velocity,
        snapToEnd: true,
      ),
    );
  }

  @override
  void dispose() {
    _previous.states.removeListener(_syncTarget);
    _next.states.removeListener(_syncTarget);
    _previous.dispose();
    _next.dispose();
    _bias.dispose();
    super.dispose();
  }

  Widget _buildButton({
    required ButtonPress press,
    required VoidCallback? onPressed,
    required double width,
    required BorderRadiusGeometry radius,
    required String tooltip,
    required IconData icon,
    required Color backgroundColor,
    required Color foregroundColor,
  }) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: onPressed == null ? null : press.down,
      onPointerMove: (event) => press.move(event, _touchSlop),
      onPointerUp: press.up,
      onPointerCancel: press.up,
      child: IconButton.filled(
        statesController: press.states,
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          minimumSize: Size.zero,
          fixedSize: Size(width, _buttonHeight),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          iconSize: _iconSize,
          backgroundColor: backgroundColor,
          foregroundColor: foregroundColor,
          shape: RoundedRectangleBorder(borderRadius: radius),
          animationDuration: Duration.zero,
        ),
        icon: Icon(icon),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final canvas = theme.scaffoldBackgroundColor;
    final surface = dark ? colors.surfaceContainerHigh : colors.surface;

    return SizedBox(
      width: TransportGroup.width,
      height: TransportGroup.height,
      child: AnimatedBuilder(
        animation: _bias,
        builder: (context, _) {
          final bias = _reduced ? 0.0 : _bias.value;
          final delta = (bias * _expandPx).clamp(-_maxShift, _maxShift);
          final previousWidth = _restButtonWidth + delta;
          final nextWidth = _restButtonWidth - delta;
          final previousInner = (_restInnerRadius - _innerRadiusShift * bias).clamp(
            _minInnerRadius,
            _maxInnerRadius,
          );
          final nextInner = (_restInnerRadius + _innerRadiusShift * bias).clamp(
            _minInnerRadius,
            _maxInnerRadius,
          );

          return Stack(
            fit: StackFit.expand,
            children: [
              PositionedDirectional(
                start: 0,
                top: 0,
                width: previousWidth + 2 * _halo,
                height: TransportGroup.height,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: canvas,
                      borderRadius: BorderRadiusDirectional.horizontal(
                        start: const Radius.circular(_outerRadius + _halo),
                        end: Radius.circular(previousInner + _halo),
                      ),
                    ),
                  ),
                ),
              ),
              PositionedDirectional(
                end: 0,
                top: 0,
                width: nextWidth + 2 * _halo,
                height: TransportGroup.height,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: canvas,
                      borderRadius: BorderRadiusDirectional.horizontal(
                        start: Radius.circular(nextInner + _halo),
                        end: const Radius.circular(_outerRadius + _halo),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(_halo),
                child: Row(
                  children: [
                    _buildButton(
                      press: _previous,
                      onPressed: widget.previous,
                      width: previousWidth,
                      radius: BorderRadiusDirectional.horizontal(
                        start: const Radius.circular(_outerRadius),
                        end: Radius.circular(previousInner),
                      ),
                      tooltip: widget.previousLabel,
                      icon: Icons.skip_previous_rounded,
                      backgroundColor: surface,
                      foregroundColor: colors.primary,
                    ),
                    const SizedBox(width: _gap),
                    _buildButton(
                      press: _next,
                      onPressed: widget.next,
                      width: nextWidth,
                      radius: BorderRadiusDirectional.horizontal(
                        start: Radius.circular(nextInner),
                        end: const Radius.circular(_outerRadius),
                      ),
                      tooltip: widget.nextLabel,
                      icon: Icons.skip_next_rounded,
                      backgroundColor: surface,
                      foregroundColor: colors.primary,
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
