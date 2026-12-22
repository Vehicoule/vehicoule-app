import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';

/// Stable [PressGuard] identity for track playback actions.
Object trackPlayIdentity(Object? playbackIdentity, Track? current, Track track, bool playing) =>
    (playbackIdentity, current?.id, track.id, current?.id == track.id && playing);

/// Returns [current]'s id only when actively playing and its play action is enabled.
String? activeTrackId(Track? current, bool playing, VoidCallback? Function(Track) play) =>
    playing && current != null && play(current) != null ? current.id : null;

/// Immutable bundle of playback and favorite state/callbacks shared across feed blocks.
@immutable
final class TrackActions {
  const TrackActions({
    required this.current,
    this.playbackIdentity,
    required this.playing,
    required this.play,
    required this.favorite,
  });

  final Track? current;
  final Object? playbackIdentity;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;

  String? get currentId => current?.id;

  String? get activeId => activeTrackId(current, playing, play);

  Object playIdentity(Track track, [Object? scope]) {
    final base = trackPlayIdentity(playbackIdentity, current, track, playing);
    return scope == null ? base : (scope, base);
  }

  bool isSelected(Track track) => current?.id == track.id;

  bool isActive(Track track) => activeId == track.id;
}

/// Page-stepping snap physics shared by the weighted hero carousel and track
/// columns carousel: settles on the nearest multiple of [step], biased by fling
/// direction, clamped to scroll bounds, and never scrolls implicitly.
class StepSnapPhysics extends ScrollPhysics {
  const StepSnapPhysics({required this.step, super.parent});

  final double step;

  @override
  bool shouldUpdate(covariant StepSnapPhysics old) => step != old.step || super.shouldUpdate(old);

  @override
  StepSnapPhysics applyTo(ScrollPhysics? ancestor) =>
      StepSnapPhysics(step: step, parent: buildParent(ancestor));

  double _targetPixels(ScrollMetrics position, Tolerance tolerance, double velocity) {
    if (step <= 0) return position.pixels;
    var page = position.pixels / step;
    if (velocity < -tolerance.velocity) {
      page -= 0.5;
    } else if (velocity > tolerance.velocity) {
      page += 0.5;
    }
    return (page.roundToDouble() * step).clamp(position.minScrollExtent, position.maxScrollExtent);
  }

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if ((velocity <= 0.0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0.0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final tolerance = toleranceFor(position);
    final target = _targetPixels(position, tolerance, velocity);
    if ((target - position.pixels).abs() < tolerance.distance) return null;
    return ScrollSpringSimulation(spring, position.pixels, target, velocity, tolerance: tolerance);
  }

  @override
  bool get allowImplicitScrolling => false;
}

/// Shared expressive heart button scoped to [track.id] so row recycling never
/// triggers spurious toggle-pop animations.
class FavoriteButton extends StatelessWidget {
  const FavoriteButton({
    super.key,
    required this.track,
    required this.onPressed,
    this.actionIdentity,
    this.size = const Size.square(48),
    this.iconSize,
    this.background = Colors.transparent,
    this.foreground,
    this.selectedForeground,
  });

  final Track track;
  final VoidCallback? onPressed;
  final Object? actionIdentity;
  final Size size;
  final double? iconSize;
  final Color? background;
  final Color? foreground;
  final Color? selectedForeground;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    return ExpressiveIconButton(
      itemScope: track.id,
      actionIdentity: actionIdentity,
      tooltip: track.liked ? s.removeFavorite : s.addFavorite,
      selected: track.liked,
      onPressed: onPressed,
      size: size,
      iconSize: iconSize,
      background: background,
      disabledBackground: background == Colors.transparent ? Colors.transparent : null,
      foreground: track.liked
          ? (selectedForeground ?? colors.primary)
          : (foreground ?? colors.onSurfaceVariant),
      icon: const Icon(Icons.favorite_border_rounded),
      selectedIcon: const Icon(Icons.favorite_rounded),
    );
  }
}

/// Shared ref-counted ~30 Hz animation clock for all visible [ActiveEqualizer]
/// instances. A single [Timer.periodic] advances a shared [ValueNotifier]
/// phase, eliminating the per-instance VSYNC [Ticker] that previously woke the
/// UI thread at display refresh rate (e.g. 120 Hz) even though only ~30 Hz of
/// distinct frames were produced. The phase derives from the timer fire count,
/// which is deterministic under both wall-clock and `flutter_test` fake async.
class _EqualizerClock with WidgetsBindingObserver {
  _EqualizerClock._();

  static const _stepMs = 33;
  static const _cycleMs = 2400;

  static final instance = _EqualizerClock._();

  final phase = ValueNotifier<double>(0);

  Timer? _timer;
  int _ticks = 0;
  int _subscribers = 0;
  bool _backgrounded = false;

  static bool _isBackgroundState(AppLifecycleState? state) =>
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.detached;

  void _startTimer() {
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(milliseconds: _stepMs), (_) => _onTick());
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void subscribe() {
    _subscribers++;
    if (_subscribers == 1) {
      final binding = WidgetsBinding.instance;
      binding.addObserver(this);
      _backgrounded = _isBackgroundState(binding.lifecycleState);
      if (!_backgrounded) _startTimer();
    }
  }

  void unsubscribe() {
    assert(_subscribers > 0);
    _subscribers--;
    if (_subscribers <= 0) {
      _subscribers = 0;
      WidgetsBinding.instance.removeObserver(this);
      _stopTimer();
      _backgrounded = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bg = _isBackgroundState(state);
    if (bg == _backgrounded) return;
    _backgrounded = bg;
    if (_subscribers <= 0) return;
    if (bg) {
      _stopTimer();
    } else {
      _startTimer();
    }
  }

  void _onTick() {
    _ticks++;
    phase.value = (_ticks * _stepMs % _cycleMs) / _cycleMs;
  }

  @visibleForTesting
  int get subscriberCount => _subscribers;

  @visibleForTesting
  bool get timerRunning => _timer != null;
}

/// Viewport-aware playing equalizer overlay throttled to ~30 Hz that detaches
/// from the shared [_EqualizerClock] immediately when scrolled past the
/// viewport edge cutoff, hidden, reduced-motion, or [TickerMode]-disabled.
class ActiveEqualizer extends StatefulWidget {
  const ActiveEqualizer({super.key, this.card = false, bool? centered})
    : centered = centered ?? !card;

  final bool card;
  final bool centered;

  /// Number of visible instances currently subscribed to the shared clock.
  /// Replaces the old per-instance `transientCallbackCount` assertions.
  @visibleForTesting
  static int get subscriberCount => _EqualizerClock.instance.subscriberCount;

  /// Whether the shared 30 Hz timer is currently active.
  @visibleForTesting
  static bool get clockRunning => _EqualizerClock.instance.timerRunning;

  @override
  State<ActiveEqualizer> createState() => _ActiveEqualizerState();
}

class _ActiveEqualizerState extends State<ActiveEqualizer> {
  static const _marginPad = 16.0;

  late final _painter = _Bars(_EqualizerClock.instance.phase);
  ScrollNotificationObserverState? _scroll;
  Listenable? _layout;
  double _header = 0;
  bool _reduced = false;
  bool _tickerMode = true;
  bool _subscribed = false;
  bool _syncScheduled = false;
  bool _checked = false;
  double _vMargin = 0;
  double _hMargin = 0;
  double _vAccum = 0;
  double _hAccum = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _layout?.removeListener(_scheduleSync);
    final feed = FeedScope.maybeOf(context);
    _header = feed?.header ?? 0;
    _layout = feed?.metrics.layout?..addListener(_scheduleSync);
    if (feed == null) {
      MediaQuery.sizeOf(context);
    }
    _reduced = AppMotion.isReduced(context);
    _tickerMode = TickerMode.valuesOf(context).enabled;
    if (_reduced || !_tickerMode) _updateSubscription(false);
    _scroll?.removeListener(_onScroll);
    _scroll = ScrollNotificationObserver.maybeOf(context)?..addListener(_onScroll);
    _resetMargins();
    _scheduleSync();
  }

  @override
  void didUpdateWidget(ActiveEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.card != widget.card) {
      _checked = false;
      _scheduleSync();
    }
  }

  void _resetMargins() {
    _checked = false;
    _vMargin = 0;
    _hMargin = 0;
    _vAccum = 0;
    _hAccum = 0;
  }

  void _onScroll(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification) {
      final scrollDelta = notification.scrollDelta;
      if (scrollDelta == null) {
        _resetMargins();
        _scheduleSync();
        return;
      }
      final delta = scrollDelta.abs();
      if (notification.metrics.axis == Axis.vertical) {
        if (_checked && _vMargin > 0) {
          _vAccum += delta;
          if (_vAccum < _vMargin) return;
        }
      } else {
        if (_checked && _hMargin > 0) {
          _hAccum += delta;
          if (_hAccum < _hMargin) return;
        }
      }
    }
    _vAccum = 0;
    _hAccum = 0;
    _scheduleSync();
  }

  void _scheduleSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (mounted) _sync();
    });
  }

  ({bool visible, double vMargin, double hMargin}) _measureVisibility() {
    final render = context.findRenderObject();
    if (render is! RenderBox || !render.hasSize || !render.attached) {
      return (visible: false, vMargin: 0, hMargin: 0);
    }
    var viewport = RenderAbstractViewport.maybeOf(render);
    if (viewport == null) {
      return (visible: true, vMargin: double.infinity, hMargin: double.infinity);
    }
    var hMargin = double.infinity;
    var hVisible = true;
    if (viewport is RenderViewportBase && viewport.axis == Axis.horizontal) {
      final left = render.localToGlobal(Offset.zero, ancestor: viewport).dx;
      if (!left.isFinite) return (visible: false, vMargin: 0, hMargin: 0);
      final vpWidth = viewport.paintBounds.width;
      final right = left + render.size.width;
      if (right <= 0) {
        hVisible = false;
        hMargin = math.max(0.0, -right - _marginPad);
      } else if (left >= vpWidth) {
        hVisible = false;
        hMargin = math.max(0.0, left - vpWidth - _marginPad);
      } else {
        hMargin = math.max(0.0, math.min(right, vpWidth - left) - _marginPad);
      }
      final parent = viewport.parent;
      viewport = parent != null ? RenderAbstractViewport.maybeOf(parent) : null;
      if (viewport == null) {
        return (visible: hVisible, vMargin: double.infinity, hMargin: hMargin);
      }
    }
    final top = render.localToGlobal(Offset.zero, ancestor: viewport).dy;
    if (!top.isFinite) return (visible: false, vMargin: 0, hMargin: 0);
    final bottom = top + render.size.height;
    final inset = widget.card ? 0.0 : 9.0;
    final vpHeight = viewport.paintBounds.height;
    final visibleTop = math.max(top - inset, _header);
    final visibleBottom = math.min(bottom + inset, vpHeight);
    final kind = widget.card ? EdgeKind.card : EdgeKind.row;
    final minVisible = edgeCutoff(kind, bottom - top + 2 * inset);
    final visibleHeight = visibleBottom - visibleTop;
    final vVisible = visibleHeight > minVisible;
    if (!vVisible) {
      final vMargin = math.max(0.0, (minVisible - visibleHeight) - _marginPad);
      return (visible: false, vMargin: vMargin, hMargin: double.infinity);
    }
    final topClearance = (bottom + inset) - (_header + minVisible);
    final bottomClearance = (vpHeight - minVisible) - (top - inset);
    final vMargin = math.max(0.0, math.min(topClearance, bottomClearance) - _marginPad);
    return (visible: hVisible, vMargin: vMargin, hMargin: hMargin);
  }

  void _sync() {
    final result = _measureVisibility();
    _checked = true;
    _vMargin = result.vMargin;
    _hMargin = result.hMargin;
    _vAccum = 0;
    _hAccum = 0;
    _updateSubscription(result.visible);
  }

  void _updateSubscription(bool visible) {
    final shouldSubscribe = !_reduced && _tickerMode && visible;
    if (shouldSubscribe && !_subscribed) {
      _EqualizerClock.instance.subscribe();
      _subscribed = true;
    } else if (!shouldSubscribe && _subscribed) {
      _EqualizerClock.instance.unsubscribe();
      _subscribed = false;
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_onScroll);
    _layout?.removeListener(_scheduleSync);
    if (_subscribed) {
      _EqualizerClock.instance.unsubscribe();
      _subscribed = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    color: Colors.black.withValues(alpha: .56),
    alignment: widget.centered ? Alignment.center : const Alignment(0, -.32),
    child: RepaintBoundary(
      child: CustomPaint(
        key: const ValueKey('playing-bars'),
        size: const Size.square(22),
        painter: _painter,
      ),
    ),
  );
}

class _Bars extends CustomPainter {
  _Bars(this.phase) : super(repaint: phase);
  final ValueNotifier<double> phase;

  static final Paint _pen = Paint()
    ..color = Colors.white
    ..strokeCap = StrokeCap.round
    ..strokeWidth = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final angle = phase.value * 2 * math.pi;
    var x = 2.0;
    for (final (cycles, offset) in const [(3, -1.0), (5, 1.5), (4, .1), (6, -2.4)]) {
      final amp = 5 + 4 * math.sin(angle * cycles + offset);
      canvas.drawLine(Offset(x, 11 - amp), Offset(x, 11 + amp), _pen);
      x += 6;
    }
  }

  @override
  bool shouldRepaint(_Bars old) => old.phase != phase;
}
