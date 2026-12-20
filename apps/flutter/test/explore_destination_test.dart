import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/charts_page.dart';
import 'package:vehicoule/explore/explore_hub.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/explore_repository.dart';
import 'package:vehicoule/explore/genre_page.dart';
import 'package:vehicoule/explore/releases_page.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/media_collection.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';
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

List<Track> _fixture({int count = 10, Set<String> liked = const {}}) {
  final base = playerTracks();
  final tracks = <Track>[
    ...base,
    for (var i = base.length; i < count; i++)
      Track(
        id: 'extra-$i',
        title: 'Extra $i',
        artist: 'Artist $i',
        liked: false,
        artworkAsset: base[i % base.length].artworkAsset,
      ),
  ].take(count).toList();
  for (final track in tracks) {
    track.liked = liked.contains(track.id);
  }
  return tracks;
}

class _Host extends ChangeNotifier {
  _Host({required List<Track> tracks}) : tracks = List<Track>.of(tracks);

  List<Track> tracks;
  Track? current;
  bool playing = false;
  bool ready = true;
  final played = <String>[];
  final favorited = <String>[];

  void setCurrent(Track? track, {bool playing = false}) {
    current = track;
    this.playing = playing;
    notifyListeners();
  }

  void setTracks(List<Track> next) {
    tracks = List<Track>.of(next);
    notifyListeners();
  }
}

Future<void> _mount(
  WidgetTester tester,
  _Host host, {
  Size size = const Size(412, 890),
  double scale = 1.0,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  bool disableAnimations = true,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(brightness),
      locale: locale,
      supportedLocales: const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(scale),
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          devicePixelRatio: 3,
        ),
        child: DefaultAssetBundle(
          bundle: ArtworkBundle(),
          child: ListenableBuilder(
            listenable: host,
            builder: (context, _) => CompactShell(
              tracks: host.tracks,
              current: host.current,
              playing: host.playing,
              play: (track) => host.ready ? () => host.played.add(track.id) : null,
              favorite: (track) => host.ready ? () => host.favorited.add(track.id) : null,
              miniPlayer: const SizedBox(height: 78, child: Text('Transport')),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
}

Future<void> _openExplore(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.explore_outlined));
  await tester.pumpAndSettle();
}

ScrollController _scrollController(WidgetTester tester) =>
    tester.widget<CustomScrollView>(find.byType(CustomScrollView).last).controller!;

Future<void> _scrollToFind(WidgetTester tester, Finder finder) async {
  final controller = _scrollController(tester);
  final max = controller.position.maxScrollExtent;
  for (var offset = 0.0; offset <= max + 200; offset += 160) {
    controller.jumpTo(offset.clamp(0.0, max));
    await tester.pump();
    if (finder.hitTestable().evaluate().isNotEmpty) return;
  }
}

Future<void> _tapBack(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.arrow_back_rounded));
  await tester.pumpAndSettle();
}

Future<void> _tapTopPlay(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('top-bar-play')));
  await tester.pumpAndSettle();
}

Future<void> _tapTopShuffle(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'ExploreHub album opens DestinationDetail with shared top bar, real actions, and no destination favorite',
    (tester) async {
      final host = _Host(tracks: _fixture(liked: {'outside'}));
      await _mount(tester, host);
      await _openExplore(tester);

      final catalog = ExploreCatalogSource.defaultSource.build(host.tracks);
      final album = catalog.forRegion(ExploreRegion.world).albums.first;

      final albumCard = find.descendant(
        of: find.byKey(const ValueKey('explore-new-releases-shelf')),
        matching: find.text(album.title),
      );
      await _scrollToFind(tester, albumCard);
      await tester.tap(albumCard);
      await tester.pumpAndSettle();

      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(host.played, isEmpty);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('destination-hero')),
          matching: find.text(album.title),
        ),
        findsOneWidget,
      );
      // Explore preview IDs are transient: no destination favorite button.
      expect(find.byKey(const ValueKey('destination-favorite')), findsNothing);
      // Shared top bar provides Back + Play + Shuffle.
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      expect(find.byKey(const ValueKey('top-bar-play')), findsOneWidget);
      expect(find.byKey(const ValueKey('top-bar-shuffle')), findsOneWidget);

      // Real top bar play + shuffle.
      await _tapTopPlay(tester);
      expect(host.played, [album.leadTrack!.id]);

      host.setCurrent(album.leadTrack, playing: true);
      await tester.pumpAndSettle();
      if (album.tracks.length > 1) {
        await _tapTopShuffle(tester);
        expect(host.played.length, 2);
        expect(album.tracks.map((t) => t.id), contains(host.played.last));
      }

      // Real track play and track favorite inside DestinationDetail.
      final targetTrack = album.tracks.last;
      await _scrollToFind(tester, find.text(targetTrack.title));
      await tester.tap(find.text(targetTrack.title));
      await tester.pumpAndSettle();
      expect(host.played.last, targetTrack.id);

      final rowFinder = find.ancestor(
        of: find.text(targetTrack.title),
        matching: find.byType(TrackMediaRow),
      );
      final heart = find.descendant(
        of: rowFinder,
        matching: find.byWidgetPredicate(
          (w) =>
              w is Icon &&
              (w.icon == Icons.favorite_rounded || w.icon == Icons.favorite_border_rounded),
        ),
      );
      await tester.tap(heart);
      await tester.pumpAndSettle();
      expect(host.favorited, [targetTrack.id]);
      _expectClean(tester, 'explore hub album detail');

      // Back returns cleanly to ExploreHub.
      await _tapBack(tester);
      expect(find.byType(ExploreHub), findsOneWidget);
      expect(find.byType(DestinationDetail), findsNothing);
    },
  );

  testWidgets(
    'ReleasesPage opens album and followed artist destinations and preserves direct single playback',
    (tester) async {
      final host = _Host(tracks: _fixture(liked: {'sillage', 'outside'}));
      await _mount(tester, host);
      await _openExplore(tester);

      final catalog = ExploreCatalogSource.defaultSource.build(host.tracks);
      final view = catalog.forRegion(ExploreRegion.world);
      expect(view.albums, isNotEmpty);
      expect(view.followedArtists, isNotEmpty);

      await tester.tap(find.byKey(const ValueKey('explore-open-releases')));
      await tester.pumpAndSettle();
      expect(find.byType(ReleasesPage), findsOneWidget);

      // Direct track playback on New singles is preserved.
      final single = view.singles.first;
      final singleFinder = find.descendant(
        of: find.byType(TrackMediaRow),
        matching: find.text(single.title),
      );
      await _scrollToFind(tester, singleFinder);
      await tester.tap(singleFinder.first);
      await tester.pumpAndSettle();
      expect(host.played, [single.id]);
      expect(find.byType(ReleasesPage), findsOneWidget);

      // Albums & EPs opens DestinationDetail (album).
      await _scrollToFind(tester, find.byType(MediaGrid));
      final albumGrid = tester.widget<MediaGrid>(find.byType(MediaGrid).first);
      expect(albumGrid.items, isNotEmpty);
      final albumTitle = albumGrid.items.first.title;
      final albumFinder = find.descendant(
        of: find.byType(MediaGrid),
        matching: find.text(albumTitle),
      );
      await _scrollToFind(tester, albumFinder);
      await tester.tap(albumFinder.first);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(find.text('ALBUM'), findsOneWidget);
      expect(find.byKey(const ValueKey('destination-favorite')), findsNothing);
      _expectClean(tester, 'releases album detail');

      await _tapBack(tester);
      expect(find.byType(ReleasesPage), findsOneWidget);

      // Followed artists opens DestinationDetail (artist) with no destination favorite.
      final artist = view.followedArtists.first;
      final artistFinder = find.descendant(
        of: find.byType(MediaShelf),
        matching: find.text(artist.name),
      );
      await _scrollToFind(tester, artistFinder);
      await tester.tap(artistFinder.first);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(find.text('ARTIST'), findsOneWidget);
      expect(find.byKey(const ValueKey('destination-favorite')), findsNothing);
      await _tapTopPlay(tester);
      expect(host.played.last, artist.leadTrack!.id);
      _expectClean(tester, 'releases artist detail');

      // System back pops to ReleasesPage.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ReleasesPage), findsOneWidget);
    },
  );

  testWidgets(
    'GenrePage opens artist and album destinations and Explore tab re-tap returns to hub',
    (tester) async {
      final host = _Host(tracks: _fixture());
      await _mount(tester, host);
      await _openExplore(tester);

      final catalog = ExploreCatalogSource.defaultSource.build(host.tracks);
      final view = catalog.forRegion(ExploreRegion.world);

      await _scrollToFind(tester, find.byType(MediaTiles));
      final tiles = tester.widget<MediaTiles>(find.byType(MediaTiles));
      expect(tiles.items, isNotEmpty);
      final firstTileTitle = tiles.items.first.title;
      await tester.tap(
        find.descendant(of: find.byType(MediaTiles), matching: find.text(firstTileTitle)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(GenrePage), findsOneWidget);

      final genrePage = tester.widget<GenrePage>(find.byType(GenrePage));
      final category = view.categoriesById[genrePage.categoryId]!;
      expect(category.artists, isNotEmpty);
      final artist = category.artists.first;

      // Open artist from GenrePage.
      final artistFinder = find.descendant(
        of: find.byType(MediaShelf),
        matching: find.text(artist.name),
      );
      await _scrollToFind(tester, artistFinder);
      await tester.tap(artistFinder.first);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(find.text('ARTIST'), findsOneWidget);
      _expectClean(tester, 'genre artist detail');

      await _tapBack(tester);
      expect(find.byType(GenrePage), findsOneWidget);

      // Open album from GenrePage's Recent releases grid.
      await _scrollToFind(tester, find.byType(MediaGrid));
      final albumGrid = tester.widget<MediaGrid>(find.byType(MediaGrid).first);
      expect(albumGrid.items, isNotEmpty);
      final genreAlbumTitle = albumGrid.items.first.title;
      final albumFinder = find.descendant(
        of: find.byType(MediaGrid),
        matching: find.text(genreAlbumTitle),
      );
      await _scrollToFind(tester, albumFinder);
      await tester.tap(albumFinder.first);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(find.text('ALBUM'), findsOneWidget);
      _expectClean(tester, 'genre album detail');

      // Re-tapping Explore tab pops stack back to ExploreHub.
      await tester.tap(find.byIcon(Icons.explore_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(ExploreHub), findsOneWidget);
    },
  );

  testWidgets(
    'ChartsPage Top albums podium opens DestinationDetail while Top tracks plays directly',
    (tester) async {
      final host = _Host(tracks: _fixture());
      await _mount(tester, host);
      await _openExplore(tester);

      final catalog = ExploreCatalogSource.defaultSource.build(host.tracks);
      final view = catalog.forRegion(ExploreRegion.world);

      await tester.tap(find.byKey(const ValueKey('explore-open-charts')));
      await tester.pumpAndSettle();
      expect(find.byType(ChartsPage), findsOneWidget);

      // Top tracks still plays directly.
      final topTrack = view.topTracks.first.track;
      final podiumTrack = find.descendant(
        of: find.byType(MediaPodium),
        matching: find.text(topTrack.title),
      );
      await tester.tap(podiumTrack.first, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(host.played, [topTrack.id]);
      expect(find.byType(ChartsPage), findsOneWidget);

      // Switch to Top albums and tap #1 podium album -> opens DestinationDetail.
      await tester.tap(find.byKey(const ValueKey('charts-kind-albums')));
      await tester.pumpAndSettle();
      final topAlbum = view.topAlbums.first;
      final podiumAlbum = find.descendant(
        of: find.byType(MediaPodium),
        matching: find.text(topAlbum.title),
      );
      await tester.tap(podiumAlbum.first, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('destination-hero')),
          matching: find.text(topAlbum.title),
        ),
        findsOneWidget,
      );
      _expectClean(tester, 'charts podium album detail');

      // Emptying catalog while on DestinationDetail disables top bar cleanly without crashing.
      host.setTracks(const []);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(
        tester.widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play'))).onPressed,
        isNull,
      );
      _expectClean(tester, 'charts album detail after catalog emptied');
    },
  );

  testWidgets(
    'Explore destination detail renders cleanly in French Graphite at 280x640 2.0x text',
    (tester) async {
      final host = _Host(tracks: _fixture());
      await _mount(
        tester,
        host,
        size: const Size(280, 640),
        scale: 2.0,
        brightness: Brightness.dark,
        locale: const Locale('fr'),
      );
      await _openExplore(tester);

      final catalog = ExploreCatalogSource.defaultSource.build(host.tracks);
      final album = catalog.forRegion(ExploreRegion.france).albums.first;
      final albumCard = find.descendant(
        of: find.byKey(const ValueKey('explore-new-releases-shelf')),
        matching: find.text(album.title),
      );
      await _scrollToFind(tester, albumCard);
      await tester.tap(albumCard);
      await tester.pumpAndSettle();

      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(find.text('ALBUM'), findsOneWidget);
      _expectClean(tester, 'fr dark 280x640 2.0x explore album detail');
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'Explore album detail top-bar capsules are translucent over artwork, turn solid on scroll without rebuilding actions, and reset cleanly (${brightness.name})',
      (tester) async {
        final host = _Host(tracks: _fixture(count: 10, liked: {'outside'}));
        // Compact viewport ensures a 3-track Explore album scrolls well past hero collapse.
        await _mount(
          tester,
          host,
          size: const Size(412, 440),
          brightness: brightness,
          disableAnimations: false,
        );

        final colors = Theme.of(tester.element(find.byType(CompactShell))).colorScheme;
        final chrome = shellChromeColors(colors);
        final expectedOverHeroAlpha = brightness == Brightness.dark ? 0.78 : 0.70;

        List<Color> capsuleColors() => [
          for (final m in tester.widgetList<Material>(find.byKey(const ValueKey('shell-capsule'))))
            m.color!,
        ];

        // Home starts translucent over its featured banner.
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));
        expect(capsuleColors().first.a, closeTo(expectedOverHeroAlpha, 0.001));

        // Explore Hub uses solid capsules.
        await _openExplore(tester);
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        final catalog = ExploreCatalogSource.defaultSource.build(host.tracks);
        final view = catalog.forRegion(ExploreRegion.world);
        final photoAlbum = view.albums.firstWhere(
          (a) => a.artworkAsset != null && a.tracks.length >= 3,
        );

        // Open photo-backed album from ExploreHub -> translucent capsules over artwork.
        final albumCard = find.descendant(
          of: find.byKey(const ValueKey('explore-new-releases-shelf')),
          matching: find.text(photoAlbum.title),
        );
        await _scrollToFind(tester, albumCard);
        await tester.tap(albumCard);
        await tester.pumpAndSettle();

        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));
        expect(capsuleColors().first.a, closeTo(expectedOverHeroAlpha, 0.001));

        // Scroll down: verify deterministic smooth transition to solid without
        // rebuilding top-bar action widgets.
        final detailScroll = tester
            .widget<DestinationDetail>(find.byType(DestinationDetail))
            .scroll;
        expect(detailScroll.position.maxScrollExtent, greaterThanOrEqualTo(180));
        final backIcon = find.widgetWithIcon(IconButton, Icons.arrow_back_rounded);
        final backBefore = tester.widget<IconButton>(backIcon);

        var sawIntermediate = false;
        for (var offset = 25.0; offset <= detailScroll.position.maxScrollExtent; offset += 15.0) {
          detailScroll.jumpTo(offset);
          await tester.pump();
          expect(tester.widget<IconButton>(backIcon), same(backBefore));
          final current = capsuleColors();
          if (current.first.a > expectedOverHeroAlpha + 0.01 && current.first.a < 0.99) {
            sawIntermediate = true;
            expect(current.every((c) => c == current.first), isTrue);
            break;
          }
        }
        expect(sawIntermediate, isTrue);

        detailScroll.jumpTo(detailScroll.position.maxScrollExtent);
        await tester.pump();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));
        expect(tester.widget<IconButton>(backIcon), same(backBefore));

        detailScroll.jumpTo(0);
        await tester.pump();
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));

        // Switching to Library tab resets to solid; returning to Explore restores translucency.
        await tester.tap(find.byIcon(Icons.library_books_outlined));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        await tester.tap(find.byIcon(Icons.explore_outlined));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));

        // Switching to Home preserves Home's translucent banner behavior.
        await tester.tap(find.byIcon(Icons.home_outlined));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));

        // Switching to Video universe resets to solid.
        await tester.tap(find.byIcon(Icons.smart_display_rounded));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        // Returning to Music -> Explore album restores translucency, then Back resets to solid.
        await tester.tap(find.byIcon(Icons.music_note_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.explore_outlined));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));

        await _tapBack(tester);
        expect(find.byType(ExploreHub), findsOneWidget);
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        // Scroll ExploreHub back to top, then open Releases -> Artist detail -> stays solid.
        tester.widget<CustomScrollView>(find.byType(CustomScrollView).first).controller!.jumpTo(0);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('explore-open-releases')));
        await tester.pumpAndSettle();
        expect(find.byType(ReleasesPage), findsOneWidget);
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        final artist = view.followedArtists.first;
        final artistFinder = find.descendant(
          of: find.byType(MediaShelf),
          matching: find.text(artist.name),
        );
        await _scrollToFind(tester, artistFinder);
        await tester.tap(artistFinder.first);
        await tester.pumpAndSettle();
        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));
        _expectClean(tester, 'Explore CompactShell capsules ${brightness.name}');
      },
    );
  }

  testWidgets('Explore album detail snaps top-bar capsules under reduced motion', (tester) async {
    final host = _Host(tracks: _fixture(count: 10));
    await _mount(
      tester,
      host,
      size: const Size(412, 440),
      brightness: Brightness.dark,
      disableAnimations: true,
    );

    final colors = Theme.of(tester.element(find.byType(CompactShell))).colorScheme;
    final chrome = shellChromeColors(colors);
    List<Color> capsuleColors() => [
      for (final m in tester.widgetList<Material>(find.byKey(const ValueKey('shell-capsule'))))
        m.color!,
    ];

    await _openExplore(tester);
    final catalog = ExploreCatalogSource.defaultSource.build(host.tracks);
    final photoAlbum = catalog
        .forRegion(ExploreRegion.world)
        .albums
        .firstWhere((a) => a.artworkAsset != null && a.tracks.length >= 3);
    final albumCard = find.descendant(
      of: find.byKey(const ValueKey('explore-new-releases-shelf')),
      matching: find.text(photoAlbum.title),
    );
    await _scrollToFind(tester, albumCard);
    await tester.tap(albumCard);
    await tester.pumpAndSettle();

    final detailScroll = tester.widget<DestinationDetail>(find.byType(DestinationDetail)).scroll;
    expect(detailScroll.position.maxScrollExtent, greaterThanOrEqualTo(180));

    var sawOverHero = false;
    var sawSolid = false;
    for (var offset = 0.0; offset <= detailScroll.position.maxScrollExtent; offset += 20.0) {
      detailScroll.jumpTo(offset);
      await tester.pump();
      final current = capsuleColors();
      expect(current.every((c) => c == current.first), isTrue);
      final isOverHero = current.first == chrome.capsuleOverHero;
      final isSolid = current.first == chrome.capsuleSolid;
      expect(isOverHero || isSolid, isTrue, reason: 'unexpected intermediate color at $offset');
      if (isOverHero) sawOverHero = true;
      if (isSolid) sawSolid = true;
    }
    expect(sawOverHero, isTrue);
    expect(sawSolid, isTrue);
    _expectClean(tester, 'Explore reduced motion snap');
  });
}
