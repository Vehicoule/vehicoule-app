import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/mini_player.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';

const _mediaId = 'local/daybreak';

Player _player({String id = _mediaId, int? loadId = 1, bool liked = false, bool playing = false}) =>
    Player(
      track: Track(id: id, title: 'Daybreak', artist: 'Vehicoule', liked: liked),
      loadId: loadId,
      selected: loadId != null,
      playing: playing,
    );

void main() {
  late StreamController<PlaybackEvent> events;
  late List<(PlaybackAction, String)> commands;
  Completer<PlaybackProblem?>? pending;

  setUp(() {
    events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    commands = [];
    pending = null;
  });

  Future<void> mount(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      home: PlaybackShell(
        events: events.stream,
        send: (command) {
          commands.add((command.action, command.mediaId));
          return pending?.future ?? Future<PlaybackProblem?>.value();
        },
      ),
    ),
  );

  MiniPlayer player(WidgetTester tester) => tester.widget<MiniPlayer>(find.byType(MiniPlayer));

  testWidgets('player enters above fixed navigation and replaces artwork and text together', (
    tester,
  ) async {
    await mount(tester);
    await tester.pumpAndSettle();
    final nav = find.byType(NavigationBar);
    final top = tester.getTopLeft(nav);
    events.add(_player());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final mini = find.byType(MiniPlayer);
    final entering = tester.getTopLeft(mini).dy;
    expect(entering, lessThan(top.dy));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(mini).dy, lessThan(entering));
    expect(tester.getTopLeft(nav), top);

    events.add(
      Player(
        track: Track(id: 'next', title: 'Rivages', artist: 'Lina Mora', liked: false),
        selected: true,
        playing: true,
        loadId: 2,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    Finder inside(Finder child) => find.descendant(of: mini, matching: child);
    expect(inside(find.byType(Cover)), findsNWidgets(2));
    for (final text in ['Daybreak', 'Vehicoule', 'Rivages', 'Lina Mora']) {
      expect(inside(find.text(text)), findsOneWidget);
    }
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(inside(find.byType(Cover)), findsOneWidget);
    expect(inside(find.text('Daybreak')), findsNothing);
    expect(inside(find.text('Rivages')), findsOneWidget);
    expect(tester.getTopLeft(nav), top);
  });

  testWidgets('a new load of the same track resets progress immediately', (tester) async {
    await mount(tester);
    events.add(_player());
    await tester.pump();
    final progress = player(tester).progress;
    events.add(Position(loadId: 1, positionMs: 700, durationMs: 1000, advancing: false));
    expect(progress.value.fraction, .7);

    events.add(_player(loadId: 2));
    expect(progress.value.fraction, 0);
    events.add(Position(loadId: 1, positionMs: 900, durationMs: 1000, advancing: false));
    expect(progress.value.fraction, 0);
    events.add(Position(loadId: 2, positionMs: 200, durationMs: 1000, advancing: false));
    events.add(Position(loadId: 1, positionMs: 1000, durationMs: 1000, advancing: false));
    await tester.pump();
    expect(player(tester).progress.value.fraction, .2);
  });

  testWidgets('clearing the track resets progress and rejects samples', (tester) async {
    await mount(tester);
    events.add(_player());
    events.add(Position(loadId: 1, positionMs: 600, durationMs: 1000, advancing: false));
    await tester.pump();
    final progress = player(tester).progress;
    expect(progress.value.fraction, .6);

    events.add(Player(selected: false, playing: false));
    expect(progress.value.fraction, 0);
    events.add(Position(loadId: 1, positionMs: 800, durationMs: 1000, advancing: false));
    expect(progress.value.fraction, 0);
    events.add(Position(positionMs: 400, durationMs: 1000, advancing: false));
    expect(progress.value.fraction, 0);
    await tester.pump();
    expect(find.byType(MiniPlayer), findsNothing);
    expect(find.byType(ListTile), findsNothing);
    expect(find.text('No track selected'), findsOneWidget);
  });

  testWidgets('favorite confirmation on the same load preserves progress', (tester) async {
    await mount(tester);
    events.add(Connection(ready: true));
    events.add(_player());
    events.add(Position(loadId: 1, positionMs: 300, durationMs: 1000, advancing: false));
    await tester.pump();
    player(tester).onLike!();
    await tester.pump();
    expect(commands, [(PlaybackAction.favorite, _mediaId)]);
    expect(player(tester).liked, isFalse);
    expect(player(tester).progress.value.fraction, .3);

    events.add(_player(liked: true));
    await tester.pump();
    expect(player(tester).liked, isTrue);
    expect(player(tester).progress.value.fraction, .3);
  });

  testWidgets('preview taps before rebuild cannot start a replacement or selected track', (
    tester,
  ) async {
    await mount(tester);
    events.add(_player(loadId: null));
    await tester.pump();
    final tile = find.byType(ListTile);
    events.add(_player(id: 'other', loadId: null));
    await tester.tap(tile);
    events.add(_player(loadId: null)..selected = true);
    await tester.tap(tile);
    events.add(Player(selected: false, playing: false));
    await tester.tap(tile);
    expect(commands, isEmpty);
  });

  testWidgets('toggle and favorite recheck selection and readiness before rebuild', (tester) async {
    await mount(tester);
    events.add(Connection(ready: true));
    events.add(_player());
    await tester.pumpAndSettle();
    final mini = find.byType(MiniPlayer);
    final toggle = find.descendant(of: mini, matching: find.byType(AnimatedIcon));
    final favorite = find.descendant(
      of: mini,
      matching: find.byIcon(Icons.favorite_border_rounded),
    );
    for (final event in <PlaybackEvent>[
      _player(loadId: 2),
      _player(id: 'other'),
      _player()..selected = false,
      Connection(ready: false),
    ]) {
      if (event is Connection) events.add(_player());
      events.add(event);
      await tester.tap(toggle);
      await tester.tap(favorite);
      expect(commands, isEmpty);
    }
    events.add(Connection(ready: true));
    events.add(_player(liked: true, playing: true));
    await tester.tap(toggle);
    await tester.tap(favorite);
    expect(commands, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await tester.tap(toggle);
    await tester.tap(find.descendant(of: mini, matching: find.byIcon(Icons.favorite_rounded)));
    expect(commands, [(PlaybackAction.toggle, _mediaId), (PlaybackAction.favorite, _mediaId)]);
  });

  testWidgets('preview admits one start until selection is confirmed', (tester) async {
    final admission = pending = Completer<PlaybackProblem?>();
    await mount(tester);
    events.add(Connection(ready: false));
    events.add(_player(loadId: null));
    await tester.pump();
    final tile = find.byType(ListTile);
    expect(tester.widget<ListTile>(tile).enabled, isTrue);
    await tester.tap(tile);
    await tester.tap(tile);
    await tester.pump();
    expect(commands, [(PlaybackAction.start, _mediaId)]);

    events.add(Connection(ready: true));
    admission.complete(null);
    await tester.pump();
    expect(find.byType(MiniPlayer), findsNothing);
    await tester.tap(tile);
    await tester.pump();
    expect(commands, [(PlaybackAction.start, _mediaId)]);

    events.add(_player());
    await tester.pump();
    expect(player(tester).onToggle, isNotNull);
    await tester.tap(tile);
    expect(commands, [(PlaybackAction.start, _mediaId), (PlaybackAction.toggle, _mediaId)]);
  });

  testWidgets('selected commands require readiness and await player updates', (tester) async {
    await mount(tester);
    events.add(_player());
    await tester.pump();
    expect(player(tester).onToggle, isNull);
    expect(player(tester).onLike, isNull);
    expect(tester.widget<ListTile>(find.byType(ListTile)).enabled, isFalse);

    events.add(Connection(ready: true));
    await tester.pump();
    expect(player(tester).onLike, isNotNull);
    player(tester).onToggle!();
    await tester.pump();
    expect(commands, [(PlaybackAction.toggle, _mediaId)]);
    expect(player(tester).playing, isFalse);

    events.add(_player(playing: true));
    events.add(Connection(ready: false));
    await tester.pump();
    expect(player(tester).playing, isTrue);
    expect(player(tester).onToggle, isNull);
    expect(player(tester).onLike, isNull);
  });

  testWidgets('disposal cancels events and ignores a late command failure', (tester) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(tester);
    events.add(_player());
    events.add(Connection(ready: true));
    await tester.pump();
    player(tester).onToggle!();
    expect(commands, [(PlaybackAction.toggle, _mediaId)]);
    expect(events.hasListener, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(events.hasListener, isFalse);
    result.complete(PlaybackProblem.disconnected);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('reconnecting before a late failure keeps the new session usable', (tester) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(tester);
    events.add(_player());
    events.add(Connection(ready: true));
    await tester.pump();
    player(tester).onToggle!();
    events.add(Connection(ready: false));
    events.add(Connection(ready: true));
    result.complete(PlaybackProblem.disconnected);
    await tester.pump();
    expect(find.text('Player disconnected'), findsNothing);
    expect(player(tester).onToggle, isNotNull);
  });

  testWidgets('a fresh session can start before the old preview reply', (tester) async {
    final old = pending = Completer<PlaybackProblem?>();
    await mount(tester);
    events.add(_player(loadId: null));
    await tester.pump();
    final tile = find.byType(ListTile);
    await tester.tap(tile);
    events.add(Connection(ready: false));
    events.add(_player(loadId: null));
    await tester.pump();
    final retry = pending = Completer<PlaybackProblem?>();
    await tester.tap(tile);
    old.complete(PlaybackProblem.disconnected);
    await tester.pump();
    expect(commands, hasLength(2));
    expect(find.text('Player disconnected'), findsNothing);
    expect(tester.widget<ListTile>(tile).enabled, isFalse);
    events.add(_player(loadId: null, liked: true));
    retry.complete(PlaybackProblem.storage);
    await tester.pump();
    expect(tester.widget<ListTile>(tile).enabled, isTrue);
    expect(find.text('Cannot access library'), findsOneWidget);
  });

  testWidgets('reconnection clears a disconnected command error', (tester) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(tester);
    events.add(_player());
    events.add(Connection(ready: true));
    await tester.pump();
    player(tester).onToggle!();
    events.add(Connection(ready: false));
    result.complete(PlaybackProblem.disconnected);
    await tester.pump();
    expect(find.text('Player disconnected'), findsOneWidget);
    expect(player(tester).onToggle, isNull);

    events.add(Connection(ready: true));
    await tester.pump();
    expect(find.text('Player disconnected'), findsNothing);
    expect(player(tester).onToggle, isNotNull);
  });
}
