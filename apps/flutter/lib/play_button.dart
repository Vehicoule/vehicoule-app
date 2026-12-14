import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'strings.dart';

class PlayButton extends StatefulWidget {
  const PlayButton({
    super.key,
    required this.playing,
    required this.progress,
    required this.onPressed,
  });
  final bool playing;
  final ValueListenable<double> progress;
  final VoidCallback? onPressed;

  @override
  State<PlayButton> createState() => _PlayButtonState();
}

class _PlayButtonState extends State<PlayButton> {
  final _states = WidgetStatesController();
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _states.addListener(() {
      if (widget.onPressed == null) return;
      final pressed = _states.value.contains(WidgetState.pressed);
      if (pressed != _pressed) setState(() => _pressed = pressed);
    });
  }

  @override
  void didUpdateWidget(PlayButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Material clears the pressed state while rebuilding a disabled button.
    if (widget.onPressed == null) _pressed = false;
  }

  @override
  void dispose() {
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
                child: ValueListenableBuilder<double>(
                  valueListenable: widget.progress,
                  builder: (_, value, _) => Semantics(
                    label: strings.progress,
                    value: '${(value * 100).round()}%',
                    child: CustomPaint(
                      painter: _Track(radius, value, colors.primary, colors.outline),
                    ),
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
  const _Track(this.radius, this.value, this.active, this.inactive);
  final double radius;
  final double value;
  final Color active;
  final Color inactive;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 4.0;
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
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    if (value <= 0 || value >= 1) {
      canvas.drawPath(path, pen..color = value <= 0 ? inactive : active);
      return;
    }
    final metric = path.computeMetrics().first;
    final end = metric.length * value;
    const gap = stroke + 3;
    if (end + gap < metric.length - gap) {
      canvas.drawPath(metric.extractPath(end + gap, metric.length - gap), pen..color = inactive);
    }
    canvas.drawPath(metric.extractPath(0, end), pen..color = active);
  }

  @override
  bool shouldRepaint(_Track old) =>
      radius != old.radius ||
      value != old.value ||
      active != old.active ||
      inactive != old.inactive;
}
