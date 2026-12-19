import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/home/music_home.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

void main() {
  final tracks = sheetTracks(count: 5);
  late StreamController<PlaybackEvent> events;
  late List<PlaybackCommand> calls;

  void select({
    int index = 0,
    int load = 11,
    bool playing = false,
    int? liked,
    List<Track>? choices,
  }) {
    final catalog = choices ?? sheetTracks(count: 5);
    if (liked != null) catalog[liked].liked = true;
    events.add(
      Player(
        selected: true,
        playing: playing,
        seekable: true,
        track: catalog[index],
        choices: catalog,
        loadId: load,
      ),
    );
  }

  Future<void> mount(WidgetTester t, {bool open = false}) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 890);
    addTearDown(t.view.reset);
    events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    calls = [];
    await t.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: PlaybackShell(
          events: events.stream,
          send: (command) async {
            calls.add(command);
            return null;
          },
        ),
      ),
    );
    events.add(Connection(ready: true));
    select();
    await t.pumpAndSettle();
    if (open) {
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);
    }
  }

  final queue = find.byType(ListView);
  final tile = find.byType(ListTile).first;
  final homeLike = find.descendant(of: tile, matching: find.byType(IconButton));
  final barLike = find.byTooltip('Add to favorites').last;
  final queueLike = find.descendant(of: queue, matching: find.byType(IconButton)).first;
  final queueRow = find.descendant(of: queue, matching: find.byType(InkWell)).first;
  final next = find.byTooltip('Next');
  final previous = find.byTooltip('Previous');
  final play = find.byTooltip('Play');
  final listen = find.text('Listen');
  final card = find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.label == '${tracks[3].title}, Artist',
  );

  Future<void> interrupt(WidgetTester t, Finder control, void Function() update) async {
    final finger = await t.startGesture(t.getCenter(control));
    await t.pump(const Duration(milliseconds: 120));
    update();
    await t.pump();
    await finger.up();
    await t.pumpAndSettle();
    expect(calls, isEmpty);
  }

  for (final (label, control, open, action, target) in [
    ('mini favorite', barLike, false, PlaybackAction.favorite, 1),
    ('next', next, true, PlaybackAction.start, 2),
    ('previous', previous, true, PlaybackAction.start, 0),
    ('queue row', queueRow, true, PlaybackAction.start, 2),
    ('queue favorite', queueLike, true, PlaybackAction.favorite, 2),
    ('Home row', tile, false, PlaybackAction.toggle, 1),
    ('Home favorite', homeLike, false, PlaybackAction.favorite, 1),
    ('Home banner', listen, false, PlaybackAction.start, 0),
    ('Home card', card, false, PlaybackAction.start, 3),
  ]) {
    testWidgets('A held $label cannot act on a replacement selection', (t) async {
      await mount(t, open: open);
      await interrupt(t, control, () => select(index: 1, load: 12));
      await t.tap(control);
      await t.pump();
      expect(calls.single.action, action);
      expect(calls.single.selectedId, tracks[1].id);
      expect(calls.single.loadId, 12);
      expect(calls.single.mediaId, tracks[target].id);
    });
  }

  for (final (label, control, open, index) in [
    ('mini', barLike, false, 0),
    ('Home', homeLike, false, 1),
    ('queue', queueLike, true, 1),
  ]) {
    testWidgets('A $label favorite press cannot invert a like that arrived mid-press', (t) async {
      await mount(t, open: open);
      await interrupt(t, control, () => select(liked: index));
      await t.tap(find.byTooltip('Remove from favorites').hitTestable().last);
      expect(calls.single.action, PlaybackAction.favorite);
      expect(calls.single.mediaId, tracks[index].id);
      expect(calls.single.liked, isTrue);
    });
  }

  for (final (label, control, open) in [
    ('Play', play, false),
    ('favorite', barLike, false),
    ('Next', next, true),
    ('queue', queueRow, true),
    ('Home', tile, false),
  ]) {
    testWidgets('A held $label is fenced by connection and load but not playhead updates', (
      t,
    ) async {
      await mount(t, open: open);
      await interrupt(t, control, () {
        events.add(Connection(ready: false));
        events.add(Connection(ready: true));
      });
      await interrupt(t, control, () => select(load: 12));
      final finger = await t.startGesture(t.getCenter(control));
      events.add(Position(loadId: 12, positionMs: 3000, durationMs: 60000, advancing: false));
      await t.pump();
      await finger.up();
      expect(calls.single.loadId, 12);
    });
  }

  for (final (label, control, open) in [
    ('Next', next, true),
    ('queue', queueRow, true),
    ('Home', tile, false),
  ]) {
    testWidgets('A held $label cannot follow a reordered target on the same load', (t) async {
      await mount(t, open: open);
      await interrupt(
        t,
        control,
        () => select(choices: [tracks[0], tracks[2], tracks[1], tracks[3], tracks[4]]),
      );
      await t.tap(control);
      expect(calls.single.mediaId, tracks[2].id);
    });
  }

  for (final (label, control, open) in [
    ('Next', next, true),
    ('queue', queueRow, true),
    ('Home', tile, false),
  ]) {
    testWidgets('A reordered $label target is rejected even before rebuild', (t) async {
      await mount(t, open: open);
      final finger = await t.startGesture(t.getCenter(control));
      select(choices: [tracks[0], tracks[2], tracks[1], tracks[3], tracks[4]]);
      await finger.up();
      expect(calls, isEmpty);
      await t.pump();
      await t.tap(control);
      expect(calls.single.mediaId, tracks[2].id);
    });
  }

  for (final (label, control, open) in [
    ('Next', next, true),
    ('queue', queueRow, true),
    ('Home', tile, false),
  ]) {
    testWidgets('An unrelated reorder before rebuild keeps a stable $label press', (t) async {
      await mount(t, open: open);
      final finger = await t.startGesture(t.getCenter(control));
      select(choices: [tracks[0], tracks[1], tracks[2], tracks[4], tracks[3]]);
      await finger.up();
      expect(calls.single.mediaId, tracks[1].id);
    });
  }

  testWidgets('A new last track changes the wrapped previous target before rebuild', (t) async {
    await mount(t, open: true);
    final finger = await t.startGesture(t.getCenter(previous));
    final queue = sheetTracks(count: 6);
    select(choices: queue);
    await finger.up();
    expect(calls, isEmpty);
    await t.pump();
    await t.tap(previous);
    expect(calls.single.mediaId, queue.last.id);
  });

  testWidgets('Home playback does not invert a changed toggle or lose unrelated presses', (
    t,
  ) async {
    await mount(t);
    final finger = await t.startGesture(t.getCenter(listen));
    select(playing: true);
    await t.pump();
    await finger.up();
    expect(calls, isEmpty);
    final nextPress = await t.startGesture(t.getCenter(find.text('Pause')));
    select(playing: true, liked: 1);
    await t.pump();
    await nextPress.up();
    expect(calls.single.action, PlaybackAction.toggle);
    expect(calls.single.playing, isTrue);
  });

  testWidgets('A second tap at the same preview point cannot play a moving queue row', (t) async {
    await mount(t, open: true);
    final second = find.descendant(of: queue, matching: find.text(tracks[2].title));
    final point = t.getCenter(second);
    await t.tapAt(point);
    await t.pump();
    await t.pump(const Duration(milliseconds: 75));
    final fourth = find.descendant(of: queue, matching: find.text(tracks[4].title));
    final moved = find.ancestor(of: fourth, matching: find.byType(InkWell)).first;
    expect(t.getRect(moved).contains(point), isTrue);
    await t.tapAt(point);
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    await t.tap(queueRow);
    expect(calls.single.mediaId, tracks[1].id);
  });

  for (final (label, control) in [('row', queueRow), ('favorite', queueLike)]) {
    for (final beforeBuild in [true, false]) {
      testWidgets('Held $label during queue transition, up before rebuild=$beforeBuild', (t) async {
        await mount(t, open: true);
        final held = await t.startGesture(t.getCenter(control), pointer: 11);
        await t.tap(find.bySemanticsLabel('Up next'), pointer: 12);
        if (!beforeBuild) await t.pumpAndSettle();
        await held.up();
        await t.pumpAndSettle();
        expect(t.getBottomLeft(queue).dy, 890);
        expect(t.widget<ListView>(queue).childrenDelegate.estimatedChildCount, 4);
        expect(calls, isEmpty);
        await t.tap(control);
        expect(calls.single.mediaId, tracks[1].id);
      });
    }
  }

  testWidgets('First queue row admits a fresh press at each settled detent', (t) async {
    await mount(t, open: true);
    for (final atPlayer in [true, false, true]) {
      await t.tap(queueRow);
      expect(calls.single.mediaId, tracks[1].id);
      calls.clear();
      if (atPlayer) {
        await t.tap(find.bySemanticsLabel('Up next'));
      } else {
        await t.tap(find.byTooltip('Collapse'));
      }
      await t.pumpAndSettle();
      expect(t.widget<ListView>(queue).childrenDelegate.estimatedChildCount, atPlayer ? 4 : 2);
      expect(calls, isEmpty);
    }
  });

  testWidgets('Quick picks do not accept an outstanding press after selection changes', (t) async {
    await mount(t);
    final choices = sheetTracks();
    select(choices: choices);
    await t.pumpAndSettle();
    final feed = t
        .widget<CustomScrollView>(
          find.byWidgetPredicate(
            (w) => w is CustomScrollView && w.scrollDirection == Axis.vertical,
          ),
        )
        .controller!;
    feed.jumpTo(feed.position.maxScrollExtent);
    await t.pumpAndSettle();
    final target = MusicHome.partitionTracks(choices).quickPicks.first;
    final shelf = find.byKey(const ValueKey('quick-picks-shelf'));
    final pick = find.descendant(of: shelf, matching: find.text(target.title));
    expect(pick.hitTestable(), findsOneWidget);
    await interrupt(t, pick, () => select(choices: choices, index: 1, load: 12));
    await t.tap(pick);
    expect(calls.single.mediaId, target.id);
    expect(calls.single.loadId, 12);
  });

  testWidgets('Home keyboard toggles keep focus after a confirmed change', (t) async {
    await mount(t);
    final node = Focus.of(t.element(listen));
    node.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(calls.single.action, PlaybackAction.toggle);
    select(playing: true);
    await t.pump();
    expect(node.hasPrimaryFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(calls.map((command) => command.playing), [false, true]);
  });
}
