import 'package:flutter_test/flutter_test.dart';

import 'scroll_window.dart';

void main() {
  group('timing window selection', () {
    test('keeps 120 Hz trigger frame and final motion frame without 16 ms trimming', () {
      const start = 1000000;
      const end = 1033333; // 4 frames at ~8.33 ms
      final timestamps = [
        start - 8333, // pre-window
        start, // frame before gesture started
        start + 8333, // trigger frame (< 16 ms after start)
        start + 16667,
        start + 25000,
        end, // final motion frame
        end + 8333, // idle tail frame
      ];

      final selected = selectWindowSamples(timestamps, [(start, end)], (t) => t);
      expect(selected, [start + 8333, start + 16667, start + 25000, end]);
      expect(countWindowSamples(selected, (start, end), (t) => t), 4);
    });

    test('keeps 60 Hz trigger frame even under slight vsync jitter', () {
      const start = 2000000;
      const trigger = start + 15800; // < 16 ms due to jitter
      const end = start + 33333;
      expect(inTimingWindow(trigger, (start, end)), isTrue);
      expect(inTimingWindow(end, (start, end)), isTrue);
      expect(inTimingWindow(start, (start, end)), isFalse);
      expect(inTimingWindow(end + 1, (start, end)), isFalse);
    });

    test('does not double-count boundary frame between consecutive windows', () {
      const w1 = (1000, 2000);
      const w2 = (2000, 3000);
      final timestamps = [1000, 1500, 2000, 2500, 3000, 3500];

      final selected = selectWindowSamples(timestamps, [w1, w2], (t) => t);
      expect(selected, [1500, 2000, 2500, 3000]);
      expect(countWindowSamples(selected, w1, (t) => t), 2);
      expect(countWindowSamples(selected, w2, (t) => t), 2);
    });

    test('ignores inverted or empty windows', () {
      expect(inTimingWindow(1000, (1000, 1000)), isFalse);
      expect(inTimingWindow(1500, (2000, 1000)), isFalse);
    });
  });

  group('MotionSettleTracker', () {
    test('returns last motion frame and excludes 120 ms idle tail frames', () {
      final tracker = MotionSettleTracker(
        initialValue: 720,
        initialTarget: false,
        initialFrameUs: 1000000,
      );

      // Motion frames from 1008333 to 1025000.
      expect(
        tracker.observe(value: 520, atTarget: false, frameUs: 1008333, elapsedUs: 8333),
        isNull,
      );
      expect(
        tracker.observe(value: 300, atTarget: false, frameUs: 1016667, elapsedUs: 16667),
        isNull,
      );
      expect(
        tracker.observe(value: 180, atTarget: true, frameUs: 1025000, elapsedUs: 25000),
        isNull,
      );

      // Idle progress-clock frames during the 120 ms stability confirmation.
      int? settled;
      for (var i = 1; i <= 16; i++) {
        settled = tracker.observe(
          value: 180,
          atTarget: true,
          frameUs: 1025000 + i * 8333,
          elapsedUs: 25000 + i * 8333,
        );
        if (settled != null) break;
      }

      // Must stop at 1025000, not ~1145000.
      expect(settled, 1025000);
    });

    test('includes frame where target state arrives after motion stops', () {
      final tracker = MotionSettleTracker(
        initialValue: 720,
        initialTarget: false,
        initialFrameUs: 1000000,
      );

      expect(
        tracker.observe(value: 180, atTarget: false, frameUs: 1010000, elapsedUs: 10000),
        isNull,
      );
      // Target widget (e.g. Slider) becomes hitTestable one frame later.
      expect(
        tracker.observe(value: 180, atTarget: true, frameUs: 1018333, elapsedUs: 18333),
        isNull,
      );
      // Before 120 ms after target arrival -> not settled yet.
      expect(
        tracker.observe(value: 180, atTarget: true, frameUs: 1130000, elapsedUs: 130000),
        isNull,
      );
      // After 120 ms -> settles at target arrival frame 1018333.
      expect(
        tracker.observe(value: 180, atTarget: true, frameUs: 1150000, elapsedUs: 140000),
        1018333,
      );
    });

    test('recovers from non-finite initial value and resets on resumed motion', () {
      final tracker = MotionSettleTracker(
        initialValue: double.nan,
        initialTarget: false,
        initialFrameUs: 500000,
      );

      expect(
        tracker.observe(value: 200, atTarget: true, frameUs: 510000, elapsedUs: 10000),
        isNull,
      );
      // Still settling at 100 ms, then moves again at 110 ms.
      expect(
        tracker.observe(value: 200, atTarget: true, frameUs: 600000, elapsedUs: 100000),
        isNull,
      );
      expect(
        tracker.observe(value: 198, atTarget: true, frameUs: 610000, elapsedUs: 110000),
        isNull,
      );
      // Not settled 50 ms after the resumed move.
      expect(
        tracker.observe(value: 198, atTarget: true, frameUs: 660000, elapsedUs: 160000),
        isNull,
      );
      // Settles 120 ms after the resumed move, returning 610000.
      expect(
        tracker.observe(value: 198, atTarget: true, frameUs: 740000, elapsedUs: 230000),
        610000,
      );
    });
  });
}
