import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerCancelEvent, computeHitSlop;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'button_press.dart';
import 'playback.g.dart';
import 'playback_clock.dart';
import 'strings.dart';

class PlaybackTimeline extends StatefulWidget {
  const PlaybackTimeline({
    super.key,
    required this.clock,
    required this.sample,
    required this.onSeek,
    this.seekEpoch = 0,
    required this.transfer,
    required this.labels,
    required this.origin,
  });

  // Refining the duration of a known load must not interrupt scrubbing.
  Object get _interaction => (
    clock,
    seekEpoch,
    sample?.loadId,
    sample?.loadId == null ? sample?.durationMs : null,
    onSeek != null && (sample?.durationMs ?? 0) > 0,
  );

  final PlaybackClock clock;
  final int seekEpoch;
  final Position? sample;
  final ValueChanged<PlaybackSeek>? onSeek;
  final double transfer;
  final double labels;
  final double origin;

  @override
  State<PlaybackTimeline> createState() => _PlaybackTimelineState();
}

class _PlaybackTimelineState extends State<PlaybackTimeline> {
  double? _preview;
  int? _pointer;
  late Offset _origin;
  Axis? _axis;

  int get duration => widget.sample?.durationMs ?? 0;
  bool get dragging => _preview != null;
  bool get _available => duration > 0 && widget.onSeek != null;

  @override
  void didUpdateWidget(PlaybackTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget._interaction != widget._interaction) {
      _preview = null;
      _pointer = null;
      _axis = null;
    }
  }

  void _setPreview(double? fraction) {
    if (!mounted || (fraction != null && (!_available || _axis == Axis.vertical))) return;
    setState(() => _preview = fraction);
  }

  void _finish(double fraction) {
    if (!mounted || !dragging || !_available) return;
    // Material also ends an interaction when an ancestor wins the drag.
    final target = (fraction * duration).round();
    final samePosition =
        target == widget.sample?.positionMs && target == widget.clock.positionMs.round();
    _setPreview(null);
    if (_pointer != null || samePosition) return;
    widget.onSeek?.call(PlaybackSeek(widget.clock, target));
  }

  String stamp(int ms) => '${ms ~/ 60000}:${((ms ~/ 1000) % 60).toString().padLeft(2, "0")}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final inactive = c.outline;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final style = theme.textTheme.bodyMedium!.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
    final wave = !reduced && _available && widget.sample!.advancing && !dragging;
    return Column(
      children: [
        Opacity(
          opacity: widget.transfer,
          child: Transform.translate(
            offset: Offset(widget.origin * (1 - widget.transfer), 0),
            child: Transform.scale(
              scaleX: widget.transfer.clamp(.001, 1.0),
              child: PressGuard(
                identity: widget._interaction,
                onDown: (event) {
                  if (!_available || _pointer != null) return;
                  _pointer = event.pointer;
                  _origin = event.position;
                },
                onMove: (event) {
                  if (_pointer != event.pointer || _axis != null) return;
                  // Both recognizers can cross slop in one event. The child
                  // Slider wins that tie even when the movement is vertical.
                  final delta = event.position - _origin;
                  final dx = delta.dx.abs();
                  final dy = delta.dy.abs();
                  if (math.max(dx, dy) <= computeHitSlop(event.kind, gestureSettings)) return;
                  _axis = dy > dx ? Axis.vertical : Axis.horizontal;
                  if (_axis == Axis.vertical && dragging) _setPreview(null);
                },
                onRelease: (event) {
                  if (_pointer != event.pointer) return;
                  _pointer = null;
                  _axis = null;
                  if (event is PointerCancelEvent && dragging) _setPreview(null);
                },
                child: TweenAnimationBuilder<double>(
                  duration: reduced ? Duration.zero : const Duration(milliseconds: 220),
                  tween: Tween(end: wave ? 1 : 0),
                  curve: Curves.easeInOut,
                  builder: (context, level, child) => TweenAnimationBuilder<double>(
                    duration: reduced
                        ? Duration.zero
                        : Duration(milliseconds: dragging ? 140 : 300),
                    curve: dragging ? Curves.easeOutCubic : Curves.easeOutBack,
                    tween: Tween(end: dragging ? 1 : 0),
                    builder: (context, amount, child) => SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        year2023: false,
                        trackShape: level == 0
                            ? const GappedSliderTrackShape()
                            : _ElapsedWave(level * widget.transfer),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        trackHeight: 4 + 6 * widget.transfer + amount * 10,
                        trackGap: 5,
                        thumbSize: WidgetStatePropertyAll(
                          Size(4 + 2 * amount, 10 + 20 * widget.transfer + 8 * amount),
                        ),
                        activeTrackColor: c.primary,
                        inactiveTrackColor: inactive,
                        disabledActiveTrackColor: c.primary,
                        disabledInactiveTrackColor: inactive,
                        disabledThumbColor: c.primary,
                        thumbColor: c.primary,
                        showValueIndicator: ShowValueIndicator.never,
                      ),
                      child: child!,
                    ),
                    child: child,
                  ),
                  child: SizedBox(
                    height: 48,
                    child: Semantics(
                      label: Strings.of(context).progress,
                      child: RepaintBoundary(
                        child: ListenableBuilder(
                          listenable: widget.clock,
                          builder: (_, _) => Slider(
                            value: (_preview ?? widget.clock.value).clamp(0.0, 1.0),
                            semanticFormatterCallback: (v) => stamp((duration * v).round()),
                            onChangeStart: _available ? _setPreview : null,
                            onChanged: _available ? _setPreview : null,
                            onChangeEnd: _available ? _finish : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Opacity(
          opacity: widget.labels,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                AnimatedScale(
                  alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
                  duration: reduced ? Duration.zero : const Duration(milliseconds: 160),
                  scale: dragging && MediaQuery.textScalerOf(context).scale(13) < 19 ? 1.28 : 1,
                  child: _preview != null
                      ? Text(
                          stamp((_preview! * duration).round()),
                          style: style.copyWith(fontWeight: FontWeight.w700, color: c.primary),
                        )
                      : ValueListenableBuilder<double>(
                          valueListenable: widget.clock,
                          builder: (_, _, _) =>
                              Text(stamp(widget.clock.positionMs.round()), style: style),
                        ),
                ),
                Text(stamp(duration), style: style.copyWith(color: c.onSurfaceVariant)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// Material retains the thumb, inactive track, stop marker and hit testing.
class _ElapsedWave extends GappedSliderTrackShape {
  const _ElapsedWave(this.level);
  final double level;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final rtl = textDirection == TextDirection.rtl;
    final start = rtl ? rect.right : rect.left;
    final width = rect.height * (1 - .34 * level);
    context.canvas
      ..save()
      ..clipRect(
        Rect.fromLTRB(
          rtl ? rect.left : thumbCenter.dx,
          rect.top,
          rtl ? thumbCenter.dx : rect.right,
          rect.bottom,
        ),
      );
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme.copyWith(trackHeight: width),
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
    );
    context.canvas.restore();
    final span = (thumbCenter.dx - start).abs() - sliderTheme.trackGap! - width;
    if (span <= 0) return;
    final phase = SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds / 1550000;
    final path = Path();
    final count = (span / 2).ceil();
    for (var i = 0; i <= count; i++) {
      final x = span * i / count;
      final edge = math.min(1.0, math.min(x, span - x) / 12);
      final y = 3.6 * level * edge * math.sin(2 * math.pi * (x / 36 - phase));
      final dx = start + (rtl ? -1 : 1) * (x + width / 2);
      if (i == 0) {
        path.moveTo(dx, rect.center.dy);
      } else {
        path.lineTo(dx, rect.center.dy + y);
      }
    }
    context.canvas.drawPath(
      path,
      Paint()
        ..color = sliderTheme.activeTrackColor!
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round,
    );
  }
}
