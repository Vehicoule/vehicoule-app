import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show PointerCancelEvent, computeHitSlop;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'playback.g.dart';
import 'playback_clock.dart';
import 'strings.dart';
import 'ui/press.dart';

class PlaybackTimeline extends StatefulWidget {
  const PlaybackTimeline({
    super.key,
    required this.clock,
    required this.sample,
    this.progress,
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
  // The sheet keeps this widget stable when only the host position changes.
  final ValueListenable<Position?>? progress;
  final ValueChanged<PlaybackSeek>? onSeek;
  final double transfer;
  final double labels;
  final double origin;

  @override
  State<PlaybackTimeline> createState() => _PlaybackTimelineState();
}

class _PlaybackTimelineState extends State<PlaybackTimeline> {
  final _preview = ValueNotifier<double?>(null);
  final _pointers = <int>{};
  final _focus = FocusNode();
  late final _elapsed = ValueNotifier<int>(widget.clock.positionMs ~/ 1000);
  // Keep the label subtree stable across the host's 4 Hz sample rebuilds.
  late final _elapsedLabel = ValueListenableBuilder<int>(
    valueListenable: _elapsed,
    builder: (_, seconds, _) => Text(stamp(seconds * 1000)),
  );
  late Listenable _sliderChanges = Listenable.merge([_preview, widget.progress]);
  final _wavePath = Path();
  final _fill = Paint();
  final _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  RenderBox? _track;
  bool _cancelled = false;
  late Offset _origin;
  Axis? _axis;
  double _wavePhase = 0;
  int? _lastWaveFrameUs;

  int get duration => widget.sample?.durationMs ?? 0;
  bool get dragging => _preview.value != null;
  bool get _available => duration > 0 && widget.onSeek != null;

  @override
  void initState() {
    super.initState();
    widget.clock.addListener(_onClock);
  }

  @override
  void didUpdateWidget(PlaybackTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      _sliderChanges = Listenable.merge([_preview, widget.progress]);
    }
    if (oldWidget.clock != widget.clock) {
      oldWidget.clock.removeListener(_onClock);
      widget.clock.addListener(_onClock);
    }
    if (oldWidget._interaction != widget._interaction) {
      _track = null;
      _pointers.clear();
      _cancelled = true;
      _axis = null;
      _preview.value = null;
      if (_available && _focus.hasFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _available) _focus.requestFocus();
        });
      }
    }
    _elapsed.value = widget.clock.positionMs ~/ 1000;
  }

  @override
  void dispose() {
    widget.clock.removeListener(_onClock);
    _track = null;
    _focus.dispose();
    _elapsed.dispose();
    _preview.dispose();
    super.dispose();
  }

  void _onClock() {
    if (dragging) return;
    // A paused seek can roll back without a new host sample. Resync the
    // keyboard and accessibility value when there is no interpolation.
    if (widget.sample?.advancing != true) setState(() {});
    _elapsed.value = widget.clock.positionMs ~/ 1000;
    // Material supplies the owning render box to the track shape at paint time.
    // Invalidate only its repaint boundary on interpolated frames.
    if (_track case final box? when box.attached) box.markNeedsPaint();
  }

  void _begin(double fraction) {
    // Keyboard and accessibility actions have no pointer sequence.
    if (_pointers.isEmpty) _cancelled = false;
    _setPreview(fraction);
  }

  void _setPreview(double? fraction) {
    if (!mounted || (fraction != null && (!_available || _cancelled))) return;
    final wasDragging = dragging;
    _preview.value = fraction;
    if (wasDragging != dragging) {
      _elapsed.value = widget.clock.positionMs ~/ 1000;
      setState(() {});
    }
  }

  void _cancel() {
    _cancelled = true;
    _setPreview(null);
  }

  void _finish(double fraction) {
    if (!mounted || _cancelled || !dragging || !_available) return;
    // Material also ends an interaction when an ancestor wins the drag.
    final target = (fraction * duration).round();
    final samePosition =
        target == (widget.progress?.value ?? widget.sample)?.positionMs &&
        target == widget.clock.positionMs.round();
    _setPreview(null);
    if (_pointers.isNotEmpty || samePosition) return;
    widget.onSeek?.call(PlaybackSeek(widget.clock, target));
  }

  double _advancePhase(bool active) {
    if (!active) {
      _lastWaveFrameUs = null;
      return _wavePhase;
    }
    final nowUs = SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds;
    final prev = _lastWaveFrameUs;
    _lastWaveFrameUs = nowUs;
    if (prev != null && nowUs > prev) {
      final dtUs = math.min(nowUs - prev, 50000);
      _wavePhase = (_wavePhase + dtUs / 1550000) % 1.0;
    }
    return _wavePhase;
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
    final activeColor = c.primary.withValues(alpha: widget.transfer);
    final inactiveColor = inactive.withValues(alpha: widget.transfer);
    final labelAlpha = widget.labels.clamp(0.0, 1.0);
    final elapsedStyle = style.copyWith(
      color: (style.color ?? c.onSurface).withValues(alpha: labelAlpha),
    );
    return Column(
      children: [
        Transform.translate(
          offset: Offset(widget.origin * (1 - widget.transfer), 0),
          child: Transform.scale(
            scaleX: widget.transfer.clamp(.001, 1.0),
            child: PressGuard(
              identity: widget._interaction,
              onDown: (event) {
                if (!_available) return;
                _pointers.add(event.pointer);
                if (_pointers.length > 1) return _cancel();
                _cancelled = false;
                _axis = null;
                _origin = event.position;
              },
              onMove: (event) {
                if (_cancelled || !_pointers.contains(event.pointer) || _axis != null) return;
                // Both recognizers can cross slop in one event. The child
                // Slider wins that tie even when the movement is vertical.
                final delta = event.position - _origin;
                final dx = delta.dx.abs();
                final dy = delta.dy.abs();
                if (math.max(dx, dy) <= computeHitSlop(event.kind, gestureSettings)) return;
                _axis = dy > dx ? Axis.vertical : Axis.horizontal;
                if (_axis == Axis.vertical) _cancel();
              },
              onRelease: (event) {
                if (!_pointers.remove(event.pointer)) return;
                if (event is PointerCancelEvent) _cancel();
              },
              child: TweenAnimationBuilder<double>(
                duration: reduced ? Duration.zero : const Duration(milliseconds: 220),
                tween: Tween(end: wave ? 1 : 0),
                curve: Curves.easeInOut,
                builder: (context, level, _) => TweenAnimationBuilder<double>(
                  duration: reduced ? Duration.zero : Duration(milliseconds: dragging ? 140 : 300),
                  curve: dragging ? Curves.easeOutCubic : Curves.easeOutBack,
                  tween: Tween(end: dragging ? 1 : 0),
                  builder: (context, amount, _) {
                    // Active bar stays 5.8 dp whether playing (wavy) or paused (flat) against
                    // a slimmer 4.0 dp inactive bar; both swell tactually while scrubbing
                    // (10.0 dp active, 8.2 dp inactive) and spring back on release.
                    final activeHeight = math.max(2.0, 4.0 + 1.8 * widget.transfer + 4.2 * amount);
                    final inactiveHeight = math.min(
                      activeHeight,
                      math.max(2.0, 4.0 + 4.2 * amount),
                    );
                    final thumbSize = Size(
                      math.max(2.0, 4.0 + widget.transfer + 1.5 * amount),
                      math.max(8.0, 10.0 + 19.0 * widget.transfer + 6.0 * amount),
                    );
                    return SizedBox(
                      height: 48,
                      child: RepaintBoundary(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            year2023: false,
                            trackShape: _PlaybackTrackShape(
                              level: level * widget.transfer,
                              timeline: this,
                              wave: wave,
                              thumbSize: thumbSize,
                              inactiveHeight: inactiveHeight,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            trackHeight: activeHeight,
                            trackGap: 6,
                            thumbShape: SliderComponentShape.noThumb,
                            thumbSize: WidgetStatePropertyAll(thumbSize),
                            activeTrackColor: activeColor,
                            inactiveTrackColor: inactiveColor,
                            disabledActiveTrackColor: activeColor,
                            disabledInactiveTrackColor: inactiveColor,
                            disabledThumbColor: activeColor,
                            thumbColor: activeColor,
                            showValueIndicator: ShowValueIndicator.never,
                          ),
                          child: ListenableBuilder(
                            listenable: _sliderChanges,
                            builder: (context, _) => Slider(
                              key: ValueKey(widget._interaction),
                              focusNode: _focus,
                              label: Strings.of(context).progress,
                              value: (_preview.value ?? widget.clock.value).clamp(0.0, 1.0),
                              semanticFormatterCallback: (v) => stamp((duration * v).round()),
                              onChangeStart: _available ? _begin : null,
                              onChanged: _available ? _setPreview : null,
                              onChangeEnd: _available ? _finish : null,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: RepaintBoundary(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                AnimatedScale(
                  alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
                  duration: reduced ? Duration.zero : const Duration(milliseconds: 160),
                  scale: dragging && MediaQuery.textScalerOf(context).scale(13) < 19 ? 1.28 : 1,
                  child: dragging
                      ? ValueListenableBuilder<double?>(
                          valueListenable: _preview,
                          builder: (_, preview, _) => Text(
                            stamp(((preview ?? widget.clock.value) * duration).round()),
                            style: style.copyWith(
                              fontWeight: FontWeight.w700,
                              color: c.primary.withValues(alpha: labelAlpha),
                            ),
                          ),
                        )
                      : DefaultTextStyle.merge(style: elapsedStyle, child: _elapsedLabel),
                ),
                Text(
                  stamp(duration),
                  style: style.copyWith(color: c.onSurfaceVariant.withValues(alpha: labelAlpha)),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// Material retains the inactive track, stop marker, gestures, focus and semantics.
class _PlaybackTrackShape extends GappedSliderTrackShape {
  _PlaybackTrackShape({
    required this.level,
    required this.timeline,
    required this.wave,
    required this.thumbSize,
    required this.inactiveHeight,
  });

  final double level;
  final _PlaybackTimelineState timeline;
  final bool wave;
  final Size thumbSize;
  late final _thumb = RRect.fromRectAndRadius(
    Rect.fromCenter(center: Offset.zero, width: thumbSize.width, height: thumbSize.height),
    Radius.circular(thumbSize.shortestSide / 2),
  );
  final double inactiveHeight;

  static const _wavelength = 32.0;
  static const _amplitude = 3.0;
  static const _step = 8.0;
  static const _k = 2 * math.pi / _wavelength;

  @override
  bool operator ==(Object other) =>
      other is _PlaybackTrackShape &&
      other.level == level &&
      other.timeline == timeline &&
      other.wave == wave &&
      other.thumbSize == thumbSize &&
      other.inactiveHeight == inactiveHeight;

  @override
  int get hashCode => Object.hash(level, timeline, wave, thumbSize, inactiveHeight);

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
    final dir = rtl ? -1.0 : 1.0;
    final start = rtl ? rect.right : rect.left;
    final width = rect.height;
    timeline._track = parentBox;
    final phase = timeline._advancePhase(wave);
    final fraction = timeline._preview.value ?? timeline.widget.clock.value;
    final inset = math.min(width, rect.width) / 2;
    final distance = (fraction * rect.width).clamp(inset, rect.width - inset);
    thumbCenter = Offset(start + dir * distance, rect.center.dy);

    context.canvas
      ..save()
      ..clipRect(
        Rect.fromLTRB(
          rtl ? offset.dx : thumbCenter.dx,
          offset.dy,
          rtl ? thumbCenter.dx : offset.dx + parentBox.size.width,
          offset.dy + parentBox.size.height,
        ),
      );
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme.copyWith(trackHeight: inactiveHeight),
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
    );
    context.canvas.restore();

    final activeColor = sliderTheme.activeTrackColor!;
    final fill = timeline._fill..color = activeColor;
    context.canvas
      ..save()
      ..translate(thumbCenter.dx, thumbCenter.dy)
      ..drawRRect(_thumb, fill)
      ..restore();
    final available = distance - sliderTheme.trackGap!;
    if (available <= 0) return;
    final span = available - width;
    if (span <= 0) {
      final r = math.min(width, available) / 2;
      context.canvas.drawCircle(Offset(start + dir * r, rect.center.dy), r, fill);
      return;
    }

    final paint = timeline._stroke
      ..color = activeColor
      ..strokeWidth = width;

    final cy = rect.center.dy;
    final base = start + dir * (width / 2);

    if (level <= 0) {
      context.canvas.drawLine(Offset(base, cy), Offset(base + dir * span, cy), paint);
      return;
    }

    // Hermite-to-Bezier wave sampled per quarter-wavelength: smooth C1 curve
    // with ~6x fewer segments than per-2px polyline sampling.
    final phi = 2 * math.pi * phase;
    final amp = _amplitude * level;
    final taper = math.min(12.0, span / 2);

    (double y, double dy) eval(double x) {
      double edge = 1.0, dEdge = 0.0;
      if (taper > 0) {
        if (x < taper) {
          edge = x / taper;
          dEdge = 1 / taper;
        } else if (span - x < taper) {
          edge = (span - x) / taper;
          dEdge = -1 / taper;
        }
      }
      final theta = _k * x - phi;
      final s = math.sin(theta);
      final c = math.cos(theta);
      return (amp * edge * s, amp * (dEdge * s + edge * _k * c));
    }

    final count = math.max(1, (span / _step).ceil());
    final h = span / count;
    final path = timeline._wavePath..reset();

    var x0 = 0.0;
    var (y0, m0) = eval(0.0);
    path.moveTo(base, cy + y0);
    for (var i = 1; i <= count; i++) {
      final x1 = h * i;
      final (y1, m1) = eval(x1);
      final third = h / 3;
      path.cubicTo(
        base + dir * (x0 + third),
        cy + y0 + m0 * third,
        base + dir * (x1 - third),
        cy + y1 - m1 * third,
        base + dir * x1,
        cy + y1,
      );
      x0 = x1;
      y0 = y1;
      m0 = m1;
    }
    context.canvas.drawPath(path, paint);
  }
}
