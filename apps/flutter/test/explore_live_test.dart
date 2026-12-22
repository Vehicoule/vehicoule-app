import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/explore_hub.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/explore_repository.dart';
import 'package:vehicoule/explore/explore_strings.dart';
import 'package:vehicoule/explore/host_catalog_gateway.dart';
import 'package:vehicoule/explore/host_catalog_source.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

// ─── Fake gateway ────────────────────────────────────────────────────────────

final class _FakeGateway implements HostExploreGateway {
  _FakeGateway({this.shelves = const [], this.error});

  List<HostCatalogShelf> shelves;
  Object? error;
  int homeCallCount = 0;

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async {
    homeCallCount++;
    if (error != null) throw error!;
    return shelves;
  }

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) async => null;
}

HostCatalogItem _item(
  String id,
  String title, {
  String pluginId = 'plugin-a',
  String providerId = 'provider-a',
  String providerName = 'Deezer',
  String? subtitle,
  String? artworkAsset,
}) => HostCatalogItem(
  pluginId: pluginId,
  providerId: providerId,
  providerName: providerName,
  title: title,
  subtitle: subtitle ?? 'Artist $id',
  artworkAsset: artworkAsset,
);

HostCatalogShelf _shelf(
  String title,
  List<HostCatalogItem> items, {
  String pluginId = 'plugin-a',
  String providerId = 'provider-a',
  String providerName = 'Deezer',
  String? regionCode,
}) => HostCatalogShelf(
  pluginId: pluginId,
  providerId: providerId,
  providerName: providerName,
  title: title,
  items: items,
  regionCode: regionCode,
);

// ─── Unit tests: HostExploreCatalogSource ────────────────────────────────────

void main() {
  group('HostExploreCatalogSource', () {
    test('maps multi-provider shelves with attribution preserved', () async {
      final gateway = _FakeGateway(
        shelves: [
          _shelf('Chill Hits', [
            _item('1', 'Song One', providerName: 'Deezer'),
            _item('2', 'Song Two', providerName: 'Deezer'),
          ], providerName: 'Deezer'),
          _shelf(
            'Workout',
            [
              _item(
                '3',
                'Song Three',
                pluginId: 'plugin-b',
                providerId: 'provider-b',
                providerName: 'Qobuz',
              ),
            ],
            pluginId: 'plugin-b',
            providerId: 'provider-b',
            providerName: 'Qobuz',
          ),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();

      expect(source.lastError, isNull);
      expect(source.isLoaded, isTrue);

      final catalog = source.build(const []);
      expect(catalog.tracks, hasLength(3));
      expect(catalog.categories, hasLength(2));

      // Provider attribution preserved per shelf/category.
      expect(catalog.categories[0].providerName, 'Deezer');
      expect(catalog.categories[1].providerName, 'Qobuz');
      expect(catalog.categories[0].title, 'Chill Hits');
      expect(catalog.categories[1].title, 'Workout');

      // Provider attribution preserved per album.
      expect(catalog.categories[0].albums[0].providerName, 'Deezer');
      expect(catalog.categories[1].albums[0].providerName, 'Qobuz');

      // Provider attribution preserved per discover card.
      expect(catalog.discoverCarousel, isNotEmpty);
      expect(catalog.discoverCarousel[0].providerName, 'Deezer');

      // Provider attribution preserved per artist.
      expect(catalog.categories[0].artists[0].providerName, 'Deezer');

      // First shelf feeds discover + new albums.
      expect(catalog.newAlbums, hasLength(2));
      expect(catalog.newAlbums[0].providerName, 'Deezer');
    });

    test('handles empty gateway response gracefully', () async {
      final source = HostExploreCatalogSource(_FakeGateway());
      await source.load();

      final catalog = source.build(const []);
      expect(catalog.tracks, isEmpty);
      expect(catalog.categories, isEmpty);
      expect(catalog.discoverCarousel, isEmpty);
      expect(catalog.newAlbums, isEmpty);
      expect(catalog.regions, isEmpty);
    });

    test('captures gateway errors without throwing', () async {
      final gateway = _FakeGateway(error: StateError('network down'));
      final source = HostExploreCatalogSource(gateway);
      await source.load();

      expect(source.lastError, isA<StateError>());
      expect(source.isLoaded, isTrue);

      // build() never throws even after an error.
      final catalog = source.build(const []);
      expect(catalog.tracks, isEmpty);
      expect(catalog.categories, isEmpty);
    });

    test('collapses regions when plugins do not supply region taxonomy', () async {
      final gateway = _FakeGateway(
        shelves: [
          _shelf('Global Hits', [_item('1', 'Song One')], regionCode: null),
          _shelf('More Hits', [_item('2', 'Song Two')], regionCode: 'world'),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();

      final catalog = source.build(const []);
      expect(catalog.regions, hasLength(1));
      expect(catalog.regions.first, ExploreRegion.world);
    });

    test('maps explicit region codes to countries', () async {
      final gateway = _FakeGateway(
        shelves: [
          _shelf('FR Hits', [_item('1', 'Song One')], regionCode: 'fr'),
          _shelf('US Hits', [_item('2', 'Song Two')], regionCode: 'US'),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();

      final catalog = source.build(const []);
      expect(catalog.regions, contains(ExploreRegion.france));
      expect(catalog.regions, contains(ExploreRegion.country('US')));
    });

    test('build before load returns empty catalog', () {
      final source = HostExploreCatalogSource(_FakeGateway());
      final catalog = source.build(const []);
      expect(catalog.tracks, isEmpty);
      expect(catalog.categories, isEmpty);
    });

    test('detail load methods delegate to gateway', () async {
      final gateway = _FakeGateway();
      final source = HostExploreCatalogSource(gateway);
      expect(await source.loadAlbum('p', 'a'), isNull);
      expect(await source.loadArtist('p', 'a'), isNull);
      expect(await source.loadPlaylist('p', 'a'), isNull);
    });
  });

  // ─── Unit tests: OfflineExploreCatalogSource ──────────────────────────────

  group('OfflineExploreCatalogSource', () {
    test('produces zero-content catalog', () {
      const source = OfflineExploreCatalogSource();
      final catalog = source.build(const []);
      expect(catalog.tracks, isEmpty);
      expect(catalog.categories, isEmpty);
      expect(catalog.regions, isEmpty);
      expect(catalog.discoverCarousel, isEmpty);
      expect(catalog.newAlbums, isEmpty);
      expect(catalog.newSingles, isEmpty);
    });
  });

  // ─── Unit tests: resolveExploreCatalogSource ──────────────────────────────

  group('resolveExploreCatalogSource', () {
    test('active plugin + gateway → HostExploreCatalogSource', () {
      final source = resolveExploreCatalogSource(
        debugLocal: false,
        hasActiveCatalogPlugin: true,
        gateway: _FakeGateway(),
      );
      expect(source, isA<HostExploreCatalogSource>());
    });

    test('active plugin but null gateway → falls through', () {
      final source = resolveExploreCatalogSource(
        debugLocal: false,
        hasActiveCatalogPlugin: true,
        gateway: null,
      );
      expect(source, isNot(isA<HostExploreCatalogSource>()));
    });

    test('no plugin + debug local → LocalDebugExploreSource', () {
      final source = resolveExploreCatalogSource(debugLocal: true, hasActiveCatalogPlugin: false);
      // In debug/test builds useLocalExplore is true.
      expect(source, isA<LocalDebugExploreSource>());
    });

    test('no plugin + no debug → OfflineExploreCatalogSource', () {
      final source = resolveExploreCatalogSource(debugLocal: false, hasActiveCatalogPlugin: false);
      expect(source, isA<OfflineExploreCatalogSource>());
    });
  });

  // ─── Widget tests ──────────────────────────────────────────────────────────

  group('ExploreHub provider attribution', () {
    testWidgets('attributed remote shelves render provider badge', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);

      final gateway = _FakeGateway(
        shelves: [
          _shelf('Chill Hits', [
            _item('1', 'Song One', artworkAsset: 'sillage.jpg'),
            _item('2', 'Song Two', artworkAsset: 'outside.jpg'),
            _item('3', 'Song Three', artworkAsset: 'mauve.jpg'),
          ], providerName: 'Deezer'),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();
      final catalog = source.build(const []);

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: DefaultAssetBundle(
            bundle: ArtworkBundle(),
            child: Scaffold(
              body: ExploreHub.actions(
                scroll: ScrollController(),
                header: 115,
                catalog: catalog,
                rankedGenres: catalog.genreIds,
                actions: TrackActions(
                  current: null,
                  playing: false,
                  play: (_) => () {},
                  favorite: (_) => () {},
                ),
                onOpenCategory: (_) {},
                onOpenMoodsGenres: () {},
                onOpenReleases: () {},
                onOpenCharts: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Provider badge is visible on the Discover section.
      expect(find.text('Deezer'), findsWidgets);
      expect(find.byType(ExploreProviderBadge), findsWidgets);

      // No BackdropFilter anywhere.
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mixed-provider shelves do not render a badge', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);

      // Build a catalog where discover items have different providers.
      final albumA = ExploreAlbum(
        id: 'a1',
        title: 'Album A',
        artist: 'Artist A',
        kind: ExploreAlbumKind.album,
        categoryId: 'cat',
        tracks: [Track(id: 't1', title: 'T1', artist: 'Artist A', liked: false)],
        providerName: 'Deezer',
      );
      final albumB = ExploreAlbum(
        id: 'a2',
        title: 'Album B',
        artist: 'Artist B',
        kind: ExploreAlbumKind.album,
        categoryId: 'cat',
        tracks: [Track(id: 't2', title: 'T2', artist: 'Artist B', liked: false)],
        providerName: 'Qobuz',
      );
      final catalog = ExploreCatalog(
        tracks: [albumA.tracks.first, albumB.tracks.first],
        categories: [
          ExploreCategory(
            id: 'cat',
            kind: ExploreCategoryKind.genre,
            labelKey: 'electro',
            title: 'Electronic',
            tracks: [albumA.tracks.first, albumB.tracks.first],
            highlights: [
              ExploreCurrent.fromAlbum(albumA, providerName: 'Deezer'),
              ExploreCurrent.fromAlbum(albumB, providerName: 'Qobuz'),
            ],
            albums: [albumA, albumB],
            artists: const [],
            relatedCategoryIds: const [],
          ),
        ],
        primaryGenreByTrackId: const {'t1': 'cat', 't2': 'cat'},
        discoverCarousel: [
          ExploreCurrent.fromAlbum(albumA, providerName: 'Deezer'),
          ExploreCurrent.fromAlbum(albumB, providerName: 'Qobuz'),
        ],
        newAlbums: [albumA, albumB],
        newSingles: const [],
        topTracks: const {},
        topAlbums: const {},
        regions: const [ExploreRegion.world],
      );

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: DefaultAssetBundle(
            bundle: ArtworkBundle(),
            child: Scaffold(
              body: ExploreHub.actions(
                scroll: ScrollController(),
                header: 115,
                catalog: catalog,
                rankedGenres: catalog.genreIds,
                actions: TrackActions(
                  current: null,
                  playing: false,
                  play: (_) => () {},
                  favorite: (_) => () {},
                ),
                onOpenCategory: (_) {},
                onOpenMoodsGenres: () {},
                onOpenReleases: () {},
                onOpenCharts: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Mixed providers → no common provider badge.
      expect(find.byType(ExploreProviderBadge), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('ExploreHub offline empty state', () {
    Future<void> pumpOfflineHub(
      WidgetTester tester, {
      required Locale locale,
      required Brightness brightness,
      double scale = 1.0,
      Size size = const Size(360, 640),
      VoidCallback? onOpenSources,
    }) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      const source = OfflineExploreCatalogSource();
      final catalog = source.build(const []);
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
              textScaler: TextScaler.linear(scale),
              devicePixelRatio: 3,
            ),
            child: DefaultAssetBundle(
              bundle: ArtworkBundle(),
              child: Scaffold(
                body: ExploreHub.actions(
                  scroll: ScrollController(),
                  header: 115,
                  catalog: catalog,
                  rankedGenres: const [],
                  actions: TrackActions(
                    current: null,
                    playing: false,
                    play: (_) => () {},
                    favorite: (_) => () {},
                  ),
                  onOpenCategory: (_) {},
                  onOpenMoodsGenres: () {},
                  onOpenReleases: () {},
                  onOpenCharts: () {},
                  onOpenSources: onOpenSources,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('renders EN copy and taps onOpenSources', (tester) async {
      var tapped = false;
      await pumpOfflineHub(
        tester,
        locale: const Locale('en'),
        brightness: Brightness.light,
        onOpenSources: () => tapped = true,
      );

      expect(find.text('No online source enabled'), findsOneWidget);
      expect(
        find.text('No online source enabled — local files stay available in Library.'),
        findsOneWidget,
      );
      expect(find.text('Open Sources & Plugins'), findsOneWidget);

      final button = find.byKey(const ValueKey('explore-open-sources'));
      expect(button, findsOneWidget);
      final size = tester.getSize(button);
      expect(size.height, greaterThanOrEqualTo(48));
      expect(size.width, greaterThanOrEqualTo(48));

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(tapped, isTrue);
      expect(tester.takeException(), isNull);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('renders FR copy and taps onOpenSources', (tester) async {
      var tapped = false;
      await pumpOfflineHub(
        tester,
        locale: const Locale('fr'),
        brightness: Brightness.dark,
        onOpenSources: () => tapped = true,
      );

      expect(find.text('Aucune source en ligne activée'), findsOneWidget);
      expect(
        find.text(
          'Aucune source en ligne activée — vos fichiers locaux restent dans la Bibliothèque.',
        ),
        findsOneWidget,
      );
      expect(find.text('Ouvrir Sources & Plugins'), findsOneWidget);

      final button = find.byKey(const ValueKey('explore-open-sources'));
      expect(button, findsOneWidget);
      final size = tester.getSize(button);
      expect(size.height, greaterThanOrEqualTo(48));

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(tapped, isTrue);
      expect(tester.takeException(), isNull);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('without onOpenSources shows generic empty message', (tester) async {
      await pumpOfflineHub(
        tester,
        locale: const Locale('en'),
        brightness: Brightness.light,
        onOpenSources: null,
      );

      expect(find.text('Nothing to explore yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-open-sources')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('2.0× text scale Zinc EN: no overflow, ≥48dp targets, zero BackdropFilter', (
      tester,
    ) async {
      await pumpOfflineHub(
        tester,
        locale: const Locale('en'),
        brightness: Brightness.light,
        scale: 2.0,
        size: const Size(360, 640),
        onOpenSources: () {},
      );

      expect(find.text('No online source enabled'), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-open-sources')), findsOneWidget);
      final button = find.byKey(const ValueKey('explore-open-sources'));
      final size = tester.getSize(button);
      expect(size.height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
      expect(find.byType(BackdropFilter), findsNothing);

      // No ClipPathLayer (matches existing _expectClean pattern).
      expect(_hasClipPathLayer(tester.binding.renderViews.first.debugLayer), isFalse);
    });

    testWidgets('2.0× text scale Graphite FR: no overflow, ≥48dp targets, zero BackdropFilter', (
      tester,
    ) async {
      await pumpOfflineHub(
        tester,
        locale: const Locale('fr'),
        brightness: Brightness.dark,
        scale: 2.0,
        size: const Size(360, 640),
        onOpenSources: () {},
      );

      expect(find.text('Aucune source en ligne activée'), findsOneWidget);
      expect(find.byKey(const ValueKey('explore-open-sources')), findsOneWidget);
      final button = find.byKey(const ValueKey('explore-open-sources'));
      final size = tester.getSize(button);
      expect(size.height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(_hasClipPathLayer(tester.binding.renderViews.first.debugLayer), isFalse);
    });
  });

  group('ExploreStrings', () {
    testWidgets('provides EN and FR copy', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              final strings = ExploreStrings.of(context);
              expect(strings.offlineTitle, 'No online source enabled');
              expect(
                strings.offlineExplanation,
                'No online source enabled — local files stay available in Library.',
              );
              expect(strings.openSources, 'Open Sources & Plugins');
              expect(strings.providerAttribution('Deezer'), 'Provided by Deezer');
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fr'),
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              final strings = ExploreStrings.of(context);
              expect(strings.offlineTitle, 'Aucune source en ligne activée');
              expect(
                strings.offlineExplanation,
                'Aucune source en ligne activée — vos fichiers locaux restent dans la Bibliothèque.',
              );
              expect(strings.openSources, 'Ouvrir Sources & Plugins');
              expect(strings.providerAttribution('Deezer'), 'Fourni par Deezer');
              return const SizedBox.shrink();
            },
          ),
        ),
      );
    });
  });
}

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
