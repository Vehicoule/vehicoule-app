import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';

import 'playback.g.dart';
import 'strings.dart';

extension PlaybackFraction on Position? {
  double get fraction {
    final sample = this;
    if (sample == null || sample.durationMs <= 0) return 0;
    return (sample.positionMs / sample.durationMs).clamp(0, 1);
  }
}

class PlayButton extends StatefulWidget {
  const PlayButton({
    super.key,
    required this.playing,
    required this.progress,
    required this.onPressed,
  });
  final bool playing;
  final ValueListenable<Position?> progress;
  final VoidCallback? onPressed;

  @override
  State<PlayButton> createState() => _PlayButtonState();
}

class _PlayButtonState extends State<PlayButton> with SingleTickerProviderStateMixin {
  // Two 250 ms sample periods plus dispatch jitter.
  static const _horizonMs = 550.0;
  late final _ring = ValueNotifier(widget.progress.value.fraction);
  late final Ticker _ticker;
  Duration _lastFrame = Duration.zero;
  Duration _start = Duration.zero;
  double _fromMs = 0;
  bool _reduced = false;

  void _snap() {
    _ticker.stop();
    _ring.value = widget.progress.value.fraction;
  }

  void _sample() {
    final sample = widget.progress.value;
    if (_reduced ||
        !widget.playing ||
        widget.onPressed == null ||
        sample == null ||
        !sample.advancing ||
        sample.durationMs <= 0) {
      _snap();
      return;
    }
    // A seek or a restored session starts a new visual clock.
    _fromMs = _ring.value * sample.durationMs;
    if (!_ticker.isActive || (sample.positionMs - _fromMs).abs() > _horizonMs) {
      _ring.value = sample.fraction;
      _fromMs = sample.positionMs.toDouble();
    }
    if (!_ticker.isActive) {
      _lastFrame = Duration.zero;
      _ticker.start();
    }
    _start = _lastFrame;
  }

  void _tick(Duration elapsed) {
    _lastFrame = elapsed;
    final sample = widget.progress.value!;
    // Media3 and the UI poll independently at 4 Hz. Coast through one
    // duplicate sample, easing small timing errors without reversing.
    final ageMs = (elapsed - _start).inMicroseconds / 1000;
    final correction = ((sample.positionMs - _fromMs) / _horizonMs).clamp(-.1, .1);
    final ms = _fromMs + ageMs.clamp(0, _horizonMs) * (1 + correction);
    _ring.value = (ms / sample.durationMs).clamp(0, 1);
    if (ageMs >= _horizonMs || _ring.value == 1) _ticker.stop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced) _snap();
  }

  final _states = WidgetStatesController();
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    widget.progress.addListener(_sample);
    _states.addListener(() {
      if (widget.onPressed == null) return;
      final pressed = _states.value.contains(WidgetState.pressed);
      if (pressed != _pressed) setState(() => _pressed = pressed);
    });
  }

  @override
  void didUpdateWidget(PlayButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.progress != oldWidget.progress) {
      oldWidget.progress.removeListener(_sample);
      widget.progress.addListener(_sample);
      _snap();
    } else if (!widget.playing || widget.onPressed == null) {
      _snap();
    }
    // Material clears the pressed state while rebuilding a disabled button.
    if (widget.onPressed == null) _pressed = false;
  }

  @override
  void dispose() {
    widget.progress.removeListener(_sample);
    _ticker.dispose();
    _ring.dispose();
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final strings = Strings.of(context);
    final reduced = MediaQuery.disableAnimationsOf(context);
    // Material expressive medium radii. One tween drives the ink shape and its parallel track.
    final radius = widget.playing ? 16.0 : 28.0;
    return AnimatedScale(
      scale: reduced || !_pressed ? 1 : .93,
      duration: reduced
          ? Duration.zero
          : _pressed
          ? Durations.short2
          : Durations.medium2,
      curve: _pressed ? Curves.easeOut : Curves.easeOutBack,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: radius),
        duration: reduced ? Duration.zero : Durations.medium2,
        curve: Curves.easeInOutCubicEmphasized,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: widget.playing ? 1 : 0),
          duration: reduced ? Duration.zero : Durations.medium2,
          curve: Easing.standard,
          builder: (_, value, _) => AnimatedIcon(
            icon: AnimatedIcons.play_pause,
            color: widget.onPressed == null ? null : colors.onPrimary,
            progress: AlwaysStoppedAnimation(value),
            size: 30,
          ),
        ),
        builder: (context, radius, icon) => SizedBox.square(
          dimension: 68,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: ValueListenableBuilder<Position?>(
                  valueListenable: widget.progress,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _Track(radius, _ring, colors.primary, colors.outline),
                    ),
                  ),
                  builder: (_, value, ring) => Semantics(
                    label: strings.progress,
                    value: '${(value.fraction * 100).round()}%',
                    child: ring,
                  ),
                ),
              ),
              IconButton.filled(
                statesController: _states,
                tooltip: widget.playing ? strings.pause : strings.play,
                onPressed: widget.onPressed,
                style: IconButton.styleFrom(
                  fixedSize: const Size.square(56),
                  padding: EdgeInsets.zero,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
                  animationDuration: Duration.zero,
                ),
                icon: icon!,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Track extends CustomPainter {
  _Track(this.radius, this.progress, this.active, this.inactive) : super(repaint: progress);
  final double radius;
  final ValueListenable<double> progress;
  final Color active;
  final Color inactive;

  static const stroke = 4.0;
  Size? _size;
  late PathMetric _metric;

  PathMetric _outline(Size size) {
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final r = radius + 4;
    final corners = rect.deflate(r);
    final path = Path()..moveTo(rect.center.dx, rect.top);
    var angle = -math.pi / 2;
    for (final center in [
      corners.topRight,
      corners.bottomRight,
      corners.bottomLeft,
      corners.topLeft,
    ]) {
      path.arcTo(Rect.fromCircle(center: center, radius: r), angle, math.pi / 2, false);
      angle += math.pi / 2;
    }
    path.close();
    return path.computeMetrics().first;
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Each shape tween creates a new painter. Progress alone reuses the contour.
    if (_size != size) {
      _metric = _outline(size);
      _size = size;
    }
    final metric = _metric;
    final value = progress.value;
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    if (value <= 0 || value >= 1) {
      canvas.drawPath(
        metric.extractPath(0, metric.length),
        pen..color = value <= 0 ? inactive : active,
      );
      return;
    }
    final end = metric.length * value;
    // Fade the last rounded dot while there is still room for both gaps.
    final gap = math.min(stroke + 3, end);
    final remaining = metric.length - end - 2 * gap;
    if (remaining > 0) {
      pen.color = inactive.withValues(alpha: (remaining / stroke).clamp(0, 1));
      canvas.drawPath(metric.extractPath(end + gap, metric.length - gap), pen);
    }
    pen.strokeWidth = math.min(stroke, end);
    canvas.drawPath(metric.extractPath(0, end), pen..color = active);
  }

  @override
  bool shouldRepaint(_Track old) =>
      radius != old.radius ||
      progress != old.progress ||
      active != old.active ||
      inactive != old.inactive;
}
