// Compare host position events, never the optimistic slider clock.
import 'package:vehicoule/playback.g.dart' show Position;

/// A matching preview alone isn't evidence of a seek: ordinary 1× playback
/// can enter the target band while the probe is waiting for confirmation.
bool confirmsSeek({
  required Position before,
  required Position? after,
  required double target,
  required int elapsedMs,
  required int direction,
}) {
  if (before.loadId == null ||
      after == null ||
      after.loadId != before.loadId ||
      !before.advancing ||
      !after.advancing ||
      before.durationMs <= 0 ||
      after.durationMs <= 0 ||
      elapsedMs < 0 ||
      direction.abs() != 1) {
    return false;
  }
  // Allow the two 250 ms sampling stages plus scheduling jitter. Require a
  // discontinuity *beyond* normal playback and land near the preview, allowing
  // for playback since the gesture started. This is not a seek-ID ack.
  const slackMs = 1000;
  final delta = after.positionMs - before.positionMs;
  final directedJump = delta * direction - (direction > 0 ? elapsedMs : 0);
  final distance = after.positionMs - target * before.durationMs;
  return directedJump > slackMs &&
      directedJump > before.durationMs * .04 &&
      distance >= -slackMs &&
      distance <= elapsedMs + slackMs;
}
