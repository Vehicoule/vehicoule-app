// Pure timing-window and motion-settle helpers for the Flutter benchmark.
//
// Kept free of `package:integration_test` so the exact production windowing
// logic can be exercised directly by offline `flutter test` unit tests and
// staged alongside `scroll_test.dart` for profile runs.

/// Returns true when [vsyncStartUs] falls inside the half-open motion window
/// `(start, end]`, including the trigger frame after `start` and the final
/// motion frame at `end`, while excluding pre-window and post-window frames.
bool inTimingWindow(int vsyncStartUs, (int, int) window) {
  final (start, end) = window;
  return end > start && vsyncStartUs > start && vsyncStartUs <= end;
}

/// Filters [samples] to those whose timestamp falls in any of [windows].
List<T> selectWindowSamples<T>(
  Iterable<T> samples,
  List<(int, int)> windows,
  int Function(T) timestampOf,
) => [
  for (final sample in samples)
    if (windows.any((window) => inTimingWindow(timestampOf(sample), window))) sample,
];

/// Counts how many [samples] fall inside a single timing [window].
int countWindowSamples<T>(Iterable<T> samples, (int, int) window, int Function(T) timestampOf) {
  var count = 0;
  for (final sample in samples) {
    if (inTimingWindow(timestampOf(sample), window)) count++;
  }
  return count;
}

/// Tracks a transitioning value until it reaches the target state and remains
/// stable for [stableForUs], reporting the last active frame timestamp so
/// post-motion idle frames are excluded from benchmark windows.
class MotionSettleTracker {
  MotionSettleTracker({
    required double initialValue,
    required bool initialTarget,
    required int initialFrameUs,
    this.epsilon = 0.2,
    this.stableForUs = 120000,
  }) : _lastValue = initialValue,
       _reachedTarget = initialTarget,
       _lastActiveUs = initialFrameUs;

  final double epsilon;
  final int stableForUs;

  double _lastValue;
  bool _reachedTarget;
  int _lastActiveUs;
  int _stableSinceElapsedUs = 0;

  /// Timestamp of the last observed frame where motion or target arrival
  /// occurred.
  int get lastActiveUs => _lastActiveUs;

  /// Records an observation at [frameUs] / [elapsedUs] and returns
  /// [lastActiveUs] once [atTarget] has stayed stable for [stableForUs].
  int? observe({
    required double value,
    required bool atTarget,
    required int frameUs,
    required int elapsedUs,
  }) {
    if (value.isFinite) {
      if (!_lastValue.isFinite || (value - _lastValue).abs() > epsilon) {
        _lastValue = value;
        _lastActiveUs = frameUs;
        _stableSinceElapsedUs = elapsedUs;
      } else if (!_reachedTarget && atTarget) {
        _lastActiveUs = frameUs;
        _stableSinceElapsedUs = elapsedUs;
      }
    }
    _reachedTarget = atTarget;
    if (_reachedTarget && elapsedUs - _stableSinceElapsedUs >= stableForUs) {
      return _lastActiveUs;
    }
    return null;
  }
}
