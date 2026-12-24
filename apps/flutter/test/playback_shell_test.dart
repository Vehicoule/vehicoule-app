import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/playback.g.dart';

const _mediaId = 'local/daybreak';

Player _player({String id = _mediaId, int? loadId = 1, bool liked = false, bool playing = false}) =>
    Player(
      track: Track(id: id, title: 'Daybreak', artist: 'Vehicoule', liked: liked),
      loadId: loadId,
      selected: loadId != null,
      seekable: loadId != null,
      playing: playing,
    );

void main() {
  late StreamController<PlaybackEvent> events;
  late List<(PlaybackAction, String)> commands;
  Completer<PlaybackProblem?>? pending;

  setUp(() {
    events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(() async {
      if (!events.isClosed) await events.close();
    });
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

  PlayerSheet player(WidgetTester tester) => tester.widget<PlayerSheet>(find.byType(PlayerSheet));

  testWidgets('music reads are lazy and expire on reorder, reattachment and disposal', (
    tester,
  ) async {
    const channel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
    final messenger = tester.binding.defaultBinaryMessenger;
    final codec = PlaybackApi.pigeonChannelCodec;
    final requests = <List<Object?>>[];
    final page = MusicPage(
      tracks: [Track(id: 'saved', title: 'Saved', artist: 'Artist', liked: true)],
      overview: MusicOverview(savedTracks: 5, likedTracks: 1),
    );
    final gate = Completer<void>();
    messenger.setMockMessageHandler(channel, (message) async {
      requests.add(codec.decodeMessage(message)! as List<Object?>);
      await gate.future;
      return codec.encodeMessage([page]);
    });
    addTearDown(() => messenger.setMockMessageHandler(channel, null));
    await mount(tester);
    MusicReader? reader() => MusicLibraryScope.of(tester.element(find.byType(PlayerSheet)));
    expect(reader(), isNull);
    events.add(_player()..libraryRevision = 3);
    await tester.pump();
    expect(requests, isEmpty);
    final first = reader()!;
    final pending = first(0, 4);
    events.add(_player(playing: true));
    expect(reader(), same(first));
    events.add(_player()..libraryRevision = 4);
    gate.complete();
    expect(await pending, isNull);
    expect(await first(4, 50), isNull);
    final current = reader()!;
    expect(await current(0, 4), page);
    events.add(Connection(ready: false));
    events.add(_player()..libraryRevision = 4);
    expect(await current(4, 50), isNull);
    final restored = reader()!;
    expect(await restored(0, 4), page);
    messenger.setMockMessageHandler(
      channel,
      (_) async => codec.encodeMessage(['host', 'error', null]),
    );
    expect((await restored(0, 4))?.problem, PlaybackProblem.failed);
    messenger.setMockMessageHandler(channel, (_) async => null);
    expect((await restored(0, 4))?.problem, PlaybackProblem.disconnected);
    await tester.pumpWidget(const SizedBox());
    expect(await restored(4, 50), isNull);
    expect(requests, [
      [3, 0, 4],
      [4, 0, 4],
      [4, 0, 4],
    ]);
    expect(commands, isEmpty);
  });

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
    final mini = find.byType(PlayButton);
    final entering = tester.getTopLeft(mini).dy;
    expect(entering, lessThan(top.dy));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(mini).dy, lessThan(entering));
    expect(tester.getTopLeft(nav), top);

    events.add(
      Player(
        track: Track(id: 'next', title: 'Rivages', artist: 'Lina Mora', liked: false),
        selected: true,
        seekable: true,
        playing: true,
        loadId: 2,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    Finder metadata(String label) =>
        find.descendant(of: find.byType(AnimatedSwitcher), matching: find.text(label));
    for (final text in ['Daybreak', 'Vehicoule', 'Rivages', 'Lina Mora']) {
      expect(metadata(text), findsOneWidget);
    }
    Finder cover(String id, int? loadId) =>
        find.descendant(of: find.byKey(ValueKey((id, loadId))), matching: find.byType(ColoredBox));
    expect(cover(_mediaId, 1), findsWidgets);
    expect(cover('next', 2), findsWidgets);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(cover(_mediaId, 1), findsNothing);
    expect(cover('next', 2), findsWidgets);
    expect(metadata('Daybreak'), findsNothing);
    expect(metadata('Rivages'), findsOneWidget);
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

    events.add(Player(selected: false, playing: false, seekable: false));
    expect(progress.value.fraction, 0);
    events.add(Position(loadId: 1, positionMs: 800, durationMs: 1000, advancing: false));
    expect(progress.value.fraction, 0);
    events.add(Position(positionMs: 400, durationMs: 1000, advancing: false));
    expect(progress.value.fraction, 0);
    await tester.pump();
    expect(player(tester).current, isNull);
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
    expect(player(tester).current!.liked, isFalse);
    expect(player(tester).progress.value.fraction, .3);

    events.add(_player(liked: true));
    await tester.pump();
    expect(player(tester).current!.liked, isTrue);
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
    events.add(Player(selected: false, playing: false, seekable: false));
    await tester.tap(tile);
    expect(commands, isEmpty);
  });

  testWidgets('toggle and favorite recheck selection and readiness before rebuild', (tester) async {
    await mount(tester);
    events.add(Connection(ready: true));
    events.add(_player());
    await tester.pumpAndSettle();
    final mini = find.byType(PlayerSheet);
    final toggle = find.descendant(of: mini, matching: find.byType(AnimatedIcon));
    final favorite = find
        .descendant(of: mini, matching: find.byIcon(Icons.favorite_border_rounded))
        .last;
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
    await tester.tap(find.descendant(of: mini, matching: find.byIcon(Icons.favorite_rounded)).last);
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
    expect(player(tester).current, isNull);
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

  testWidgets('stream errors fence callbacks, late replies and premature snapshots', (t) async {
    await mount(t);
    events.add(Connection(ready: true));
    events.add(_player());
    await t.pumpAndSettle();
    final stale = player(t);
    final old = pending = Completer<PlaybackProblem?>();
    stale.onToggle!();
    events.addError(StateError('channel lost'));
    stale.onToggle!();
    stale.onLike!();
    final clock = t.widget<PlayButton>(find.byType(PlayButton)).clock as PlaybackClock;
    stale.onSeek!(PlaybackSeek(clock, 3000));
    events.add(_player());
    old.complete(PlaybackProblem.storage);
    await t.pump();
    expect(commands, hasLength(1));
    expect(player(t).message, 'Player disconnected');
    expect(player(t).onToggle, isNull);
    expect(player(t).onLike, isNull);
    expect(player(t).onSeek, isNull);
    events.add(Connection(ready: true));
    stale.onToggle!();
    expect(commands, hasLength(1));
    await t.pump();
    pending = null;
    player(t).onToggle!();
    expect(commands, hasLength(2));
    expect(player(t).message, isNull);
  });

  testWidgets('closed event stream blocks even unselected preview commands', (t) async {
    await mount(t);
    events.add(_player(loadId: null));
    await t.pump();
    final stale = player(t);
    final item = stale.tracks.single;
    final start = stale.play(item)!;
    final favorite = stale.favorite(item)!;
    await events.close();
    start();
    favorite();
    await t.pump();
    expect(commands, isEmpty);
    expect(player(t).message, 'Player disconnected');
    expect(player(t).play(item), isNull);
    expect(player(t).favorite(item), isNull);
  });

  testWidgets(
    'real queue fetches lazily, drops stale replies, and refreshes on QueueChanged and libraryRevision',
    (t) async {
      final queueRequests = <(int, int)>[];
      final queueCommands = <QueueCommand>[];
      final fullCommands = <PlaybackCommand>[];
      var nextReply = Completer<QueueSnapshot?>();

      await t.pumpWidget(
        MaterialApp(
          home: PlaybackShell(
            events: events.stream,
            send: (command) {
              fullCommands.add(command);
              return Future<PlaybackProblem?>.value();
            },
            sendQueue: (command) {
              queueCommands.add(command);
              return Future<PlaybackProblem?>.value();
            },
            readQueue: (qRev, lRev) {
              queueRequests.add((qRev, lRev));
              return nextReply.future;
            },
          ),
        ),
      );

      final trackA = Track(id: 'a', title: 'Alpha', artist: 'Art', liked: false);
      final trackB = Track(id: 'b', title: 'Beta', artist: 'Art', liked: false);
      final trackC = Track(id: 'c', title: 'Gamma', artist: 'Art', liked: true);

      events.add(Connection(ready: true));
      events.add(
        Player(
          track: trackA,
          choices: [trackA, trackB],
          selected: true,
          seekable: true,
          playing: true,
          loadId: 1,
          libraryRevision: 0,
          queueRevision: 0,
          repeatMode: PlaybackRepeatMode.all,
          shuffle: true,
        ),
      );
      await t.pump();
      expect(queueRequests, [(0, 0)]);
      expect(player(t).repeatMode, PlaybackRepeatMode.all);
      expect(player(t).shuffle, isTrue);

      // QueueChanged supersedes the in-flight (0, 0) fetch before it resolves.
      final staleReply = nextReply;
      nextReply = Completer<QueueSnapshot?>();
      events.add(QueueChanged(revision: 1));
      await t.pump();
      expect(queueRequests, [(0, 0), (1, 0)]);

      staleReply.complete(
        QueueSnapshot(
          version: 1,
          currentIndex: 0,
          currentEntryId: 10,
          entries: [QueueEntry(entryId: 10, track: trackA)],
        ),
      );
      await t.pump();
      expect(player(t).queue, isNull);

      final snap1 = QueueSnapshot(
        version: 2,
        currentIndex: 0,
        currentEntryId: 10,
        entries: [
          QueueEntry(entryId: 10, track: trackA),
          QueueEntry(entryId: 11, track: trackB),
          QueueEntry(entryId: 12, track: trackC),
        ],
      );
      nextReply.complete(snap1);
      await t.pump();
      expect(player(t).queue, snap1);

      // Queue transport & mutation callbacks dispatch fenced QueueCommands.
      player(t).onNext!();
      player(t).onPrevious!();
      player(t).onToggleShuffle!();
      player(t).onCycleRepeat!();
      player(t).jumpToEntry!(snap1.entries[2])!();
      player(t).removeEntry!(snap1.entries[1])!();
      player(t).moveEntry!(snap1.entries[2], 1)!();
      player(t).onClearQueue!();
      expect(queueCommands.map((c) => c.action).toList(), [
        QueueAction.next,
        QueueAction.previous,
        QueueAction.toggleShuffle,
        QueueAction.cycleRepeat,
        QueueAction.jumpToEntry,
        QueueAction.removeEntry,
        QueueAction.moveEntry,
        QueueAction.clearQueue,
      ]);
      expect(queueCommands[4].queueVersion, 2);
      expect(queueCommands[4].entryId, 12);
      expect(queueCommands[6].entryId, 12);
      expect(queueCommands[6].toIndex, 1);
      expect(queueCommands[7].queueVersion, 2);

      // Queue favorite sends fromQueue: true; Home track start sends multi-track queueIds.
      player(t).favoriteQueueEntry!(snap1.entries[2])!();
      player(t).play(trackB)!();
      expect(fullCommands, hasLength(2));
      expect(fullCommands[0].action, PlaybackAction.favorite);
      expect(fullCommands[0].mediaId, 'c');
      expect(fullCommands[0].fromQueue, isTrue);
      expect(fullCommands[1].action, PlaybackAction.start);
      expect(fullCommands[1].mediaId, 'b');
      expect(fullCommands[1].queueIds, ['a', 'b']);

      // Stale captured mutation callbacks (e.g. an open overflow menu while queue mutated)
      // are dropped locally without IPC or an error banner.
      final staleMove = player(t).moveEntry!(snap1.entries[2], 1)!;
      final staleClear = player(t).onClearQueue!;
      final countBeforeStale = queueCommands.length;

      // Library revision bump refreshes queue liked flags.
      nextReply = Completer<QueueSnapshot?>();
      events.add(
        Player(
          track: trackA,
          choices: [trackA, trackB],
          selected: true,
          seekable: true,
          playing: true,
          loadId: 1,
          libraryRevision: 1,
          queueRevision: 1,
          repeatMode: PlaybackRepeatMode.one,
          shuffle: false,
        ),
      );
      await t.pump();
      expect(queueRequests, [(0, 0), (1, 0), (1, 1)]);
      final snap2 = QueueSnapshot(
        version: 3,
        currentIndex: 0,
        currentEntryId: 10,
        entries: [
          QueueEntry(entryId: 10, track: trackA),
          QueueEntry(
            entryId: 11,
            track: Track(id: 'b', title: 'Beta', artist: 'Art', liked: true),
          ),
        ],
      );
      nextReply.complete(snap2);
      await t.pump();
      expect(player(t).queue, snap2);
      expect(player(t).repeatMode, PlaybackRepeatMode.one);
      expect(player(t).shuffle, isFalse);

      staleMove();
      staleClear();
      await t.pump();
      expect(queueCommands, hasLength(countBeforeStale));
      expect(player(t).message, isNull);

      // Reconnect marks queue stale and refetches on next Player/QueueChanged.
      nextReply = Completer<QueueSnapshot?>();
      events.add(Connection(ready: false));
      events.add(Connection(ready: true));
      events.add(QueueChanged(revision: 1));
      await t.pump();
      expect(queueRequests, [(0, 0), (1, 0), (1, 1), (1, 1)]);
      // A duplicate Player for the same (1, 1) while in-flight does not start a second fetch.
      events.add(
        Player(
          track: trackA,
          choices: [trackA, trackB],
          selected: true,
          seekable: true,
          playing: false,
          loadId: 1,
          libraryRevision: 1,
          queueRevision: 1,
          repeatMode: PlaybackRepeatMode.one,
          shuffle: false,
        ),
      );
      await t.pump();
      expect(queueRequests, [(0, 0), (1, 0), (1, 1), (1, 1)]);
      // A failed fetch marks queue stale so the next event retries.
      nextReply.completeError(StateError('transient'));
      await t.pump();
      nextReply = Completer<QueueSnapshot?>();
      events.add(QueueChanged(revision: 1));
      await t.pump();
      expect(queueRequests, [(0, 0), (1, 0), (1, 1), (1, 1), (1, 1)]);
      nextReply.complete(snap2);
      await t.pump();

      // Clearing selection drops the cached queue snapshot.
      events.add(Player(selected: false, playing: false, seekable: false));
      await t.pump();
      expect(player(t).queue, isNull);
    },
  );
}
