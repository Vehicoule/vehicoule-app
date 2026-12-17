import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/playback.g.dart' show Position;

import 'scroll_seek.dart';

void main() {
  Position sample(int ms, {int? load = 11, bool advancing = true}) =>
      Position(loadId: load, positionMs: ms, durationMs: 45000, advancing: advancing);

  bool forward(Position? after, int elapsed) => confirmsSeek(
    before: sample(23850), // 53%
    after: after,
    target: .74,
    elapsedMs: elapsed,
    direction: 1,
  );

  test('natural progress cannot pass a forward seek even inside the preview band', () {
    // At 62% the old check passed despite no jump from the 53% starting sample.
    expect(forward(sample(27900), 4050), isFalse);
    for (var elapsed = 0; elapsed <= 12000; elapsed += 250) {
      expect(forward(sample(23850 + elapsed), elapsed), isFalse);
      expect(forward(sample(23850 + elapsed + 750), elapsed), isFalse);
    }
  });

  test('forward and backward jumps must match the target on the advancing load', () {
    expect(forward(sample(33300), 550), isTrue);
    expect(forward(sample(34200), 900), isTrue);
    expect(forward(sample(30000), 500), isFalse);
    expect(forward(sample(33300, load: 12), 500), isFalse);
    expect(forward(sample(33300, advancing: false), 500), isFalse);
    expect(forward(null, 500), isFalse);
    expect(
      confirmsSeek(
        before: sample(34000),
        after: sample(12000),
        target: .26,
        elapsedMs: 850,
        direction: -1,
      ),
      isTrue,
    );
  });
}
