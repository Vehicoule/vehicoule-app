import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';

const _playlistsChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlists';
const _playlistPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlistPage';
const _candidatesChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlistCandidates';
const _shuffleChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.shufflePlaylist';
const _editChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.editPlaylist';

Player _snapshot({
  int? revision,
  String id = 'current',
  int? loadId,
  bool selected = false,
  bool playing = false,
  bool liked = false,
}) => Player(
  track: Track(id: id, title: 'Current', artist: 'Artist', liked: liked),
  loadId: loadId,
  selected: selected,
  seekable: selected,
  playing: playing,
  libraryRevision: revision,
);

void main() {
  test('pigeon codec round-trips L6 playlist models, edits, results, track and command', () {
    const codec = PlaybackApi.pigeonChannelCodec;
    final playlist = MusicPlaylist(
      id: 'pl-1',
      title: 'Road Trip',
      version: 'v42',
      count: 2,
      artworkAsset: 'sillage.jpg',
    );
    final playlistTrack = Track(
      id: 'trk-1',
      title: 'Sillage',
      artist: 'Lina Mora',
      liked: true,
      artworkAsset: 'sillage.jpg',
      playlistId: 'pl-1',
    );
    final values = <Object>[
      playlist,
      MusicPlaylist(id: 'pl-empty', title: 'Empty', version: 'v1', count: 0),
      PlaylistDirectory(items: [playlist]),
      PlaylistDirectory(items: [], problem: PlaybackProblem.storage),
      PlaylistPage(playlist: playlist, tracks: [playlistTrack, playlistTrack]),
      PlaylistPage(tracks: [], problem: PlaybackProblem.unavailable),
      for (final action in PlaylistAction.values) action,
      PlaylistEdit(action: PlaylistAction.create, title: 'New List'),
      PlaylistEdit(action: PlaylistAction.rename, id: 'pl-1', version: 'v1', title: 'Renamed'),
      PlaylistEdit(action: PlaylistAction.append, id: 'pl-1', version: 'v2', trackId: 'trk-1'),
      PlaylistEdit(action: PlaylistAction.remove, id: 'pl-1', version: 'v3', position: 0),
      PlaylistEdit(action: PlaylistAction.move, id: 'pl-1', version: 'v4', position: 3, target: 1),
      PlaylistEdit(action: PlaylistAction.delete, id: 'pl-1', version: 'v5'),
      PlaylistResult(stale: false, id: 'pl-1'),
      PlaylistResult(stale: true),
      PlaylistResult(stale: false, problem: PlaybackProblem.storage),
      playlistTrack,
      PlaybackCommand(
        action: PlaybackAction.start,
        mediaId: 'trk-1',
        playing: false,
        liked: true,
        playlistId: 'pl-1',
      ),
    ];

    for (final value in values) {
      final encoded = codec.encodeMessage([value]);
      final decoded = codec.decodeMessage(encoded) as List<Object?>;
      expect(decoded.single, value);
    }
  });

  testWidgets(
    'playlist reads forward positional args, preserve duplicates/playlistId and fence revisions, epochs, errors and disposal',
    (tester) async {
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(() async {
        if (!events.isClosed) await events.close();
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;

      final dirRequests = <List<Object?>>[];
      final pageRequests = <List<Object?>>[];
      final candidateRequests = <List<Object?>>[];
      final shuffleRequests = <List<Object?>>[];
      Completer<void>? dirGate;
      Completer<void>? pageGate;
      Completer<void>? candidateGate;
      Completer<void>? shuffleGate;

      final playlist = MusicPlaylist(
        id: 'pl-1',
        title: 'Road Trip',
        version: 'v1',
        count: 2,
        artworkAsset: 'sillage.jpg',
      );
      final plTrack = Track(
        id: 'trk-1',
        title: 'Sillage',
        artist: 'Lina Mora',
        liked: false,
        playlistId: 'pl-1',
      );
      final candidate = Track(id: 'trk-2', title: 'Mauve', artist: 'Romy Vale', liked: true);

      messenger.setMockMessageHandler(_playlistsChannel, (message) async {
        dirRequests.add(codec.decodeMessage(message)! as List<Object?>);
        await dirGate?.future;
        return codec.encodeMessage([
          PlaylistDirectory(items: [playlist]),
        ]);
      });
      messenger.setMockMessageHandler(_playlistPageChannel, (message) async {
        pageRequests.add(codec.decodeMessage(message)! as List<Object?>);
        await pageGate?.future;
        return codec.encodeMessage([
          PlaylistPage(playlist: playlist, tracks: [plTrack, plTrack]),
        ]);
      });
      messenger.setMockMessageHandler(_candidatesChannel, (message) async {
        candidateRequests.add(codec.decodeMessage(message)! as List<Object?>);
        await candidateGate?.future;
        return codec.encodeMessage([
          MusicPage(tracks: [candidate]),
        ]);
      });
      messenger.setMockMessageHandler(_shuffleChannel, (message) async {
        shuffleRequests.add(codec.decodeMessage(message)! as List<Object?>);
        await shuffleGate?.future;
        return codec.encodeMessage([
          MusicPage(tracks: [plTrack]),
        ]);
      });
      addTearDown(() {
        messenger.setMockMessageHandler(_playlistsChannel, null);
        messenger.setMockMessageHandler(_playlistPageChannel, null);
        messenger.setMockMessageHandler(_candidatesChannel, null);
        messenger.setMockMessageHandler(_shuffleChannel, null);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: PlaybackShell(events: events.stream, send: (_) async => null),
        ),
      );
      MusicLibrary library() =>
          MusicLibraryScope.scopeOf(tester.element(find.byType(PlayerSheet)))!.notifier!;

      events.add(_snapshot(revision: 3));
      await tester.pump();
      final reader3 = library().value!;

      expect(await library().playlists(reader3, 0, 20), PlaylistDirectory(items: [playlist]));
      final page = await library().playlistPage(reader3, 'pl-1', 0, 40);
      expect(page, PlaylistPage(playlist: playlist, tracks: [plTrack, plTrack]));
      expect(page!.tracks, hasLength(2));
      expect(page.tracks.every((t) => t.playlistId == 'pl-1'), isTrue);
      expect(await library().playlistCandidates(reader3, 0, 30), MusicPage(tracks: [candidate]));
      final shuffled = await library().shufflePlaylist(reader3, 'pl-1', 'trk-9');
      expect(shuffled, MusicPage(tracks: [plTrack]));
      expect(shuffled!.tracks.single.playlistId, 'pl-1');
      expect(await library().shufflePlaylist(reader3, 'pl-1', null), MusicPage(tracks: [plTrack]));

      // Revision bump invalidates in-flight reads.
      dirGate = Completer<void>();
      pageGate = Completer<void>();
      candidateGate = Completer<void>();
      shuffleGate = Completer<void>();
      final pendingDir = library().playlists(reader3, 20, 20);
      final pendingPage = library().playlistPage(reader3, 'pl-1', 40, 40);
      final pendingCand = library().playlistCandidates(reader3, 30, 30);
      final pendingShuffle = library().shufflePlaylist(reader3, 'pl-1', 'trk-1');
      events.add(_snapshot(revision: 4));
      dirGate.complete();
      pageGate.complete();
      candidateGate.complete();
      shuffleGate.complete();
      dirGate = pageGate = candidateGate = shuffleGate = null;
      expect(await pendingDir, isNull);
      expect(await pendingPage, isNull);
      expect(await pendingCand, isNull);
      expect(await pendingShuffle, isNull);

      // Stale reader rejected before calling Pigeon.
      expect(await library().playlists(reader3, 0, 20), isNull);
      expect(await library().playlistPage(reader3, 'pl-1', 0, 40), isNull);
      expect(await library().playlistCandidates(reader3, 0, 30), isNull);
      expect(await library().shufflePlaylist(reader3, 'pl-1', null), isNull);

      // Stream loss bumps epoch and expires in-flight reads even when revision repeats.
      final reader4 = library().value!;
      dirGate = Completer<void>();
      pageGate = Completer<void>();
      candidateGate = Completer<void>();
      shuffleGate = Completer<void>();
      final lostDir = library().playlists(reader4, 0, 10);
      final lostPage = library().playlistPage(reader4, 'pl-1', 0, 10);
      final lostCand = library().playlistCandidates(reader4, 0, 10);
      final lostShuffle = library().shufflePlaylist(reader4, 'pl-1', null);
      events.addError(StateError('disconnected'));
      events.add(_snapshot(revision: 4));
      dirGate.complete();
      pageGate.complete();
      candidateGate.complete();
      shuffleGate.complete();
      dirGate = pageGate = candidateGate = shuffleGate = null;
      expect(await lostDir, isNull);
      expect(await lostPage, isNull);
      expect(await lostCand, isNull);
      expect(await lostShuffle, isNull);

      // Reattachment repeating the same revision invalidates previous reader.
      final reader4b = library().value!;
      events.add(Connection(ready: false));
      events.add(_snapshot(revision: 4));
      expect(await library().playlists(reader4b, 0, 20), isNull);
      expect(await library().playlistPage(reader4b, 'pl-1', 0, 40), isNull);
      expect(await library().playlistCandidates(reader4b, 0, 30), isNull);
      expect(await library().shufflePlaylist(reader4b, 'pl-1', null), isNull);

      final restored = library().value!;
      // PlatformException maps host vs channel-error cleanly.
      for (final ch in [
        _playlistsChannel,
        _playlistPageChannel,
        _candidatesChannel,
        _shuffleChannel,
      ]) {
        messenger.setMockMessageHandler(
          ch,
          (_) async => codec.encodeMessage(['host', 'boom', null]),
        );
      }
      expect((await library().playlists(restored, 0, 20))?.problem, PlaybackProblem.failed);
      expect(
        (await library().playlistPage(restored, 'pl-1', 0, 40))?.problem,
        PlaybackProblem.failed,
      );
      expect(
        (await library().playlistCandidates(restored, 0, 30))?.problem,
        PlaybackProblem.failed,
      );
      expect(
        (await library().shufflePlaylist(restored, 'pl-1', null))?.problem,
        PlaybackProblem.failed,
      );

      for (final ch in [
        _playlistsChannel,
        _playlistPageChannel,
        _candidatesChannel,
        _shuffleChannel,
      ]) {
        messenger.setMockMessageHandler(ch, (_) async => null);
      }
      expect((await library().playlists(restored, 0, 20))?.problem, PlaybackProblem.disconnected);
      expect(
        (await library().playlistPage(restored, 'pl-1', 0, 40))?.problem,
        PlaybackProblem.disconnected,
      );
      expect(
        (await library().playlistCandidates(restored, 0, 30))?.problem,
        PlaybackProblem.disconnected,
      );
      expect(
        (await library().shufflePlaylist(restored, 'pl-1', null))?.problem,
        PlaybackProblem.disconnected,
      );

      // PlatformException arriving after invalidation returns null, not stale error.
      final errGate = Completer<void>();
      messenger.setMockMessageHandler(_playlistPageChannel, (_) async {
        await errGate.future;
        return null;
      });
      final staleErr = library().playlistPage(restored, 'pl-1', 0, 40);
      events.add(_snapshot(revision: 5));
      errGate.complete();
      expect(await staleErr, isNull);

      // Disposal invalidates reader.
      final lib = library();
      final latest = lib.value!;
      await tester.pumpWidget(const SizedBox.shrink());
      expect(await lib.playlists(latest, 0, 20), isNull);
      expect(await lib.playlistPage(latest, 'pl-1', 0, 40), isNull);
      expect(await lib.playlistCandidates(latest, 0, 30), isNull);
      expect(await lib.shufflePlaylist(latest, 'pl-1', null), isNull);

      expect(dirRequests, [
        [3, 0, 20],
        [3, 20, 20],
        [4, 0, 10],
      ]);
      expect(pageRequests, [
        [3, 'pl-1', 0, 40],
        [3, 'pl-1', 40, 40],
        [4, 'pl-1', 0, 10],
      ]);
      expect(candidateRequests, [
        [3, 0, 30],
        [3, 30, 30],
        [4, 0, 10],
      ]);
      expect(shuffleRequests, [
        [3, 'pl-1', 'trk-9'],
        [3, 'pl-1', null],
        [3, 'pl-1', 'trk-1'],
        [4, 'pl-1', null],
      ]);
    },
  );

  testWidgets(
    'editPlaylist tolerates own revision bump, preserves stale/problem replies, and expires on stale reader, detach or disposal',
    (tester) async {
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(() async {
        if (!events.isClosed) await events.close();
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;

      final calls = <List<Object?>>[];
      Completer<void>? gate;
      PlaylistResult? reply = PlaylistResult(stale: false, id: 'pl-new');

      messenger.setMockMessageHandler(_editChannel, (message) async {
        calls.add(codec.decodeMessage(message)! as List<Object?>);
        await gate?.future;
        return codec.encodeMessage([reply]);
      });
      addTearDown(() => messenger.setMockMessageHandler(_editChannel, null));

      await tester.pumpWidget(
        MaterialApp(
          home: PlaybackShell(events: events.stream, send: (_) async => null),
        ),
      );
      MusicLibrary library() =>
          MusicLibraryScope.scopeOf(tester.element(find.byType(PlayerSheet)))!.notifier!;

      events.add(_snapshot(revision: 5));
      await tester.pump();
      final reader5 = library().value!;

      // Create succeeds and returns created ID.
      final createEdit = PlaylistEdit(action: PlaylistAction.create, title: 'Mix');
      expect(
        await library().editPlaylist(reader5, createEdit),
        PlaylistResult(stale: false, id: 'pl-new'),
      );

      // Own library revision bump arriving before the Pigeon reply does NOT expire the edit result.
      gate = Completer<void>();
      reply = PlaylistResult(stale: false, id: 'pl-new');
      final renameEdit = PlaylistEdit(
        action: PlaylistAction.rename,
        id: 'pl-new',
        version: 'v1',
        title: 'Road Mix',
      );
      final inFlight = library().editPlaylist(reader5, renameEdit);
      events.add(_snapshot(revision: 6));
      gate.complete();
      gate = null;
      expect(await inFlight, PlaylistResult(stale: false, id: 'pl-new'));

      // Stale reader rejected before calling Pigeon.
      expect(await library().editPlaylist(reader5, renameEdit), isNull);

      // Stale CAS result is returned intact (not turned into null or problem).
      final reader6 = library().value!;
      reply = PlaylistResult(stale: true);
      final moveEdit = PlaylistEdit(
        action: PlaylistAction.move,
        id: 'pl-new',
        version: 'v1',
        position: 2,
        target: 0,
      );
      expect(await library().editPlaylist(reader6, moveEdit), PlaylistResult(stale: true));

      // Host problem is preserved.
      reply = PlaylistResult(stale: false, problem: PlaybackProblem.storage);
      final deleteEdit = PlaylistEdit(action: PlaylistAction.delete, id: 'pl-new', version: 'v2');
      expect(
        await library().editPlaylist(reader6, deleteEdit),
        PlaylistResult(stale: false, problem: PlaybackProblem.storage),
      );

      // Host null (expired before execution) returns null.
      reply = null;
      expect(await library().editPlaylist(reader6, deleteEdit), isNull);

      // Stream loss while in-flight expires reply even if a fresh session later attaches.
      gate = Completer<void>();
      reply = PlaylistResult(stale: false, id: 'pl-new');
      final lost = library().editPlaylist(reader6, deleteEdit);
      events.addError(StateError('disconnected'));
      events.add(_snapshot(revision: 7));
      gate.complete();
      gate = null;
      expect(await lost, isNull);

      // PlatformException maps host vs channel-error when attached.
      final reader7 = library().value!;
      messenger.setMockMessageHandler(
        _editChannel,
        (_) async => codec.encodeMessage(['host', 'boom', null]),
      );
      expect(
        await library().editPlaylist(reader7, createEdit),
        PlaylistResult(stale: false, problem: PlaybackProblem.failed),
      );

      messenger.setMockMessageHandler(_editChannel, (_) async => null);
      expect(
        await library().editPlaylist(reader7, createEdit),
        PlaylistResult(stale: false, problem: PlaybackProblem.disconnected),
      );

      // PlatformException arriving after stream loss returns null, not a stale problem.
      final errGate = Completer<void>();
      messenger.setMockMessageHandler(_editChannel, (_) async {
        await errGate.future;
        return null;
      });
      final detachedErr = library().editPlaylist(reader7, createEdit);
      events.addError(StateError('disconnected'));
      errGate.complete();
      expect(await detachedErr, isNull);

      // Disposal expires an in-flight edit.
      events.add(_snapshot(revision: 8));
      await tester.pump();
      final reader8 = library().value!;
      final disposeGate = Completer<void>();
      messenger.setMockMessageHandler(_editChannel, (_) async {
        await disposeGate.future;
        return codec.encodeMessage([PlaylistResult(stale: false, id: 'pl-new')]);
      });
      final disposed = library().editPlaylist(reader8, createEdit);
      await tester.pumpWidget(const SizedBox.shrink());
      disposeGate.complete();
      expect(await disposed, isNull);

      expect(calls, [
        [5, createEdit],
        [5, renameEdit],
        [6, moveEdit],
        [6, deleteEdit],
        [6, deleteEdit],
        [6, deleteEdit],
      ]);
    },
  );

  testWidgets(
    'scope.command forwards Track.playlistId, rejects conflicting origins and delegates active track start to toggle',
    (tester) async {
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(() async {
        if (!events.isClosed) await events.close();
      });
      final commands = <PlaybackCommand>[];

      await tester.pumpWidget(
        MaterialApp(
          home: PlaybackShell(
            events: events.stream,
            send: (command) async {
              commands.add(command);
              return null;
            },
          ),
        ),
      );
      MusicLibraryScope scope() =>
          MusicLibraryScope.scopeOf(tester.element(find.byType(PlayerSheet)))!;

      events.add(_snapshot(revision: 1));
      await tester.pump();
      final reader = scope().notifier!.value!;

      final playlistTrack = Track(
        id: 'trk-pl',
        title: 'Sillage',
        artist: 'Lina Mora',
        liked: false,
        playlistId: 'pl-1',
      );
      final likedTrack = Track(id: 'trk-liked', title: 'Liked', artist: 'Band', liked: true);
      final conflictParentPlaylist = Track(
        id: 'trk-bad-1',
        title: 'Bad 1',
        artist: 'Band',
        liked: false,
        parentId: 'alb-1',
        playlistId: 'pl-1',
      );
      final conflictListeningPlaylist = Track(
        id: 'trk-bad-2',
        title: 'Bad 2',
        artist: 'Band',
        liked: false,
        listening: ListeningInfo(occurrence: 1, startedAtMs: 1000, plays: 1),
        playlistId: 'pl-1',
      );

      expect(await scope().command(reader, PlaybackAction.start, playlistTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, playlistTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, likedTrack), isTrue);

      // Conflicting origins must be rejected without calling send.
      expect(await scope().command(reader, PlaybackAction.start, conflictParentPlaylist), isFalse);
      expect(
        await scope().command(reader, PlaybackAction.favorite, conflictParentPlaylist),
        isFalse,
      );
      expect(
        await scope().command(reader, PlaybackAction.start, conflictListeningPlaylist),
        isFalse,
      );

      expect(commands, hasLength(3));
      expect(commands[0].action, PlaybackAction.start);
      expect(commands[0].mediaId, 'trk-pl');
      expect(commands[0].playlistId, 'pl-1');
      expect(commands[0].parentId, isNull);
      expect(commands[0].fromLikedTracks, isNull);
      expect(commands[0].fromListening, isNull);

      expect(commands[1].action, PlaybackAction.favorite);
      expect(commands[1].mediaId, 'trk-pl');
      expect(commands[1].liked, isFalse);
      expect(commands[1].playlistId, 'pl-1');
      expect(commands[1].parentId, isNull);
      expect(commands[1].fromLikedTracks, isNull);
      expect(commands[1].fromListening, isNull);

      expect(commands[2].fromLikedTracks, isTrue);
      expect(commands[2].fromListening, isNull);
      expect(commands[2].parentId, isNull);
      expect(commands[2].playlistId, isNull);

      // Tapping start on already-selected playlist track delegates to toggle without playlistId.
      events.add(Connection(ready: true));
      events.add(_snapshot(revision: 2, id: 'trk-pl', loadId: 9, selected: true, playing: true));
      await tester.pump();
      // Stale reader rejected.
      expect(await scope().command(reader, PlaybackAction.favorite, playlistTrack), isFalse);

      final reader2 = scope().notifier!.value!;
      // Conflicting origin is rejected even when its ID matches the currently selected track.
      final conflictSelected = Track(
        id: 'trk-pl',
        title: 'Bad',
        artist: 'Band',
        liked: false,
        parentId: 'alb-1',
        playlistId: 'pl-1',
      );
      expect(await scope().command(reader2, PlaybackAction.start, conflictSelected), isFalse);

      expect(await scope().command(reader2, PlaybackAction.start, playlistTrack), isTrue);
      expect(commands.last.action, PlaybackAction.toggle);
      expect(commands.last.mediaId, 'trk-pl');
      expect(commands.last.playlistId, isNull);
      expect(commands.last.parentId, isNull);
    },
  );
}
