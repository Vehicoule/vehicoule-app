import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DeviceGestureSettings, DragStartBehavior;
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:material_ui/material_ui.dart';

import '../ui/press.dart';

class UniverseSelector extends StatefulWidget {
  const UniverseSelector({
    super.key,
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
  State<UniverseSelector> createState() => _UniverseSelectorState();
}

class _UniverseSelectorState extends State<UniverseSelector> with TickerProviderStateMixin {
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
  void didUpdateWidget(UniverseSelector old) {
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
