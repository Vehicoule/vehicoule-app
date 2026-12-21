import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

void main() {
  const size = Size(400, 890);
  final tracks = sheetTracks();

  late ValueNotifier<Position?> progress;

  Future<void> mount(
    WidgetTester t, {
    ValueNotifier<bool>? disableAnimations,
    ValueNotifier<Track?>? current,
    bool pushed = false,
    VoidCallback? command,
  }) async {
    progress = ValueNotifier(Position(positionMs: 17400, durationMs: 45000, advancing: true));
    final reduced = disableAnimations ?? ValueNotifier(false);
    final activeTrack = current ?? ValueNotifier<Track?>(tracks[2]);
    addTearDown(progress.dispose);
    addTearDown(reduced.dispose);
    addTearDown(activeTrack.dispose);
    await t.binding.setSurfaceSize(size);
    Widget buildSheet() => ListenableBuilder(
      listenable: Listenable.merge([reduced, activeTrack]),
      builder: (_, _) => MediaQuery(
        data: MediaQueryData(
          size: size,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          devicePixelRatio: 3,
          disableAnimations: reduced.value,
        ),
        child: PlayerSheet(
          tracks: tracks,
          current: activeTrack.value,
          playing: false,
          play: (_) => command ?? () {},
          favorite: (_) => () {},
          progress: progress,
          lyrics: testSyncedLyrics(),
          onToggle: command ?? () {},
          onLike: command ?? () {},
          onSeek: (_) => command?.call(),
        ),
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: playerTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('fr')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: pushed ? const Scaffold(body: Text('Root')) : buildSheet(),
      ),
    );
    if (pushed) {
      Navigator.of(t.element(find.text('Root')))
          .push(MaterialPageRoute<void>(builder: (_) => buildSheet()));
    }
    await settleSheet(t);
  }

  final collapse = find.byTooltip('Collapse');
  double top(WidgetTester t) => t.getTopLeft(collapse).dy;
  double playY(WidgetTester t) => t.getCenter(find.byType(PlayButton)).dy;

  const closedPoint = Offset(200, 776);
  const openPoint = Offset(200, 320);
  const detailPoint = Offset(200, 75);
  const slow = Duration(milliseconds: 50);
  const fast = Duration(milliseconds: 10);

  Future<void> open(WidgetTester t) async {
    await t.tapAt(closedPoint);
    await settleSheet(t);
  }

  Future<void> lyrics(WidgetTester t) async {
    await t.tap(find.text('Lyrics'));
    await settleSheet(t);
  }

  Finder detailBody(bool words) =>
      words ? find.byKey(const ValueKey('lyrics-scroll')) : find.byType(ListView).last;

  Future<void> queue(WidgetTester t) async {
    final list = find.byType(ListView).last;
    await t.tapAt(t.getCenter(find.descendant(of: list, matching: find.text(tracks[4].title))));
    await settleSheet(t);
  }

  Future<void> openLyrics(WidgetTester t) async {
    await open(t);
    await lyrics(t);
  }

  Future<void> openQueue(WidgetTester t) async {
    await open(t);
    await queue(t);
  }

  testWidgets('cancel restores closed, open and detail states', (t) async {
    await mount(t);
    final closed = top(t);

    // Drag up from closed, then cancel: must return all the way down.
    var g = await t.startGesture(closedPoint);
    await g.moveBy(const Offset(0, -24), timeStamp: fast);
    await t.pump();
    await g.moveBy(const Offset(0, -180), timeStamp: fast * 2);
    await t.pump();
    expect(top(t), closeTo(closed - 180, .01));
    await g.cancel(timeStamp: fast * 3);
    await settleSheet(t);
    expect(top(t), closeTo(closed, .01));

    await open(t);
    final openTop = top(t);
    expect(openTop, lessThan(closed - 400));

    // Drag down from open, then cancel: must return to full player.
    g = await t.startGesture(openPoint);
    await g.moveBy(const Offset(0, 24), timeStamp: fast);
    await t.pump();
    await g.moveBy(const Offset(0, 150), timeStamp: fast * 2);
    await t.pump();
    expect(top(t), closeTo(openTop + 174, .01));
    await g.cancel(timeStamp: fast * 3);
    await settleSheet(t);
    expect(top(t), closeTo(openTop, .01));

    // Drag down from lyrics, then cancel: detail state and lyrics stay.
    await lyrics(t);
    final detail = top(t);
    expect(find.text('When the evening falls'), findsOneWidget);
    g = await t.startGesture(detailPoint);
    await g.moveBy(const Offset(0, 24), timeStamp: fast);
    await t.pump();
    await g.moveBy(const Offset(0, 120), timeStamp: fast * 2);
    await t.pump();
    expect(top(t), greaterThan(detail + 20));
    await g.cancel(timeStamp: fast * 3);
    await settleSheet(t);
    expect(top(t), closeTo(detail, .01));
    expect(find.text('When the evening falls'), findsOneWidget);

    // Drag down from queue, then cancel: queue detail stays.
    await t.binding.handlePopRoute();
    await settleSheet(t);
    await queue(t);
    final queueDetail = top(t);
    g = await t.startGesture(detailPoint);
    await g.moveBy(const Offset(0, 24), timeStamp: fast);
    await t.pump();
    await g.moveBy(const Offset(0, 120), timeStamp: fast * 2);
    await t.pump();
    expect(top(t), greaterThan(queueDetail + 20));
    await g.cancel(timeStamp: fast * 3);
    await settleSheet(t);
    expect(top(t), closeTo(queueDetail, .01));
  });

  testWidgets('short slow drags snap back at every state', (t) async {
    await mount(t);
    final closed = top(t);

    // Short upward drag from closed: past slop, below half distance, no fling.
    var g = await t.startGesture(closedPoint);
    await g.moveBy(const Offset(0, -24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, -20), timeStamp: slow * 2);
    await t.pump();
    expect(top(t), closeTo(closed - 20, .01));
    await g.up(timeStamp: slow * 3);
    await settleSheet(t);
    expect(top(t), closeTo(closed, .01));

    await open(t);
    final openTop = top(t);

    // Short downward drag from open: snaps back open.
    g = await t.startGesture(openPoint);
    await g.moveBy(const Offset(0, 24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, 60), timeStamp: slow * 2);
    await t.pump();
    expect(top(t), closeTo(openTop + 84, .01));
    await g.up(timeStamp: slow * 3);
    await settleSheet(t);
    expect(top(t), closeTo(openTop, .01));

    // Short upward drag from open into queue: snaps back open.
    g = await t.startGesture(openPoint);
    await g.moveBy(const Offset(0, -24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, -90), timeStamp: slow * 2);
    await t.pump();
    expect(top(t), lessThan(openTop - 10));
    await g.up(timeStamp: slow * 3);
    await settleSheet(t);
    expect(top(t), closeTo(openTop, .01));

    // Short downward drag from lyrics: snaps back to lyrics.
    await lyrics(t);
    final detail = top(t);
    g = await t.startGesture(detailPoint);
    await g.moveBy(const Offset(0, 24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, 60), timeStamp: slow * 2);
    await t.pump();
    expect(top(t), greaterThan(detail + 10));
    await g.up(timeStamp: slow * 3);
    await settleSheet(t);
    expect(top(t), closeTo(detail, .01));
    expect(find.text('When the evening falls'), findsOneWidget);

    // Short downward drag from queue: snaps back to queue.
    await t.binding.handlePopRoute();
    await settleSheet(t);
    await queue(t);
    final queueDetail = top(t);
    g = await t.startGesture(detailPoint);
    await g.moveBy(const Offset(0, 24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, 60), timeStamp: slow * 2);
    await t.pump();
    expect(top(t), greaterThan(queueDetail + 10));
    await g.up(timeStamp: slow * 3);
    await settleSheet(t);
    expect(top(t), closeTo(queueDetail, .01));
  });

  testWidgets('reversal follows the finger and settles from the final point', (t) async {
    await mount(t);
    final closed = top(t);

    // Reversals inside closed -> open follow the pointer exactly.
    var g = await t.startGesture(closedPoint);
    await g.moveBy(const Offset(0, -24), timeStamp: fast);
    await t.pump();
    await g.moveBy(const Offset(0, -150), timeStamp: fast * 2);
    await t.pump();
    expect(top(t), closeTo(closed - 150, .01));
    await t.pump(const Duration(milliseconds: 200));
    expect(top(t), closeTo(closed - 150, .01));
    await g.moveBy(const Offset(0, 100), timeStamp: fast * 3);
    await t.pump();
    expect(top(t), closeTo(closed - 50, .01));
    await g.moveBy(const Offset(0, 80), timeStamp: fast * 4);
    await t.pump();
    expect(top(t), closeTo(closed, .01));
    // Reversing up again after hitting the lower bound responds immediately.
    await g.moveBy(const Offset(0, -40), timeStamp: fast * 5);
    await t.pump();
    expect(top(t), closeTo(closed - 40, .01));
    await g.cancel(timeStamp: fast * 6);
    await settleSheet(t);
    expect(top(t), closeTo(closed, .01));

    // Reversal across open -> queue follows the controls and settles open
    // because the final point is back on the open side of the midpoint.
    await open(t);
    final openTop = top(t);
    final basePlayY = playY(t);
    g = await t.startGesture(openPoint);
    await g.moveBy(const Offset(0, -24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, -140), timeStamp: slow * 2);
    await t.pump();
    expect(playY(t), closeTo(basePlayY - 164, .01));
    await g.moveBy(const Offset(0, 100), timeStamp: slow * 3);
    await t.pump();
    expect(playY(t), closeTo(basePlayY - 64, .01));
    await g.up(timeStamp: slow * 4);
    await settleSheet(t);
    expect(top(t), closeTo(openTop, .01));
  });

  testWidgets('Back on the first opening tick closes the player', (t) async {
    await mount(t);
    final closed = top(t);
    await t.tapAt(closedPoint);
    await t.pump();
    await Navigator.of(t.element(find.byType(PlayerSheet))).maybePop();
    await settleSheet(t);
    expect(find.byType(PlayerSheet), findsOneWidget);
    expect(top(t), closeTo(closed, .01));
  });

  testWidgets('Back closes lyrics then the full player', (t) async {
    await mount(t);
    final closed = top(t);
    await open(t);
    final openTop = top(t);
    await t.tap(find.text('Lyrics'));
    await settleSheet(t);
    expect(top(t), lessThan(openTop - 50));
    expect(find.text('When the evening falls'), findsOneWidget);

    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(top(t), closeTo(openTop, .01));
    expect(find.text('When the evening falls'), findsNothing);

    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(top(t), closeTo(closed, .01));
  });

  testWidgets('Back closes queue then the full player', (t) async {
    await mount(t);
    final closed = top(t);
    await open(t);
    final openTop = top(t);
    await queue(t);
    expect(top(t), lessThan(openTop - 50));
    final queueList = t.widget<ListView>(find.byType(ListView).last);
    expect(queueList.controller, isNotNull);

    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(top(t), closeTo(openTop, .01));
    expect(t.widget<ListView>(find.byType(ListView).last).controller!.offset, 0);

    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(top(t), closeTo(closed, .01));
  });

  testWidgets('Back during detail opening returns to the full player', (t) async {
    await mount(t);
    await open(t);
    final openTop = top(t);
    await t.tap(find.text('Lyrics'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(top(t), closeTo(openTop, .01));
    expect(find.text('When the evening falls'), findsNothing);

    await queue(t);
    expect(top(t), lessThan(openTop - 50));
  });

  testWidgets('Short fast flicks move one level at a time', (t) async {
    await mount(t);
    final closed = top(t);
    Future<void> flick(Offset point, double sign) async {
      final g = await t.startGesture(point);
      for (int i = 1; i <= 5; i++) {
        await g.moveBy(Offset(0, sign * 6), timeStamp: Duration(milliseconds: i * 6));
        await t.pump(const Duration(milliseconds: 6));
      }
      await g.up(timeStamp: const Duration(milliseconds: 32));
      await settleSheet(t);
    }

    await flick(closedPoint, -1);
    expect(top(t), closeTo(144, 1));
    await flick(openPoint, -1);
    expect(top(t), closeTo(50, 1));
    await flick(detailPoint, 1);
    expect(top(t), closeTo(144, 1));
    await flick(openPoint, 1);
    expect(top(t), closed);
  });

  for (final words in [true, false]) {
    testWidgets('Pull from detail body, cancel then collapse (lyrics=$words)', (t) async {
      await mount(t);
      await open(t);
      final panel = top(t);
      if (words) {
        progress.value = Position(positionMs: 0, durationMs: 45000, advancing: false);
        await lyrics(t);
      } else {
        await queue(t);
      }
      final detail = top(t);
      for (final cancel in [true, false]) {
        final g = await t.startGesture(t.getCenter(detailBody(words)));
        for (var i = 1; i <= 10; i++) {
          await g.moveBy(const Offset(0, 23), timeStamp: slow * i);
          await t.pump(slow);
        }
        expect(top(t), greaterThan(detail + 30));
        if (cancel) {
          await g.cancel();
        } else {
          await g.up();
        }
        await settleSheet(t);
        expect(top(t), closeTo(cancel ? detail : panel, .01));
      }
    });
  }

  testWidgets('Scrolled queue keeps its rows during collapse', (t) async {
    await mount(t);
    await openQueue(t);
    final list = find.byType(ListView).last;
    final controller = t.widget<ListView>(list).controller!;
    controller.jumpTo(120);
    await t.pumpAndSettle();
    final offset = controller.offset;
    expect(offset, greaterThan(0));
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    expect(controller.offset, offset);
    await settleSheet(t);
    expect(controller.offset, 0);
  });

  testWidgets('List consumes downward travel before handing off to the sheet', (t) async {
    await mount(t);
    await openQueue(t);
    final list = find.byType(ListView).last;
    final controller = t.widget<ListView>(list).controller!;
    controller.jumpTo(120);
    await t.pumpAndSettle();
    final offset = controller.offset;
    final detail = top(t);
    final g = await t.startGesture(t.getCenter(list));
    for (var i = 1; i <= 3; i++) {
      await g.moveBy(const Offset(0, 22), timeStamp: slow * i);
      await t.pump(slow);
    }
    expect(controller.offset, inExclusiveRange(0, offset));
    expect(top(t), detail);
    await g.moveBy(const Offset(0, 150), timeStamp: slow * 4);
    await t.pump(slow);
    expect(controller.offset, 0);
    expect(top(t), greaterThan(detail));
    await g.cancel();
    await settleSheet(t);
    expect(top(t), detail);
  });

  testWidgets('Two consecutive Back events return to mini', (t) async {
    await mount(t);
    final closed = top(t);
    await openLyrics(t);
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(top(t), closed);
  });

  int selectedTab(WidgetTester t) =>
      t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;

  Future<void> showDetail(WidgetTester t, bool words) {
    // These handoff cases start at the leading edge, not at an auto-followed line.
    if (!words) return queue(t);
    progress.value = Position(positionMs: 0, durationMs: 45000, advancing: false);
    return lyrics(t);
  }

  Future<void> dragDown(WidgetTester t, TestGesture g, int steps) async {
    for (var i = 1; i <= steps; i++) {
      await g.moveBy(const Offset(0, 23), timeStamp: slow * i);
      await t.pump(slow);
    }
  }

  for (final words in [true, false]) {
    testWidgets(
      'Multi-pointer overscroll on detail list does not freeze or trigger wrong drag (lyrics=$words)',
      (t) async {
        await mount(t);
        await open(t);
        final panel = top(t);
        await showDetail(t, words);
        final detail = top(t);
        final listCenter = t.getCenter(detailBody(words));

        // Case A: First finger rests on the list, second finger drags down past top.
        // The second finger must own the pull and settle cleanly on release without freezing.
        final p1 = await t.startGesture(listCenter - const Offset(40, 0), pointer: 10);
        await t.pump();
        final p2 = await t.startGesture(listCenter + const Offset(40, 0), pointer: 11);
        await t.pump();
        await dragDown(t, p2, 10);
        final pulled = top(t);
        expect(pulled, greaterThan(detail + 30));
        // Moving and lifting the resting first finger must not drag or prematurely end p2's pull.
        await p1.moveBy(const Offset(0, -80), timeStamp: slow * 11);
        await t.pump(slow);
        expect(top(t), closeTo(pulled, .01));
        await p1.up(timeStamp: slow * 12);
        await t.pump(slow);
        expect(top(t), closeTo(pulled, .01));
        await p2.up(timeStamp: slow * 13);
        await settleSheet(t);
        expect(top(t), closeTo(panel, .01));

        // Case B: Second finger touches the sheet surface before first finger starts
        // pulling on the detail list; moving/lifting the second finger must not
        // trigger a competing sheet drag or release the first finger's pull.
        await showDetail(t, words);
        final a1 = await t.startGesture(listCenter, pointer: 20);
        await t.pump();
        final a2 = await t.startGesture(detailPoint, pointer: 21);
        await t.pump();
        await dragDown(t, a1, 6);
        final midPull = top(t);
        expect(midPull, greaterThan(detail + 30));
        await a2.moveBy(const Offset(0, -100), timeStamp: slow * 7);
        await t.pump(slow);
        await a2.up(timeStamp: slow * 8);
        await t.pump(slow);
        expect(top(t), closeTo(midPull, .01));
        await a1.cancel(timeStamp: slow * 9);
        await settleSheet(t);
        expect(top(t), closeTo(detail, .01));
      },
    );

    testWidgets('Back during detail pull resets pointer and velocity (lyrics=$words)', (t) async {
      await mount(t);
      await open(t);
      final panel = top(t);
      await showDetail(t, words);
      final detail = top(t);
      final g = await t.startGesture(t.getCenter(detailBody(words)), pointer: 30);
      await dragDown(t, g, 5);
      expect(top(t), greaterThan(detail + 20));

      // Press Back while finger is still down mid-pull.
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 40));

      // Because Back reset the pull pointer/velocity, a new touch can interrupt
      // the closing animation even while the old finger is still held, and the
      // old finger moving/releasing cannot drag or fling the sheet.
      final midway = top(t);
      expect(midway, inExclusiveRange(detail, panel));
      final hold = await t.startGesture(detailPoint, pointer: 31);
      await t.pump(const Duration(milliseconds: 90));
      expect(top(t), closeTo(midway, .01));
      for (var i = 1; i <= 4; i++) {
        await g.moveBy(const Offset(0, 80), timeStamp: slow * 5 + fast * i);
        await t.pump(fast);
      }
      await g.up(timeStamp: slow * 5 + fast * 5);
      await t.pump(const Duration(milliseconds: 40));
      expect(top(t), closeTo(midway, .01));
      await hold.up(timeStamp: slow * 6);
      await settleSheet(t);
      expect(top(t), closeTo(panel, .01));

      // Fresh detail pull still works cleanly afterward.
      await showDetail(t, words);
      final g2 = await t.startGesture(t.getCenter(detailBody(words)), pointer: 32);
      await dragDown(t, g2, 10);
      expect(top(t), greaterThan(detail + 30));
      await g2.up(timeStamp: slow * 11);
      await settleSheet(t);
      expect(top(t), closeTo(panel, .01));
    });
  }

  testWidgets('a concurrent sheet drag cancels held controls without cancelling its owner', (
    t,
  ) async {
    var calls = 0;
    await mount(t, command: () => calls++);
    await open(t);
    for (final control in [
      find.byIcon(Icons.skip_next_rounded),
      find.byType(PlayButton),
      find.byTooltip('Add to favorites').last,
      find.byType(Slider),
    ]) {
      final held = await t.startGesture(t.getCenter(control));
      final drag = await t.startGesture(openPoint);
      await drag.moveBy(const Offset(0, 30));
      await t.pump();
      final caught = top(t);
      await held.up();
      await drag.moveBy(const Offset(0, 60));
      await t.pump();
      expect(top(t), closeTo(caught + 60, .01));
      await drag.cancel();
      await settleSheet(t);
      expect(calls, 0, reason: 'release of $control');
    }
    await t.tap(find.byType(PlayButton));
    expect(calls, 1);
  });

  testWidgets('Back cancels a held transport action before the closing frame', (t) async {
    var calls = 0;
    await mount(t, command: () => calls++);
    await open(t);
    final held = await t.startGesture(t.getCenter(find.byTooltip('Next')));
    await t.binding.handlePopRoute();
    await held.up();
    await settleSheet(t);
    expect(calls, 0);
    expect(find.bySemanticsLabel('Open player').hitTestable(), findsOneWidget);
  });

  testWidgets('Cancelling a second finger on the same surface keeps the first drag', (t) async {
    await mount(t);
    final closed = top(t);
    final hand = await t.startGesture(closedPoint);
    await hand.moveBy(const Offset(0, -32));
    await hand.moveBy(const Offset(0, -100));
    final other = await t.startGesture(closedPoint + const Offset(36, 0));
    await t.pump();
    expect(top(t), closeTo(closed - 100, .01));
    await other.moveBy(const Offset(1, 0));
    await other.cancel();
    await hand.moveBy(const Offset(0, -60));
    await t.pump();
    expect(top(t), closeTo(closed - 160, .01));
    await hand.cancel();
    await settleSheet(t);
    expect(top(t), closed);
  });

  testWidgets('A flick ending on the drag threshold redirects an opening spring', (t) async {
    await mount(t);
    final closed = top(t);
    await t.tapAt(closedPoint);
    await t.pump();
    await t.pump(const Duration(milliseconds: 110));
    expect(top(t), lessThan((closed + 144) / 2));
    final hand = await t.startGesture(t.getCenter(find.byType(PlayButton)));
    for (final (ms, dy) in [(6, 6.0), (12, 6.0), (18, 12.0)]) {
      await hand.moveBy(Offset(0, dy), timeStamp: Duration(milliseconds: ms));
    }
    await hand.up(timeStamp: const Duration(milliseconds: 22));
    await settleSheet(t);
    expect(top(t), closeTo(closed, .01));
  });

  testWidgets('Lifting a spring hold does not settle another control’s drag', (t) async {
    await mount(t);
    await t.tapAt(closedPoint);
    await t.pump();
    await t.pump(const Duration(milliseconds: 110));
    final hold = await t.startGesture(t.getCenter(find.byType(PlayButton)));
    final drag = await t.startGesture(t.getCenter(find.byTooltip('Add to favorites').last));
    await drag.moveBy(const Offset(0, 30));
    await t.pump();
    final caught = top(t);
    await hold.up();
    await drag.moveBy(const Offset(0, 50));
    await t.pump();
    expect(top(t), closeTo(caught + 50, .01));
    await drag.cancel();
    await settleSheet(t);
    expect(top(t), closeTo(144, 1));
  });

  testWidgets('Back during collapsed overdrag cancels drag instead of popping', (t) async {
    await mount(t, pushed: true);
    final closed = top(t);

    final g = await t.startGesture(closedPoint, pointer: 40);
    await g.moveBy(const Offset(0, 24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, 80), timeStamp: slow * 2);
    await t.pump();
    expect(top(t), closeTo(closed, .01));

    await t.binding.handlePopRoute();
    await t.pump();
    expect(find.byType(PlayerSheet), findsOneWidget);

    // Drag was cancelled, so reversing upward with the same finger must not open the sheet.
    await g.moveBy(const Offset(0, -240), timeStamp: slow * 3);
    await t.pump();
    await g.up(timeStamp: slow * 4);
    await settleSheet(t);
    expect(find.byType(PlayerSheet), findsOneWidget);
    expect(top(t), closeTo(closed, .01));

    // At rest, Back pops the pushed route normally.
    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(find.byType(PlayerSheet), findsNothing);
    expect(find.text('Root'), findsOneWidget);
  });

  testWidgets('Mid-motion reduced animations settles promptly', (t) async {
    final reduced = ValueNotifier(false);
    final current = ValueNotifier<Track?>(tracks[2]);
    await mount(t, disableAnimations: reduced, current: current);
    final closed = top(t);

    await open(t);
    final openTop = top(t);
    await t.binding.handlePopRoute();
    await settleSheet(t);

    // Mid-opening (0 -> 1): enabling reduced motion settles immediately.
    await t.tapAt(closedPoint);
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    expect(top(t), inExclusiveRange(openTop, closed));
    reduced.value = true;
    await t.pump();
    expect(top(t), closeTo(openTop, .01));
    expect(t.binding.transientCallbackCount, 0);

    // Mid-closing scrolled queue (2 -> 1): settles immediately and resets scroll offset.
    reduced.value = false;
    await t.pump();
    await queue(t);
    final detail = top(t);
    final controller = t.widget<ListView>(find.byType(ListView).last).controller!;
    controller.jumpTo(120);
    await t.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    expect(top(t), inExclusiveRange(detail, openTop));
    reduced.value = true;
    await t.pump();
    expect(top(t), closeTo(openTop, .01));
    expect(controller.offset, 0);
    expect(t.binding.transientCallbackCount, 0);

    // Mid-entrance (null -> track): enabling reduced motion settles entrance immediately.
    reduced.value = false;
    current.value = null;
    await settleSheet(t);
    current.value = tracks[2];
    await t.pump();
    await t.pump(const Duration(milliseconds: 40));
    expect(top(t), greaterThan(closed));
    reduced.value = true;
    await t.pump();
    expect(top(t), closeTo(closed, .01));
    await t.pump(const Duration(milliseconds: 16));
    expect(top(t), closeTo(closed, .01));
  });

  for (final (label, icon, tabIndex) in [
    ('Explore', Icons.explore_outlined, 1),
    ('Library', Icons.library_books_outlined, 2),
  ]) {
    for (final startEmpty in [false, true]) {
      testWidgets(
        'Back on first opening tick and reduced motion from $label keeps destination (startEmpty=$startEmpty)',
        (t) async {
          final reduced = ValueNotifier(false);
          final current = ValueNotifier<Track?>(startEmpty ? null : tracks[2]);
          await mount(t, disableAnimations: reduced, current: current);

          await t.tap(find.byIcon(icon));
          await settleSheet(t);
          expect(selectedTab(t), tabIndex);

          if (startEmpty) {
            current.value = tracks[2];
            await settleSheet(t);
          }
          final closed = top(t);

          // 1. Back on the very first opening tick must close the player without resetting destination.
          await t.tapAt(closedPoint);
          await t.pump();
          await t.binding.handlePopRoute();
          await settleSheet(t);
          expect(top(t), closeTo(closed, .01));
          expect(selectedTab(t), tabIndex);

          // 2. Back during collapsed overdrag must cancel drag without resetting destination.
          final g = await t.startGesture(closedPoint, pointer: 50);
          await g.moveBy(const Offset(0, 24), timeStamp: slow);
          await t.pump();
          await g.moveBy(const Offset(0, 60), timeStamp: slow * 2);
          await t.pump();
          await t.binding.handlePopRoute();
          await g.up(timeStamp: slow * 3);
          await settleSheet(t);
          expect(top(t), closeTo(closed, .01));
          expect(selectedTab(t), tabIndex);

          // 3. Back under reduced motion (detail -> full -> mini) must keep destination until mini is at rest.
          reduced.value = true;
          await t.pump();
          await openLyrics(t);
          expect(find.text('When the evening falls'), findsOneWidget);
          await t.binding.handlePopRoute();
          await settleSheet(t);
          expect(find.text('When the evening falls'), findsNothing);
          expect(top(t), lessThan(closed - 400));
          expect(selectedTab(t), tabIndex);

          await t.binding.handlePopRoute();
          await settleSheet(t);
          expect(top(t), closeTo(closed, .01));
          expect(selectedTab(t), tabIndex);

          // 4. Subsequent Back at rest returns from Explore/Library to Home.
          await t.binding.handlePopRoute();
          await settleSheet(t);
          expect(selectedTab(t), 0);
        },
      );
    }
  }
}
