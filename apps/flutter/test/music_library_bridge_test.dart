import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';

const _directoryChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.directoryPage';
const _detailChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.detailPage';
const _favoriteChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.favoriteDestination';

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
  test('pigeon codec round-trips L5 overview, track, destination, directory and command', () {
    const codec = PlaybackApi.pigeonChannelCodec;
    final values = <Object>[
      MusicOverview(
        savedTracks: 12,
        likedTracks: 3,
        hasHistory: true,
        hasAlbums: true,
        hasArtists: false,
      ),
      MusicOverview(savedTracks: 1, likedTracks: 0),
      Track(
        id: 'trk-2',
        title: 'Disc Two Opener',
        artist: 'Band',
        liked: false,
        discNumber: 2,
        trackNumber: 1,
        parentId: 'alb-1',
      ),
      MusicDestination(
        id: 'alb-1',
        title: 'Discovery',
        artist: false,
        liked: true,
        subtitle: 'Band',
        artworkAsset: 'sillage.jpg',
      ),
      DirectoryPage(
        items: [MusicDestination(id: 'art-1', title: 'Band', artist: true, liked: false)],
        problem: PlaybackProblem.storage,
      ),
      PlaybackCommand(
        action: PlaybackAction.start,
        mediaId: 'trk-2',
        playing: false,
        liked: false,
        parentId: 'alb-1',
      ),
    ];
    for (final value in values) {
      final encoded = codec.encodeMessage([value]);
      final decoded = codec.decodeMessage(encoded) as List<Object?>;
      expect(decoded.single, value);
    }
  });

  testWidgets('directoryPage and detailPage fence revisions, reattachment, errors and disposal', (
    tester,
  ) async {
    final events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(() async {
      if (!events.isClosed) await events.close();
    });
    final messenger = tester.binding.defaultBinaryMessenger;
    const codec = PlaybackApi.pigeonChannelCodec;
    final dirRequests = <List<Object?>>[];
    final detailRequests = <List<Object?>>[];
    Completer<void>? dirGate;
    Completer<void>? detailGate;

    final album = MusicDestination(
      id: 'alb-1',
      title: 'Discovery',
      artist: false,
      liked: true,
      subtitle: 'Band',
    );
    final artist = MusicDestination(id: 'art-1', title: 'Band', artist: true, liked: true);
    final detailTrack = Track(
      id: 'trk-2',
      title: 'Part Two',
      artist: 'Band',
      liked: false,
      discNumber: 2,
      trackNumber: 1,
      parentId: 'alb-1',
    );

    messenger.setMockMessageHandler(_directoryChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      dirRequests.add(args);
      await dirGate?.future;
      final artists = args[1]! as bool;
      return codec.encodeMessage([
        DirectoryPage(items: [artists ? artist : album]),
      ]);
    });
    messenger.setMockMessageHandler(_detailChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      detailRequests.add(args);
      await detailGate?.future;
      return codec.encodeMessage([
        MusicPage(tracks: [detailTrack]),
      ]);
    });
    addTearDown(() {
      messenger.setMockMessageHandler(_directoryChannel, null);
      messenger.setMockMessageHandler(_detailChannel, null);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: PlaybackShell(events: events.stream, send: (_) async => null),
      ),
    );
    MusicLibraryScope scope() =>
        MusicLibraryScope.scopeOf(tester.element(find.byType(PlayerSheet)))!;

    expect(scope().notifier!.value, isNull);
    events.add(_snapshot(revision: 3));
    await tester.pump();
    final library = scope().notifier!;
    final first = library.value!;
    expect(dirRequests, isEmpty);
    expect(detailRequests, isEmpty);

    expect(await library.directoryPage(first, false, false, 0, 20), DirectoryPage(items: [album]));
    expect(await library.directoryPage(first, true, true, 0, 10), DirectoryPage(items: [artist]));
    expect(await library.detailPage(first, 'alb-1', 0, 40), MusicPage(tracks: [detailTrack]));

    // In-flight reads expire when a new library revision arrives.
    dirGate = Completer<void>();
    detailGate = Completer<void>();
    final pendingDir = library.directoryPage(first, false, false, 20, 20);
    final pendingDetail = library.detailPage(first, 'alb-1', 40, 40);
    events.add(_snapshot(revision: 4));
    dirGate.complete();
    detailGate.complete();
    dirGate = null;
    detailGate = null;
    expect(await pendingDir, isNull);
    expect(await pendingDetail, isNull);

    // Calling with a stale reader must not hit Pigeon.
    expect(await library.directoryPage(first, false, false, 0, 20), isNull);
    expect(await library.detailPage(first, 'alb-1', 0, 40), isNull);

    final second = library.value!;
    expect(await library.directoryPage(second, false, false, 0, 20), DirectoryPage(items: [album]));
    expect(await library.detailPage(second, 'alb-1', 0, 40), MusicPage(tracks: [detailTrack]));

    // Reattachment repeating the same revision invalidates the previous reader.
    events.add(Connection(ready: false));
    events.add(_snapshot(revision: 4));
    expect(await library.directoryPage(second, false, false, 0, 20), isNull);
    expect(await library.detailPage(second, 'alb-1', 0, 40), isNull);
    final restored = library.value!;
    expect(await library.detailPage(restored, 'alb-1', 0, 40), MusicPage(tracks: [detailTrack]));

    // PlatformException maps host errors vs missing channel cleanly.
    messenger.setMockMessageHandler(
      _directoryChannel,
      (_) async => codec.encodeMessage(['host', 'boom', null]),
    );
    messenger.setMockMessageHandler(
      _detailChannel,
      (_) async => codec.encodeMessage(['host', 'boom', null]),
    );
    expect(
      (await library.directoryPage(restored, false, false, 0, 20))?.problem,
      PlaybackProblem.failed,
    );
    expect((await library.detailPage(restored, 'alb-1', 0, 40))?.problem, PlaybackProblem.failed);

    messenger.setMockMessageHandler(_directoryChannel, (_) async => null);
    messenger.setMockMessageHandler(_detailChannel, (_) async => null);
    expect(
      (await library.directoryPage(restored, false, false, 0, 20))?.problem,
      PlaybackProblem.disconnected,
    );
    expect(
      (await library.detailPage(restored, 'alb-1', 0, 40))?.problem,
      PlaybackProblem.disconnected,
    );

    // Disposal invalidates the reader.
    await tester.pumpWidget(const SizedBox.shrink());
    expect(await library.directoryPage(restored, false, false, 0, 20), isNull);
    expect(await library.detailPage(restored, 'alb-1', 0, 40), isNull);

    expect(dirRequests, [
      [3, false, false, 0, 20],
      [3, true, true, 0, 10],
      [3, false, false, 20, 20],
      [4, false, false, 0, 20],
    ]);
    expect(detailRequests, [
      [3, 'alb-1', 0, 40],
      [3, 'alb-1', 40, 40],
      [4, 'alb-1', 0, 40],
      [4, 'alb-1', 0, 40],
    ]);
  });

  testWidgets(
    'favoriteDestination survives its own revision bump but fails on stale, error or detach',
    (tester) async {
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(() async {
        if (!events.isClosed) await events.close();
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      final calls = <List<Object?>>[];
      Completer<void>? gate;
      PlaybackProblem? replyProblem;

      messenger.setMockMessageHandler(_favoriteChannel, (message) async {
        calls.add(codec.decodeMessage(message)! as List<Object?>);
        await gate?.future;
        return codec.encodeMessage([replyProblem]);
      });
      addTearDown(() => messenger.setMockMessageHandler(_favoriteChannel, null));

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

      // Normal desired-value favorite succeeds.
      expect(await library().favoriteDestination(reader5, 'alb-1', true), isTrue);

      // A library revision emitted by the mutation may arrive before the Pigeon reply.
      gate = Completer<void>();
      final inFlight = library().favoriteDestination(reader5, 'alb-1', false);
      events.add(_snapshot(revision: 6));
      gate.complete();
      gate = null;
      expect(await inFlight, isTrue);

      // Stale reader rejected before calling Pigeon.
      expect(await library().favoriteDestination(reader5, 'alb-1', true), isFalse);

      // Host problem returns false.
      final reader6 = library().value!;
      replyProblem = PlaybackProblem.unavailable;
      expect(await library().favoriteDestination(reader6, 'unknown', true), isFalse);
      replyProblem = null;

      // Stream loss while in flight invalidates the reply even if a fresh session later attaches.
      gate = Completer<void>();
      final lost = library().favoriteDestination(reader6, 'art-1', true);
      events.addError(StateError('disconnected'));
      events.add(_snapshot(revision: 7));
      gate.complete();
      gate = null;
      expect(await lost, isFalse);

      // PlatformException returns false.
      final reader7 = library().value!;
      messenger.setMockMessageHandler(_favoriteChannel, (_) async => null);
      expect(await library().favoriteDestination(reader7, 'art-1', false), isFalse);

      expect(calls, [
        [5, 'alb-1', true],
        [5, 'alb-1', false],
        [6, 'unknown', true],
        [6, 'art-1', true],
      ]);
    },
  );

  testWidgets(
    'scope.command forwards Track.parentId and keeps library origins mutually exclusive',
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

      final detailTrack = Track(
        id: 'trk-album',
        title: 'Album Track',
        artist: 'Band',
        liked: false,
        discNumber: 2,
        trackNumber: 3,
        parentId: 'alb-1',
      );
      final likedTrack = Track(id: 'trk-liked', title: 'Liked', artist: 'Band', liked: true);
      final historyTrack = Track(
        id: 'trk-hist',
        title: 'Heard',
        artist: 'Band',
        liked: false,
        listening: ListeningInfo(occurrence: 7, startedAtMs: 1000, plays: 1),
      );

      expect(await scope().command(reader, PlaybackAction.start, detailTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, detailTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, likedTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, historyTrack), isTrue);

      expect(commands, hasLength(4));
      expect(commands[0].action, PlaybackAction.start);
      expect(commands[0].mediaId, 'trk-album');
      expect(commands[0].parentId, 'alb-1');
      expect(commands[0].fromLikedTracks, isNull);
      expect(commands[0].fromListening, isNull);

      expect(commands[1].action, PlaybackAction.favorite);
      expect(commands[1].mediaId, 'trk-album');
      expect(commands[1].liked, isFalse);
      expect(commands[1].parentId, 'alb-1');
      expect(commands[1].fromLikedTracks, isNull);
      expect(commands[1].fromListening, isNull);

      expect(commands[2].fromLikedTracks, isTrue);
      expect(commands[2].fromListening, isNull);
      expect(commands[2].parentId, isNull);

      expect(commands[3].fromLikedTracks, isNull);
      expect(commands[3].fromListening, isTrue);
      expect(commands[3].parentId, isNull);

      // Tapping start on the already-selected detail track delegates to toggle without parentId.
      events.add(Connection(ready: true));
      events.add(_snapshot(revision: 2, id: 'trk-album', loadId: 9, selected: true, playing: true));
      await tester.pump();
      // Stale reader from revision 1 is rejected.
      expect(await scope().command(reader, PlaybackAction.favorite, detailTrack), isFalse);
      expect(commands, hasLength(4));

      final reader2 = scope().notifier!.value!;
      expect(await scope().command(reader2, PlaybackAction.start, detailTrack), isTrue);
      expect(commands.last.action, PlaybackAction.toggle);
      expect(commands.last.mediaId, 'trk-album');
      expect(commands.last.parentId, isNull);
    },
  );
}
