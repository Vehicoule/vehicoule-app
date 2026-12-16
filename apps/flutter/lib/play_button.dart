import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'button_press.dart';
import 'playback.g.dart';
import 'playback_clock.dart';
import 'strings.dart';

class PlayButton extends StatefulWidget {
  const PlayButton({
    super.key,
    required this.playing,
    required this.clock,
    this.transfer = 0,
    this.diameter = 68,
    required this.progress,
    required this.onPressed,
  });
  final bool playing;
  final ValueListenable<double> clock;
  final double diameter;
  final double transfer;
  final ValueListenable<Position?> progress;
  final VoidCallback? onPressed;

  @override
  State<PlayButton> createState() => _PlayButtonState();
}

class _PlayButtonState extends State<PlayButton>
    with SingleTickerProviderStateMixin, ButtonPressSpring {
  static const _pressShrink = 0.07;
  final ButtonPress _press = ButtonPress();

  @override
  Iterable<ButtonPress> get buttonPresses => [_press];

  @override
  double get pressTarget => widget.onPressed != null && _press.pressed ? 1.0 : 0.0;

  @override
  void didUpdateWidget(PlayButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onPressed == null) _press.release();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = Strings.of(context);
    // Material expressive medium radii. One tween drives the ink shape and its parallel track.
    final gutter = 6 - widget.transfer;
    final size = widget.diameter - 2 * gutter;
    final targetRadius = widget.playing ? 16.0 : 28.0;
    final iconSize = 30 + (size - 56) * .29;
    final morphDuration = reducedMotion ? Duration.zero : Durations.medium2;
    return AnimatedBuilder(
      animation: pressAnimation,
      builder: (_, child) => Transform.scale(
        scale: (1.0 - _pressShrink * pressValue).clamp(0.86, 1.07),
        transformHitTests: false,
        child: child,
      ),
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: targetRadius),
        duration: morphDuration,
        curve: Curves.easeInOutCubicEmphasized,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: widget.playing ? 1 : 0),
          duration: morphDuration,
          curve: Easing.standard,
          builder: (_, value, _) => AnimatedIcon(
            icon: AnimatedIcons.play_pause,
            color: widget.onPressed == null ? null : colors.onPrimary,
            progress: AlwaysStoppedAnimation(value),
            size: iconSize,
          ),
        ),
        builder: (_, radius, icon) {
          final buttonRadius = radius * size / 56;
          return SizedBox.square(
            dimension: widget.diameter,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.scaffoldBackgroundColor,
                      borderRadius: BorderRadius.circular(buttonRadius + gutter),
                    ),
                  ),
                ),
                if (widget.transfer < 1)
                  Positioned.fill(
                    child: ValueListenableBuilder<Position?>(
                      valueListenable: widget.progress,
                      child: Opacity(
                        opacity: 1 - widget.transfer,
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _Track(
                              buttonRadius,
                              widget.clock,
                              colors.primary,
                              colors.outline,
                            ),
                          ),
                        ),
                      ),
                      builder: (_, value, ring) => Semantics(
                        label: strings.progress,
                        value: '${(value.fraction * 100).round()}%',
                        child: ring,
                      ),
                    ),
                  ),
                buildPressListener(
                  press: _press,
                  enabled: widget.onPressed != null,
                  child: IconButton.filled(
                    statesController: _press.states,
                    tooltip: widget.playing ? strings.pause : strings.play,
                    onPressed: widget.onPressed,
                    style: IconButton.styleFrom(
                      fixedSize: Size.square(size),
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(buttonRadius),
                      ),
                      animationDuration: Duration.zero,
                    ),
                    icon: icon!,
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
    final length = metric.length;
    final value = progress.value;
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    if (value <= 0 || value >= 1) {
      canvas.drawPath(metric.extractPath(0, length), pen..color = value <= 0 ? inactive : active);
      return;
    }
    final end = length * value;
    // Fade the last rounded dot while there is still room for both gaps.
    final gap = math.min(stroke + 3, end);
    final remaining = length - end - 2 * gap;
    if (remaining > 0) {
      pen.color = inactive.withValues(alpha: (remaining / stroke).clamp(0, 1));
      canvas.drawPath(metric.extractPath(end + gap, length - gap), pen);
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
