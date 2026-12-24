import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueListenable, VoidCallback, visibleForTesting;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding, WidgetsBindingObserver;

import 'playback.g.dart';

extension PlaybackFraction on Position? {
  double get fraction => switch (this) {
    final s? when s.durationMs > 0 => (s.positionMs / s.durationMs).clamp(0, 1),
    _ => 0,
  };
}

/// One proposed seek. Only the shell can admit it after checking the live selection.
/// A host rejection may roll back this request, never a newer or confirmed one.
final class PlaybackSeek {
  PlaybackSeek(this._clock, this.positionMs);

  final PlaybackClock _clock;
  final int positionMs;

  bool _admitted = false;
  bool get admitted => _admitted;

  void admit() {
    if (_admitted) return;
    _clock._seek(this);
  }

  bool reject() {
    if (_clock._unconfirmed != this) return false;
    _clock._reset(_clock._sample);
    return true;
  }
}

enum _Phase { anchored, coasted, stalled }

/// Shared visual playback clock for [PlayButton] and [PlaybackTimeline].
///
/// Listeners register as either continuous (VSYNC-rate, for [PlaybackTimeline])
/// via [addListener] or coarse (interval-capped, for [_ProgressRing]) via
/// [addCoarseListener]. When only coarse listeners are attached, the clock
/// stops its VSYNC ticker and advances on a [Timer.periodic] at
/// [_coarseInterval], eliminating continuous per-vsync UI isolate wakeups.
/// The stopped ticker still tracks [TickerMode] mute state via its
/// [TickerProvider], and the coarse timer callback checks [Ticker.muted]
/// before every advance so zero frames fire while muted.
///
/// The clock also parks on background app lifecycle states (hidden, paused,
/// detached): the coarse timer and ticker are stopped so a backgrounded app
/// performs zero playback-clock wakeups, host samples are ignored while
/// parked, and the latest sample is re-evaluated on resume so the playhead
/// resyncs onto the host position before the cadence restarts.
///
/// The coarse timer derives elapsed time from its fire count, which is exact
/// under the fake async clock in widget tests. Switching between ticker and
/// timer cadences mid-flight rebases the interpolation onto the current
/// playhead so the time base change is seamless.
class PlaybackClock extends ChangeNotifier
    with WidgetsBindingObserver
    implements ValueListenable<double> {
  PlaybackClock({
    required TickerProvider vsync,
    required this._progress,
    this._active = false,
    this._reduced = false,
    this._trackId,
  }) {
    _ticker = vsync.createTicker(_tick);
    _progress.addListener(_onSample);
    final binding = WidgetsBinding.instance;
    _backgrounded = _isBackgroundState(binding.lifecycleState);
    binding.addObserver(this);
    _onSample();
  }

  static const _sampleInterval = Duration(milliseconds: 250);
  static const _coastMs = 700.0;
  static const _easeMs = 500.0;
  static const _maxRateDelta = 0.15;
  static const _seekThresholdMs = 550.0;
  static const _seekConfirmWindowMs = 500.0;
  static const _seekTimeout = Duration(milliseconds: 900);
  // Coarse cadence for interval-capped listeners (e.g. _ProgressRing). At
  // 50 ms this is 3-6x fewer UI isolate wakeups than 60-120 Hz VSYNC while
  // still exceeding the ring's ~0.75 physical pixel repaint threshold on
  // tracks as short as 45 s.
  static const _coarseInterval = Duration(milliseconds: 50);
  static const _coarseIntervalMs = 50;

  ValueListenable<Position?> _progress;
  bool _active;
  bool _reduced;
  String? _trackId;

  late final Ticker _ticker;
  Timer? _coarseTimer;
  int _coarseTicks = 0;
  Duration _lastFrame = Duration.zero;
  bool _freshSample = false;
  Duration _start = Duration.zero;
  double _fromMs = 0;
  double _targetMs = 0;

  double _playheadMs = 0;
  int? _loadId;
  int _durationMs = 0;
  int _lastSampleMs = 0;
  _Phase _phase = _Phase.anchored;
  // Optimistic rendering can expire before the host replies. Keep ownership
  // until a confirming sample, replacement request or identity change.
  PlaybackSeek? _unconfirmed;
  ({int targetMs, bool advancing, Timer timeout})? _pending;

  final _continuousListeners = <VoidCallback, int>{};
  final _coarseListeners = <VoidCallback, int>{};
  int _continuousCount = 0;
  bool _notifyScheduled = false;
  bool _disposed = false;
  bool _backgrounded = false;

  @override
  double get value => _durationMs > 0 ? _playheadMs / _durationMs : 0.0;

  double get positionMs => _playheadMs;
  bool get hasPendingSeek => _pending != null;

  @visibleForTesting
  bool get isAdvancing => _isAdvancing;

  bool get _canAdvance => !_reduced && _active;
  bool get _isAdvancing => _ticker.isActive || _coarseTimer != null;

  Position? get _sample => (_progress.value?.durationMs ?? 0) > 0 ? _progress.value : null;

  bool _sameLoad(Position s) =>
      _durationMs > 0 && s.loadId == _loadId && (s.loadId != null || s.durationMs == _durationMs);

  @override
  void addListener(VoidCallback listener) {
    final resume = !hasListeners;
    _continuousListeners[listener] = (_continuousListeners[listener] ?? 0) + 1;
    _continuousCount++;
    super.addListener(listener);
    if (resume && _canAdvance && _phase != _Phase.stalled && (_sample?.advancing ?? false)) {
      _coast();
    } else {
      _syncCadence();
    }
  }

  /// Registers [listener] for interval-capped notifications. When no
  /// continuous listener is attached, the clock advances on a coarse timer
  /// instead of a continuous VSYNC ticker.
  void addCoarseListener(VoidCallback listener) {
    final resume = !hasListeners;
    _coarseListeners[listener] = (_coarseListeners[listener] ?? 0) + 1;
    super.addListener(listener);
    if (resume && _canAdvance && _phase != _Phase.stalled && (_sample?.advancing ?? false)) {
      _coast();
    } else {
      _syncCadence();
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    final coarseCount = _coarseListeners[listener];
    if (coarseCount != null) {
      if (coarseCount <= 1) {
        _coarseListeners.remove(listener);
      } else {
        _coarseListeners[listener] = coarseCount - 1;
      }
    } else {
      final continuousCount = _continuousListeners[listener];
      if (continuousCount != null) {
        if (continuousCount <= 1) {
          _continuousListeners.remove(listener);
        } else {
          _continuousListeners[listener] = continuousCount - 1;
        }
        _continuousCount--;
      }
    }
    super.removeListener(listener);
    if (_disposed) return;
    if (!hasListeners) {
      _stopAdvancing();
    } else {
      _syncCadence();
    }
  }

  /// Switches between the continuous VSYNC ticker and the coarse timer when
  /// the listener mix changes mid-flight. Rebases the interpolation onto the
  /// current playhead so the time base switch is seamless.
  void _syncCadence() {
    if (_disposed || !_isAdvancing) return;
    final wantContinuous = _continuousCount > 0;
    if (wantContinuous && _coarseTimer != null) {
      _coarseTimer?.cancel();
      _coarseTimer = null;
      _coarseTicks = 0;
      _rebaseInterpolation();
      _ticker.start();
    } else if (!wantContinuous && _ticker.isActive) {
      _ticker.stop();
      _rebaseInterpolation();
      _coarseTicks = 0;
      _coarseTimer = Timer.periodic(_coarseInterval, (_) => _onCoarseTimer());
    }
  }

  /// Resets the interpolation time base to the current playhead, used when
  /// switching between ticker and coarse-timer cadences mid-flight.
  void _rebaseInterpolation() {
    _lastFrame = Duration.zero;
    _start = Duration.zero;
    _fromMs = _playheadMs;
    _targetMs = _playheadMs;
    _freshSample = false;
  }

  void _startAdvancing() {
    // Parked while the app is backgrounded: nothing may start a timer or
    // ticker until the resume resync re-evaluates the latest host sample.
    if (_backgrounded) return;
    if (_continuousCount > 0) {
      _ticker.start();
    } else {
      _coarseTicks = 0;
      _coarseTimer = Timer.periodic(_coarseInterval, (_) => _onCoarseTimer());
    }
  }

  void _stopAdvancing() {
    _ticker.stop();
    _coarseTimer?.cancel();
    _coarseTimer = null;
    _coarseTicks = 0;
  }

  void _onCoarseTimer() {
    // The stopped ticker still tracks TickerMode mute state via its provider.
    // Never advance while muted, matching the VSYNC ticker's behavior.
    if (_disposed || _ticker.muted) return;
    _coarseTicks++;
    _advance(Duration(milliseconds: _coarseTicks * _coarseIntervalMs));
  }

  void cancelPendingSeek() {
    _unconfirmed?.reject();
  }

  void _cancelSeek() {
    _unconfirmed = null;
    _pending?.timeout.cancel();
    _pending = null;
  }

  void _commit(double ms, [int? durationMs]) {
    final prev = value;
    if (durationMs != null) _durationMs = durationMs;
    _playheadMs = ms.clamp(0.0, _durationMs.toDouble());
    if (value == prev || _disposed || _backgrounded || !hasListeners) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      return notifyListeners();
    }
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
  }

  void _anchor(Position? sample) {
    _phase = _Phase.anchored;
    _loadId = sample?.loadId;
    final duration = sample?.durationMs ?? 0;
    _lastSampleMs = (sample?.positionMs ?? 0).clamp(0, duration);
    _commit(_lastSampleMs.toDouble(), duration);
  }

  void _reset(Position? sample, {bool stopTicker = true}) {
    _cancelSeek();
    _follow(sample, stopTicker: stopTicker);
  }

  void _follow(Position? sample, {bool stopTicker = true}) {
    final advancing = _canAdvance && sample != null && sample.advancing;
    if (stopTicker || !advancing) _stopAdvancing();
    _anchor(sample);
    if (advancing) _coast();
  }

  void _coast([double? targetMs]) {
    if (!hasListeners) return;
    _fromMs = _playheadMs;
    _targetMs = targetMs ?? _playheadMs;
    if (_playheadMs >= _durationMs) return _stopAdvancing();
    _freshSample = _isAdvancing && !hasPendingSeek;
    if (!_isAdvancing) {
      _lastFrame = Duration.zero;
      _startAdvancing();
    }
    _start = _lastFrame;
  }

  void _seek(PlaybackSeek request) {
    if (_disposed || _durationMs <= 0) return;
    request._admitted = true;
    final target = request.positionMs.clamp(0, _durationMs);
    _cancelSeek();
    _unconfirmed = request;
    _pending = (
      targetMs: target,
      advancing: _sample?.advancing ?? false,
      timeout: Timer(_seekTimeout, () {
        _pending = null;
        _follow(_sample);
      }),
    );
    _phase = _Phase.coasted;
    _commit(target.toDouble());
    if (_canAdvance && (_sample?.advancing ?? false)) {
      _coast();
    } else {
      _stopAdvancing();
    }
  }

  /// Syncs playback state from the owning widget without disturbing an active
  /// ease or pending seek unless track identity, notifier, or motion mode changes.
  void update({
    ValueListenable<Position?>? progress,
    bool? active,
    bool? reduced,
    String? trackId,
  }) {
    if (_disposed) return;
    final progressChanged = progress != null && progress != _progress;
    final trackChanged = trackId != _trackId;
    final enteringReduced = reduced == true && !_reduced;
    final wasPlayable = _canAdvance;
    if (progressChanged) {
      _progress.removeListener(_onSample);
      _progress = progress;
      _progress.addListener(_onSample);
    }
    _active = active ?? _active;
    _reduced = reduced ?? _reduced;
    _trackId = trackId;

    if (progressChanged || trackChanged) return _reset(_sample);
    if (enteringReduced) {
      if (_pending case final p?) {
        _stopAdvancing();
        return _commit(p.targetMs.toDouble());
      }
      return _follow(_sample);
    }
    if (wasPlayable == _canAdvance) return;
    if (!_canAdvance) {
      _stopAdvancing();
      if (_sample case final s? when _sameLoad(s)) return;
      _reset(_sample);
    } else if (_pending == null) {
      _onSample();
    } else if (_sample?.advancing ?? false) {
      _coast();
    }
  }

  void _onSample() {
    if (_disposed) return;
    // While parked in the background, samples are ignored; the resume
    // resync re-evaluates the latest sample so no timer or notification
    // fires while the app renders no frames.
    if (_backgrounded) return;
    final sample = _sample;
    if (sample == null || !_sameLoad(sample)) return _reset(sample, stopTicker: false);

    final pos = sample.positionMs.clamp(0, sample.durationMs);
    final confirming = _pending != null;
    final settlingSeek = _unconfirmed != null;
    if (_unconfirmed case final seek?) {
      final target = _pending?.targetMs ?? seek.positionMs.clamp(0, sample.durationMs);
      final paused = !sample.advancing && (_pending?.advancing ?? false);
      final changed = pos != _lastSampleMs || pos == target || paused;
      final near =
          (pos - target).abs() < _seekConfirmWindowMs ||
          (confirming && (pos - _playheadMs).abs() < _seekConfirmWindowMs);
      if (changed && near) {
        // A normal forward poll can overlap a short seek. Ease toward it,
        // but only a discontinuity or stationary report fences a rejection.
        final natural =
            sample.advancing && pos > _lastSampleMs && pos - _lastSampleMs <= _seekConfirmWindowMs;
        _pending?.timeout.cancel();
        _pending = null;
        if (!natural) _unconfirmed = null;
      } else if (confirming) {
        return _commit(_playheadMs, sample.durationMs);
      }
    }

    final advancing = _canAdvance && sample.advancing;
    if (advancing && !hasListeners) return _anchor(sample);
    if (advancing && pos == _lastSampleMs) {
      if (_phase == _Phase.stalled) return _commit(_playheadMs, sample.durationMs);
      if (!confirming && _isAdvancing) return _commit(_playheadMs, sample.durationMs);
    }

    final error = pos - _playheadMs;
    final snap = advancing
        ? (!_isAdvancing && _phase == _Phase.anchored) ||
              (!confirming && pos < _lastSampleMs) ||
              error > _seekThresholdMs ||
              error <= -_coastMs
        : _reduced || settlingSeek || pos < _lastSampleMs || pos > _playheadMs;

    if (!advancing) _stopAdvancing();
    if (snap) {
      _anchor(sample);
    } else {
      _commit(_playheadMs, sample.durationMs);
      if (_phase == _Phase.stalled && (advancing || pos != _lastSampleMs)) _phase = _Phase.coasted;
      _lastSampleMs = pos;
    }
    if (advancing) _coast(snap ? null : pos.toDouble());
  }

  void _tick(Duration elapsed) {
    _advance(elapsed);
  }

  void _advance(Duration elapsed) {
    final gap = elapsed - _lastFrame;
    _lastFrame = elapsed;
    // Samples can arrive while frames are muted. Do not count the gap again
    // on top of the latest host position.
    // A seek or load already moved the anchor, even before the stall limit.
    final missedAnchor = _phase == _Phase.anchored && gap >= _sampleInterval;
    if (_freshSample && (missedAnchor || gap.inMilliseconds >= _coastMs)) {
      _commit(math.max(_playheadMs, _lastSampleMs.toDouble()));
      _coast();
    }
    _freshSample = false;
    if (_durationMs <= 0) return _stopAdvancing();
    final horizonMs = hasPendingSeek ? _seekTimeout.inMilliseconds.toDouble() : _coastMs;
    final rawAgeMs = (elapsed - _start).inMicroseconds / 1000;
    final ageMs = rawAgeMs.clamp(0.0, horizonMs);
    final error = _targetMs - _fromMs;
    final rawApplied = ageMs * (error / _easeMs).clamp(-_maxRateDelta, _maxRateDelta);
    final applied = error >= 0 ? math.min(error, rawApplied) : math.max(error, rawApplied);
    final ms = (_fromMs + ageMs + applied).clamp(0.0, _durationMs.toDouble());
    if (ms > _playheadMs) _phase = _Phase.coasted;
    _commit(ms);
    if (!hasListeners || rawAgeMs >= horizonMs || ms >= _durationMs) {
      if (!hasPendingSeek && rawAgeMs >= horizonMs && ms < _durationMs) {
        _phase = _Phase.stalled;
      }
      _stopAdvancing();
    }
  }

  static bool _isBackgroundState(AppLifecycleState? state) =>
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.detached;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final backgrounded = _isBackgroundState(state);
    if (backgrounded == _backgrounded) return;
    _backgrounded = backgrounded;
    if (_disposed) return;
    if (backgrounded) {
      // A backgrounded app renders no frames, so the coarse timer and ticker
      // would wake the isolate for zero visual output. Park the clock; host
      // samples are ignored while parked and re-evaluated on resume.
      _stopAdvancing();
    } else {
      // Resync onto the latest host sample, then restart the listener cadence.
      _onSample();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelSeek();
    _progress.removeListener(_onSample);
    WidgetsBinding.instance.removeObserver(this);
    _coarseTimer?.cancel();
    _coarseTimer = null;
    _ticker.dispose();
    super.dispose();
  }
}
