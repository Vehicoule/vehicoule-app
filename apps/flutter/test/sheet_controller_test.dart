import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/sheet_controller.dart';

({PlayerSheetController controller, ScrollController queueScroll}) _createController(
  WidgetTester t, {
  int maxDetent = 2,
  bool Function()? isMounted,
  bool Function()? isReduced,
}) {
  final queueScroll = ScrollController();
  final controller = PlayerSheetController(
    vsync: t,
    maxDetent: maxDetent,
    queueScroll: queueScroll,
    isMounted: isMounted ?? () => true,
    isReduced: isReduced ?? () => false,
  );
  controller.updateMetrics(
    hasTrack: true,
    distance: 600,
    range: 240,
    maxDetent: maxDetent,
    canShowLyrics: true,
    hasQueue: true,
  );
  addTearDown(() {
    controller.dispose();
    queueScroll.dispose();
  });
  return (controller: controller, queueScroll: queueScroll);
}

Future<void> _mountQueueList(
  WidgetTester t, {
  required PlayerSheetController controller,
  required ScrollController queueScroll,
  FocusNode? externalFocus,
}) async {
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            if (externalFocus != null)
              Focus(focusNode: externalFocus, child: const SizedBox(width: 48, height: 48)),
            Focus(
              focusNode: controller.sheetFocus,
              child: Column(
                children: [
                  SizedBox(
                    width: 300,
                    height: 80,
                    child: controller.wrapSheetGesture(
                      owner: SheetDragSurface.sheet,
                      child: const SizedBox.expand(key: ValueKey('sheet-drag-surface')),
                    ),
                  ),
                  SizedBox(
                    width: 300,
                    height: 200,
                    child: ListView.builder(
                      controller: queueScroll,
                      itemCount: 30,
                      itemExtent: 48,
                      itemBuilder: (_, i) => Text('Track $i'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await t.pump();
}

void main() {
  for (final rejected in [false, true]) {
    testWidgets('a jittering pointer cannot steal the winning drag (rejected=$rejected)', (
      t,
    ) async {
      final (:controller, queueScroll: _) = _createController(t);
      await t.pumpWidget(
        MaterialApp(
          home: Listener(
            onPointerDown: controller.onPointerDown,
            onPointerCancel: controller.endBodyPull,
            onPointerUp: controller.endBodyPull,
            child: controller.wrapSheetGesture(
              owner: .queue,
              child: Row(
                children: [
                  for (var i = 0; i < 2; i++)
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragUpdate: (_) {},
                        onTap: () {},
                        child: const SizedBox.expand(),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      final jitter = await t.startGesture(const Offset(100, 300));
      for (var i = 0; i < 4; i++) {
        await jitter.moveBy(const Offset(0, 7));
        await jitter.moveBy(const Offset(0, -7));
      }
      if (rejected) await jitter.moveBy(const Offset(50, 0));
      final winner = await t.startGesture(const Offset(600, 300));
      await winner.moveBy(const Offset(0, -30));
      await t.pump();
      expect(controller.draggingQueue, isTrue);
      await jitter.up();
      await winner.moveBy(const Offset(0, -120));
      await t.pump();
      expect(controller.motion.value, closeTo(.2, .001));
      await winner.cancel();
      await t.pumpAndSettle();
      expect(controller.dragging, isFalse);
      expect(controller.motion.value, 0);
    });
  }

  testWidgets('losing lyrics clearance resets the blend and clamps an empty queue', (t) async {
    final (:controller, :queueScroll) = _createController(t, isReduced: () => true);
    await _mountQueueList(t, controller: controller, queueScroll: queueScroll);
    void update({required bool queue, required bool lyrics}) => controller.updateMetrics(
      hasTrack: true,
      distance: 600,
      range: 240,
      maxDetent: queue || lyrics ? 2 : 1,
      canShowLyrics: lyrics,
      hasQueue: queue,
    );
    controller.openDetail(true);
    expect(controller.lyricsBlend, 1);
    update(queue: true, lyrics: false);
    expect(controller.lyrics, isFalse);
    expect(controller.lyricsBlend, 0);
    expect(controller.detailPane, DetailPane.queue);
    controller.openDetail(true);
    expect(controller.lyrics, isFalse);
    update(queue: false, lyrics: true);
    expect(controller.motion.value, 1);
    expect(controller.target, 1);
    controller.openDetail(true);
    expect(controller.lyricsBlend, 1);
    update(queue: false, lyrics: false);
    expect(controller.target, 1);
    expect(controller.motion.value, 1);
    expect(controller.lyricsBlend, 0);
    expect(controller.lyrics, isFalse);
  });

  group('PlaybackSeek.admitted', () {
    testWidgets('is false before admit and true after admit on a valid clock', (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 10000, durationMs: 60000, advancing: false, loadId: 1),
      );
      addTearDown(progress.dispose);
      final clock = PlaybackClock(vsync: t, progress: progress, active: true, trackId: 't-1');
      addTearDown(clock.dispose);

      final seek = PlaybackSeek(clock, 25000);
      expect(seek.admitted, isFalse);

      seek.admit();
      expect(seek.admitted, isTrue);
      expect(clock.hasPendingSeek, isTrue);
      expect(clock.positionMs, 25000);

      // Repeat admit() is idempotent and preserves admission state without re-triggering _seek.
      await t.pump(const Duration(milliseconds: 200));
      seek.admit();
      expect(seek.admitted, isTrue);
      expect(clock.hasPendingSeek, isTrue);
    });

    testWidgets('remains false when clock has zero duration or null sample', (t) async {
      final zeroProgress = ValueNotifier<Position?>(
        Position(positionMs: 0, durationMs: 0, advancing: false, loadId: 1),
      );
      addTearDown(zeroProgress.dispose);
      final zeroClock = PlaybackClock(vsync: t, progress: zeroProgress, active: true);
      addTearDown(zeroClock.dispose);

      final seekZero = PlaybackSeek(zeroClock, 5000);
      expect(seekZero.admitted, isFalse);
      seekZero.admit();
      expect(seekZero.admitted, isFalse);
      expect(zeroClock.hasPendingSeek, isFalse);

      final nullProgress = ValueNotifier<Position?>(null);
      addTearDown(nullProgress.dispose);
      final nullClock = PlaybackClock(vsync: t, progress: nullProgress, active: true);
      addTearDown(nullClock.dispose);

      final seekNull = PlaybackSeek(nullClock, 5000);
      seekNull.admit();
      expect(seekNull.admitted, isFalse);
      expect(nullClock.hasPendingSeek, isFalse);
    });

    testWidgets('remains false when clock is disposed', (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 10000, durationMs: 60000, advancing: false, loadId: 1),
      );
      addTearDown(progress.dispose);
      final clock = PlaybackClock(vsync: t, progress: progress, active: true);
      clock.dispose();

      final seek = PlaybackSeek(clock, 30000);
      expect(seek.admitted, isFalse);
      seek.admit();
      expect(seek.admitted, isFalse);
    });

    testWidgets('is true before synchronous listener notification and ignores re-entrant admit', (
      t,
    ) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 10000, durationMs: 60000, advancing: false, loadId: 1),
      );
      addTearDown(progress.dispose);
      final clock = PlaybackClock(vsync: t, progress: progress, active: true, trackId: 't-1');
      addTearDown(clock.dispose);

      final first = PlaybackSeek(clock, 25000);
      final second = PlaybackSeek(clock, 45000);
      bool? observedAdmitted;
      var listenerCalls = 0;

      clock.addListener(() {
        listenerCalls += 1;
        if (listenerCalls == 1) {
          observedAdmitted = first.admitted;
          second.admit();
          // Re-entrant admit on the first seek must not replace the newer seek.
          first.admit();
        }
      });

      first.admit();
      expect(observedAdmitted, isTrue);
      expect(first.admitted, isTrue);
      expect(second.admitted, isTrue);
      expect(clock.positionMs, 45000);
      expect(first.reject(), isFalse);
      expect(second.reject(), isTrue);
    });
  });

  group('PlayerSheetController transitions', () {
    testWidgets(
      'animated transition table: collapsed -> expanded -> queue -> lyrics -> expanded -> collapsed',
      (t) async {
        final (:controller, :queueScroll) = _createController(t);
        await _mountQueueList(t, controller: controller, queueScroll: queueScroll);

        // Initial: collapsed / queue.
        expect(controller.detent, SheetDetent.collapsed);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.target, 0);
        expect(controller.lyrics, isFalse);
        expect(controller.isOpen, isFalse);
        expect(controller.rowsSettled, isTrue);

        // collapsed -> expanded.
        controller.settle(1);
        expect(controller.detent, SheetDetent.expanded);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.isOpen, isTrue);
        expect(controller.motion.isAnimating, isTrue);
        await t.pumpAndSettle();
        expect(controller.motion.value, 1.0);
        expect(controller.detailMode.value, 0.0);
        expect(controller.rowsSettled, isTrue);

        // expanded -> detail (queue).
        controller.openDetail(false);
        expect(controller.detent, SheetDetent.detail);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.lyrics, isFalse);
        await t.pumpAndSettle();
        expect(controller.motion.value, 2.0);
        expect(controller.detailMode.value, 0.0);
        expect(controller.lyricsDocked, isFalse);
        expect(controller.rowsSettled, isTrue);

        // queue -> lyrics.
        controller.openDetail(true);
        expect(controller.detent, SheetDetent.detail);
        expect(controller.detailPane, DetailPane.lyrics);
        expect(controller.lyrics, isTrue);
        await t.pumpAndSettle();
        expect(controller.motion.value, 2.0);
        expect(controller.detailMode.value, 1.0);
        expect(controller.lyricsBlend, 1.0);
        expect(controller.lyricsDocked, isTrue);
        expect(controller.rowsSettled, isTrue);

        // lyrics -> expanded.
        controller.settle(1);
        expect(controller.detent, SheetDetent.expanded);
        expect(controller.motion.isAnimating, isTrue);
        await t.pumpAndSettle();
        expect(controller.motion.value, 1.0);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.lyrics, isFalse);
        expect(controller.detailMode.value, 0.0);
        expect(controller.rowsSettled, isTrue);

        // expanded -> collapsed.
        controller.settle(0);
        expect(controller.detent, SheetDetent.collapsed);
        expect(controller.detailPane, DetailPane.queue);
        await t.pumpAndSettle();
        expect(controller.motion.value, 0.0);
        expect(controller.isOpen, isFalse);
        expect(controller.rowsSettled, isTrue);
      },
    );

    testWidgets(
      'reduced-motion transitions snap immediately and syncReducedMotion settles in-flight springs',
      (t) async {
        var reduced = true;
        final (:controller, :queueScroll) = _createController(t, isReduced: () => reduced);
        await _mountQueueList(t, controller: controller, queueScroll: queueScroll);

        // collapsed -> expanded.
        controller.settle(1);
        expect(controller.detent, SheetDetent.expanded);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.motion.value, 1.0);
        expect(controller.motion.isAnimating, isFalse);
        expect(controller.rowsSettled, isTrue);

        // expanded -> queue.
        controller.openDetail(false);
        expect(controller.detent, SheetDetent.detail);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.motion.value, 2.0);
        expect(controller.detailMode.value, 0.0);
        expect(controller.motion.isAnimating, isFalse);

        // queue -> lyrics resets queueScroll immediately under reduced motion.
        queueScroll.jumpTo(144);
        controller.openDetail(true);
        expect(controller.detent, SheetDetent.detail);
        expect(controller.detailPane, DetailPane.lyrics);
        expect(controller.motion.value, 2.0);
        expect(controller.detailMode.value, 1.0);
        expect(controller.detailMode.isAnimating, isFalse);
        expect(queueScroll.offset, 0.0);

        // lyrics -> expanded.
        controller.settle(1);
        expect(controller.detent, SheetDetent.expanded);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.motion.value, 1.0);
        expect(controller.detailMode.value, 0.0);

        // expanded -> collapsed.
        controller.settle(0);
        expect(controller.detent, SheetDetent.collapsed);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.motion.value, 0.0);
        expect(controller.isOpen, isFalse);

        // Toggling reduced motion mid-flight snaps active animations via syncReducedMotion().
        reduced = false;
        controller.openDetail(true);
        await t.pump(const Duration(milliseconds: 50));
        expect(controller.motion.isAnimating, isTrue);

        reduced = true;
        controller.syncReducedMotion();
        expect(controller.motion.isAnimating, isFalse);
        expect(controller.detailMode.isAnimating, isFalse);
        expect(controller.motion.value, 2.0);
        expect(controller.detailMode.value, 1.0);
      },
    );

    testWidgets(
      'openDetail(true) from settled queue animates detailMode without kicking motion and resets queueScroll only once settled',
      (t) async {
        final (:controller, :queueScroll) = _createController(t);
        await _mountQueueList(t, controller: controller, queueScroll: queueScroll);

        controller.openDetail(false);
        await t.pumpAndSettle();
        expect(controller.detent, SheetDetent.detail);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.motion.value, 2.0);
        expect(controller.motion.isAnimating, isFalse);

        queueScroll.jumpTo(160);
        expect(queueScroll.offset, 160.0);

        var motionNotifications = 0;
        void onMotion() => motionNotifications++;
        controller.motion.addListener(onMotion);
        addTearDown(() => controller.motion.removeListener(onMotion));

        controller.openDetail(true);
        expect(controller.detent, SheetDetent.detail);
        expect(controller.detailPane, DetailPane.lyrics);
        expect(controller.motion.isAnimating, isFalse);
        expect(controller.motion.value, 2.0);
        expect(controller.detailMode.isAnimating, isTrue);
        expect(controller.rowsSettled, isFalse);
        expect(queueScroll.offset, 160.0);

        // Mid-flight: motion stays pinned at 2.0 with zero notifications; queueScroll stays scrolled.
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        expect(controller.motion.value, 2.0);
        expect(controller.motion.isAnimating, isFalse);
        expect(motionNotifications, 0);
        expect(controller.detailMode.value, greaterThan(0.0));
        expect(controller.detailMode.value, lessThan(1.0));
        expect(queueScroll.offset, 160.0);

        // Once settled: detailMode reaches 1.0 and queueScroll resets to 0.
        await t.pumpAndSettle();
        expect(controller.motion.value, 2.0);
        expect(motionNotifications, 0);
        expect(controller.detailMode.value, 1.0);
        expect(controller.detailMode.isAnimating, isFalse);
        expect(controller.rowsSettled, isTrue);
        expect(queueScroll.offset, 0.0);

        // Switching back lyrics -> queue also skips launching a redundant motion spring.
        controller.openDetail(false);
        expect(controller.detent, SheetDetent.detail);
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.motion.isAnimating, isFalse);
        expect(controller.detailMode.isAnimating, isTrue);
        await t.pumpAndSettle();
        expect(controller.motion.value, 2.0);
        expect(controller.detailMode.value, 0.0);
        expect(motionNotifications, 0);

        // Cancelling queue -> lyrics mid-flight back to queue must not reset queueScroll.
        queueScroll.jumpTo(120);
        controller.openDetail(true);
        await t.pump();
        await t.pump(const Duration(milliseconds: 40));
        expect(controller.detailMode.value, greaterThan(0.0));
        expect(controller.detailMode.value, lessThan(1.0));
        expect(queueScroll.offset, 120.0);
        controller.openDetail(false);
        await t.pumpAndSettle();
        expect(controller.detailPane, DetailPane.queue);
        expect(controller.detailMode.value, 0.0);
        expect(queueScroll.offset, 120.0);
        expect(motionNotifications, 0);
      },
    );

    testWidgets('zero-distance settle below detail still runs finish cleanup and focus restore', (
      t,
    ) async {
      final externalFocus = FocusNode(debugLabel: 'External');
      addTearDown(externalFocus.dispose);
      final (:controller, :queueScroll) = _createController(t);
      await _mountQueueList(
        t,
        controller: controller,
        queueScroll: queueScroll,
        externalFocus: externalFocus,
      );

      externalFocus.requestFocus();
      await t.pump();
      expect(externalFocus.hasPrimaryFocus, isTrue);

      // Open to detail lyrics so sheetFocus takes over and _returnFocus records externalFocus.
      controller.openDetail(true);
      await t.pumpAndSettle();
      expect(controller.sheetFocus.hasPrimaryFocus, isTrue);
      queueScroll.jumpTo(96);

      // Simulate landing exactly on detent 1 with stopped motion while lyrics/detailMode are dirty.
      controller.motion.value = 1.0;
      controller.detailMode.value = 0.5;
      controller.settle(1);
      expect(controller.motion.isAnimating, isFalse);
      expect(controller.detent, SheetDetent.expanded);
      expect(controller.detailPane, DetailPane.queue);
      expect(controller.lyrics, isFalse);
      expect(controller.detailMode.value, 0.0);
      expect(queueScroll.offset, 0.0);

      // Simulate landing exactly on detent 0 with stopped motion; finish() must restore focus.
      controller.motion.value = 0.0;
      controller.settle(0);
      await t.pump();
      expect(controller.motion.isAnimating, isFalse);
      expect(controller.detent, SheetDetent.collapsed);
      expect(externalFocus.hasPrimaryFocus, isTrue);
    });

    testWidgets('handleBack steps detail -> expanded -> collapsed and respects active high drag', (
      t,
    ) async {
      final (:controller, :queueScroll) = _createController(t);
      await _mountQueueList(t, controller: controller, queueScroll: queueScroll);

      // From lyrics -> expanded.
      controller.openDetail(true);
      await t.pumpAndSettle();
      queueScroll.jumpTo(80);
      controller.handleBack();
      expect(controller.detent, SheetDetent.expanded);
      await t.pumpAndSettle();
      expect(controller.motion.value, 1.0);
      expect(controller.detailPane, DetailPane.queue);
      expect(controller.detailMode.value, 0.0);
      expect(queueScroll.offset, 0.0);

      // From queue -> expanded.
      controller.openDetail(false);
      await t.pumpAndSettle();
      controller.handleBack();
      expect(controller.detent, SheetDetent.expanded);
      await t.pumpAndSettle();
      expect(controller.motion.value, 1.0);

      // While dragging above detent 1 from expanded target, handleBack settles to expanded (1).
      final gesture = await t.startGesture(
        t.getCenter(find.byKey(const ValueKey('sheet-drag-surface'))),
      );
      await gesture.moveBy(const Offset(0, -120));
      await t.pump();
      expect(controller.dragging, isTrue);
      expect(controller.target, 1);
      expect(controller.motion.value, greaterThan(1.0));
      controller.handleBack();
      expect(controller.detent, SheetDetent.expanded);
      expect(controller.dragging, isFalse);
      await gesture.up();
      await t.pumpAndSettle();
      expect(controller.motion.value, 1.0);

      // From expanded -> collapsed.
      controller.handleBack();
      expect(controller.detent, SheetDetent.collapsed);
      await t.pumpAndSettle();
      expect(controller.motion.value, 0.0);

      // From collapsed -> stays collapsed.
      controller.handleBack();
      expect(controller.detent, SheetDetent.collapsed);
      expect(controller.motion.value, 0.0);
    });

    testWidgets('handleTrackCleared resets detents, detail pane, controllers, and focus', (
      t,
    ) async {
      final externalFocus = FocusNode(debugLabel: 'External');
      addTearDown(externalFocus.dispose);
      final (:controller, :queueScroll) = _createController(t);
      await _mountQueueList(
        t,
        controller: controller,
        queueScroll: queueScroll,
        externalFocus: externalFocus,
      );

      externalFocus.requestFocus();
      await t.pump();
      expect(externalFocus.hasPrimaryFocus, isTrue);

      controller.openDetail(true);
      await t.pumpAndSettle();
      expect(controller.detent, SheetDetent.detail);
      expect(controller.detailPane, DetailPane.lyrics);
      expect(controller.isOpen, isTrue);
      expect(controller.sheetFocus.hasPrimaryFocus, isTrue);

      controller.handleTrackCleared();
      await t.pump();
      expect(controller.detent, SheetDetent.collapsed);
      expect(controller.detailPane, DetailPane.queue);
      expect(controller.target, 0);
      expect(controller.lyrics, isFalse);
      expect(controller.motion.value, 0.0);
      expect(controller.detailMode.value, 0.0);
      expect(controller.isOpen, isFalse);
      expect(controller.dragging, isFalse);
      expect(externalFocus.hasPrimaryFocus, isTrue);
    });
  });
}
