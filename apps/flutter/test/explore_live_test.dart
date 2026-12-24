import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/explore_hub.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/explore_repository.dart';
import 'package:vehicoule/explore/explore_strings.dart';
import 'package:vehicoule/explore/host_catalog_gateway.dart';
import 'package:vehicoule/explore/host_catalog_source.dart';
import 'package:vehicoule/music/media_collection.dart';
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
  HostCatalogItemKind kind = HostCatalogItemKind.track,
}) => HostCatalogItem(
  pluginId: pluginId,
  providerId: providerId,
  providerName: providerName,
  title: title,
  kind: kind,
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

    test(
      'discover avoids shelf 0 hero duplication and newAlbums puts albums before playlists',
      () async {
        final gateway = _FakeGateway(
          shelves: [
            _shelf('A sweet winter...', [
              _item(
                'w1',
                'Winter Laziness',
                providerId: 'pl-w1',
                kind: HostCatalogItemKind.playlist,
              ),
              _item(
                'w2',
                'Mellow Pop Classics',
                providerId: 'pl-w2',
                kind: HostCatalogItemKind.playlist,
              ),
            ]),
            _shelf('Song mixes', [
              _item('m1', 'Song mix 1', providerId: 'pl-m1', kind: HostCatalogItemKind.playlist),
              _item('m2', 'Song mix 2', providerId: 'pl-m2', kind: HostCatalogItemKind.playlist),
            ]),
            _shelf('All hits', [
              _item('h1', 'Hit album', providerId: 'al-h1', kind: HostCatalogItemKind.album),
            ]),
          ],
        );
        final source = HostExploreCatalogSource(gateway);
        await source.load();

        final catalog = source.build(const []);

        // Discover avoids duplicating Home's shelf 0 item 0 ('Winter Laziness').
        expect(catalog.discoverCarousel.map((c) => c.title), ['Song mix 1', 'Song mix 2']);
        // New albums places actual album items ahead of playlists and stays disjoint from Discover.
        expect(catalog.newAlbums.map((a) => a.title), [
          'Hit album',
          'Winter Laziness',
          'Mellow Pop Classics',
        ]);
        final discoverIds = catalog.discoverCarousel.map((c) => c.albumId).toSet();
        expect(catalog.newAlbums.any((a) => discoverIds.contains(a.id)), isFalse);
      },
    );

    test('newAlbums falls back to first shelf when no other collections exist', () async {
      final gateway = _FakeGateway(
        shelves: [
          _shelf('A sweet winter...', [
            _item('w1', 'Winter Laziness', providerId: 'pl-w1', kind: HostCatalogItemKind.playlist),
            _item(
              'w2',
              'Mellow Pop Classics',
              providerId: 'pl-w2',
              kind: HostCatalogItemKind.playlist,
            ),
          ]),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();

      final catalog = source.build(const []);

      expect(catalog.discoverCarousel, hasLength(2));
      expect(catalog.newAlbums.map((a) => a.title), ['Winter Laziness', 'Mellow Pop Classics']);
    });

    test('track shelf plus album shelf keeps refs separate and newAlbums clean', () async {
      // Mirrors m3_live_ux_regression_test's HostExploreCatalogSource scene:
      // a track-only first shelf feeding Discover, then an album shelf whose
      // collection items must lead newAlbums without discover duplication.
      final gateway = _FakeGateway(
        shelves: [
          _shelf(
            'Quick picks',
            [
              _item(
                'tr-1',
                'One More Time',
                pluginId: 'org.vehicoule.ytm',
                providerId: 'tr-1',
                providerName: 'YouTube Music',
                subtitle: 'Daft Punk',
              ),
            ],
            pluginId: 'org.vehicoule.ytm',
            providerId: 's-tracks',
            providerName: 'YouTube Music',
          ),
          _shelf(
            'Albums',
            [
              _item(
                'al-1',
                'Discovery',
                pluginId: 'org.vehicoule.ytm',
                providerId: 'al-1',
                providerName: 'YouTube Music',
                subtitle: 'Daft Punk',
                kind: HostCatalogItemKind.album,
              ),
            ],
            pluginId: 'org.vehicoule.ytm',
            providerId: 's-albums',
            providerName: 'YouTube Music',
          ),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();

      final catalog = source.build(const []);

      expect(source.remoteRefForTrack('org.vehicoule.ytm:tr-1'), isNotNull);
      expect(source.remoteRefForCollection('org.vehicoule.ytm:tr-1'), isNull);
      expect(source.remoteRefForTrack('org.vehicoule.ytm:al-1'), isNull);
      expect(
        source.remoteRefForCollection('org.vehicoule.ytm:al-1')?.kind,
        HostCatalogItemKind.album,
      );
      expect(catalog.topTracks[ExploreRegion.world], hasLength(1));
      expect(catalog.newAlbums.map((a) => a.title), ['Discovery']);
    });

    test('discover badges follow shelf title semantics, never arbitrary cycling', () async {
      Future<ExploreCatalog> buildFor(String shelfTitle) async {
        final source = HostExploreCatalogSource(
          _FakeGateway(
            shelves: [
              _shelf(shelfTitle, [
                _item('a', 'One', providerId: 'p1'),
                _item('b', 'Two', providerId: 'p2'),
                _item('c', 'Three', providerId: 'p3'),
              ]),
            ],
          ),
        );
        await source.load();
        return source.build(const []);
      }

      // Every card from one shelf shares one coherent badge.
      final winter = await buildFor('A sweet winter...');
      expect(winter.discoverCarousel, hasLength(3));
      expect(winter.discoverCarousel.map((c) => c.badge).toSet(), {ExploreBadge.curated});

      expect((await buildFor('Song mixes')).discoverCarousel.first.badge, ExploreBadge.curated);
      expect((await buildFor('All hits')).discoverCarousel.first.badge, ExploreBadge.trending);
      expect(
        (await buildFor("Today's biggest hits")).discoverCarousel.first.badge,
        ExploreBadge.trending,
      );
      expect((await buildFor('Chill Hits')).discoverCarousel.first.badge, ExploreBadge.trending);
      expect(
        (await buildFor('New releases')).discoverCarousel.first.badge,
        ExploreBadge.newRelease,
      );
      expect((await buildFor('Nouveautés')).discoverCarousel.first.badge, ExploreBadge.newRelease);
      expect(
        (await buildFor('French Touch Essentials')).discoverCarousel.first.badge,
        ExploreBadge.essential,
      );
    });

    test('classifies mood/moment shelves (EN + FR) with coherent icons', () async {
      Future<ExploreCategory> categoryFor(String shelfTitle) async {
        final source = HostExploreCatalogSource(
          _FakeGateway(
            shelves: [
              _shelf(shelfTitle, [_item('a', 'One', providerId: 'p1')]),
            ],
          ),
        );
        await source.load();
        return source.build(const []).categories.single;
      }

      final moodCases = <(String, ExploreMoodIcon)>[
        ('A sweet winter...', ExploreMoodIcon.chill),
        ('Winter', ExploreMoodIcon.chill),
        ('Chill Hits', ExploreMoodIcon.chill),
        ('Relax', ExploreMoodIcon.chill),
        ('Calm', ExploreMoodIcon.chill),
        ('Sweet', ExploreMoodIcon.chill),
        ('Sad', ExploreMoodIcon.chill),
        ('Focus', ExploreMoodIcon.focus),
        ('Study', ExploreMoodIcon.focus),
        ('Concentration', ExploreMoodIcon.focus),
        ('Workout', ExploreMoodIcon.workout),
        ('Gym', ExploreMoodIcon.workout),
        ('Sport', ExploreMoodIcon.workout),
        ('Sleep', ExploreMoodIcon.sleep),
        ('Party', ExploreMoodIcon.party),
        ('Energy', ExploreMoodIcon.energy),
        ('Commute', ExploreMoodIcon.commute),
        ('Romance', ExploreMoodIcon.feelGood),
        ('Happy', ExploreMoodIcon.feelGood),
        ('Summer', ExploreMoodIcon.feelGood),
        ('Mood', ExploreMoodIcon.feelGood),
        ('Feel', ExploreMoodIcon.feelGood),
        ('Hiver', ExploreMoodIcon.chill),
        ('Détente', ExploreMoodIcon.chill),
        ('Calme', ExploreMoodIcon.chill),
        ('Douceur', ExploreMoodIcon.chill),
        ('Travail', ExploreMoodIcon.focus),
        ('Fête', ExploreMoodIcon.party),
        ('Soirée', ExploreMoodIcon.party),
        ('Énergie', ExploreMoodIcon.energy),
        ('Été', ExploreMoodIcon.feelGood),
      ];
      for (final (title, icon) in moodCases) {
        final category = await categoryFor(title);
        expect(category.kind, ExploreCategoryKind.mood, reason: title);
        expect(category.moodIcon, icon, reason: title);
      }

      // Genuine genre shelves stay genres with no mood icon.
      for (final title in ['Rock', 'Jazz', 'Hip-Hop', 'Electronic', 'Pop', 'French Rap', 'R&B']) {
        final category = await categoryFor(title);
        expect(category.kind, ExploreCategoryKind.genre, reason: title);
        expect(category.moodIcon, isNull, reason: title);
      }

      // Single generic shelves are omitted from Genres (no lone generic tile)
      // while still populating discoverCarousel / topTracks / newAlbums.
      for (final title in [
        'All hits',
        'Song mixes',
        "Today's biggest hits",
        'Albums',
        'Quick picks',
      ]) {
        final source = HostExploreCatalogSource(
          _FakeGateway(
            shelves: [
              _shelf(title, [_item('a', 'One', providerId: 'p1')]),
            ],
          ),
        );
        await source.load();
        final catalog = source.build(const []);
        expect(catalog.categories, isEmpty, reason: title);
        expect(catalog.discoverCarousel, isNotEmpty, reason: title);
        expect(catalog.tracks, isNotEmpty, reason: title);
      }
    });

    test(
      'keeps only genuine genre shelves in Genres when present alongside generic shelves',
      () async {
        final source = HostExploreCatalogSource(
          _FakeGateway(
            shelves: [
              _shelf('Quick picks', [_item('t1', 'Song 1', providerId: 't1')]),
              _shelf("Today's biggest hits", [
                _item('h1', 'Hit 1', providerId: 'h1', kind: HostCatalogItemKind.playlist),
                _item('h2', 'Hit 2', providerId: 'h2', kind: HostCatalogItemKind.playlist),
              ]),
              _shelf('French Rap', [
                _item('r1', 'Rap Album', providerId: 'al-r1', kind: HostCatalogItemKind.album),
              ]),
              _shelf('Electronic', [
                _item('e1', 'Electro Album', providerId: 'al-e1', kind: HostCatalogItemKind.album),
              ]),
            ],
          ),
        );
        await source.load();
        final catalog = source.build(const []);

        expect(catalog.categories.map((c) => c.title), ['French Rap', 'Electronic']);
        expect(catalog.discoverCarousel.map((c) => c.title), ['Hit 1', 'Hit 2']);
        expect(catalog.topTracks[ExploreRegion.world]?.map((e) => e.track.title), ['Song 1']);
      },
    );

    test('non-genre shelves are NOT labeled as genres when no genuine genres exist', () async {
      final source = HostExploreCatalogSource(
        _FakeGateway(
          shelves: [
            _shelf('Quick picks', [_item('t1', 'Track 1', providerId: 't1')]),
            _shelf('Song mixes', [
              _item('m1', 'Mix 1', providerId: 'pl-m1', kind: HostCatalogItemKind.playlist),
            ]),
            _shelf('Trending community playlists', [
              _item('c1', 'Comm 1', providerId: 'pl-c1', kind: HostCatalogItemKind.playlist),
            ]),
            _shelf('Fresh drops', [
              _item('f1', 'Drop 1', providerId: 'al-f1', kind: HostCatalogItemKind.album),
            ]),
          ],
        ),
      );
      await source.load();
      final catalog = source.build(const []);

      // No genuine genre shelves -> Genres stays empty. Non-genre shelves
      // (Quick picks, Song mixes, etc.) are never disguised as genres.
      expect(catalog.categories, isEmpty);

      // ...but they still surface in Discover, Trending, and New albums.
      expect(catalog.discoverCarousel, isNotEmpty);
      expect(catalog.tracks, isNotEmpty);
      expect(catalog.newAlbums, isNotEmpty);
    });

    test(
      'artistName never falls back to providerName when subtitle is null or matches providerName',
      () async {
        final source = HostExploreCatalogSource(
          _FakeGateway(
            shelves: [
              _shelf(
                'Pop',
                [
                  const HostCatalogItem(
                    pluginId: 'org.vehicoule.ytm',
                    providerId: 'pl-1',
                    providerName: 'YouTube Music',
                    title: 'Pop Mix',
                    kind: HostCatalogItemKind.playlist,
                    subtitle: 'YouTube Music',
                  ),
                  const HostCatalogItem(
                    pluginId: 'org.vehicoule.ytm',
                    providerId: 'tr-1',
                    providerName: 'YouTube Music',
                    title: 'Track Without Artist',
                    kind: HostCatalogItemKind.track,
                    subtitle: null,
                  ),
                ],
                pluginId: 'org.vehicoule.ytm',
                providerName: 'YouTube Music',
              ),
            ],
          ),
        );
        await source.load();
        final catalog = source.build(const []);

        expect(catalog.discoverCarousel.first.subtitle, isEmpty);
        expect(catalog.tracks.single.artist, isEmpty);
        expect(catalog.categories.single.providerName, 'YouTube Music');
      },
    );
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

  group('ExploreHub provider-free surface', () {
    testWidgets('attributed remote shelves omit visible provider badges and names', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);

      final gateway = _FakeGateway(
        shelves: [
          _shelf('Chill Hits', [
            _item('1', 'Song One', subtitle: 'Deezer', artworkAsset: 'sillage.jpg'),
            _item('2', 'Song Two', subtitle: 'Artist Two', artworkAsset: 'outside.jpg'),
            _item('3', 'Song Three', subtitle: 'Deezer', artworkAsset: 'mauve.jpg'),
          ], providerName: 'Deezer'),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();
      final catalog = source.build(const []);

      // Attribution stays on the data model for diagnostics/routing...
      expect(catalog.discoverCarousel.first.providerName, 'Deezer');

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

      // ...but zero provider badges or provider names appear visually.
      expect(find.text('Deezer'), findsNothing);
      expect(find.byType(ExploreProviderBadge), findsNothing);
      expect(find.text('Song One'), findsWidgets);

      // No BackdropFilter anywhere.
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mixed-provider shelves do not render a badge or provider text', (tester) async {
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

      expect(find.byType(ExploreProviderBadge), findsNothing);
      expect(find.text('Deezer'), findsNothing);
      expect(find.text('Qobuz'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('ExploreHub M2 heading layout', () {
    Future<void> pumpHostHub(
      WidgetTester tester, {
      required Locale locale,
      required double scale,
    }) async {
      await tester.binding.setSurfaceSize(const Size(360, 10000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);

      // Live-provider shape: mood shelf up front, then collection shelves,
      // chart tracks, and a genuine genre shelf, all from one provider with
      // provider-echo subtitles.
      final gateway = _FakeGateway(
        shelves: [
          _shelf('A sweet winter...', [
            _item(
              'w1',
              'Winter Laziness',
              subtitle: 'YouTube Music',
              providerId: 'pl-w1',
              providerName: 'YouTube Music',
              kind: HostCatalogItemKind.playlist,
              artworkAsset: 'sillage.jpg',
            ),
            _item(
              'w2',
              'Mellow Pop Classics',
              subtitle: 'YouTube Music',
              providerId: 'pl-w2',
              providerName: 'YouTube Music',
              kind: HostCatalogItemKind.playlist,
              artworkAsset: 'outside.jpg',
            ),
          ], providerName: 'YouTube Music'),
          _shelf('Song mixes', [
            _item(
              'm1',
              'Song mix 1',
              subtitle: 'YouTube Music',
              providerId: 'pl-m1',
              providerName: 'YouTube Music',
              kind: HostCatalogItemKind.playlist,
            ),
            _item(
              'm2',
              'Song mix 2',
              subtitle: 'YouTube Music',
              providerId: 'pl-m2',
              providerName: 'YouTube Music',
              kind: HostCatalogItemKind.playlist,
            ),
          ], providerName: 'YouTube Music'),
          _shelf("Today's biggest hits", [
            _item('h1', 'Hit One', providerId: 'tr-h1', providerName: 'YouTube Music'),
            _item('h2', 'Hit Two', providerId: 'tr-h2', providerName: 'YouTube Music'),
          ], providerName: 'YouTube Music'),
          _shelf('Fresh drops', [
            _item(
              'n1',
              'Fresh album',
              subtitle: 'Luna',
              providerId: 'al-n1',
              providerName: 'YouTube Music',
              kind: HostCatalogItemKind.album,
              artworkAsset: 'mauve.jpg',
            ),
          ], providerName: 'YouTube Music'),
          _shelf('Pop', [
            _item(
              'p1',
              'Pop Album',
              subtitle: 'Luna',
              providerId: 'al-p1',
              providerName: 'YouTube Music',
              kind: HostCatalogItemKind.album,
            ),
          ], providerName: 'YouTube Music'),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();
      final catalog = source.build(const []);

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(Brightness.light),
          locale: locale,
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(360, 10000),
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
                  onOpenAlbum: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> expectCleanHeadings(WidgetTester tester, double scale, Locale locale) async {
      final reason = 'scale $scale, locale $locale';
      final headings = tester
          .widgetList<SliverFeedHeading>(find.byType(SliverFeedHeading))
          .toList();
      // Discover, Moods & moments, New albums & singles, Genres, Trending.
      expect(headings, hasLength(5), reason: reason);

      // Zero visible provider badges or provider names anywhere on Explore.
      expect(find.byType(ExploreProviderBadge), findsNothing, reason: reason);
      expect(find.textContaining('YouTube Music'), findsNothing, reason: reason);

      for (final heading in headings) {
        final headingFinder = find.byWidget(heading);
        final titleFinder = find.descendant(of: headingFinder, matching: find.text(heading.title));
        expect(titleFinder, findsOneWidget, reason: '${heading.title} ($reason)');
        final titleRect = tester.getRect(titleFinder);
        expect(titleRect.right, lessThanOrEqualTo(360.0), reason: '${heading.title} ($reason)');

        // M2 SliverFeedHeading keeps every heading untruncated at 1.0x EN/FR and
        // 2.0x EN; at 2.0x FR on 360dp only headings without an action arrow have
        // full-row width while action headings wrap cleanly within 2 lines.
        if (scale <= 1.0 || locale.languageCode == 'en' || heading.onAction == null) {
          final paragraph = tester.renderObject<RenderParagraph>(titleFinder);
          expect(
            paragraph.didExceedMaxLines,
            isFalse,
            reason: '${heading.title} truncated ($reason)',
          );
        }
      }

      // ≥ 48 dp action targets survive at all text scales.
      final action = find.byKey(const ValueKey('explore-see-all-releases'));
      expect(action, findsOneWidget, reason: reason);
      final actionSize = tester.getSize(action);
      expect(actionSize.height, greaterThanOrEqualTo(48), reason: reason);
      expect(actionSize.width, greaterThanOrEqualTo(48), reason: reason);

      expect(find.byType(BackdropFilter), findsNothing, reason: reason);
      expect(tester.takeException(), isNull, reason: reason);
    }

    testWidgets('1.0x EN on 360dp: M2 headings untruncated, zero provider badges', (tester) async {
      await pumpHostHub(tester, locale: const Locale('en'), scale: 1.0);
      await expectCleanHeadings(tester, 1.0, const Locale('en'));
    });

    testWidgets('1.0x FR on 360dp: M2 headings untruncated, zero provider badges', (tester) async {
      await pumpHostHub(tester, locale: const Locale('fr'), scale: 1.0);
      await expectCleanHeadings(tester, 1.0, const Locale('fr'));
    });

    testWidgets('2.0x EN on 360dp: M2 headings untruncated, zero provider badges', (tester) async {
      await pumpHostHub(tester, locale: const Locale('en'), scale: 2.0);
      await expectCleanHeadings(tester, 2.0, const Locale('en'));
    });

    testWidgets('2.0x FR on 360dp: M2 headings untruncated, zero provider badges', (tester) async {
      await pumpHostHub(tester, locale: const Locale('fr'), scale: 2.0);
      await expectCleanHeadings(tester, 2.0, const Locale('fr'));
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
