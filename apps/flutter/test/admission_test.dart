import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/theme.dart';

const _mediaId = 'local/daybreak';

Track _track({
  String id = _mediaId,
  String title = 'Daybreak',
  String artist = 'Vehicoule',
  bool liked = false,
}) => Track(id: id, title: title, artist: artist, liked: liked);

Player _player({
  String id = _mediaId,
  int? loadId = 1,
  bool liked = false,
  bool playing = false,
  PlaybackProblem? problem,
}) => Player(
  track: _track(id: id, liked: liked),
  loadId: loadId,
  selected: loadId != null,
  seekable: loadId != null,
  playing: playing,
  problem: problem,
);

void main() {
  late StreamController<PlaybackEvent> events;
  late List<PlaybackCommand> commands;
  Completer<PlaybackProblem?>? pending;

  setUp(() {
    events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    commands = [];
    pending = null;
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: PlaybackShell(
          events: events.stream,
          send: (command) {
            commands.add(command);
            return pending?.future ?? Future<PlaybackProblem?>.value();
          },
        ),
      ),
    );
  }

  testWidgets('selected state without track identity rejects commands until identity arrives', (
    t,
  ) async {
    await mount(t);
    final choice = _track(id: 'lake', title: 'Lake', artist: 'Ocean');
    events.add(Connection(ready: true));
    events.add(
      Player(
        selected: true,
        seekable: false,
        playing: false,
        track: null,
        loadId: 11,
        choices: [choice],
      ),
    );
    await t.pumpAndSettle();

    await t.tap(find.text('Lake'));
    await t.tap(find.byTooltip('Add to favorites'));
    await t.pump();
    expect(commands, isEmpty);
    expect(t.takeException(), isNull);

    events.add(
      Player(
        selected: true,
        seekable: false,
        playing: false,
        track: choice,
        loadId: 11,
        choices: [choice],
      ),
    );
    await t.pumpAndSettle();

    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands, hasLength(1));
    expect(commands.single.action, PlaybackAction.toggle);
    expect(commands.single.mediaId, 'lake');
    expect(commands.single.selectedId, 'lake');
    expect(commands.single.loadId, 11);
  });

  testWidgets('identical failed preview snapshots allow repeated retries', (t) async {
    await mount(t);
    events.add(Connection(ready: false));
    for (var attempt = 1; attempt <= 3; attempt++) {
      events.add(_player(loadId: null, problem: PlaybackProblem.failed));
      await t.pump();
      await t.tap(find.byType(ListTile));
      await t.pump();
      expect(commands, hasLength(attempt));
      expect(commands.last.action, PlaybackAction.start);
      expect(t.widget<ListTile>(find.byType(ListTile)).enabled, isFalse);
    }
  });

  testWidgets('disconnect from ready releases a preview even without a reply', (t) async {
    final old = pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(Connection(ready: true));
    events.add(_player(loadId: null));
    await t.pump();
    await t.tap(find.byType(ListTile));
    await t.pump();
    events.add(Connection(ready: false));
    await t.pump();
    pending = null;
    await t.tap(find.byType(ListTile));
    old.complete(PlaybackProblem.offline);
    await t.pump();
    expect(commands, hasLength(2));
    expect(find.text('Offline'), findsNothing);
    expect(t.widget<ListTile>(find.byType(ListTile)).enabled, isFalse);
  });

  testWidgets('unexpected send failure releases preview admission', (t) async {
    final reply = pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(_player(loadId: null));
    await t.pump();
    await t.tap(find.byType(ListTile));
    reply.completeError(StateError('bad reply'));
    await t.pump();
    pending = null;
    await t.tap(find.byType(ListTile));
    expect(commands, hasLength(2));
  });

  testWidgets('a seek without a clock sample never reaches the host', (t) async {
    await mount(t);
    events.add(Connection(ready: true));
    events.add(_player());
    await t.pump();
    final progress = ValueNotifier<Position?>(null);
    addTearDown(progress.dispose);
    final clock = PlaybackClock(vsync: t, progress: progress);
    addTearDown(clock.dispose);
    final seek = PlaybackSeek(clock, 2000);
    t.widget<PlayerSheet>(find.byType(PlayerSheet)).onSeek!(seek);
    expect(seek.admitted, isFalse);
    expect(commands, isEmpty);
  });

  testWidgets('replacing the event stream invalidates the old selection and callbacks', (t) async {
    await mount(t);
    events.add(_player(loadId: null));
    await t.pump();
    final old = events;
    final start = t.widget<PlayerSheet>(find.byType(PlayerSheet)).onToggle!;
    events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    await mount(t);
    expect(old.hasListener, isFalse);
    expect(events.hasListener, isTrue);
    expect(t.widget<PlayerSheet>(find.byType(PlayerSheet)).onToggle, isNull);
    events.add(_player(loadId: null));
    start();
    expect(commands, isEmpty);
    await t.pump();
    await t.tap(find.byType(ListTile));
    expect(commands, hasLength(1));
  });

  testWidgets('a new player problem during start reopens admission', (t) async {
    pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(Connection(ready: false));
    events.add(_player(loadId: null, problem: PlaybackProblem.failed));
    await t.pump();

    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands, hasLength(1));

    events.add(_player(loadId: null, problem: PlaybackProblem.offline));
    await t.pump();
    expect(t.widget<ListTile>(find.byType(ListTile)).enabled, isTrue);

    pending = null;
    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands, hasLength(2));
    expect(commands.last.action, PlaybackAction.start);
  });

  testWidgets('legitimate initial connection during start keeps admission closed until selection', (
    t,
  ) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(Connection(ready: false));
    events.add(_player(loadId: null));
    await t.pump();

    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands, hasLength(1));
    expect(commands.single.action, PlaybackAction.start);

    events.add(Connection(ready: true));
    await t.pump();
    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands, hasLength(1));

    result.complete(null);
    await t.pump();
    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands, hasLength(1));

    events.add(_player());
    await t.pumpAndSettle();
    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands, hasLength(2));
    expect(commands.last.action, PlaybackAction.toggle);
  });

  testWidgets(
    'legitimate initial connection during start still reports start failure and reopens admission',
    (t) async {
      final result = pending = Completer<PlaybackProblem?>();
      await mount(t);
      events.add(Connection(ready: false));
      events.add(_player(loadId: null));
      await t.pump();

      await t.tap(find.byType(ListTile));
      await t.pump();
      expect(commands, hasLength(1));

      events.add(Connection(ready: true));
      await t.pump();
      result.complete(PlaybackProblem.unavailable);
      await t.pump();

      expect(find.text('Track unavailable'), findsOneWidget);
      expect(t.widget<ListTile>(find.byType(ListTile)).enabled, isTrue);

      pending = null;
      await t.tap(find.byType(ListTile));
      await t.pump();
      expect(commands, hasLength(2));
      expect(commands.last.action, PlaybackAction.start);
    },
  );

  testWidgets(
    'reconnecting after dropping an initial start connection ignores late start failure',
    (t) async {
      final result = pending = Completer<PlaybackProblem?>();
      await mount(t);
      events.add(Connection(ready: false));
      events.add(_player(loadId: null));
      await t.pump();

      await t.tap(find.byType(ListTile));
      await t.pump();
      expect(commands, hasLength(1));

      events.add(Connection(ready: true));
      events.add(Connection(ready: false));
      events.add(Connection(ready: true));
      await t.pump();

      result.complete(PlaybackProblem.unavailable);
      await t.pump();

      expect(find.text('Track unavailable'), findsNothing);
      expect(t.widget<ListTile>(find.byType(ListTile)).enabled, isTrue);

      pending = null;
      await t.tap(find.byType(ListTile));
      await t.pump();
      expect(commands, hasLength(2));
      expect(commands.last.action, PlaybackAction.start);
    },
  );

  testWidgets('disconnect invalidates a late preview failure before reconnect', (t) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(Connection(ready: false));
    events.add(_player(loadId: null));
    await t.pump();

    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands, hasLength(1));

    events.add(Connection(ready: true));
    events.add(Connection(ready: false));
    result.complete(PlaybackProblem.unavailable);
    await t.pump();

    expect(find.text('Track unavailable'), findsNothing);
    expect(t.widget<ListTile>(find.byType(ListTile)).enabled, isTrue);

    events.add(Connection(ready: true));
    await t.pump();
    expect(find.text('Track unavailable'), findsNothing);
  });

  testWidgets('late rejected toggle is cleared on reconnect', (t) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(_player());
    events.add(Connection(ready: true));
    await t.pumpAndSettle();

    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(commands.single.action, PlaybackAction.toggle);

    events.add(Connection(ready: false));
    result.complete(PlaybackProblem.unavailable);
    await t.pump();

    events.add(Connection(ready: true));
    await t.pumpAndSettle();
    expect(find.text('Track unavailable'), findsNothing);
  });

  testWidgets('current player problem survives reconnect while stale command problem clears', (
    t,
  ) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(_player(problem: PlaybackProblem.offline));
    events.add(Connection(ready: true));
    await t.pumpAndSettle();
    expect(find.text('Offline'), findsOneWidget);

    await t.tap(find.byType(ListTile));
    await t.pump();
    events.add(Connection(ready: false));
    result.complete(PlaybackProblem.unavailable);
    await t.pump();
    expect(find.text('Track unavailable'), findsOneWidget);

    events.add(Connection(ready: true));
    await t.pumpAndSettle();
    expect(find.text('Track unavailable'), findsNothing);
    expect(find.text('Offline'), findsOneWidget);
  });

  testWidgets('sink failure after ready disables commands and preserves storage error', (t) async {
    await mount(t);
    events.add(Connection(ready: true));
    final other = _track(id: 'lake', title: 'Lake', artist: 'Ocean');
    events.add(_player()..choices = [other]);
    await t.pumpAndSettle();
    var sheet = t.widget<PlayerSheet>(find.byType(PlayerSheet));
    expect(sheet.onToggle, isNotNull);
    expect(sheet.onLike, isNotNull);
    final play = sheet.play(other)!;
    final favorite = sheet.favorite(other)!;

    events.add(Connection(ready: false));
    events.add(
      Player(
        selected: false,
        playing: false,
        problem: PlaybackProblem.storage,
        choices: const [],
        seekable: false,
      ),
    );
    // The old Home row is still on screen until the next frame.
    play();
    favorite();
    expect(commands, isEmpty);
    await t.pump();

    sheet = t.widget<PlayerSheet>(find.byType(PlayerSheet));
    expect(find.text('Cannot access library'), findsOneWidget);
    expect(sheet.onToggle, isNull);
    expect(sheet.onLike, isNull);
    expect(sheet.onSeek, isNull);
    expect(sheet.play(_track()), isNull);
    expect(sheet.favorite(_track()), isNull);
    expect(t.takeException(), isNull);
  });

  testWidgets('late toggle failure is ignored after reconnect and subsequent disconnect', (
    t,
  ) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(_player());
    events.add(Connection(ready: true));
    await t.pumpAndSettle();

    await t.tap(find.byType(ListTile));
    await t.pump();

    events.add(Connection(ready: false));
    events.add(Connection(ready: true));
    events.add(Connection(ready: false));
    result.complete(PlaybackProblem.unavailable);
    await t.pumpAndSettle();

    expect(find.text('Track unavailable'), findsNothing);
  });

  testWidgets('late toggle failure is ignored after a newer value-equal player snapshot', (
    t,
  ) async {
    final result = pending = Completer<PlaybackProblem?>();
    await mount(t);
    events.add(_player(playing: false));
    events.add(Connection(ready: true));
    await t.pumpAndSettle();

    await t.tap(find.byType(ListTile));
    await t.pump();

    events.add(_player(playing: true));
    events.add(_player(playing: false));
    result.complete(PlaybackProblem.unavailable);
    await t.pumpAndSettle();

    expect(find.text('Track unavailable'), findsNothing);
  });

  testWidgets('equal snapshots fence replies and only rebuild to clear an error', (t) async {
    await mount(t);
    events.add(_player());
    events.add(Connection(ready: true));
    await t.pumpAndSettle();
    final sheet = t.widget<PlayerSheet>(find.byType(PlayerSheet));

    final result = pending = Completer<PlaybackProblem?>();
    await t.tap(find.byType(ListTile));
    await t.pump();
    events.add(_player());
    result.complete(PlaybackProblem.unavailable);
    await t.pumpAndSettle();
    expect(t.widget<PlayerSheet>(find.byType(PlayerSheet)), same(sheet));
    expect(find.text('Track unavailable'), findsNothing);

    await t.tap(find.byType(ListTile));
    await t.pump();
    expect(find.text('Track unavailable'), findsOneWidget);
    events.add(_player());
    await t.pump();
    expect(find.text('Track unavailable'), findsNothing);
  });
}
