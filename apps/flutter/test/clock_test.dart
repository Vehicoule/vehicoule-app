import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker, TickerCallback, TickerProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/timeline.dart';

import 'playback_clock_test_support.dart';
import 'timeline_test.dart' show paintedFraction;

void main() {
  const durationMs = 60000;
  final slider = find.byType(Slider);

  Position pos(
    int positionMs, {
    int duration = durationMs,
    bool advancing = true,
    int? loadId = 1,
  }) =>
      Position(loadId: loadId, positionMs: positionMs, durationMs: duration, advancing: advancing);

  Widget harness({
    required ValueListenable<Position?> progress,
    required PlaybackClock clock,
    required ValueChanged<int> onSeek,
    bool playing = true,
    bool disableAnimations = false,
  }) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.dark),
      supportedLocales: const [Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(size: const Size(400, 890), disableAnimations: disableAnimations),
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PlayButton(playing: playing, clock: clock, progress: progress, onPressed: () {}),
                  ValueListenableBuilder<Position?>(
                    valueListenable: progress,
                    builder: (_, current, _) => PlaybackTimeline(
                      key: ValueKey('track'),
                      sample: current,
                      clock: clock,
                      onSeek: acceptSeeks(onSeek),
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
      ),
    );
  }

  double sliderMs(WidgetTester t) => paintedFraction(t) * durationMs;

  testWidgets('only a listened clock schedules frames and resumes from the latest poll', (t) async {
    final (:progress, :clock) = createPlaybackClock(pos(15000), active: true);
    void first() {}
    void second() {}
    expect(t.binding.transientCallbackCount, 0);
    clock.addListener(first);
    clock.addListener(second);
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(clock.positionMs, 15050);
    clock.removeListener(first);
    expect(t.binding.transientCallbackCount, 1);
    clock.removeListener(second);
    expect(t.binding.transientCallbackCount, 0);
    progress.value = pos(15500);
    await t.pump(const Duration(milliseconds: 500));
    expect(t.binding.transientCallbackCount, 0);
    expect(clock.positionMs, 15500);
    clock.addListener(first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(clock.positionMs, 15550);
    clock.removeListener(first);
    expect(t.binding.transientCallbackCount, 0);
  });

  for (final start in [550, 800]) {
    testWidgets('short seek from $start to 1250 snaps to the paused poll at 800', (t) async {
      final (:progress, :clock) = createPlaybackClock(pos(start), active: true);
      clock.addListener(() {});
      PlaybackSeek(clock, 1250).admit();
      await t.pump();
      progress.value = pos(800);
      expect(clock.positionMs, 1250);
      progress.value = pos(800, advancing: false);
      expect(clock.positionMs, 800);
      expect(clock.hasPendingSeek, isFalse);
      expect(t.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('natural polls near a short forward seek do not fence a rejection', (t) async {
    final (:progress, :clock) = createPlaybackClock(pos(15000), active: true);
    clock.addListener(() {});
    final seek = PlaybackSeek(clock, 15300)..admit();
    await t.pump();
    for (final ms in [15250, 15500]) {
      await t.pump(const Duration(milliseconds: 250));
      progress.value = pos(ms);
    }
    expect(clock.hasPendingSeek, isFalse);
    expect(seek.reject(), isTrue);
    expect(clock.positionMs, 15500);
    expect(seek.reject(), isFalse);
  });

  testWidgets('a stationary seek report wins even before the pause event', (t) async {
    final progress = RawPositionNotifier(pos(15000));
    final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
    addTearDown(() {
      clock.dispose();
      progress.dispose();
    });
    PlaybackSeek(clock, 30000).admit();
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    progress.emit(pos(29800, advancing: false));
    expect(clock.value * durationMs, closeTo(29800, .01));
    clock.update(active: false);
    await t.pump(const Duration(seconds: 1));
    expect(clock.value * durationMs, closeTo(29800, .01));
  });

  testWidgets('paused seek inside coasted interval confirms accurately on ring and slider', (
    t,
  ) async {
    final progress = RawPositionNotifier(pos(15000));
    final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
    final seeks = <int>[];
    addTearDown(() {
      clock.dispose();
      progress.dispose();
    });

    await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add, playing: true));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(clock.value * durationMs, closeTo(15300, 1.0));
    expect(sliderMs(t), closeTo(15300, 1.0));

    // Pause with stale 15 s sample: visual playhead holds at 15.3 s.
    progress.emit(pos(15000, advancing: false));
    clock.update(active: false);
    await t.pumpWidget(
      harness(progress: progress, clock: clock, onSeek: seeks.add, playing: false),
    );
    expect(clock.value * durationMs, closeTo(15300, 1.0));
    expect(sliderMs(t), closeTo(15300, 1.0));

    // User commits a paused seek to 15.1 s (inside [15.0 s, 15.3 s]).
    final s = t.widget<Slider>(slider);
    s.onChangeStart!(15300 / durationMs);
    s.onChanged!(15100 / durationMs);
    s.onChangeEnd!(15100 / durationMs);
    await t.pump();

    expect(seeks, [15100]);
    expect(clock.hasPendingSeek, isTrue);
    expect(clock.value * durationMs, closeTo(15100, 0.5));
    expect(sliderMs(t), closeTo(15100, 0.5));

    // Stale duplicate 15 s sample before confirmation must not pull back to 15 s.
    progress.emit(pos(15000, advancing: false));
    await t.pump();
    expect(clock.hasPendingSeek, isTrue);
    expect(clock.value * durationMs, closeTo(15100, 0.5));
    expect(sliderMs(t), closeTo(15100, 0.5));

    // Confirmed 15.1 s paused sample settles at 15.1 s instead of staying at 15.3 s.
    progress.emit(pos(15100, advancing: false));
    await t.pump();
    expect(clock.hasPendingSeek, isFalse);
    expect(clock.value * durationMs, closeTo(15100, 0.01));
    expect(sliderMs(t), closeTo(15100, 0.01));

    // Seeking back to the stale sample position (15.0 s) from a coasted paused
    // position (15.3 s) is not skipped as a no-op.
    progress.emit(pos(15000, advancing: true));
    clock.update(active: true);
    await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add, playing: true));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    progress.emit(pos(15000, advancing: false));
    clock.update(active: false);
    await t.pumpWidget(
      harness(progress: progress, clock: clock, onSeek: seeks.add, playing: false),
    );
    expect(clock.value * durationMs, closeTo(15300, 1.0));

    final s2 = t.widget<Slider>(slider);
    s2.onChangeStart!(15300 / durationMs);
    s2.onChanged!(15000 / durationMs);
    s2.onChangeEnd!(15000 / durationMs);
    await t.pump();
    expect(seeks, [15100, 15000]);
    expect(clock.value * durationMs, closeTo(15000, 0.5));
    expect(sliderMs(t), closeTo(15000, 0.5));
    await t.pump(const Duration(seconds: 1));
    expect(clock.value * durationMs, closeTo(15000, 0.5));
  });

  testWidgets('cancelling a second press during phase correction never drops displayed position', (
    t,
  ) async {
    final (:progress, :clock) = createPlaybackClock(pos(15000), active: true);
    final seeks = <int>[];

    await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add, playing: true));
    await t.pump();

    // Commit a 30 s seek, coast 100 ms to 30.1 s, confirm at 29.7 s (-400 ms phase error).
    final s = t.widget<Slider>(slider);
    s.onChangeStart!(.25);
    s.onChanged!(.5);
    s.onChangeEnd!(.5);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(sliderMs(t), closeTo(30100, 1.0));

    progress.value = pos(29700);
    await t.pump();
    final beforePress = sliderMs(t);
    expect(beforePress, closeTo(30100, 1.0));

    // Start a second press on the slider, wait 120 ms while host reports 29.82 s, then cancel.
    final g = await t.startGesture(t.getCenter(slider));
    await t.pump();
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    progress.value = pos(29820);
    await g.cancel();
    await t.pump();

    final afterCancel = sliderMs(t);
    expect(seeks, [30000]);
    // Visual clock kept easing forward at 0.85x (~30202 ms) instead of dropping to 29820 ms.
    expect(afterCancel, greaterThan(beforePress + 80));
    expect(clock.value * durationMs, closeTo(afterCancel, 0.01));

    // Subsequent frames maintain [0.85x, 1.15x] cadence.
    var prev = afterCancel;
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final now = sliderMs(t);
      expect(now - prev, inInclusiveRange(16 * 0.85 - 0.1, 16 * 1.15 + 0.1));
      prev = now;
    }

    clock.update(active: false);
    await t.pumpAndSettle();
  });

  testWidgets('cancelling a second press while a seek is still pending preserves pending seek', (
    t,
  ) async {
    final (:progress, :clock) = createPlaybackClock(pos(15000), active: true);
    final seeks = <int>[];

    await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add, playing: true));
    await t.pump();

    final s = t.widget<Slider>(slider);
    s.onChangeStart!(.25);
    s.onChanged!(35000 / durationMs);
    s.onChangeEnd!(35000 / durationMs);
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    // Start and cancel a second press before confirmation arrives.
    final g = await t.startGesture(t.getCenter(slider));
    await t.pump(const Duration(milliseconds: 50));
    progress.value = pos(15100); // Stale sample while pending.
    await g.cancel();
    await t.pump();

    expect(seeks, [35000]);
    expect(clock.hasPendingSeek, isTrue);
    expect(sliderMs(t), closeTo(35100, 2.0));

    // Late confirmation settles cleanly.
    progress.value = pos(35080);
    await t.pump();
    expect(clock.hasPendingSeek, isFalse);
    expect(sliderMs(t), closeTo(35100, 2.0));

    clock.update(active: false);
    await t.pumpAndSettle();
  });

  testWidgets('near seeks preserve smooth cadence and far seeks ignore stale reports', (t) async {
    for (final (target, expectedMinDelta, expectedMaxDelta) in [
      (15300, 80.0, 92.0), // eases at 0.85x
      (14700, 108.0, 120.0), // eases at 1.15x
      (5000, 98.0, 102.0), // ignores stale 15.1 s, coasts at 1.0x
    ]) {
      final progress = ValueNotifier<Position?>(pos(15000));
      final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
      final seeks = <int>[];

      await t.pumpWidget(
        harness(progress: progress, clock: clock, onSeek: seeks.add, playing: true),
      );
      await t.pump();

      final s = t.widget<Slider>(slider);
      s.onChangeStart!(.25);
      s.onChanged!(target / durationMs);
      s.onChangeEnd!(target / durationMs);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));

      progress.value = pos(15100);
      await t.pump();
      final at100 = sliderMs(t);
      expect(at100, closeTo(target + 100, 2.0), reason: 'target $target at 100 ms');

      await t.pump(const Duration(milliseconds: 100));
      final at200 = sliderMs(t);
      expect(
        at200 - at100,
        inInclusiveRange(expectedMinDelta, expectedMaxDelta),
        reason: 'target $target delta over 100..200 ms',
      );

      clock.dispose();
      progress.dispose();
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('unconfirmed seek times out cleanly in both paused and advancing states', (t) async {
    final (:progress, :clock) = createPlaybackClock(pos(15000, advancing: false));
    final seeks = <int>[];

    await t.pumpWidget(
      harness(progress: progress, clock: clock, onSeek: seeks.add, playing: false),
    );
    expect(find.text('0:15'), findsOneWidget);

    // Paused seek updates slider, ring, and elapsed label, then reverts after 900 ms.
    final s = t.widget<Slider>(slider);
    s.onChangeStart!(.25);
    s.onChanged!(.5);
    s.onChangeEnd!(.5);
    await t.pump();
    expect(find.text('0:30'), findsOneWidget);
    expect(clock.value, closeTo(0.5, 1e-6));

    await t.pump(const Duration(milliseconds: 950));
    expect(clock.hasPendingSeek, isFalse);
    expect(clock.value, closeTo(0.25, 1e-6));
    expect(sliderMs(t), closeTo(15000, 0.5));
    expect(find.text('0:15'), findsOneWidget);
    expect(t.binding.transientCallbackCount, 0);

    // Advancing seek that never confirms reverts to latest host report and keeps ticking.
    progress.value = pos(15000, advancing: true);
    clock.update(active: true);
    await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add, playing: true));
    await t.pump();

    final s2 = t.widget<Slider>(slider);
    s2.onChangeStart!(.25);
    s2.onChanged!(40000 / durationMs);
    s2.onChangeEnd!(40000 / durationMs);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    progress.value = pos(15300, advancing: true);
    await t.pump(const Duration(milliseconds: 300));
    progress.value = pos(15600, advancing: true);
    await t.pump(const Duration(milliseconds: 350));

    expect(clock.hasPendingSeek, isFalse);
    expect(clock.value * durationMs, closeTo(15600, 60));

    clock.update(active: false);
    await t.pumpAndSettle();
  });

  testWidgets('wavy track, reduced motion, and load reset behave consistently', (t) async {
    final (:progress, :clock) = createPlaybackClock(
      pos(15000, advancing: true, loadId: 1),
      active: true,
    );
    final seeks = <int>[];

    // Advancing with motion enabled renders the wavy active track path.
    await t.pumpWidget(harness(progress: progress, clock: clock, onSeek: seeks.add, playing: true));
    await t.pump(const Duration(milliseconds: 250));
    expect(SliderTheme.of(t.element(slider)).trackShape, isA<GappedSliderTrackShape>());
    expect(slider, paints..path());

    // Reduced motion flattens the wave, stops tickers, and snaps committed seeks without coasting.
    clock.update(reduced: true);
    await t.pumpWidget(
      harness(
        progress: progress,
        clock: clock,
        onSeek: seeks.add,
        playing: true,
        disableAnimations: true,
      ),
    );
    await t.pumpAndSettle();
    expect(SliderTheme.of(t.element(slider)).trackShape, isA<GappedSliderTrackShape>());
    expect(slider, isNot(paints..path()));
    expect(slider, paints..line());
    expect(t.binding.transientCallbackCount, 0);

    final s = t.widget<Slider>(slider);
    s.onChangeStart!(.25);
    s.onChanged!(.5);
    s.onChangeEnd!(.5);
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(t.binding.transientCallbackCount, 0);
    expect(clock.value * durationMs, closeTo(30000, 0.5));

    // New loadId clears pending seek immediately and snaps to the new load position.
    progress.value = pos(1000, advancing: false, loadId: 2);
    await t.pump();
    expect(clock.hasPendingSeek, isFalse);
    expect(clock.value * durationMs, closeTo(1000, 0.5));
    expect(sliderMs(t), closeTo(1000, 0.5));

    // Clearing to null resets cleanly.
    progress.value = null;
    await t.pump();
    expect(clock.value, 0.0);
    expect(clock.positionMs, 0.0);
  });

  testWidgets(
    'same-load duration refinement updates stalled clock and preserves active slider drag',
    (t) async {
      final progress = RawPositionNotifier(pos(15000));
      final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: true);
      final seeks = <int>[];
      addTearDown(() {
        clock.dispose();
        progress.dispose();
      });

      await t.pumpWidget(
        harness(progress: progress, clock: clock, onSeek: seeks.add, playing: true),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 750));
      expect(t.binding.transientCallbackCount, 0);
      expect(clock.positionMs, closeTo(15700, 1.0));
      expect(paintedFraction(t), closeTo(15700 / 60000, 1e-4));

      // Stalled duplicate refines duration on ring clock and slider without restarting ticker.
      progress.emit(pos(15000, duration: 90000));
      await t.pump();
      expect(t.binding.transientCallbackCount, 0);
      expect(clock.positionMs, closeTo(15700, 1.0));
      expect(clock.value, closeTo(15700 / 90000, 1e-4));
      expect(paintedFraction(t), closeTo(15700 / 90000, 1e-4));

      // Active drag survives further duration refinement on the same load and commits once.
      final g = await t.startGesture(t.getCenter(slider));
      await t.pump();
      await t.pump(const Duration(milliseconds: 180));
      await g.moveBy(const Offset(50, 0));
      await t.pump();
      final preview = t.widget<Slider>(slider).value;

      progress.emit(pos(15000, duration: 120000));
      await t.pump();
      expect(t.widget<Slider>(slider).value, preview);
      expect(find.text('2:00'), findsOneWidget);

      await g.up();
      await t.pump();
      expect(seeks, [(preview * 120000).round()]);
      expect(clock.hasPendingSeek, isTrue);
      expect(clock.positionMs, closeTo(seeks.single, 0.5));

      clock.update(active: false);
      await t.pumpAndSettle();
    },
  );

  group('coarse listener cadence', () {
    testWidgets('coarse-only listeners advance on a timer with zero VSYNC tickers', (t) async {
      final (:progress, :clock) = createPlaybackClock(pos(15000), active: true);
      void coarseListener() {}
      clock.addCoarseListener(coarseListener);
      addTearDown(() => clock.removeListener(coarseListener));

      // No VSYNC ticker should be scheduled — the coarse timer drives updates.
      await t.pump();
      expect(t.binding.transientCallbackCount, 0);

      // The clock still advances via the 50 ms coarse timer.
      final before = clock.positionMs;
      await t.pump(const Duration(milliseconds: 120));
      expect(clock.positionMs, greaterThan(before));
      expect(t.binding.transientCallbackCount, 0);

      // Adding a continuous listener switches to the VSYNC ticker.
      void continuousListener() {}
      clock.addListener(continuousListener);
      addTearDown(() => clock.removeListener(continuousListener));
      await t.pump();
      expect(t.binding.transientCallbackCount, greaterThan(0));

      // Removing the continuous listener switches back to the coarse timer.
      clock.removeListener(continuousListener);
      await t.pump();
      expect(t.binding.transientCallbackCount, 0);
      final beforeCoarse = clock.positionMs;
      await t.pump(const Duration(milliseconds: 120));
      expect(clock.positionMs, greaterThan(beforeCoarse));
    });

    testWidgets('coarse timer advances position at the expected cadence', (t) async {
      final (:progress, :clock) = createPlaybackClock(pos(15000), active: true);
      void coarseListener() {}
      clock.addCoarseListener(coarseListener);
      addTearDown(() => clock.removeListener(coarseListener));
      await t.pump();

      final start = clock.positionMs;
      // 200 ms = 4 coarse timer fires at 50 ms each.
      await t.pump(const Duration(milliseconds: 200));
      final elapsed = clock.positionMs - start;
      // Allow ±1 timer interval of tolerance for pump alignment.
      expect(elapsed, inInclusiveRange(150, 250));
      expect(t.binding.transientCallbackCount, 0);
    });

    testWidgets('coarse timer stops on pause and stall', (t) async {
      final (:progress, :clock) = createPlaybackClock(pos(15000), active: true);
      void coarseListener() {}
      clock.addCoarseListener(coarseListener);
      addTearDown(() => clock.removeListener(coarseListener));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      final advancing = clock.positionMs;
      expect(advancing, greaterThan(15000));

      // Pause stops the coarse timer.
      clock.update(active: false);
      await t.pump();
      final paused = clock.positionMs;
      await t.pump(const Duration(milliseconds: 200));
      expect(clock.positionMs, closeTo(paused, 0.01));
      expect(t.binding.transientCallbackCount, 0);
    });

    testWidgets('coarse timer seeks snap immediately and confirm correctly', (t) async {
      final (:progress, :clock) = createPlaybackClock(pos(15000), active: true);
      void coarseListener() {}
      clock.addCoarseListener(coarseListener);
      addTearDown(() => clock.removeListener(coarseListener));
      await t.pump();

      // Seek snaps immediately even in coarse mode.
      PlaybackSeek(clock, 30000).admit();
      expect(clock.positionMs, closeTo(30000, 0.01));
      expect(clock.hasPendingSeek, isTrue);

      // Host confirms the seek.
      progress.value = pos(30050);
      await t.pump();
      expect(clock.hasPendingSeek, isFalse);
      expect(clock.positionMs, closeTo(30050, 60));
    });

    testWidgets('coarse timer never advances while the ticker is muted', (t) async {
      final progress = ValueNotifier<Position?>(pos(15000));
      final vsync = _MuteControlVSync();
      final clock = PlaybackClock(vsync: vsync, progress: progress, active: true);
      addTearDown(() {
        clock.dispose();
        progress.dispose();
      });
      void coarseListener() {}
      clock.addCoarseListener(coarseListener);
      addTearDown(() => clock.removeListener(coarseListener));
      await t.pump();

      // Unmuted: the coarse timer advances the clock.
      final before = clock.positionMs;
      await t.pump(const Duration(milliseconds: 120));
      expect(clock.positionMs, greaterThan(before));

      // Muted: the coarse timer must not advance, matching VSYNC ticker behavior.
      vsync.setMuted(true);
      final mutedAt = clock.positionMs;
      await t.pump(const Duration(milliseconds: 200));
      expect(clock.positionMs, closeTo(mutedAt, 0.01));

      // Unmuted again: advancing resumes.
      vsync.setMuted(false);
      await t.pump(const Duration(milliseconds: 120));
      expect(clock.positionMs, greaterThan(mutedAt));
    });
  });
}

/// A [TickerProvider] whose ticker's [Ticker.muted] can be toggled by tests,
/// simulating [TickerMode] changes for the coarse-timer mute safety check.
class _MuteControlVSync implements TickerProvider {
  Ticker? _ticker;

  @override
  Ticker createTicker(TickerCallback onTick) {
    _ticker = Ticker(onTick);
    return _ticker!;
  }

  void setMuted(bool muted) {
    _ticker?.muted = muted;
  }
}
