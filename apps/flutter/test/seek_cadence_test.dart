import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/timeline.dart';

void main() {
  const durationMs = 45000;
  final slider = find.byType(Slider);

  Position sample(int positionMs, {bool advancing = true, int loadId = 1}) => Position(
    loadId: loadId,
    positionMs: positionMs,
    durationMs: durationMs,
    advancing: advancing,
  );

  Widget harness({
    required ValueNotifier<Position?> progress,
    required PlaybackClock clock,
    required ValueChanged<int> onSeek,
  }) {
    return MaterialApp(
      theme: playerTheme(Brightness.dark),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Matches player_sheet.dart: PlaybackClock drives the shared clock from
                // progress while PlayButton and PlaybackTimeline both consume it.
                PlayButton(
                  playing: true,
                  clock: clock,
                  transfer: 1,
                  progress: progress,
                  onPressed: () {},
                ),
                ValueListenableBuilder<Position?>(
                  valueListenable: progress,
                  builder: (_, current, _) => PlaybackTimeline(
                    key: ValueKey(('track', current?.loadId, true, current?.durationMs ?? 0)),
                    sample: current,
                    clock: clock,
                    onSeek: onSeek,
                    transfer: 1,
                    labels: 1,
                    origin: 0,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  double sliderMs(WidgetTester t) => t.widget<Slider>(slider).value * durationMs;

  testWidgets(
    'Stale 4 Hz post-seek sample handoff stays near real-time cadence instead of crawling via unbounded _offset decay',
    (t) async {
      final progress = ValueNotifier<Position?>(sample(15000));
      final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
      final seeks = <int>[];
      addTearDown(() {
        clock.dispose();
        progress.dispose();
      });

      await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));

      // Drag forward (~15 s -> ~35 s) and release.
      final finger = await t.startGesture(t.getCenter(slider));
      await t.pump();
      await t.pump(const Duration(milliseconds: 180));
      await finger.moveBy(const Offset(30, 0));
      await finger.moveBy(const Offset(70, 0));
      await t.pump();
      final targetMs = sliderMs(t);
      await finger.up();
      await t.pump();
      expect(seeks, [targetMs.round()]);

      // Actual Android host cadence (Media3PlayerBridge + PlaybackSession.kt):
      // Media3 reports targetMs at t≈10 ms and resets its 250 ms tick;
      // PlaybackSession's independent delay(250) wakes 224 ms after release and
      // delivers that stale targetMs before Media3's next tick fires.
      for (var i = 0; i < 14; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      progress.value = sample(targetMs.round());
      await t.pump();

      // Measure post-handoff cadence over the next 240 ms (15 frames of 16 ms).
      // PlayButton's own continuity contract bounds playback rate to [0.85x, 1.15x].
      var prevMs = sliderMs(t);
      var minFrameDeltaMs = double.infinity;
      for (var i = 0; i < 15; i++) {
        await t.pump(const Duration(milliseconds: 16));
        final nowMs = sliderMs(t);
        final deltaMs = nowMs - prevMs;
        if (deltaMs < minFrameDeltaMs) minFrameDeltaMs = deltaMs;
        prevMs = nowMs;
      }

      // Currently _offset = +224 ms decays linearly over 600 ms (-0.37x),
      // dragging slider speed down to ~0.63x (~10.0 ms/frame instead of >= 13.6 ms/frame).
      expect(
        minFrameDeltaMs,
        greaterThanOrEqualTo(16 * 0.85 - 0.5),
        reason:
            'Post-handoff cadence dropped to ${(minFrameDeltaMs / 16).toStringAsFixed(2)}x '
            '(${minFrameDeltaMs.toStringAsFixed(1)} ms per 16 ms frame)',
      );
    },
  );

  testWidgets(
    'Small forward seek (< 550 ms) confirmation does not snap slider backwards when PlayButton does not snap',
    (t) async {
      final progress = ValueNotifier<Position?>(sample(15000));
      final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
      final seeks = <int>[];
      addTearDown(() {
        clock.dispose();
        progress.dispose();
      });

      await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      final beforeSeekMs = sliderMs(t);
      expect(beforeSeekMs, closeTo(15160, 5));

      // Seek forward by ~480 ms: inside PlayButton._seekThresholdMs (550 ms)
      // so PlayButton keeps easing from the old playhead, while delta >= 450 ms
      // bypasses PlaybackTimeline's _offset smoothing and snaps backwards.
      final rect = t.getRect(slider);
      final targetFraction = (beforeSeekMs + 480) / durationMs;
      final tapX = rect.left + 8 + (rect.width - 16) * targetFraction;
      await t.tapAt(Offset(tapX, rect.center.dy));
      await t.pump();

      expect(seeks, hasLength(1));
      final committedMs = seeks.single.toDouble();
      expect(committedMs - beforeSeekMs, greaterThan(455));
      expect(committedMs - beforeSeekMs, lessThan(540));

      // Host confirms the seek 48 ms later.
      await t.pump(const Duration(milliseconds: 48));
      final beforeConfirmMs = sliderMs(t);
      progress.value = sample((committedMs + 48).round());
      await t.pump();
      final afterConfirmMs = sliderMs(t);

      expect(
        afterConfirmMs,
        greaterThanOrEqualTo(beforeConfirmMs - 5),
        reason:
            'Slider snapped backwards from ${beforeConfirmMs.toStringAsFixed(1)} ms '
            'to ${afterConfirmMs.toStringAsFixed(1)} ms on seek confirmation',
      );
    },
  );

  testWidgets(
    'Seek release from track end (stopped PlayButton ticker) still advances across the 217 ms host poll gap',
    (t) async {
      // Near track end, PlayButton coasts to durationMs and stops _ticker.
      final progress = ValueNotifier<Position?>(sample(durationMs - 100));
      final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
      final seeks = <int>[];
      addTearDown(() {
        clock.dispose();
        progress.dispose();
      });

      await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(clock.value, 1.0);

      // Seek backwards to mid-track while playing and wait 217 ms for 4 Hz poll.
      final rect = t.getRect(slider);
      await t.tapAt(rect.center);
      await t.pump();
      expect(seeks, hasLength(1));
      final releasedMs = sliderMs(t);

      for (var i = 0; i < 13; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      final beforeConfirmMs = sliderMs(t);

      // Because PlaybackTimeline relies solely on widget.clock notifications to
      // repaint _display(), a stopped PlayButton ticker freezes the slider at
      // releasedMs for the entire 217 ms host poll gap.
      expect(
        beforeConfirmMs - releasedMs,
        greaterThan(150),
        reason:
            'Slider advanced only ${(beforeConfirmMs - releasedMs).toStringAsFixed(1)} ms '
            'across 208 ms while waiting for host confirmation',
      );
    },
  );
}
