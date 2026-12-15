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
  double _playheadMs = 0;
  double _fraction = 0;
  int? _loadId;
  int _durationMs = 0;
  int _lastSampleMs = 0;
  bool _hasSample = false;
  bool _coasted = false;
  bool _timedOut = false;

  double? _pendingTargetMs;
  int? _preSeekSampleMs;
  Timer? _pendingTimer;

  bool _notifyScheduled = false;
  bool _disposed = false;

  @override
  double get value => _fraction;

  double get positionMs => _playheadMs;
  int get durationMs => _durationMs;
  bool get hasPendingSeek => _pendingTargetMs != null;

  bool get _canAdvance => !_reduced && _active;

  bool _isSameLoad(Position sample) {
    if (!_hasSample) return false;
    if (sample.loadId != _loadId) return false;
    if (sample.loadId == null && sample.durationMs != _durationMs) return false;
    return true;
  }

  void _setFraction(double value) {
    final clamped = value.clamp(0.0, 1.0);
    if (_fraction == clamped) return;
    _fraction = clamped;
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
    _preSeekSampleMs = null;
  }

  void _clear() {
    _ticker.stop();
    _clearPending();
    _hasSample = false;
    _coasted = false;
    _timedOut = false;
    _loadId = null;
    _durationMs = 0;
    _lastSampleMs = 0;
    _playheadMs = 0;
    _fromMs = 0;
    _targetMs = 0;
    _setFraction(0);
  }

  void _anchorTo(Position sample) {
    final pos = sample.positionMs.clamp(0, sample.durationMs);
    _hasSample = true;
    _coasted = false;
    _timedOut = false;
    _loadId = sample.loadId;
    _durationMs = sample.durationMs;
    _lastSampleMs = pos;
    _playheadMs = pos.toDouble();
    _fromMs = _playheadMs;
    _targetMs = _playheadMs;
    _setFraction(pos / sample.durationMs);
  }

  void _snapTo(Position sample) {
    _ticker.stop();
    _anchorTo(sample);
  }

  void _snap() {
    final sample = _progress.value;
    if (sample == null || sample.durationMs <= 0) {
      _clear();
      return;
    }
    _snapTo(sample);
  }

  void _hold() {
    _ticker.stop();
    _timedOut = false;
    final sample = _progress.value;
    if (sample == null || sample.durationMs <= 0) {
      _clear();
      return;
    }
    if (!_isSameLoad(sample)) {
      _clearPending();
      _snapTo(sample);
    }
  }

  void _ensureTicking() {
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

  /// Commits a user-initiated seek target in milliseconds.
  void seek(int targetMs) {
    if (_disposed || !_hasSample || _durationMs <= 0) return;
    final target = targetMs.clamp(0, _durationMs);
    final sample = _progress.value;
    final advancing = _canAdvance && (sample?.advancing ?? false);

    _pendingTimer?.cancel();
    _preSeekSampleMs ??= _lastSampleMs;
    _pendingTargetMs = target.toDouble();
    _pendingTimer = Timer(_seekTimeout, _onSeekTimeout);

    _playheadMs = target.toDouble();
    _fromMs = _playheadMs;
    _targetMs = _playheadMs;
    _timedOut = false;
    _coasted = true;
    _setFraction(_playheadMs / _durationMs);

    if (advancing && _playheadMs < _durationMs) {
      _ensureTicking();
    } else {
      _ticker.stop();
    }
  }

  void _onSeekTimeout() {
    _clearPending();
    if (_disposed) return;
    _ticker.stop();
    final sample = _progress.value;
    if (sample == null || sample.durationMs <= 0) {
      _clear();
      return;
    }
    _anchorTo(sample);
    if (_canAdvance && sample.advancing && _playheadMs < _durationMs) {
      _ensureTicking();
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
      _clearPending();
      _snap();
      if (_canAdvance) _onSample();
      return;
    }

    if (reducedChanged) {
      if (_reduced) {
        if (_pendingTargetMs != null && _durationMs > 0) {
          _ticker.stop();
          _playheadMs = _pendingTargetMs!;
          _fromMs = _playheadMs;
          _targetMs = _playheadMs;
          _setFraction(_playheadMs / _durationMs);
        } else {
          _snap();
        }
        return;
      }
      if (_canAdvance) {
        _resumeAfterStateChange();
      }
      return;
    }

    if (!_canAdvance) {
      if (wasPlayable || _ticker.isActive) {
        _hold();
      }
    } else if (!wasPlayable) {
      _resumeAfterStateChange();
    }
  }

  void _resumeAfterStateChange() {
    if (_pendingTargetMs != null) {
      final sample = _progress.value;
      if (sample != null && sample.advancing && _durationMs > 0 && _playheadMs < _durationMs) {
        _fromMs = _playheadMs;
        _targetMs = _playheadMs;
        _ensureTicking();
      }
      return;
    }
    _onSample();
  }

  void _refineDuration(int duration) {
    if (duration == _durationMs) return;
    _durationMs = duration;
    _playheadMs = math.min(_playheadMs, duration.toDouble());
    _setFraction(_playheadMs / duration);
  }

  void _onSample() {
    if (_disposed) return;
    final sample = _progress.value;
    if (sample == null || sample.durationMs <= 0) {
      _clear();
      return;
    }
    final pos = sample.positionMs.clamp(0, sample.durationMs);
    final sameLoad = _isSameLoad(sample);

    final pending = _pendingTargetMs;
    final confirming = sameLoad && pending != null;
    if (confirming) {
      final duplicate = pos == _preSeekSampleMs && pos != pending.round();
      final distance = math.min((pos - _playheadMs).abs(), (pos - pending).abs());
      if (duplicate || distance >= _seekConfirmWindowMs) {
        _refineDuration(sample.durationMs);
        return;
      }
    }
    if (pending != null) _clearPending();

    if (_reduced || (confirming && (!_active || !sample.advancing))) {
      _snapTo(sample);
      return;
    }

    if (!_canAdvance || !sample.advancing) {
      _ticker.stop();
      _timedOut = false;
      if (!sameLoad) {
        _snapTo(sample);
        return;
      }
      if (pos < _lastSampleMs || pos > _playheadMs) {
        // Backward seek vs Media3's own last sample, or any forward move.
        _snapTo(sample);
      } else {
        // Same-load pause/buffering sample behind the visual coast: hold playhead.
        _lastSampleMs = pos;
        _refineDuration(sample.durationMs);
      }
      return;
    }

    // Playing and advancing.
    if (!sameLoad || (!_ticker.isActive && !_coasted)) {
      _anchorTo(sample);
    } else if (_timedOut && pos == _lastSampleMs) {
      // Still stalled on the same sample after coast timeout; stay stopped.
      return;
    } else if (!confirming && _ticker.isActive && pos == _lastSampleMs) {
      // Duplicate advancing report while already coasting: keep existing budget.
      _refineDuration(sample.durationMs);
      return;
    } else {
      final error = pos - _playheadMs;
      if ((!confirming && pos < _lastSampleMs) || error > _seekThresholdMs || error <= -_coastMs) {
        // Backward seek, forward seek, or excessive desync: snap immediately.
        _anchorTo(sample);
      } else {
        _refineDuration(sample.durationMs);
        _lastSampleMs = pos;
        _fromMs = _playheadMs;
        _targetMs = pos.toDouble();
        _timedOut = false;
      }
    }

    _ensureTicking();
  }

  void _tick(Duration elapsed) {
    _lastFrame = elapsed;
    if (!_hasSample || _durationMs <= 0) {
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
    if (ms > _playheadMs) _coasted = true;
    _playheadMs = ms;
    _setFraction(ms / _durationMs);
    if (rawAgeMs >= horizonMs || ms >= _durationMs) {
      if (_pendingTargetMs == null && rawAgeMs >= horizonMs && ms < _durationMs) {
        _timedOut = true;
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
