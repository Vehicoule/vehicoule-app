import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/player_sheet.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

void main() {
  const size = Size(400, 890);
  final tracks = [
    for (final (id, title) in [
      ('sillage', 'Sillage'),
      ('outside', 'Outside In'),
      ('mauve', 'Mauve'),
      ('altitude', 'Altitude'),
      ('vallee', 'Vallée'),
      ('rivages', 'Rivages'),
      ('mirage', 'Mirage'),
      ('braise', 'Braise'),
      ('lowlights', 'Low Light'),
      ('daybreak', 'Daybreak'),
    ])
      Track(id: id, title: title, artist: 'Artist', liked: false),
  ];

  late ValueNotifier<Position?> progress;

  Future<void> rest(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
  }

  Future<void> mount(WidgetTester t) async {
    progress = ValueNotifier(Position(positionMs: 17400, durationMs: 45000, advancing: true));
    addTearDown(progress.dispose);
    await t.binding.setSurfaceSize(size);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: playerTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('fr')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: MediaQuery(
          data: const MediaQueryData(
            size: size,
            padding: EdgeInsets.only(top: 44, bottom: 24),
            devicePixelRatio: 3,
          ),
          child: PlayerSheet(
            tracks: tracks,
            current: tracks[2],
            playing: false,
            play: (_) => () {},
            favorite: (_) => () {},
            progress: progress,
            onToggle: () {},
            onLike: () {},
          ),
        ),
      ),
    );
    await rest(t);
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
    await rest(t);
  }

  Future<void> lyrics(WidgetTester t) async {
    await t.tap(find.text('Lyrics'));
    await rest(t);
  }

  Future<void> queue(WidgetTester t) async {
    await t.tap(find.text('Up next'));
    await rest(t);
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
    await rest(t);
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
    await rest(t);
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
    await rest(t);
    expect(top(t), closeTo(detail, .01));
    expect(find.text('When the evening falls'), findsOneWidget);

    // Drag down from queue, then cancel: queue detail stays.
    await t.binding.handlePopRoute();
    await rest(t);
    await queue(t);
    final queueDetail = top(t);
    g = await t.startGesture(detailPoint);
    await g.moveBy(const Offset(0, 24), timeStamp: fast);
    await t.pump();
    await g.moveBy(const Offset(0, 120), timeStamp: fast * 2);
    await t.pump();
    expect(top(t), greaterThan(queueDetail + 20));
    await g.cancel(timeStamp: fast * 3);
    await rest(t);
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
    await rest(t);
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
    await rest(t);
    expect(top(t), closeTo(openTop, .01));

    // Short upward drag from open into queue: snaps back open.
    g = await t.startGesture(openPoint);
    await g.moveBy(const Offset(0, -24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, -90), timeStamp: slow * 2);
    await t.pump();
    expect(top(t), lessThan(openTop - 10));
    await g.up(timeStamp: slow * 3);
    await rest(t);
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
    await rest(t);
    expect(top(t), closeTo(detail, .01));
    expect(find.text('When the evening falls'), findsOneWidget);

    // Short downward drag from queue: snaps back to queue.
    await t.binding.handlePopRoute();
    await rest(t);
    await queue(t);
    final queueDetail = top(t);
    g = await t.startGesture(detailPoint);
    await g.moveBy(const Offset(0, 24), timeStamp: slow);
    await t.pump();
    await g.moveBy(const Offset(0, 60), timeStamp: slow * 2);
    await t.pump();
    expect(top(t), greaterThan(queueDetail + 10));
    await g.up(timeStamp: slow * 3);
    await rest(t);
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
    await rest(t);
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
    await rest(t);
    expect(top(t), closeTo(openTop, .01));
  });

  testWidgets('Back on the first opening tick closes the player', (t) async {
    await mount(t);
    final closed = top(t);
    await t.tapAt(closedPoint);
    await t.pump();
    await Navigator.of(t.element(find.byType(PlayerSheet))).maybePop();
    await rest(t);
    expect(find.byType(PlayerSheet), findsOneWidget);
    expect(top(t), closeTo(closed, .01));
  });

  testWidgets('Back closes lyrics then the full player', (t) async {
    await mount(t);
    final closed = top(t);
    await open(t);
    final openTop = top(t);
    await t.tap(find.text('Lyrics'));
    await rest(t);
    expect(top(t), lessThan(openTop - 50));
    expect(find.text('When the evening falls'), findsOneWidget);

    await t.binding.handlePopRoute();
    await rest(t);
    expect(top(t), closeTo(openTop, .01));
    expect(find.text('When the evening falls'), findsNothing);

    await t.binding.handlePopRoute();
    await rest(t);
    expect(top(t), closeTo(closed, .01));
  });

  testWidgets('Back closes queue then the full player', (t) async {
    await mount(t);
    final closed = top(t);
    await open(t);
    final openTop = top(t);
    await t.tap(find.text('Up next'));
    await rest(t);
    expect(top(t), lessThan(openTop - 50));
    final queueList = t.widget<ListView>(find.byType(ListView).last);
    expect(queueList.controller, isNotNull);

    await t.binding.handlePopRoute();
    await rest(t);
    expect(top(t), closeTo(openTop, .01));
    expect(t.widget<ListView>(find.byType(ListView).last).controller!.offset, 0);

    await t.binding.handlePopRoute();
    await rest(t);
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
    await rest(t);
    expect(top(t), closeTo(openTop, .01));
    expect(find.text('When the evening falls'), findsNothing);

    await t.tap(find.text('Up next'));
    await rest(t);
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
      await rest(t);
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
        await lyrics(t);
      } else {
        await queue(t);
      }
      final detail = top(t);
      for (final cancel in [true, false]) {
        final g = await t.startGesture(t.getCenter(find.byType(ListView).last));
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
        await rest(t);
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
    await rest(t);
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
    await rest(t);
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
    await rest(t);
    expect(top(t), closed);
  });
}
