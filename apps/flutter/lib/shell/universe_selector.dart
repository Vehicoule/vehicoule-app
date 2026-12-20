import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show DeviceGestureSettings, DragStartBehavior, GestureBinding;
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/rendering.dart' show PipelineOwner, RenderProxyBox, TransformLayer;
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
  final _indicatorRepaint = _RepaintSignal();
  final _slotRepaints = List<_RepaintSignal>.generate(_icons.length, (_) => _RepaintSignal());
  _IndicatorSnapshot? _lastIndicator;
  final _lastSlots = List<_SlotSnapshot?>.filled(_icons.length, null);

  int? _pointer;
  bool _dragging = false;
  bool _reduced = false;
  int? _tapFrom, _tapTo;
  double _dragTravel = 0.0;
  late double _springTarget = widget.selected.toDouble();

  @override
  void initState() {
    super.initState();
    _captureSnapshots();
    _pos.addStatusListener(_onPosStatus);
    _merged.addListener(_onMotionTick);
  }

  @override
  void dispose() {
    if (_pointer case final pointer?) GestureBinding.instance.cancelPointer(pointer);
    _pointer = null;
    _merged.removeListener(_onMotionTick);
    _indicatorRepaint.dispose();
    for (final signal in _slotRepaints) {
      signal.dispose();
    }
    _pos
      ..removeStatusListener(_onPosStatus)
      ..dispose();
    _press.dispose();
    super.dispose();
  }

  void _captureSnapshots() {
    final p = _position;
    final overshoot = _overshoot;
    final compression = _compression;
    _lastIndicator = (p: p, overshoot: overshoot, compression: compression);
    for (var i = 0; i < _slotRepaints.length; i++) {
      final (:center, :share, :cover) = _geometry(i);
      _lastSlots[i] = (center: center, share: share, cover: cover, scale: 1 - compression * cover);
    }
  }

  void _onMotionTick() {
    final p = _position;
    final overshoot = _overshoot;
    final compression = _compression;
    final nextIndicator = (p: p, overshoot: overshoot, compression: compression);
    if (nextIndicator != _lastIndicator) {
      _lastIndicator = nextIndicator;
      _indicatorRepaint.notify();
    }
    for (var i = 0; i < _slotRepaints.length; i++) {
      final (:center, :share, :cover) = _geometry(i);
      final nextSlot = (center: center, share: share, cover: cover, scale: 1 - compression * cover);
      if (nextSlot != _lastSlots[i]) {
        _lastSlots[i] = nextSlot;
        _slotRepaints[i].notify();
      }
    }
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
    if (old.extra != widget.extra ||
        old.selected != widget.selected ||
        old.chrome != widget.chrome) {
      _captureSnapshots();
    }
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
    assert(widget.names.length == _icons.length);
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
    );
  }

  double get _position => _pos.value.clamp(0.0, 2.0);
  double get _overshoot => ((_pos.value - _position) * 14).clamp(-6.0, 6.0);
  double get _compression => .03 * _press.value.clamp(-.2, 1.25);

  // The G2 shape and its layout stay fixed. Only its paint transform moves.
  Widget _indicator() {
    final width = 48 + widget.extra;
    return RepaintBoundary(
      child: IgnorePointer(
        child: _IndicatorTransform(
          repaint: _indicatorRepaint,
          width: width,
          position: () => _position,
          overshoot: () => _overshoot,
          compression: () => _compression,
          child: RepaintBoundary(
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
          ),
        ),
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
    final textDirection = Directionality.of(context);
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
                child: RepaintBoundary(
                  child: Flow.unwrapped(
                    clipBehavior: Clip.none,
                    delegate: _SlotInk(this, i, center, widget.extra, _slotRepaints[i]),
                    children: [
                      _SlotGlyph(
                        icon: _icons[i],
                        idleColor: widget.chrome.capsuleInk,
                        activeColor: widget.chrome.activeInk,
                        cover: () => _geometry(i).cover,
                        textDirection: textDirection,
                        child: Icon(
                          _icons[i],
                          size: 22,
                          color: widget.chrome.capsuleInk,
                          semanticLabel: label,
                        ),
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

typedef _IndicatorSnapshot = ({double p, double overshoot, double compression});
typedef _SlotSnapshot = ({double center, double share, double cover, double scale});

class _RepaintSignal extends ChangeNotifier {
  void notify() => notifyListeners();
}

// Applies the active indicator's translation and scale directly at paint time so
// dragging or springing updates only a TransformLayer without rebuilding widgets.
class _IndicatorTransform extends SingleChildRenderObjectWidget {
  const _IndicatorTransform({
    required this.repaint,
    required this.width,
    required this.position,
    required this.overshoot,
    required this.compression,
    required super.child,
  });

  final Listenable repaint;
  final double width;
  final double Function() position;
  final double Function() overshoot;
  final double Function() compression;

  @override
  _RenderIndicatorTransform createRenderObject(BuildContext context) => _RenderIndicatorTransform(
    repaint: repaint,
    width: width,
    position: position,
    overshoot: overshoot,
    compression: compression,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderIndicatorTransform renderObject) {
    renderObject
      ..repaint = repaint
      ..width = width
      ..position = position
      ..overshoot = overshoot
      ..compression = compression;
  }
}

class _RenderIndicatorTransform extends RenderProxyBox {
  _RenderIndicatorTransform({
    required Listenable repaint,
    required double width,
    required double Function() position,
    required double Function() overshoot,
    required double Function() compression,
  }) : this._(repaint, width, position, overshoot, compression);

  _RenderIndicatorTransform._(
    this._repaint,
    this._width,
    this._position,
    this._overshoot,
    this._compression,
  );

  Listenable _repaint;
  double _width;
  double Function() _position;
  double Function() _overshoot;
  double Function() _compression;

  set repaint(Listenable value) {
    if (value == _repaint) return;
    if (attached) _repaint.removeListener(markNeedsPaint);
    _repaint = value;
    if (attached) _repaint.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  set width(double value) {
    if (value == _width) return;
    _width = value;
    markNeedsPaint();
  }

  set position(double Function() value) => _position = value;
  set overshoot(double Function() value) => _overshoot = value;
  set compression(double Function() value) => _compression = value;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _repaint.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _repaint.removeListener(markNeedsPaint);
    super.detach();
  }

  Matrix4 _computeTransform() {
    final p = _position();
    final over = _overshoot();
    final scale = 1 - _compression();
    final sx = scale * (1 - over.abs() / _width);
    final sy = scale;
    final cx = size.width / 2;
    final cy = size.height / 2;
    final tx = 48 * p + over / 2;
    return Matrix4.identity()
      ..translateByDouble(tx + cx * (1 - sx), cy * (1 - sy), 0, 1)
      ..scaleByDouble(sx, sy, 1, 1);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _computeTransform(),
      super.paint,
      oldLayer: layer as TransformLayer?,
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (hasSize) transform.multiply(_computeTransform());
  }
}

// Keeps a single static Icon widget for semantics, hit-testing and layout while
// painting active or interpolated glyph color directly without widget rebuilds.
class _SlotGlyph extends SingleChildRenderObjectWidget {
  const _SlotGlyph({
    required this.icon,
    required this.idleColor,
    required this.activeColor,
    required this.cover,
    required this.textDirection,
    required super.child,
  });

  final IconData icon;
  final Color idleColor;
  final Color activeColor;
  final double Function() cover;
  final TextDirection textDirection;

  @override
  _RenderSlotGlyph createRenderObject(BuildContext context) => _RenderSlotGlyph(
    icon: icon,
    idleColor: idleColor,
    activeColor: activeColor,
    cover: cover,
    textDirection: textDirection,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderSlotGlyph renderObject) {
    renderObject
      ..icon = icon
      ..idleColor = idleColor
      ..activeColor = activeColor
      ..cover = cover
      ..textDirection = textDirection;
  }
}

class _RenderSlotGlyph extends RenderProxyBox {
  _RenderSlotGlyph({
    required IconData icon,
    required Color idleColor,
    required Color activeColor,
    required double Function() cover,
    required TextDirection textDirection,
  }) : this._(icon, idleColor, activeColor, cover, textDirection);

  _RenderSlotGlyph._(
    this._icon,
    this._idleColor,
    this._activeColor,
    this._cover,
    this._textDirection,
  );

  IconData _icon;
  Color _idleColor;
  Color _activeColor;
  double Function() _cover;
  TextDirection _textDirection;

  TextPainter? _activePainter;
  TextPainter? _blendPainter;
  Color? _blendColor;

  set icon(IconData value) {
    if (value == _icon) return;
    _icon = value;
    _clearPainters();
    markNeedsPaint();
  }

  set idleColor(Color value) {
    if (value == _idleColor) return;
    _idleColor = value;
    _clearBlendPainter();
    markNeedsPaint();
  }

  set activeColor(Color value) {
    if (value == _activeColor) return;
    _activeColor = value;
    _clearPainters();
    markNeedsPaint();
  }

  set cover(double Function() value) {
    _cover = value;
    markNeedsPaint();
  }

  @override
  void performLayout() {
    final previous = hasSize ? size : null;
    super.performLayout();
    if (previous != size) _clearPainters();
  }

  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    _clearPainters();
    markNeedsPaint();
  }

  void _clearBlendPainter() {
    _blendPainter?.dispose();
    _blendPainter = null;
    _blendColor = null;
  }

  void _clearPainters() {
    _activePainter?.dispose();
    _activePainter = null;
    _clearBlendPainter();
  }

  TextPainter _buildPainter(Color color) => TextPainter(
    text: TextSpan(
      text: String.fromCharCode(_icon.codePoint),
      style: TextStyle(
        inherit: false,
        color: color,
        fontSize: size.shortestSide,
        fontFamily: _icon.fontFamily,
        package: _icon.fontPackage,
        fontFamilyFallback: _icon.fontFamilyFallback,
        height: 1.0,
        leadingDistribution: TextLeadingDistribution.even,
      ),
    ),
    textDirection: _textDirection,
  )..layout();

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = _cover();
    if (c <= 0.0) {
      super.paint(context, offset);
      return;
    }
    final TextPainter painter;
    if (c >= 1.0) {
      painter = _activePainter ??= _buildPainter(_activeColor);
    } else {
      final blended = Color.lerp(_idleColor, _activeColor, c)!;
      if (_blendPainter == null || _blendColor != blended) {
        _blendPainter?.dispose();
        _blendColor = blended;
        _blendPainter = _buildPainter(blended);
      }
      painter = _blendPainter!;
    }
    painter.paint(
      context.canvas,
      offset + Offset((size.width - painter.width) / 2, (size.height - painter.height) / 2),
    );
  }

  @override
  void dispose() {
    _clearPainters();
    super.dispose();
  }
}

// Repaint the already laid-out glyphs at their interpolated centers. Neither
// the label nor its Material tap target changes constraints during a drag.
class _SlotInk extends FlowDelegate {
  _SlotInk(this.state, this.index, this.committedCenter, this.extra, Listenable repaint)
    : super(repaint: repaint);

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
      final start = fullAt - .04;
      final t = ((share - start) / (.96 - start)).clamp(0.0, 1.0);
      final alpha = t <= 0 ? 0.0 : (t >= 1 ? 1.0 : Curves.easeOut.transform(t));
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
