import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/library_flow.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

const _musicChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
const _directoryChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.directoryPage';
const _detailChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.detailPage';
const _shuffleDetailChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.shuffleDetail';

Player _snapshot({int? revision}) => Player(
  track: Track(id: 'current', title: 'Current', artist: 'Artist', liked: false),
  selected: false,
  seekable: false,
  playing: false,
  libraryRevision: revision,
);

MusicDestination _destination({required String id, required String title, required bool artist}) =>
    MusicDestination(
      id: id,
      title: title,
      artist: artist,
      liked: false,
      subtitle: artist ? '42 tracks' : 'Noor',
    );

Track _track(String id, String title, {String? parentId}) =>
    Track(id: id, title: title, artist: 'Noor', liked: false, parentId: parentId);

Widget _harness({required Widget child}) => MaterialApp(
  locale: const Locale('en'),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  theme: playerTheme(Brightness.light),
  home: Scaffold(body: child),
);

class _ShuffleFlowHost extends StatefulWidget {
  const _ShuffleFlowHost({
    required this.library,
    required this.onCommand,
    this.current,
    this.playing = false,
    this.active = true,
  });

  final MusicLibrary library;
  final Future<bool> Function(MusicReader, PlaybackAction, Track) onCommand;
  final Track? current;
  final bool playing;
  final bool active;

  @override
  State<_ShuffleFlowHost> createState() => _ShuffleFlowHostState();
}

class _ShuffleFlowHostState extends State<_ShuffleFlowHost> {
  final flowKey = GlobalKey<LibraryFlowState>();

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final chrome = shellChromeColors(Theme.of(context).colorScheme);
    return MusicLibraryScope(
      notifier: widget.library,
      command: widget.onCommand,
      child: LibraryFlow(
        key: flowKey,
        header: 72,
        isActive: () => widget.active,
        tracks: const [],
        actions: TrackActions(
          current: widget.current,
          playing: widget.playing,
          playbackIdentity: ('shuffle-test', widget.current?.id, widget.playing),
          play: (_) => null,
          favorite: (_) => null,
        ),
        builder: (page, bar) => Stack(
          fit: StackFit.expand,
          children: [
            page,
            if (bar != null)
              Positioned(
                top: 8,
                left: 14,
                right: 14,
                child: FloatingTopBar(
                  leading: TopBarCapsule(
                    color: chrome.capsuleSolid,
                    child: TopBarIconButton(
                      chrome: chrome,
                      tooltip: s.back,
                      icon: Icons.arrow_back_rounded,
                      onPressed: bar.onBack,
                    ),
                  ),
                  trailing: bar.trailingActions == null || bar.trailingActions!.isEmpty
                      ? null
                      : TopBarCapsule(
                          color: chrome.capsuleSolid,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final action in bar.trailingActions!)
                                TopBarIconButton(
                                  key: action.key,
                                  chrome: chrome,
                                  tooltip: action.tooltip,
                                  icon: action.icon,
                                  actionIdentity: action.actionIdentity,
                                  onPressed: action.onPressed,
                                ),
                            ],
                          ),
                        ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

void main() {
  testWidgets('MusicLibrary.shuffleDetail fences revisions, reattachment, errors and disposal', (
    tester,
  ) async {
    final events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(() async {
      if (!events.isClosed) await events.close();
    });
    final messenger = tester.binding.defaultBinaryMessenger;
    const codec = PlaybackApi.pigeonChannelCodec;
    final requests = <List<Object?>>[];
    Completer<void>? gate;
    var replyTracks = <Track>[];

    messenger.setMockMessageHandler(_shuffleDetailChannel, (message) async {
      final args = codec.decodeMessage(message)! as List<Object?>;
      requests.add(args);
      await gate?.future;
      return codec.encodeMessage([MusicPage(tracks: replyTracks)]);
    });
    addTearDown(() => messenger.setMockMessageHandler(_shuffleDetailChannel, null));

    await tester.pumpWidget(
      MaterialApp(
        home: PlaybackShell(events: events.stream, send: (_) async => null),
      ),
    );
    MusicLibraryScope scope() =>
        MusicLibraryScope.scopeOf(tester.element(find.byType(PlayerSheet)))!;

    expect(scope().notifier!.value, isNull);
    events.add(_snapshot(revision: 5));
    await tester.pump();
    final library = scope().notifier!;
    final first = library.value!;

    final albumPick = _track('trk-42', 'Unloaded Album Track', parentId: 'alb-1');
    replyTracks = [albumPick];
    expect(await library.shuffleDetail(first, 'alb-1', 'trk-1'), MusicPage(tracks: [albumPick]));
    expect(requests.last, [5, 'alb-1', 'trk-1']);

    final artistPick = _track('trk-99', 'Unloaded Artist Track', parentId: 'art-1');
    replyTracks = [artistPick];
    expect(await library.shuffleDetail(first, 'art-1'), MusicPage(tracks: [artistPick]));
    expect(requests.last, [5, 'art-1', null]);

    // Excluded only member yields an empty non-problem page.
    replyTracks = [];
    expect(await library.shuffleDetail(first, 'alb-1', 'trk-1'), MusicPage(tracks: []));

    // Revision bump while in flight expires pending read and blocks stale readers with no IPC.
    gate = Completer<void>();
    replyTracks = [albumPick];
    final pendingRev = library.shuffleDetail(first, 'alb-1', 'trk-1');
    events.add(_snapshot(revision: 6));
    gate.complete();
    gate = null;
    expect(await pendingRev, isNull);
    final beforeStale = requests.length;
    expect(await library.shuffleDetail(first, 'alb-1', 'trk-1'), isNull);
    expect(requests.length, beforeStale);

    // Same-revision reattachment invalidates previous reader's in-flight read.
    final second = library.value!;
    gate = Completer<void>();
    final pendingReattach = library.shuffleDetail(second, 'art-1', 'trk-1');
    library.attach(6);
    gate.complete();
    gate = null;
    expect(await pendingReattach, isNull);
    final third = library.value!;

    // PlatformException maps channel-error to disconnected and other errors to failed.
    messenger.setMockMessageHandler(
      _shuffleDetailChannel,
      (_) async => codec.encodeMessage(['host', 'boom', null]),
    );
    expect(
      await library.shuffleDetail(third, 'alb-1'),
      MusicPage(tracks: [], problem: PlaybackProblem.failed),
    );
    messenger.setMockMessageHandler(_shuffleDetailChannel, (_) async => null);
    expect(
      await library.shuffleDetail(third, 'alb-1'),
      MusicPage(tracks: [], problem: PlaybackProblem.disconnected),
    );

    // Disposal invalidates an in-flight read cleanly.
    gate = Completer<void>();
    messenger.setMockMessageHandler(_shuffleDetailChannel, (_) async {
      await gate?.future;
      return codec.encodeMessage([
        MusicPage(tracks: [albumPick]),
      ]);
    });
    final pendingDispose = library.shuffleDetail(third, 'alb-1', 'trk-1');
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete();
    expect(await pendingDispose, isNull);
  });

  for (final isArtist in [false, true]) {
    final kindLabel = isArtist ? 'artist' : 'album';
    final parentId = isArtist ? 'art-1' : 'alb-1';
    final hubKey = isArtist ? 'library-open-artists' : 'library-open-albums';
    final destination = _destination(
      id: parentId,
      title: isArtist ? 'Noor' : 'Solstice',
      artist: isArtist,
    );

    testWidgets(
      'LibraryFlow $kindLabel detail shuffle picks unloaded eligible track when displayed page has only excluded track',
      (tester) async {
        final messenger = tester.binding.defaultBinaryMessenger;
        const codec = PlaybackApi.pigeonChannelCodec;
        final detailCalls = <(String, int, int)>[];
        final shuffleCalls = <(int, String, String?)>[];
        final commands = <(PlaybackAction, Track)>[];

        final excludedTrack = _track('t-only-visible', 'Visible Excluded', parentId: parentId);
        // 41 rows so _detailMore == true while all 40 displayed rows share the excluded ID.
        final page1WithSentinel = List<Track>.generate(41, (_) => excludedTrack);
        final unloadedTrack = _track('t-unloaded-41', 'Unloaded Eligible');

        messenger.setMockMessageHandler(_musicChannel, (_) async {
          return codec.encodeMessage([
            MusicPage(
              tracks: [],
              overview: MusicOverview(
                savedTracks: 41,
                likedTracks: 0,
                hasHistory: false,
                hasAlbums: !isArtist,
                hasArtists: isArtist,
              ),
            ),
          ]);
        });
        messenger.setMockMessageHandler(_directoryChannel, (_) async {
          return codec.encodeMessage([
            DirectoryPage(items: [destination]),
          ]);
        });
        messenger.setMockMessageHandler(_detailChannel, (message) async {
          final args = codec.decodeMessage(message)! as List<Object?>;
          detailCalls.add((args[1]! as String, args[2]! as int, args[3]! as int));
          return codec.encodeMessage([MusicPage(tracks: page1WithSentinel)]);
        });
        messenger.setMockMessageHandler(_shuffleDetailChannel, (message) async {
          final args = codec.decodeMessage(message)! as List<Object?>;
          shuffleCalls.add((args[0]! as int, args[1]! as String, args[2] as String?));
          return codec.encodeMessage([
            MusicPage(tracks: [unloadedTrack]),
          ]);
        });
        addTearDown(() {
          messenger.setMockMessageHandler(_musicChannel, null);
          messenger.setMockMessageHandler(_directoryChannel, null);
          messenger.setMockMessageHandler(_detailChannel, null);
          messenger.setMockMessageHandler(_shuffleDetailChannel, null);
        });

        final library = MusicLibrary(PlaybackApi())..attach(7);
        addTearDown(library.dispose);

        await tester.pumpWidget(
          _harness(
            child: _ShuffleFlowHost(
              library: library,
              current: excludedTrack,
              playing: true,
              onCommand: (_, action, track) async {
                commands.add((action, track));
                return true;
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(find.byKey(ValueKey(hubKey)));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text(destination.title));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(detailCalls, [(parentId, 0, 41)]);

        // Shuffle button stays enabled because _detailMore is true even though page 1 has only the excluded track.
        final shuffleFinder = find.byKey(const ValueKey('top-bar-shuffle'));
        expect(tester.widget<TopBarIconButton>(shuffleFinder).onPressed, isNotNull);

        await tester.tap(shuffleFinder);
        await tester.pump(const Duration(milliseconds: 100));

        // Did not fetch additional detail pages into Dart; sampled boundedly via shuffleDetail.
        expect(detailCalls, hasLength(1));
        expect(shuffleCalls, [(7, parentId, 't-only-visible')]);
        expect(commands, hasLength(1));
        expect(commands.single.$1, PlaybackAction.start);
        expect(commands.single.$2.id, 't-unloaded-41');
        expect(commands.single.$2.parentId, parentId);
      },
    );
  }

  testWidgets(
    'LibraryFlow detail shuffle handles excluded-only member and enforces revision, parentId, scope and visit guards',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      final album = _destination(id: 'alb-guard', title: 'Guard Album', artist: false);
      final singleTrack = _track('t-1', 'Only Track', parentId: album.id);
      final commands = <(PlaybackAction, Track)>[];
      var detailTracks = <Track>[singleTrack];
      var shuffleCalls = 0;
      Completer<void>? shuffleGate;
      var shuffleReply = MusicPage(tracks: [_track('t-42', 'Unloaded', parentId: album.id)]);

      messenger.setMockMessageHandler(_musicChannel, (_) async {
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: MusicOverview(
              savedTracks: 1,
              likedTracks: 0,
              hasHistory: false,
              hasAlbums: true,
              hasArtists: false,
            ),
          ),
        ]);
      });
      messenger.setMockMessageHandler(_directoryChannel, (_) async {
        return codec.encodeMessage([
          DirectoryPage(items: [album]),
        ]);
      });
      messenger.setMockMessageHandler(_detailChannel, (_) async {
        return codec.encodeMessage([MusicPage(tracks: detailTracks)]);
      });
      messenger.setMockMessageHandler(_shuffleDetailChannel, (_) async {
        shuffleCalls++;
        await shuffleGate?.future;
        return codec.encodeMessage([shuffleReply]);
      });
      addTearDown(() {
        messenger.setMockMessageHandler(_musicChannel, null);
        messenger.setMockMessageHandler(_directoryChannel, null);
        messenger.setMockMessageHandler(_detailChannel, null);
        messenger.setMockMessageHandler(_shuffleDetailChannel, null);
      });

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      Track? current = singleTrack;
      var playing = true;
      var active = true;
      late StateSetter setHostState;

      await tester.pumpWidget(
        _harness(
          child: StatefulBuilder(
            builder: (_, setState) {
              setHostState = setState;
              return _ShuffleFlowHost(
                library: library,
                current: current,
                playing: playing,
                active: active,
                onCommand: (_, action, track) async {
                  commands.add((action, track));
                  return true;
                },
              );
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // 1) Excluded only member with _detailMore == false disables top-bar-shuffle.
      await tester.tap(find.byKey(const ValueKey('library-open-albums')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text(album.title));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(
        tester.widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-shuffle'))).onPressed,
        isNull,
      );
      expect(shuffleCalls, 0);

      // Switch to a paginated album (_detailMore == true) via revision bump.
      detailTracks = List<Track>.generate(
        41,
        (i) => _track('t-${i + 1}', 'Track ${i + 1}', parentId: album.id),
      );
      library.attach(2);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final shuffleFinder = find.byKey(const ValueKey('top-bar-shuffle'));
      expect(tester.widget<TopBarIconButton>(shuffleFinder).onPressed, isNotNull);

      // 2) Empty page or problem page from shuffleDetail dispatches no command.
      shuffleReply = MusicPage(tracks: []);
      await tester.tap(shuffleFinder);
      await tester.pump(const Duration(milliseconds: 50));
      shuffleReply = MusicPage(tracks: [], problem: PlaybackProblem.unavailable);
      await tester.tap(shuffleFinder);
      await tester.pump(const Duration(milliseconds: 50));
      expect(commands, isEmpty);

      // 3) Mismatched parentId or excluded track returned from backend is rejected.
      shuffleReply = MusicPage(tracks: [_track('t-99', 'Foreign', parentId: 'alb-other')]);
      await tester.tap(shuffleFinder);
      await tester.pump(const Duration(milliseconds: 50));
      shuffleReply = MusicPage(tracks: [_track('t-1', 'Excluded', parentId: album.id)]);
      await tester.tap(shuffleFinder);
      await tester.pump(const Duration(milliseconds: 50));
      expect(commands, isEmpty);

      // 4) In-flight pick matching newly playing currentId is rejected.
      shuffleReply = MusicPage(tracks: [_track('t-42', 'Became Current', parentId: album.id)]);
      shuffleGate = Completer<void>();
      await tester.tap(shuffleFinder);
      await tester.pump();
      setHostState(() {
        current = _track('t-42', 'Became Current', parentId: album.id);
        playing = true;
      });
      await tester.pump();
      shuffleGate.complete();
      shuffleGate = null;
      await tester.pump(const Duration(milliseconds: 50));
      expect(commands, isEmpty);

      // Restore current to t-1.
      setHostState(() {
        current = singleTrack;
        playing = true;
      });
      await tester.pump();

      // 5) Revision guard: revision bump while shuffleDetail is in flight discards reply.
      shuffleReply = MusicPage(tracks: [_track('t-43', 'Stale Rev', parentId: album.id)]);
      shuffleGate = Completer<void>();
      await tester.tap(shuffleFinder);
      await tester.pump();
      library.attach(3);
      shuffleGate.complete();
      shuffleGate = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(commands, isEmpty);

      // 6) Visit guard: pop and immediately reopen the same destination while in flight discards reply.
      shuffleReply = MusicPage(tracks: [_track('t-44', 'Stale Visit', parentId: album.id)]);
      shuffleGate = Completer<void>();
      await tester.tap(shuffleFinder);
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text(album.title));
      await tester.pump(const Duration(milliseconds: 100));
      shuffleGate.complete();
      shuffleGate = null;
      await tester.pump(const Duration(milliseconds: 50));
      expect(commands, isEmpty);

      // 7) Scope guard: tab deactivation while shuffleDetail is in flight discards reply.
      shuffleReply = MusicPage(tracks: [_track('t-45', 'Stale Scope', parentId: album.id)]);
      shuffleGate = Completer<void>();
      await tester.tap(shuffleFinder);
      await tester.pump();
      setHostState(() => active = false);
      await tester.pump();
      shuffleGate.complete();
      shuffleGate = null;
      await tester.pump(const Duration(milliseconds: 50));
      expect(commands, isEmpty);

      // Reactivating and tapping normally succeeds.
      setHostState(() => active = true);
      await tester.pump(const Duration(milliseconds: 100));
      shuffleReply = MusicPage(tracks: [_track('t-46', 'Fresh Pick', parentId: album.id)]);
      await tester.tap(shuffleFinder);
      await tester.pump(const Duration(milliseconds: 50));
      expect(commands, hasLength(1));
      expect(commands.single.$1, PlaybackAction.start);
      expect(commands.single.$2.id, 't-46');
      expect(commands.single.$2.parentId, album.id);
    },
  );
}
