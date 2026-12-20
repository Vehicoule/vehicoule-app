import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/charts_page.dart';
import 'package:vehicoule/explore/explore_flow.dart';
import 'package:vehicoule/explore/explore_hub.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/explore_repository.dart';
import 'package:vehicoule/explore/genre_page.dart';
import 'package:vehicoule/explore/moods_genres_page.dart';
import 'package:vehicoule/explore/releases_page.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/media_card.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/music/media_collection.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music/weighted_card_carousel.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/shell/universe_selector.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/connected_button_group.dart';
import 'package:vehicoule/ui/text.dart';
import 'package:vehicoule/ui/top_bar.dart';

import 'player_test_support.dart';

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
  _Host({required List<Track> tracks, this.current, this.onPlayerBack})
    : tracks = List<Track>.of(tracks);

  List<Track> tracks;
  Track? current;
  bool playing = false;
  bool ready = true;
  final bool Function()? onPlayerBack;
  final played = <String>[];
  final favorited = <String>[];

  void setCurrent(Track? track, {bool playing = false}) {
    current = track;
    this.playing = playing;
    notifyListeners();
  }

  void setLiked(String id, bool liked) {
    for (final track in tracks) {
      if (track.id == id) track.liked = liked;
    }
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
  bool spacing = false,
  bool reduceMotion = true,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  List<Locale>? supportedLocales,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(brightness),
      locale: locale,
      supportedLocales: supportedLocales ?? const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          disableAnimations: reduceMotion,
          textScaler: TextScaler.linear(scale),
          lineHeightScaleFactorOverride: spacing ? 1.65 : null,
          letterSpacingOverride: spacing ? 2 : null,
          boldText: spacing,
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
              onPlayerBack: host.onPlayerBack,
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

Future<void> _tapExplore(WidgetTester tester) async {
  final selected = find.byIcon(Icons.explore_rounded);
  await tester.tap(selected.evaluate().isNotEmpty ? selected : find.byIcon(Icons.explore_outlined));
  await tester.pumpAndSettle();
}

Future<void> _tapHome(WidgetTester tester) async {
  final selected = find.byIcon(Icons.home_rounded);
  await tester.tap(selected.evaluate().isNotEmpty ? selected : find.byIcon(Icons.home_outlined));
  await tester.pumpAndSettle();
}

Future<void> _openShortcut(WidgetTester tester, String key) async {
  final target = find.byKey(ValueKey(key));
  if (target.hitTestable().evaluate().isEmpty) {
    final controller = _scrollController(tester);
    final max = controller.position.maxScrollExtent;
    for (var offset = 0.0; offset <= max + 200; offset += 200) {
      controller.jumpTo(offset.clamp(0.0, max));
      await tester.pump();
      if (target.hitTestable().evaluate().isNotEmpty) break;
    }
  }
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _tapBack(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.arrow_back_rounded));
  await tester.pumpAndSettle();
}

Future<void> _systemBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Future<void> _tapListen(WidgetTester tester, {String expectedTooltip = 'Listen'}) async {
  final playAction = find.byKey(const ValueKey('top-bar-play'));
  expect(playAction, findsOneWidget, reason: 'Play/Pause action in pinned top bar');
  expect(
    tester.widget<TopBarIconButton>(playAction).tooltip,
    expectedTooltip,
    reason: 'top-bar-play tooltip should be $expectedTooltip',
  );
  await tester.tap(playAction);
  await tester.pumpAndSettle();
}

Future<void> _selectRegion(WidgetTester tester, String toggleKey, ExploreRegion target) async {
  final toggle = find.byKey(ValueKey(toggleKey));
  expect(toggle, findsOneWidget);
  await tester.tap(toggle);
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('region-option-world')), findsOneWidget);
  expect(find.byKey(const ValueKey('region-option-fr')), findsOneWidget);
  _expectClean(tester, 'region picker sheet open ($toggleKey)');
  final option = find.byKey(ValueKey('region-option-${target.key}'));
  await tester.ensureVisible(option);
  await tester.pumpAndSettle();
  await tester.tap(option);
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('region-option-world')), findsNothing);
}

Future<void> _selectChartsRegion(WidgetTester tester, ExploreRegion target) =>
    _selectRegion(tester, 'charts-region-toggle', target);

Finder _verticalScrollView() =>
    find.byWidgetPredicate((w) => w is CustomScrollView && w.scrollDirection == Axis.vertical);

ScrollController _scrollController(WidgetTester tester) =>
    tester.widget<CustomScrollView>(_verticalScrollView()).controller!;

Future<void> _jumpTo(WidgetTester tester, double offset) async {
  final controller = _scrollController(tester);
  controller.jumpTo(offset.clamp(0.0, controller.position.maxScrollExtent));
  await tester.pump();
  await tester.pump();
}

Future<void> _scrollToBottom(WidgetTester tester) async {
  final controller = _scrollController(tester);
  controller.jumpTo(controller.position.maxScrollExtent);
  await tester.pump();
  controller.jumpTo(controller.position.maxScrollExtent);
  await tester.pump();
}

Future<void> _scrollToFind(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isNotEmpty) return;
  final controller = _scrollController(tester);
  final max = controller.position.maxScrollExtent;
  for (var offset = 0.0; offset <= max + 240; offset += 240) {
    controller.jumpTo(offset.clamp(0.0, max));
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
  }
}

Future<void> _tapReleaseChip(WidgetTester tester, String key) async {
  await _jumpTo(tester, 0);
  final rail = find.descendant(
    of: find.byKey(const ValueKey('releases-filter-rail')),
    matching: find.byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.horizontal),
  );
  final chip = find.byKey(ValueKey(key));
  final scrollable = tester.state<ScrollableState>(rail);
  final railRect = tester.getRect(rail);

  bool hittable() {
    if (chip.evaluate().isEmpty) return false;
    final rect = tester.getRect(chip);
    return rect.center.dx >= railRect.left + 8 && rect.center.dx <= railRect.right - 8;
  }

  if (!hittable()) {
    final pos = scrollable.position;
    for (var x = 0.0; x <= pos.maxScrollExtent + 80; x += 80) {
      pos.jumpTo(x.clamp(0.0, pos.maxScrollExtent));
      await tester.pump();
      if (hittable()) break;
    }
  }
  expect(chip, findsOneWidget);
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

bool _isReleaseChipSelected(WidgetTester tester, String key) {
  final rail = tester.widget<MediaChipRail>(find.byType(MediaChipRail));
  return rail.items.firstWhere((item) => item.key == ValueKey(key)).selected;
}

void _expectClean(WidgetTester tester, String context) {
  expect(tester.takeException(), isNull, reason: 'exception while checking $context');
  expect(
    tester.layers.whereType<ClipPathLayer>(),
    isEmpty,
    reason: 'unexpected ClipPathLayer while checking $context',
  );
}

void _expectBackButtonTopStart(WidgetTester tester) {
  final icon = find.byIcon(Icons.arrow_back_rounded);
  expect(icon, findsOneWidget);
  final button = find.ancestor(of: icon, matching: find.byType(IconButton));
  expect(button, findsOneWidget);
  final size = tester.getSize(button);
  expect(size.width, greaterThanOrEqualTo(48));
  expect(size.height, greaterThanOrEqualTo(48));
  final rect = tester.getRect(button);
  expect(rect.left, lessThanOrEqualTo(24));
  expect(rect.top, lessThanOrEqualTo(80));
}

List<String> _hubMoodIds(WidgetTester tester) {
  final rail = find.byType(MediaChipRail);
  if (rail.evaluate().isEmpty) return const [];
  return [
    for (final item in tester.widget<MediaChipRail>(rail).items)
      if (item.key is ValueKey<String> &&
          (item.key! as ValueKey<String>).value.startsWith('explore-category-'))
        (item.key! as ValueKey<String>).value.substring('explore-category-'.length),
  ];
}

List<String> _hubGenreIds(WidgetTester tester) {
  final hub = find.byType(ExploreHub);
  if (hub.evaluate().isEmpty) return const [];
  final grid = find.descendant(
    of: hub,
    matching: find.byType(MediaTiles, skipOffstage: false),
    skipOffstage: false,
  );
  if (grid.evaluate().isEmpty) return const [];
  return [
    for (final item in tester.widget<MediaTiles>(grid).items)
      if (item.key is ValueKey<String> &&
          (item.key! as ValueKey<String>).value.startsWith('explore-category-'))
        (item.key! as ValueKey<String>).value.substring('explore-category-'.length),
  ];
}

List<String> _groupedTileTitles(WidgetTester tester, {int index = 0}) {
  final grids = find.byType(MediaTiles);
  if (grids.evaluate().length <= index) return const [];
  return tester.widget<MediaTiles>(grids.at(index)).items.map((i) => i.title).toList();
}

WeightedCardCarousel? _findCarousel(WidgetTester tester, Key key) {
  final finder = find.byWidgetPredicate((w) => w is WeightedCardCarousel && w.carouselKey == key);
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<WeightedCardCarousel>(finder);
}

List<Track> _releaseSingles(WidgetTester tester) {
  final columns = find.byType(MediaColumns);
  if (columns.evaluate().isNotEmpty) {
    return tester.widget<MediaColumns>(columns).tracks;
  }
  final rows = find.byType(MediaRows);
  if (rows.evaluate().isNotEmpty) {
    return tester.widget<MediaRows>(rows).tracks;
  }
  return const [];
}

List<MediaCardItem> _releaseAlbums(WidgetTester tester) {
  final grid = find.byType(MediaGrid);
  if (grid.evaluate().isEmpty) return const [];
  return tester.widget<MediaGrid>(grid).items;
}

List<String> _nonEmptyMoodIds(ExploreCatalog catalog, {ExploreRegion? region}) => [
  for (final mood in catalog.forRegion(region).moods)
    if (mood.tracks.isNotEmpty) mood.id,
];

List<String> _orderedNonEmptyGenres(
  ExploreCatalog catalog,
  List<String> ranked, {
  ExploreRegion? region,
}) => [
  for (final genre in catalog.forRegion(region).orderedGenres(ranked))
    if (genre.tracks.isNotEmpty) genre.id,
];

void main() {
  for (final reduced in [true, false]) {
    testWidgets('held gestures cancel across destinations and routes (reduced: $reduced)', (
      tester,
    ) async {
      final host = _Host(tracks: _fixture());
      addTearDown(host.dispose);
      await _mount(tester, host, reduceMotion: reduced);
      Future<void> holdAcross(Finder target, Finder destination) async {
        final held = await tester.startGesture(
          tester.getCenter(target.hitTestable().first),
          pointer: 101,
        );
        await tester.pump(const Duration(milliseconds: 150));
        await tester.tap(destination, pointer: 102);
        await tester.pumpAndSettle();
        await held.up();
        await tester.pumpAndSettle();
        expect(host.played, isEmpty);
        expect(host.favorited, isEmpty);
      }

      final explore = find.byIcon(Icons.explore_outlined);
      final home = find.byIcon(Icons.home_outlined);
      final releases = find.byKey(const ValueKey('explore-open-releases'));
      final charts = find.byKey(const ValueKey('explore-open-charts'));
      final moodsGenres = find.byKey(const ValueKey('explore-open-moods-genres'));
      await holdAcross(find.byType(TrackMediaRow), explore);
      await holdAcross(charts, home);
      await _openExplore(tester);
      expect(find.byType(ExploreHub), findsOneWidget);
      await holdAcross(moodsGenres, releases);
      expect(find.byType(ReleasesPage), findsOneWidget);
      await holdAcross(find.byTooltip('Add to favorites'), home);
      await _openExplore(tester);
      await holdAcross(find.byType(TrackMediaRow), home);
      await _openExplore(tester);
      await holdAcross(find.byIcon(Icons.arrow_back_rounded), home);
      await _openExplore(tester);
      expect(find.byType(ReleasesPage), findsOneWidget);
      await _tapBack(tester);
      expect(find.byType(ExploreHub), findsOneWidget);
    });
  }

  testWidgets('keyboard activation and Tab leave the covered Explore hub', (tester) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);
    await _openExplore(tester);

    final shortcut = find.byKey(const ValueKey('explore-open-charts'));
    final icon = find.descendant(of: shortcut, matching: find.byIcon(Icons.trending_up_rounded));
    final focus = Focus.of(tester.element(icon));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(ChartsPage), findsOneWidget);
    expect(find.byType(ExploreHub, skipOffstage: false), findsOneWidget);
    void expectOutsideHub() {
      final current = FocusManager.instance.primaryFocus;
      expect(current, isNot(same(focus)));
      expect(current?.context?.findAncestorWidgetOfExactType<ExploreHub>(), isNull);
    }

    expectOutsideHub();
    final visited = <FocusNode>{};
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expectOutsideHub();
      visited.add(FocusManager.instance.primaryFocus!);
    }
    expect(visited.length, greaterThan(1));
    expect(
      visited.any((node) => node.context?.findAncestorWidgetOfExactType<ChartsPage>() != null),
      isTrue,
    );
  });

  testWidgets('scroll-to-top on ExploreHub cancels held pointers without firing tap', (
    tester,
  ) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    await _jumpTo(tester, 320);
    expect(_scrollController(tester).offset, greaterThan(0));

    final card = find
        .byWidgetPredicate((w) => w is MediaCard && w.variant == MediaCardVariant.cover)
        .hitTestable()
        .first;
    final held = await tester.startGesture(tester.getCenter(card), pointer: 201);
    await tester.pump(const Duration(milliseconds: 120));

    await tester.tap(find.byIcon(Icons.explore_rounded), pointer: 202);
    await tester.pumpAndSettle();
    await held.up();
    await tester.pumpAndSettle();

    expect(_scrollController(tester).offset, 0.0);
    expect(host.played, isEmpty);
    _expectClean(tester, 'scroll-to-top cancels held pointer');
  });

  testWidgets('category cycles reuse existing route, cap depth, and dispose controllers', (
    tester,
  ) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);
    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-genre-electro');
    final electro = _scrollController(tester);

    Future<void> tapRelated(String id) async {
      await _scrollToBottom(tester);
      final tile = find.byKey(ValueKey('genre-related-$id'));
      expect(tile, findsOneWidget);
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    // Cycle back to genre-electro via +3 hops mod 16: 0 -> 3 -> 6 -> 9 -> 12 -> 15 -> 0.
    await tapRelated('genre-pop');
    final pop = _scrollController(tester);
    await tapRelated('genre-rnb');
    final rnb = _scrollController(tester);
    await tapRelated('genre-reggae');
    await tapRelated('genre-funk');
    await tapRelated('genre-ambient');
    final ambient = _scrollController(tester);
    await tapRelated('genre-electro');

    expect(_scrollController(tester), same(electro));
    expect(() => pop.addListener(() {}), throwsFlutterError);
    expect(() => rnb.addListener(() {}), throwsFlutterError);
    expect(() => ambient.addListener(() {}), throwsFlutterError);
    expect(find.byType(GenrePage, skipOffstage: false), findsOneWidget);

    // Push past max depth (8 total = hub + 7 sub-pages) and verify oldest sub-page is evicted.
    final chain = [
      'genre-rock',
      'genre-hiphop',
      'genre-pop',
      'genre-jazz-soul',
      'genre-indie',
      'genre-rnb',
      'genre-classical',
    ];
    for (final next in chain) {
      await tapRelated(next);
    }
    expect(find.byType(GenrePage, skipOffstage: false), findsNWidgets(7));
    expect(() => electro.addListener(() {}), throwsFlutterError);

    final top = _scrollController(tester);
    await _systemBack(tester);
    expect(() => top.addListener(() {}), throwsFlutterError);
    await _tapExplore(tester);
    expect(find.byType(ExploreHub), findsOneWidget);
  });

  testWidgets('reopening the current category scrolls up and a Navigator pop restores the hub', (
    tester,
  ) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);
    expect(find.byType(ExploreFlow, skipOffstage: false), findsNothing);
    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-genre-electro');
    final page = tester.widget<GenrePage>(find.byType(GenrePage));
    await _scrollToBottom(tester);
    expect(page.scroll.offset, greaterThan(0));
    page.onOpenCategory(page.categoryId);
    await tester.pumpAndSettle();
    expect(page.scroll.offset, 0);
    Navigator.of(tester.element(find.byType(GenrePage))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.byType(UniverseSelector), findsOneWidget);
    expect(find.byType(GenrePage, skipOffstage: false), findsNothing);
  });

  testWidgets('hub return includes playback observed in the same frame', (tester) async {
    final host = _Host(tracks: _fixture(count: 24));
    addTearDown(host.dispose);
    await _mount(tester, host);
    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-genre-electro');
    final catalog = ExploreCatalogSource.defaultSource.build(host.tracks);
    final initialTop6 = _orderedNonEmptyGenres(catalog, catalog.genreIds).take(6).toSet();
    final track = host.tracks.firstWhere(
      (t) => !initialTop6.contains(catalog.primaryGenreIdForTrack(t.id)),
    );
    final targetGenreId = catalog.primaryGenreIdForTrack(track.id)!;
    host.setCurrent(track, playing: true);
    expect(tester.state<ExploreFlowState>(find.byType(ExploreFlow)).pop(), isTrue);
    await tester.pump();
    expect(
      tester.state<ExploreFlowState>(find.byType(ExploreFlow)).rankedGenres.first,
      targetGenreId,
    );
    expect(_hubGenreIds(tester).first, targetGenreId);
  });

  testWidgets('Top tracks ranks 4 through 10 fit at 200% with spacing', (tester) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host, size: const Size(280, 640), scale: 2, spacing: true);
    await _openExplore(tester);
    await _openShortcut(tester, 'explore-open-charts');
    for (var rank = 4; rank <= 10; rank++) {
      final row = find.byWidgetPredicate((w) => w is TrackMediaRow && w.rank == rank);
      await _scrollToFind(tester, row);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(find.descendant(of: row, matching: find.text('$rank')), findsOneWidget);
      _expectClean(tester, 'rank $rank');
    }
  });

  testWidgets('Shuffle disables only while the sole track plays', (tester) async {
    final track = _fixture(count: 1).single;
    final host = _Host(tracks: [track])..setCurrent(track, playing: true);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final genreId = ExploreCatalogSource.defaultSource
        .build([track])
        .primaryGenreIdForTrack(track.id)!;
    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-$genreId');
    final button = find.ancestor(
      of: find.byIcon(Icons.shuffle_rounded),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(button).onPressed, isNull);
    host.setCurrent(track);
    await tester.pump();
    expect(tester.widget<IconButton>(button).onPressed, isNotNull);
    await tester.tap(button);
    expect(host.played, [track.id]);
  });

  testWidgets(
    'hub renders ConnectedButtonGroup, Discover carousel, monochrome moods, releases, trending and artwork genres',
    (tester) async {
      final tracks = _fixture();
      final host = _Host(tracks: tracks);
      addTearDown(host.dispose);
      await _mount(tester, host);
      final catalog = ExploreCatalogSource.defaultSource.build(tracks);

      await _openExplore(tester);

      expect(find.byType(ExploreHub), findsOneWidget);
      expect(find.byType(ConnectedButtonGroup), findsOneWidget);
      for (final key in ['explore-open-releases', 'explore-open-charts']) {
        final seg = find.byKey(ValueKey(key));
        expect(seg, findsOneWidget);
        expect(find.ancestor(of: seg, matching: find.byType(ConnectedButtonGroup)), findsOneWidget);
      }
      expect(find.text('New releases'), findsOneWidget);
      expect(find.text('Charts'), findsOneWidget);

      // Discover weighted carousel leads the hub
      expect(find.text('Discover'), findsOneWidget);
      final discover = _findCarousel(tester, const ValueKey('explore-discover-carousel'));
      expect(discover, isNotNull);
      final view = catalog.forRegion(null);
      expect(discover!.flexWeights, isNull);
      expect(discover.items, hasLength(view.discover.length));
      expect(discover.items.map((item) => item.title), view.discover.map((c) => c.title));

      // Moods & moments rail with quiet -> action
      expect(find.text('Moods & moments'), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-open-moods-genres')), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-mood-rail')), findsOneWidget);
      expect(_hubMoodIds(tester), _nonEmptyMoodIds(catalog));
      final moodRail = tester.widget<MediaChipRail>(find.byType(MediaChipRail));
      expect(moodRail.items.every((item) => item.icon != null), isTrue);

      // New albums & singles shelf
      await _jumpTo(tester, 240);
      expect(find.text('New albums & singles'), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-see-all-releases')), findsOneWidget);
      final newShelf = tester.widget<MediaShelf>(find.byType(MediaShelf).first);
      expect(view.albums, isNotEmpty);
      expect(newShelf.items.map((i) => i.title), view.albums.map((a) => a.title));
      final firstAlbumTitle = view.albums.first.title;
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('explore-new-releases-shelf')),
          matching: find.text(firstAlbumTitle),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(host.played, isEmpty);
      await _tapListen(tester);
      expect(host.played, [view.albums.first.leadTrack!.id]);
      await _tapBack(tester);
      expect(find.byType(ExploreHub), findsOneWidget);

      // Trending carousel
      await _scrollToFind(tester, find.byKey(const ValueKey('explore-trending-carousel')));
      expect(find.text('Trending'), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-see-all-charts')), findsOneWidget);
      final trending = tester.widget<MediaColumns>(find.byType(MediaColumns));
      expect(trending.tracks.map((t) => t.id), view.topTracks.take(9).map((e) => e.track.id));

      // Genres grouped artwork tile grid
      await _scrollToBottom(tester);
      expect(find.text('Genres'), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-see-all-moods-genres')), findsOneWidget);
      expect(find.byType(MediaTiles), findsOneWidget);
      expect(_hubGenreIds(tester), _orderedNonEmptyGenres(catalog, catalog.genreIds).take(6));
      _expectClean(tester, 'explore hub');

      // Verify heading -> actions navigate to their destinations.
      await _jumpTo(tester, 0);
      await _openShortcut(tester, 'explore-open-moods-genres');
      expect(find.byType(MoodsGenresPage), findsOneWidget);
      await _tapBack(tester);

      await _openShortcut(tester, 'explore-see-all-releases');
      expect(find.byType(ReleasesPage), findsOneWidget);
      await _tapBack(tester);

      await _openShortcut(tester, 'explore-see-all-charts');
      expect(find.byType(ChartsPage), findsOneWidget);
      await _tapBack(tester);

      await _openShortcut(tester, 'explore-see-all-moods-genres');
      expect(find.byType(MoodsGenresPage), findsOneWidget);
      await _tapBack(tester);
      expect(find.byType(ExploreHub), findsOneWidget);
      _expectClean(tester, 'explore hub see-all routes');
    },
  );

  testWidgets('MoodsGenresPage displays MediaIconGrid & MediaTiles and cascades back cleanly', (
    tester,
  ) async {
    final tracks = _fixture();
    final host = _Host(tracks: tracks);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);

    await _openExplore(tester);
    await _openShortcut(tester, 'explore-open-moods-genres');
    expect(find.byType(MoodsGenresPage), findsOneWidget);
    expect(find.byType(UniverseSelector), findsNothing);
    _expectBackButtonTopStart(tester);
    expect(
      find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text('Moods & genres')),
      findsOneWidget,
    );
    expect(find.text('Moods & moments'), findsOneWidget);
    expect(find.byKey(const ValueKey('moods-genres-mood-focus')), findsOneWidget);
    expect(
      tester.widget<MediaIconGrid>(find.byType(MediaIconGrid)).items,
      hasLength(_nonEmptyMoodIds(catalog).length),
    );
    await _scrollToFind(tester, find.text('Genres'));
    expect(find.text('Genres'), findsOneWidget);
    expect(
      tester.widget<MediaTiles>(find.byType(MediaTiles)).items,
      hasLength(_orderedNonEmptyGenres(catalog, catalog.genreIds).length),
    );
    _expectClean(tester, 'moods & genres page');

    // Open a mood category, then navigate to a related mood, then cascade Back.
    await _jumpTo(tester, 0);
    await tester.tap(find.byKey(const ValueKey('moods-genres-mood-focus')));
    await tester.pumpAndSettle();
    expect(find.byType(GenrePage), findsOneWidget);
    expect(tester.widget<GenrePage>(find.byType(GenrePage)).categoryId, 'mood-focus');
    expect(
      find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text('Focus')),
      findsOneWidget,
    );
    _expectClean(tester, 'mood focus page');

    await _scrollToBottom(tester);
    await tester.tap(find.byKey(const ValueKey('genre-related-mood-chill')));
    await tester.pumpAndSettle();
    expect(find.byType(GenrePage), findsOneWidget);
    expect(tester.widget<GenrePage>(find.byType(GenrePage)).categoryId, 'mood-chill');
    expect(
      find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text('Chill')),
      findsOneWidget,
    );
    _expectClean(tester, 'mood chill page');

    await _systemBack(tester);
    expect(tester.widget<GenrePage>(find.byType(GenrePage)).categoryId, 'mood-focus');
    expect(_scrollController(tester).offset, greaterThan(0));

    await _systemBack(tester);
    expect(find.byType(MoodsGenresPage), findsOneWidget);
    expect(find.byType(UniverseSelector), findsNothing);

    await _systemBack(tester);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.byType(UniverseSelector), findsOneWidget);

    await _systemBack(tester);
    expect(find.byType(ExploreHub), findsNothing);
    expect(find.text('For you'), findsOneWidget);
    _expectClean(tester, 'moods-genres back cascade');
  });

  testWidgets(
    'GenrePage eliminates duplicate albums, renders tonal artists & artwork related genres, and cascades back',
    (tester) async {
      final tracks = _fixture(count: 60);
      final host = _Host(tracks: tracks);
      addTearDown(host.dispose);
      await _mount(tester, host);
      final catalog = ExploreCatalogSource.defaultSource.build(tracks);

      await _openExplore(tester);
      await _openShortcut(tester, 'explore-category-genre-electro');

      expect(find.byType(GenrePage), findsOneWidget);
      expect(find.byType(UniverseSelector), findsNothing);
      _expectBackButtonTopStart(tester);
      final view = catalog.forRegion(null);
      final electro = view.categoriesById['genre-electro']!;
      expect(electro.tracks.length, greaterThanOrEqualTo(6));
      expect(
        find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text('Electronic')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(SubpageHeaderBar),
          matching: find.text('${electro.tracks.length} tracks'),
        ),
        findsOneWidget,
      );
      final featured = _findCarousel(
        tester,
        ValueKey(('genre-featured', 'genre-electro', view.region)),
      );
      expect(featured, isNotNull);
      expect(featured!.flexWeights, isNull);
      expect(featured.items.map((item) => item.title), electro.highlights.map((c) => c.title));
      expect(find.byType(MediaRows), findsNothing);
      expect(
        tester.widget<MediaColumns>(find.byType(MediaColumns)).tracks.map((t) => t.id),
        electro.tracks.map((t) => t.id),
      );

      // No duplicate albums section ("Essential albums" deleted; only "Recent releases" grid).
      for (final heading in ['Essentials', 'Artists', 'Recent releases', 'Related genres']) {
        await _scrollToFind(tester, find.text(heading));
        expect(find.text(heading), findsOneWidget, reason: heading);
        if (heading == 'Artists') {
          await _scrollToFind(
            tester,
            find.byWidgetPredicate((w) => w is MediaCard && w.variant == MediaCardVariant.artist),
          );
          expect(
            find.byWidgetPredicate((w) => w is MediaCard && w.variant == MediaCardVariant.artist),
            findsWidgets,
          );
        }
        if (heading == 'Recent releases') {
          await _scrollToFind(tester, find.byType(MediaGrid));
          expect(
            _releaseAlbums(tester).map((item) => item.title),
            electro.albums.map((a) => a.title),
          );
        }
      }
      expect(find.text('Essential albums'), findsNothing);
      await _scrollToBottom(tester);
      expect(find.byType(MediaTiles), findsOneWidget);
      _expectClean(tester, 'genre page');

      final related = find.byKey(const ValueKey('genre-related-genre-rock'));
      expect(related, findsOneWidget);
      await tester.tap(related);
      await tester.pumpAndSettle();

      expect(find.byType(GenrePage), findsOneWidget);
      expect(tester.widget<GenrePage>(find.byType(GenrePage)).categoryId, 'genre-rock');
      expect(
        find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text('Rock')),
        findsOneWidget,
      );
      expect(find.byType(UniverseSelector), findsNothing);
      _expectClean(tester, 'second genre page');

      await _systemBack(tester);
      expect(find.byType(GenrePage), findsOneWidget);
      expect(tester.widget<GenrePage>(find.byType(GenrePage)).categoryId, 'genre-electro');
      expect(find.byType(UniverseSelector), findsNothing);
      expect(_scrollController(tester).offset, greaterThan(0));

      await _systemBack(tester);
      expect(find.byType(GenrePage), findsNothing);
      expect(find.byType(ExploreHub), findsOneWidget);
      expect(find.byType(UniverseSelector), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-category-genre-electro')), findsOneWidget);
      await _jumpTo(tester, 0);
      expect(find.byKey(const ValueKey('explore-open-releases')), findsOneWidget);

      await _systemBack(tester);
      expect(find.byType(ExploreHub), findsNothing);
      expect(find.text('For you'), findsOneWidget);
      expect(find.byType(UniverseSelector), findsOneWidget);
      _expectClean(tester, 'back cascade');
    },
  );

  testWidgets('GenrePage uses MediaRows when < 6 tracks (no orphan column)', (tester) async {
    final host = _Host(tracks: _fixture(count: 4));
    addTearDown(host.dispose);
    await _mount(tester, host);

    final catalog = ExploreCatalogSource.defaultSource.build(_fixture(count: 4));
    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-genre-electro');
    expect(find.byType(GenrePage), findsOneWidget);
    expect(find.byType(MediaColumns), findsNothing);
    expect(find.byType(MediaRows), findsOneWidget);
    final electro = catalog.forRegion(null).categoriesById['genre-electro']!;
    expect(electro.tracks, isNotEmpty);
    expect(
      tester.widget<MediaRows>(find.byType(MediaRows)).tracks.map((t) => t.id),
      electro.tracks.map((t) => t.id),
    );
    _expectClean(tester, 'genre page < 6 tracks');
  });

  testWidgets('onPlayerBack takes precedence over explore sub-page and hub pops', (tester) async {
    var playerBack = true;
    var calls = 0;
    final host = _Host(
      tracks: _fixture(),
      onPlayerBack: () {
        calls++;
        return playerBack;
      },
    );
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-genre-electro');
    expect(find.byType(GenrePage), findsOneWidget);

    await _systemBack(tester);
    expect(calls, 1);
    expect(find.byType(GenrePage), findsOneWidget);
    expect(find.byType(UniverseSelector), findsNothing);

    playerBack = false;
    await _systemBack(tester);
    expect(calls, 2);
    expect(find.byType(GenrePage), findsNothing);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.byType(UniverseSelector), findsOneWidget);

    playerBack = true;
    await _systemBack(tester);
    expect(calls, 3);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.text('For you'), findsNothing);

    playerBack = false;
    await _systemBack(tester);
    expect(calls, 4);
    expect(find.byType(ExploreHub), findsNothing);
    expect(find.text('For you'), findsOneWidget);
    _expectClean(tester, 'onPlayerBack precedence');
  });

  testWidgets('re-tapping the Explore destination pops a deep sub-page stack to the hub', (
    tester,
  ) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    await _openShortcut(tester, 'explore-open-moods-genres');
    await tester.tap(find.byKey(const ValueKey('moods-genres-mood-focus')));
    await tester.pumpAndSettle();
    await _scrollToBottom(tester);
    await tester.tap(find.byKey(const ValueKey('genre-related-mood-chill')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text('Chill')),
      findsOneWidget,
    );

    await _tapExplore(tester);

    expect(find.byType(GenrePage), findsNothing);
    expect(find.byType(MoodsGenresPage), findsNothing);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.byType(UniverseSelector), findsOneWidget);
    expect(find.byKey(const ValueKey('explore-open-releases')), findsOneWidget);
    _expectClean(tester, 're-tap pops to hub');
  });

  for (final reduceMotion in [true, false]) {
    testWidgets(
      're-tapping the Explore destination at the hub scrolls back to the top (reduceMotion=$reduceMotion)',
      (tester) async {
        final host = _Host(tracks: _fixture());
        addTearDown(host.dispose);
        await _mount(tester, host, reduceMotion: reduceMotion);

        await _openExplore(tester);
        final controller = _scrollController(tester);
        expect(controller.position.maxScrollExtent, greaterThan(40));
        await _jumpTo(tester, 120);
        expect(controller.offset, 120);

        await _tapExplore(tester);

        expect(controller.offset, 0.0);
        expect(find.byType(ExploreHub), findsOneWidget);
        expect(find.byKey(const ValueKey('explore-open-releases')), findsOneWidget);
        _expectClean(tester, 'scroll to top reduceMotion=$reduceMotion');
      },
    );
  }

  testWidgets('hub restores its scroll offset after returning from a pushed sub-page', (
    tester,
  ) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    final controller = _scrollController(tester);
    await _scrollToBottom(tester);
    final saved = controller.offset;
    expect(saved, greaterThan(100));

    await tester.tap(find.byKey(const ValueKey('explore-see-all-moods-genres')));
    await tester.pumpAndSettle();
    expect(find.byType(MoodsGenresPage), findsOneWidget);

    await _tapBack(tester);

    expect(find.byType(ExploreHub), findsOneWidget);
    expect(_scrollController(tester).offset, closeTo(saved, 0.01));
    expect(find.byKey(const ValueKey('explore-see-all-moods-genres')), findsOneWidget);
    _expectClean(tester, 'hub scroll restore');
  });

  testWidgets(
    'ReleasesPage uses borderless MediaChipRail, resets carousels on filter change, and plays or favorites tracks',
    (tester) async {
      final tracks = _fixture(count: 24, liked: {'outside'});
      final host = _Host(tracks: tracks);
      addTearDown(host.dispose);
      await _mount(tester, host);
      final catalog = ExploreCatalogSource.defaultSource.build(tracks);
      final region = catalog.forRegion(null).region;

      await _openExplore(tester);
      await _openShortcut(tester, 'explore-open-releases');
      expect(find.byType(ReleasesPage), findsOneWidget);
      expect(find.byType(UniverseSelector), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byKey(const ValueKey('releases-filter-rail')), findsOneWidget);

      Future<void> expectFilter(ReleaseFilter filter) async {
        await _jumpTo(tester, 0);
        final singles = catalog.forRegion(null).filteredSingles(filter);
        final albums = catalog.forRegion(null).filteredAlbums(filter);
        final carousel = _findCarousel(tester, ValueKey(('releases-featured', filter)));
        if (carousel != null) {
          expect(carousel.flexWeights, isNull);
        }
        expect(_releaseSingles(tester).map((t) => t.id), singles.map((t) => t.id));
        if (albums.isNotEmpty) {
          await _scrollToFind(tester, find.byType(MediaGrid));
        }
        expect(_releaseAlbums(tester).map((item) => item.title), albums.map((a) => a.title));
        await _jumpTo(tester, 0);
      }

      const all = ReleaseFilter.all();
      expect(_isReleaseChipSelected(tester, 'releases-filter-all'), isTrue);
      expect(_isReleaseChipSelected(tester, 'releases-filter-subscriptions'), isFalse);
      await expectFilter(all);
      final allSingles = catalog.forRegion(null).filteredSingles(all);
      expect(allSingles, isNotEmpty);
      await _tapListen(tester);
      expect(host.played, [allSingles.first.id]);

      // Scroll the dataset-keyed singles carousel horizontally before switching filters.
      final singlesList = find.byKey(ValueKey(('releases-singles', region, all)));
      expect(singlesList, findsOneWidget);
      final singlesScroll = tester.state<ScrollableState>(
        find.descendant(of: singlesList, matching: find.byType(Scrollable)),
      );
      singlesScroll.position.jumpTo(120);
      await tester.pump();
      expect(singlesScroll.position.pixels, 120);
      _expectClean(tester, 'releases all');

      await tester.tap(find.byKey(const ValueKey('releases-filter-subscriptions')));
      await tester.pumpAndSettle();
      const subs = ReleaseFilter.subscriptions();
      expect(_isReleaseChipSelected(tester, 'releases-filter-subscriptions'), isTrue);
      expect(_isReleaseChipSelected(tester, 'releases-filter-all'), isFalse);
      await expectFilter(subs);
      final subsSingles = catalog.forRegion(null).filteredSingles(subs);
      expect(subsSingles, isNotEmpty);
      expect(subsSingles.length, lessThan(allSingles.length));
      await _tapListen(tester);
      expect(host.played.last, subsSingles.first.id);
      _expectClean(tester, 'releases subscriptions');

      final topGenres = catalog.genreIds.take(6).toSet();
      final categoryId = allSingles
          .map((t) => catalog.primaryGenreIdForTrack(t.id)!)
          .firstWhere(topGenres.contains);
      await _tapReleaseChip(tester, 'releases-filter-$categoryId');
      final categoryFilter = ReleaseFilter.category(categoryId);
      expect(_isReleaseChipSelected(tester, 'releases-filter-$categoryId'), isTrue);
      await expectFilter(categoryFilter);
      final categorySingles = catalog.forRegion(null).filteredSingles(categoryFilter);
      expect(categorySingles, isNotEmpty);
      await _tapListen(tester);
      expect(host.played.last, categorySingles.first.id);
      _expectClean(tester, 'releases category');

      await _tapReleaseChip(tester, 'releases-filter-all');
      expect(_isReleaseChipSelected(tester, 'releases-filter-all'), isTrue);
      await expectFilter(all);
      final resetSinglesScroll = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(ValueKey(('releases-singles', region, all))),
          matching: find.byType(Scrollable),
        ),
      );
      expect(resetSinglesScroll.position.pixels, 0.0);

      final lead = allSingles.first;
      final rowTitle = find.descendant(
        of: find.byType(TrackMediaRow),
        matching: find.text(lead.title),
      );
      expect(rowTitle, findsOneWidget);
      await tester.tap(rowTitle);
      await tester.pumpAndSettle();
      expect(host.played.last, lead.id);

      final row = find.ancestor(of: rowTitle, matching: find.byType(TrackMediaRow));
      final tooltip = lead.liked ? 'Remove from favorites' : 'Add to favorites';
      final heart = find.descendant(of: row, matching: find.byTooltip(tooltip));
      expect(heart, findsOneWidget);
      await tester.tap(heart);
      await tester.pumpAndSettle();
      expect(host.favorited, [lead.id]);

      await _scrollToFind(tester, find.text('Followed artists'));
      expect(
        find.byWidgetPredicate((w) => w is MediaCard && w.variant == MediaCardVariant.artist),
        findsWidgets,
      );
      _expectClean(tester, 'releases playback');
    },
  );

  testWidgets('ReleasesPage keeps active filter chip visible when rankedGenres rotates', (
    tester,
  ) async {
    final tracks = _fixture(count: 16);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);
    final initialRanked = catalog.genreIds.toList();
    final activeGenre = initialRanked[5]; // 6th genre, inside initial top 6.
    final rotatedRanked = [...initialRanked.skip(6), ...initialRanked.take(6)];
    expect(rotatedRanked.take(6), isNot(contains(activeGenre)));

    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final rankedNotifier = ValueNotifier<List<String>>(initialRanked);
    addTearDown(rankedNotifier.dispose);
    final filterNotifier = ValueNotifier<ReleaseFilter>(const ReleaseFilter.all());
    addTearDown(filterNotifier.dispose);

    await tester.binding.setSurfaceSize(const Size(412, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await loadPlayerFonts(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: const [Locale('fr'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: DefaultAssetBundle(
          bundle: ArtworkBundle(),
          child: Scaffold(
            body: AnimatedBuilder(
              animation: Listenable.merge([rankedNotifier, filterNotifier]),
              builder: (_, _) => ReleasesPage.actions(
                scroll: scroll,
                header: 115,
                catalog: catalog,
                rankedGenres: rankedNotifier.value,
                actions: TrackActions(
                  current: null,
                  playing: false,
                  play: (_) => () {},
                  favorite: (_) => () {},
                ),
                filter: filterNotifier.value,
                onFilterChanged: (next) => filterNotifier.value = next,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _tapReleaseChip(tester, 'releases-filter-$activeGenre');
    expect(_isReleaseChipSelected(tester, 'releases-filter-$activeGenre'), isTrue);

    rankedNotifier.value = rotatedRanked;
    await tester.pumpAndSettle();

    final rail = tester.widget<MediaChipRail>(find.byType(MediaChipRail));
    expect(
      rail.items.any(
        (item) => item.key == ValueKey('releases-filter-$activeGenre') && item.selected,
      ),
      isTrue,
    );
    _expectClean(tester, 'releases active chip preserved');
  });

  testWidgets(
    'ChartsPage uses ConnectedButtonGroup, MediaPodium (#1-#3 visible at once), and MediaTiles',
    (tester) async {
      final tracks = _fixture(count: 25);
      final host = _Host(tracks: tracks);
      addTearDown(host.dispose);
      await _mount(tester, host);
      final catalog = ExploreCatalogSource.defaultSource.build(tracks);

      await _openExplore(tester);
      await _openShortcut(tester, 'explore-open-charts');
      expect(find.byType(ChartsPage), findsOneWidget);
      expect(find.byType(UniverseSelector), findsNothing);
      expect(find.byType(SegmentedButton<ChartKind>), findsNothing);
      expect(find.byType(ConnectedButtonGroup), findsOneWidget);

      final worldTracks = catalog.forRegion(ExploreRegion.world).topTracks;
      final franceTracks = catalog.forRegion(ExploreRegion.france).topTracks;
      expect(worldTracks.first.track.id, isNot(franceTracks.first.track.id));

      MediaPodium podium(ExploreRegion region, ChartKind kind) {
        final finder = find.byKey(ValueKey(('charts-podium', region, kind)));
        expect(finder, findsOneWidget);
        return tester.widget<MediaPodium>(finder);
      }

      // Region chip lives in SubpageHeaderBar with M3E surface styling and opens a picker sheet.
      final toggle = find.byKey(const ValueKey('charts-region-toggle'));
      expect(find.ancestor(of: toggle, matching: find.byType(SubpageHeaderBar)), findsOneWidget);
      expect(
        find.ancestor(of: toggle, matching: find.byKey(const ValueKey('shell-capsule'))),
        findsNothing,
      );
      // English without a country code defaults to the global region.
      expect(find.descendant(of: toggle, matching: find.text('World')), findsOneWidget);
      expect(
        find.descendant(of: toggle, matching: find.byIcon(Icons.keyboard_arrow_down_rounded)),
        findsOneWidget,
      );
      expect(find.text('Trending worldwide'), findsOneWidget);

      final worldPodium = podium(ExploreRegion.world, ChartKind.tracks);
      expect(worldPodium.items.map((item) => item.title), [
        for (final entry in worldTracks.take(3)) entry.track.title,
      ]);
      // #1, #2, #3 are all simultaneously visible without horizontal scrolling.
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('#3'), findsOneWidget);
      for (final entry in worldTracks.take(3)) {
        expect(
          find.descendant(of: find.byType(MediaPodium), matching: find.text(entry.track.title)),
          findsOneWidget,
        );
      }

      final fourth = tester.widget<TrackMediaRow>(
        find.byWidgetPredicate((w) => w is TrackMediaRow && w.rank == 4),
      );
      expect(fourth.track.id, worldTracks[3].track.id);
      expect(fourth.rankDelta, worldTracks[3].delta);
      expect(find.byType(MediaRows), findsNothing);
      expect(find.byType(MediaGrid), findsNothing);
      _expectClean(tester, 'charts world tracks');

      await _tapListen(tester);
      expect(host.played, [worldTracks.first.track.id]);

      await tester.tap(find.byKey(const ValueKey('charts-kind-albums')));
      await tester.pumpAndSettle();
      expect(find.byType(TrackMediaRow), findsNothing);
      final worldAlbums = catalog.forRegion(ExploreRegion.world).topAlbums;
      expect(worldAlbums.length, greaterThan(3));
      expect(podium(ExploreRegion.world, ChartKind.albums).items.map((item) => item.title), [
        for (final album in worldAlbums.take(3)) album.title,
      ]);
      final grid = tester.widget<MediaGrid>(find.byType(MediaGrid));
      expect(grid.items.map((item) => item.badge), [
        for (var rank = 4; rank <= worldAlbums.length; rank++) '#$rank',
      ]);
      expect(grid.items.map((item) => item.title), [
        for (final album in worldAlbums.skip(3)) album.title,
      ]);
      final tailTitle = worldAlbums[3].title;
      final tailTile = find.descendant(of: find.byType(MediaGrid), matching: find.text(tailTitle));
      await _jumpTo(tester, 360);
      expect(tailTile, findsOneWidget);
      await tester.tap(tailTile);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      await _tapListen(tester);
      expect(host.played.last, worldAlbums[3].leadTrack!.id);
      await _tapBack(tester);
      expect(find.byType(ChartsPage), findsOneWidget);
      _expectClean(tester, 'charts albums world');

      await _jumpTo(tester, 0);
      await tester.tap(find.byKey(const ValueKey('charts-kind-tracks')));
      await tester.pumpAndSettle();
      expect(find.byType(MediaGrid), findsNothing);
      expect(find.byType(TrackMediaRow), findsWidgets);
      await _selectChartsRegion(tester, ExploreRegion.france);
      expect(find.descendant(of: toggle, matching: find.text('France')), findsOneWidget);
      expect(find.text('Trending in France'), findsOneWidget);
      expect(podium(ExploreRegion.france, ChartKind.tracks).items.map((item) => item.title), [
        for (final entry in franceTracks.take(3)) entry.track.title,
      ]);
      final franceFourth = tester.widget<TrackMediaRow>(
        find.byWidgetPredicate((w) => w is TrackMediaRow && w.rank == 4),
      );
      expect(franceFourth.track.id, franceTracks[3].track.id);
      expect(franceFourth.rankDelta, franceTracks[3].delta);
      await _tapListen(tester);
      expect(host.played.last, franceTracks.first.track.id);
      _expectClean(tester, 'charts round-trip france tracks');

      await tester.tap(find.byKey(const ValueKey('charts-kind-albums')));
      await tester.pumpAndSettle();
      final franceAlbums = catalog.forRegion(ExploreRegion.france).topAlbums;
      await _scrollToBottom(tester);
      expect(find.text('#${franceAlbums.length}'), findsOneWidget);
      final genreTitles = _groupedTileTitles(tester);
      expect(genreTitles, hasLength(6));
      final jumpTitle = genreTitles[1];
      final jumpTile = find.descendant(of: find.byType(MediaTiles), matching: find.text(jumpTitle));
      expect(jumpTile, findsOneWidget);
      await tester.tap(jumpTile);
      await tester.pumpAndSettle();
      expect(find.byType(GenrePage), findsOneWidget);
      expect(
        find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text(jumpTitle)),
        findsOneWidget,
      );
      expect(find.byType(UniverseSelector), findsNothing);
      _expectClean(tester, 'charts genre jump');
    },
  );

  testWidgets('GenrePage primary Listen plays the lead and Shuffle avoids the current track', (
    tester,
  ) async {
    final tracks = _fixture();
    final host = _Host(tracks: tracks);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);
    final category = catalog.forRegion(null).categoriesById['genre-electro']!;
    final lead = category.tracks.first;
    final members = category.tracks;
    expect(members.length, greaterThan(1));

    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-genre-electro');

    final shuffleAction = find.byKey(const ValueKey('top-bar-shuffle'));
    expect(shuffleAction, findsOneWidget);
    final shuffleButton = find.descendant(of: shuffleAction, matching: find.byType(IconButton));
    expect(tester.widget<IconButton>(shuffleButton).onPressed, isNotNull);

    await _tapListen(tester);
    expect(host.played, [lead.id]);

    host.setCurrent(lead, playing: true);
    await tester.pump();
    await tester.pump();
    await _tapListen(tester, expectedTooltip: 'Pause');
    expect(host.played, [lead.id, lead.id]);

    host.setCurrent(null, playing: false);
    await tester.pump();
    await tester.pump();
    await tester.tap(shuffleAction);
    await tester.pumpAndSettle();
    expect(host.played, hasLength(3));
    expect(members.map((t) => t.id), contains(host.played.last));

    final current = members[1];
    host.setCurrent(current, playing: true);
    await tester.pump();
    await tester.pump();
    await tester.tap(shuffleAction);
    await tester.pumpAndSettle();
    expect(host.played.last, isNot(current.id));
    expect(members.map((t) => t.id), contains(host.played.last));
    host.setCurrent(current);
    await tester.pumpAndSettle();
    _expectClean(tester, 'genre actions');
  });

  testWidgets('ExploreHub freezes genre order while active and commits on a calm return', (
    tester,
  ) async {
    final tracks = _fixture(count: 24);
    final host = _Host(tracks: tracks);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);
    final initialTop6 = _orderedNonEmptyGenres(catalog, catalog.genreIds).take(6).toList();
    final target = catalog.genreIds
        .skip(6)
        .firstWhere(
          (id) => tracks.where((t) => catalog.primaryGenreIdForTrack(t.id) == id).length >= 2,
        );
    final targetTracks = tracks
        .where((t) => catalog.primaryGenreIdForTrack(t.id) == target)
        .toList();
    expect(initialTop6, isNot(contains(target)));

    await _openExplore(tester);
    var state = tester.state<ExploreFlowState>(find.byType(ExploreFlow));
    expect(_hubGenreIds(tester), initialTop6);
    expect(state.rankedGenres, catalog.genreIds);

    host.setCurrent(targetTracks[0], playing: true);
    await tester.pump();
    await tester.pump();
    expect(_hubGenreIds(tester), initialTop6);
    expect(state.rankedGenres, catalog.genreIds);

    host.setCurrent(targetTracks[1], playing: true);
    await tester.pump();
    await tester.pump();
    expect(_hubGenreIds(tester), initialTop6);
    expect(state.rankedGenres, catalog.genreIds);

    host.setLiked(targetTracks[0].id, true);
    await tester.pump();
    await tester.pump();
    expect(_hubGenreIds(tester), initialTop6);
    expect(state.rankedGenres, catalog.genreIds);

    await _tapHome(tester);
    expect(find.text('For you'), findsOneWidget);
    await _tapExplore(tester);

    state = tester.state<ExploreFlowState>(find.byType(ExploreFlow));
    expect(state.rankedGenres.first, target);
    final promoted = _hubGenreIds(tester);
    expect(promoted, _orderedNonEmptyGenres(catalog, state.rankedGenres).take(6));
    expect(promoted.first, target);
    _expectClean(tester, 'ranker calm commit');
  });

  testWidgets('favorite toggle updates ranker without rebuilding catalog', (tester) async {
    final tracks = _fixture(count: 24);
    final host = _Host(tracks: tracks);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);
    final initialTop6 = _orderedNonEmptyGenres(catalog, catalog.genreIds).take(6).toList();
    final target = catalog.genreIds
        .skip(6)
        .firstWhere(
          (id) => tracks.where((t) => catalog.primaryGenreIdForTrack(t.id) == id).length >= 2,
        );
    final targetTrack = tracks.firstWhere((t) => catalog.primaryGenreIdForTrack(t.id) == target);
    expect(initialTop6, isNot(contains(target)));

    await _openExplore(tester);
    final hubBefore = tester.widget<ExploreHub>(find.byType(ExploreHub));
    expect(_hubGenreIds(tester), initialTop6);

    // Toggle favorite only (CachedExploreRepository cache hit -> same ExploreCatalog instance).
    host.setLiked(targetTrack.id, true);
    await tester.pump();
    await tester.pump();
    final hubWhileActive = tester.widget<ExploreHub>(find.byType(ExploreHub));
    expect(hubWhileActive.catalog, same(hubBefore.catalog));
    expect(_hubGenreIds(tester), initialTop6);

    await _tapHome(tester);
    await _tapExplore(tester);

    final hubAfter = tester.widget<ExploreHub>(find.byType(ExploreHub));
    expect(hubAfter.catalog, same(hubBefore.catalog));
    expect(tester.state<ExploreFlowState>(find.byType(ExploreFlow)).rankedGenres.first, target);
    expect(_hubGenreIds(tester).first, target);
    _expectClean(tester, 'favorite sync on cache hit');
  });

  testWidgets('cold-start empty tracks does not freeze initial library ranking on load', (
    tester,
  ) async {
    final full = _fixture(count: 24);
    final catalog = ExploreCatalogSource.defaultSource.build(full);
    final target = catalog.genreIds
        .skip(6)
        .firstWhere((id) => full.any((t) => catalog.primaryGenreIdForTrack(t.id) == id));
    final likedIds = {
      for (final t in full)
        if (catalog.primaryGenreIdForTrack(t.id) == target) t.id,
    };

    final host = _Host(tracks: const []);
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    expect(find.text('Nothing to explore yet'), findsOneWidget);

    host.setTracks(_fixture(count: 24, liked: likedIds));
    await tester.pumpAndSettle();

    expect(tester.state<ExploreFlowState>(find.byType(ExploreFlow)).rankedGenres.first, target);
    expect(_hubGenreIds(tester).first, target);
    _expectClean(tester, 'cold-start empty tracks load');
  });

  testWidgets('ExploreHub commits a pending reorder when a sub-page pops back to the hub', (
    tester,
  ) async {
    final tracks = _fixture(count: 24);
    final host = _Host(tracks: tracks);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);
    final initialTop6 = _orderedNonEmptyGenres(catalog, catalog.genreIds).take(6).toList();
    final target = catalog.genreIds
        .skip(6)
        .firstWhere(
          (id) => tracks.where((t) => catalog.primaryGenreIdForTrack(t.id) == id).length >= 2,
        );
    final targetTracks = tracks
        .where((t) => catalog.primaryGenreIdForTrack(t.id) == target)
        .toList();
    expect(initialTop6, isNot(contains(target)));

    await _openExplore(tester);
    final state = tester.state<ExploreFlowState>(find.byType(ExploreFlow));
    host.setCurrent(targetTracks[0], playing: true);
    await tester.pump();
    await tester.pump();
    host.setCurrent(targetTracks[1], playing: true);
    await tester.pump();
    await tester.pump();
    expect(_hubGenreIds(tester), initialTop6);
    expect(state.rankedGenres, catalog.genreIds);

    await _openShortcut(tester, 'explore-category-genre-electro');
    expect(find.byType(GenrePage), findsOneWidget);

    await _tapBack(tester);

    expect(find.byType(ExploreHub), findsOneWidget);
    expect(state.rankedGenres.first, target);
    final promoted = _hubGenreIds(tester);
    expect(promoted, _orderedNonEmptyGenres(catalog, state.rankedGenres).take(6));
    expect(promoted.first, target);
    _expectClean(tester, 'sub-page pop commit');
  });

  testWidgets('switching to Video hides the Explore hub and returning to Music restores it', (
    tester,
  ) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    await _jumpTo(tester, 120);
    expect(_scrollController(tester).offset, 120);

    await tester.tap(find.byIcon(Icons.smart_display_rounded));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsOneWidget);
    expect(find.byType(ExploreHub), findsNothing);
    expect(find.byKey(const ValueKey('explore-open-releases')), findsNothing);
    expect(find.byType(UniverseSelector), findsOneWidget);

    await _tapExplore(tester);
    expect(find.text('No content yet'), findsOneWidget);
    expect(find.byType(ExploreHub), findsNothing);

    await tester.tap(find.byIcon(Icons.music_note_rounded));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsNothing);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.byKey(const ValueKey('explore-open-releases')), findsOneWidget);
    expect(_scrollController(tester).offset, closeTo(120, 0.01));
    _expectClean(tester, 'universe round trip');
  });

  testWidgets('tab and universe switches preserve an Explore sub-page cleanly', (tester) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-genre-electro');
    expect(find.byType(GenrePage), findsOneWidget);
    expect(find.byType(UniverseSelector), findsNothing);

    await _tapHome(tester);
    expect(find.text('For you'), findsOneWidget);
    expect(find.byType(GenrePage), findsNothing);
    expect(find.byType(UniverseSelector), findsOneWidget);

    await tester.tap(find.byIcon(Icons.smart_display_rounded));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsOneWidget);
    expect(find.byType(GenrePage), findsNothing);

    await _tapExplore(tester);
    expect(find.text('No content yet'), findsOneWidget);
    expect(find.byType(GenrePage), findsNothing);
    expect(find.byType(UniverseSelector), findsOneWidget);

    await tester.tap(find.byIcon(Icons.music_note_rounded));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsNothing);
    expect(find.byType(GenrePage), findsOneWidget);
    expect(find.byType(UniverseSelector), findsNothing);
    expect(
      find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text('Electronic')),
      findsOneWidget,
    );

    await _systemBack(tester);
    expect(find.byType(GenrePage), findsNothing);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.byType(UniverseSelector), findsOneWidget);
    _expectClean(tester, 'tab and universe with sub-page');
  });

  for (final brightness in Brightness.values) {
    for (final locale in const [Locale('fr'), Locale('en')]) {
      final fr = locale.languageCode == 'fr';
      testWidgets('Explore pages render cleanly in $brightness ${locale.languageCode}', (
        tester,
      ) async {
        final host = _Host(tracks: _fixture(liked: {'outside'}));
        addTearDown(host.dispose);
        await _mount(tester, host, brightness: brightness, locale: locale);
        expect(Theme.of(tester.element(find.byType(CompactShell))).brightness, brightness);

        await _openExplore(tester);
        expect(find.byType(ExploreHub), findsOneWidget);
        expect(find.text(fr ? 'Nouveautés' : 'New releases'), findsOneWidget);
        expect(find.text(fr ? 'Classements' : 'Charts'), findsOneWidget);
        expect(find.text(fr ? 'À découvrir' : 'Discover'), findsOneWidget);
        expect(find.text(fr ? 'Ambiances & moments' : 'Moods & moments'), findsOneWidget);
        await _scrollToFind(
          tester,
          find.text(fr ? 'Nouveaux albums et singles' : 'New albums & singles'),
        );
        expect(
          find.text(fr ? 'Nouveaux albums et singles' : 'New albums & singles'),
          findsOneWidget,
        );
        await _scrollToFind(tester, find.text(fr ? 'Tendances' : 'Trending'));
        expect(find.text(fr ? 'Tendances' : 'Trending'), findsOneWidget);
        await _scrollToBottom(tester);
        expect(find.text('Genres'), findsOneWidget);
        expect(find.text(fr ? 'Électro' : 'Electronic'), findsOneWidget);
        _expectClean(tester, 'hub $brightness ${locale.languageCode}');
        await _jumpTo(tester, 0);

        await _openShortcut(tester, 'explore-open-moods-genres');
        expect(find.byType(MoodsGenresPage), findsOneWidget);
        expect(find.text(fr ? 'Ambiances & moments' : 'Moods & moments'), findsOneWidget);
        await _scrollToFind(tester, find.text('Genres'));
        expect(find.text('Genres'), findsOneWidget);
        _expectClean(tester, 'moods-genres $brightness ${locale.languageCode}');
        await _jumpTo(tester, 0);
        await _tapBack(tester);

        await _openShortcut(tester, 'explore-category-genre-electro');
        expect(find.byType(GenrePage), findsOneWidget);
        expect(find.byTooltip(fr ? 'Retour' : 'Back'), findsOneWidget);
        for (final label
            in fr
                ? ['Incontournables', 'Artistes', 'Sorties récentes', 'Genres proches']
                : ['Essentials', 'Artists', 'Recent releases', 'Related genres']) {
          await _scrollToFind(tester, find.text(label));
          expect(find.text(label), findsOneWidget, reason: label);
        }
        expect(find.text(fr ? 'Albums essentiels' : 'Essential albums'), findsNothing);
        _expectClean(tester, 'genre $brightness ${locale.languageCode}');
        await _jumpTo(tester, 0);

        await _tapBack(tester);
        await _openShortcut(tester, 'explore-open-charts');
        expect(find.byType(ChartsPage), findsOneWidget);
        expect(find.text(fr ? 'Tendances en France' : 'Trending worldwide'), findsOneWidget);
        expect(find.text(fr ? 'Top titres' : 'Top tracks'), findsOneWidget);
        expect(find.text('Top albums'), findsOneWidget);
        await _scrollToFind(tester, find.text(fr ? 'Par genre' : 'By genre'));
        expect(find.text(fr ? 'Par genre' : 'By genre'), findsOneWidget);
        _expectClean(tester, 'charts $brightness ${locale.languageCode}');
        await _jumpTo(tester, 0);
        await tester.tap(find.byKey(const ValueKey('charts-region-toggle')));
        await tester.pumpAndSettle();
        expect(find.text(fr ? 'Région' : 'Region'), findsOneWidget);
        _expectClean(tester, 'charts region sheet $brightness ${locale.languageCode}');
        await tester.tap(find.byKey(const ValueKey('region-option-world')));
        await tester.pumpAndSettle();
        expect(find.text(fr ? 'Monde' : 'World'), findsOneWidget);
        expect(find.text(fr ? 'Tendances dans le monde' : 'Trending worldwide'), findsOneWidget);
        _expectClean(tester, 'charts world $brightness ${locale.languageCode}');

        await _tapBack(tester);
        await _openShortcut(tester, 'explore-open-releases');
        expect(find.byType(ReleasesPage), findsOneWidget);
        expect(find.text(fr ? 'Tout' : 'All'), findsOneWidget);
        expect(find.text(fr ? 'Abonnements' : 'Following'), findsOneWidget);
        for (final label
            in fr
                ? ['Nouveaux singles', 'Albums et EP', 'Artistes suivis']
                : ['New singles', 'Albums & EPs', 'Followed artists']) {
          await _scrollToFind(tester, find.text(label));
          expect(find.text(label), findsOneWidget, reason: label);
        }
        _expectClean(tester, 'releases $brightness ${locale.languageCode}');
      });
    }
  }

  for (final (brightness, locale) in [
    (Brightness.light, const Locale('fr')),
    (Brightness.dark, const Locale('en')),
  ]) {
    testWidgets(
      'Explore pages fit 280x640 at 200% text with accessibility spacing (${locale.languageCode}, $brightness)',
      (tester) async {
        final host = _Host(tracks: _fixture(liked: {'outside'}));
        addTearDown(host.dispose);
        await _mount(
          tester,
          host,
          size: const Size(280, 640),
          scale: 2.0,
          spacing: true,
          brightness: brightness,
          locale: locale,
        );
        _expectClean(tester, 'home narrow');

        await _openExplore(tester);
        expect(find.byType(ExploreHub), findsOneWidget);
        _expectClean(tester, 'hub narrow top');
        await _jumpTo(tester, 300);
        _expectClean(tester, 'hub narrow scrolled');
        await _scrollToBottom(tester);
        _expectClean(tester, 'hub narrow bottom');
        await _jumpTo(tester, 0);

        await _openShortcut(tester, 'explore-open-moods-genres');
        expect(find.byType(MoodsGenresPage), findsOneWidget);
        _expectClean(tester, 'moods-genres narrow top');
        await _scrollToBottom(tester);
        _expectClean(tester, 'moods-genres narrow bottom');
        await _jumpTo(tester, 0);
        await _tapBack(tester);
        expect(find.byType(ExploreHub), findsOneWidget);

        final firstGenre = tester
            .state<ExploreFlowState>(find.byType(ExploreFlow))
            .rankedGenres
            .first;
        expect(_hubGenreIds(tester).first, firstGenre);
        await _openShortcut(tester, 'explore-category-$firstGenre');
        expect(find.byType(GenrePage), findsOneWidget);
        _expectClean(tester, 'genre narrow top');
        await _scrollToBottom(tester);
        _expectClean(tester, 'genre narrow bottom');
        await _jumpTo(tester, 0);
        await _tapBack(tester);
        expect(find.byType(ExploreHub), findsOneWidget);

        await _jumpTo(tester, 0);
        await _openShortcut(tester, 'explore-open-releases');
        expect(find.byType(ReleasesPage), findsOneWidget);
        _expectClean(tester, 'releases narrow top');
        await _tapReleaseChip(tester, 'releases-filter-subscriptions');
        _expectClean(tester, 'releases narrow subscriptions');
        await _scrollToBottom(tester);
        _expectClean(tester, 'releases narrow bottom');
        await _jumpTo(tester, 0);
        await _tapBack(tester);

        await _jumpTo(tester, 0);
        await _openShortcut(tester, 'explore-open-charts');
        expect(find.byType(ChartsPage), findsOneWidget);
        _expectClean(tester, 'charts narrow top');
        await _openShortcut(tester, 'charts-kind-albums');
        _expectClean(tester, 'charts narrow albums');
        await _jumpTo(tester, 0);
        await _selectChartsRegion(tester, ExploreRegion.world);
        _expectClean(tester, 'charts narrow albums world');
        await _scrollToBottom(tester);
        _expectClean(tester, 'charts narrow bottom');
        await _jumpTo(tester, 0);
        await _tapBack(tester);

        expect(find.byType(ExploreHub), findsOneWidget);
        _expectClean(tester, 'hub narrow return');
      },
    );
  }

  testWidgets('empty library shows top connected shortcuts and exploreEmpty fallbacks cleanly', (
    tester,
  ) async {
    final host = _Host(tracks: const []);
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.byKey(const ValueKey('explore-open-releases')), findsOneWidget);
    expect(find.byKey(const ValueKey('explore-open-charts')), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('explore-new-releases-shelf')), findsNothing);
    expect(find.byKey(const ValueKey('explore-mood-rail')), findsNothing);
    expect(find.byKey(const ValueKey('explore-trending-carousel')), findsNothing);
    expect(find.byKey(const ValueKey('explore-discover-carousel')), findsNothing);
    expect(find.byType(MediaTiles), findsNothing);
    expect(find.text('Discover'), findsNothing);
    _expectClean(tester, 'empty hub');

    await _openShortcut(tester, 'explore-open-releases');
    expect(find.byType(ReleasesPage), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsOneWidget);
    expect(find.text('All'), findsOneWidget);
    expect(find.text('Following'), findsOneWidget);
    expect(find.text('Listen'), findsNothing);
    final releasesPlay = find.descendant(
      of: find.byKey(const ValueKey('top-bar-play')),
      matching: find.byType(IconButton),
    );
    final releasesShuffle = find.descendant(
      of: find.byKey(const ValueKey('top-bar-shuffle')),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(releasesPlay).onPressed, isNull);
    expect(tester.widget<IconButton>(releasesShuffle).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('releases-filter-subscriptions')));
    await tester.pumpAndSettle();
    expect(find.text('Nothing to explore yet'), findsOneWidget);
    _expectClean(tester, 'empty releases');
    await _tapBack(tester);
    expect(find.byType(ExploreHub), findsOneWidget);

    await _openShortcut(tester, 'explore-open-charts');
    expect(find.byType(ChartsPage), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsOneWidget);
    expect(find.text('Listen'), findsNothing);
    expect(find.text('Top tracks'), findsNothing);
    expect(find.byKey(const ValueKey('charts-kind-tracks')), findsNothing);
    final chartsPlay = find.descendant(
      of: find.byKey(const ValueKey('top-bar-play')),
      matching: find.byType(IconButton),
    );
    final chartsShuffle = find.descendant(
      of: find.byKey(const ValueKey('top-bar-shuffle')),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(chartsPlay).onPressed, isNull);
    expect(tester.widget<IconButton>(chartsShuffle).onPressed, isNull);
    await _selectChartsRegion(tester, ExploreRegion.world);
    expect(find.text('World'), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsOneWidget);
    _expectClean(tester, 'empty charts');
    await _tapBack(tester);
    expect(find.byType(ExploreHub), findsOneWidget);
    _expectClean(tester, 'empty hub return');
  });

  testWidgets('empty GenrePage renders exploreEmpty fallback with disabled actions', (
    tester,
  ) async {
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    await _openShortcut(tester, 'explore-category-genre-electro');
    expect(find.byType(GenrePage), findsOneWidget);

    host.setTracks(const []);
    await tester.pumpAndSettle();

    expect(find.byType(GenrePage), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsOneWidget);
    expect(find.text('Related genres'), findsOneWidget);
    expect(find.text('Listen'), findsNothing);
    final listen = find.descendant(
      of: find.byKey(const ValueKey('top-bar-play')),
      matching: find.byType(IconButton),
    );
    expect(listen, findsOneWidget);
    expect(tester.widget<IconButton>(listen).onPressed, isNull);
    final shuffle = find.descendant(
      of: find.byKey(const ValueKey('top-bar-shuffle')),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(shuffle).onPressed, isNull);
    _expectClean(tester, 'empty genre');

    await _tapBack(tester);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.byKey(const ValueKey('explore-open-releases')), findsOneWidget);
    expect(find.byKey(const ValueKey('explore-open-charts')), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsOneWidget);
    expect(_hubGenreIds(tester), isEmpty);
    expect(_hubMoodIds(tester), isEmpty);
    _expectClean(tester, 'empty hub after genre pop');
  });

  testWidgets('two-track library stays navigable, playable and clean', (tester) async {
    final tracks = _fixture(count: 2);
    final host = _Host(tracks: tracks, current: tracks[1]);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);

    await _openExplore(tester);
    expect(find.byType(ExploreHub), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsNothing);
    expect(_hubMoodIds(tester), _nonEmptyMoodIds(catalog));
    expect(_hubGenreIds(tester), _orderedNonEmptyGenres(catalog, catalog.genreIds).take(6));
    final discover = _findCarousel(tester, const ValueKey('explore-discover-carousel'));
    expect(discover, isNotNull);
    expect(discover!.items, isNotEmpty);
    expect(discover.items, hasLength(catalog.forRegion(null).discover.length));
    _expectClean(tester, 'tiny hub');

    await _openShortcut(tester, 'explore-category-genre-electro');
    expect(find.byType(GenrePage), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsNothing);
    expect(find.byType(MediaColumns), findsNothing);
    expect(find.byType(MediaRows), findsOneWidget);
    final electro = catalog.forRegion(null).categoriesById['genre-electro']!;
    expect(electro.tracks, isNotEmpty);
    final lead = electro.tracks.first;
    await _tapListen(tester);
    expect(host.played, [lead.id]);
    host.setCurrent(tracks[1], playing: true);
    await tester.pump();
    final shuffle = find.byKey(const ValueKey('top-bar-shuffle'));
    await tester.tap(shuffle);
    await tester.pumpAndSettle();
    host.setCurrent(tracks[1]);
    await tester.pumpAndSettle();
    final picked = host.played.last;
    expect(electro.tracks.map((t) => t.id), contains(picked));
    if (electro.tracks.length > 1) {
      expect(picked, isNot(tracks[1].id));
    }
    await _scrollToBottom(tester);
    _expectClean(tester, 'tiny genre');
    await _jumpTo(tester, 0);
    await _tapBack(tester);

    await _openShortcut(tester, 'explore-open-releases');
    expect(find.byType(ReleasesPage), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsNothing);
    const all = ReleaseFilter.all();
    // Hero duplicates singles when library has only 2 tracks -> hero suppressed.
    expect(_findCarousel(tester, const ValueKey(('releases-featured', all))), isNull);
    expect(find.byType(MediaColumns), findsNothing);
    expect(
      _releaseSingles(tester).map((t) => t.id),
      catalog.forRegion(null).filteredSingles(all).map((t) => t.id),
    );
    await _scrollToFind(tester, find.byType(MediaGrid));
    expect(
      _releaseAlbums(tester).map((i) => i.title),
      catalog.forRegion(null).filteredAlbums(all).map((a) => a.title),
    );
    await _jumpTo(tester, 0);
    await tester.tap(find.byKey(const ValueKey('releases-filter-subscriptions')));
    await tester.pumpAndSettle();
    const subs = ReleaseFilter.subscriptions();
    expect(
      _releaseSingles(tester).map((t) => t.id),
      catalog.forRegion(null).filteredSingles(subs).map((t) => t.id),
    );
    final subsSingles = catalog.forRegion(null).filteredSingles(subs);
    if (subsSingles.isNotEmpty) {
      await _tapListen(tester);
      expect(host.played.last, subsSingles.first.id);
    }
    await _scrollToBottom(tester);
    _expectClean(tester, 'tiny releases');
    await _jumpTo(tester, 0);
    await _tapBack(tester);

    await _openShortcut(tester, 'explore-open-charts');
    expect(find.byType(ChartsPage), findsOneWidget);
    expect(find.text('Nothing to explore yet'), findsNothing);
    final region = catalog.forRegion(null).region;
    final defaultTracks = catalog.forRegion(region).topTracks;
    final podium = tester.widget<MediaPodium>(
      find.byKey(ValueKey(('charts-podium', region, ChartKind.tracks))),
    );
    expect(podium.items, hasLength(2));
    expect(find.byType(TrackMediaRow), findsNothing);
    await _tapListen(tester);
    expect(host.played.last, defaultTracks.first.track.id);
    await tester.tap(find.byKey(const ValueKey('charts-kind-albums')));
    await tester.pumpAndSettle();
    expect(find.byType(MediaGrid), findsNothing);
    expect(
      tester
          .widget<MediaPodium>(find.byKey(ValueKey(('charts-podium', region, ChartKind.albums))))
          .items,
      hasLength(catalog.forRegion(region).topAlbums.length),
    );
    await tester.tap(find.byKey(const ValueKey('charts-kind-tracks')));
    await tester.pumpAndSettle();
    await _selectChartsRegion(tester, ExploreRegion.france);
    final france = catalog.forRegion(ExploreRegion.france).topTracks;
    await _tapListen(tester);
    expect(host.played.last, france.first.track.id);
    _expectClean(tester, 'tiny charts');
  });

  testWidgets('ExploreFlow guards play and favorite callbacks on hidden routes and inactive tabs', (
    tester,
  ) async {
    final tracks = _fixture();
    final host = _Host(tracks: tracks);
    addTearDown(host.dispose);
    await _mount(tester, host);

    await _openExplore(tester);
    expect(find.byType(ExploreHub), findsOneWidget);

    // Capture the hub's onPlay and onFavorite callbacks from a TrackMediaRow on the hub.
    await _scrollToFind(tester, find.byType(TrackMediaRow));
    final hubRow = tester.widget<TrackMediaRow>(find.byType(TrackMediaRow).first);
    final capturedPlay = hubRow.onPlay;
    final capturedFavorite = hubRow.onFavorite;
    expect(capturedPlay, isNotNull);
    expect(capturedFavorite, isNotNull);

    // Pushing a sub-page hides the hub route -> captured callbacks must be no-ops.
    await _jumpTo(tester, 0);
    await _openShortcut(tester, 'explore-open-charts');
    expect(find.byType(ChartsPage), findsOneWidget);

    capturedPlay!();
    capturedFavorite!();
    expect(host.played, isEmpty);
    expect(host.favorited, isEmpty);

    // Capture a callback from ChartsPage, then switch away to Home (Explore inactive).
    await _scrollToFind(tester, find.byType(TrackMediaRow));
    final chartsRow = tester.widget<TrackMediaRow>(find.byType(TrackMediaRow).first);
    final chartsPlay = chartsRow.onPlay;
    final chartsFavorite = chartsRow.onFavorite;
    expect(chartsPlay, isNotNull);
    expect(chartsFavorite, isNotNull);

    final barPlay = tester
        .widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play')))
        .onPressed!;
    await tester.tap(find.byIcon(Icons.home_outlined));
    // The destination has changed, but Explore has not rebuilt yet.
    barPlay();
    chartsPlay!();
    chartsFavorite!();
    await tester.pumpAndSettle();
    barPlay();
    chartsPlay();
    chartsFavorite();
    expect(host.played, isEmpty);
    expect(host.favorited, isEmpty);

    // Returning to Explore restores ChartsPage as current -> callbacks work again.
    await _openExplore(tester);
    expect(find.byType(ChartsPage), findsOneWidget);
    chartsPlay();
    chartsFavorite();
    expect(host.played, [chartsRow.track.id]);
    expect(host.favorited, [chartsRow.track.id]);
    _expectClean(tester, 'guarded hidden route callbacks');
  });

  testWidgets('ReleasesPage filter chips and ChartsPage toggle merge isSelected onto button node', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    try {
      await _mount(tester, host);
      await _openExplore(tester);

      // ReleasesPage MediaChipRail filter chips.
      await _openShortcut(tester, 'explore-open-releases');
      expect(find.byType(ReleasesPage), findsOneWidget);

      final allChip = tester
          .getSemantics(find.byKey(const ValueKey('releases-filter-all')))
          .getSemanticsData();
      final subsChip = tester
          .getSemantics(find.byKey(const ValueKey('releases-filter-subscriptions')))
          .getSemanticsData();
      expect(allChip.flagsCollection.isButton, isTrue);
      expect(allChip.flagsCollection.isSelected.toBoolOrNull(), isTrue);
      expect(allChip.hasAction(SemanticsAction.tap), isTrue);
      expect(subsChip.flagsCollection.isButton, isTrue);
      expect(subsChip.flagsCollection.isSelected.toBoolOrNull(), isFalse);
      expect(subsChip.hasAction(SemanticsAction.tap), isTrue);

      await _tapBack(tester);
      await _openShortcut(tester, 'explore-open-charts');
      expect(find.byType(ChartsPage), findsOneWidget);

      final tracksBtn = tester
          .getSemantics(find.byKey(const ValueKey('charts-kind-tracks')))
          .getSemanticsData();
      final albumsBtn = tester
          .getSemantics(find.byKey(const ValueKey('charts-kind-albums')))
          .getSemanticsData();
      expect(tracksBtn.flagsCollection.isButton, isTrue);
      expect(tracksBtn.flagsCollection.isSelected.toBoolOrNull(), isTrue);
      expect(tracksBtn.hasAction(SemanticsAction.tap), isTrue);
      expect(albumsBtn.flagsCollection.isButton, isTrue);
      expect(albumsBtn.flagsCollection.isSelected.toBoolOrNull(), isFalse);
      expect(albumsBtn.hasAction(SemanticsAction.tap), isTrue);
    } finally {
      semantics.dispose();
    }
  });

  double contrastRatio(Color fg, Color bg) {
    final blended = Color.alphaBlend(fg, bg);
    final l1 = blended.computeLuminance();
    final l2 = bg.computeLuminance();
    final lighter = l1 > l2 ? l1 : l2;
    final darker = l1 > l2 ? l2 : l1;
    return (lighter + 0.05) / (darker + 0.05);
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'shared floating top bar keeps identical 102x54 trailing capsule across all 7 screens ($brightness)',
      (tester) async {
        const size = Size(412, 890);
        const expectedTrailingWidth = 2 * AppSpace.topControlSize + 2 * AppSpace.topCapsulePadding;
        expect(expectedTrailingWidth, 102.0);
        expect(AppSpace.topBarHeight, 54.0);

        final host = _Host(tracks: _fixture(count: 24));
        addTearDown(host.dispose);
        await _mount(tester, host, size: size, brightness: brightness);

        final expectedTop = 44.0 + AppSpace.topChromeOffset;
        final gutter = compactGutter(size.width);
        final colors = Theme.of(tester.element(find.byType(CompactShell))).colorScheme;
        final chrome = shellChromeColors(colors);

        void expectTopBar(String label, {required bool playableSubpage}) {
          expect(find.byType(FloatingTopBar), findsOneWidget, reason: '$label FloatingTopBar');
          expect(find.byType(BackdropFilter), findsNothing, reason: '$label no BackdropFilter');
          final capsules = find.byKey(const ValueKey('shell-capsule'));
          expect(capsules, findsNWidgets(2), reason: '$label capsule count');

          final entries = [
            for (var i = 0; i < 2; i++)
              (
                rect: tester.getRect(capsules.at(i)),
                material: tester.widget<Material>(capsules.at(i)),
              ),
          ]..sort((a, b) => a.rect.left.compareTo(b.rect.left));

          final leading = entries.first;
          expect(leading.rect.top, closeTo(expectedTop, 0.5), reason: '$label leading top');
          expect(leading.rect.left, closeTo(gutter, 0.5), reason: '$label leading left');
          expect(
            leading.rect.height,
            closeTo(AppSpace.topBarHeight, 0.5),
            reason: '$label leading h',
          );
          expect(leading.material.color, chrome.capsuleSolid, reason: '$label leading color');

          final trailing = entries.last;
          expect(trailing.rect.top, closeTo(expectedTop, 0.5), reason: '$label trailing top');
          expect(
            trailing.rect.right,
            closeTo(size.width - gutter, 0.5),
            reason: '$label trailing right',
          );
          expect(
            trailing.rect.width,
            closeTo(expectedTrailingWidth, 0.5),
            reason: '$label trailing w must be 102 dp',
          );
          expect(
            trailing.rect.height,
            closeTo(AppSpace.topBarHeight, 0.5),
            reason: '$label trailing h must be 54 dp',
          );
          expect(trailing.material.color, chrome.capsuleSolid, reason: '$label trailing color');

          if (playableSubpage) {
            expect(find.byKey(const ValueKey('top-bar-play')), findsOneWidget, reason: label);
            expect(find.byKey(const ValueKey('top-bar-shuffle')), findsOneWidget, reason: label);
            expect(find.byTooltip('Search'), findsNothing, reason: label);
            expect(find.byTooltip('Settings'), findsNothing, reason: label);
            expect(
              find.descendant(of: find.byType(SubpageHeaderBar), matching: find.text('Listen')),
              findsNothing,
              reason: '$label must not duplicate Listen CTA in SubpageHeaderBar',
            );
          } else {
            expect(find.byTooltip('Search'), findsOneWidget, reason: label);
            expect(find.byTooltip('Settings'), findsOneWidget, reason: label);
            expect(find.byKey(const ValueKey('top-bar-play')), findsNothing, reason: label);
            expect(find.byKey(const ValueKey('top-bar-shuffle')), findsNothing, reason: label);
          }
          _expectClean(tester, '$label top bar');
        }

        // 1. Home (scrolled past banner so capsule is solid).
        await _jumpTo(tester, 300);
        await tester.pumpAndSettle();
        expectTopBar('Home', playableSubpage: false);

        // 2. Library.
        await tester.tap(find.byIcon(Icons.library_books_outlined));
        await tester.pumpAndSettle();
        expectTopBar('Library', playableSubpage: false);

        // 3. ExploreHub.
        await _openExplore(tester);
        expect(find.byType(ExploreHub), findsOneWidget);
        expectTopBar('ExploreHub', playableSubpage: false);

        // 4. MoodsGenresPage (keeps [Search | Settings] 102x54 capsule).
        await _openShortcut(tester, 'explore-open-moods-genres');
        expect(find.byType(MoodsGenresPage), findsOneWidget);
        expectTopBar('MoodsGenresPage', playableSubpage: false);
        await _tapBack(tester);

        // 5. GenrePage ([Play/Pause | Shuffle] 102x54 capsule).
        await _openShortcut(tester, 'explore-category-genre-electro');
        expect(find.byType(GenrePage), findsOneWidget);
        expectTopBar('GenrePage', playableSubpage: true);
        await _tapBack(tester);

        // 6. ReleasesPage ([Play/Pause | Shuffle] 102x54 capsule).
        await _openShortcut(tester, 'explore-open-releases');
        expect(find.byType(ReleasesPage), findsOneWidget);
        expectTopBar('ReleasesPage', playableSubpage: true);
        await _tapBack(tester);

        // 7. ChartsPage ([Play/Pause | Shuffle] 102x54 capsule).
        await _openShortcut(tester, 'explore-open-charts');
        expect(find.byType(ChartsPage), findsOneWidget);
        expectTopBar('ChartsPage', playableSubpage: true);
      },
    );

    testWidgets(
      'pinned top bar stays interactive, updates live with filters/charts, shields touches, and keeps contrast when scrolled 400+ dp ($brightness)',
      (tester) async {
        const size = Size(412, 720);
        const expectedTrailingWidth = 102.0;
        final tracks = _fixture(count: 24);
        final catalog = ExploreCatalogSource.defaultSource.build(tracks);
        final host = _Host(tracks: tracks);
        addTearDown(host.dispose);
        await _mount(tester, host, size: size, brightness: brightness);

        final expectedTop = 44.0 + AppSpace.topChromeOffset;
        final gutter = compactGutter(size.width);
        final colors = Theme.of(tester.element(find.byType(CompactShell))).colorScheme;
        final chrome = shellChromeColors(colors);
        final shieldPoint = Offset(size.width / 2, expectedTop + AppSpace.topBarHeight / 2);

        void expectPinnedPlayShuffleCapsule(String label) {
          final capsules = find.byKey(const ValueKey('shell-capsule'));
          expect(capsules, findsNWidgets(2), reason: '$label capsules');
          final playAction = find.byKey(const ValueKey('top-bar-play'));
          final shuffleAction = find.byKey(const ValueKey('top-bar-shuffle'));
          expect(playAction.hitTestable(), findsOneWidget, reason: '$label play hittable');
          expect(shuffleAction.hitTestable(), findsOneWidget, reason: '$label shuffle hittable');
          final trailingRect = tester.getRect(find.ancestor(of: playAction, matching: capsules));
          expect(trailingRect.top, closeTo(expectedTop, 0.5), reason: '$label top');
          expect(trailingRect.right, closeTo(size.width - gutter, 0.5), reason: '$label right');
          expect(trailingRect.width, closeTo(expectedTrailingWidth, 0.5), reason: '$label width');
          expect(trailingRect.height, closeTo(AppSpace.topBarHeight, 0.5), reason: '$label h');
        }

        void expectDisabledContrast(String label) {
          for (final key in [const ValueKey('top-bar-play'), const ValueKey('top-bar-shuffle')]) {
            final btn = tester.widget<IconButton>(
              find.descendant(of: find.byKey(key), matching: find.byType(IconButton)),
            );
            expect(btn.onPressed, isNull, reason: '$label $key should be disabled');
            final disabledFg = btn.style!.foregroundColor!.resolve(const {WidgetState.disabled})!;
            expect(disabledFg, chrome.capsuleInk.withValues(alpha: .60));
            expect(
              contrastRatio(disabledFg, chrome.capsuleSolid),
              greaterThanOrEqualTo(3.0),
              reason: '$label disabled $key ink must meet >= 3:1 contrast on $brightness capsule',
            );
          }
        }

        await _openExplore(tester);

        // 1. MoodsGenresPage: scrolled 400+ dp, pinned Back + [Search | Settings] & touch shield.
        await _openShortcut(tester, 'explore-open-moods-genres');
        expect(find.byType(MoodsGenresPage), findsOneWidget);
        final moodsBackBefore = tester.widget<IconButton>(
          find.ancestor(
            of: find.byIcon(Icons.arrow_back_rounded),
            matching: find.byType(IconButton),
          ),
        );
        expect(_scrollController(tester).position.maxScrollExtent, greaterThanOrEqualTo(400));
        await _jumpTo(tester, 420);
        final moodsBackAfter = tester.widget<IconButton>(
          find.ancestor(
            of: find.byIcon(Icons.arrow_back_rounded),
            matching: find.byType(IconButton),
          ),
        );
        expect(moodsBackAfter, same(moodsBackBefore));
        final moodsCapsules = find.byKey(const ValueKey('shell-capsule'));
        expect(moodsCapsules, findsNWidgets(2));
        final moodsBackRect = tester.getRect(
          find.ancestor(of: find.byIcon(Icons.arrow_back_rounded), matching: moodsCapsules),
        );
        final moodsUtilRect = tester.getRect(
          find.ancestor(of: find.byTooltip('Search'), matching: moodsCapsules),
        );
        expect(moodsBackRect.top, closeTo(expectedTop, 0.5));
        expect(moodsBackRect.left, closeTo(gutter, 0.5));
        expect(moodsBackRect.height, closeTo(AppSpace.topBarHeight, 0.5));
        expect(moodsUtilRect.top, closeTo(expectedTop, 0.5));
        expect(moodsUtilRect.right, closeTo(size.width - gutter, 0.5));
        expect(moodsUtilRect.width, closeTo(expectedTrailingWidth, 0.5));
        expect(moodsUtilRect.height, closeTo(AppSpace.topBarHeight, 0.5));
        expect(find.byIcon(Icons.arrow_back_rounded).hitTestable(), findsOneWidget);
        await tester.tapAt(shieldPoint);
        await tester.pump();
        expect(find.byType(MoodsGenresPage), findsOneWidget);
        expect(host.played, isEmpty);
        _expectClean(tester, 'MoodsGenresPage scrolled');
        await _tapBack(tester);
        expect(find.byType(ExploreHub), findsOneWidget);

        // 2. GenrePage: scrolled 400+ dp, Play & Shuffle work, touch shield absorbs, disabled contrast.
        await _openShortcut(tester, 'explore-category-genre-electro');
        expect(find.byType(GenrePage), findsOneWidget);
        final genreShuffleBefore = tester.widget<IconButton>(
          find.descendant(
            of: find.byKey(const ValueKey('top-bar-shuffle')),
            matching: find.byType(IconButton),
          ),
        );
        expect(_scrollController(tester).position.maxScrollExtent, greaterThanOrEqualTo(400));
        await _jumpTo(tester, 420);
        final genreShuffleAfter = tester.widget<IconButton>(
          find.descendant(
            of: find.byKey(const ValueKey('top-bar-shuffle')),
            matching: find.byType(IconButton),
          ),
        );
        expect(genreShuffleAfter, same(genreShuffleBefore));
        expectPinnedPlayShuffleCapsule('GenrePage');
        await tester.tapAt(shieldPoint);
        await tester.pump();
        expect(host.played, isEmpty);

        final electroTracks = catalog.forRegion(null).categoriesById['genre-electro']!.tracks;
        await _tapListen(tester);
        expect(host.played, [electroTracks.first.id]);
        await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
        await tester.pumpAndSettle();
        expect(host.played, hasLength(2));
        expect(electroTracks.map((t) => t.id), contains(host.played.last));
        host.played.clear();

        host.setTracks(const []);
        await tester.pumpAndSettle();
        expectDisabledContrast('GenrePage');
        host.setTracks(tracks);
        await tester.pumpAndSettle();
        _expectClean(tester, 'GenrePage scrolled');
        await _tapBack(tester);
        expect(find.byType(ExploreHub), findsOneWidget);

        // 3. ReleasesPage: scrolled 400+ dp, Play & Shuffle live-update with filter chips & contrast.
        await _openShortcut(tester, 'explore-open-releases');
        expect(find.byType(ReleasesPage), findsOneWidget);
        expect(_scrollController(tester).position.maxScrollExtent, greaterThanOrEqualTo(400));
        await _jumpTo(tester, 420);
        expectPinnedPlayShuffleCapsule('ReleasesPage');
        await tester.tapAt(shieldPoint);
        await tester.pump();
        expect(host.played, isEmpty);

        final allSingles = catalog.forRegion(null).filteredSingles(const ReleaseFilter.all());
        await _tapListen(tester);
        expect(host.played, [allSingles.first.id]);
        await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
        await tester.pumpAndSettle();
        expect(allSingles.map((t) => t.id), contains(host.played.last));
        host.played.clear();

        await _tapReleaseChip(tester, 'releases-filter-subscriptions');
        final subsSingles = catalog
            .forRegion(null)
            .filteredSingles(const ReleaseFilter.subscriptions());
        await _jumpTo(tester, 420);
        await _tapListen(tester);
        expect(host.played, [subsSingles.first.id]);
        await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
        await tester.pumpAndSettle();
        expect(subsSingles.map((t) => t.id), contains(host.played.last));
        host.played.clear();

        host.setTracks(const []);
        await tester.pumpAndSettle();
        expectDisabledContrast('ReleasesPage');
        host.setTracks(tracks);
        await tester.pumpAndSettle();
        _expectClean(tester, 'ReleasesPage scrolled');
        await _tapBack(tester);
        expect(find.byType(ExploreHub), findsOneWidget);

        // 4. ChartsPage: scrolled 400+ dp, Play & Shuffle update live on kind/region switch & contrast.
        await _openShortcut(tester, 'explore-open-charts');
        expect(find.byType(ChartsPage), findsOneWidget);
        expect(_scrollController(tester).position.maxScrollExtent, greaterThanOrEqualTo(400));
        await _jumpTo(tester, 420);
        expectPinnedPlayShuffleCapsule('ChartsPage');
        await tester.tapAt(shieldPoint);
        await tester.pump();
        expect(host.played, isEmpty);

        final defaultTracks = catalog.forRegion(null).topTracks;
        await _tapListen(tester);
        expect(host.played, [defaultTracks.first.track.id]);
        await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
        await tester.pumpAndSettle();
        expect(defaultTracks.map((e) => e.track.id), contains(host.played.last));
        host.played.clear();

        await _jumpTo(tester, 0);
        await tester.tap(find.byKey(const ValueKey('charts-kind-albums')));
        await tester.pumpAndSettle();
        final worldAlbums = catalog.forRegion(ExploreRegion.world).topAlbums;
        await _jumpTo(tester, 420);
        await _tapListen(tester);
        expect(host.played, [worldAlbums.first.leadTrack!.id]);
        await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
        await tester.pumpAndSettle();
        expect(worldAlbums.map((a) => a.leadTrack!.id), contains(host.played.last));
        host.played.clear();

        host.setTracks(const []);
        await tester.pumpAndSettle();
        expectDisabledContrast('ChartsPage');
        host.setTracks(tracks);
        await tester.pumpAndSettle();
        _expectClean(tester, 'ChartsPage scrolled');
        await _tapBack(tester);
        expect(find.byType(ExploreHub), findsOneWidget);
      },
    );

    testWidgets(
      'Region bottom sheet (global + per-country) renders cleanly at 280x640 2.0x text with zero ClipPathLayer ($brightness)',
      (tester) async {
        final host = _Host(tracks: _fixture(count: 10));
        addTearDown(host.dispose);
        await _mount(
          tester,
          host,
          size: const Size(280, 640),
          scale: 2.0,
          spacing: true,
          brightness: brightness,
          locale: brightness == Brightness.light ? const Locale('fr') : const Locale('en'),
        );
        final isFr = brightness == Brightness.light;

        await _openExplore(tester);
        await _openShortcut(tester, 'explore-open-charts');
        expect(find.byType(ChartsPage), findsOneWidget);

        // Open sheet and inspect global + country sections, leading icons, active checkmark, and zero ClipPathLayer.
        await tester.tap(find.byKey(const ValueKey('charts-region-toggle')));
        await tester.pumpAndSettle();
        expect(find.text(isFr ? 'Région' : 'Region'), findsOneWidget);
        expect(find.text(isFr ? 'Par pays' : 'By country'), findsOneWidget);
        final franceRow = find.byKey(const ValueKey('region-option-fr'));
        final worldRow = find.byKey(const ValueKey('region-option-world'));
        expect(franceRow, findsOneWidget);
        expect(worldRow, findsOneWidget);
        expect(
          find.descendant(of: franceRow, matching: find.byIcon(Icons.location_on_rounded)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: worldRow, matching: find.byIcon(Icons.public_rounded)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: franceRow, matching: find.byIcon(Icons.check_rounded)),
          isFr ? findsOneWidget : findsNothing,
        );
        expect(
          find.descendant(of: worldRow, matching: find.byIcon(Icons.check_rounded)),
          isFr ? findsNothing : findsOneWidget,
        );
        _expectClean(tester, 'region sheet open narrow $brightness');

        // Dismiss via system back -> stays on the locale default region.
        await _systemBack(tester);
        expect(franceRow, findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('charts-region-toggle')),
            matching: find.text(isFr ? 'France' : 'World'),
          ),
          findsOneWidget,
        );
        _expectClean(tester, 'region sheet dismissed narrow $brightness');

        // Re-open and pick World -> checkmark moves to World on subsequent open.
        await _selectChartsRegion(tester, ExploreRegion.world);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('charts-region-toggle')),
            matching: find.text(isFr ? 'Monde' : 'World'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('charts-region-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: franceRow, matching: find.byIcon(Icons.check_rounded)),
          findsNothing,
        );
        expect(
          find.descendant(of: worldRow, matching: find.byIcon(Icons.check_rounded)),
          findsOneWidget,
        );
        _expectClean(tester, 'region sheet world selected narrow $brightness');

        await _systemBack(tester);
        _expectClean(tester, 'region sheet final $brightness');
      },
    );

    testWidgets(
      'Global and per-country region selection syncs across ExploreHub, Releases, Genre, MoodsGenres, and Charts ($brightness)',
      (tester) async {
        final tracks = _fixture(count: 10);
        final catalog = ExploreCatalogSource.defaultSource.build(tracks);
        final host = _Host(tracks: tracks);
        addTearDown(host.dispose);
        final isFr = brightness == Brightness.light;
        await _mount(
          tester,
          host,
          brightness: brightness,
          locale: isFr ? const Locale('fr') : const Locale('en'),
        );

        const jp = ExploreRegion.country('JP');
        final jpName = isFr ? 'Japon' : 'Japan';
        final worldName = isFr ? 'Monde' : 'World';

        await _openExplore(tester);
        expect(find.byType(ExploreHub), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('explore-region-toggle')),
            matching: find.text(isFr ? 'France' : 'World'),
          ),
          findsOneWidget,
        );

        // Pick Japan from ExploreHub -> Hub updates and selection carries into ReleasesPage.
        await _selectRegion(tester, 'explore-region-toggle', jp);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('explore-region-toggle')),
            matching: find.text(jpName),
          ),
          findsOneWidget,
        );
        final hubDiscover = tester.widget<WeightedCardCarousel>(find.byType(WeightedCardCarousel));
        expect(hubDiscover.items.first.title, catalog.forRegion(jp).discover.first.title);
        _expectClean(tester, 'hub japan $brightness');

        // Open ReleasesPage -> Japan is already active, subtitle & top-bar Play match Japan.
        await _openShortcut(tester, 'explore-open-releases');
        expect(find.byType(ReleasesPage), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('releases-region-toggle')),
            matching: find.text(jpName),
          ),
          findsOneWidget,
        );
        expect(find.text(isFr ? 'Sorties au Japon' : 'New in Japan'), findsOneWidget);
        await _tapListen(tester, expectedTooltip: isFr ? 'Écouter' : 'Listen');
        expect(
          host.played.last,
          catalog.forRegion(jp).filteredSingles(const ReleaseFilter.all()).first.id,
        );
        _expectClean(tester, 'releases japan $brightness');

        // Switch to World on ReleasesPage -> top-bar Play immediately uses World releases.
        await _selectRegion(tester, 'releases-region-toggle', ExploreRegion.world);
        expect(find.text(isFr ? 'Sorties dans le monde' : 'New worldwide'), findsOneWidget);
        await _tapListen(tester, expectedTooltip: isFr ? 'Écouter' : 'Listen');
        expect(
          host.played.last,
          catalog
              .forRegion(ExploreRegion.world)
              .filteredSingles(const ReleaseFilter.all())
              .first
              .id,
        );
        _expectClean(tester, 'releases world $brightness');

        // Return to Hub -> World stayed synced on ExploreHub!
        await _tapBack(tester);
        expect(find.byType(ExploreHub), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('explore-region-toggle')),
            matching: find.text(worldName),
          ),
          findsOneWidget,
        );

        // Open MoodsGenresPage -> World is active, switch to Japan, then open a genre.
        await _openShortcut(tester, 'explore-open-moods-genres');
        expect(find.byType(MoodsGenresPage), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('moods-genres-region-toggle')),
            matching: find.text(worldName),
          ),
          findsOneWidget,
        );
        await _selectRegion(tester, 'moods-genres-region-toggle', jp);
        _expectClean(tester, 'moods genres japan $brightness');

        // Open a GenrePage -> Japan is active, top-bar Play uses Japan's category tracks.
        final genreId = catalog.genreIds.first;
        final genreTile = find.byKey(ValueKey('moods-genres-$genreId'));
        await _scrollToFind(tester, genreTile);
        await tester.tap(genreTile);
        await tester.pumpAndSettle();
        expect(find.byType(GenrePage), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('genre-region-toggle')),
            matching: find.text(jpName),
          ),
          findsOneWidget,
        );
        await _tapListen(tester, expectedTooltip: isFr ? 'Écouter' : 'Listen');
        expect(host.played.last, catalog.forRegion(jp).categoriesById[genreId]!.tracks.first.id);

        // Switch to France on GenrePage -> top-bar Play updates to France's category tracks.
        await _selectRegion(tester, 'genre-region-toggle', ExploreRegion.france);
        await _tapListen(tester, expectedTooltip: isFr ? 'Écouter' : 'Listen');
        expect(
          host.played.last,
          catalog.forRegion(ExploreRegion.france).categoriesById[genreId]!.tracks.first.id,
        );
        _expectClean(tester, 'genre france $brightness');

        // Pop back to Hub and open Charts -> France is synced there too!
        await _tapBack(tester);
        await _tapBack(tester);
        await _openShortcut(tester, 'explore-open-charts');
        expect(find.byType(ChartsPage), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('charts-region-toggle')),
            matching: find.text('France'),
          ),
          findsOneWidget,
        );
        _expectClean(tester, 'charts synced france $brightness');
      },
    );
  }

  testWidgets(
    'in-place Track.liked mutation syncs heart UI and ranking even when playback changes in the same rebuild',
    (tester) async {
      final tracks = _fixture();
      final host = _Host(tracks: tracks);
      addTearDown(host.dispose);
      await _mount(tester, host);

      await _openExplore(tester);
      expect(find.byType(ExploreHub), findsOneWidget);

      await _scrollToFind(tester, find.byType(TrackMediaRow));
      final firstRow = tester.widget<TrackMediaRow>(find.byType(TrackMediaRow).first);
      final targetId = firstRow.track.id;
      expect(firstRow.track.liked, isFalse);

      // Mutate liked in place AND change current/playing in the exact same notification.
      for (final t in host.tracks) {
        if (t.id == targetId) t.liked = true;
      }
      host.current = host.tracks.firstWhere((t) => t.id == targetId);
      host.playing = true;
      host.notifyListeners();
      await tester.pump();

      final updatedRow = tester.widget<TrackMediaRow>(find.byType(TrackMediaRow).first);
      expect(updatedRow.track.id, targetId);
      expect(updatedRow.track.liked, isTrue);
      expect(
        find.descendant(
          of: find.byType(TrackMediaRow).first,
          matching: find.byIcon(Icons.favorite_rounded),
        ),
        findsOneWidget,
      );
      _expectClean(tester, 'combined liked and playback update');
    },
  );

  testWidgets(
    'pinned top-bar actions ignore stale 1-frame catalog callbacks across catalog swaps',
    (tester) async {
      final initialTracks = _fixture(count: 10);
      final host = _Host(tracks: initialTracks);
      addTearDown(host.dispose);
      await _mount(tester, host);

      await _openExplore(tester);
      await _openShortcut(tester, 'explore-open-charts');
      expect(find.byType(ChartsPage), findsOneWidget);

      final oldLeadId = ExploreCatalogSource.defaultSource
          .build(initialTracks)
          .forRegion(null)
          .topTracks
          .first
          .track
          .id;

      final oldCharts = tester.widget<ChartsPage>(find.byType(ChartsPage));
      final oldPlay = tester
          .widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-play')))
          .onPressed!;
      final oldShuffle = tester
          .widget<TopBarIconButton>(find.byKey(const ValueKey('top-bar-shuffle')))
          .onPressed!;
      // Replace the catalog and update playback in the same frame.
      final replacement = [
        for (var i = 0; i < 6; i++)
          Track(
            id: 'new-track-$i',
            title: 'Fresh $i',
            artist: 'Fresh Artist $i',
            liked: false,
            artworkAsset: initialTracks[i].artworkAsset,
          ),
      ];
      host.setTracks(replacement);
      host.setCurrent(replacement.last, playing: true);
      await tester.pump();

      oldPlay();
      oldShuffle();
      oldCharts.actions.play(initialTracks.first)!();
      oldCharts.actions.favorite(initialTracks.first)!();
      oldCharts.onOpenCategory('genre-rock');
      oldCharts.onKindChanged!(ChartKind.albums);
      expect(host.played, isEmpty);
      expect(host.favorited, isEmpty);
      expect(tester.widget<ChartsPage>(find.byType(ChartsPage)).kind, ChartKind.tracks);

      // The visible action already belongs to the replacement catalog.
      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pump();
      expect(host.played, isNot(contains(oldLeadId)));

      expect(
        host.played.single,
        ExploreCatalogSource.defaultSource
            .build(replacement)
            .forRegion(null)
            .topTracks
            .first
            .track
            .id,
      );
      await tester.pumpAndSettle();
      await _tapListen(tester);
      final newLeadId = ExploreCatalogSource.defaultSource
          .build(replacement)
          .forRegion(null)
          .topTracks
          .first
          .track
          .id;
      expect(host.played.last, newLeadId);
      _expectClean(tester, 'catalog swap top-bar guard');
    },
  );

  testWidgets(
    'EmptyExploreCatalogSource and custom regional metadata overrides render cleanly in ExploreFlow',
    (tester) async {
      final tracks = _fixture(count: 4);
      const fr = ExploreRegion.france;
      const jp = ExploreRegion.country('JP');

      final customSource = _FixedCatalogSource(
        ExploreCatalog(
          tracks: tracks,
          categories: [
            ExploreCategory(
              id: 'mood-chill',
              kind: ExploreCategoryKind.mood,
              labelKey: 'chill',
              title: 'Détente FR',
              moodIcon: ExploreMoodIcon.chill,
              artworkAsset: tracks[0].artworkAsset,
              tracks: [tracks[0]],
              highlights: const [],
              albums: const [],
              artists: [
                ExploreArtist(
                  id: 'art-fr',
                  name: tracks[0].artist,
                  artworkAsset: tracks[0].artworkAsset,
                  followed: true,
                  tracks: [tracks[0]],
                ),
              ],
              relatedCategoryIds: const [],
            ),
            ExploreCategory(
              id: 'genre-rock',
              kind: ExploreCategoryKind.genre,
              labelKey: 'rock',
              title: 'Rock FR',
              artworkAsset: tracks[1].artworkAsset,
              tracks: [tracks[1]],
              highlights: const [],
              albums: const [],
              artists: const [],
              relatedCategoryIds: const [],
            ),
          ],
          primaryGenreByTrackId: {tracks[0].id: 'mood-chill', tracks[1].id: 'genre-rock'},
          discoverCarousel: const [],
          newAlbums: const [],
          newSingles: [tracks[0], tracks[1]],
          topTracks: {
            fr: [ExploreChartEntry(rank: 1, delta: 0, track: tracks[0], categoryId: 'genre-rock')],
            jp: [ExploreChartEntry(rank: 1, delta: 0, track: tracks[1], categoryId: 'genre-rock')],
          },
          topAlbums: const {},
          regions: const [ExploreRegion.world, fr, jp],
          regionalContent: {
            jp: ExploreRegionalContent(
              categoriesById: {
                'mood-chill': ExploreCategory(
                  id: 'mood-chill',
                  kind: ExploreCategoryKind.mood,
                  labelKey: 'chill',
                  title: 'Tokyo Chill',
                  moodIcon: ExploreMoodIcon.chill,
                  artworkAsset: tracks[1].artworkAsset,
                  tracks: [tracks[1]],
                  highlights: const [],
                  albums: const [],
                  artists: [
                    ExploreArtist(
                      id: 'art-jp',
                      name: tracks[1].artist,
                      artworkAsset: tracks[1].artworkAsset,
                      followed: true,
                      tracks: [tracks[1]],
                    ),
                  ],
                  relatedCategoryIds: const [],
                ),
                'genre-rock': ExploreCategory(
                  id: 'genre-rock',
                  kind: ExploreCategoryKind.genre,
                  labelKey: 'rock',
                  title: 'J-Rock',
                  artworkAsset: tracks[1].artworkAsset,
                  tracks: [tracks[1]],
                  highlights: const [],
                  albums: const [],
                  artists: const [],
                  relatedCategoryIds: const [],
                ),
              },
              newSingles: [tracks[1]],
            ),
          },
        ),
      );

      final source = ValueNotifier<ExploreCatalogSource>(customSource);
      TopBarSpec? topBar;
      addTearDown(source.dispose);

      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: DefaultAssetBundle(
            bundle: ArtworkBundle(),
            child: ValueListenableBuilder<ExploreCatalogSource>(
              valueListenable: source,
              builder: (context, activeSource, _) => Scaffold(
                body: ExploreFlow(
                  isActive: () => true,
                  builder: (navigator, spec) {
                    topBar = spec;
                    return navigator;
                  },
                  catalogSource: activeSource,
                  header: 68,
                  tracks: tracks,
                  current: null,
                  playing: false,
                  play: (_) => () {},
                  favorite: (_) => () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Custom FR mood label is rendered on ExploreHub, then switches to Tokyo Chill on JP.
      await _scrollToFind(tester, find.text('Détente FR'));
      expect(find.text('Détente FR'), findsOneWidget);
      await _jumpTo(tester, 0);
      await _selectRegion(tester, 'explore-region-toggle', jp);
      await _scrollToFind(tester, find.text('Tokyo Chill'));
      expect(find.text('Tokyo Chill'), findsOneWidget);

      // Open MoodsGenresPage -> JP mood and genre labels reflect custom regional overrides.
      await _jumpTo(tester, 0);
      await _openShortcut(tester, 'explore-open-moods-genres');
      expect(find.text('Tokyo Chill'), findsOneWidget);
      await _scrollToFind(tester, find.text('J-Rock'));
      expect(find.text('J-Rock'), findsOneWidget);

      // Open the category page, then swap catalogSource to release-safe EmptyExploreCatalogSource.
      await tester.tap(find.byKey(const ValueKey('moods-genres-genre-rock')));
      await tester.pumpAndSettle();
      expect(find.byType(GenrePage), findsOneWidget);

      source.value = const EmptyExploreCatalogSource();
      await tester.pumpAndSettle();
      expect(find.text('Nothing to explore yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('genre-region-toggle')), findsNothing);
      expect(topBar?.trailingActions?.every((a) => a.onPressed == null), isTrue);
      _expectClean(tester, 'empty source swap and custom regional metadata');
    },
  );

  testWidgets('Discover hero plays its lead and a peek tap scrolls it into focus', (tester) async {
    final tracks = _fixture();
    final host = _Host(tracks: tracks);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);
    final view = catalog.forRegion(null);
    expect(view.discover.length, greaterThanOrEqualTo(2));

    await _openExplore(tester);
    final carousel = find.byKey(const ValueKey('explore-discover-carousel'));
    expect(carousel, findsOneWidget);
    final cards = find.descendant(of: carousel, matching: find.byType(InkWell));
    expect(cards, findsNWidgets(view.discover.length));

    final first = view.discover.first;
    await tester.tap(cards.at(0));
    await tester.pumpAndSettle();
    expect(host.played, [first.leadTrack!.id]);

    final second = view.discover[1];
    final peekRect = tester.getRect(cards.at(1));
    await tester.tapAt(peekRect.center);
    await tester.pumpAndSettle();
    expect(host.played, [first.leadTrack!.id], reason: 'peek tap only focuses');

    await tester.tap(cards.at(1));
    await tester.pumpAndSettle();
    expect(host.played, [first.leadTrack!.id, second.leadTrack!.id]);
    _expectClean(tester, 'discover hero');
  });

  testWidgets('Releases never repeats a lead track across featured, singles, and albums', (
    tester,
  ) async {
    final tracks = _fixture();
    final host = _Host(tracks: tracks);
    addTearDown(host.dispose);
    await _mount(tester, host);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);
    final view = catalog.forRegion(null);

    await _openExplore(tester);
    await _openShortcut(tester, 'explore-open-releases');
    expect(find.byType(ReleasesPage), findsOneWidget);
    expect(
      _findCarousel(tester, ValueKey(('releases-featured', const ReleaseFilter.all()))),
      isNull,
      reason: 'featured duplicates are suppressed',
    );

    final albumTrackIds = {
      for (final album in view.albums)
        for (final track in album.tracks) track.id,
    };
    final singleIds = {for (final track in view.singles) track.id};
    expect(albumTrackIds.intersection(singleIds), isEmpty);
    expect(
      _releaseSingles(tester).map((t) => t.id),
      view.filteredSingles(const ReleaseFilter.all()).map((t) => t.id),
    );
    await _scrollToFind(tester, find.byType(MediaGrid));
    expect(
      _releaseAlbums(tester).map((item) => item.title),
      view.filteredAlbums(const ReleaseFilter.all()).map((a) => a.title),
    );
    _expectClean(tester, 'releases de-duplicated');
  });

  for (final (locale, labels) in [
    (
      const Locale('en'),
      const ['See all moods & genres', 'See all new releases', 'See all charts', 'See all genres'],
    ),
    (
      const Locale('fr'),
      const [
        'Tout voir : ambiances et genres',
        'Tout voir : nouveautés',
        'Tout voir : classements',
        'Tout voir : genres',
      ],
    ),
  ]) {
    testWidgets('Explore hub see-all actions use contextual labels (${locale.languageCode})', (
      tester,
    ) async {
      final host = _Host(tracks: _fixture());
      addTearDown(host.dispose);
      await _mount(tester, host, locale: locale);
      await _openExplore(tester);
      const keys = [
        'explore-open-moods-genres',
        'explore-see-all-releases',
        'explore-see-all-charts',
        'explore-see-all-moods-genres',
      ];
      for (var i = 0; i < keys.length; i++) {
        await _scrollToFind(tester, find.byKey(ValueKey(keys[i])));
        expect(find.byTooltip(labels[i]), findsOneWidget, reason: labels[i]);
      }
      expect(find.byTooltip(locale.languageCode == 'fr' ? 'Tout voir' : 'See all'), findsNothing);
    });
  }

  testWidgets('Region picker chip and sheet expose single-node localized semantics', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final host = _Host(tracks: _fixture());
    addTearDown(host.dispose);
    try {
      await _mount(tester, host);
      await _openExplore(tester);
      final toggle = find.byKey(const ValueKey('explore-region-toggle'));
      expect(toggle, findsOneWidget);
      final chip = tester.getSemantics(toggle).getSemanticsData();
      expect(chip.label, 'Select region: World');
      expect(chip.flagsCollection.isButton, isTrue);
      expect(chip.flagsCollection.isEnabled.toBoolOrNull(), isTrue);
      expect(chip.hasAction(SemanticsAction.tap), isTrue);
      expect(find.semantics.byLabel('Select region: World'), findsOneWidget);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final headerFinder = find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            w.properties.header == true &&
            w.properties.namesRoute == true &&
            w.properties.label == 'Region',
      );
      expect(headerFinder, findsOneWidget);
      final header = tester.getSemantics(headerFinder).getSemanticsData();
      expect(header.flagsCollection.isHeader, isTrue);
      expect(header.flagsCollection.namesRoute, isTrue);
      expect(header.label, 'Region');
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('rank delta labels localize in English and French', (tester) async {
    Future<List<String>> labels(Locale locale) async {
      late List<String> result;
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: [locale],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              final s = Strings.of(context);
              result = [s.rankDeltaLabel(2), s.rankDeltaLabel(-1), s.rankDeltaLabel(0)];
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      return result;
    }

    expect(await labels(const Locale('en')), ['Up 2', 'Down 1', 'Steady']);
    expect(await labels(const Locale('fr')), ['En hausse de 2', 'En baisse de 1', 'Stable']);
  });

  for (final (locale, region, label, subtitle) in [
    (const Locale('en'), ExploreRegion.world, 'World', 'Trending worldwide'),
    (
      const Locale('en', 'US'),
      ExploreRegion.country('US'),
      'United States',
      'Trending in the United States',
    ),
    (
      const Locale('en', 'GB'),
      ExploreRegion.country('GB'),
      'United Kingdom',
      'Trending in the United Kingdom',
    ),
    (const Locale('ja', 'JP'), ExploreRegion.country('JP'), 'Japan', 'Trending in Japan'),
    (const Locale('fr'), ExploreRegion.france, 'France', 'Tendances en France'),
  ]) {
    testWidgets('default Explore region follows locale ${locale.toString()}', (tester) async {
      final tracks = _fixture();
      final host = _Host(tracks: tracks);
      addTearDown(host.dispose);
      await _mount(tester, host, locale: locale, supportedLocales: [locale]);
      final catalog = ExploreCatalogSource.defaultSource.build(tracks);

      await _openExplore(tester);
      await _openShortcut(tester, 'explore-open-charts');
      final toggle = find.byKey(const ValueKey('charts-region-toggle'));
      expect(find.descendant(of: toggle, matching: find.text(label)), findsOneWidget);
      expect(find.text(subtitle), findsOneWidget);
      await _tapListen(tester, expectedTooltip: locale.languageCode == 'fr' ? 'Écouter' : 'Listen');
      expect(host.played, [catalog.forRegion(region).topTracks.first.track.id]);
      _expectClean(tester, 'locale default region ${locale.toString()}');
    });
  }
}

final class _FixedCatalogSource implements ExploreCatalogSource {
  const _FixedCatalogSource(this.catalog);

  final ExploreCatalog catalog;

  @override
  ExploreCatalog build(List<Track> tracks) => catalog;
}
