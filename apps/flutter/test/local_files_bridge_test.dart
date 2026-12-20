import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';

const _localFoldersChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.localFolders';
const _localTracksChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.localTracks';
const _pickAudioChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.pickAudio';
const _pickFolderChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.pickFolder';
const _rescanFolderChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.rescanFolder';
const _stopFolderChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.stopFolder';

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
  test('pigeon codec round-trips L7 local folder models, results, track and command', () {
    const codec = PlaybackApi.pigeonChannelCodec;
    final folder = LocalFolder(
      id: 'fld-1',
      title: 'Vinyl Rips',
      count: 14,
      revoked: false,
      failed: false,
    );
    final revokedFolder = LocalFolder(
      id: 'fld-2',
      title: 'SD Card',
      count: 3,
      revoked: true,
      failed: false,
    );
    final failedFolder = LocalFolder(
      id: 'fld-3',
      title: 'Archive',
      count: 0,
      revoked: false,
      failed: true,
    );
    final individualTrack = Track(
      id: 'trk-ind',
      title: 'Sillage',
      artist: 'Lina Mora',
      liked: true,
      artworkAsset: 'sillage.jpg',
      localOrigin: '',
    );
    final folderTrack = Track(
      id: 'trk-fld',
      title: 'Mauve',
      artist: 'Romy Vale',
      liked: false,
      localOrigin: 'fld-1',
    );
    final values = <Object>[
      folder,
      revokedFolder,
      failedFolder,
      FolderPage(items: [folder, revokedFolder, failedFolder]),
      FolderPage(items: [], problem: PlaybackProblem.storage),
      for (final result in FolderResult.values) result,
      individualTrack,
      folderTrack,
      PlaybackCommand(
        action: PlaybackAction.start,
        mediaId: 'trk-ind',
        playing: false,
        liked: true,
        localOrigin: '',
      ),
      PlaybackCommand(
        action: PlaybackAction.favorite,
        mediaId: 'trk-fld',
        playing: false,
        liked: false,
        localOrigin: 'fld-1',
      ),
    ];

    for (final value in values) {
      final encoded = codec.encodeMessage([value]);
      final decoded = codec.decodeMessage(encoded) as List<Object?>;
      expect(decoded.single, value);
    }
  });

  testWidgets('AudioImportApi routes pickAudio, pickFolder, rescanFolder and stopFolder', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const codec = AudioImportApi.pigeonChannelCodec;
    final calls = <List<Object?>>[];

    messenger.setMockMessageHandler(_pickAudioChannel, (message) async {
      calls.add(['pickAudio', codec.decodeMessage(message)]);
      return codec.encodeMessage([AudioImportResult.imported]);
    });
    messenger.setMockMessageHandler(_pickFolderChannel, (message) async {
      calls.add(['pickFolder', codec.decodeMessage(message)]);
      return codec.encodeMessage([FolderResult.completed]);
    });
    messenger.setMockMessageHandler(_rescanFolderChannel, (message) async {
      calls.add(['rescanFolder', codec.decodeMessage(message)]);
      return codec.encodeMessage([FolderResult.revoked]);
    });
    messenger.setMockMessageHandler(_stopFolderChannel, (message) async {
      calls.add(['stopFolder', codec.decodeMessage(message)]);
      return codec.encodeMessage([FolderResult.failed]);
    });
    addTearDown(() {
      messenger.setMockMessageHandler(_pickAudioChannel, null);
      messenger.setMockMessageHandler(_pickFolderChannel, null);
      messenger.setMockMessageHandler(_rescanFolderChannel, null);
      messenger.setMockMessageHandler(_stopFolderChannel, null);
    });

    final api = AudioImportApi();
    expect(await api.pickAudio(), AudioImportResult.imported);
    expect(await api.pickFolder(), FolderResult.completed);
    expect(await api.rescanFolder('fld-1'), FolderResult.revoked);
    expect(await api.stopFolder('fld-2'), FolderResult.failed);

    expect(calls, [
      ['pickAudio', null],
      ['pickFolder', null],
      [
        'rescanFolder',
        ['fld-1'],
      ],
      [
        'stopFolder',
        ['fld-2'],
      ],
    ]);
  });

  testWidgets(
    'localFolders and localTracks forward positional args, preserve localOrigin and fence stale revisions, errors and detach',
    (tester) async {
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(() async {
        if (!events.isClosed) await events.close();
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;

      final folderRequests = <List<Object?>>[];
      final trackRequests = <List<Object?>>[];
      Completer<void>? folderGate;
      Completer<void>? trackGate;

      final folder = LocalFolder(
        id: 'fld-1',
        title: 'Vinyl Rips',
        count: 2,
        revoked: false,
        failed: false,
      );
      final revokedFolder = LocalFolder(
        id: 'fld-2',
        title: 'Removable',
        count: 1,
        revoked: true,
        failed: false,
      );
      final individualTrack = Track(
        id: 'trk-ind',
        title: 'Sillage',
        artist: 'Lina Mora',
        liked: false,
        localOrigin: '',
      );
      final folderTrack = Track(
        id: 'trk-fld',
        title: 'Mauve',
        artist: 'Romy Vale',
        liked: true,
        localOrigin: 'fld-1',
      );

      messenger.setMockMessageHandler(_localFoldersChannel, (message) async {
        folderRequests.add(codec.decodeMessage(message)! as List<Object?>);
        await folderGate?.future;
        return codec.encodeMessage([
          FolderPage(items: [folder, revokedFolder]),
        ]);
      });
      messenger.setMockMessageHandler(_localTracksChannel, (message) async {
        final args = codec.decodeMessage(message)! as List<Object?>;
        trackRequests.add(args);
        await trackGate?.future;
        final folderId = args[1] as String?;
        return codec.encodeMessage([
          MusicPage(tracks: [folderId == null ? individualTrack : folderTrack]),
        ]);
      });
      addTearDown(() {
        messenger.setMockMessageHandler(_localFoldersChannel, null);
        messenger.setMockMessageHandler(_localTracksChannel, null);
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

      final folders = await library().localFolders(reader3, 0, 20);
      expect(folders, FolderPage(items: [folder, revokedFolder]));
      final indPage = await library().localTracks(reader3, null, 0, 40);
      expect(indPage, MusicPage(tracks: [individualTrack]));
      expect(indPage!.tracks.single.localOrigin, '');
      final fldPage = await library().localTracks(reader3, 'fld-1', 0, 40);
      expect(fldPage, MusicPage(tracks: [folderTrack]));
      expect(fldPage!.tracks.single.localOrigin, 'fld-1');

      // Revision bump invalidates in-flight reads.
      folderGate = Completer<void>();
      trackGate = Completer<void>();
      final pendingFolders = library().localFolders(reader3, 20, 20);
      final pendingInd = library().localTracks(reader3, null, 40, 40);
      final pendingFld = library().localTracks(reader3, 'fld-1', 40, 40);
      events.add(_snapshot(revision: 4));
      folderGate.complete();
      trackGate.complete();
      folderGate = trackGate = null;
      expect(await pendingFolders, isNull);
      expect(await pendingInd, isNull);
      expect(await pendingFld, isNull);

      // Stale reader rejected before calling Pigeon.
      expect(await library().localFolders(reader3, 0, 20), isNull);
      expect(await library().localTracks(reader3, null, 0, 40), isNull);
      expect(await library().localTracks(reader3, 'fld-1', 0, 40), isNull);

      // Stream loss bumps epoch and expires in-flight reads even when revision repeats.
      final reader4 = library().value!;
      folderGate = Completer<void>();
      trackGate = Completer<void>();
      final lostFolders = library().localFolders(reader4, 0, 10);
      final lostTracks = library().localTracks(reader4, 'fld-1', 0, 10);
      events.addError(StateError('disconnected'));
      events.add(_snapshot(revision: 4));
      folderGate.complete();
      trackGate.complete();
      folderGate = trackGate = null;
      expect(await lostFolders, isNull);
      expect(await lostTracks, isNull);

      // Reattachment repeating the same revision invalidates previous reader.
      final reader4b = library().value!;
      events.add(Connection(ready: false));
      events.add(_snapshot(revision: 4));
      expect(await library().localFolders(reader4b, 0, 20), isNull);
      expect(await library().localTracks(reader4b, null, 0, 40), isNull);

      final restored = library().value!;
      // PlatformException maps host vs channel-error cleanly.
      for (final ch in [_localFoldersChannel, _localTracksChannel]) {
        messenger.setMockMessageHandler(
          ch,
          (_) async => codec.encodeMessage(['host', 'boom', null]),
        );
      }
      expect((await library().localFolders(restored, 0, 20))?.problem, PlaybackProblem.failed);
      expect((await library().localTracks(restored, null, 0, 40))?.problem, PlaybackProblem.failed);
      expect(
        (await library().localTracks(restored, 'fld-1', 0, 40))?.problem,
        PlaybackProblem.failed,
      );

      for (final ch in [_localFoldersChannel, _localTracksChannel]) {
        messenger.setMockMessageHandler(ch, (_) async => null);
      }
      expect(
        (await library().localFolders(restored, 0, 20))?.problem,
        PlaybackProblem.disconnected,
      );
      expect(
        (await library().localTracks(restored, null, 0, 40))?.problem,
        PlaybackProblem.disconnected,
      );
      expect(
        (await library().localTracks(restored, 'fld-1', 0, 40))?.problem,
        PlaybackProblem.disconnected,
      );

      // PlatformException arriving after invalidation returns null, not a stale error.
      final errGate = Completer<void>();
      messenger.setMockMessageHandler(_localFoldersChannel, (_) async {
        await errGate.future;
        return null;
      });
      final staleErr = library().localFolders(restored, 0, 20);
      events.add(_snapshot(revision: 5));
      errGate.complete();
      expect(await staleErr, isNull);

      // Disposal invalidates in-flight and subsequent reads.
      final lib = library();
      final latest = lib.value!;
      final disposeGate = Completer<void>();
      messenger.setMockMessageHandler(_localTracksChannel, (_) async {
        await disposeGate.future;
        return codec.encodeMessage([
          MusicPage(tracks: [individualTrack]),
        ]);
      });
      final inFlightAtDispose = lib.localTracks(latest, null, 0, 40);
      await tester.pumpWidget(const SizedBox.shrink());
      disposeGate.complete();
      expect(await inFlightAtDispose, isNull);
      expect(await lib.localFolders(latest, 0, 20), isNull);
      expect(await lib.localTracks(latest, null, 0, 40), isNull);

      expect(folderRequests, [
        [3, 0, 20],
        [3, 20, 20],
        [4, 0, 10],
      ]);
      expect(trackRequests, [
        [3, null, 0, 40],
        [3, 'fld-1', 0, 40],
        [3, null, 40, 40],
        [3, 'fld-1', 40, 40],
        [4, 'fld-1', 0, 10],
      ]);
    },
  );

  testWidgets(
    'scope.command forwards Track.localOrigin, enforces exclusive origins and delegates active track start to toggle',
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

      final individualTrack = Track(
        id: 'trk-ind',
        title: 'Sillage',
        artist: 'Lina Mora',
        liked: false,
        localOrigin: '',
      );
      final folderTrack = Track(
        id: 'trk-fld',
        title: 'Mauve',
        artist: 'Romy Vale',
        liked: true,
        localOrigin: 'fld-1',
      );
      final likedTrack = Track(id: 'trk-liked', title: 'Liked', artist: 'Band', liked: true);
      final conflictParentLocal = Track(
        id: 'trk-bad-1',
        title: 'Bad 1',
        artist: 'Band',
        liked: false,
        parentId: 'alb-1',
        localOrigin: '',
      );
      final conflictPlaylistLocal = Track(
        id: 'trk-bad-2',
        title: 'Bad 2',
        artist: 'Band',
        liked: false,
        playlistId: 'pl-1',
        localOrigin: 'fld-1',
      );
      final conflictListeningLocal = Track(
        id: 'trk-bad-3',
        title: 'Bad 3',
        artist: 'Band',
        liked: false,
        listening: ListeningInfo(occurrence: 1, startedAtMs: 1000, plays: 1),
        localOrigin: '',
      );

      expect(await scope().command(reader, PlaybackAction.start, individualTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, individualTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, folderTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, likedTrack), isTrue);

      // Conflicting origins must be rejected without calling send.
      expect(await scope().command(reader, PlaybackAction.start, conflictParentLocal), isFalse);
      expect(await scope().command(reader, PlaybackAction.favorite, conflictParentLocal), isFalse);
      expect(await scope().command(reader, PlaybackAction.start, conflictPlaylistLocal), isFalse);
      expect(await scope().command(reader, PlaybackAction.start, conflictListeningLocal), isFalse);

      expect(commands, hasLength(4));
      expect(commands[0].action, PlaybackAction.start);
      expect(commands[0].mediaId, 'trk-ind');
      expect(commands[0].localOrigin, '');
      expect(commands[0].parentId, isNull);
      expect(commands[0].playlistId, isNull);
      expect(commands[0].fromLikedTracks, isNull);
      expect(commands[0].fromListening, isNull);

      expect(commands[1].action, PlaybackAction.favorite);
      expect(commands[1].mediaId, 'trk-ind');
      expect(commands[1].liked, isFalse);
      expect(commands[1].localOrigin, '');
      expect(commands[1].parentId, isNull);
      expect(commands[1].playlistId, isNull);
      expect(commands[1].fromLikedTracks, isNull);
      expect(commands[1].fromListening, isNull);

      expect(commands[2].action, PlaybackAction.favorite);
      expect(commands[2].mediaId, 'trk-fld');
      expect(commands[2].liked, isTrue);
      expect(commands[2].localOrigin, 'fld-1');
      expect(commands[2].parentId, isNull);
      expect(commands[2].playlistId, isNull);
      expect(commands[2].fromLikedTracks, isNull);
      expect(commands[2].fromListening, isNull);

      expect(commands[3].fromLikedTracks, isTrue);
      expect(commands[3].fromListening, isNull);
      expect(commands[3].parentId, isNull);
      expect(commands[3].playlistId, isNull);
      expect(commands[3].localOrigin, isNull);

      // Once a selection is active and connected, starting a watched-folder track forwards localOrigin.
      events.add(Connection(ready: true));
      events.add(_snapshot(revision: 2, id: 'trk-ind', loadId: 8, selected: true, playing: true));
      await tester.pump();
      // Stale reader rejected.
      expect(await scope().command(reader, PlaybackAction.favorite, folderTrack), isFalse);

      final reader2 = scope().notifier!.value!;
      expect(await scope().command(reader2, PlaybackAction.start, folderTrack), isTrue);
      expect(commands.last.action, PlaybackAction.start);
      expect(commands.last.mediaId, 'trk-fld');
      expect(commands.last.selectedId, 'trk-ind');
      expect(commands.last.loadId, 8);
      expect(commands.last.localOrigin, 'fld-1');
      expect(commands.last.parentId, isNull);
      expect(commands.last.playlistId, isNull);
      expect(commands.last.fromLikedTracks, isNull);
      expect(commands.last.fromListening, isNull);

      // Tapping start on already-selected local track delegates to toggle without localOrigin.
      events.add(_snapshot(revision: 3, id: 'trk-fld', loadId: 9, selected: true, playing: true));
      await tester.pump();
      final reader3 = scope().notifier!.value!;
      // Conflicting origin is rejected even when its ID matches the currently selected track.
      final conflictSelected = Track(
        id: 'trk-fld',
        title: 'Bad',
        artist: 'Band',
        liked: true,
        playlistId: 'pl-1',
        localOrigin: 'fld-1',
      );
      expect(await scope().command(reader3, PlaybackAction.start, conflictSelected), isFalse);

      expect(await scope().command(reader3, PlaybackAction.start, folderTrack), isTrue);
      expect(commands.last.action, PlaybackAction.toggle);
      expect(commands.last.mediaId, 'trk-fld');
      expect(commands.last.localOrigin, isNull);
      expect(commands.last.playlistId, isNull);
      expect(commands.last.parentId, isNull);

      // Stream loss detaches reader and rejects commands.
      events.addError(StateError('lost'));
      await tester.pump();
      expect(await scope().command(reader3, PlaybackAction.favorite, folderTrack), isFalse);
    },
  );
}
