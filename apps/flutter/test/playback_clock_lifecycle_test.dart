import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/scheduler.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';

void main() {
  const durationMs = 60000;

  Position pos(int positionMs, {bool advancing = true, int? loadId = 1}) => Position(
    loadId: loadId,
    positionMs: positionMs,
    durationMs: durationMs,
    advancing: advancing,
  );

  ({ValueNotifier<Position?> progress, PlaybackClock clock}) createClock(
    Position? initial, {
    bool active = true,
    bool reduced = false,
  }) {
    final progress = ValueNotifier<Position?>(initial);
    final clock = PlaybackClock(
      vsync: const TestVSync(),
      progress: progress,
      active: active,
      reduced: reduced,
    );
    addTearDown(() {
      clock.dispose();
      progress.dispose();
    });
    return (progress: progress, clock: clock);
  }

  void setLifecycle(WidgetTester t, AppLifecycleState state) =>
      t.binding.handleAppLifecycleStateChanged(state);

  group('app lifecycle', () {
    testWidgets('backgrounded app parks the coarse timer and ignores host samples', (t) async {
      // Registered first so it runs last: the clock is disposed before the
      // binding lifecycle state is restored for the next test in this file.
      addTearDown(() => setLifecycle(t, AppLifecycleState.resumed));
      final (:progress, :clock) = createClock(pos(15000));
      var notifications = 0;
      void onTick() {
        notifications++;
      }

      clock.addCoarseListener(onTick);
      addTearDown(() => clock.removeListener(onTick));

      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(clock.positionMs, greaterThan(15000));
      expect(notifications, greaterThan(0));
      expect(clock.isAdvancing, isTrue);

      // Backgrounding stops frame production but not Dart timers: without a
      // lifecycle-aware clock the 50 ms coarse timer keeps waking the isolate.
      setLifecycle(t, AppLifecycleState.paused);
      expect(clock.isAdvancing, isFalse);

      final parkedAt = clock.positionMs;
      final parkedNotifications = notifications;
      await t.pump(const Duration(milliseconds: 500));
      expect(clock.positionMs, closeTo(parkedAt, 0.01));
      expect(notifications, parkedNotifications);

      // Audio kept playing while backgrounded: host samples must not wake the
      // clock either; they are re-evaluated on resume.
      progress.value = pos(16000);
      await t.pump(const Duration(milliseconds: 500));
      expect(clock.positionMs, closeTo(parkedAt, 0.01));
      expect(notifications, parkedNotifications);
      expect(clock.isAdvancing, isFalse);
    });

    testWidgets('resume resyncs onto the latest host sample and restarts the coarse cadence', (
      t,
    ) async {
      addTearDown(() => setLifecycle(t, AppLifecycleState.resumed));
      final (:progress, :clock) = createClock(pos(15000));
      var notifications = 0;
      void onTick() {
        notifications++;
      }

      clock.addCoarseListener(onTick);
      addTearDown(() => clock.removeListener(onTick));

      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      setLifecycle(t, AppLifecycleState.paused);
      final parkedAt = clock.positionMs;
      final parkedNotifications = notifications;

      // The host position advances while the app is backgrounded.
      progress.value = pos(20000);
      await t.pump(const Duration(milliseconds: 400));
      expect(clock.positionMs, closeTo(parkedAt, 0.01));
      expect(notifications, parkedNotifications);

      setLifecycle(t, AppLifecycleState.resumed);
      expect(clock.positionMs, closeTo(20000, 0.01));
      expect(clock.isAdvancing, isTrue);
      expect(notifications, greaterThan(parkedNotifications));

      // The restarted timer advances from the resynced anchor, not from the
      // stale pre-background playhead.
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.positionMs, closeTo(20100, 1.0));
    });

    testWidgets('playback paused while backgrounded resyncs silently and stays parked on resume', (
      t,
    ) async {
      addTearDown(() => setLifecycle(t, AppLifecycleState.resumed));
      final (:progress, :clock) = createClock(pos(15000));
      var notifications = 0;
      void onTick() {
        notifications++;
      }

      clock.addCoarseListener(onTick);
      addTearDown(() => clock.removeListener(onTick));

      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      setLifecycle(t, AppLifecycleState.paused);
      final parkedAt = clock.positionMs;
      final parkedNotifications = notifications;

      // The user pauses from the lock screen while the app is backgrounded.
      progress.value = pos(16000, advancing: false);
      await t.pump(const Duration(milliseconds: 300));
      expect(clock.positionMs, closeTo(parkedAt, 0.01));
      expect(notifications, parkedNotifications);

      setLifecycle(t, AppLifecycleState.resumed);
      expect(clock.positionMs, closeTo(16000, 0.01));
      expect(clock.isAdvancing, isFalse);
      await t.pump(const Duration(milliseconds: 300));
      expect(clock.positionMs, closeTo(16000, 0.01));
      expect(clock.isAdvancing, isFalse);
    });

    testWidgets('reduced motion resume snaps to the latest sample without starting timers', (
      t,
    ) async {
      addTearDown(() => setLifecycle(t, AppLifecycleState.resumed));
      final (:progress, :clock) = createClock(pos(15000), reduced: true);
      var notifications = 0;
      void onTick() {
        notifications++;
      }

      clock.addCoarseListener(onTick);
      addTearDown(() => clock.removeListener(onTick));

      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(clock.positionMs, closeTo(15000, 0.01));
      expect(clock.isAdvancing, isFalse);
      expect(notifications, 0);

      setLifecycle(t, AppLifecycleState.paused);
      progress.value = pos(18000);
      await t.pump(const Duration(milliseconds: 300));
      expect(clock.positionMs, closeTo(15000, 0.01));
      expect(notifications, 0);

      setLifecycle(t, AppLifecycleState.resumed);
      expect(clock.positionMs, closeTo(18000, 0.01));
      expect(clock.isAdvancing, isFalse);
      await t.pump(const Duration(milliseconds: 300));
      expect(clock.positionMs, closeTo(18000, 0.01));
      expect(clock.isAdvancing, isFalse);
    });

    testWidgets('continuous listener ticker parks in background and resyncs on resume', (t) async {
      addTearDown(() => setLifecycle(t, AppLifecycleState.resumed));
      final (:progress, :clock) = createClock(pos(15000));
      void onTick() {}
      clock.addListener(onTick);
      addTearDown(() => clock.removeListener(onTick));

      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.positionMs, greaterThan(15000));
      expect(t.binding.transientCallbackCount, greaterThan(0));
      expect(clock.isAdvancing, isTrue);

      setLifecycle(t, AppLifecycleState.paused);
      expect(clock.isAdvancing, isFalse);
      expect(t.binding.transientCallbackCount, 0);
      final parkedAt = clock.positionMs;
      await t.pump(const Duration(milliseconds: 300));
      expect(clock.positionMs, closeTo(parkedAt, 0.01));

      progress.value = pos(22000);
      await t.pump(const Duration(milliseconds: 300));
      expect(clock.positionMs, closeTo(parkedAt, 0.01));

      setLifecycle(t, AppLifecycleState.resumed);
      expect(clock.positionMs, closeTo(22000, 0.01));
      expect(clock.isAdvancing, isTrue);
      // The first frame after restart re-bases the ticker at zero elapsed.
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.positionMs, closeTo(22100, 2.0));
    });

    testWidgets('track change while backgrounded resyncs onto the new load on resume', (t) async {
      addTearDown(() => setLifecycle(t, AppLifecycleState.resumed));
      final (:progress, :clock) = createClock(pos(15000));
      void onTick() {}
      clock.addCoarseListener(onTick);
      addTearDown(() => clock.removeListener(onTick));

      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      setLifecycle(t, AppLifecycleState.paused);
      final parkedAt = clock.positionMs;

      progress.value = pos(3000, loadId: 2);
      await t.pump(const Duration(milliseconds: 300));
      expect(clock.positionMs, closeTo(parkedAt, 0.01));

      setLifecycle(t, AppLifecycleState.resumed);
      expect(clock.positionMs, closeTo(3000, 0.01));
      expect(clock.isAdvancing, isTrue);
      await t.pump(const Duration(milliseconds: 100));
      expect(clock.positionMs, closeTo(3100, 1.0));
    });

    testWidgets('hidden and detached park the clock; inactive keeps it running', (t) async {
      addTearDown(() => setLifecycle(t, AppLifecycleState.resumed));
      final clock = createClock(pos(15000)).clock;
      void onTick() {}
      clock.addCoarseListener(onTick);
      addTearDown(() => clock.removeListener(onTick));
      await t.pump();

      for (final state in [AppLifecycleState.hidden, AppLifecycleState.detached]) {
        setLifecycle(t, state);
        expect(clock.isAdvancing, isFalse, reason: '$state parks the clock');
        setLifecycle(t, AppLifecycleState.resumed);
        expect(clock.isAdvancing, isTrue, reason: 'resume restarts after $state');
      }

      setLifecycle(t, AppLifecycleState.inactive);
      expect(clock.isAdvancing, isTrue, reason: 'inactive keeps the clock running');
      final before = clock.positionMs;
      await t.pump(const Duration(milliseconds: 120));
      expect(clock.positionMs, greaterThan(before));
    });
  });
}
