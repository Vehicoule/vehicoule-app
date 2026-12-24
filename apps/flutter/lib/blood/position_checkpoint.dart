import 'blood_client.dart';

/// A report decision returned by [PositionCheckpoint.poll] or
/// [PositionCheckpoint.flush]: the caller should send exactly one `position`
/// report with these values via
/// `BridgeClient.reportPosition(load, '$positionMs', seekSerial: seekSerial)`.
class PositionReport {
  const PositionReport({required this.load, required this.positionMs, this.seekSerial});

  /// The active load to report against.
  final LoadRef load;

  /// Playback position in milliseconds. Non-negative; the caller formats it
  /// as a canonical unsigned 64-bit decimal string for the wire.
  final int positionMs;

  /// The latest seek serial to tag the report with for this load; null when
  /// no seek has been recorded. Blood fences the tag until native confirmation.
  final String? seekSerial;
}

/// Pure Dart helper for load-scoped throttled playback progress reporting.
///
/// Tracks one active [LoadRef] and an optional seek serial. Generation tokens
/// invalidate stale polls: [beginLoad], [beginSeek], [confirmSeek],
/// [cancelSeek], and [clear] each bump the generation, so late polls carrying
/// a previous token are silently ignored.
///
/// Throttling is driven entirely by the caller. [poll] receives the current
/// monotonic time in milliseconds and the current position, and returns a
/// [PositionReport] when one is due, or null when the report is throttled,
/// the position is unchanged since the last acknowledged report, the
/// generation is stale, no load is active, a seek is pending, or a previous
/// report is still in flight.
///
/// The first report for a load is allowed once [firstReportDelay] has
/// elapsed since [beginLoad]. Subsequent reports require [reportInterval]
/// since the last acknowledged report or released attempt. [flush] bypasses
/// the throttle for pause and dispose paths.
///
/// No timers, no IO: the caller performs the actual `reportPosition` call.
/// On success the caller invokes [acknowledge]; on failure [release] clears
/// the in-flight flag so a later poll can retry. Both accept the report's
/// generation so a late completion cannot mutate a newer load's state.
class PositionCheckpoint {
  PositionCheckpoint({
    this.firstReportDelay = const Duration(seconds: 15),
    this.reportInterval = const Duration(seconds: 15),
  }) {
    if (firstReportDelay < Duration.zero) {
      throw ArgumentError.value(firstReportDelay, 'firstReportDelay', 'must be non-negative');
    }
    if (reportInterval < Duration.zero) {
      throw ArgumentError.value(reportInterval, 'reportInterval', 'must be non-negative');
    }
  }

  /// Minimum monotonic time before the first report for a load.
  final Duration firstReportDelay;

  /// Minimum monotonic time between acknowledged reports or released attempts.
  final Duration reportInterval;

  LoadRef? _activeLoad;
  String? _confirmedSeekSerial;
  String? _seekSerialBeforePending;
  int _generation = 0;
  bool _hasReported = false;
  int _lastReportedPositionMs = 0;
  String? _lastReportedSeekSerial;
  bool _retryPending = false;
  int _lastReportAtMs = 0;
  int? _lastReleasedAtMs;
  int _loadStartAtMs = 0;
  bool _inFlight = false;
  int? _inFlightGeneration;
  int? _inFlightPositionMs;
  bool _seekPending = false;
  bool _disposed = false;

  /// The currently tracked load, null when none is active.
  LoadRef? get activeLoad => _activeLoad;

  /// The latest seek serial for the active load, null when none. Blood
  /// continues to fence this tag until native confirmation arrives.
  String? get confirmedSeekSerial => _confirmedSeekSerial;

  /// The current generation token.
  int get generation => _generation;

  /// Whether a report is currently in flight (issued but not yet
  /// acknowledged or released).
  bool get inFlight => _inFlight;

  /// Whether a seek was started but its serial has not yet been recorded.
  /// Reports are suppressed while pending because Blood fences untagged
  /// samples until the native seek resolves.
  bool get seekPending => _seekPending;

  /// Begins tracking [load] as the active load at monotonic time [nowMs].
  /// Bumps the generation, invalidating all previous tokens, and resets
  /// throttle state so the first report is allowed after
  /// [firstReportDelay]. Returns the new generation token.
  int beginLoad(LoadRef load, {required int nowMs}) {
    _activeLoad = load;
    _confirmedSeekSerial = null;
    _seekSerialBeforePending = null;
    _generation += 1;
    _hasReported = false;
    _lastReportedPositionMs = 0;
    _lastReportedSeekSerial = null;
    _retryPending = false;
    _lastReportAtMs = nowMs;
    _lastReleasedAtMs = null;
    _loadStartAtMs = nowMs;
    _inFlight = false;
    _inFlightGeneration = null;
    _inFlightPositionMs = null;
    _seekPending = false;
    return _generation;
  }

  /// Starts a seek for the active load and invalidates polls carrying the
  /// previous generation. The previous tag is restored by [cancelSeek] when
  /// the request fails before a replacement serial is available.
  int beginSeek() {
    if (_activeLoad == null) {
      throw StateError('no active load; call beginLoad first');
    }
    _seekSerialBeforePending = _confirmedSeekSerial;
    _confirmedSeekSerial = null;
    _seekPending = true;
    _generation += 1;
    _inFlight = false;
    _inFlightGeneration = null;
    _inFlightPositionMs = null;
    return _generation;
  }

  /// Cancels a pending seek, restores its previous tag, and invalidates late
  /// polls. Returns the new generation token.
  int cancelSeek() {
    if (_activeLoad == null) {
      throw StateError('no active load; call beginLoad first');
    }
    _confirmedSeekSerial = _seekSerialBeforePending;
    _seekSerialBeforePending = null;
    _seekPending = false;
    _generation += 1;
    _inFlight = false;
    _inFlightGeneration = null;
    _inFlightPositionMs = null;
    return _generation;
  }

  /// Records [seekSerial] as the tag for subsequent reports on the active
  /// load. Blood continues to fence the tag until native confirmation arrives.
  /// Bumps the generation so polls carrying the previous token are invalidated.
  /// Throws [StateError] when no load is active.
  int confirmSeek(String seekSerial) {
    if (_activeLoad == null) {
      throw StateError('no active load; call beginLoad first');
    }
    _confirmedSeekSerial = seekSerial;
    _seekSerialBeforePending = null;
    _seekPending = false;
    _generation += 1;
    _inFlight = false;
    _inFlightGeneration = null;
    _inFlightPositionMs = null;
    return _generation;
  }

  /// Clears the active load without permanently disposing this checkpoint.
  /// Late polls and acknowledgements from the cleared load are invalidated.
  int clear() {
    if (_disposed) return _generation;
    _activeLoad = null;
    _confirmedSeekSerial = null;
    _seekSerialBeforePending = null;
    _seekPending = false;
    _generation += 1;
    _hasReported = false;
    _lastReportedPositionMs = 0;
    _lastReportedSeekSerial = null;
    _retryPending = false;
    _lastReleasedAtMs = null;
    _inFlight = false;
    _inFlightGeneration = null;
    _inFlightPositionMs = null;
    return _generation;
  }

  /// Returns a [PositionReport] when one is due for [generation] at
  /// monotonic time [nowMs] with current position [positionMs], or null
  /// when no report should be sent.
  ///
  /// Returns null when: the checkpoint is disposed, [generation] is stale,
  /// no load is active, a report is already in flight, [positionMs] equals
  /// the last acknowledged position, or the throttle interval has not
  /// elapsed. [positionMs] must be non-negative.
  PositionReport? poll({required int generation, required int nowMs, required int positionMs}) {
    if (positionMs < 0) {
      throw ArgumentError.value(positionMs, 'positionMs', 'must be non-negative');
    }
    if (!_canReport(generation, positionMs)) return null;
    final releasedAtMs = _lastReleasedAtMs;
    if (releasedAtMs != null) {
      if (nowMs < releasedAtMs || nowMs - releasedAtMs < reportInterval.inMilliseconds) {
        return null;
      }
    }
    if (_hasReported) {
      if (nowMs < _lastReportAtMs || nowMs - _lastReportAtMs < reportInterval.inMilliseconds) {
        return null;
      }
    } else {
      if (nowMs < _loadStartAtMs || nowMs - _loadStartAtMs < firstReportDelay.inMilliseconds) {
        return null;
      }
    }
    _inFlight = true;
    _inFlightGeneration = generation;
    _inFlightPositionMs = positionMs;
    _lastReleasedAtMs = null;
    return PositionReport(
      load: _activeLoad!,
      positionMs: positionMs,
      seekSerial: _confirmedSeekSerial,
    );
  }

  /// Returns an immediate [PositionReport] for [generation] at
  /// [positionMs], bypassing the throttle, or null when no report should
  /// be sent (disposed, stale generation, no active load, in flight, seek
  /// pending, or unchanged position). Intended for pause and dispose paths.
  /// [positionMs] must be non-negative.
  PositionReport? flush({required int generation, required int positionMs}) {
    if (positionMs < 0) {
      throw ArgumentError.value(positionMs, 'positionMs', 'must be non-negative');
    }
    if (!_canReport(generation, positionMs)) return null;
    _inFlight = true;
    _inFlightGeneration = generation;
    _inFlightPositionMs = positionMs;
    _lastReleasedAtMs = null;
    return PositionReport(
      load: _activeLoad!,
      positionMs: positionMs,
      seekSerial: _confirmedSeekSerial,
    );
  }

  /// Marks the in-flight report as successfully written at monotonic time
  /// [nowMs] with the reported [positionMs]. When [generation] is supplied,
  /// an acknowledgement for an older load or seek is ignored and cannot clear
  /// a newer report's in-flight state.
  void acknowledge({required int nowMs, required int positionMs, int? generation}) {
    final reportGeneration = _inFlightGeneration;
    if (!_inFlight || reportGeneration == null) return;
    if (generation != null && generation != reportGeneration) return;
    if (reportGeneration != _generation || positionMs != _inFlightPositionMs) return;
    _inFlight = false;
    _inFlightGeneration = null;
    _inFlightPositionMs = null;
    _hasReported = true;
    _lastReportedPositionMs = positionMs;
    _lastReportedSeekSerial = _confirmedSeekSerial;
    _retryPending = false;
    _lastReportAtMs = nowMs;
    _lastReleasedAtMs = null;
  }

  /// Clears the in-flight flag without recording a successful report. Supply
  /// the report's [generation] when loads or seeks can overlap. When [nowMs]
  /// is supplied, retries observe [reportInterval] from the failed attempt.
  void release({int? generation, int? nowMs}) {
    final reportGeneration = _inFlightGeneration;
    if (!_inFlight || reportGeneration == null) return;
    if (generation != null && generation != reportGeneration) return;
    if (reportGeneration != _generation) return;
    _inFlight = false;
    _inFlightGeneration = null;
    _inFlightPositionMs = null;
    _retryPending = true;
    if (nowMs != null) _lastReleasedAtMs = nowMs;
  }

  /// Invalidates all generations and clears state. No further reports are
  /// issued. Idempotent.
  void dispose() {
    if (_disposed) return;
    clear();
    _disposed = true;
  }

  bool _canReport(int generation, int positionMs) {
    if (_disposed) return false;
    if (generation != _generation) return false;
    if (_activeLoad == null) return false;
    if (_inFlight || _seekPending) return false;
    if (_hasReported &&
        !_retryPending &&
        positionMs == _lastReportedPositionMs &&
        _confirmedSeekSerial == _lastReportedSeekSerial) {
      return false;
    }
    return true;
  }
}
