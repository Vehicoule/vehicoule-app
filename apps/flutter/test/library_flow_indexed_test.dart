import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/artist_directory.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/library_flow.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

const _musicChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
const _directoryChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.directoryPage';
const _artistChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.artistPage';
const _detailChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.detailPage';
const _discChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.discPage';
const _shuffleDetailChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.shuffleDetail';
const _shuffleDiscChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.shuffleDisc';
const _favDestChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.favoriteDestination';

MusicDestination _album(int i, {bool liked = false}) => MusicDestination(
  id: 'alb-$i',
  title: 'Album $i',
  artist: false,
  liked: liked,
  subtitle: 'Noor',
);

MusicDestination _artist(String id, String title, {bool liked = false}) =>
    MusicDestination(id: id, title: title, artist: true, liked: liked, subtitle: '3 tracks');

Track _track(
  String id,
  String title, {
  bool liked = false,
  int? discNumber,
  int? trackNumber,
  String? parentId,
}) => Track(
  id: id,
  title: title,
  artist: 'Noor',
  liked: liked,
  discNumber: discNumber,
  trackNumber: trackNumber,
  parentId: parentId,
);

Widget _harness({required Widget child}) => MaterialApp(
  locale: const Locale('en'),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  theme: playerTheme(Brightness.light),
  home: Scaffold(body: child),
);

class _FlowHost extends StatefulWidget {
  const _FlowHost({
    required this.library,
    required this.onCommand,
    this.current,
    this.playing = false,
  });

  final MusicLibrary library;
  final Future<bool> Function(MusicReader, PlaybackAction, Track) onCommand;
  final Track? current;
  final bool playing;

  @override
  State<_FlowHost> createState() => _FlowHostState();
}

class _FlowHostState extends State<_FlowHost> {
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
        isActive: () => true,
        tracks: const [],
        actions: TrackActions(
          current: widget.current,
          playing: widget.playing,
          playbackIdentity: ('flow-test', widget.current?.id, widget.playing),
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

void _clearChannels(TestDefaultBinaryMessenger messenger) {
  for (final channel in const [
    _musicChannel,
    _directoryChannel,
    _artistChannel,
    _detailChannel,
    _discChannel,
    _shuffleDetailChannel,
    _shuffleDiscChannel,
    _favDestChannel,
  ]) {
    messenger.setMockMessageHandler(channel, null);
  }
}

void main() {
  testWidgets(
    'in-flight revision restarts directory and detail reads while paged requests are outstanding',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      addTearDown(() => _clearChannels(messenger));

      final holdDirPage2 = Completer<void>();
      final holdDetailPage2 = Completer<void>();
      final dirCalls = <(int rev, int offset, int limit)>[];
      final detailCalls = <(int rev, int offset, int limit)>[];

      messenger.setMockMessageHandler(_musicChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[1]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(savedTracks: 90, likedTracks: 0, hasAlbums: true, hasArtists: false)
                : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_directoryChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        dirCalls.add((rev, offset, limit));
        if (rev == 1 && offset > 0) {
          await holdDirPage2.future;
          return codec.encodeMessage([
            DirectoryPage(items: [_album(999)]),
          ]);
        }
        final source = List.generate(
          60,
          (i) => MusicDestination(
            id: 'alb-$i',
            title: rev == 1 ? 'Rev1 Album $i' : 'Rev2 Album $i',
            artist: false,
            liked: false,
            subtitle: 'Noor',
          ),
        );
        return codec.encodeMessage([
          DirectoryPage(items: source.skip(offset).take(limit).toList()),
        ]);
      });

      messenger.setMockMessageHandler(_detailChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final parentId = args[1]! as String;
        final offset = args[2]! as int;
        final limit = args[3]! as int;
        detailCalls.add((rev, offset, limit));
        if (rev == 2 && offset > 0) {
          await holdDetailPage2.future;
          return codec.encodeMessage([
            MusicPage(tracks: [_track('stale-999', 'Stale Track', parentId: parentId)]),
          ]);
        }
        final source = List.generate(
          60,
          (i) => _track(
            't-$i',
            rev == 2 ? 'Rev2 Track $i' : 'Rev3 Track $i',
            discNumber: 1,
            trackNumber: i + 1,
            parentId: parentId,
          ),
        );
        return codec.encodeMessage([MusicPage(tracks: source.skip(offset).take(limit).toList())]);
      });

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      await tester.pumpWidget(
        _harness(
          child: _FlowHost(library: library, onCommand: (_, _, _) async => true),
        ),
      );
      await tester.pumpAndSettle();

      // Open Albums: page 1 (40 items) loads.
      await tester.tap(find.byKey(const ValueKey('library-open-albums')));
      await tester.pumpAndSettle();
      expect(find.text('Rev1 Album 0'), findsOneWidget);

      // Scroll to bottom to trigger page 2 load (held in flight with _directoryLoading == true).
      final dirScroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
      dirScroll.jumpTo(dirScroll.position.maxScrollExtent);
      await tester.pump();
      expect(dirCalls.any((c) => c.$1 == 1 && c.$2 == 40), isTrue);

      // Revision 2 arrives while page 2 is still outstanding -> MUST restart immediately.
      library.attach(2);
      await tester.pumpAndSettle();
      expect(dirCalls.any((c) => c.$1 == 2 && c.$2 == 0), isTrue);
      dirScroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.text('Rev2 Album 0'), findsOneWidget);

      // Completing the stale rev 1 page 2 must NOT corrupt rev 2 or show an error.
      holdDirPage2.complete();
      await tester.pumpAndSettle();
      expect(find.text('Rev2 Album 0'), findsOneWidget);
      expect(find.text('Album 999'), findsNothing);
      expect(find.text('Try again'), findsNothing);

      // Now open Album 0 and verify the same race on DestinationDetail paged load.
      await tester.tap(find.byKey(const ValueKey(('album-card', 'alb-0'))));
      await tester.pumpAndSettle();
      expect(find.text('Rev2 Track 0'), findsOneWidget);

      final detailScroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      detailScroll.jumpTo(detailScroll.position.maxScrollExtent);
      await tester.pump();
      expect(detailCalls.any((c) => c.$1 == 2 && c.$2 == 40), isTrue);

      // Revision 3 arrives while detail page 2 is in flight -> restarts immediately.
      library.attach(3);
      await tester.pumpAndSettle();
      expect(detailCalls.any((c) => c.$1 == 3 && c.$2 == 0), isTrue);
      detailScroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.text('Rev3 Track 0'), findsOneWidget);

      holdDetailPage2.complete();
      await tester.pumpAndSettle();
      expect(find.text('Rev3 Track 0'), findsOneWidget);
      expect(find.text('Stale Track'), findsNothing);
      expect(find.text('Try again'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('expired and late null replies never trigger error banners or false empty states', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 850);
    addTearDown(tester.view.reset);

    final messenger = tester.binding.defaultBinaryMessenger;
    const codec = PlaybackApi.pigeonChannelCodec;
    addTearDown(() => _clearChannels(messenger));

    var musicNull = true;
    var dirReturnNull = true;
    var detailReturnNull = true;
    final lateDirNull = Completer<void>();

    messenger.setMockMessageHandler(_musicChannel, (data) async {
      if (musicNull) return codec.encodeMessage([null]);
      final args = codec.decodeMessage(data)! as List<Object?>;
      final offset = args[1]! as int;
      return codec.encodeMessage([
        MusicPage(
          tracks: [],
          overview: offset == 0
              ? MusicOverview(savedTracks: 10, likedTracks: 0, hasAlbums: true, hasArtists: false)
              : null,
        ),
      ]);
    });

    messenger.setMockMessageHandler(_directoryChannel, (data) async {
      final args = codec.decodeMessage(data)! as List<Object?>;
      final rev = args[0]! as int;
      final offset = args[3]! as int;
      if (dirReturnNull && rev == 2) {
        return codec.encodeMessage([null]);
      }
      if (rev == 3 && offset > 0) {
        await lateDirNull.future;
        return codec.encodeMessage([null]);
      }
      final items = List.generate(45, (i) => _album(i));
      return codec.encodeMessage([
        DirectoryPage(items: items.skip(offset).take(args[4]! as int).toList()),
      ]);
    });

    messenger.setMockMessageHandler(_detailChannel, (data) async {
      final args = codec.decodeMessage(data)! as List<Object?>;
      final rev = args[0]! as int;
      final parentId = args[1]! as String;
      if (detailReturnNull && rev == 4) {
        return codec.encodeMessage([null]);
      }
      return codec.encodeMessage([
        MusicPage(tracks: [_track('t-1', 'Fresh Detail Track', parentId: parentId)]),
      ]);
    });

    final library = MusicLibrary(PlaybackApi())..attach(1);
    addTearDown(library.dispose);

    await tester.pumpWidget(
      _harness(
        child: _FlowHost(library: library, onCommand: (_, _, _) async => true),
      ),
    );
    await tester.pumpAndSettle();

    // Expired null on hub musicPage stays in loading state — never shows Try again.
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Loading library…'), findsOneWidget);

    // Revision 2 supplies hub overview.
    musicNull = false;
    library.attach(2);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('library-open-albums')), findsOneWidget);

    // Open Albums: rev 2 directoryPage returns null (expired).
    await tester.tap(find.byKey(const ValueKey('library-open-albums')));
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Albums unavailable'), findsNothing);
    expect(find.text('No albums yet'), findsNothing);
    expect(find.text('Loading library…'), findsOneWidget);

    // Revision 3 resolves Albums with 45 items (40 on page 1).
    dirReturnNull = false;
    library.attach(3);
    await tester.pumpAndSettle();
    expect(find.text('Album 0'), findsOneWidget);

    // Start page 2 read (held), bump to rev 4 (loads immediately), then release late null from rev 3.
    final dirScroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    dirScroll.jumpTo(dirScroll.position.maxScrollExtent);
    await tester.pump();
    library.attach(4);
    await tester.pumpAndSettle();
    lateDirNull.complete();
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Albums unavailable'), findsNothing);

    // Open Album 0: rev 4 detailPage returns null (expired) -> stays loading, never empty/failed.
    dirScroll.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey(('album-card', 'alb-0'))));
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Could not load tracks'), findsNothing);
    expect(find.text('No tracks yet'), findsNothing);
    expect(find.text('Loading tracks…'), findsOneWidget);

    // Revision 5 resolves detail tracks cleanly.
    detailReturnNull = false;
    library.attach(5);
    await tester.pumpAndSettle();
    expect(find.text('Fresh Detail Track'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'preserves selected disc, bounded loaded depth (>99), and scroll position through favorite without blank intermediate',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      addTearDown(() => _clearChannels(messenger));

      final likedIds = <String>{};
      final discCalls = <(int rev, String parentId, int disc, int offset, int limit)>[];
      final commands = <(PlaybackAction, Track)>[];
      Completer<void>? holdRev2Disc;

      final disc1Tracks = List.generate(
        5,
        (i) => _track(
          'd1-$i',
          'Disc 1 Track $i',
          discNumber: 1,
          trackNumber: i + 1,
          parentId: 'alb-multi',
        ),
      );
      List<Track> buildDisc2Tracks() => List.generate(
        125,
        (i) => _track(
          'd2-$i',
          'Disc 2 Track $i',
          liked: likedIds.contains('d2-$i'),
          discNumber: 2,
          trackNumber: i + 1,
          parentId: 'alb-multi',
        ),
      );

      messenger.setMockMessageHandler(_musicChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[1]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(
                    savedTracks: 130,
                    likedTracks: likedIds.length,
                    hasAlbums: true,
                    hasArtists: false,
                  )
                : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_directoryChannel, (_) async {
        return codec.encodeMessage([
          DirectoryPage(
            items: [
              MusicDestination(
                id: 'alb-multi',
                title: 'Anthology',
                artist: false,
                liked: false,
                subtitle: 'Noor',
              ),
            ],
          ),
        ]);
      });

      messenger.setMockMessageHandler(_detailChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[2]! as int;
        final limit = args[3]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: disc1Tracks.skip(offset).take(limit).toList(),
            discs: offset == 0 ? [1, 2, 0] : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_discChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final parentId = args[1]! as String;
        final disc = args[2]! as int;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        discCalls.add((rev, parentId, disc, offset, limit));
        if (rev == 2) {
          if (holdRev2Disc case final gate?) await gate.future;
        }
        final tracks = disc == 2 ? buildDisc2Tracks() : const <Track>[];
        return codec.encodeMessage([MusicPage(tracks: tracks.skip(offset).take(limit).toList())]);
      });

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      await tester.pumpWidget(
        _harness(
          child: _FlowHost(
            library: library,
            onCommand: (_, action, track) async {
              commands.add((action, track));
              if (action == PlaybackAction.favorite) {
                likedIds.add(track.id);
              }
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('library-open-albums')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anthology'));
      await tester.pumpAndSettle();

      // Disc 2 chip is available from complete `discs` even though page 1 had only Disc 1 tracks.
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pumpAndSettle();
      expect(find.text('Disc 2 Track 0'), findsOneWidget);

      // Scroll down to load 3 pages (120 tracks) and reach Disc 2 Track 105.
      final targetFinder = find.text('Disc 2 Track 105');
      await tester.dragUntilVisible(
        targetFinder,
        find.byType(CustomScrollView),
        const Offset(0, -1200),
      );
      await tester.pumpAndSettle();
      expect(targetFinder, findsOneWidget);

      final scrollController = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final offsetBeforeFavorite = scrollController.offset;
      expect(offsetBeforeFavorite, greaterThan(1000));

      // Tap favorite on Disc 2 Track 105.
      final rowFinder = find.byKey(const ValueKey('d2-105'));
      await tester.tap(find.descendant(of: rowFinder, matching: find.byType(FavoriteButton)));
      await tester.pump();
      expect(commands.single.$1, PlaybackAction.favorite);
      expect(commands.single.$2.id, 'd2-105');
      expect(commands.single.$2.parentId, 'alb-multi');

      // Bump revision while holding rev 2 discPage in flight: verify NO blank intermediate & scroll held!
      final rev2Gate = Completer<void>();
      holdRev2Disc = rev2Gate;
      library.attach(2);
      await tester.pump();
      expect(targetFinder, findsOneWidget);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));

      // Release rev 2 atomic refresh.
      rev2Gate.complete();
      holdRev2Disc = null;
      await tester.pumpAndSettle();

      // Verify bounded pages (limit <= 100) reloaded all 120 tracks across 2 pages for Disc 2.
      final rev2Calls = discCalls.where((c) => c.$1 == 2).toList();
      expect(rev2Calls, isNotEmpty);
      expect(rev2Calls.every((c) => c.$3 == 2 && c.$5 >= 1 && c.$5 <= 100), isTrue);
      expect(rev2Calls.length, 2); // 99 + 21 = 120 items

      // Disc 2 stays selected, Track 105 is still visible and liked, scroll is preserved.
      expect(targetFinder, findsOneWidget);
      final updatedFav = tester.widget<FavoriteButton>(
        find.descendant(of: rowFinder, matching: find.byType(FavoriteButton)),
      );
      expect(updatedFav.track.liked, isTrue);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));

      final detailWidget = tester.widget<DestinationDetail>(find.byType(DestinationDetail));
      expect(detailWidget.selectedDisc, 2);
      expect(detailWidget.discs, [1, 2, 0]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'distant artist bucket selection persists complete index, uses artistPage, resets on favorites, and recovers vanished buckets',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      addTearDown(() => _clearChannels(messenger));

      final dirCalls = <(int rev, bool artists, bool fav, int offset)>[];
      final artistCalls = <(int rev, String bucket, bool fav, int offset, int limit)>[];
      var mFavoriteStillExists = true;

      final aArtists = List.generate(45, (i) => _artist('a-$i', 'A Artist $i', liked: i == 0));
      final mArtists = [_artist('m-1', 'Milo', liked: true)];
      final zArtists = [_artist('z-1', 'Zara', liked: false), _artist('z-2', 'Zed', liked: false)];

      messenger.setMockMessageHandler(_musicChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[1]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(savedTracks: 50, likedTracks: 0, hasAlbums: false, hasArtists: true)
                : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_directoryChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final isArtists = args[1]! as bool;
        final favOnly = args[2]! as bool;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        dirCalls.add((rev, isArtists, favOnly, offset));
        final source = favOnly ? [aArtists.first, if (mFavoriteStillExists) ...mArtists] : aArtists;
        final index = favOnly ? ['A', if (mFavoriteStillExists) 'M'] : ['A', 'M', 'Z'];
        return codec.encodeMessage([
          DirectoryPage(
            items: source.skip(offset).take(limit).toList(),
            artistIndex: offset == 0 ? index : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_artistChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final bucket = args[1]! as String;
        final favOnly = args[2]! as bool;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        artistCalls.add((rev, bucket, favOnly, offset, limit));
        final source = switch (bucket) {
          'Z' => favOnly ? const <MusicDestination>[] : zArtists,
          'M' => (!favOnly || mFavoriteStillExists) ? mArtists : const <MusicDestination>[],
          _ => const <MusicDestination>[],
        };
        return codec.encodeMessage([
          DirectoryPage(items: source.skip(offset).take(limit).toList()),
        ]);
      });

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      await tester.pumpWidget(
        _harness(
          child: _FlowHost(library: library, onCommand: (_, _, _) async => true),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('library-open-artists')));
      await tester.pumpAndSettle();
      expect(find.text('A Artist 0'), findsOneWidget);
      expect(find.text('Zara'), findsNothing);

      // Distant bucket 'Z' is visible in the rail even though page 1 has only 'A' artists.
      final zChip = find.byKey(const ValueKey(('artist-index', 'Z')));
      expect(zChip, findsOneWidget);
      await tester.tap(zChip);
      await tester.pumpAndSettle();

      expect(artistCalls.single, (1, 'Z', false, 0, 41));
      expect(find.text('Zara'), findsOneWidget);
      expect(find.text('A Artist 0'), findsNothing);

      // Complete index rail persists while filtered to 'Z'.
      final pageWidget = tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage));
      expect(pageWidget.artistIndex, ['A', 'M', 'Z']);
      expect(pageWidget.selectedBucket, 'Z');

      // Tapping 'Z' again clears bucket filter and reloads unfiltered page.
      await tester.tap(zChip);
      await tester.pumpAndSettle();
      expect(find.text('A Artist 0'), findsOneWidget);
      expect(find.text('Zara'), findsNothing);
      expect(
        tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage)).selectedBucket,
        isNull,
      );

      // Re-select 'Z', then toggle Favorites -> resets bucket and reloads favorite index ['A', 'M'].
      await tester.tap(zChip);
      await tester.pumpAndSettle();
      expect(find.text('Zara'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('artist-filter-favorites')));
      await tester.pumpAndSettle();
      expect(dirCalls.last, (1, true, true, 0));
      expect(find.byKey(const ValueKey(('artist-index', 'Z'))), findsNothing);
      expect(find.byKey(const ValueKey(('artist-index', 'M'))), findsOneWidget);
      expect(
        tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage)).selectedBucket,
        isNull,
      );

      // Select 'M' under Favorites; then rev 2 removes 'M' from favorites -> recovers cleanly to unfiltered favorites.
      await tester.tap(find.byKey(const ValueKey(('artist-index', 'M'))));
      await tester.pumpAndSettle();
      expect(find.text('Milo'), findsOneWidget);

      mFavoriteStillExists = false;
      library.attach(2);
      await tester.pumpAndSettle();
      expect(find.text('A Artist 0'), findsOneWidget);
      expect(find.text('Milo'), findsNothing);
      final recovered = tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage));
      expect(recovered.selectedBucket, isNull);
      expect(recovered.artistIndex, ['A']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'distant disc selection updates playback pool, calls shuffleDisc on partial disc, enforces stale guards, and preserves route on detach/reattach',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      addTearDown(() => _clearChannels(messenger));

      final discCalls = <(int rev, String parentId, int disc, int offset, int limit)>[];
      final shuffleDiscCalls = <(int rev, String parentId, int disc, String? excluded)>[];
      final shuffleDetailCalls = <(int rev, String parentId, String? excluded)>[];
      final commands = <(PlaybackAction, Track)>[];
      Completer<void>? holdShuffleDisc;
      var shuffleDiscReply = MusicPage(
        tracks: [_track('d2-unloaded', 'Disc 2 Unloaded', discNumber: 2, parentId: 'alb-box')],
      );

      final disc1Page = List.generate(
        41,
        (i) => _track(
          'd1-$i',
          'Disc 1 Track $i',
          discNumber: 1,
          trackNumber: i + 1,
          parentId: 'alb-box',
        ),
      );
      final disc2Lead = _track(
        'd2-lead',
        'Disc 2 Lead',
        discNumber: 2,
        trackNumber: 1,
        parentId: 'alb-box',
      );
      // 41 identical excluded rows so _detailMore == true while all visible rows match excluded.
      final disc2Page = List.generate(41, (_) => disc2Lead);
      final disc0Tracks = [
        _track('d0-1', 'Bonus One', parentId: 'alb-box'),
        _track('d0-2', 'Bonus Two', parentId: 'alb-box'),
      ];

      messenger.setMockMessageHandler(_musicChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[1]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(savedTracks: 90, likedTracks: 0, hasAlbums: true, hasArtists: false)
                : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_directoryChannel, (_) async {
        return codec.encodeMessage([
          DirectoryPage(
            items: [
              MusicDestination(
                id: 'alb-box',
                title: 'Box Set',
                artist: false,
                liked: false,
                subtitle: 'Noor',
              ),
            ],
          ),
        ]);
      });

      messenger.setMockMessageHandler(_detailChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[2]! as int;
        final limit = args[3]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: disc1Page.skip(offset).take(limit).toList(),
            discs: offset == 0 ? [1, 2, 0] : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_discChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final parentId = args[1]! as String;
        final disc = args[2]! as int;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        discCalls.add((rev, parentId, disc, offset, limit));
        final source = switch (disc) {
          2 => disc2Page,
          0 => disc0Tracks,
          _ => disc1Page,
        };
        return codec.encodeMessage([MusicPage(tracks: source.skip(offset).take(limit).toList())]);
      });

      messenger.setMockMessageHandler(_shuffleDetailChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        shuffleDetailCalls.add((args[0]! as int, args[1]! as String, args[2] as String?));
        return codec.encodeMessage([MusicPage(tracks: [])]);
      });

      messenger.setMockMessageHandler(_shuffleDiscChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        shuffleDiscCalls.add((
          args[0]! as int,
          args[1]! as String,
          args[2]! as int,
          args[3] as String?,
        ));
        if (holdShuffleDisc case final gate?) await gate.future;
        return codec.encodeMessage([shuffleDiscReply]);
      });

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      Track? current = disc2Lead;
      var playing = true;
      late StateSetter setHostState;

      await tester.pumpWidget(
        _harness(
          child: StatefulBuilder(
            builder: (_, setState) {
              setHostState = setState;
              return _FlowHost(
                library: library,
                current: current,
                playing: playing,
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

      await tester.tap(find.byKey(const ValueKey('library-open-albums')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Box Set'));
      await tester.pump(const Duration(milliseconds: 100));

      // Select distant Disc 2 (not present in page 1 of detailPage).
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(discCalls.last, (1, 'alb-box', 2, 0, 41));

      // Lead play button targets Disc 2's lead track, NOT Disc 1.
      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(commands.last.$1, PlaybackAction.start);
      expect(commands.last.$2.id, 'd2-lead');
      expect(commands.last.$2.parentId, 'alb-box');
      commands.clear();

      // Partial Disc 2 shuffle calls shuffleDisc (never shuffleDetail).
      await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(shuffleDetailCalls, isEmpty);
      expect(shuffleDiscCalls.last, (1, 'alb-box', 2, 'd2-lead'));
      expect(commands.single.$1, PlaybackAction.start);
      expect(commands.single.$2.id, 'd2-unloaded');
      expect(commands.single.$2.parentId, 'alb-box');
      commands.clear();

      // Wrong-disc pick returned by shuffleDisc is rejected.
      shuffleDiscReply = MusicPage(
        tracks: [_track('d1-wrong', 'Wrong Disc', discNumber: 1, parentId: 'alb-box')],
      );
      await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(commands, isEmpty);

      // In-flight shuffleDisc is discarded if user switches to Disc 0 before reply arrives.
      shuffleDiscReply = MusicPage(
        tracks: [_track('d2-late', 'Late Disc 2', discNumber: 2, parentId: 'alb-box')],
      );
      final shuffleGate = Completer<void>();
      holdShuffleDisc = shuffleGate;
      await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('destination-disc-other')));
      await tester.pump(const Duration(milliseconds: 100));
      shuffleGate.complete();
      holdShuffleDisc = null;
      await tester.pump(const Duration(milliseconds: 100));
      expect(commands, isEmpty);
      expect(discCalls.last, (1, 'alb-box', 0, 0, 41));

      // Disc 0 is fully loaded (_detailMore == false): local shuffle picks strictly from Disc 0.
      setHostState(() {
        current = disc0Tracks.first;
        playing = true;
      });
      await tester.pump(const Duration(milliseconds: 100));
      final beforeDisc0Shuffle = shuffleDiscCalls.length;
      await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(shuffleDiscCalls.length, beforeDisc0Shuffle);
      expect(commands.single.$2.id, 'd0-2');
      commands.clear();

      // Detach keeps route (DestinationDetail + Disc 0) and disables/blocks stale actions.
      library.value = null;
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(
        tester.widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play'))).onPressed,
        isNull,
      );
      expect(
        tester.widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-shuffle'))).onPressed,
        isNull,
      );
      final callsBeforeDetachedTap = discCalls.length;
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(discCalls.length, callsBeforeDetachedTap);

      // Reattach resumes the preserved album and preserved Disc 0 selection cleanly.
      library.attach(2);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(discCalls.last, (2, 'alb-box', 0, 0, 41));
      expect(find.text('Bonus One'), findsOneWidget);
      expect(tester.widget<DestinationDetail>(find.byType(DestinationDetail)).selectedDisc, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'artist directory preserves bucket, loaded depth (>99), and scroll across favorite refresh and detach/reattach',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      addTearDown(() => _clearChannels(messenger));

      final likedIds = <String>{};
      final artistCalls = <(int rev, String bucket, bool fav, int offset, int limit)>[];
      Completer<void>? holdRev2Artists;

      List<MusicDestination> buildZArtists() => List.generate(
        125,
        (i) => _artist('z-$i', 'Z Artist $i', liked: likedIds.contains('z-$i')),
      );

      messenger.setMockMessageHandler(_musicChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[1]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(
                    savedTracks: 130,
                    likedTracks: 0,
                    hasAlbums: false,
                    hasArtists: true,
                  )
                : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_directoryChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[3]! as int;
        return codec.encodeMessage([
          DirectoryPage(
            items: [_artist('a-0', 'Ari')],
            artistIndex: offset == 0 ? ['A', 'Z'] : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_artistChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final bucket = args[1]! as String;
        final fav = args[2]! as bool;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        artistCalls.add((rev, bucket, fav, offset, limit));
        if (rev == 2) {
          if (holdRev2Artists case final gate?) await gate.future;
        }
        final source = bucket == 'Z' ? buildZArtists() : const <MusicDestination>[];
        return codec.encodeMessage([
          DirectoryPage(items: source.skip(offset).take(limit).toList()),
        ]);
      });

      messenger.setMockMessageHandler(_favDestChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final id = args[1]! as String;
        final liked = args[2]! as bool;
        if (liked) {
          likedIds.add(id);
        } else {
          likedIds.remove(id);
        }
        return codec.encodeMessage([null]);
      });

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      await tester.pumpWidget(
        _harness(
          child: _FlowHost(library: library, onCommand: (_, _, _) async => true),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('library-open-artists')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey(('artist-index', 'Z'))));
      await tester.pumpAndSettle();

      // Scroll to load 3 pages (120 artists) and position Z Artist 105 cleanly below the floating top bar.
      final targetFinder = find.text('Z Artist 105');
      await tester.dragUntilVisible(
        targetFinder,
        find.byType(CustomScrollView),
        const Offset(0, -1200),
      );
      await tester.pumpAndSettle();
      expect(targetFinder, findsOneWidget);

      final scrollController = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final favFinder = find.byKey(const ValueKey(('artist-row-favorite', 'z-105')));
      if (tester.getCenter(favFinder).dy < 160) {
        scrollController.jumpTo(math.max(0.0, scrollController.offset - 220));
        await tester.pumpAndSettle();
      }
      expect(tester.getCenter(favFinder).dy, greaterThan(120));

      final offsetBeforeFavorite = scrollController.offset;
      expect(offsetBeforeFavorite, greaterThan(1000));

      // Favorite Z Artist 105, then trigger rev 2 while held -> no blank intermediate, scroll preserved.
      await tester.tap(favFinder);
      await tester.pump();
      expect(likedIds.contains('z-105'), isTrue);
      final rev2Gate = Completer<void>();
      holdRev2Artists = rev2Gate;
      library.attach(2);
      await tester.pump();
      expect(targetFinder, findsOneWidget);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));

      rev2Gate.complete();
      holdRev2Artists = null;
      await tester.pumpAndSettle();

      final rev2Calls = artistCalls.where((c) => c.$1 == 2).toList();
      expect(rev2Calls.length, 2);
      expect(rev2Calls.every((c) => c.$2 == 'Z' && c.$5 >= 1 && c.$5 <= 100), isTrue);
      expect(targetFinder, findsOneWidget);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));
      expect(
        find.descendant(of: favFinder, matching: find.byIcon(Icons.favorite_rounded)),
        findsOneWidget,
      );

      // Detach keeps Artists route + bucket 'Z' and blocks taps; reattach resumes bucket 'Z'.
      library.value = null;
      await tester.pumpAndSettle();
      expect(find.byType(ArtistDirectoryPage), findsOneWidget);
      final callsBeforeDetachTap = artistCalls.length;
      await tester.tap(find.byKey(const ValueKey('artist-filter-favorites')));
      await tester.pumpAndSettle();
      expect(artistCalls.length, callsBeforeDetachTap);

      library.attach(3);
      await tester.pumpAndSettle();
      expect(artistCalls.last, (3, 'Z', false, 0, 41));
      expect(find.text('Z Artist 0'), findsOneWidget);
      expect(
        tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage)).selectedBucket,
        'Z',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deep (>495) artist directory refresh preserves loaded depth, scroll, and refreshes filtered index metadata without mixing revisions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      addTearDown(() => _clearChannels(messenger));

      const totalZArtists = 560;
      const targetLoadedDepth = 520;
      final likedIds = <String>{};
      final dirCalls = <(int rev, bool artists, bool fav, int offset, int limit)>[];
      final artistCalls = <(int rev, String bucket, bool fav, int offset, int limit)>[];

      final rev2MetaEntered = Completer<void>();
      final rev2MetaRelease = Completer<void>();
      final rev3MetaEntered = Completer<void>();
      final rev3MetaRelease = Completer<void>();
      addTearDown(() {
        if (!rev2MetaRelease.isCompleted) rev2MetaRelease.complete();
        if (!rev3MetaRelease.isCompleted) rev3MetaRelease.complete();
      });

      List<String> indexForRev(int rev) => switch (rev) {
        1 => const ['A', 'M', 'Z'],
        2 => const ['A', 'B', 'Z'],
        3 => const ['A', 'C', 'Z'],
        _ => const ['A', 'D', 'Z'],
      };

      List<MusicDestination> buildZArtists(int rev) => List.generate(
        totalZArtists,
        (i) => _artist('z-$i', 'Rev$rev Z Artist $i', liked: likedIds.contains('z-$i')),
      );

      messenger.setMockMessageHandler(_musicChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[1]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(
                    savedTracks: totalZArtists,
                    likedTracks: 0,
                    hasAlbums: false,
                    hasArtists: true,
                  )
                : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_directoryChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final isArtists = args[1]! as bool;
        final fav = args[2]! as bool;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        dirCalls.add((rev, isArtists, fav, offset, limit));
        if (rev == 2) {
          if (!rev2MetaEntered.isCompleted) rev2MetaEntered.complete();
          await rev2MetaRelease.future;
        } else if (rev == 3) {
          if (!rev3MetaEntered.isCompleted) rev3MetaEntered.complete();
          await rev3MetaRelease.future;
        }
        return codec.encodeMessage([
          DirectoryPage(
            items: [_artist('a-0', 'Rev$rev Ari')],
            artistIndex: offset == 0 ? indexForRev(rev) : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_artistChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final bucket = args[1]! as String;
        final fav = args[2]! as bool;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        artistCalls.add((rev, bucket, fav, offset, limit));
        final source = bucket == 'Z' ? buildZArtists(rev) : const <MusicDestination>[];
        return codec.encodeMessage([
          DirectoryPage(items: source.skip(offset).take(limit).toList()),
        ]);
      });

      messenger.setMockMessageHandler(_favDestChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final id = args[1]! as String;
        final liked = args[2]! as bool;
        if (liked) {
          likedIds.add(id);
        } else {
          likedIds.remove(id);
        }
        return codec.encodeMessage([null]);
      });

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      await tester.pumpWidget(
        _harness(
          child: _FlowHost(library: library, onCommand: (_, _, _) async => true),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('library-open-artists')));
      await tester.pumpAndSettle();
      final dirCallsAfterOpen = dirCalls.length;
      await tester.tap(find.byKey(const ValueKey(('artist-index', 'Z'))));
      await tester.pumpAndSettle();
      // Selecting a bucket on the same revision must not re-fetch directoryPage.
      expect(dirCalls.length, dirCallsAfterOpen);

      final scrollController = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;

      // Paginate deterministically to 520 loaded rows (13 pages of 40) without loading beyond 520.
      while (tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage)).artists.length <
          targetLoadedDepth) {
        scrollController.jumpTo(scrollController.position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      expect(
        tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage)).artists.length,
        targetLoadedDepth,
      );

      // Position row 505 cleanly centered in the viewport without triggering page 14.
      final rev1Target = find.text('Rev1 Z Artist 505');
      scrollController.jumpTo(math.max(0.0, scrollController.position.maxScrollExtent - 1500));
      await tester.pumpAndSettle();
      while (rev1Target.evaluate().isEmpty) {
        scrollController.jumpTo(scrollController.offset + 200);
        await tester.pumpAndSettle();
      }
      final favFinder = find.byKey(const ValueKey(('artist-row-favorite', 'z-505')));
      final dy = tester.getCenter(favFinder).dy;
      scrollController.jumpTo(
        (scrollController.offset + dy - 425.0).clamp(
          0.0,
          scrollController.position.maxScrollExtent - 350.0,
        ),
      );
      await tester.pumpAndSettle();
      expect(rev1Target, findsOneWidget);
      expect(tester.getCenter(favFinder).dy, inInclusiveRange(140.0, 760.0));
      expect(
        tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage)).artists.length,
        targetLoadedDepth,
      );

      final offsetBeforeFavorite = scrollController.offset;
      expect(offsetBeforeFavorite, greaterThan(5000));

      // Like row 505, then attach rev 2 which adds bucket 'B' and removes bucket 'M'.
      await tester.tap(favFinder);
      await tester.pump();
      expect(likedIds.contains('z-505'), isTrue);

      library.attach(2);
      for (var i = 0; i < 10 && !rev2MetaEntered.isCompleted; i++) {
        await tester.pump();
      }
      expect(rev2MetaEntered.isCompleted, isTrue);

      // Verify exact bounded refresh pagination for 520 rows: 6 pages, limit <= 100, single lookahead.
      final rev2ArtistCalls = artistCalls.where((c) => c.$1 == 2).toList();
      expect(rev2ArtistCalls, [
        (2, 'Z', false, 0, 100),
        (2, 'Z', false, 99, 100),
        (2, 'Z', false, 198, 100),
        (2, 'Z', false, 297, 100),
        (2, 'Z', false, 396, 100),
        (2, 'Z', false, 495, 26),
      ]);
      expect(
        rev2ArtistCalls.every(
          (c) => c.$4 < targetLoadedDepth && c.$4 + c.$5 <= targetLoadedDepth + 1,
        ),
        isTrue,
      );

      // While rev 2 metadata probe is held in flight: atomic — rev 1 rows & rev 1 index stay intact.
      expect(rev1Target, findsOneWidget);
      expect(find.text('Rev2 Z Artist 505'), findsNothing);
      expect(tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage)).artistIndex, [
        'A',
        'M',
        'Z',
      ]);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));

      // Release rev 2 metadata probe: all 520 rows and updated index ['A', 'B', 'Z'] commit atomically.
      rev2MetaRelease.complete();
      await tester.pumpAndSettle();

      expect(dirCalls.where((c) => c.$1 == 2).toList(), [(2, true, false, 0, 1)]);
      final rev2Page = tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage));
      expect(rev2Page.artists.length, targetLoadedDepth);
      expect(rev2Page.more, isTrue);
      expect(rev2Page.selectedBucket, 'Z');
      expect(rev2Page.artistIndex, ['A', 'B', 'Z']);
      expect(find.text('Rev2 Z Artist 505'), findsOneWidget);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));
      expect(
        find.descendant(of: favFinder, matching: find.byIcon(Icons.favorite_rounded)),
        findsOneWidget,
      );

      // Revision race while metadata probe is outstanding: rev 4 supersedes rev 3 with zero mixing.
      library.attach(3);
      for (var i = 0; i < 10 && !rev3MetaEntered.isCompleted; i++) {
        await tester.pump();
      }
      expect(rev3MetaEntered.isCompleted, isTrue);
      expect(find.text('Rev2 Z Artist 505'), findsOneWidget);
      expect(tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage)).artistIndex, [
        'A',
        'B',
        'Z',
      ]);

      library.attach(4);
      await tester.pumpAndSettle();
      rev3MetaRelease.complete();
      await tester.pumpAndSettle();

      final rev4Page = tester.widget<ArtistDirectoryPage>(find.byType(ArtistDirectoryPage));
      expect(rev4Page.artists.length, targetLoadedDepth);
      expect(rev4Page.selectedBucket, 'Z');
      expect(rev4Page.artistIndex, ['A', 'D', 'Z']);
      expect(find.text('Rev4 Z Artist 505'), findsOneWidget);
      expect(find.text('Rev3 Z Artist 505'), findsNothing);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));

      // Scrolling back to top exposes the refreshed index rail chips (added 'D', removed 'M'/'B').
      scrollController.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(('artist-index', 'D'))), findsOneWidget);
      expect(find.byKey(const ValueKey(('artist-index', 'M'))), findsNothing);
      expect(find.byKey(const ValueKey(('artist-index', 'B'))), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deep (>495) detail refresh preserves loaded depth, scroll, and refreshes filtered disc metadata without mixing revisions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      const codec = PlaybackApi.pigeonChannelCodec;
      addTearDown(() => _clearChannels(messenger));

      const totalDisc2Tracks = 560;
      const targetLoadedDepth = 520;
      final likedIds = <String>{};
      final detailCalls = <(int rev, String parentId, int offset, int limit)>[];
      final discCalls = <(int rev, String parentId, int disc, int offset, int limit)>[];
      final commands = <(PlaybackAction, Track)>[];

      final rev2MetaEntered = Completer<void>();
      final rev2MetaRelease = Completer<void>();
      final rev3MetaEntered = Completer<void>();
      final rev3MetaRelease = Completer<void>();
      addTearDown(() {
        if (!rev2MetaRelease.isCompleted) rev2MetaRelease.complete();
        if (!rev3MetaRelease.isCompleted) rev3MetaRelease.complete();
      });

      List<int> discsForRev(int rev) => switch (rev) {
        1 => const [1, 2, 0],
        2 => const [1, 2, 3],
        3 => const [1, 2, 4],
        4 => const [1, 2, 5],
        _ => const [2],
      };

      List<Track> buildDisc2Tracks(int rev) => List.generate(
        totalDisc2Tracks,
        (i) => _track(
          'd2-$i',
          'Rev$rev Disc 2 Track $i',
          liked: likedIds.contains('d2-$i'),
          discNumber: 2,
          trackNumber: i + 1,
          parentId: 'alb-deep',
        ),
      );

      messenger.setMockMessageHandler(_musicChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final offset = args[1]! as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(
                    savedTracks: totalDisc2Tracks + 5,
                    likedTracks: likedIds.length,
                    hasAlbums: true,
                    hasArtists: false,
                  )
                : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_directoryChannel, (_) async {
        return codec.encodeMessage([
          DirectoryPage(
            items: [
              MusicDestination(
                id: 'alb-deep',
                title: 'Deep Anthology',
                artist: false,
                liked: false,
                subtitle: 'Noor',
              ),
            ],
          ),
        ]);
      });

      messenger.setMockMessageHandler(_detailChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final parentId = args[1]! as String;
        final offset = args[2]! as int;
        final limit = args[3]! as int;
        detailCalls.add((rev, parentId, offset, limit));
        if (rev == 2) {
          if (!rev2MetaEntered.isCompleted) rev2MetaEntered.complete();
          await rev2MetaRelease.future;
        } else if (rev == 3) {
          if (!rev3MetaEntered.isCompleted) rev3MetaEntered.complete();
          await rev3MetaRelease.future;
        }
        final source = rev == 5
            ? [
                _track(
                  'd2-only',
                  'Rev5 Sole Disc Track',
                  discNumber: 2,
                  trackNumber: 1,
                  parentId: parentId,
                ),
              ]
            : List.generate(
                5,
                (i) => _track(
                  'd1-$i',
                  'Rev$rev Disc 1 Track $i',
                  discNumber: 1,
                  trackNumber: i + 1,
                  parentId: parentId,
                ),
              );
        return codec.encodeMessage([
          MusicPage(
            tracks: source.skip(offset).take(limit).toList(),
            discs: offset == 0 ? discsForRev(rev) : null,
          ),
        ]);
      });

      messenger.setMockMessageHandler(_discChannel, (data) async {
        final args = codec.decodeMessage(data)! as List<Object?>;
        final rev = args[0]! as int;
        final parentId = args[1]! as String;
        final disc = args[2]! as int;
        final offset = args[3]! as int;
        final limit = args[4]! as int;
        discCalls.add((rev, parentId, disc, offset, limit));
        final source = disc == 2 ? buildDisc2Tracks(rev) : const <Track>[];
        return codec.encodeMessage([MusicPage(tracks: source.skip(offset).take(limit).toList())]);
      });

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      await tester.pumpWidget(
        _harness(
          child: _FlowHost(
            library: library,
            onCommand: (_, action, track) async {
              commands.add((action, track));
              if (action == PlaybackAction.favorite) {
                likedIds.add(track.id);
              }
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('library-open-albums')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deep Anthology'));
      await tester.pumpAndSettle();

      final detailCallsAfterOpen = detailCalls.length;
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pumpAndSettle();
      // Selecting a disc on the same revision must not re-fetch detailPage.
      expect(detailCalls.length, detailCallsAfterOpen);

      final scrollController = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;

      // Paginate deterministically to 520 loaded tracks (13 pages of 40) without loading beyond 520.
      while (tester.widget<DestinationDetail>(find.byType(DestinationDetail)).tracks.length <
          targetLoadedDepth) {
        scrollController.jumpTo(scrollController.position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      expect(
        tester.widget<DestinationDetail>(find.byType(DestinationDetail)).tracks.length,
        targetLoadedDepth,
      );

      // Position track 505 cleanly centered in the viewport without triggering page 14.
      final rev1Target = find.text('Rev1 Disc 2 Track 505');
      scrollController.jumpTo(math.max(0.0, scrollController.position.maxScrollExtent - 1500));
      await tester.pumpAndSettle();
      while (rev1Target.evaluate().isEmpty) {
        scrollController.jumpTo(scrollController.offset + 200);
        await tester.pumpAndSettle();
      }
      final rowFinder = find.byKey(const ValueKey('d2-505'));
      final favFinder = find.descendant(of: rowFinder, matching: find.byType(FavoriteButton));
      final dy = tester.getCenter(favFinder).dy;
      scrollController.jumpTo(
        (scrollController.offset + dy - 425.0).clamp(
          0.0,
          scrollController.position.maxScrollExtent - 350.0,
        ),
      );
      await tester.pumpAndSettle();
      expect(rev1Target, findsOneWidget);
      expect(tester.getCenter(favFinder).dy, inInclusiveRange(140.0, 760.0));
      expect(
        tester.widget<DestinationDetail>(find.byType(DestinationDetail)).tracks.length,
        targetLoadedDepth,
      );

      final offsetBeforeFavorite = scrollController.offset;
      expect(offsetBeforeFavorite, greaterThan(5000));

      // Favorite track 505, then attach rev 2 which adds Disc 3 and removes Disc 0.
      await tester.tap(favFinder);
      await tester.pump();
      expect(commands.single.$1, PlaybackAction.favorite);
      expect(commands.single.$2.id, 'd2-505');
      expect(commands.single.$2.parentId, 'alb-deep');

      library.attach(2);
      for (var i = 0; i < 10 && !rev2MetaEntered.isCompleted; i++) {
        await tester.pump();
      }
      expect(rev2MetaEntered.isCompleted, isTrue);

      // Verify exact bounded refresh pagination for 520 tracks: 6 pages, limit <= 100, single lookahead.
      final rev2DiscCalls = discCalls.where((c) => c.$1 == 2).toList();
      expect(rev2DiscCalls, [
        (2, 'alb-deep', 2, 0, 100),
        (2, 'alb-deep', 2, 99, 100),
        (2, 'alb-deep', 2, 198, 100),
        (2, 'alb-deep', 2, 297, 100),
        (2, 'alb-deep', 2, 396, 100),
        (2, 'alb-deep', 2, 495, 26),
      ]);
      expect(
        rev2DiscCalls.every(
          (c) => c.$4 < targetLoadedDepth && c.$4 + c.$5 <= targetLoadedDepth + 1,
        ),
        isTrue,
      );

      // While rev 2 metadata probe is held in flight: atomic — rev 1 tracks & rev 1 discs stay intact.
      expect(rev1Target, findsOneWidget);
      expect(find.text('Rev2 Disc 2 Track 505'), findsNothing);
      expect(tester.widget<DestinationDetail>(find.byType(DestinationDetail)).discs, [1, 2, 0]);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));

      // Release rev 2 metadata probe: all 520 tracks and updated discs [1, 2, 3] commit atomically.
      rev2MetaRelease.complete();
      await tester.pumpAndSettle();

      expect(detailCalls.where((c) => c.$1 == 2).toList(), [(2, 'alb-deep', 0, 1)]);
      final rev2Detail = tester.widget<DestinationDetail>(find.byType(DestinationDetail));
      expect(rev2Detail.tracks.length, targetLoadedDepth);
      expect(rev2Detail.onLoadMore, isNotNull);
      expect(rev2Detail.selectedDisc, 2);
      expect(rev2Detail.discs, [1, 2, 3]);
      expect(find.text('Rev2 Disc 2 Track 505'), findsOneWidget);
      expect(tester.widget<FavoriteButton>(favFinder).track.liked, isTrue);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));

      // Revision race while metadata probe is outstanding: rev 4 supersedes rev 3 with zero mixing.
      library.attach(3);
      for (var i = 0; i < 10 && !rev3MetaEntered.isCompleted; i++) {
        await tester.pump();
      }
      expect(rev3MetaEntered.isCompleted, isTrue);
      expect(find.text('Rev2 Disc 2 Track 505'), findsOneWidget);
      expect(tester.widget<DestinationDetail>(find.byType(DestinationDetail)).discs, [1, 2, 3]);

      library.attach(4);
      await tester.pumpAndSettle();
      rev3MetaRelease.complete();
      await tester.pumpAndSettle();

      final rev4Detail = tester.widget<DestinationDetail>(find.byType(DestinationDetail));
      expect(rev4Detail.tracks.length, targetLoadedDepth);
      expect(rev4Detail.selectedDisc, 2);
      expect(rev4Detail.discs, [1, 2, 5]);
      expect(find.text('Rev4 Disc 2 Track 505'), findsOneWidget);
      expect(find.text('Rev3 Disc 2 Track 505'), findsNothing);
      expect(scrollController.offset, closeTo(offsetBeforeFavorite, 1.0));

      // Scrolling back to top exposes the refreshed disc chips (added Disc 5, removed Other/Disc 3).
      scrollController.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('destination-disc-5')), findsOneWidget);
      expect(find.byKey(const ValueKey('destination-disc-other')), findsNothing);
      expect(find.byKey(const ValueKey('destination-disc-3')), findsNothing);

      // Collapsing to a single disc clears the stale disc filter and reloads unfiltered cleanly.
      library.attach(5);
      await tester.pumpAndSettle();
      final rev5Detail = tester.widget<DestinationDetail>(find.byType(DestinationDetail));
      expect(rev5Detail.selectedDisc, isNull);
      expect(rev5Detail.discs, [2]);
      expect(find.text('Rev5 Sole Disc Track'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
