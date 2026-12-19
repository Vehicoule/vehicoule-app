import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ChangeNotifier, ValueListenable, VoidCallback;
import 'package:flutter/scheduler.dart';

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
class PlaybackClock extends ChangeNotifier implements ValueListenable<double> {
  PlaybackClock({
    required TickerProvider vsync,
    required this._progress,
    this._active = false,
    this._reduced = false,
    this._trackId,
  }) {
    _ticker = vsync.createTicker(_tick);
    _progress.addListener(_onSample);
    _onSample();
  }

  static const _sampleInterval = Duration(milliseconds: 250);
  static const _coastMs = 700.0;
  static const _easeMs = 500.0;
  static const _maxRateDelta = 0.15;
  static const _seekThresholdMs = 550.0;
  static const _seekConfirmWindowMs = 500.0;
  static const _seekTimeout = Duration(milliseconds: 900);

  ValueListenable<Position?> _progress;
  bool _active;
  bool _reduced;
  String? _trackId;

  late final Ticker _ticker;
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

  bool _notifyScheduled = false;
  bool _disposed = false;

  @override
  double get value => _durationMs > 0 ? _playheadMs / _durationMs : 0.0;

  double get positionMs => _playheadMs;
  bool get hasPendingSeek => _pending != null;
  bool get _canAdvance => !_reduced && _active;

  Position? get _sample => (_progress.value?.durationMs ?? 0) > 0 ? _progress.value : null;

  bool _sameLoad(Position s) =>
      _durationMs > 0 && s.loadId == _loadId && (s.loadId != null || s.durationMs == _durationMs);

  @override
  void addListener(VoidCallback listener) {
    final resume = !hasListeners;
    super.addListener(listener);
    if (resume && _canAdvance && _phase != _Phase.stalled && (_sample?.advancing ?? false)) {
      _coast();
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!_disposed && !hasListeners) _ticker.stop();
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
    if (value == prev || _disposed || !hasListeners) return;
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
    if (stopTicker || !advancing) _ticker.stop();
    _anchor(sample);
    if (advancing) _coast();
  }

  void _coast([double? targetMs]) {
    if (!hasListeners) return;
    _fromMs = _playheadMs;
    _targetMs = targetMs ?? _playheadMs;
    if (_playheadMs >= _durationMs) return _ticker.stop();
    _freshSample = _ticker.isActive && !hasPendingSeek;
    if (!_ticker.isActive) {
      _lastFrame = Duration.zero;
      _ticker.start();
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
      _ticker.stop();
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
        _ticker.stop();
        return _commit(p.targetMs.toDouble());
      }
      return _follow(_sample);
    }
    if (wasPlayable == _canAdvance) return;
    if (!_canAdvance) {
      _ticker.stop();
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
      if (!confirming && _ticker.isActive) return _commit(_playheadMs, sample.durationMs);
    }

    final error = pos - _playheadMs;
    final snap = advancing
        ? (!_ticker.isActive && _phase == _Phase.anchored) ||
              (!confirming && pos < _lastSampleMs) ||
              error > _seekThresholdMs ||
              error <= -_coastMs
        : _reduced || settlingSeek || pos < _lastSampleMs || pos > _playheadMs;

    if (!advancing) _ticker.stop();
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
    if (_durationMs <= 0) return _ticker.stop();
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
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelSeek();
    _progress.removeListener(_onSample);
    _ticker.dispose();
    super.dispose();
  }
}
