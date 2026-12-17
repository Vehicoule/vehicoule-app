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
                  decoration: ShapeDecoration(
                    color: theme.scaffoldBackgroundColor,
                    shape: g2Border(BorderRadius.circular(outerRadius)),
                  ),
                ),
                if (transfer < 1)
                  ValueListenableBuilder<Position?>(
                    valueListenable: progress,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        key: const ValueKey('play-progress-ring'),
                        painter: _Track(
                          outerRadius,
                          (1 - transfer).clamp(0.0, 1.0),
                          clock,
                          colors.primary,
                          colors.outline,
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
  _Track(this.outerRadius, this.opacity, this.progress, this.active, this.inactive)
    : super(repaint: progress);

  final double outerRadius;
  final double opacity;
  final ValueListenable<double> progress;
  final Color active;
  final Color inactive;

  static const _stroke = 4.0;
  static final _cache = <(Size, double), PathMetric>{};

  static PathMetric _metricFor(Size size, double outerRadius) {
    final key = (size, outerRadius);
    final cached = _cache[key];
    if (cached != null) return cached;
    final metric = _buildOutline(size, outerRadius);
    if (_cache.length >= 16) _cache.remove(_cache.keys.first);
    _cache[key] = metric;
    return metric;
  }

  /// Builds a clockwise G2 superellipse centerline contour starting at 12 o'clock.
  static PathMetric _buildOutline(Size size, double outerRadius) {
    final rect = (Offset.zero & size).deflate(_stroke / 2);
    final r = (outerRadius - _stroke / 2).clamp(0.0, math.min(rect.width, rect.height) / 2);
    final raw = g2Border(BorderRadius.circular(r)).getOuterPath(rect).computeMetrics().first;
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

    if (bestS < 1e-4 || (len - bestS) < 1e-4) return raw;
    final rotated = raw.extractPath(bestS, len)
      ..extendWithPath(raw.extractPath(0, bestS), Offset.zero);
    return rotated.computeMetrics().first;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0) return;
    final metric = _metricFor(size, outerRadius);
    final length = metric.length;
    final value = progress.value;
    final activeColor = active.withValues(alpha: active.a * opacity);
    final inactiveColor = inactive.withValues(alpha: inactive.a * opacity);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round;
    if (value <= 0 || value >= 1) {
      canvas.drawPath(
        metric.extractPath(0, length),
        pen..color = value <= 0 ? inactiveColor : activeColor,
      );
      return;
    }
    final end = length * value;
    final gap = math.min(_stroke + 3, end);
    final remaining = length - end - 2 * gap;
    if (remaining > 0) {
      pen.color = inactiveColor.withValues(
        alpha: inactiveColor.a * (remaining / _stroke).clamp(0.0, 1.0),
      );
      canvas.drawPath(metric.extractPath(end + gap, length - gap), pen);
    }
    pen
      ..strokeWidth = math.min(_stroke, end)
      ..color = activeColor;
    canvas.drawPath(metric.extractPath(0, end), pen);
  }

  @override
  bool shouldRepaint(_Track old) =>
      outerRadius != old.outerRadius ||
      opacity != old.opacity ||
      progress != old.progress ||
      active != old.active ||
      inactive != old.inactive;
}
