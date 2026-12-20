import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/explore_flow.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/explore_repository.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';
import 'package:vehicoule/ui/top_bar.dart';

import 'player_test_support.dart';

bool _hasClipPathLayer(Layer? layer) {
  if (layer == null) return false;
  if (layer is ClipPathLayer) return true;
  if (layer is ContainerLayer) {
    for (var child = layer.firstChild; child != null; child = child.nextSibling) {
      if (_hasClipPathLayer(child)) return true;
    }
  }
  return false;
}

void _expectClean(WidgetTester tester, String label) {
  expect(tester.takeException(), isNull, reason: 'unexpected exception ($label)');
  expect(
    _hasClipPathLayer(tester.binding.renderViews.first.debugLayer),
    isFalse,
    reason: 'ClipPathLayer detected ($label)',
  );
  expect(find.byType(BackdropFilter), findsNothing, reason: 'BackdropFilter detected ($label)');
}

Track _track(
  String id, {
  required String title,
  String artist = 'Daft Punk',
  int? discNumber,
  int? trackNumber,
  bool liked = false,
}) => Track(
  id: id,
  title: title,
  artist: artist,
  liked: liked,
  discNumber: discNumber,
  trackNumber: trackNumber,
);

/// Deterministic catalog source driven directly by a configurable builder so
/// tests can mutate albums/artists cleanly across catalog refreshes.
final class _TestExploreSource implements ExploreCatalogSource {
  _TestExploreSource(this._build);

  final ExploreCatalog Function(List<Track> tracks) _build;

  @override
  ExploreCatalog build(List<Track> tracks) => _build(tracks);
}

ExploreCatalog _catalogWith({
  required List<Track> allTracks,
  required List<ExploreAlbum> albums,
  required List<ExploreArtist> artists,
}) {
  final category = ExploreCategory(
    id: 'electronic',
    kind: ExploreCategoryKind.genre,
    labelKey: 'electronic',
    title: 'Electronic',
    tracks: allTracks,
    highlights: [for (final a in albums) ExploreCurrent.fromAlbum(a)],
    albums: albums,
    artists: artists,
    relatedCategoryIds: const [],
  );
  return ExploreCatalog(
    tracks: allTracks,
    categories: [category],
    primaryGenreByTrackId: {for (final t in allTracks) t.id: 'electronic'},
    discoverCarousel: [for (final a in albums) ExploreCurrent.fromAlbum(a)],
    newAlbums: albums,
    newSingles: allTracks,
    topTracks: {
      ExploreRegion.world: [
        for (final (i, t) in allTracks.indexed)
          ExploreChartEntry(rank: i + 1, delta: 0, track: t, categoryId: 'electronic'),
      ],
    },
    topAlbums: {ExploreRegion.world: albums},
    regions: const [ExploreRegion.world],
    shuffleRandom: Random(7),
  );
}

class _FlowHost extends ChangeNotifier {
  _FlowHost({required this.source, required List<Track> tracks}) : tracks = List<Track>.of(tracks);

  ExploreCatalogSource source;
  List<Track> tracks;
  Track? current;
  bool playing = false;
  bool active = true;
  final played = <String>[];
  final favorited = <String>[];

  void setPlayback(Track? track, {required bool playing}) {
    current = track;
    this.playing = playing;
    notifyListeners();
  }

  void refresh({required ExploreCatalogSource source, required List<Track> tracks}) {
    this.source = source;
    this.tracks = List<Track>.of(tracks);
    notifyListeners();
  }
}

Widget _renderTopBar(BuildContext context, TopBarSpec bar) {
  final chrome = shellChromeColors(Theme.of(context).colorScheme);
  final actions = bar.trailingActions;
  return Padding(
    padding: const EdgeInsets.fromLTRB(12, 48, 12, 0),
    child: FloatingTopBar(
      leading: TopBarCapsule(
        color: chrome.capsuleFill(1),
        child: TopBarIconButton(
          key: const ValueKey('top-back'),
          chrome: chrome,
          tooltip: 'Back',
          icon: Icons.arrow_back_rounded,
          onPressed: bar.onBack,
        ),
      ),
      trailing: actions == null
          ? null
          : TopBarCapsule(
              color: chrome.capsuleFill(1),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final action in actions)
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
  );
}

Future<void> _mountFlow(
  WidgetTester tester,
  _FlowHost host, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  await tester.binding.setSurfaceSize(const Size(412, 890));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  final flowKey = UniqueKey();
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(brightness),
      locale: locale,
      supportedLocales: const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: const MediaQueryData(
          size: Size(412, 890),
          disableAnimations: true,
          padding: EdgeInsets.only(top: 44, bottom: 24),
          devicePixelRatio: 3,
        ),
        child: DefaultAssetBundle(
          bundle: ArtworkBundle(),
          child: Scaffold(
            body: ListenableBuilder(
              listenable: host,
              builder: (context, _) => ExploreFlow(
                key: flowKey,
                catalogSource: host.source,
                header: 78,
                isActive: () => host.active,
                tracks: host.tracks,
                current: host.current,
                playing: host.playing,
                play: (track) =>
                    () => host.played.add(track.id),
                favorite: (track) =>
                    () => host.favorited.add(track.id),
                builder: (navigator, bar) => Stack(
                  fit: StackFit.expand,
                  children: [
                    navigator,
                    if (bar != null)
                      Positioned(top: 0, left: 0, right: 0, child: _renderTopBar(context, bar)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openAlbumFromHub(WidgetTester tester, String albumTitle) async {
  await tester.tap(find.byKey(const ValueKey('explore-open-releases')));
  await tester.pumpAndSettle();
  final card = find.text(albumTitle);
  final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView).last).controller!;
  final max = scroll.position.maxScrollExtent;
  for (var offset = 0.0; offset <= max + 200; offset += 160) {
    scroll.jumpTo(offset.clamp(0.0, max));
    await tester.pump();
    if (card.hitTestable().evaluate().isNotEmpty) break;
  }
  expect(card.hitTestable(), findsWidgets, reason: 'expected album $albumTitle in Releases');
  await tester.tap(card.hitTestable().first);
  await tester.pumpAndSettle();
  expect(find.byType(DestinationDetail), findsOneWidget);
}

Future<void> _openArtistFromCategory(WidgetTester tester, String artistName) async {
  final hubScroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView).last).controller!;
  final genresAction = find.byKey(const ValueKey('explore-see-all-moods-genres'));
  for (var offset = 0.0; offset <= hubScroll.position.maxScrollExtent + 200; offset += 160) {
    hubScroll.jumpTo(offset.clamp(0.0, hubScroll.position.maxScrollExtent));
    await tester.pump();
    if (genresAction.hitTestable().evaluate().isNotEmpty) break;
  }
  await tester.tap(genresAction);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Electronic').first);
  await tester.pumpAndSettle();
  final card = find.text(artistName);
  final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView).last).controller!;
  final max = scroll.position.maxScrollExtent;
  for (var offset = 0.0; offset <= max + 200; offset += 160) {
    scroll.jumpTo(offset.clamp(0.0, max));
    await tester.pump();
    if (card.hitTestable().evaluate().isNotEmpty) break;
  }
  expect(card.hitTestable(), findsWidgets, reason: 'expected artist $artistName in category');
  await tester.tap(card.hitTestable().last);
  await tester.pumpAndSettle();
  expect(find.byType(DestinationDetail), findsOneWidget);
}

void main() {
  testWidgets(
    'Explore album detail scopes top bar Play and Shuffle to selected disc, retains row actions, and resets on pop',
    (tester) async {
      final d1a = _track('d1a', title: 'Disc 1 Opener', discNumber: 1, trackNumber: 1);
      final d1b = _track('d1b', title: 'Disc 1 Closer', discNumber: 1, trackNumber: 2);
      final d2a = _track('d2a', title: 'Disc 2 Opener', discNumber: 2, trackNumber: 1);
      final d2b = _track('d2b', title: 'Disc 2 Closer', discNumber: 2, trackNumber: 2);
      final d0a = _track('d0a', title: 'Hidden Bonus');
      final allTracks = [d1a, d1b, d2a, d2b, d0a];

      ExploreCatalog buildMultiDisc(List<Track> tracks) {
        final album = ExploreAlbum(
          id: 'alb-multi',
          title: 'Double Horizon',
          artist: 'Daft Punk',
          kind: ExploreAlbumKind.album,
          categoryId: 'electronic',
          tracks: tracks,
        );
        return _catalogWith(allTracks: tracks, albums: [album], artists: const []);
      }

      final host = _FlowHost(source: _TestExploreSource(buildMultiDisc), tracks: allTracks);
      await _mountFlow(tester, host);

      await _openAlbumFromHub(tester, 'Double Horizon');
      expect(find.byKey(const ValueKey('destination-disc-rail')), findsOneWidget);

      // Unfiltered: top bar Play starts album lead (d1a).
      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pumpAndSettle();
      expect(host.played, ['d1a']);

      // Select Disc 2: top bar Play starts Disc 2 lead (d2a).
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pumpAndSettle();
      expect(find.text('Disc 1 Opener'), findsNothing);
      expect(find.text('Disc 2 Opener'), findsOneWidget);
      expect(find.text('Disc 2 Closer'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pumpAndSettle();
      expect(host.played.last, 'd2a');

      // While d2a is playing, top bar Shuffle picks strictly from Disc 2 excluding d2a -> d2b.
      host.setPlayback(d2a, playing: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
      await tester.pumpAndSettle();
      expect(host.played.last, 'd2b');

      // Direct track row Play and Favorite continue to work on filtered rows.
      final rowD2b = find.byKey(const ValueKey('d2b'));
      await tester.tap(find.descendant(of: rowD2b, matching: find.byType(ListTile)));
      await tester.pumpAndSettle();
      expect(host.played.last, 'd2b');
      await tester.tap(
        find.descendant(of: rowD2b, matching: find.byIcon(Icons.favorite_border_rounded)),
      );
      await tester.pumpAndSettle();
      expect(host.favorited, ['d2b']);

      // Select single-track "Other tracks" disc: top bar Play plays d0a, and when d0a is playing,
      // top bar Shuffle disables because no alternative track exists on that disc.
      await tester.tap(find.byKey(const ValueKey('destination-disc-other')));
      await tester.pumpAndSettle();
      expect(find.text('Hidden Bonus'), findsOneWidget);
      expect(find.text('Disc 2 Opener'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pumpAndSettle();
      expect(host.played.last, 'd0a');

      host.setPlayback(d0a, playing: true);
      await tester.pumpAndSettle();
      final shuffleWhenSolo = tester.widget<TopBarIconButton>(
        find.byKey(const ValueKey('top-bar-shuffle')),
      );
      expect(shuffleWhenSolo.onPressed, isNull);

      // Re-tap active chip clears filter -> full album pool restored and Shuffle re-enabled.
      await tester.tap(find.byKey(const ValueKey('destination-disc-other')));
      await tester.pumpAndSettle();
      expect(find.text('Disc 1 Opener'), findsOneWidget);
      final shuffleAfterClear = tester.widget<TopBarIconButton>(
        find.byKey(const ValueKey('top-bar-shuffle')),
      );
      expect(shuffleAfterClear.onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pumpAndSettle();
      expect(host.played.last, 'd1a');

      // Select Disc 2, pop back to Releases, and reopen album -> disc selection resets to unfiltered.
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
            .selected,
        isTrue,
      );

      await tester.tap(find.byKey(const ValueKey('top-back')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Double Horizon').hitTestable().first);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
            .selected,
        isFalse,
      );
      expect(find.text('Disc 1 Opener'), findsOneWidget);
      expect(find.text('Disc 2 Opener'), findsOneWidget);

      // Select Disc 2, then catalog refresh removes Disc 2 -> selection prunes cleanly.
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pumpAndSettle();
      final disc1Only = [d1a, d1b];
      host.refresh(source: _TestExploreSource(buildMultiDisc), tracks: disc1Only);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('destination-disc-rail')), findsNothing);
      expect(find.text('Disc 1 Opener'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pumpAndSettle();
      expect(host.played.last, 'd1a');

      _expectClean(tester, 'explore album disc selection');
    },
  );

  testWidgets(
    'Explore distinguishes disappeared album/artist during refresh from genuine empty and blocks stale actions',
    (tester) async {
      for (final (locale, brightness, unavailableText, emptyAlbumText, emptyArtistText) in const [
        (
          Locale('en'),
          Brightness.light,
          'Tracks unavailable',
          'No tracks in this album.',
          'No tracks for this artist.',
        ),
        (
          Locale('fr'),
          Brightness.dark,
          'Titres indisponibles',
          'Aucun titre dans cet album.',
          'Aucun titre pour cet artiste.',
        ),
      ]) {
        final d1 = _track('t1', title: 'Alpha One', discNumber: 1, trackNumber: 1);
        final d2 = _track('t2', title: 'Beta Two', discNumber: 2, trackNumber: 1);
        final initialTracks = [d1, d2];

        ExploreCatalog fullCatalog(List<Track> tracks) => _catalogWith(
          allTracks: tracks,
          albums: [
            ExploreAlbum(
              id: 'alb-target',
              title: 'Target Album',
              artist: 'Daft Punk',
              kind: ExploreAlbumKind.album,
              categoryId: 'electronic',
              tracks: tracks,
            ),
          ],
          artists: [
            ExploreArtist(id: 'art-target', name: 'Daft Punk', followed: false, tracks: tracks),
          ],
        );

        final host = _FlowHost(source: _TestExploreSource(fullCatalog), tracks: initialTracks);
        await _mountFlow(tester, host, locale: locale, brightness: brightness);

        // 1. Open album and capture pre-refresh callbacks.
        await _openAlbumFromHub(tester, 'Target Album');
        final staleAlbumPlay = tester
            .widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play')))
            .onPressed!;
        final staleAlbumShuffle = tester
            .widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-shuffle')))
            .onPressed!;
        final staleDiscTap = tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
            .onPressed!;
        final staleRow = tester.widget<TrackMediaRow>(find.byType(TrackMediaRow).first);
        final staleRowPlay = staleRow.onPlay!;
        final staleRowFav = staleRow.onFavorite!;

        // 2. Refresh catalog so 'alb-target' disappears -> unavailable (NOT empty), no Retry button.
        final otherTrack = _track('other', title: 'Unrelated', artist: 'Other');
        host.refresh(
          source: _TestExploreSource(
            (tracks) => _catalogWith(
              allTracks: tracks,
              albums: [
                ExploreAlbum(
                  id: 'alb-other',
                  title: 'Other Album',
                  artist: 'Other',
                  kind: ExploreAlbumKind.album,
                  categoryId: 'electronic',
                  tracks: tracks,
                ),
              ],
              artists: const [],
            ),
          ),
          tracks: [otherTrack],
        );
        await tester.pumpAndSettle();

        expect(find.text(unavailableText), findsOneWidget);
        expect(find.text(emptyAlbumText), findsNothing);
        expect(find.byKey(const ValueKey('destination-retry')), findsNothing);
        expect(find.byKey(const ValueKey('destination-disc-rail')), findsNothing);
        expect(
          tester.widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play'))).onPressed,
          isNull,
        );
        expect(
          tester.widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-shuffle'))).onPressed,
          isNull,
        );

        // All stale callbacks captured before the refresh are completely ignored.
        staleAlbumPlay();
        staleAlbumShuffle();
        staleDiscTap();
        staleRowPlay();
        staleRowFav();
        await tester.pump();
        expect(host.played, isEmpty);
        expect(host.favorited, isEmpty);

        // 3. Refresh catalog so 'alb-target' exists again with genuinely empty tracks -> empty message.
        host.refresh(
          source: _TestExploreSource(
            (tracks) => _catalogWith(
              allTracks: tracks,
              albums: [
                ExploreAlbum(
                  id: 'alb-target',
                  title: 'Target Album',
                  artist: 'Daft Punk',
                  kind: ExploreAlbumKind.album,
                  categoryId: 'electronic',
                  tracks: const [],
                ),
              ],
              artists: const [],
            ),
          ),
          tracks: [
            otherTrack,
            _track('other2', title: 'Unrelated 2', artist: 'Other'),
          ],
        );
        await tester.pumpAndSettle();

        expect(find.text(emptyAlbumText), findsOneWidget);
        expect(find.text(unavailableText), findsNothing);
        expect(find.byKey(const ValueKey('destination-retry')), findsNothing);
        expect(
          tester.widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play'))).onPressed,
          isNull,
        );

        // Back pops cleanly to Releases, then back to hub.
        await tester.tap(find.byKey(const ValueKey('top-back')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('top-back')));
        await tester.pumpAndSettle();

        // 4. Restore full catalog, open artist detail, capture pre-refresh callbacks.
        host.refresh(source: _TestExploreSource(fullCatalog), tracks: initialTracks);
        await tester.pumpAndSettle();
        await _openArtistFromCategory(tester, 'Daft Punk');
        final staleArtistPlay = tester
            .widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play')))
            .onPressed!;
        final staleArtistRow = tester.widget<TrackMediaRow>(find.byType(TrackMediaRow).first);
        final staleArtistRowPlay = staleArtistRow.onPlay!;
        final staleArtistRowFav = staleArtistRow.onFavorite!;

        // 5. Artist disappears during refresh -> unavailable (NOT empty), no Retry, stale actions blocked.
        host.refresh(
          source: _TestExploreSource(
            (tracks) => _catalogWith(allTracks: tracks, albums: const [], artists: const []),
          ),
          tracks: [otherTrack],
        );
        await tester.pumpAndSettle();

        expect(find.text(unavailableText), findsOneWidget);
        expect(find.text(emptyArtistText), findsNothing);
        expect(find.byKey(const ValueKey('destination-retry')), findsNothing);
        expect(
          tester.widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play'))).onPressed,
          isNull,
        );
        staleArtistPlay();
        staleArtistRowPlay();
        staleArtistRowFav();
        await tester.pump();
        expect(host.played, isEmpty);
        expect(host.favorited, isEmpty);

        // 6. Artist present in catalog with genuinely empty tracks -> empty artist message.
        host.refresh(
          source: _TestExploreSource(
            (tracks) => _catalogWith(
              allTracks: tracks,
              albums: const [],
              artists: [
                ExploreArtist(
                  id: 'art-target',
                  name: 'Daft Punk',
                  followed: false,
                  tracks: const [],
                ),
              ],
            ),
          ),
          tracks: [
            otherTrack,
            _track('other3', title: 'Unrelated 3', artist: 'Other'),
          ],
        );
        await tester.pumpAndSettle();

        expect(find.text(emptyArtistText), findsOneWidget);
        expect(find.text(unavailableText), findsNothing);
        expect(find.byKey(const ValueKey('destination-retry')), findsNothing);

        _expectClean(tester, 'explore unavailable vs empty ${locale.languageCode} $brightness');
      }
    },
  );
}
