import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart'
    show DeviceGestureSettings, PointerCancelEvent, computeHitSlop;
import 'package:flutter/rendering.dart'
    show BoxHitTestResult, LayerHandle, PipelineOwner, RenderProxyBox, TransformLayer;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'playback.g.dart';
import 'playback_clock.dart';
import 'player/sheet_layout.dart';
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
    this.motion,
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
  // Optional per-frame motion values. When provided, the slide/scale transform
  // and label opacity are driven from this listenable without rebuilding the
  // PlaybackTimeline, SliderTheme, Slider, or label subtree on each frame.
  // The transfer/labels/origin doubles remain as the initial values and as a
  // backwards-compatible fallback for callers that do not supply motion.
  final ValueListenable<({double transfer, double labels, double origin})>? motion;

  @override
  State<PlaybackTimeline> createState() => _PlaybackTimelineState();
}

class _PlaybackTimelineState extends State<PlaybackTimeline> with TickerProviderStateMixin {
  static const _restThumbSize = Size(4.0, 22.0);
  static const _dragThumbSize = Size(6.5, 35.0);

  final _preview = ValueNotifier<double?>(null);
  final _sliderTick = ValueNotifier<int>(0);
  final _pointers = <int>{};
  final _focus = FocusNode();
  late final _elapsed = ValueNotifier<int>(_displayedSeconds());
  // Keep the label subtree stable across the host's 4 Hz sample rebuilds and
  // intra-second scrub movements.
  late final _elapsedLabel = ValueListenableBuilder<int>(
    valueListenable: _elapsed,
    builder: (_, seconds, _) => Text(stamp(seconds * 1000)),
  );
  late final _waveAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(_markTrackNeedsPaint);
  late final _swellAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
  )..addListener(_markTrackNeedsPaint);
  late final _trackShape = _PlaybackTrackShape(this);

  // Drives label opacity via FadeTransition's RenderAnimatedOpacity directly,
  // avoiding label subtree rebuilds on each open_close frame.
  final _labelOpacity = FrameOpacity(1.0);

  final _wavePath = Path();
  final _fill = Paint();
  final _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  RenderBox? _track;
  bool _cancelled = false;
  bool _initialized = false;
  bool _reduced = false;
  double _waveFrom = 0;
  double _waveTo = 0;
  double _swellFrom = 0;
  double _swellTo = 0;
  Curve _swellCurve = Curves.easeOutCubic;
  DeviceGestureSettings? _gestureSettings;
  late Offset _origin;
  Axis? _axis;
  double _wavePhase = 0;
  int? _lastWaveFrameUs;

  Object? _sliderCacheKey;
  Widget? _cachedSlider;
  Object? _labelsCacheKey;
  Widget? _cachedLabels;
  Object? _sliderKeyInteraction;
  ValueKey<Object>? _sliderKeyCache;

  ValueKey<Object> get _sliderKey {
    final interaction = widget._interaction;
    if (_sliderKeyInteraction != interaction || _sliderKeyCache == null) {
      _sliderKeyInteraction = interaction;
      _sliderKeyCache = ValueKey(interaction);
    }
    return _sliderKeyCache!;
  }

  double get _currentTransfer {
    final motion = widget.motion;
    return motion != null ? motion.value.transfer : widget.transfer;
  }

  void _syncLabelOpacity() {
    final motion = widget.motion;
    _labelOpacity.value = motion != null
        ? motion.value.labels.clamp(0.0, 1.0)
        : widget.labels.clamp(0.0, 1.0);
  }

  void _onMotion() {
    _syncLabelOpacity();
    _markTrackNeedsPaint();
  }

  int get duration => widget.sample?.durationMs ?? 0;
  bool get dragging => _preview.value != null;
  bool get _available => duration > 0 && widget.onSeek != null;
  bool get _wave => !_reduced && _available && widget.sample!.advancing && !dragging;

  double get _level => _waveAnim.isAnimating
      ? lerpDouble(_waveFrom, _waveTo, Curves.easeInOut.transform(_waveAnim.value))!
      : _waveTo;

  double get _amount => _swellAnim.isAnimating
      ? lerpDouble(_swellFrom, _swellTo, _swellCurve.transform(_swellAnim.value))!
      : _swellTo;

  int _displayedSeconds() {
    final preview = _preview.value;
    if (preview != null) return (preview * duration).round() ~/ 1000;
    return widget.clock.positionMs ~/ 1000;
  }

  void _markTrackNeedsPaint() {
    if (_track case final box? when box.attached) box.markNeedsPaint();
  }

  void _syncAnimations() {
    if (!_initialized) return;
    final targetWave = _wave ? 1.0 : 0.0;
    if (targetWave != _waveTo || (_reduced && _waveAnim.isAnimating)) {
      if (_reduced) {
        _waveAnim.stop();
        _waveFrom = _waveTo = targetWave;
        _markTrackNeedsPaint();
      } else {
        _waveFrom = _level;
        _waveTo = targetWave;
        _waveAnim.forward(from: 0);
      }
    }
    final targetSwell = dragging ? 1.0 : 0.0;
    if (targetSwell != _swellTo || (_reduced && _swellAnim.isAnimating)) {
      if (_reduced) {
        _swellAnim.stop();
        _swellFrom = _swellTo = targetSwell;
        _markTrackNeedsPaint();
      } else {
        _swellFrom = _amount;
        _swellTo = targetSwell;
        _swellCurve = dragging ? Curves.easeOutCubic : Curves.easeOutBack;
        _swellAnim.duration = Duration(milliseconds: dragging ? 140 : 300);
        _swellAnim.forward(from: 0);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    widget.clock.addListener(_onClock);
    widget.progress?.addListener(_onProgress);
    widget.motion?.addListener(_onMotion);
    _syncLabelOpacity();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (!_initialized) {
      _initialized = true;
      _waveFrom = _waveTo = _wave ? 1.0 : 0.0;
      _swellFrom = _swellTo = dragging ? 1.0 : 0.0;
    } else {
      _syncAnimations();
    }
  }

  @override
  void didUpdateWidget(PlaybackTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress?.removeListener(_onProgress);
      widget.progress?.addListener(_onProgress);
    }
    if (oldWidget.clock != widget.clock) {
      oldWidget.clock.removeListener(_onClock);
      widget.clock.addListener(_onClock);
    }
    if (oldWidget.motion != widget.motion) {
      oldWidget.motion?.removeListener(_onMotion);
      widget.motion?.addListener(_onMotion);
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
    _elapsed.value = _displayedSeconds();
    _syncAnimations();
    _syncLabelOpacity();
    if (oldWidget.transfer != widget.transfer ||
        oldWidget.sample?.advancing != widget.sample?.advancing) {
      _markTrackNeedsPaint();
    }
  }

  @override
  void dispose() {
    widget.clock.removeListener(_onClock);
    widget.progress?.removeListener(_onProgress);
    widget.motion?.removeListener(_onMotion);
    _waveAnim
      ..removeListener(_markTrackNeedsPaint)
      ..dispose();
    _swellAnim
      ..removeListener(_markTrackNeedsPaint)
      ..dispose();
    _track = null;
    _focus.dispose();
    _elapsed.dispose();
    _sliderTick.dispose();
    _preview.dispose();
    super.dispose();
  }

  void _onProgress() {
    if (!dragging) _sliderTick.value++;
  }

  void _onClock() {
    if (dragging) return;
    // A paused seek can roll back without a new host sample. Resync the
    // keyboard and accessibility value when there is no interpolation.
    if (widget.sample?.advancing != true) _sliderTick.value++;
    _elapsed.value = widget.clock.positionMs ~/ 1000;
    // Material supplies the owning render box to the track shape at paint time.
    // Invalidate only its repaint boundary on interpolated frames.
    _markTrackNeedsPaint();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!_available) return;
    _pointers.add(event.pointer);
    if (_pointers.length > 1) return _cancel();
    _cancelled = false;
    _axis = null;
    _origin = event.position;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_cancelled || !_pointers.contains(event.pointer) || _axis != null) return;
    // Both recognizers can cross slop in one event. The child
    // Slider wins that tie even when the movement is vertical.
    final delta = event.position - _origin;
    final dx = delta.dx.abs();
    final dy = delta.dy.abs();
    if (math.max(dx, dy) <= computeHitSlop(event.kind, _gestureSettings)) return;
    _axis = dy > dx ? Axis.vertical : Axis.horizontal;
    if (_axis == Axis.vertical) _cancel();
  }

  void _onPointerRelease(PointerEvent event) {
    if (!_pointers.remove(event.pointer)) return;
    if (event is PointerCancelEvent) _cancel();
  }

  void _begin(double fraction) {
    // Keyboard and accessibility actions have no pointer sequence.
    if (_pointers.isEmpty) _cancelled = false;
    _setPreview(fraction);
  }

  void _setPreview(double? fraction) {
    if (!mounted || (fraction != null && (!_available || _cancelled))) return;
    final wasDragging = dragging;
    final changed = _preview.value != fraction;
    _preview.value = fraction;
    if (changed) _sliderTick.value++;
    _elapsed.value = _displayedSeconds();
    if (wasDragging != dragging) {
      _syncAnimations();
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

  String _formatSemantic(double v) => stamp((duration * v).round());

  String stamp(int ms) => '${ms ~/ 60000}:${((ms ~/ 1000) % 60).toString().padLeft(2, "0")}';

  Widget _buildSlider({
    required ColorScheme c,
    required Color inactive,
    required SliderThemeData baseSliderTheme,
    required String progressLabel,
  }) {
    final key = (
      widget._interaction,
      dragging,
      _available,
      widget.progress == null ? widget.sample : null,
      c.primary,
      inactive,
      baseSliderTheme,
      progressLabel,
    );
    if (_sliderCacheKey == key && _cachedSlider != null) return _cachedSlider!;
    _sliderCacheKey = key;
    final trackHeight = dragging ? 10.0 : 5.8;
    final thumbSize = dragging ? _dragThumbSize : _restThumbSize;
    return _cachedSlider = PressGuard(
      identity: widget._interaction,
      onDown: _onPointerDown,
      onMove: _onPointerMove,
      onRelease: _onPointerRelease,
      child: SizedBox(
        height: 48,
        child: RepaintBoundary(
          child: SliderTheme(
            data: baseSliderTheme.copyWith(
              year2023: false,
              trackShape: _trackShape,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              trackHeight: trackHeight,
              trackGap: 4,
              thumbShape: SliderComponentShape.noThumb,
              thumbSize: WidgetStatePropertyAll(thumbSize),
              activeTrackColor: c.primary,
              inactiveTrackColor: inactive,
              disabledActiveTrackColor: c.primary,
              disabledInactiveTrackColor: inactive,
              disabledThumbColor: c.primary,
              thumbColor: c.primary,
              showValueIndicator: ShowValueIndicator.never,
            ),
            child: ValueListenableBuilder<int>(
              valueListenable: _sliderTick,
              builder: (context, _, _) => Slider(
                key: _sliderKey,
                focusNode: _focus,
                label: progressLabel,
                value: (_preview.value ?? widget.clock.value).clamp(0.0, 1.0),
                semanticFormatterCallback: _formatSemantic,
                onChangeStart: _available ? _begin : null,
                onChanged: _available ? _setPreview : null,
                onChangeEnd: _available ? _finish : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLabels({
    required ColorScheme c,
    required TextStyle style,
    required TextDirection direction,
    required TextScaler textScaler,
    required bool reduced,
  }) {
    final key = (
      duration,
      dragging,
      reduced,
      direction,
      textScaler,
      style,
      c.primary,
      c.onSurface,
      c.onSurfaceVariant,
    );
    if (_labelsCacheKey == key && _cachedLabels != null) return _cachedLabels!;
    _labelsCacheKey = key;
    final elapsedStyle = dragging
        ? style.copyWith(fontWeight: FontWeight.w700, color: c.primary)
        : style.copyWith(color: style.color ?? c.onSurface);
    return _cachedLabels = FadeTransition(
      opacity: _labelOpacity,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: RepaintBoundary(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Positioned.fill supplies tight constraints to Align, forming a hard
              // relayout boundary so elapsed second updates never relayout ancestors.
              Positioned.fill(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: AnimatedScale(
                    alignment: AlignmentDirectional.centerStart.resolve(direction),
                    duration: reduced ? Duration.zero : const Duration(milliseconds: 160),
                    scale: dragging && textScaler.scale(13) < 19 ? 1.28 : 1,
                    child: DefaultTextStyle.merge(style: elapsedStyle, child: _elapsedLabel),
                  ),
                ),
              ),
              SizedBox(
                width: double.infinity,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(stamp(duration), style: style.copyWith(color: c.onSurfaceVariant)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final inactive = c.outline;
    final reduced = _reduced;
    final style = theme.textTheme.bodyMedium!.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    _gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
    final slider = _buildSlider(
      c: c,
      inactive: inactive,
      baseSliderTheme: SliderTheme.of(context),
      progressLabel: Strings.of(context).progress,
    );
    final motion = widget.motion;
    final Widget sliderLayer = motion != null
        ? _TimelineMotionTransform(motion: motion, child: slider)
        : Transform.translate(
            offset: Offset(widget.origin * (1 - widget.transfer), 0),
            child: Transform.scale(scaleX: widget.transfer.clamp(.001, 1.0), child: slider),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        sliderLayer,
        _buildLabels(
          c: c,
          style: style,
          direction: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          reduced: reduced,
        ),
      ],
    );
  }
}

// Material retains the inactive track, stop marker, gestures, focus and semantics.
class _PlaybackTrackShape extends GappedSliderTrackShape {
  _PlaybackTrackShape(this.timeline);

  final _PlaybackTimelineState timeline;
  Size? _cachedThumbSize;
  RRect? _cachedThumb;

  static const _wavelength = 32.0;
  static const _amplitude = 3.0;
  static const _step = 8.0;
  static const _k = 2 * math.pi / _wavelength;

  RRect _thumbRRect(double width, double height) {
    final size = Size(width, height);
    if (_cachedThumbSize == size && _cachedThumb != null) return _cachedThumb!;
    _cachedThumbSize = size;
    return _cachedThumb = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: width, height: height),
      Radius.circular(math.min(width, height) / 2),
    );
  }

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
    // Active bar stays 5.8 dp whether playing (wavy) or paused (flat) against
    // a slimmer 4.0 dp inactive bar; both swell tactually while scrubbing
    // (10.0 dp active, 8.2 dp inactive) and spring back on release.
    final transfer = timeline._currentTransfer;
    final amount = timeline._amount;
    final level = timeline._level * transfer;
    final wave = timeline._wave;
    final activeHeight = math.max(2.0, 4.0 + 1.8 * transfer + 4.2 * amount);
    final inactiveHeight = math.min(activeHeight, math.max(2.0, 4.0 + 4.2 * amount));
    final thumbWidth = math.max(2.0, 3.0 + transfer + 2.5 * amount);
    final thumbHeight = math.max(8.0, 10.0 + 12.0 * transfer + 13.0 * amount);
    final baseActive = sliderTheme.activeTrackColor!;
    final baseInactive = sliderTheme.inactiveTrackColor!;
    final activeColor = transfer < 1 ? baseActive.withValues(alpha: transfer) : baseActive;
    final inactiveColor = transfer < 1 ? baseInactive.withValues(alpha: transfer) : baseInactive;

    final activeTheme = activeHeight == sliderTheme.trackHeight
        ? sliderTheme
        : sliderTheme.copyWith(trackHeight: activeHeight);
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: activeTheme,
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

    final inactiveTheme = transfer < 1
        ? sliderTheme.copyWith(
            trackHeight: inactiveHeight,
            activeTrackColor: activeColor,
            inactiveTrackColor: inactiveColor,
            disabledActiveTrackColor: activeColor,
            disabledInactiveTrackColor: inactiveColor,
            thumbColor: activeColor,
            disabledThumbColor: activeColor,
          )
        : sliderTheme.copyWith(trackHeight: inactiveHeight);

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
      sliderTheme: inactiveTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
    );
    context.canvas.restore();

    final fill = timeline._fill..color = activeColor;
    context.canvas
      ..save()
      ..translate(thumbCenter.dx, thumbCenter.dy)
      ..drawRRect(_thumbRRect(thumbWidth, thumbHeight), fill)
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

/// Applies the sheet open/close slide and horizontal scale to the timeline
/// slider at paint time without rebuilding widgets or calling `setState`.
class _TimelineMotionTransform extends SingleChildRenderObjectWidget {
  const _TimelineMotionTransform({required this.motion, required super.child});

  final ValueListenable<({double transfer, double labels, double origin})> motion;

  @override
  _RenderTimelineMotionTransform createRenderObject(BuildContext context) =>
      _RenderTimelineMotionTransform(motion);

  @override
  void updateRenderObject(BuildContext context, _RenderTimelineMotionTransform renderObject) {
    renderObject.motion = motion;
  }
}

class _RenderTimelineMotionTransform extends RenderProxyBox {
  _RenderTimelineMotionTransform(this._motion) {
    _syncFromMotion();
  }

  ValueListenable<({double transfer, double labels, double origin})> _motion;
  final _transformLayer = LayerHandle<TransformLayer>();
  double _dx = 0;
  double _sx = 1;

  set motion(ValueListenable<({double transfer, double labels, double origin})> next) {
    if (identical(_motion, next)) return;
    if (attached) _motion.removeListener(_onMotion);
    _motion = next;
    if (attached) _motion.addListener(_onMotion);
    _onMotion();
  }

  bool _syncFromMotion() {
    final m = _motion.value;
    final dx = m.origin * (1 - m.transfer);
    final sx = m.transfer.clamp(.001, 1.0);
    if (dx == _dx && sx == _sx) return false;
    _dx = dx;
    _sx = sx;
    return true;
  }

  void _onMotion() {
    if (_syncFromMotion()) markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _motion.addListener(_onMotion);
    _syncFromMotion();
  }

  @override
  void detach() {
    _motion.removeListener(_onMotion);
    _transformLayer.layer = null;
    super.detach();
  }

  @override
  void dispose() {
    _transformLayer.layer = null;
    super.dispose();
  }

  Matrix4? get _effectiveTransform {
    if (_dx == 0 && _sx == 1) return null;
    return Matrix4.diagonal3Values(_sx, 1, 1)
      ..setTranslationRaw(_dx + size.width * 0.5 * (1 - _sx), 0, 0);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final transform = _effectiveTransform;
    if (transform == null) return super.hitTestChildren(result, position: position);
    return result.addWithPaintTransform(
      transform: transform,
      position: position,
      hitTest: (BoxHitTestResult result, Offset position) =>
          super.hitTestChildren(result, position: position),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final effective = _effectiveTransform;
    if (effective != null) transform.multiply(effective);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    final transform = _effectiveTransform;
    if (transform == null) {
      _transformLayer.layer = null;
      super.paint(context, offset);
      return;
    }
    _transformLayer.layer = context.pushTransform(
      needsCompositing,
      offset,
      transform,
      super.paint,
      oldLayer: _transformLayer.layer,
    );
  }
}
