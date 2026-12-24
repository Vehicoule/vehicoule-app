import 'dart:math' as math;
import 'dart:ui' show PathMetric, lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:material_ui/material_ui.dart';

import 'playback.g.dart';
import 'playback_clock.dart';
import 'strings.dart';
import 'ui/press.dart';

class PlayButton extends StatefulWidget {
  const PlayButton({
    super.key,
    required this.playing,
    required this.clock,
    this.identity,
    this.transfer = 0,
    this.diameter = 68,
    this.moving = false,
    required this.progress,
    required this.onPressed,
  });

  final bool playing;
  final ValueListenable<double> clock;
  final Object? identity;
  final double diameter;
  final double transfer;
  final bool moving;
  final ValueListenable<Position?> progress;
  final VoidCallback? onPressed;

  @override
  State<PlayButton> createState() => _PlayButtonState();
}

class _PlayButtonState extends State<PlayButton> with SingleTickerProviderStateMixin {
  AnimationController? _morphController;
  late double _radiusFrom = _targetRadius(widget.playing);
  late double _radiusTo = _radiusFrom;
  late double _morphFrom = _targetMorph(widget.playing);
  late double _morphTo = _morphFrom;
  bool _reduced = false;
  double? _motionBaseSize;
  _RenderPlayIconScale? _iconScaleBox;
  double _iconScale = 1.0;

  Object? _buttonCacheKey;
  Widget? _cachedButton;

  static double _targetRadius(bool playing) => playing ? 16.0 : 28.0;
  static double _targetMorph(bool playing) => playing ? 1.0 : 0.0;
  static double _iconSizeFor(double size) => 30 + (size - 56) * .29;

  double get _currentRadius {
    final c = _morphController;
    if (c == null || !c.isAnimating) return _radiusTo;
    return lerpDouble(_radiusFrom, _radiusTo, Curves.easeInOutCubicEmphasized.transform(c.value))!;
  }

  double get _currentMorph {
    final c = _morphController;
    if (c == null || !c.isAnimating) return _morphTo;
    return lerpDouble(_morphFrom, _morphTo, Easing.standard.transform(c.value))!;
  }

  void _onMorphTick() {
    if (mounted) setState(() {});
  }

  void _handlePressed() => widget.onPressed?.call();

  double _buttonSizeFor(PlayButton w) => w.diameter - 2 * (6 - w.transfer);

  @override
  void initState() {
    super.initState();
    if (widget.moving) _motionBaseSize = _buttonSizeFor(widget);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reduced) return;
    _reduced = reduced;
    if (reduced) {
      _morphController?.stop();
      _radiusFrom = _radiusTo = _targetRadius(widget.playing);
      _morphFrom = _morphTo = _targetMorph(widget.playing);
    }
  }

  @override
  void didUpdateWidget(PlayButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.moving && !oldWidget.moving) {
      _motionBaseSize = _buttonSizeFor(oldWidget);
    } else if (!widget.moving) {
      _motionBaseSize = null;
    }

    if (widget.playing != oldWidget.playing) {
      final nextRadius = _targetRadius(widget.playing);
      final nextMorph = _targetMorph(widget.playing);
      if (_reduced) {
        _morphController?.stop();
        _radiusFrom = _radiusTo = nextRadius;
        _morphFrom = _morphTo = nextMorph;
      } else {
        _radiusFrom = _currentRadius;
        _radiusTo = nextRadius;
        _morphFrom = _currentMorph;
        _morphTo = nextMorph;
        final controller = _morphController ??= AnimationController(
          vsync: this,
          duration: Durations.medium2,
        )..addListener(_onMorphTick);
        controller.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _morphController
      ?..removeListener(_onMorphTick)
      ..dispose();
    _iconScaleBox = null;
    super.dispose();
  }

  Widget _buildButton(
    PressSpringState scope, {
    required ThemeData theme,
    required Strings strings,
    required double layoutSize,
    required double radius,
    required double morph,
    required double iconScale,
  }) {
    final enabled = widget.onPressed != null;
    final key = (
      scope,
      theme,
      enabled,
      widget.playing ? strings.pause : strings.play,
      widget.identity,
      widget.playing,
      layoutSize,
      radius,
      morph,
    );
    _iconScale = iconScale;
    final box = _iconScaleBox;
    if (box != null && box.attached) box.scale = iconScale;
    if (_buttonCacheKey == key && _cachedButton != null) return _cachedButton!;
    _buttonCacheKey = key;
    final colors = theme.colorScheme;
    final buttonRadius = radius * layoutSize / 56;
    // Explicit role tokens: never rely on material_ui's state-dependent
    // IconButton.filled defaults, so Play and Pause always render the same
    // crisp primary/onPrimary contrast as the sheet's other black pills.
    final foreground = enabled
        ? colors.onPrimary
        : colors.onSurface.withValues(alpha: .38);
    return _cachedButton = scope.button(
      0,
      tooltip: widget.playing ? strings.pause : strings.play,
      onPressed: enabled ? _handlePressed : null,
      size: Size.square(layoutSize),
      radius: BorderRadius.circular(buttonRadius),
      background: colors.primary,
      foreground: foreground,
      disabledBackground: colors.onSurface.withValues(alpha: .1),
      disabledForeground: foreground,
      icon: _PlayIconScale(
        scale: iconScale,
        onRenderObject: (ro) {
          _iconScaleBox = ro;
          if (ro != null && ro.attached) ro.scale = _iconScale;
        },
        child: AnimatedIcon(
          icon: AnimatedIcons.play_pause,
          color: foreground,
          progress: AlwaysStoppedAnimation(morph),
          size: _iconSizeFor(layoutSize),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = Strings.of(context);
    final gutter = 6 - widget.transfer;
    final size = widget.diameter - 2 * gutter;
    final radius = _currentRadius;
    final morph = _currentMorph;
    final buttonRadius = radius * size / 56;
    final outerRadius = buttonRadius + gutter;
    final layoutSize = widget.moving ? (_motionBaseSize ?? size) : size;
    final motionScale = layoutSize > 0 ? size / layoutSize : 1.0;
    final baseIconSize = _iconSizeFor(layoutSize);
    final iconScale = (motionScale - 1.0).abs() < 1e-4 || baseIconSize <= 0
        ? 1.0
        : _iconSizeFor(size) / (baseIconSize * motionScale);

    return PressSpring(
      weights: [widget.onPressed != null ? 1 : 0],
      identities: [(widget.identity, widget.playing)],
      builder: (_, press, _, child) => Transform.scale(
        scale: (1 - 0.07 * press).clamp(0.86, 1.07),
        transformHitTests: false,
        child: child,
      ),
      childBuilder: (_, scope) {
        final button = _buildButton(
          scope,
          theme: theme,
          strings: strings,
          layoutSize: layoutSize,
          radius: radius,
          morph: morph,
          iconScale: iconScale,
        );
        return SizedBox.square(
          dimension: widget.diameter,
          child: Stack(
            fit: StackFit.expand,
            children: [
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: theme.scaffoldBackgroundColor,
                  shape: g2Border(BorderRadius.circular(outerRadius)),
                ),
              ),
              if (widget.transfer < 1)
                _ProgressRing(
                  radius: outerRadius,
                  opacity: (1 - widget.transfer).clamp(0.0, 1.0),
                  playing: widget.playing,
                  progress: widget.progress,
                  clock: widget.clock,
                ),
              Center(
                child: Transform.scale(scale: motionScale, child: button),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PlayIconScale extends SingleChildRenderObjectWidget {
  const _PlayIconScale({required this.scale, required this.onRenderObject, super.child});

  final double scale;
  final void Function(_RenderPlayIconScale?) onRenderObject;

  @override
  _RenderPlayIconScale createRenderObject(BuildContext context) {
    final ro = _RenderPlayIconScale(scale);
    onRenderObject(ro);
    return ro;
  }

  @override
  void updateRenderObject(BuildContext context, _RenderPlayIconScale renderObject) {
    renderObject.scale = scale;
    onRenderObject(renderObject);
  }

  @override
  void didUnmountRenderObject(_RenderPlayIconScale renderObject) {
    onRenderObject(null);
  }
}

class _RenderPlayIconScale extends RenderProxyBox {
  _RenderPlayIconScale(this._scale);

  double _scale;
  set scale(double value) {
    if (_scale == value) return;
    _scale = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    if (c == null) return;
    if ((_scale - 1.0).abs() < 1e-4) {
      context.paintChild(c, offset);
      return;
    }
    final cx = offset.dx + size.width / 2;
    final cy = offset.dy + size.height / 2;
    context.canvas
      ..save()
      ..translate(cx, cy)
      ..scale(_scale)
      ..translate(-cx, -cy);
    context.paintChild(c, offset);
    context.canvas.restore();
  }
}

class _ProgressRing extends StatefulWidget {
  const _ProgressRing({
    required this.radius,
    required this.opacity,
    required this.playing,
    required this.progress,
    required this.clock,
  });

  final double radius;
  final double opacity;
  final bool playing;
  final ValueListenable<Position?> progress;
  final ValueListenable<double> clock;

  @override
  State<_ProgressRing> createState() => _ProgressRingState();
}

class _ProgressRingState extends State<_ProgressRing> {
  late int _percent = _percentage;
  int get _percentage => (widget.progress.value.fraction * 100).round();
  final _repaint = ValueNotifier<int>(0);
  double _lastPainted = 0;
  double _perimeterPx = 0;

  void _addClockListener(ValueListenable<double> clock) {
    if (clock is PlaybackClock) {
      clock.addCoarseListener(_onTick);
    } else {
      clock.addListener(_onTick);
    }
  }

  void _removeClockListener(ValueListenable<double> clock) {
    // PlaybackClock.removeListener handles both continuous and coarse registrations.
    clock.removeListener(_onTick);
  }

  @override
  void initState() {
    super.initState();
    widget.progress.addListener(_onSample);
    _addClockListener(widget.clock);
  }

  @override
  void didUpdateWidget(_ProgressRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeListener(_onSample);
      widget.progress.addListener(_onSample);
    }
    if (oldWidget.clock != widget.clock) {
      _removeClockListener(oldWidget.clock);
      _addClockListener(widget.clock);
    }
    _percent = _percentage;
  }

  @override
  void dispose() {
    widget.progress.removeListener(_onSample);
    _removeClockListener(widget.clock);
    _repaint.dispose();
    super.dispose();
  }

  void _onSample() {
    final percent = _percentage;
    if (percent != _percent) setState(() => _percent = percent);
  }

  void _onTick() {
    final value = widget.clock.value;
    final delta = value - _lastPainted;
    if (widget.playing && delta >= 0 && value < 1 && delta * _perimeterPx * widget.opacity < .75) {
      return;
    }
    _repaint.value++;
  }

  void _painted(double value, double perimeterPx) {
    _lastPainted = value;
    _perimeterPx = perimeterPx;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      label: Strings.of(context).progress,
      value: '$_percent%',
      child: RepaintBoundary(
        child: CustomPaint(
          key: const ValueKey('play-progress-ring'),
          painter: _Track(
            widget.radius,
            widget.opacity,
            widget.clock,
            colors.primary,
            colors.outline,
            MediaQuery.devicePixelRatioOf(context),
            _painted,
            _repaint,
          ),
        ),
      ),
    );
  }
}

typedef _Outline = ({Path path, PathMetric metric});

class _Track extends CustomPainter {
  _Track(
    this.outerRadius,
    this.opacity,
    this.progress,
    Color active,
    Color inactive,
    this.pixelRatio,
    this.onPainted,
    Listenable repaint,
  ) : _activeColor = active.withValues(alpha: active.a * opacity),
      _inactiveColor = inactive.withValues(alpha: inactive.a * opacity),
      super(repaint: repaint);

  final double outerRadius;
  final double opacity;
  final ValueListenable<double> progress;
  final Color _activeColor;
  final Color _inactiveColor;
  final double pixelRatio;
  final void Function(double, double) onPainted;

  static final _pen = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  static const _stroke = 4.0;
  static const _reference = 100.0;
  static final _cache = <int, _Outline>{};

  // Quantize the centerline radius, keeping stroke and gap in logical pixels.
  static _Outline _outlineFor(double side, double outerRadius) {
    final key = (((outerRadius - _stroke / 2) / side).clamp(0.0, .5) * 64).round();
    return _cache[key] ??= _buildOutline(key * _reference / 64);
  }

  /// Builds a clockwise G2 superellipse centerline contour starting at 12 o'clock.
  static _Outline _buildOutline(double radius) {
    const rect = Rect.fromLTWH(0, 0, _reference, _reference);
    final path = g2Border(BorderRadius.circular(radius)).getOuterPath(rect);
    final raw = path.computeMetrics().first;
    final len = raw.length;
    final target = rect.topCenter;

    // Locate the 12 o'clock point on the closed contour via coarse scan + local refinement.
    const samples = 32;
    var bestS = 0.0;
    var bestD2 = double.infinity;
    for (var i = 0; i < samples; i++) {
      final s = len * i / samples;
      final d = raw.getTangentForOffset(s)!.position - target;
      final d2 = d.distanceSquared;
      if (d2 < bestD2) {
        bestD2 = d2;
        bestS = s;
      }
    }
    var step = len / samples;
    for (var i = 0; i < 16; i++) {
      step /= 2;
      for (final dir in const [-1.0, 1.0]) {
        final s = (bestS + dir * step) % len;
        final d = raw.getTangentForOffset(s < 0 ? s + len : s)!.position - target;
        final d2 = d.distanceSquared;
        if (d2 < bestD2) {
          bestD2 = d2;
          bestS = s < 0 ? s + len : s;
        }
      }
    }

    if (bestS < 1e-4 || (len - bestS) < 1e-4) return (path: path, metric: raw);
    final rotated = raw.extractPath(bestS, len)
      ..extendWithPath(raw.extractPath(0, bestS), Offset.zero);
    return (path: rotated, metric: rotated.computeMetrics().first);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide - _stroke;
    if (opacity <= 0 || side <= 0) return;
    final scale = side / _reference;
    final outline = _outlineFor(side, outerRadius);
    final value = progress.value;
    onPainted(value, outline.metric.length * scale * pixelRatio);
    canvas
      ..save()
      ..translate((size.width - side) / 2, (size.height - side) / 2)
      ..scale(scale);
    _draw(canvas, outline, value, scale);
    canvas.restore();
  }

  void _draw(Canvas canvas, _Outline outline, double value, double scale) {
    final metric = outline.metric;
    final length = metric.length;
    final stroke = _stroke / scale;
    final pen = _pen..strokeWidth = stroke;
    if (value <= 0 || value >= 1) {
      canvas.drawPath(outline.path, pen..color = value <= 0 ? _inactiveColor : _activeColor);
      return;
    }
    final end = length * value;
    final gap = math.min((_stroke + 3) / scale, end);
    final remaining = length - end - 2 * gap;
    if (remaining > 0) {
      pen.color = _inactiveColor.withValues(
        alpha: _inactiveColor.a * (remaining / stroke).clamp(0.0, 1.0),
      );
      canvas.drawPath(metric.extractPath(end + gap, length - gap), pen);
    }
    pen
      ..strokeWidth = math.min(stroke, end)
      ..color = _activeColor;
    canvas.drawPath(metric.extractPath(0, end), pen);
  }

  @override
  bool shouldRepaint(_Track old) =>
      pixelRatio != old.pixelRatio ||
      outerRadius != old.outerRadius ||
      opacity != old.opacity ||
      progress != old.progress ||
      _activeColor != old._activeColor ||
      _inactiveColor != old._inactiveColor;
}
