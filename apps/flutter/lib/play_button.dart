import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'button_press.dart';
import 'playback.g.dart';
import 'playback_clock.dart';
import 'strings.dart';

class PlayButton extends StatelessWidget {
  const PlayButton({
    super.key,
    required this.playing,
    required this.clock,
    this.identity,
    this.transfer = 0,
    this.diameter = 68,
    required this.progress,
    required this.onPressed,
  });

  final bool playing;
  final ValueListenable<double> clock;
  final Object? identity;
  final double diameter;
  final double transfer;
  final ValueListenable<Position?> progress;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = Strings.of(context);
    final gutter = 6 - transfer;
    final size = diameter - 2 * gutter;
    final morphDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Durations.medium2;

    return PressSpring(
      weights: [onPressed != null ? 1 : 0],
      identities: [(identity, playing)],
      builder: (_, press, _, child) => Transform.scale(
        scale: (1 - 0.07 * press).clamp(0.86, 1.07),
        transformHitTests: false,
        child: child,
      ),
      childBuilder: (_, scope) => TweenAnimationBuilder<double>(
        tween: Tween(end: playing ? 16.0 : 28.0),
        duration: morphDuration,
        curve: Curves.easeInOutCubicEmphasized,
        builder: (_, radius, _) {
          final buttonRadius = radius * size / 56;
          final outerRadius = buttonRadius + gutter;
          return SizedBox.square(
            dimension: diameter,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(outerRadius),
                  ),
                ),
                if (transfer < 1)
                  ValueListenableBuilder<Position?>(
                    valueListenable: progress,
                    child: Opacity(
                      opacity: 1 - transfer,
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _Track(outerRadius, clock, colors.primary, colors.outline),
                        ),
                      ),
                    ),
                    builder: (_, value, ring) => Semantics(
                      label: strings.progress,
                      value: '${(value.fraction * 100).round()}%',
                      child: ring,
                    ),
                  ),
                Center(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: playing ? 1 : 0),
                    duration: morphDuration,
                    curve: Easing.standard,
                    builder: (_, morph, _) => scope.button(
                      0,
                      tooltip: playing ? strings.pause : strings.play,
                      onPressed: onPressed,
                      size: Size.square(size),
                      radius: BorderRadius.circular(buttonRadius),
                      icon: AnimatedIcon(
                        icon: AnimatedIcons.play_pause,
                        color: onPressed == null ? null : colors.onPrimary,
                        progress: AlwaysStoppedAnimation(morph),
                        size: 30 + (size - 56) * .29,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Track extends CustomPainter {
  _Track(this.outerRadius, this.progress, this.active, this.inactive) : super(repaint: progress);

  final double outerRadius;
  final ValueListenable<double> progress;
  final Color active;
  final Color inactive;

  static const _stroke = 4.0;
  Size? _size;
  late PathMetric _metric;

  PathMetric _outline(Size size) {
    final rect = (Offset.zero & size).deflate(_stroke / 2);
    final r = outerRadius - _stroke / 2;
    final c = rect.deflate(r);
    final path = Path()..moveTo(rect.center.dx, rect.top);
    var angle = -math.pi / 2;
    for (final center in [c.topRight, c.bottomRight, c.bottomLeft, c.topLeft]) {
      path.arcTo(Rect.fromCircle(center: center, radius: r), angle, math.pi / 2, false);
      angle += math.pi / 2;
    }
    return (path..close()).computeMetrics().first;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (_size != size) {
      _metric = _outline(size);
      _size = size;
    }
    final length = _metric.length;
    final value = progress.value;
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round;
    if (value <= 0 || value >= 1) {
      canvas.drawPath(_metric.extractPath(0, length), pen..color = value <= 0 ? inactive : active);
      return;
    }
    final end = length * value;
    final gap = math.min(_stroke + 3, end);
    final remaining = length - end - 2 * gap;
    if (remaining > 0) {
      pen.color = inactive.withValues(alpha: (remaining / _stroke).clamp(0, 1));
      canvas.drawPath(_metric.extractPath(end + gap, length - gap), pen);
    }
    pen
      ..strokeWidth = math.min(_stroke, end)
      ..color = active;
    canvas.drawPath(_metric.extractPath(0, end), pen);
  }

  @override
  bool shouldRepaint(_Track old) =>
      outerRadius != old.outerRadius ||
      progress != old.progress ||
      active != old.active ||
      inactive != old.inactive;
}
