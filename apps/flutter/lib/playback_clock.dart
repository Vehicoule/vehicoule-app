import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ChangeNotifier, ValueListenable;
import 'package:flutter/scheduler.dart';

import 'playback.g.dart';

extension PlaybackFraction on Position? {
  double get fraction {
    final sample = this;
    if (sample == null || sample.durationMs <= 0) return 0;
    return (sample.positionMs / sample.durationMs).clamp(0, 1);
  }
}

enum _Phase { anchored, coasted, stalled }

/// Shared visual playback clock for [PlayButton] and [PlaybackTimeline].
///
/// Consolidates frame interpolation, stall coasting, phase-error easing, and
/// committed seek confirmation/timeout into a single source of truth.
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

  // Coast across one duplicate 250 ms sample plus dispatch jitter, stopping
  // well within 1 s if playback stalls silently.
  static const _coastMs = 700.0;
  // Smoothly absorb timing/poll jitter without reversing or noticeable surge.
  static const _easeMs = 500.0;
  static const _maxRateDelta = 0.15;
  // Forward jumps larger than this (without seek intent) snap immediately.
  static const _seekThresholdMs = 550.0;
  static const _seekConfirmWindowMs = 500.0;
  static const _seekTimeout = Duration(milliseconds: 900);

  ValueListenable<Position?> _progress;
  bool _active;
  bool _reduced;
  String? _trackId;

  late final Ticker _ticker;
  Duration _lastFrame = Duration.zero;
  Duration _start = Duration.zero;
  double _fromMs = 0;
  double _targetMs = 0;

  // Invariants:
  // - Loaded iff _durationMs > 0; when unloaded, playhead/fraction/loadId/
  //   lastSampleMs are zeroed, _phase is anchored, no seek is pending, and the
  //   ticker is stopped.
  // - 0 <= _playheadMs <= _durationMs and _fraction tracks _playheadMs/_durationMs.
  // - _lastSampleMs never changes while _pendingTargetMs != null.
  // - _phase == stalled and _pendingTargetMs != null are mutually exclusive,
  //   and _ticker is never active when _reduced, !_active, or _phase == stalled.
  double _playheadMs = 0;
  double _fraction = 0;
  int? _loadId;
  int _durationMs = 0;
  int _lastSampleMs = 0;
  _Phase _phase = _Phase.anchored;

  int? _pendingTargetMs;
  Timer? _pendingTimer;

  bool _notifyScheduled = false;
  bool _disposed = false;

  @override
  double get value => _fraction;

  double get positionMs => _playheadMs;
  bool get hasPendingSeek => _pendingTargetMs != null;

  bool get _canAdvance => !_reduced && _active;

  Position? get _validSample {
    final sample = _progress.value;
    return sample != null && sample.durationMs > 0 ? sample : null;
  }

  bool _isSameLoad(Position sample) {
    if (_durationMs <= 0 || sample.loadId != _loadId) return false;
    return sample.loadId != null || sample.durationMs == _durationMs;
  }

  void _setPlayhead(double ms) {
    _playheadMs = ms.clamp(0.0, _durationMs.toDouble());
    final fraction = _durationMs > 0 ? _playheadMs / _durationMs : 0.0;
    if (_fraction == fraction) return;
    _fraction = fraction;
    if (_disposed || !hasListeners) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      if (_notifyScheduled) return;
      _notifyScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _notifyScheduled = false;
        if (!_disposed) notifyListeners();
      });
      return;
    }
    notifyListeners();
  }

  void _clearPending() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _pendingTargetMs = null;
  }

  void _clearStall() {
    if (_phase == _Phase.stalled) _phase = _Phase.coasted;
  }

  void _anchorTo(Position? sample) {
    _phase = _Phase.anchored;
    _loadId = sample?.loadId;
    _durationMs = sample?.durationMs ?? 0;
    _lastSampleMs = (sample?.positionMs ?? 0).clamp(0, _durationMs);
    _setPlayhead(_lastSampleMs.toDouble());
  }

  void _resetToSample() {
    _clearPending();
    _ticker.stop();
    final sample = _validSample;
    _anchorTo(sample);
    if (_canAdvance && sample != null && sample.advancing) _startCoast();
  }

  void _hold() {
    _ticker.stop();
    _clearStall();
    final sample = _validSample;
    if (sample == null || !_isSameLoad(sample)) {
      _resetToSample();
    }
  }

  void _startCoast([double? targetMs]) {
    _fromMs = _playheadMs;
    _targetMs = targetMs ?? _playheadMs;
    if (_playheadMs >= _durationMs) {
      _ticker.stop();
      return;
    }
    if (!_ticker.isActive) {
      _lastFrame = Duration.zero;
      _ticker.start();
    }
    _start = _lastFrame;
  }

  void _refineDuration(int duration) {
    if (duration == _durationMs) return;
    _durationMs = duration;
    _setPlayhead(_playheadMs);
  }

  /// Commits a user-initiated seek target in milliseconds.
  void seek(int targetMs) {
    if (_disposed || _durationMs <= 0) return;
    final target = targetMs.clamp(0, _durationMs);
    final advancing = _canAdvance && (_validSample?.advancing ?? false);

    _pendingTimer?.cancel();
    _pendingTargetMs = target;
    _pendingTimer = Timer(_seekTimeout, _resetToSample);

    _phase = _Phase.coasted;
    _setPlayhead(target.toDouble());

    if (advancing) {
      _startCoast();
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
    final nextProgress = progress ?? _progress;
    final nextActive = active ?? _active;
    final nextReduced = reduced ?? _reduced;

    final progressChanged = nextProgress != _progress;
    final trackChanged = trackId != _trackId;
    final reducedChanged = nextReduced != _reduced;
    final wasPlayable = _canAdvance;

    if (progressChanged) {
      _progress.removeListener(_onSample);
      _progress = nextProgress;
      _progress.addListener(_onSample);
    }
    _active = nextActive;
    _reduced = nextReduced;
    _trackId = trackId;

    if (progressChanged || trackChanged) {
      _resetToSample();
      return;
    }

    if (reducedChanged && _reduced) {
      if (_pendingTargetMs != null) {
        _ticker.stop();
        _setPlayhead(_pendingTargetMs!.toDouble());
      } else {
        _resetToSample();
      }
      return;
    }

    if (!_canAdvance) {
      if (wasPlayable || _ticker.isActive) _hold();
    } else if (!wasPlayable) {
      _resume();
    }
  }

  void _resume() {
    if (_pendingTargetMs != null) {
      if (_validSample?.advancing ?? false) {
        _startCoast();
      }
      return;
    }
    _onSample();
  }

  void _onSample() {
    if (_disposed) return;
    final sample = _validSample;
    if (sample == null) {
      _resetToSample();
      return;
    }

    if (!_isSameLoad(sample)) {
      _clearPending();
      if (_canAdvance && sample.advancing) {
        _anchorTo(sample);
        _startCoast();
      } else {
        _ticker.stop();
        _anchorTo(sample);
      }
      return;
    }

    final pos = sample.positionMs.clamp(0, sample.durationMs);
    final confirming = _pendingTargetMs != null;
    if (confirming) {
      final target = _pendingTargetMs!;
      final duplicate = pos == _lastSampleMs && pos != target;
      final distance = math.min((pos - _playheadMs).abs(), (pos - target).abs().toDouble());
      if (duplicate || distance >= _seekConfirmWindowMs) {
        _refineDuration(sample.durationMs);
        return;
      }
      _clearPending();
    }

    if (!_canAdvance || !sample.advancing) {
      if (_reduced || confirming || pos < _lastSampleMs || pos > _playheadMs) {
        _ticker.stop();
        _anchorTo(sample);
      } else {
        // Same-load pause/buffering sample behind the visual coast: hold playhead.
        _ticker.stop();
        _clearStall();
        _lastSampleMs = pos;
        _refineDuration(sample.durationMs);
      }
      return;
    }

    // Playing and advancing on the same load.
    if (_phase == _Phase.stalled && pos == _lastSampleMs) {
      // Still stalled on the same sample after coast timeout; stay stopped.
      return;
    }
    if (!confirming && _ticker.isActive && pos == _lastSampleMs) {
      // Duplicate advancing report while already coasting: keep existing budget.
      _refineDuration(sample.durationMs);
      return;
    }

    final error = pos - _playheadMs;
    final snap =
        (!_ticker.isActive && _phase == _Phase.anchored) ||
        (!confirming && pos < _lastSampleMs) ||
        error > _seekThresholdMs ||
        error <= -_coastMs;
    if (snap) {
      _anchorTo(sample);
      _startCoast();
    } else {
      _refineDuration(sample.durationMs);
      _lastSampleMs = pos;
      _clearStall();
      _startCoast(pos.toDouble());
    }
  }

  void _tick(Duration elapsed) {
    _lastFrame = elapsed;
    if (_durationMs <= 0) {
      _ticker.stop();
      return;
    }
    // Media3 and the UI poll independently at 4 Hz. Coast through a duplicate
    // sample plus jitter, easing timing error without reversing or overshooting.
    final horizonMs = _pendingTargetMs != null ? _seekTimeout.inMilliseconds.toDouble() : _coastMs;
    final rawAgeMs = (elapsed - _start).inMicroseconds / 1000;
    final ageMs = rawAgeMs.clamp(0.0, horizonMs);
    final error = _targetMs - _fromMs;
    final slope = (error / _easeMs).clamp(-_maxRateDelta, _maxRateDelta);
    final rawApplied = ageMs * slope;
    final applied = error >= 0 ? math.min(error, rawApplied) : math.max(error, rawApplied);
    final ms = (_fromMs + ageMs + applied).clamp(0.0, _durationMs.toDouble());
    if (ms > _playheadMs) _phase = _Phase.coasted;
    _setPlayhead(ms);
    if (rawAgeMs >= horizonMs || ms >= _durationMs) {
      if (_pendingTargetMs == null && rawAgeMs >= horizonMs && ms < _durationMs) {
        _phase = _Phase.stalled;
      }
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _clearPending();
    _progress.removeListener(_onSample);
    _ticker.dispose();
    super.dispose();
  }
}
