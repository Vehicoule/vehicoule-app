import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/blood_provider_client.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/host_catalog_gateway.dart';
import 'package:vehicoule/explore/host_catalog_source.dart';

// ---------------------------------------------------------------------------
// Wire-1.2 fixtures (EXPLORE-1.2.md §3–§5 shapes; sanitized snake_case host
// output and raw camelCase wire output are both exercised)
// ---------------------------------------------------------------------------

const _ytm = 'org.vehicoule.ytm';
const _categoryBrowseId = 'FEmusic_moods_and_genres_category';

Map<String, Object?> _exploreJson() => <String, Object?>{
  'plugin_id': _ytm,
  'shelves': <Object?>[
    <String, Object?>{
      'id': 'FEmusic_explore',
      'title': 'Moods & genres',
      'items': <Object?>[],
      'buttons': <Object?>[
        <String, Object?>{
          'label': 'Moods & genres',
          'color_argb': 4278190286,
          'browse_id': 'FEmusic_moods_and_genres',
          'params': 'agIQBA',
        },
      ],
    },
    <String, Object?>{
      'id': 'FEmusic_new_releases',
      'title': 'New releases',
      'items': <Object?>[
        <String, Object?>{
          'provider_id': 'MPREb_new',
          'plugin_id': _ytm,
          'kind': 'album',
          'title': 'Fresh Album',
          'subtitle': 'Album',
          'artwork_asset': 'media:remote:aa',
        },
      ],
      'buttons': <Object?>[],
    },
  ],
};

Map<String, Object?> _moodsGenresJson() => <String, Object?>{
  'plugin_id': _ytm,
  'shelves': <Object?>[
    <String, Object?>{
      'id': 'FEmusic_moods_moods',
      'title': 'Moods',
      'items': <Object?>[],
      'buttons': <Object?>[
        <String, Object?>{
          'label': 'Chill',
          'color_argb': 4278190286,
          'browse_id': _categoryBrowseId,
          'params': 'agIQBA_chill',
        },
        <String, Object?>{
          'label': 'Focus',
          'color_argb': 4294967295,
          'browse_id': _categoryBrowseId,
          'params': 'agIQBA_focus',
        },
      ],
    },
    <String, Object?>{
      'id': 'FEmusic_moods_genres',
      'title': 'Genres',
      'items': <Object?>[],
      'buttons': <Object?>[
        <String, Object?>{
          'label': 'Pop',
          'color_argb': 4278190286,
          'browse_id': _categoryBrowseId,
          'params': 'agIQBA_pop',
        },
        <String, Object?>{'label': 'Rock', 'browse_id': _categoryBrowseId, 'params': 'agIQBA_rock'},
      ],
    },
  ],
};

Map<String, Object?> _moodsGenresFrJson() => <String, Object?>{
  'plugin_id': _ytm,
  'shelves': <Object?>[
    <String, Object?>{
      'title': 'Humeurs',
      'items': <Object?>[],
      'buttons': <Object?>[
        <String, Object?>{
          'label': 'Détente',
          'color_argb': 4278190286,
          'browse_id': _categoryBrowseId,
          'params': 'agIQBA_detente',
        },
      ],
    },
    <String, Object?>{
      'title': 'Genres',
      'items': <Object?>[],
      'buttons': <Object?>[
        <String, Object?>{
          'label': 'Variété',
          'color_argb': 4294967295,
          'browse_id': _categoryBrowseId,
          'params': 'agIQBA_variete',
        },
      ],
    },
  ],
};

Map<String, Object?> _categoryJson() => <String, Object?>{
  'plugin_id': _ytm,
  'title': 'Chill',
  'shelves': <Object?>[
    <String, Object?>{
      'id': 'FEmusic_category_chill',
      'title': 'Chill playlists',
      'items': <Object?>[
        <String, Object?>{
          'provider_id': 'VLPL_chill',
          'plugin_id': _ytm,
          'kind': 'playlist',
          'title': 'Perfect Chill',
          'subtitle': 'Playlist · YouTube Music',
          'artwork_asset': 'media:remote:bb',
        },
      ],
      'buttons': <Object?>[],
    },
  ],
  'continuation': 'cont_token_1',
};

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

/// Minimal [BloodProviderAdapter] fake. `libraryPath == null` forces the
/// direct adapter path in the host fetch helpers (no isolate, no real FFI).
final class _FakeAdapter implements BloodProviderAdapter {
  bool ytmActive = true;
  ProviderHostException? exploreError;
  ProviderHostException? moodsGenresError;
  ProviderHostException? categoryError;
  ProviderCatalogExploreResult exploreResult = const ProviderCatalogExploreResult(
    pluginId: _ytm,
    shelves: [],
  );
  ProviderCatalogMoodsGenresResult moodsGenresResult = const ProviderCatalogMoodsGenresResult(
    pluginId: _ytm,
    shelves: [],
  );
  ProviderCatalogCategoryResult categoryResult = const ProviderCatalogCategoryResult(
    pluginId: _ytm,
    title: '',
    shelves: [],
  );
  final List<String> recordedCategoryParams = <String>[];

  @override
  int get nativeHandle => 0;

  @override
  String? get libraryPath => null;

  @override
  ProviderStatus status() => ProviderStatus(
    liveMode: false,
    plugins: <ProviderPluginStatus>[
      ProviderPluginStatus(
        id: _ytm,
        name: 'YouTube Music',
        version: '1.2.0',
        installed: true,
        active: ytmActive,
        capabilities: const <String>['catalog', 'catalog-explore'],
        cooldownMs: 0,
      ),
    ],
  );

  @override
  void activate(String pluginId) {}

  @override
  void reactivate(String pluginId) {}

  @override
  void deactivate(String pluginId) {}

  @override
  ProviderSearchResult search(
    String pluginId, {
    required String query,
    String? kind = 'tracks',
    int limit = 20,
    String? universe,
    String? locale,
  }) => throw UnimplementedError();

  @override
  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient}) =>
      throw UnimplementedError();

  @override
  ProviderLyricsResult lyrics(
    String pluginId, {
    required String title,
    required String artist,
    List<String>? artists,
    String? album,
    int? durationMs,
    String? isrc,
  }) => throw UnimplementedError();

  @override
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  }) => throw UnimplementedError();

  @override
  ProviderCatalogHomeResult? catalogHome(
    String pluginId, {
    String? universe,
    String? locale,
    String? continuation,
  }) => null;

  @override
  ProviderCatalogAlbumResult? catalogAlbum(
    String pluginId, {
    required String providerId,
    String? locale,
  }) => null;

  @override
  ProviderCatalogArtistResult? catalogArtist(
    String pluginId, {
    required String providerId,
    String? locale,
  }) => null;

  @override
  ProviderCatalogPlaylistResult? catalogPlaylist(
    String pluginId, {
    required String providerId,
    String? locale,
    String? continuation,
  }) => null;

  @override
  ProviderCatalogExploreResult catalogExplore(String pluginId, {String? hl, String? gl}) {
    if (exploreError case final error?) throw error;
    return exploreResult;
  }

  @override
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl}) {
    if (moodsGenresError case final error?) throw error;
    return moodsGenresResult;
  }

  @override
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) {
    recordedCategoryParams.add(params);
    if (categoryError case final error?) throw error;
    return categoryResult;
  }

  @override
  ProviderArtworkBytes? fetchArtwork(String token) => null;

  @override
  bool close() => true;
}

BloodCoreHost _hostWith(_FakeAdapter adapter) => BloodCoreHost(
  transport: CallbackBloodTransport((_) async => const <String>[]),
  sessionId: 7,
  providers: adapter,
  positionTickInterval: null,
);

HostExploreCatalogGateway _v12GatewayOf(BloodCoreHost host) {
  final gateway = host.exploreGateway;
  expect(gateway, isA<HostExploreCatalogGateway>());
  return gateway as HostExploreCatalogGateway;
}

/// Wire-1.2 gateway fake for source-level tests.
final class _FakeV12Gateway implements HostExploreCatalogGateway {
  List<HostCatalogShelf> home = const [];
  List<HostCatalogShelf> explore = const [];
  List<HostCatalogShelf> moodsGenres = const [];
  HostCatalogCategoryPage? categoryPage;
  Object? exploreError;
  Object? moodsGenresError;
  Object? categoryError;
  final List<String> recordedCategoryParams = <String>[];

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async => home;

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) async => null;

  @override
  Future<List<HostCatalogShelf>> loadCatalogExplore() async {
    if (exploreError case final error?) throw error;
    return explore;
  }

  @override
  Future<List<HostCatalogShelf>> loadCatalogMoodsGenres() async {
    if (moodsGenresError case final error?) throw error;
    return moodsGenres;
  }

  @override
  Future<HostCatalogCategoryPage?> loadCatalogCategory(
    String pluginId,
    String params, {
    String? continuation,
  }) async {
    recordedCategoryParams.add(params);
    if (categoryError case final error?) throw error;
    return categoryPage;
  }
}

/// Pre-1.2 gateway fake (Pigeon-mode shape): no [HostExploreCatalogGateway].
final class _FakeLegacyGateway implements HostExploreGateway {
  List<HostCatalogShelf> home = const [];

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async => home;

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) async => null;
}

HostCatalogShelf _navShelf(
  String title,
  List<HostCatalogNavButton> buttons, {
  String pluginId = _ytm,
}) => HostCatalogShelf(
  pluginId: pluginId,
  providerId: 'shelf:$title',
  providerName: 'YouTube Music',
  title: title,
  items: const [],
  buttons: buttons,
);

HostCatalogNavButton _navButton(String label, String params, {int? colorArgb = 4278190286}) =>
    HostCatalogNavButton(
      label: label,
      colorArgb: colorArgb,
      browseId: _categoryBrowseId,
      params: params,
    );

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ProviderCatalog wire-1.2 model parsing', () {
    test('shelf parses camelCase wire buttons with label/colorArgb/browseId/params', () {
      final shelf = ProviderCatalogShelf.fromJson(<String, Object?>{
        'title': 'Moods',
        'items': <Object?>[],
        'buttons': <Object?>[
          <String, Object?>{
            'label': 'Chill',
            'colorArgb': 4278190286,
            'browseId': _categoryBrowseId,
            'params': 'agIQBA_chill',
          },
        ],
      });
      expect(shelf.buttons, hasLength(1));
      final button = shelf.buttons.single;
      expect(button.label, 'Chill');
      expect(button.colorArgb, 4278190286);
      expect(button.browseId, _categoryBrowseId);
      expect(button.params, 'agIQBA_chill');
    });

    test('shelf parses snake_case sanitized buttons', () {
      final shelf = ProviderCatalogShelf.fromJson(<String, Object?>{
        'title': 'Moods',
        'items': <Object?>[],
        'buttons': <Object?>[
          <String, Object?>{
            'label': 'Focus',
            'color_argb': 4294967295,
            'browse_id': _categoryBrowseId,
            'params': 'agIQBA_focus',
          },
        ],
      });
      expect(shelf.buttons.single.colorArgb, 4294967295);
      expect(shelf.buttons.single.browseId, _categoryBrowseId);
    });

    test('shelf without buttons key parses to empty (pre-1.2 tolerance)', () {
      final shelf = ProviderCatalogShelf.fromJson(<String, Object?>{
        'id': 's1',
        'title': 'Quick picks',
        'items': <Object?>[],
      });
      expect(shelf.buttons, isEmpty);
    });

    test('explore result parses shelves with buttons and items', () {
      final result = ProviderCatalogExploreResult.fromJson(_exploreJson());
      expect(result.pluginId, _ytm);
      expect(result.shelves, hasLength(2));
      expect(result.shelves[0].buttons.single.label, 'Moods & genres');
      expect(result.shelves[0].buttons.single.colorArgb, 4278190286);
      expect(result.shelves[1].items.single.kind, 'album');
      expect(result.shelves[1].buttons, isEmpty);
    });

    test('moodsGenres result parses Moods/Genres button shelves', () {
      final result = ProviderCatalogMoodsGenresResult.fromJson(_moodsGenresJson());
      expect(result.shelves, hasLength(2));
      expect(result.shelves[0].title, 'Moods');
      expect(result.shelves[0].buttons.map((b) => b.label), ['Chill', 'Focus']);
      expect(result.shelves[1].title, 'Genres');
      expect(result.shelves[1].buttons.map((b) => b.label), ['Pop', 'Rock']);
      // Button without colorArgb parses with null color.
      expect(result.shelves[1].buttons[1].colorArgb, isNull);
    });

    test('category result parses title/shelves/continuation', () {
      final result = ProviderCatalogCategoryResult.fromJson(_categoryJson());
      expect(result.pluginId, _ytm);
      expect(result.title, 'Chill');
      expect(result.shelves.single.items.single.kind, 'playlist');
      expect(result.continuation, 'cont_token_1');
    });

    test('moodsGenres result parses FR labels (Humeurs/Genres) with colors and params', () {
      final result = ProviderCatalogMoodsGenresResult.fromJson(_moodsGenresFrJson());
      expect(result.shelves.map((s) => s.title), ['Humeurs', 'Genres']);
      expect(result.shelves[0].buttons.single.label, 'Détente');
      expect(result.shelves[0].buttons.single.colorArgb, 4278190286);
      expect(result.shelves[0].buttons.single.params, 'agIQBA_detente');
      expect(result.shelves[1].buttons.single.label, 'Variété');
      expect(result.shelves[1].buttons.single.colorArgb, 4294967295);
    });
  });

  group('BloodExploreGateway wire 1.2', () {
    test('loadCatalogExplore maps real nav buttons onto shelves', () async {
      final adapter = _FakeAdapter()
        ..exploreResult = ProviderCatalogExploreResult.fromJson(_exploreJson());
      final gateway = _v12GatewayOf(_hostWith(adapter));

      final shelves = await gateway.loadCatalogExplore();

      expect(shelves, hasLength(2));
      final hubShelf = shelves[0];
      expect(hubShelf.pluginId, _ytm);
      expect(hubShelf.providerName, 'YouTube Music');
      expect(hubShelf.title, 'Moods & genres');
      // Button-only shelf is kept (not dropped as "empty").
      expect(hubShelf.items, isEmpty);
      expect(hubShelf.buttons, hasLength(1));
      final button = hubShelf.buttons.single;
      expect(button.label, 'Moods & genres');
      expect(button.colorArgb, 4278190286);
      expect(button.browseId, 'FEmusic_moods_and_genres');
      expect(button.params, 'agIQBA');
      // Item shelf still maps items.
      expect(shelves[1].items.single.title, 'Fresh Album');
      expect(shelves[1].items.single.kind, HostCatalogItemKind.album);
    });

    test('loadCatalogMoodsGenres maps Moods/Genres button shelves', () async {
      final adapter = _FakeAdapter()
        ..moodsGenresResult = ProviderCatalogMoodsGenresResult.fromJson(_moodsGenresJson());
      final gateway = _v12GatewayOf(_hostWith(adapter));

      final shelves = await gateway.loadCatalogMoodsGenres();

      expect(shelves.map((s) => s.title), ['Moods', 'Genres']);
      expect(shelves[0].buttons.map((b) => b.label), ['Chill', 'Focus']);
      expect(shelves[0].buttons[0].colorArgb, 4278190286);
      expect(shelves[0].buttons[0].params, 'agIQBA_chill');
      expect(shelves[1].buttons.map((b) => b.label), ['Pop', 'Rock']);
      expect(shelves[1].buttons[1].colorArgb, isNull);
    });

    test('inactive plugin contributes no shelves', () async {
      final adapter = _FakeAdapter()
        ..ytmActive = false
        ..exploreResult = ProviderCatalogExploreResult.fromJson(_exploreJson());
      final gateway = _v12GatewayOf(_hostWith(adapter));
      expect(await gateway.loadCatalogExplore(), isEmpty);
    });

    test('older dylib (unsupported symbol) degrades to empty without throwing', () async {
      final adapter = _FakeAdapter()
        ..exploreError = const ProviderHostException(
          ProviderHostException.unsupported,
          'catalogExplore',
          'vcp_catalog_explore is not exported by this provider host library',
        )
        ..moodsGenresError = const ProviderHostException(
          ProviderHostException.unsupported,
          'catalogMoodsGenres',
          'vcp_catalog_moods_genres is not exported by this provider host library',
        );
      final gateway = _v12GatewayOf(_hostWith(adapter));

      expect(await gateway.loadCatalogExplore(), isEmpty);
      expect(await gateway.loadCatalogMoodsGenres(), isEmpty);
    });

    test('plugin at wire 1.1 (unsupported_format) degrades to empty without throwing', () async {
      final adapter = _FakeAdapter()
        ..exploreError = const ProviderHostException(
          ProviderHostException.unsupported,
          'catalogExplore',
          'unknown method at negotiated version',
          null,
          null,
          'unsupported_format',
        )
        ..moodsGenresError = const ProviderHostException(
          ProviderHostException.hostError,
          'catalogMoodsGenres',
          'unknown method at negotiated version',
          null,
          null,
          'unsupported_format',
        );
      final gateway = _v12GatewayOf(_hostWith(adapter));

      expect(await gateway.loadCatalogExplore(), isEmpty);
      expect(await gateway.loadCatalogMoodsGenres(), isEmpty);
    });

    test('rate_limited surfaces cleanly with typed detail preserved', () async {
      final adapter = _FakeAdapter()
        ..exploreError = const ProviderHostException(
          ProviderHostException.rateLimited,
          'catalogExplore',
          'upstream rate limited',
          'HTTP_429',
          5000,
          'rate_limited',
        );
      final gateway = _v12GatewayOf(_hostWith(adapter));

      try {
        await gateway.loadCatalogExplore();
        fail('expected ProviderHostException');
      } on ProviderHostException catch (e) {
        expect(e.isRateLimited, isTrue);
        expect(e.errorCode, 'rate_limited');
        expect(e.providerCode, 'HTTP_429');
        expect(e.retryAfterMs, 5000);
      }
    });

    test('loadCatalogCategory drills down with params and maps the page', () async {
      final adapter = _FakeAdapter()
        ..categoryResult = ProviderCatalogCategoryResult.fromJson(_categoryJson());
      final gateway = _v12GatewayOf(_hostWith(adapter));

      final page = await gateway.loadCatalogCategory(_ytm, 'agIQBA_chill');

      expect(page, isNotNull);
      expect(page!.pluginId, _ytm);
      expect(page.providerName, 'YouTube Music');
      expect(page.title, 'Chill');
      expect(page.continuation, 'cont_token_1');
      expect(page.shelves.single.items.single.title, 'Perfect Chill');
      expect(page.shelves.single.items.single.kind, HostCatalogItemKind.playlist);
      expect(adapter.recordedCategoryParams, ['agIQBA_chill']);
    });

    test('loadCatalogCategory with empty params returns null without calling adapter', () async {
      final adapter = _FakeAdapter();
      final gateway = _v12GatewayOf(_hostWith(adapter));

      expect(await gateway.loadCatalogCategory(_ytm, ''), isNull);
      expect(adapter.recordedCategoryParams, isEmpty);
    });

    test('loadCatalogCategory unsupported degrades to null', () async {
      final adapter = _FakeAdapter()
        ..categoryError = const ProviderHostException(
          ProviderHostException.unsupported,
          'catalogCategory',
          'vcp_catalog_category is not exported by this provider host library',
        );
      final gateway = _v12GatewayOf(_hostWith(adapter));

      expect(await gateway.loadCatalogCategory(_ytm, 'agIQBA_chill'), isNull);
    });

    test('loadCatalogCategory BROWSE_TOO_LARGE surfaces with providerCode preserved', () async {
      final adapter = _FakeAdapter()
        ..categoryError = const ProviderHostException(
          ProviderHostException.hostError,
          'catalogCategory',
          'browse response exceeded the 1 MiB plugin cap',
          'BROWSE_TOO_LARGE',
          null,
          'transient',
        );
      final gateway = _v12GatewayOf(_hostWith(adapter));

      try {
        await gateway.loadCatalogCategory(_ytm, 'agIQBA_chill');
        fail('expected ProviderHostException');
      } on ProviderHostException catch (e) {
        expect(e.errorCode, 'transient');
        expect(e.providerCode, 'BROWSE_TOO_LARGE');
      }
    });

    test('loadCatalogCategory rate_limited surfaces cleanly', () async {
      final adapter = _FakeAdapter()
        ..categoryError = const ProviderHostException(
          ProviderHostException.rateLimited,
          'catalogCategory',
          'upstream rate limited',
          'HTTP_429',
          3000,
          'rate_limited',
        );
      final gateway = _v12GatewayOf(_hostWith(adapter));

      try {
        await gateway.loadCatalogCategory(_ytm, 'agIQBA_chill');
        fail('expected ProviderHostException');
      } on ProviderHostException catch (e) {
        expect(e.isRateLimited, isTrue);
        expect(e.retryAfterMs, 3000);
      }
    });
  });

  group('HostExploreCatalogSource nav-button categories', () {
    test('real explore + moodsGenres buttons become authentic EN mood/genre categories', () async {
      final gateway = _FakeV12Gateway()
        ..explore = [
          _navShelf('Moods & genres', [
            const HostCatalogNavButton(
              label: 'Moods & genres',
              colorArgb: 4278190286,
              browseId: 'FEmusic_moods_and_genres',
              params: 'agIQBA',
            ),
          ]),
        ]
        ..moodsGenres = [
          _navShelf('Moods', [
            _navButton('Chill', 'agIQBA_chill'),
            _navButton('Focus', 'agIQBA_focus', colorArgb: 4294967295),
          ]),
          _navShelf('Genres', [
            _navButton('Pop', 'agIQBA_pop'),
            _navButton('Rock', 'agIQBA_rock', colorArgb: null),
          ]),
        ];
      final source = HostExploreCatalogSource(gateway);

      await source.load();
      expect(source.lastError, isNull);
      final catalog = source.build(const []);

      final moods = catalog.categories.where((c) => c.kind == ExploreCategoryKind.mood).toList();
      final genres = catalog.categories.where((c) => c.kind == ExploreCategoryKind.genre).toList();

      // Hub button ("Moods & genres") is NOT turned into a fake category.
      expect(catalog.categories.any((c) => c.title == 'Moods & genres'), isFalse);

      expect(moods.map((c) => c.title), ['Chill', 'Focus']);
      final chill = moods[0];
      expect(chill.colorArgb, 4278190286);
      expect(chill.browseId, _categoryBrowseId);
      expect(chill.params, 'agIQBA_chill');
      expect(chill.pluginId, _ytm);
      expect(chill.providerName, 'YouTube Music');
      expect(chill.hasDrillDown, isTrue);
      expect(chill.hasContent, isTrue);
      expect(chill.moodIcon, ExploreMoodIcon.chill);
      expect(moods[1].colorArgb, 4294967295);
      expect(moods[1].moodIcon, ExploreMoodIcon.focus);

      expect(genres.map((c) => c.title), ['Pop', 'Rock']);
      expect(genres[0].colorArgb, 4278190286);
      expect(genres[0].params, 'agIQBA_pop');
      expect(genres[0].moodIcon, isNull);
      expect(genres[1].colorArgb, isNull);
      expect(genres[1].hasDrillDown, isTrue);
    });

    test('FR shelf titles and labels classify into authentic categories', () async {
      final gateway = _FakeV12Gateway()
        ..moodsGenres = [
          _navShelf('Humeurs', [_navButton('Détente', 'agIQBA_detente')]),
          _navShelf('Genres', [_navButton('Variété', 'agIQBA_variete', colorArgb: 4294967295)]),
        ];
      final source = HostExploreCatalogSource(gateway);

      await source.load();
      final catalog = source.build(const []);

      final moods = catalog.categories.where((c) => c.kind == ExploreCategoryKind.mood).toList();
      final genres = catalog.categories.where((c) => c.kind == ExploreCategoryKind.genre).toList();
      expect(moods.map((c) => c.title), ['Détente']);
      expect(moods.single.colorArgb, 4278190286);
      expect(moods.single.params, 'agIQBA_detente');
      expect(genres.map((c) => c.title), ['Variété']);
      expect(genres.single.colorArgb, 4294967295);
    });

    test('ambiguous shelf with unclassifiable button label yields zero fake categories', () async {
      final gateway = _FakeV12Gateway()
        ..explore = [
          _navShelf('Featured picks', [
            _navButton('Special Mix', 'agIQBA_mix'),
            const HostCatalogNavButton(
              label: 'Moods & genres',
              browseId: 'FEmusic_moods_and_genres',
              params: 'agIQBA',
            ),
          ]),
        ];
      final source = HostExploreCatalogSource(gateway);

      await source.load();
      final catalog = source.build(const []);

      expect(catalog.categories, isEmpty);
    });

    test('button without params still builds a category but without drill-down', () async {
      final gateway = _FakeV12Gateway()
        ..moodsGenres = [
          _navShelf('Moods', [
            const HostCatalogNavButton(
              label: 'Chill',
              colorArgb: 4278190286,
              browseId: _categoryBrowseId,
            ),
          ]),
        ];
      final source = HostExploreCatalogSource(gateway);

      await source.load();
      final catalog = source.build(const []);

      final chill = catalog.categories.single;
      expect(chill.title, 'Chill');
      expect(chill.kind, ExploreCategoryKind.mood);
      expect(chill.colorArgb, 4278190286);
      expect(chill.hasDrillDown, isFalse);
      expect(chill.hasContent, isFalse);
    });

    test(
      'legacy gateway (no wire-1.2 extension) loads home content with zero nav categories',
      () async {
        final gateway = _FakeLegacyGateway()
          ..home = [
            HostCatalogShelf(
              pluginId: _ytm,
              providerId: 'shelf:home',
              providerName: 'YouTube Music',
              title: 'Quick picks',
              items: [
                const HostCatalogItem(
                  pluginId: _ytm,
                  providerId: 'track_1',
                  providerName: 'YouTube Music',
                  title: 'Song One',
                  kind: HostCatalogItemKind.track,
                  subtitle: 'Artist One',
                ),
              ],
            ),
          ];
        final source = HostExploreCatalogSource(gateway);

        await source.load();
        expect(source.lastError, isNull);
        final catalog = source.build(const []);

        // Existing home item processing is untouched.
        expect(catalog.tracks.map((t) => t.title), ['Song One']);
        // No wire-1.2 gateway → no nav-button categories, no crash.
        expect(catalog.categories.where((c) => c.id.startsWith('host-nav-')), isEmpty);
        expect(await source.loadCategory(_ytm, 'agIQBA_chill'), isNull);
      },
    );

    test(
      'full stack: older plugin/dylib (unsupported) → graceful empty, zero fake categories',
      () async {
        final adapter = _FakeAdapter()
          ..exploreError = const ProviderHostException(
            ProviderHostException.unsupported,
            'catalogExplore',
            'vcp_catalog_explore is not exported by this provider host library',
          )
          ..moodsGenresError = const ProviderHostException(
            ProviderHostException.unsupported,
            'catalogMoodsGenres',
            'vcp_catalog_moods_genres is not exported by this provider host library',
          );
        final host = _hostWith(adapter);
        final source = HostExploreCatalogSource(host.exploreGateway);

        await source.load();

        expect(source.lastError, isNull);
        final catalog = source.build(const []);
        expect(catalog.categories, isEmpty);
        expect(catalog.tracks, isEmpty);
      },
    );

    test('full stack: rate_limited on explore surfaces via lastError without crashing', () async {
      final adapter = _FakeAdapter()
        ..exploreError = const ProviderHostException(
          ProviderHostException.rateLimited,
          'catalogExplore',
          'upstream rate limited',
          'HTTP_429',
          5000,
          'rate_limited',
        );
      final host = _hostWith(adapter);
      final source = HostExploreCatalogSource(host.exploreGateway);

      await source.load();

      expect(source.lastError, isA<ProviderHostException>());
      final error = source.lastError! as ProviderHostException;
      expect(error.isRateLimited, isTrue);
      expect(error.providerCode, 'HTTP_429');
      expect(error.retryAfterMs, 5000);
      // Empty catalog, no fake content, no crash.
      final catalog = source.build(const []);
      expect(catalog.categories, isEmpty);
      expect(catalog.tracks, isEmpty);
    });
  });

  group('HostExploreCatalogSource.loadCategory drill-down', () {
    test('successful drill-down returns the category page', () async {
      final gateway = _FakeV12Gateway()
        ..categoryPage = const HostCatalogCategoryPage(
          pluginId: _ytm,
          providerName: 'YouTube Music',
          title: 'Chill',
          shelves: [],
          continuation: 'cont_token_1',
        );
      final source = HostExploreCatalogSource(gateway);

      final page = await source.loadCategory(_ytm, 'agIQBA_chill');

      expect(page, isNotNull);
      expect(page!.title, 'Chill');
      expect(page.continuation, 'cont_token_1');
      expect(gateway.recordedCategoryParams, ['agIQBA_chill']);
      expect(source.lastCategoryError, isNull);
    });

    test('BROWSE_TOO_LARGE is captured cleanly (null page + lastCategoryError)', () async {
      final gateway = _FakeV12Gateway()
        ..categoryError = const ProviderHostException(
          ProviderHostException.hostError,
          'catalogCategory',
          'browse response exceeded the 1 MiB plugin cap',
          'BROWSE_TOO_LARGE',
          null,
          'transient',
        );
      final source = HostExploreCatalogSource(gateway);

      final page = await source.loadCategory(_ytm, 'agIQBA_chill');

      expect(page, isNull);
      expect(source.lastCategoryError, isA<ProviderHostException>());
      final error = source.lastCategoryError! as ProviderHostException;
      expect(error.providerCode, 'BROWSE_TOO_LARGE');
      expect(error.errorCode, 'transient');
    });

    test('rate_limited is captured cleanly (null page + lastCategoryError)', () async {
      final gateway = _FakeV12Gateway()
        ..categoryError = const ProviderHostException(
          ProviderHostException.rateLimited,
          'catalogCategory',
          'upstream rate limited',
          'HTTP_429',
          3000,
          'rate_limited',
        );
      final source = HostExploreCatalogSource(gateway);

      final page = await source.loadCategory(_ytm, 'agIQBA_chill');

      expect(page, isNull);
      final error = source.lastCategoryError! as ProviderHostException;
      expect(error.isRateLimited, isTrue);
      expect(error.retryAfterMs, 3000);
    });

    test('empty params returns null without calling the gateway', () async {
      final gateway = _FakeV12Gateway();
      final source = HostExploreCatalogSource(gateway);

      expect(await source.loadCategory(_ytm, ''), isNull);
      expect(gateway.recordedCategoryParams, isEmpty);
    });

    test('unsupported category drill-down returns null cleanly', () async {
      final gateway = _FakeV12Gateway()..categoryPage = null;
      final source = HostExploreCatalogSource(gateway);

      expect(await source.loadCategory(_ytm, 'agIQBA_chill'), isNull);
      expect(source.lastCategoryError, isNull);
    });
  });
}
