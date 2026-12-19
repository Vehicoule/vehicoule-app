import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

void main() {
  const size = Size(400, 890);
  final track = Track(id: 'lake', title: 'Lake', artist: 'Ocean', liked: false);

  Future<(StreamController<PlaybackEvent>, List<PlaybackCommand>)> mount(
    WidgetTester t, {
    Future<PlaybackProblem?> Function()? reply,
    Size viewport = size,
  }) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = viewport;
    if (viewport.height == 320) {
      t.view.padding = const FakeViewPadding(top: 44, bottom: 24);
    }
    addTearDown(t.view.reset);
    final events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    final calls = <PlaybackCommand>[];
    await t.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: PlaybackShell(
          events: events.stream,
          send: (command) async {
            calls.add(command);
            return reply?.call();
          },
        ),
      ),
    );
    return (events, calls);
  }

  void select(
    StreamController<PlaybackEvent> events, {
    int? load,
    bool seekable = true,
    bool playing = false,
    List<Track>? choices,
  }) {
    events.add(
      Player(
        selected: true,
        playing: playing,
        track: track,
        loadId: load,
        choices: choices ?? [track],
        seekable: seekable,
      ),
    );
    events.add(Position(loadId: load, positionMs: 2000, durationMs: 60000, advancing: playing));
  }

  Future<void> open(WidgetTester t) async {
    await t.tapAt(t.getCenter(find.text('Lake').last));
    await t.pumpAndSettle();
  }

  final slider = find.byType(Slider);
  void expectProgress(WidgetTester t, double ratio) {
    expect(t.widget<Slider>(slider).value, closeTo(ratio, .001));
    expect(t.widget<PlayButton>(find.byType(PlayButton)).clock.value, closeTo(ratio, .001));
  }

  Future<void> focusSlider(WidgetTester t) async {
    for (var i = 0; i < 20; i++) {
      if (FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Slider>() !=
          null) {
        break;
      }
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
    }
    expect(
      FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Slider>(),
      isNotNull,
    );
  }

  testWidgets('Seek is bound to the displayed selection, including same-track reloads', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    final finger = await t.startGesture(t.getCenter(slider));
    await t.pump(const Duration(milliseconds: 150));
    select(events, load: 12);
    await finger.up();
    expect(calls, isEmpty);
    await t.pump();
    expectProgress(t, 2 / 60);
    await t.pumpAndSettle();
    await t.tap(slider);
    await t.pump();
    expect(calls.single.action, PlaybackAction.seek);
    expect(calls.single.mediaId, 'lake');
    expect(calls.single.selectedId, 'lake');
    expect(calls.single.loadId, 12);
    expect(calls.single.positionMs, 30000);
    events.add(Connection(ready: false));
    await t.pumpAndSettle();
    expect(t.widget<Slider>(slider).onChanged, isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final change in ['reconnect', 'seekability bounce', 'reload and restore']) {
    for (final rebuild in [false, true]) {
      final order = rebuild ? 'after' : 'before';
      testWidgets('A $change cancels a held seek released $order rebuild', (t) async {
        final (events, calls) = await mount(t);
        events.add(Connection(ready: true));
        select(events, load: 11);
        await t.pumpAndSettle();
        await open(t);
        final finger = await t.startGesture(t.getCenter(slider));
        await t.pump(const Duration(milliseconds: 150));
        expect(t.widget<Slider>(slider).value, closeTo(.5, .001));
        expect(t.widget<PlayButton>(find.byType(PlayButton)).clock.value, closeTo(2 / 60, .001));
        if (change == 'reconnect') {
          events.add(Connection(ready: false));
          events.add(Connection(ready: true));
        } else {
          final reload = change == 'reload and restore';
          select(events, load: reload ? 12 : 11, seekable: reload);
          select(events, load: 11);
        }
        if (rebuild) await t.pump();
        await finger.up();
        await t.pump();
        expect(calls, isEmpty);
        expectProgress(t, 2 / 60);
        await t.tap(slider);
        await t.pump();
        expect(calls.single.positionMs, 30000);
        expectProgress(t, .5);
        await t.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('A host position confirming the seek fences a late rejection', (t) async {
    final reply = Completer<PlaybackProblem?>();
    final (events, calls) = await mount(t, reply: () => reply.future);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    await t.tap(slider);
    await t.pump();
    expect(calls.single.positionMs, 30000);
    for (final ms in [30000, 31000]) {
      events.add(Position(loadId: 11, positionMs: ms, durationMs: 60000, advancing: false));
      await t.pump();
      expectProgress(t, ms / 60000);
    }
    reply.complete(PlaybackProblem.unavailable);
    await t.pumpAndSettle();
    expectProgress(t, 31 / 60);
    expect(find.text('Track unavailable'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  for (final ownerFirst in [true, false]) {
    testWidgets('two fingers cancel scrubbing in either release order (ownerFirst=$ownerFirst)', (
      t,
    ) async {
      final (events, calls) = await mount(t);
      events.add(Connection(ready: true));
      select(events, load: 11);
      await t.pumpAndSettle();
      await open(t);
      final owner = await t.startGesture(t.getCenter(slider));
      await t.pump(const Duration(milliseconds: 150));
      await owner.moveBy(const Offset(55, 0));
      await t.pump();
      expect(t.widget<Slider>(slider).value, greaterThan(.4));
      final other = await t.startGesture(t.getCenter(slider) - const Offset(45, 0));
      await t.pump();
      await (ownerFirst ? owner : other).up();
      final remaining = ownerFirst ? other : owner;
      await remaining.moveBy(const Offset(30, 0));
      await remaining.up();
      await t.pumpAndSettle();
      expect(calls, isEmpty);
      expectProgress(t, 2 / 60);
      await t.tap(slider);
      await t.pump();
      expect(calls.single.positionMs, 30000);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Vertical movement on the actual player timeline never seeks', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    for (final reverse in [false, true]) {
      final finger = await t.startGesture(t.getCenter(slider));
      await t.pump(Duration(milliseconds: reverse ? 150 : 50));
      for (var i = 0; i < 6; i++) {
        await finger.moveBy(Offset(0, reverse && i >= 3 ? -15 : 15));
        await t.pump(const Duration(milliseconds: 16));
      }
      await finger.up();
      await t.pumpAndSettle();
      expect(calls, isEmpty);
      expectProgress(t, 2 / 60);
    }

    final canceled = await t.startGesture(t.getCenter(slider));
    await canceled.moveBy(const Offset(50, 0));
    await canceled.cancel();
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    expectProgress(t, 2 / 60);
    await t.drag(slider, const Offset(86, 0));
    await t.pump();
    expect(calls.single.positionMs, greaterThan(30000));
    expectProgress(t, calls.single.positionMs! / 60000);
    events.add(
      Position(
        loadId: 11,
        positionMs: calls.single.positionMs!,
        durationMs: 60000,
        advancing: false,
      ),
    );
    await t.pumpAndSettle();
    await focusSlider(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(calls, hasLength(2));
    expect(calls.last.positionMs, greaterThan(calls.first.positionMs!));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('A diagonal drag follows its first dominant axis outside touch slop', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    final vertical = await t.startGesture(t.getCenter(slider));
    await t.pump(const Duration(milliseconds: 150));
    for (final delta in [const Offset(20, -60), const Offset(20, -60), const Offset(84, 0)]) {
      await vertical.moveBy(delta);
      await t.pump(const Duration(milliseconds: 16));
    }
    await vertical.up();
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    expectProgress(t, 2 / 60);

    final horizontal = await t.startGesture(t.getCenter(slider));
    for (final delta in [const Offset(60, -20), const Offset(40, -20), const Offset(0, -90)]) {
      await horizontal.moveBy(delta);
      await t.pump(const Duration(milliseconds: 16));
    }
    await horizontal.up();
    expect(calls.single.positionMs, greaterThan(30000));
    await t.pumpWidget(const SizedBox());
  });

  final nextTrack = Track(id: 'shore', title: 'Shore', artist: 'Ocean', liked: false);
  for (final width in [480.0, 600.0]) {
    for (final cancel in [false, true]) {
      final finish = cancel ? 'cancel' : 'release';
      testWidgets(
        'Timeline drag keeps its owner through queue lift, reversal and $finish at $width',
        (t) async {
          final (events, calls) = await mount(t, viewport: Size(width, 320));
          events.add(Connection(ready: true));
          select(events, load: 11, choices: [track, nextTrack]);
          await t.pumpAndSettle();
          await t.tap(find.bySemanticsLabel('Open player'));
          await t.pumpAndSettle();
          final finger = await t.startGesture(t.getCenter(slider));
          for (var i = 0; i < 8; i++) {
            await finger.moveBy(const Offset(0, -16));
            await t.pump(const Duration(milliseconds: 45));
          }
          // The slider itself has disappeared under the queue.
          expect(slider, findsNothing);
          for (var i = 0; i < 6; i++) {
            await finger.moveBy(const Offset(0, 15));
            await t.pump(const Duration(milliseconds: 45));
          }
          if (cancel) {
            await finger.cancel();
          } else {
            await finger.up();
          }
          await t.pumpAndSettle();
          expect(calls, isEmpty);
          expect(find.byTooltip('Collapse').hitTestable(), findsOneWidget);
          expect(find.byTooltip('Play').hitTestable(), findsOneWidget);
          expectProgress(t, 2 / 60);
          await t.tap(slider);
          await t.pump();
          expect(calls.single.positionMs, 30000);
          await t.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets('Reconnection preserves focused slider keyboard control', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    await focusSlider(t);
    events.add(Connection(ready: false));
    events.add(Connection(ready: true));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(calls.single.positionMs, greaterThan(2000));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Reconnection discards the old optimistic clock before its reply', (t) async {
    final reply = Completer<PlaybackProblem?>();
    final (events, calls) = await mount(t, reply: () => reply.future);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    await t.tap(slider);
    await t.pump();
    expect(calls.single.positionMs, 30000);
    expectProgress(t, .5);
    events.add(Connection(ready: false));
    events.add(Connection(ready: true));
    events.add(Position(loadId: 11, positionMs: 4000, durationMs: 60000, advancing: false));
    await t.pump();
    expectProgress(t, 4 / 60);
    reply.complete(PlaybackProblem.unavailable);
    await t.pumpAndSettle();
    expectProgress(t, 4 / 60);
    expect(find.text('Track unavailable'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Only a rejected seek still pending can roll back the shared clock', (t) async {
    final first = Completer<PlaybackProblem?>();
    final second = Completer<PlaybackProblem?>();
    final replies = [first, second];
    final (events, calls) = await mount(t, reply: () => replies.removeAt(0).future);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    await t.tap(slider);
    await t.pump();
    expectProgress(t, .5);
    await t.tapAt(t.getCenter(slider) + const Offset(64, 0));
    await t.pump();
    expect(calls, hasLength(2));
    final latest = calls.last.positionMs! / 60000;
    expect(latest, greaterThan(.5));
    expectProgress(t, latest);
    first.complete(PlaybackProblem.unavailable);
    await t.pump();
    await t.pump();
    expectProgress(t, latest);
    expect(find.text('Track unavailable'), findsNothing);
    second.complete(PlaybackProblem.offline);
    await t.pump();
    await t.pump();
    expectProgress(t, 2 / 60);
    expect(find.text('Offline'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final confirmed in [false, true]) {
    testWidgets(
      'An expired seek reports a late failure only if unconfirmed (confirmed=$confirmed)',
      (t) async {
        final reply = Completer<PlaybackProblem?>();
        final (events, calls) = await mount(t, reply: () => reply.future);
        events.add(Connection(ready: true));
        select(events, load: 11);
        await t.pumpAndSettle();
        await open(t);
        await t.tap(slider);
        await t.pump();
        expect(calls.single.positionMs, 30000);
        expectProgress(t, .5);
        await t.pump(const Duration(milliseconds: 950));
        expectProgress(t, 2 / 60);
        final position = confirmed ? 30000 : 4000;
        events.add(Position(loadId: 11, positionMs: position, durationMs: 60000, advancing: false));
        await t.pump();
        reply.complete(PlaybackProblem.offline);
        await t.pumpAndSettle();
        expectProgress(t, position / 60000);
        expect(find.text('Offline'), confirmed ? findsNothing : findsOneWidget);
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  for (final reduceMotion in [false, true]) {
    final change = reduceMotion ? 'a motion preference' : 'an unchanged nearby sample';
    testWidgets('After timeout $change cannot confirm a seek', (t) async {
      final reply = Completer<PlaybackProblem?>();
      final (events, calls) = await mount(t, reply: () => reply.future);
      events.add(Connection(ready: true));
      select(events, load: 11);
      await t.pumpAndSettle();
      await open(t);
      final rect = t.getRect(slider).deflate(8);
      final target = reduceMotion ? 30000 : 2250;
      await t.tapAt(Offset(rect.left + rect.width * target / 60000, rect.center.dy));
      await t.pump();
      expect(calls.single.positionMs, target);
      expectProgress(t, target / 60000);
      await t.pump(const Duration(milliseconds: 950));
      expectProgress(t, 2 / 60);
      if (reduceMotion) {
        addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
          disableAnimations: true,
        );
      } else {
        events.add(Position(loadId: 11, positionMs: 2000, durationMs: 60010, advancing: false));
      }
      await t.pump();
      reply.complete(PlaybackProblem.offline);
      await t.pumpAndSettle();
      expectProgress(t, 2 / 60);
      expect(find.text('Offline'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final rebuild in [false, true]) {
    final order = rebuild ? 'after' : 'before';
    testWidgets('A suspended duration change fences release $order rebuild', (t) async {
      final (events, calls) = await mount(t);
      events.add(Connection(ready: true));
      select(events);
      await t.pumpAndSettle();
      await open(t);
      final finger = await t.startGesture(t.getCenter(slider));
      await t.pump(const Duration(milliseconds: 150));
      expect(t.widget<Slider>(slider).value, closeTo(.5, .001));
      events.add(Position(positionMs: 2000, durationMs: 62000, advancing: false));
      if (rebuild) await t.pump();
      await finger.up();
      await t.pump();
      expect(calls, isEmpty);
      expectProgress(t, 2 / 62);
      await t.tap(slider);
      await t.pump();
      expect(calls.single.positionMs, 31000);
      expectProgress(t, .5);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Position updates alone preserve a suspended scrub', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events);
    await t.pumpAndSettle();
    await open(t);
    final finger = await t.startGesture(t.getCenter(slider));
    await t.pump(const Duration(milliseconds: 150));
    for (final ms in [2250, 2500, 2750]) {
      events.add(Position(positionMs: ms, durationMs: 60000, advancing: false));
      await t.pump(const Duration(milliseconds: 250));
      expect(t.widget<Slider>(slider).value, closeTo(.5, .001));
    }
    await finger.up();
    expect(calls.single.positionMs, 30000);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Duration refinement preserves the active scrub and uses the new duration', (
    t,
  ) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    final finger = await t.startGesture(t.getCenter(find.byType(Slider)));
    await t.pump(const Duration(milliseconds: 150));
    events.add(Position(loadId: 11, positionMs: 2000, durationMs: 62000, advancing: false));
    await t.pump();
    await finger.up();
    expect(calls.single.action, PlaybackAction.seek);
    expect(calls.single.positionMs, 31000);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Restored suspended selection seeks without a live load', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: null, seekable: true);
    await t.pumpAndSettle();
    await open(t);
    expect(t.widget<Slider>(slider).onChanged, isNotNull);
    await t.tap(slider);
    await t.pump();
    expect(calls, hasLength(1));
    final command = calls.single;
    expect(command.action, PlaybackAction.seek);
    expect(command.mediaId, 'lake');
    expect(command.selectedId, 'lake');
    expect(command.loadId, isNull);
    expect(command.positionMs, 30000);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Host can disable seeking independently of load identity', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    expect(t.widget<Slider>(slider).onChanged, isNotNull);
    await t.tap(slider);
    await t.pump();
    expect(calls.single.action, PlaybackAction.seek);
    expect(calls.single.loadId, 11);

    for (final load in [11, null, 0, -1]) {
      select(events, load: load, seekable: false);
      await t.pumpAndSettle();
      expect(t.widget<Slider>(slider).onChanged, isNull);
    }
    expect(calls, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Loading switch before a frame rejects a stale seek', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11, seekable: true);
    await t.pumpAndSettle();
    await open(t);
    expect(t.widget<Slider>(slider).onChanged, isNotNull);

    // Host readiness changes for the same identity and load before the next frame.
    events.add(
      Player(
        selected: true,
        playing: false,
        track: track,
        loadId: 11,
        choices: [track],
        seekable: false,
      ),
    );
    await t.tap(slider);
    expect(calls, isEmpty);
    await t.pump();
    expectProgress(t, 2 / 60);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(slider).onChanged, isNull);

    // Losing the connection before a frame also guards the stale callback.
    select(events, load: 11, seekable: true);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(slider).onChanged, isNotNull);
    events.add(Connection(ready: false));
    await t.tap(slider);
    expect(calls, isEmpty);
    await t.pump();
    expectProgress(t, 2 / 60);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(slider).onChanged, isNull);
    await t.pumpWidget(const SizedBox());
  });
}
