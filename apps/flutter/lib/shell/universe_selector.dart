import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show DeviceGestureSettings, DragStartBehavior, GestureBinding;
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import '../ui/press.dart';

class UniverseSelector extends StatefulWidget {
  const UniverseSelector({
    super.key,
    required this.capsule,
    required this.chrome,
    required this.names,
    required this.extra,
    required this.selected,
    required this.onSelected,
  });

  final Widget Function(Widget) capsule;
  final ShellChromeColors chrome;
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
    if (_pointer case final pointer?) GestureBinding.instance.cancelPointer(pointer);
    _pointer = null;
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

  void _release(PointerEvent event) {
    if (!mounted || event.pointer != _pointer) return;
    _pointer = null;
    _animatePress(0);
    if (event is PointerCancelEvent && _dragging) {
      _dragging = false;
      _animatePos(widget.selected.toDouble());
    }
  }

  void _select(int i) {
    if (!mounted || _pointer != null || _dragging) return;
    _tapFrom = widget.selected;
    _tapTo = i;
    _animatePos(i.toDouble(), velocity: _pos.velocity);
    if (i != widget.selected) widget.onSelected(i);
  }

  @override
  Widget build(BuildContext context) {
    final maxIndex = widget.names.length - 1;
    return Listener(
      onPointerDown: (event) {
        if (!mounted) return;
        if (_pointer != null || _dragging) {
          GestureBinding.instance.cancelPointer(event.pointer);
          return;
        }
        _pointer = event.pointer;
        _animatePress(1);
      },
      onPointerUp: _release,
      onPointerCancel: _release,
      child: widget.capsule(_gestures(maxIndex)),
    );
  }

  Widget _gestures(int maxIndex) {
    return MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 5)),
      child: GestureDetector(
        excludeFromSemantics: true,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (_) {
          if (!mounted || _pointer == null) return;
          _dragging = true;
          _tapFrom = _tapTo = null;
          _dragTravel = 0.0;
          _pos.stop();
          _pos.value = _pos.value.clamp(0.0, maxIndex.toDouble());
        },
        onHorizontalDragUpdate: (e) {
          if (!mounted || !_dragging) return;
          _dragTravel += e.delta.dx;
          final step = e.delta.dx / 48.0;
          final cur = _pos.value;
          final maxD = maxIndex.toDouble();
          if (cur >= maxD && step > 0) {
            _pos.value = maxD + ((cur - maxD) + step * 0.22).clamp(0.0, 0.28);
          } else if (cur <= 0.0 && step < 0) {
            _pos.value = -((-cur) - step * 0.22).clamp(0.0, 0.28);
          } else {
            _pos.value = (cur + step).clamp(-0.28, maxD + 0.28);
          }
        },
        onHorizontalDragEnd: (details) {
          if (!mounted || !_dragging) return;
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
          if (!mounted || !_dragging) return;
          _dragging = false;
          _tapFrom = _tapTo = null;
          _animatePos(widget.selected.toDouble());
        },
        child: RepaintBoundary(
          child: Stack(
            children: [
              _indicator(),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [for (var i = 0; i <= maxIndex; i++) _slot(i)],
              ),
            ],
          ),
        ),
      ),
    );
  }

  double get _position => _pos.value.clamp(0.0, 2.0);
  double get _compression => .03 * _press.value.clamp(-.2, 1.25);

  // The G2 shape and its layout stay fixed. Only its paint transform moves.
  Widget _indicator() {
    final width = 48 + widget.extra;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _merged,
        child: SizedBox(
          width: width,
          height: 48,
          child: DecoratedBox(
            key: const ValueKey('universe-indicator'),
            decoration: ShapeDecoration(
              color: widget.chrome.activePill,
              shape: g2Border(BorderRadius.circular(AppRadius.pillCompact)),
            ),
          ),
        ),
        builder: (_, child) {
          final p = _position;
          final overshoot = ((_pos.value - p) * 14).clamp(-6.0, 6.0);
          final scale = 1 - _compression;
          return Transform.translate(
            offset: Offset(48 * p + overshoot / 2, 0),
            child: Transform.scale(
              scaleX: scale * (1 - overshoot.abs() / width),
              scaleY: scale,
              child: child,
            ),
          );
        },
      ),
    );
  }

  // Keep the Material tap, keyboard and semantics targets at their committed
  // widths. The tight viewport isolates moving ink from button layout.
  Widget _slot(int i) {
    final selected = widget.selected == i;
    final width = 48 + (selected ? widget.extra : 0.0);
    final center = 48 * i + width / 2 + (i > widget.selected ? widget.extra : 0);
    final label = widget.names[i];
    final style = Theme.of(context).textTheme.labelLarge!;
    final active = Icon(_icons[i], size: 22, color: widget.chrome.activeInk, semanticLabel: label);
    final idle = Icon(_icons[i], size: 22, color: widget.chrome.capsuleInk, semanticLabel: label);
    return SizedBox(
      width: width,
      height: 48,
      child: MergeSemantics(
        child: Semantics(
          selected: selected,
          child: TextButton(
            style: _pillStyle,
            onPressed: () => _select(i),
            child: SizedBox.expand(
              child: OverflowBox(
                minWidth: 48 + widget.extra,
                maxWidth: 48 + widget.extra,
                child: Flow.unwrapped(
                  clipBehavior: Clip.none,
                  delegate: _SlotInk(this, i, center, widget.extra),
                  children: [
                    AnimatedBuilder(
                      animation: _pos,
                      builder: (_, _) {
                        final cover = _geometry(i).cover;
                        if (cover == 0) return idle;
                        if (cover == 1) return active;
                        return Icon(
                          _icons[i],
                          size: 22,
                          semanticLabel: label,
                          color: Color.lerp(idle.color, active.color, cover),
                        );
                      },
                    ),
                    if (widget.extra > 0)
                      ExcludeSemantics(
                        child: Text(
                          label,
                          maxLines: 1,
                          softWrap: false,
                          style: style.copyWith(color: widget.chrome.activeInk),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  ({double center, double share, double cover}) _geometry(int i) {
    final p = _position;
    final skip =
        !_dragging && _tapFrom != null && _tapTo != null && (_tapTo! - _tapFrom!).abs() == 2;
    final first = skip ? 1 - p / 2 : (1 - p).clamp(0.0, 1.0);
    final last = skip ? p / 2 : (p - 1).clamp(0.0, 1.0);
    final share = switch (i) {
      0 => first,
      1 => 1 - first - last,
      _ => last,
    };
    final before = switch (i) {
      0 => 0.0,
      1 => first,
      _ => 1 - last,
    };
    final center = 48 * i + 24 + widget.extra * (before + share / 2);
    final left = 48 * p;
    final cover =
        ((math.min(left + 48 + widget.extra, center + 14) - math.max(left, center - 14)) / 28)
            .clamp(0.0, 1.0);
    return (center: center, share: share, cover: cover);
  }
}

// Repaint the already laid-out glyphs at their interpolated centers. Neither
// the label nor its Material tap target changes constraints during a drag.
class _SlotInk extends FlowDelegate {
  _SlotInk(this.state, this.index, this.committedCenter, this.extra)
    : super(repaint: state._merged);

  final _UniverseSelectorState state;
  final int index;
  final double committedCenter, extra;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) => constraints.loosen();

  @override
  void paintChildren(FlowPaintingContext context) {
    final (:center, :cover, :share) = state._geometry(index);
    final scale = 1 - state._compression * cover;
    final x = context.size.width / 2 + center - committedCenter;
    final y = context.size.height / 2;
    Matrix4 position(int child, double dx) {
      final size = context.getChildSize(child)!;
      return Matrix4.identity()
        ..translateByDouble(x + (dx - size.width / 2) * scale, y - size.height / 2 * scale, 0, 1)
        ..scaleByDouble(scale, scale, 1, 1);
    }

    var shift = 0.0;
    if (extra > 0 && share > .01) {
      final fullAt = (1 - 22 / extra).clamp(.68, .96);
      shift = (context.getChildSize(1)!.width + 4) * (share / fullAt).clamp(0.0, 1.0) / 2;
      final alpha = Interval(fullAt - .04, .96, curve: Curves.easeOut).transform(share);
      if (alpha > 0) context.paintChild(1, transform: position(1, 13), opacity: alpha);
    }
    context.paintChild(0, transform: position(0, -shift));
  }

  @override
  bool shouldRepaint(_SlotInk old) =>
      index != old.index ||
      committedCenter != old.committedCenter ||
      extra != old.extra ||
      state != old.state;
}
