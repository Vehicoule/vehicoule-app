import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'playback_clock_test_support.dart';

void main() {
  Position pos(int positionMs, {int durationMs = 60000, bool advancing = true, int? loadId = 1}) =>
      Position(
        loadId: loadId,
        positionMs: positionMs,
        durationMs: durationMs,
        advancing: advancing,
      );

  Widget harness({
    required ValueListenable<Position?> progress,
    PlaybackClock? clock,
    bool playing = true,
    VoidCallback? onPressed,
    bool disableAnimations = false,
    bool attachClockConsumer = false,
  }) {
    final button = Builder(
      builder: (_) {
        clock?.update(
          progress: progress,
          active: playing && onPressed != null,
          reduced: disableAnimations,
        );
        return PlayButton(
          playing: playing,
          clock: clock ?? AlwaysStoppedAnimation(progress.value.fraction),
          progress: progress,
          onPressed: onPressed,
        );
      },
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.light),
      supportedLocales: const [Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(size: const Size(400, 890), disableAnimations: disableAnimations),
        child: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                button,
                if (attachClockConsumer && clock != null)
                  ValueListenableBuilder<double>(
                    valueListenable: clock,
                    builder: (_, value, _) => SizedBox(width: 100, height: 4, key: ValueKey(value)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  double paintedArcLength(WidgetTester t, {double size = 68}) {
    final canvas = TestRecordingCanvas();
    final paint = find.descendant(
      of: find.byType(PlayButton),
      matching: find.byKey(const ValueKey('play-progress-ring')),
    );
    t.widget<CustomPaint>(paint).painter!.paint(canvas, Size.square(size));
    final draw = canvas.invocations.where((i) => i.invocation.memberName == #drawPath).last;
    final path = draw.invocation.positionalArguments.first as Path;
    return path.computeMetrics().first.length;
  }

  group('PlayButton interpolation across duplicate and jittery 250 ms samples', () {
    testWidgets('Mounting during playback advances before the next host report', (t) async {
      final (:progress, :clock) = createPlaybackClock(pos(15000));
      await t.pumpWidget(harness(progress: progress, clock: clock, onPressed: () {}));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.value * 60000, closeTo(15100, 1));
    });

    testWidgets(
      'coasts smoothly through duplicate and jittery samples without reversing or surging',
      (t) async {
        const durationMs = 60000;
        final (:progress, :clock) = createPlaybackClock(
          pos(10000, durationMs: durationMs, advancing: false),
        );

        await t.pumpWidget(
          harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
        );

        // Start playback at 10000 ms.
        progress.value = pos(10000, durationMs: durationMs);
        await t.pump();
        var prevMs = clock.value * durationMs;
        expect(prevMs, closeTo(10000, 0.01));

        // Realistic 4 Hz stream with out-of-phase duplicate and timing jitter
        // (including a 592 ms gap across a duplicate that exceeds the old 550 ms horizon).
        final schedule = <(int waitFrames, int sampleMs)>[
          (12, 10220), // 192 ms (early)
          (20, 10480), // 320 ms (late)
          (15, 10480), // 240 ms duplicate (ValueNotifier deduplicates)
          (22, 11040), // +352 ms -> 592 ms since last distinct sample
          (11, 11260), // 176 ms (early)
          (17, 11520), // 272 ms (late)
          (16, 11760), // 256 ms (nominal)
        ];

        const stepMs = 16;
        for (final (frames, sampleMs) in schedule) {
          for (var i = 0; i < frames; i++) {
            await t.pump(const Duration(milliseconds: stepMs));
            final nowMs = clock.value * durationMs;
            final deltaMs = nowMs - prevMs;
            // Strictly forward and bounded to [0.85x, 1.15x] real-time rate.
            expect(deltaMs, greaterThanOrEqualTo(stepMs * 0.85 - 0.05));
            expect(deltaMs, lessThanOrEqualTo(stepMs * 1.15 + 0.05));
            prevMs = nowMs;
          }
          progress.value = pos(sampleMs, durationMs: durationMs);
          // Sample arrival itself must not cause a jump or reversal.
          expect(clock.value * durationMs, closeTo(prevMs, 0.01));
        }

        // After jitter settles, visual playhead tracks authoritative timeline closely.
        await t.pump(const Duration(milliseconds: 240));
        expect((clock.value * durationMs - 12000).abs(), lessThan(40));

        progress.value = pos(12000, durationMs: durationMs, advancing: false);
        await t.pumpAndSettle();
      },
    );

    testWidgets(
      'non-deduplicating duplicate advancing reports do not brake or defeat stall timeout',
      (t) async {
        const durationMs = 60000;
        final progress = RawPositionNotifier(pos(10000, durationMs: durationMs, advancing: false));
        final clock = PlaybackClock(vsync: const TestVSync(), progress: progress);
        addTearDown(() {
          progress.dispose();
          clock.dispose();
        });

        await t.pumpWidget(
          harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
        );

        progress.emit(pos(10000, durationMs: durationMs));
        await t.pump();
        var prevMs = clock.value * durationMs;

        // 256 ms later, emit an identical sample via non-deduplicating notifier.
        for (var i = 0; i < 16; i++) {
          await t.pump(const Duration(milliseconds: 16));
          final nowMs = clock.value * durationMs;
          expect(nowMs - prevMs, closeTo(16, 0.05));
          prevMs = nowMs;
        }
        progress.emit(pos(10000, durationMs: durationMs));

        // Next 256 ms must keep gliding at 1.0x (no spurious braking from duplicate).
        for (var i = 0; i < 16; i++) {
          await t.pump(const Duration(milliseconds: 16));
          final nowMs = clock.value * durationMs;
          expect(nowMs - prevMs, closeTo(16, 0.05));
          prevMs = nowMs;
        }

        // Emitting another duplicate must NOT extend the coast horizon indefinitely.
        progress.emit(pos(10000, durationMs: durationMs));
        await t.pump(const Duration(milliseconds: 400));
        expect(t.binding.transientCallbackCount, 0);
        final stoppedMs = clock.value * durationMs;
        expect(stoppedMs, closeTo(10700, 1.0));

        // Repeated duplicate after timeout stays stopped.
        progress.emit(pos(10000, durationMs: durationMs));
        await t.pump(const Duration(milliseconds: 100));
        expect(t.binding.transientCallbackCount, 0);
        expect(clock.value * durationMs, closeTo(stoppedMs, 0.01));

        // A delayed fresh sample after brief stall resumes smoothly without reversing.
        progress.emit(pos(10550, durationMs: durationMs));
        expect(clock.value * durationMs, closeTo(stoppedMs, 0.01));
        await t.pump();
        await t.pump(const Duration(milliseconds: 16));
        expect(clock.value * durationMs, greaterThan(stoppedMs));

        progress.emit(pos(10800, durationMs: durationMs, advancing: false));
        await t.pumpAndSettle();
      },
    );

    testWidgets('stalled duplicate refines duration without restarting ticker', (t) async {
      final progress = RawPositionNotifier(pos(10000, durationMs: 60000));
      final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
      addTearDown(() {
        clock.dispose();
        progress.dispose();
      });

      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 750));
      expect(t.binding.transientCallbackCount, 0);
      expect(clock.positionMs, closeTo(10700, 1.0));
      expect(clock.value, closeTo(10700 / 60000, 1e-4));

      // Refining duration on a stalled duplicate updates fraction while staying stopped.
      progress.emit(pos(10000, durationMs: 90000));
      await t.pump();
      expect(t.binding.transientCallbackCount, 0);
      expect(clock.positionMs, closeTo(10700, 1.0));
      expect(clock.value, closeTo(10700 / 90000, 1e-4));

      // Shrinking duration below the stalled playhead clamps playhead and fraction to 1.0.
      progress.emit(pos(10000, durationMs: 10400));
      await t.pump();
      expect(t.binding.transientCallbackCount, 0);
      expect(clock.positionMs, closeTo(10400, 0.01));
      expect(clock.value, closeTo(1.0, 1e-6));
    });

    testWidgets('stall then hold then stale resume keeps playhead while genuine seeks still snap', (
      t,
    ) async {
      final progress = RawPositionNotifier(pos(10000));
      final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
      addTearDown(() {
        clock.dispose();
        progress.dispose();
      });

      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 750));
      expect(t.binding.transientCallbackCount, 0);
      final stalledMs = clock.positionMs;
      expect(stalledMs, closeTo(10700, 1.0));

      // Hold via active -> false, then resume with the same stale sample: no 700 ms snapback.
      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: false, onPressed: () {}),
      );
      await t.pumpAndSettle();
      expect(clock.positionMs, closeTo(stalledMs, 0.01));

      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
      );
      await t.pumpAndSettle();
      expect(clock.positionMs, closeTo(stalledMs, 0.01));
      expect(t.binding.transientCallbackCount, 0);

      // Hold via non-advancing stale sample, then resume stale: still no 700 ms snapback.
      progress.emit(pos(10000, advancing: false));
      await t.pump();
      expect(clock.positionMs, closeTo(stalledMs, 0.01));

      progress.emit(pos(10000));
      await t.pump();
      expect(clock.positionMs, closeTo(stalledMs, 0.01));
      expect(t.binding.transientCallbackCount, 0);

      // Fresh advancing sample clears stall and resumes smoothly without reversing.
      progress.emit(pos(10300));
      await t.pump();
      expect(clock.positionMs, closeTo(stalledMs, 0.01));
      await t.pump(const Duration(milliseconds: 32));
      expect(clock.positionMs, greaterThan(stalledMs));

      // Stall again, hold, resume stale, then verify genuine backward seek still snaps.
      await t.pump(const Duration(milliseconds: 750));
      expect(t.binding.transientCallbackCount, 0);
      final secondStallMs = clock.positionMs;
      progress.emit(pos(10300, advancing: false));
      await t.pump();
      progress.emit(pos(10300));
      await t.pump();
      expect(clock.positionMs, closeTo(secondStallMs, 0.01));

      progress.emit(pos(9000));
      expect(clock.positionMs, closeTo(9000, 0.01));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(clock.positionMs, closeTo(9032, 1.0));

      // Stall again, hold, resume stale, then verify genuine forward seek still snaps.
      await t.pump(const Duration(milliseconds: 750));
      expect(t.binding.transientCallbackCount, 0);
      final thirdStallMs = clock.positionMs;
      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: false, onPressed: () {}),
      );
      await t.pumpAndSettle();
      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
      );
      await t.pump();
      expect(clock.positionMs, closeTo(thirdStallMs, 0.01));

      progress.emit(pos(25000));
      expect(clock.positionMs, closeTo(25000, 0.01));

      // User-initiated seek while stalled still snaps and settles.
      await t.pump();
      await t.pump(const Duration(milliseconds: 750));
      expect(t.binding.transientCallbackCount, 0);
      PlaybackSeek(clock, 25000).admit();
      expect(clock.positionMs, closeTo(25000, 0.01));

      progress.emit(pos(25000, advancing: false));
      await t.pumpAndSettle();
    });

    testWidgets(
      'standalone PlayButton (internal ring) paints monotonically across duplicates and stops at 100%',
      (t) async {
        const durationMs = 20000;
        final (:progress, :clock) = createPlaybackClock(
          pos(19400, durationMs: durationMs, advancing: false),
        );
        await t.pumpWidget(
          harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
        );

        progress.value = pos(19400, durationMs: durationMs);
        await t.pump();
        var prevArc = paintedArcLength(t);

        // Advance smoothly across duplicate toward end of track.
        for (var i = 0; i < 20; i++) {
          await t.pump(const Duration(milliseconds: 16));
          final arc = paintedArcLength(t);
          expect(arc, greaterThan(prevArc));
          prevArc = arc;
        }
        progress.value = pos(19400, durationMs: durationMs); // duplicate

        // Finish reaching 100% and stop ticker cleanly.
        await t.pump(const Duration(milliseconds: 400));
        expect(t.binding.transientCallbackCount, 0);
      },
    );
  });

  group('PlayButton pause, buffering, disconnect, and resume continuity', () {
    testWidgets(
      'pausing mid-interval holds visual playhead without snapping backwards, and resumes smoothly',
      (t) async {
        const durationMs = 60000;
        final (:progress, :clock) = createPlaybackClock(
          pos(10000, durationMs: durationMs, advancing: false),
        );

        await t.pumpWidget(
          harness(
            progress: progress,
            clock: clock,
            playing: true,
            onPressed: () {},
            attachClockConsumer: true,
          ),
        );

        progress.value = pos(10000, durationMs: durationMs);
        await t.pump();
        for (var i = 0; i < 13; i++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        final coastedMs = clock.value * durationMs;
        expect(coastedMs, closeTo(10208, 1.0));

        // 1. Pause flips playing -> false before Media3 sends a new Position.
        await t.pumpWidget(
          harness(
            progress: progress,
            clock: clock,
            playing: false,
            onPressed: () {},
            attachClockConsumer: true,
          ),
        );
        expect(t.takeException(), isNull);
        expect(clock.value * durationMs, closeTo(coastedMs, 0.01));
        // Playhead stays frozen throughout the play/pause shape morph and settles idle.
        await t.pump(const Duration(milliseconds: 64));
        expect(clock.value * durationMs, closeTo(coastedMs, 0.01));
        await t.pumpAndSettle();
        expect(t.binding.transientCallbackCount, 0);
        expect(clock.value * durationMs, closeTo(coastedMs, 0.01));

        // 2. Stale duplicate paused sample (10000) does NOT snap backwards.
        progress.value = pos(10000, durationMs: durationMs, advancing: false);
        await t.pump();
        expect(clock.value * durationMs, closeTo(coastedMs, 0.01));

        // 3. Slightly lagging paused sample (10180) does NOT snap backwards.
        progress.value = pos(10180, durationMs: durationMs, advancing: false);
        await t.pump();
        expect(clock.value * durationMs, closeTo(coastedMs, 0.01));

        // 4. Resume with Position(10180, advancing: true) arriving before playing -> true.
        progress.value = pos(10180, durationMs: durationMs, advancing: true);
        await t.pump();
        expect(t.binding.transientCallbackCount, 0);
        expect(clock.value * durationMs, closeTo(coastedMs, 0.01));

        // Now Player(playing: true) rebuilds: ticking starts immediately without reversing.
        await t.pumpWidget(
          harness(
            progress: progress,
            clock: clock,
            playing: true,
            onPressed: () {},
            attachClockConsumer: true,
          ),
        );
        expect(t.takeException(), isNull);
        expect(t.binding.transientCallbackCount, greaterThan(0));
        await t.pump();
        await t.pump(const Duration(milliseconds: 16));
        expect(clock.value * durationMs, greaterThan(coastedMs));

        progress.value = pos(10500, durationMs: durationMs, advancing: false);
        await t.pumpAndSettle();
      },
    );

    testWidgets('paused sample ahead of visual coast advances monotonically to exact position', (
      t,
    ) async {
      const durationMs = 60000;
      final (:progress, :clock) = createPlaybackClock(
        pos(10000, durationMs: durationMs, advancing: false),
      );

      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
      );

      progress.value = pos(10000, durationMs: durationMs);
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(clock.value * durationMs, closeTo(10160, 1.0));

      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: false, onPressed: () {}),
      );
      progress.value = pos(10220, durationMs: durationMs, advancing: false);
      await t.pump();
      expect(clock.value * durationMs, closeTo(10220, 0.01));
      await t.pumpAndSettle();
      expect(t.binding.transientCallbackCount, 0);
      expect(clock.value * durationMs, closeTo(10220, 0.01));
    });

    testWidgets(
      'buffering and disconnect stop the ticker without jumping backwards and recover smoothly',
      (t) async {
        const durationMs = 60000;
        final (:progress, :clock) = createPlaybackClock(
          pos(10000, durationMs: durationMs, advancing: false),
        );

        await t.pumpWidget(
          harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
        );

        progress.value = pos(10000, durationMs: durationMs);
        await t.pump();
        await t.pump(const Duration(milliseconds: 180));
        final bufferedAt = clock.value * durationMs;
        expect(bufferedAt, closeTo(10180, 1.0));

        // Buffering while playing stays true.
        progress.value = pos(10150, durationMs: durationMs, advancing: false);
        await t.pump();
        expect(t.binding.transientCallbackCount, 0);
        expect(clock.value * durationMs, closeTo(bufferedAt, 0.01));

        // Buffering clears.
        progress.value = pos(10150, durationMs: durationMs, advancing: true);
        await t.pump();
        await t.pump(const Duration(milliseconds: 32));
        final beforeDisconnect = clock.value * durationMs;
        expect(beforeDisconnect, greaterThan(bufferedAt));

        // Disconnect (onPressed -> null) stops ticker without snapping back.
        await t.pumpWidget(
          harness(progress: progress, clock: clock, playing: true, onPressed: null),
        );
        expect(clock.value * durationMs, closeTo(beforeDisconnect, 0.01));
        await t.pump(const Duration(milliseconds: 64));
        expect(clock.value * durationMs, closeTo(beforeDisconnect, 0.01));
        await t.pumpAndSettle();
        expect(t.binding.transientCallbackCount, 0);
        expect(clock.value * durationMs, closeTo(beforeDisconnect, 0.01));

        // Reconnect resumes immediately.
        await t.pumpWidget(
          harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
        );
        expect(t.binding.transientCallbackCount, greaterThan(0));
        await t.pump();
        await t.pump(const Duration(milliseconds: 32));
        expect(clock.value * durationMs, greaterThan(beforeDisconnect));

        progress.value = pos(10400, durationMs: durationMs, advancing: false);
        await t.pumpAndSettle();
      },
    );

    testWidgets('a fresh seek or load does not replay a missed sample interval', (t) async {
      final (:progress, :clock) = createPlaybackClock(pos(10000));
      await t.pumpWidget(harness(progress: progress, clock: clock, onPressed: () {}));
      await t.pump(const Duration(milliseconds: 16));
      for (final sample in [pos(10600), pos(2000), pos(0, loadId: 2)]) {
        progress.value = sample;
        await t.pump(const Duration(milliseconds: 600));
        expect(clock.positionMs, closeTo(sample.positionMs, 1));
        await t.pump(const Duration(milliseconds: 16));
        expect(clock.positionMs, closeTo(sample.positionMs + 16, 1));
      }
    });

    testWidgets(
      'long frame gap with incoming 250 ms samples resumes near latest sample without overshoot',
      (t) async {
        final (:progress, :clock) = createPlaybackClock(pos(10000));
        await t.pumpWidget(harness(progress: progress, clock: clock, onPressed: () {}));
        await t.pump();
        await t.pump(const Duration(milliseconds: 16));
        expect(clock.positionMs, closeTo(10016, 1.0));

        // Simulate 5 s of 250 ms host reports arriving while frames are muted.
        for (var ms = 10250; ms <= 15000; ms += 250) {
          progress.value = pos(ms);
        }

        // First resumed frame anchors at the latest sample without overshoot and keeps ticking.
        await t.pump(const Duration(milliseconds: 5000));
        expect(clock.positionMs, closeTo(15000, 1.0));
        expect(t.binding.transientCallbackCount, greaterThan(0));

        // Next frame ticks forward at normal 1.0x rate.
        await t.pump(const Duration(milliseconds: 16));
        expect(clock.positionMs, closeTo(15016, 1.0));
      },
    );
  });

  group('PlayButton seek and load reset accuracy', () {
    testWidgets('snaps immediately on forward, large backward, small backward, and paused seeks', (
      t,
    ) async {
      const durationMs = 60000;
      final (:progress, :clock) = createPlaybackClock(
        pos(10000, durationMs: durationMs, advancing: false),
      );

      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
      );

      progress.value = pos(10000, durationMs: durationMs);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(clock.value * durationMs, closeTo(10200, 1.0));

      // Large forward seek while playing.
      progress.value = pos(36000, durationMs: durationMs);
      expect(clock.value * durationMs, closeTo(36000, 0.01));
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.value * durationMs, closeTo(36100, 1.0));

      // Small backward seek while playing (-300 ms, smaller than 550 ms threshold).
      progress.value = pos(35700, durationMs: durationMs);
      expect(clock.value * durationMs, closeTo(35700, 0.01));
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.value * durationMs, closeTo(35800, 1.0));

      // Large backward seek while playing.
      progress.value = pos(2000, durationMs: durationMs);
      expect(clock.value * durationMs, closeTo(2000, 0.01));
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.value * durationMs, closeTo(2100, 1.0));

      // Restart to 0 near track start (even within 550 ms of playhead).
      progress.value = pos(250, durationMs: durationMs);
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.value * durationMs, closeTo(350, 1.0));
      progress.value = pos(0, durationMs: durationMs);
      expect(clock.value * durationMs, closeTo(0, 0.01));

      // Pause after coasting, settle paused sample, then seek both ways while paused.
      progress.value = pos(10000, durationMs: durationMs);
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      await t.pumpWidget(
        harness(progress: progress, clock: clock, playing: false, onPressed: () {}),
      );
      progress.value = pos(10120, durationMs: durationMs, advancing: false);
      expect(clock.value * durationMs, closeTo(10160, 1.0));

      // Backward seek while paused (below Media3's last paused sample 10120).
      progress.value = pos(9900, durationMs: durationMs, advancing: false);
      expect(clock.value * durationMs, closeTo(9900, 0.01));

      // Forward seek while paused.
      progress.value = pos(24000, durationMs: durationMs, advancing: false);
      expect(clock.value * durationMs, closeTo(24000, 0.01));
    });

    testWidgets(
      'resets accurately on null, invalid duration, loadId change, and loadId-less track switch',
      (t) async {
        final (:progress, :clock) = createPlaybackClock(
          pos(300, durationMs: 45000, loadId: 1, advancing: false),
        );

        await t.pumpWidget(
          harness(progress: progress, clock: clock, playing: true, onPressed: () {}),
        );

        progress.value = pos(300, durationMs: 45000, loadId: 1);
        await t.pump();
        await t.pump(const Duration(milliseconds: 120));
        expect(clock.value * 45000, closeTo(420, 1.0));

        // Direct loadId change without null gap, even within 550 ms of previous playhead.
        progress.value = pos(0, durationMs: 45000, loadId: 2);
        expect(clock.value, closeTo(0, 0.0001));
        await t.pump(const Duration(milliseconds: 100));
        expect(clock.value * 45000, closeTo(100, 1.0));

        // Direct loadId change to a nearby forward offset still snaps accurately.
        progress.value = pos(220, durationMs: 45000, loadId: 3);
        expect(clock.value * 45000, closeTo(220, 0.01));

        // Duration refinement on the same non-null loadId preserves millisecond position.
        await t.pump(const Duration(milliseconds: 100));
        expect(clock.value * 45000, closeTo(320, 1.0));
        progress.value = pos(320, durationMs: 90000, loadId: 3);
        expect(clock.value * 90000, closeTo(320, 1.0));

        // Clearing to null resets immediately and stops ticker.
        progress.value = null;
        await t.pump();
        expect(clock.value, 0.0);
        expect(t.binding.transientCallbackCount, 0);

        // Zero duration resets immediately and stops ticker.
        progress.value = pos(1000, durationMs: 45000, loadId: 4);
        await t.pump();
        await t.pump(const Duration(milliseconds: 60));
        expect(t.binding.transientCallbackCount, greaterThan(0));
        progress.value = pos(1000, durationMs: 0, loadId: 4);
        await t.pump();
        expect(clock.value, 0.0);
        expect(t.binding.transientCallbackCount, 0);

        // Without loadId, a duration change marks a new track and snaps immediately.
        progress.value = pos(100, durationMs: 10000, loadId: null);
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        expect(clock.value * 10000, closeTo(200, 1.0));
        progress.value = pos(0, durationMs: 60000, loadId: null);
        expect(clock.value, 0.0);

        progress.value = null;
        await t.pumpAndSettle();
      },
    );

    testWidgets(
      'reduced motion and progress notifier swap snap shared clock safely without build-phase errors',
      (t) async {
        const durationMs = 60000;
        final (:progress, :clock) = createPlaybackClock(
          pos(10000, durationMs: durationMs, advancing: false),
        );
        final progressB = ValueNotifier<Position?>(
          pos(30000, durationMs: durationMs, loadId: 2, advancing: false),
        );
        addTearDown(progressB.dispose);

        await t.pumpWidget(
          harness(
            progress: progress,
            clock: clock,
            playing: true,
            onPressed: () {},
            attachClockConsumer: true,
          ),
        );

        progress.value = pos(10000, durationMs: durationMs);
        await t.pump();
        await t.pump(const Duration(milliseconds: 200));
        expect(clock.value * durationMs, closeTo(10200, 1.0));

        // Enabling reduced motion mid-coast with a sibling ValueListenableBuilder(clock)
        // must not throw during build and snaps clock to exact sample fraction.
        await t.pumpWidget(
          harness(
            progress: progress,
            clock: clock,
            playing: true,
            onPressed: () {},
            disableAnimations: true,
            attachClockConsumer: true,
          ),
        );
        expect(t.takeException(), isNull);
        expect(clock.value * durationMs, closeTo(10000, 0.01));
        await t.pumpAndSettle();
        expect(t.binding.transientCallbackCount, 0);
        expect(clock.value * durationMs, closeTo(10000, 0.01));
        // Advancing reports snap directly with no ticker scheduled.
        progress.value = pos(10250, durationMs: durationMs);
        await t.pump();
        expect(t.binding.transientCallbackCount, 0);
        expect(clock.value * durationMs, closeTo(10250, 0.01));

        // Disabling reduced motion resumes smooth interpolation.
        await t.pumpWidget(
          harness(
            progress: progress,
            clock: clock,
            playing: true,
            onPressed: () {},
            disableAnimations: false,
            attachClockConsumer: true,
          ),
        );
        expect(t.takeException(), isNull);
        expect(t.binding.transientCallbackCount, greaterThan(0));
        await t.pump();
        await t.pump(const Duration(milliseconds: 48));
        expect(clock.value * durationMs, greaterThan(10250));

        // Swapping progress notifier snaps cleanly without build-phase error.
        await t.pumpWidget(
          harness(
            progress: progressB,
            clock: clock,
            playing: false,
            onPressed: () {},
            attachClockConsumer: true,
          ),
        );
        expect(t.takeException(), isNull);
        expect(clock.value * durationMs, closeTo(30000, 0.01));
        await t.pumpAndSettle();
        expect(t.binding.transientCallbackCount, 0);
        expect(clock.value * durationMs, closeTo(30000, 0.01));
      },
    );
  });
}
