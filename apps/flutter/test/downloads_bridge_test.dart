import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';

const _offlinePageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.offlinePage';
const _manageDownloadChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.manageDownload';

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
  test('pigeon codec round-trips L8 offline models, enums, track and command', () {
    const codec = PlaybackApi.pigeonChannelCodec;
    final playableMusicTrack = Track(
      id: 'trk-dl-1',
      title: 'Sillage',
      artist: 'Lina Mora',
      liked: true,
      artworkAsset: 'sillage.jpg',
      downloadId: 'dl-music-1',
    );
    final transferMusicTrack = Track(
      id: 'trk-dl-2',
      title: 'Mauve',
      artist: 'Romy Vale',
      liked: false,
    );
    final videoItem = Track(id: 'vid-1', title: 'Solaris', artist: 'Director', liked: false);
    final bookItem = Track(id: 'book-1', title: 'Dune', artist: 'Author', liked: false);

    final musicCopy = OfflineEntry(
      id: 'dl-music-1',
      version: 'v1:completed:4096',
      item: playableMusicTrack,
      universe: OfflineUniverse.music,
      status: OfflineStatus.completed,
      downloadedBytes: 4096,
      totalBytes: 4096,
      reclaimableBytes: 4096,
      playable: true,
      canCancel: false,
      canRetry: false,
      canRemove: true,
    );
    final activeTransfer = OfflineEntry(
      id: 'dl-music-2',
      version: 'v2:downloading:512',
      item: transferMusicTrack,
      universe: OfflineUniverse.music,
      status: OfflineStatus.downloading,
      downloadedBytes: 512,
      reclaimableBytes: 512,
      playable: false,
      canCancel: true,
      canRetry: false,
      canRemove: false,
    );
    final failedVideo = OfflineEntry(
      id: 'dl-vid-1',
      version: 'v3:failed:1024',
      item: videoItem,
      universe: OfflineUniverse.video,
      status: OfflineStatus.failed,
      downloadedBytes: 1024,
      totalBytes: 8192,
      reclaimableBytes: 1024,
      playable: false,
      canCancel: false,
      canRetry: true,
      canRemove: true,
    );
    final bookCopy = OfflineEntry(
      id: 'dl-book-1',
      version: 'v4:completed:2048',
      item: bookItem,
      universe: OfflineUniverse.books,
      status: OfflineStatus.completed,
      downloadedBytes: 2048,
      totalBytes: 2048,
      reclaimableBytes: 2048,
      playable: false,
      canCancel: false,
      canRetry: false,
      canRemove: true,
    );

    final values = <Object>[
      for (final universe in OfflineUniverse.values) universe,
      for (final status in OfflineStatus.values) status,
      for (final action in OfflineAction.values) action,
      musicCopy,
      activeTransfer,
      failedVideo,
      bookCopy,
      OfflinePage(items: [musicCopy, bookCopy]),
      OfflinePage(items: [activeTransfer, failedVideo]),
      OfflinePage(items: [], problem: PlaybackProblem.storage),
      playableMusicTrack,
      PlaybackCommand(
        action: PlaybackAction.start,
        mediaId: 'trk-dl-1',
        playing: false,
        liked: true,
        downloadId: 'dl-music-1',
      ),
      PlaybackCommand(
        action: PlaybackAction.favorite,
        mediaId: 'trk-dl-1',
        playing: false,
        liked: true,
        downloadId: 'dl-music-1',
      ),
    ];

    for (final value in values) {
      final encoded = codec.encodeMessage([value]);
      final decoded = codec.decodeMessage(encoded) as List<Object?>;
      expect(decoded.single, value);
    }
  });

  testWidgets(
    'offlinePage forwards positional args, preserves entries across universes, and fences revisions, epochs, errors and disposal',
    (tester) async {
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(() async {
        if (!events.isClosed) await events.close();
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;

      final requests = <List<Object?>>[];
      Completer<void>? gate;

      final transferEntry = OfflineEntry(
        id: 'dl-xfer-1',
        version: 'v-xfer',
        item: Track(id: 'vid-1', title: 'Clip', artist: 'Studio', liked: false),
        universe: OfflineUniverse.video,
        status: OfflineStatus.downloading,
        downloadedBytes: 256,
        totalBytes: 1024,
        reclaimableBytes: 256,
        playable: false,
        canCancel: true,
        canRetry: false,
        canRemove: false,
      );
      final musicCopy = OfflineEntry(
        id: 'dl-copy-1',
        version: 'v-copy-m',
        item: Track(
          id: 'trk-1',
          title: 'Sillage',
          artist: 'Lina Mora',
          liked: true,
          downloadId: 'dl-copy-1',
        ),
        universe: OfflineUniverse.music,
        status: OfflineStatus.completed,
        downloadedBytes: 4096,
        totalBytes: 4096,
        reclaimableBytes: 4096,
        playable: true,
        canCancel: false,
        canRetry: false,
        canRemove: true,
      );
      final bookCopy = OfflineEntry(
        id: 'dl-copy-2',
        version: 'v-copy-b',
        item: Track(id: 'book-1', title: 'Notes', artist: 'Writer', liked: false),
        universe: OfflineUniverse.books,
        status: OfflineStatus.completed,
        downloadedBytes: 2048,
        totalBytes: 2048,
        reclaimableBytes: 2048,
        playable: false,
        canCancel: false,
        canRetry: false,
        canRemove: true,
      );

      messenger.setMockMessageHandler(_offlinePageChannel, (message) async {
        final args = codec.decodeMessage(message)! as List<Object?>;
        requests.add(args);
        await gate?.future;
        final transfers = args[1]! as bool;
        return codec.encodeMessage([
          OfflinePage(items: transfers ? [transferEntry] : [musicCopy, bookCopy]),
        ]);
      });
      addTearDown(() => messenger.setMockMessageHandler(_offlinePageChannel, null));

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

      final transfersPage = await library().offlinePage(reader3, true, 0, 20);
      expect(transfersPage, OfflinePage(items: [transferEntry]));
      expect(transfersPage!.items.single.item.downloadId, isNull);

      final copiesPage = await library().offlinePage(reader3, false, 0, 40);
      expect(copiesPage, OfflinePage(items: [musicCopy, bookCopy]));
      expect(copiesPage!.items[0].item.downloadId, 'dl-copy-1');
      expect(copiesPage.items[1].item.downloadId, isNull);

      // Revision bump invalidates in-flight reads.
      gate = Completer<void>();
      final pendingTransfers = library().offlinePage(reader3, true, 20, 20);
      final pendingCopies = library().offlinePage(reader3, false, 40, 40);
      events.add(_snapshot(revision: 4));
      gate.complete();
      gate = null;
      expect(await pendingTransfers, isNull);
      expect(await pendingCopies, isNull);

      // Stale reader rejected before calling Pigeon.
      expect(await library().offlinePage(reader3, true, 0, 20), isNull);
      expect(await library().offlinePage(reader3, false, 0, 40), isNull);

      // Stream loss bumps epoch and expires in-flight reads even when revision repeats.
      final reader4 = library().value!;
      gate = Completer<void>();
      final lostTransfers = library().offlinePage(reader4, true, 0, 10);
      final lostCopies = library().offlinePage(reader4, false, 0, 10);
      events.addError(StateError('disconnected'));
      events.add(_snapshot(revision: 4));
      gate.complete();
      gate = null;
      expect(await lostTransfers, isNull);
      expect(await lostCopies, isNull);

      // Reattachment repeating the same revision invalidates previous reader.
      final reader4b = library().value!;
      events.add(Connection(ready: false));
      events.add(_snapshot(revision: 4));
      expect(await library().offlinePage(reader4b, true, 0, 20), isNull);
      expect(await library().offlinePage(reader4b, false, 0, 40), isNull);

      final restored = library().value!;
      // PlatformException maps host vs channel-error cleanly.
      messenger.setMockMessageHandler(
        _offlinePageChannel,
        (_) async => codec.encodeMessage(['host', 'boom', null]),
      );
      expect((await library().offlinePage(restored, true, 0, 20))?.problem, PlaybackProblem.failed);
      expect(
        (await library().offlinePage(restored, false, 0, 40))?.problem,
        PlaybackProblem.failed,
      );

      messenger.setMockMessageHandler(_offlinePageChannel, (_) async => null);
      expect(
        (await library().offlinePage(restored, true, 0, 20))?.problem,
        PlaybackProblem.disconnected,
      );
      expect(
        (await library().offlinePage(restored, false, 0, 40))?.problem,
        PlaybackProblem.disconnected,
      );

      // PlatformException arriving after invalidation returns null, not a stale error.
      final errGate = Completer<void>();
      messenger.setMockMessageHandler(_offlinePageChannel, (_) async {
        await errGate.future;
        return null;
      });
      final staleErr = library().offlinePage(restored, false, 0, 20);
      events.add(_snapshot(revision: 5));
      errGate.complete();
      expect(await staleErr, isNull);

      // Disposal invalidates in-flight and subsequent reads.
      final lib = library();
      final latest = lib.value!;
      final disposeGate = Completer<void>();
      messenger.setMockMessageHandler(_offlinePageChannel, (_) async {
        await disposeGate.future;
        return codec.encodeMessage([
          OfflinePage(items: [musicCopy]),
        ]);
      });
      final inFlightAtDispose = lib.offlinePage(latest, false, 0, 40);
      await tester.pumpWidget(const SizedBox.shrink());
      disposeGate.complete();
      expect(await inFlightAtDispose, isNull);
      expect(await lib.offlinePage(latest, true, 0, 20), isNull);
      expect(await lib.offlinePage(latest, false, 0, 40), isNull);

      expect(requests, [
        [3, true, 0, 20],
        [3, false, 0, 40],
        [3, true, 20, 20],
        [3, false, 40, 40],
        [4, true, 0, 10],
        [4, false, 0, 10],
      ]);
    },
  );

  testWidgets(
    'manageDownload tolerates own revision bump, allows concurrent cancel during retry, preserves typed errors and handles stale/detach/disposal',
    (tester) async {
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(() async {
        if (!events.isClosed) await events.close();
      });
      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;

      final calls = <List<Object?>>[];
      Completer<void>? gate;
      PlaybackProblem? reply;

      messenger.setMockMessageHandler(_manageDownloadChannel, (message) async {
        calls.add(codec.decodeMessage(message)! as List<Object?>);
        await gate?.future;
        return codec.encodeMessage([reply]);
      });
      addTearDown(() => messenger.setMockMessageHandler(_manageDownloadChannel, null));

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

      // Success returns null.
      reply = null;
      expect(await library().manageDownload(reader5, 'dl-1', 'v1', OfflineAction.remove), isNull);

      // Own library revision bump arriving before the Pigeon reply does NOT fail the mutation.
      gate = Completer<void>();
      reply = null;
      final ownBump = library().manageDownload(reader5, 'dl-1', 'v2', OfflineAction.retry);
      events.add(_snapshot(revision: 6));
      gate.complete();
      gate = null;
      expect(await ownBump, isNull);

      // Stale reader while attached returns UNAVAILABLE without calling Pigeon.
      expect(
        await library().manageDownload(reader5, 'dl-1', 'v2', OfflineAction.cancel),
        PlaybackProblem.unavailable,
      );

      // Concurrent retry and cancel do not block each other in Dart.
      final reader6 = library().value!;
      final retryGate = Completer<void>();
      final retryStarted = Completer<void>();
      messenger.setMockMessageHandler(_manageDownloadChannel, (message) async {
        final args = codec.decodeMessage(message)! as List<Object?>;
        calls.add(args);
        final action = args[3]! as OfflineAction;
        if (action == OfflineAction.retry) {
          retryStarted.complete();
          await retryGate.future;
          return codec.encodeMessage([PlaybackProblem.offline]);
        }
        return codec.encodeMessage([null]);
      });
      final pendingRetry = library().manageDownload(reader6, 'dl-2', 'v1', OfflineAction.retry);
      await retryStarted.future;
      expect(await library().manageDownload(reader6, 'dl-2', 'v1', OfflineAction.cancel), isNull);
      retryGate.complete();
      expect(await pendingRetry, PlaybackProblem.offline);

      // Host typed problems are preserved verbatim.
      messenger.setMockMessageHandler(_manageDownloadChannel, (message) async {
        calls.add(codec.decodeMessage(message)! as List<Object?>);
        await gate?.future;
        return codec.encodeMessage([reply]);
      });
      for (final problem in PlaybackProblem.values) {
        reply = problem;
        expect(
          await library().manageDownload(reader6, 'dl-3', 'v1', OfflineAction.remove),
          problem,
        );
      }

      // Stream loss while in-flight returns DISCONNECTED even if a fresh session later attaches.
      gate = Completer<void>();
      reply = null;
      final lost = library().manageDownload(reader6, 'dl-4', 'v1', OfflineAction.cancel);
      events.addError(StateError('disconnected'));
      events.add(_snapshot(revision: 7));
      gate.complete();
      gate = null;
      expect(await lost, PlaybackProblem.disconnected);

      // PlatformException maps host vs channel-error when attached.
      final reader7 = library().value!;
      messenger.setMockMessageHandler(
        _manageDownloadChannel,
        (_) async => codec.encodeMessage(['host', 'boom', null]),
      );
      expect(
        await library().manageDownload(reader7, 'dl-5', 'v1', OfflineAction.remove),
        PlaybackProblem.failed,
      );

      messenger.setMockMessageHandler(_manageDownloadChannel, (_) async => null);
      expect(
        await library().manageDownload(reader7, 'dl-5', 'v1', OfflineAction.remove),
        PlaybackProblem.disconnected,
      );

      // PlatformException arriving after stream loss returns DISCONNECTED, not FAILED.
      final errGate = Completer<void>();
      messenger.setMockMessageHandler(_manageDownloadChannel, (_) async {
        await errGate.future;
        return codec.encodeMessage(['host', 'late', null]);
      });
      final detachedErr = library().manageDownload(reader7, 'dl-5', 'v1', OfflineAction.remove);
      events.addError(StateError('disconnected'));
      errGate.complete();
      expect(await detachedErr, PlaybackProblem.disconnected);

      // Calling while detached returns DISCONNECTED without hitting Pigeon.
      final callsBeforeDetached = calls.length;
      expect(
        await library().manageDownload(reader7, 'dl-5', 'v1', OfflineAction.remove),
        PlaybackProblem.disconnected,
      );
      expect(calls, hasLength(callsBeforeDetached));

      // Disposal expires an in-flight mutation as DISCONNECTED.
      events.add(_snapshot(revision: 8));
      await tester.pump();
      final lib = library();
      final reader8 = lib.value!;
      final disposeGate = Completer<void>();
      messenger.setMockMessageHandler(_manageDownloadChannel, (_) async {
        await disposeGate.future;
        return codec.encodeMessage([null]);
      });
      final disposed = lib.manageDownload(reader8, 'dl-6', 'v1', OfflineAction.cancel);
      await tester.pumpWidget(const SizedBox.shrink());
      disposeGate.complete();
      expect(await disposed, PlaybackProblem.disconnected);
      expect(
        await lib.manageDownload(reader8, 'dl-6', 'v1', OfflineAction.cancel),
        PlaybackProblem.disconnected,
      );

      expect(calls, [
        [5, 'dl-1', 'v1', OfflineAction.remove],
        [5, 'dl-1', 'v2', OfflineAction.retry],
        [6, 'dl-2', 'v1', OfflineAction.retry],
        [6, 'dl-2', 'v1', OfflineAction.cancel],
        for (final _ in PlaybackProblem.values) [6, 'dl-3', 'v1', OfflineAction.remove],
        [6, 'dl-4', 'v1', OfflineAction.cancel],
      ]);
    },
  );

  testWidgets(
    'scope.command forwards Track.downloadId, enforces exclusive origins and delegates active track start to toggle',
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

      final downloadedTrack = Track(
        id: 'trk-dl-1',
        title: 'Sillage',
        artist: 'Lina Mora',
        liked: false,
        downloadId: 'dl-1',
      );
      final secondDownloaded = Track(
        id: 'trk-dl-2',
        title: 'Mauve',
        artist: 'Romy Vale',
        liked: true,
        downloadId: 'dl-2',
      );
      final likedTrack = Track(id: 'trk-liked', title: 'Liked', artist: 'Band', liked: true);
      final conflicts = [
        Track(
          id: 'trk-bad-1',
          title: 'Bad 1',
          artist: 'Band',
          liked: false,
          parentId: 'alb-1',
          downloadId: 'dl-1',
        ),
        Track(
          id: 'trk-bad-2',
          title: 'Bad 2',
          artist: 'Band',
          liked: false,
          playlistId: 'pl-1',
          downloadId: 'dl-1',
        ),
        Track(
          id: 'trk-bad-3',
          title: 'Bad 3',
          artist: 'Band',
          liked: false,
          localOrigin: '',
          downloadId: 'dl-1',
        ),
        Track(
          id: 'trk-bad-4',
          title: 'Bad 4',
          artist: 'Band',
          liked: false,
          listening: ListeningInfo(occurrence: 1, startedAtMs: 1000, plays: 1),
          downloadId: 'dl-1',
        ),
      ];

      expect(await scope().command(reader, PlaybackAction.start, downloadedTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, downloadedTrack), isTrue);
      expect(await scope().command(reader, PlaybackAction.favorite, likedTrack), isTrue);

      for (final bad in conflicts) {
        expect(await scope().command(reader, PlaybackAction.start, bad), isFalse);
        expect(await scope().command(reader, PlaybackAction.favorite, bad), isFalse);
      }

      expect(commands, hasLength(3));
      expect(commands[0].action, PlaybackAction.start);
      expect(commands[0].mediaId, 'trk-dl-1');
      expect(commands[0].downloadId, 'dl-1');
      expect(commands[0].parentId, isNull);
      expect(commands[0].playlistId, isNull);
      expect(commands[0].localOrigin, isNull);
      expect(commands[0].fromLikedTracks, isNull);
      expect(commands[0].fromListening, isNull);

      expect(commands[1].action, PlaybackAction.favorite);
      expect(commands[1].mediaId, 'trk-dl-1');
      expect(commands[1].liked, isFalse);
      expect(commands[1].downloadId, 'dl-1');
      expect(commands[1].parentId, isNull);
      expect(commands[1].playlistId, isNull);
      expect(commands[1].localOrigin, isNull);
      expect(commands[1].fromLikedTracks, isNull);
      expect(commands[1].fromListening, isNull);

      expect(commands[2].fromLikedTracks, isTrue);
      expect(commands[2].fromListening, isNull);
      expect(commands[2].parentId, isNull);
      expect(commands[2].playlistId, isNull);
      expect(commands[2].localOrigin, isNull);
      expect(commands[2].downloadId, isNull);

      // Once selected and connected, starting another downloaded track forwards downloadId.
      events.add(Connection(ready: true));
      events.add(_snapshot(revision: 2, id: 'trk-dl-1', loadId: 8, selected: true, playing: true));
      await tester.pump();
      expect(await scope().command(reader, PlaybackAction.favorite, secondDownloaded), isFalse);

      final reader2 = scope().notifier!.value!;
      expect(await scope().command(reader2, PlaybackAction.start, secondDownloaded), isTrue);
      expect(commands.last.action, PlaybackAction.start);
      expect(commands.last.mediaId, 'trk-dl-2');
      expect(commands.last.selectedId, 'trk-dl-1');
      expect(commands.last.loadId, 8);
      expect(commands.last.downloadId, 'dl-2');
      expect(commands.last.parentId, isNull);
      expect(commands.last.playlistId, isNull);
      expect(commands.last.localOrigin, isNull);
      expect(commands.last.fromLikedTracks, isNull);
      expect(commands.last.fromListening, isNull);

      // Tapping start on already-selected downloaded track delegates to toggle without downloadId.
      events.add(_snapshot(revision: 3, id: 'trk-dl-2', loadId: 9, selected: true, playing: true));
      await tester.pump();
      final reader3 = scope().notifier!.value!;
      final conflictSelected = Track(
        id: 'trk-dl-2',
        title: 'Bad',
        artist: 'Band',
        liked: true,
        localOrigin: 'fld-1',
        downloadId: 'dl-2',
      );
      expect(await scope().command(reader3, PlaybackAction.start, conflictSelected), isFalse);

      expect(await scope().command(reader3, PlaybackAction.start, secondDownloaded), isTrue);
      expect(commands.last.action, PlaybackAction.toggle);
      expect(commands.last.mediaId, 'trk-dl-2');
      expect(commands.last.downloadId, isNull);
      expect(commands.last.localOrigin, isNull);
      expect(commands.last.playlistId, isNull);
      expect(commands.last.parentId, isNull);

      // Stream loss detaches reader and rejects commands.
      events.addError(StateError('lost'));
      await tester.pump();
      expect(await scope().command(reader3, PlaybackAction.favorite, secondDownloaded), isFalse);
    },
  );
}
