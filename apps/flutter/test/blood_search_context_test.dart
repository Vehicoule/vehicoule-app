import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/blood_provider_client.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/search/search_models.dart';

// -----------------------------------------------------------------------------
// Dedicated tests for the _BloodSearchBackend search context and the
// timeout/offline/noProvider vs zero-hits problem distinction.

List<String>? _contextForTrack(BloodCoreHost host, String trackId) =>
    (host.searchBackend as SearchPlaybackContext).contextForTrack(trackId);

// Fixtures
// -----------------------------------------------------------------------------

const List<BloodTrackMeta> _catalog = <BloodTrackMeta>[
  BloodTrackMeta(
    id: '1',
    title: 'Alpha One',
    artist: 'Artist A',
    album: 'Album A',
    albumId: 'album:a',
    artistId: 'artist:a',
    durationMs: 1000,
  ),
  BloodTrackMeta(
    id: '2',
    title: 'Alpha Two',
    artist: 'Artist A',
    album: 'Album A',
    albumId: 'album:a',
    artistId: 'artist:a',
    durationMs: 1000,
  ),
  BloodTrackMeta(
    id: '3',
    title: 'Beta Three',
    artist: 'Artist B',
    album: 'Album B',
    albumId: 'album:b',
    artistId: 'artist:b',
    durationMs: 1000,
  ),
  BloodTrackMeta(
    id: '4',
    title: 'Gamma Four',
    artist: 'Artist B',
    album: 'Album B',
    albumId: 'album:b',
    artistId: 'artist:b',
    durationMs: 1000,
  ),
];

List<BloodTrackMeta> _songCatalog(int count) => <BloodTrackMeta>[
  for (var i = 0; i < count; i++)
    BloodTrackMeta(
      id: '${i + 1}',
      title: 'Song $i',
      artist: 'Common Artist',
      album: 'Common Album',
      albumId: 'album:common',
      artistId: 'artist:common',
      durationMs: 1000,
    ),
];

BloodCoreHost _buildHost({List<BloodTrackMeta>? seedCatalog, BloodProviderAdapter? providers}) =>
    BloodCoreHost(
      transport: CallbackBloodTransport((_) async => const <String>[]),
      sessionId: 101,
      providers: providers,
      audioBridge: NoopBloodAudioBridge(),
      seedCatalog: seedCatalog,
      positionTickInterval: null,
    );

ProviderPluginStatus _plugin(
  String id,
  String name, {
  bool active = true,
  List<String> capabilities = const <String>['search'],
}) => ProviderPluginStatus(
  id: id,
  name: name,
  version: '1.0.0',
  installed: true,
  active: active,
  capabilities: capabilities,
  cooldownMs: 0,
);

/// Configurable fake [BloodProviderAdapter]: per-plugin search items or
/// thrown errors, plus optional lyricsSearch/lyrics failures.
final class _FakeProviders implements BloodProviderAdapter {
  _FakeProviders(this.plugins);

  final List<ProviderPluginStatus> plugins;
  final Map<String, List<ProviderSearchItem>> searchItems = <String, List<ProviderSearchItem>>{};
  final Map<String, Object> searchThrows = <String, Object>{};
  Object? lyricsSearchThrow;
  Object? lyricsThrow;

  @override
  int get nativeHandle => 0;

  @override
  String? get libraryPath => null;

  @override
  ProviderStatus status() => ProviderStatus(liveMode: false, plugins: plugins);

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
  }) {
    final error = searchThrows[pluginId];
    if (error != null) throw error;
    return ProviderSearchResult(
      query: query,
      pluginId: pluginId,
      items: searchItems[pluginId] ?? const <ProviderSearchItem>[],
    );
  }

  @override
  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient}) =>
      ProviderStreamResult(id: id, pluginId: pluginId, streamCount: 1, mimeType: 'audio/mp4');

  @override
  ProviderLyricsResult lyrics(
    String pluginId, {
    required String title,
    required String artist,
    List<String>? artists,
    String? album,
    int? durationMs,
    String? isrc,
  }) {
    final error = lyricsThrow;
    if (error != null) throw error;
    return const ProviderLyricsResult(
      providerId: 'lrclib-1',
      trackName: 'Matched',
      artistName: 'Artist',
      instrumental: false,
      plainLyrics: 'la la',
    );
  }

  @override
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  }) {
    final error = lyricsSearchThrow;
    if (error != null) throw error;
    return ProviderLyricsSearchResult(
      query: lyricQuery,
      pluginId: pluginId,
      candidates: const <ProviderLyricsSearchCandidate>[],
    );
  }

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
  ProviderCatalogExploreResult catalogExplore(String pluginId, {String? hl, String? gl}) =>
      ProviderCatalogExploreResult(pluginId: pluginId, shelves: const []);

  @override
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl}) =>
      ProviderCatalogMoodsGenresResult(pluginId: pluginId, shelves: const []);

  @override
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) => ProviderCatalogCategoryResult(pluginId: pluginId, title: '', shelves: const []);

  @override
  ProviderArtworkBytes? fetchArtwork(String token) => null;

  @override
  bool close() => true;
}

/// Minimal fake Blood API v1 wire server for host.start() plus a gate that
/// holds playlist.list responses until the test releases them.
final class _GateServer {
  _GateServer();

  static const String _session = '101';
  int _generation = 0;
  int playlistRequests = 0;
  Completer<void>? playlistGate;

  Future<List<String>> exchange(String raw) async {
    final cmd = (jsonDecode(raw) as Map).cast<String, Object?>();
    final id = cmd['id'] as String;
    final op = cmd['op'] as String;

    String result(String id, Map<String, Object?>? value) {
      final map = <String, Object?>{
        'v': 1,
        'kind': 'result',
        'id': id,
        'session': _session,
        'status': 'applied',
        'change': null,
      };
      if (value != null) map['value'] = value;
      return jsonEncode(map);
    }

    switch (op) {
      case 'hello':
        return <String>[result(id, null)];
      case 'attach':
        _generation++;
        return <String>[
          result(id, <String, Object?>{
            'client': <String, Object?>{'session': _session, 'generation': '$_generation'},
            'active': null,
            'playing': null,
            'favorite': false,
          }),
        ];
      case 'queue.page':
        return <String>[
          result(id, <String, Object?>{
            'revision': '1',
            'total': '0',
            'has_more': false,
            'rows': <Object?>[],
            'selected': null,
            'active': null,
            'shuffle': false,
            'repeat': 'off',
          }),
        ];
      case 'library.saved_page':
        return <String>[
          result(id, <String, Object?>{
            'revision': '1',
            'total': '0',
            'has_more': false,
            'rows': <Object?>[],
          }),
        ];
      case 'settings.get':
        return <String>[
          result(id, <String, Object?>{
            'language': 'en',
            'theme': 'system',
            'region': 'world',
            'disabled_providers': <Object?>[],
          }),
        ];
      case 'playlist.directory_page':
        playlistRequests++;
        final gate = playlistGate;
        if (gate != null) await gate.future;
        return <String>[
          result(id, <String, Object?>{
            'revision': '1',
            'total': '0',
            'has_more': false,
            'rows': <Object?>[],
          }),
        ];
      default:
        return <String>[result(id, null)];
    }
  }
}

// -----------------------------------------------------------------------------
// Tests
// -----------------------------------------------------------------------------

void main() {
  group('search context — local suffix', () {
    test('returns the ordered suffix beginning at the tapped track', () async {
      final host = _buildHost(seedCatalog: _catalog);
      final res = await host.searchBackend.searchLocal(
        'Alpha',
        SearchUniverse.music,
        SearchKind.tracks,
      );
      expect(res.localHits.map((h) => h.id).toList(), <String>['1', '2']);

      expect(_contextForTrack(host, '1'), <String>['1', '2']);
      expect(_contextForTrack(host, '2'), <String>['2']);
    });

    test('returns null for unknown ids and before any search', () async {
      final host = _buildHost(seedCatalog: _catalog);
      expect(_contextForTrack(host, '1'), isNull);

      await host.searchBackend.searchLocal('Alpha', SearchUniverse.music, SearchKind.tracks);
      expect(_contextForTrack(host, '3'), isNull);
      expect(_contextForTrack(host, 'no-such-track'), isNull);
    });

    test('suffix is capped at 51 ids including the tapped track', () async {
      final host = _buildHost(seedCatalog: _songCatalog(60));
      await host.searchBackend.searchLocal('Song', SearchUniverse.music, SearchKind.tracks);

      final fromFirst = _contextForTrack(host, '1');
      expect(fromFirst, hasLength(51));
      expect(fromFirst!.first, '1');
      expect(fromFirst.last, '51');

      // 10..60 is exactly 51 ids; 11..60 is 50.
      expect(_contextForTrack(host, '10'), hasLength(51));
      expect(_contextForTrack(host, '11'), hasLength(50));
      expect(_contextForTrack(host, '60'), <String>['60']);
    });

    test('context is bounded at 500 ids per source', () async {
      final host = _buildHost(seedCatalog: _songCatalog(600));
      final res = await host.searchBackend.searchLocal(
        'Song',
        SearchUniverse.music,
        SearchKind.tracks,
      );
      expect(res.localHits, hasLength(600));

      // The stored context keeps the first 500 ids only.
      expect(_contextForTrack(host, '1'), hasLength(51));
      expect(_contextForTrack(host, '500'), <String>['500']);
      expect(_contextForTrack(host, '501'), isNull);
    });

    test('non-track kinds never enter the playable context', () async {
      final host = _buildHost(seedCatalog: _catalog);
      final res = await host.searchBackend.searchLocal(
        'Album',
        SearchUniverse.music,
        SearchKind.albums,
      );
      expect(res.localHits, isNotEmpty);
      expect(res.localHits.every((h) => h.kind == SearchKind.albums), isTrue);
      expect(_contextForTrack(host, '1'), isNull);
      expect(_contextForTrack(host, 'album:a'), isNull);
    });
  });

  group('search context — fencing and clearing', () {
    test('empty query clears the context', () async {
      final host = _buildHost(seedCatalog: _catalog);
      await host.searchBackend.searchLocal('Alpha', SearchUniverse.music, SearchKind.tracks);
      expect(_contextForTrack(host, '1'), isNotNull);

      await host.searchBackend.searchLocal('   ', SearchUniverse.music, SearchKind.tracks);
      expect(_contextForTrack(host, '1'), isNull);
    });

    test('a new search clears the previous context synchronously at start', () async {
      final host = _buildHost(seedCatalog: _catalog);
      await host.searchBackend.searchLocal('Alpha', SearchUniverse.music, SearchKind.tracks);
      expect(_contextForTrack(host, '1'), <String>['1', '2']);

      // Calling (not awaiting) the next search runs its synchronous prefix:
      // the epoch bump and the context clear happen before the first await.
      final pending = host.searchBackend.searchLocal(
        'Beta',
        SearchUniverse.music,
        SearchKind.tracks,
      );
      expect(_contextForTrack(host, '1'), isNull);

      await pending;
      expect(_contextForTrack(host, '3'), <String>['3']);
      expect(_contextForTrack(host, '1'), isNull);
    });

    test('cancelSearch clears the context', () async {
      final host = _buildHost(seedCatalog: _catalog);
      await host.searchBackend.searchLocal('Alpha', SearchUniverse.music, SearchKind.tracks);
      expect(_contextForTrack(host, '1'), isNotNull);

      await host.searchBackend.cancelSearch();
      expect(_contextForTrack(host, '1'), isNull);
    });

    test('non-music universe searches clear and never commit', () async {
      final host = _buildHost(seedCatalog: _catalog);
      await host.searchBackend.searchLocal('Alpha', SearchUniverse.music, SearchKind.tracks);
      expect(_contextForTrack(host, '1'), isNotNull);

      await host.searchBackend.searchLocal('Alpha', SearchUniverse.video, SearchKind.tracks);
      expect(_contextForTrack(host, '1'), isNull);

      await host.searchBackend.searchUnified(
        'Alpha',
        SearchUniverse.books,
        SearchKind.tracks,
        false,
      );
      expect(_contextForTrack(host, '1'), isNull);
    });

    test('stale in-flight search cannot commit over a newer search', () async {
      final server = _GateServer();
      final host = BloodCoreHost(
        transport: CallbackBloodTransport(server.exchange),
        sessionId: 101,
        audioBridge: NoopBloodAudioBridge(),
        seedCatalog: _catalog,
        positionTickInterval: null,
      );
      await host.start();
      addTearDown(host.dispose);

      server.playlistGate = Completer<void>();

      // Search A (kind=all) suspends on the gated playlist.list lookup.
      final futureA = host.searchBackend.searchLocal('Alpha', SearchUniverse.music, SearchKind.all);
      for (var i = 0; i < 200 && server.playlistRequests == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(server.playlistRequests, 1);

      // Search B (kind=tracks) never touches playlists and completes now.
      final resB = await host.searchBackend.searchLocal(
        'Beta',
        SearchUniverse.music,
        SearchKind.tracks,
      );
      expect(resB.localHits.map((h) => h.id).toList(), <String>['3']);
      expect(_contextForTrack(host, '3'), <String>['3']);

      // Releasing A lets it finish stale: empty response, no context commit.
      server.playlistGate!.complete();
      final resA = await futureA;
      expect(resA.localHits, isEmpty);
      expect(_contextForTrack(host, '1'), isNull);
      expect(_contextForTrack(host, '3'), <String>['3']);
    });

    test('the newest completed search owns the whole context', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchItems[ProviderHost.ytmPluginId] = <ProviderSearchItem>[
        const ProviderSearchItem(
          providerId: 'r1',
          pluginId: ProviderHost.ytmPluginId,
          kind: 'track',
          title: 'Alpha Remote One',
          artists: <String>['Remote Artist'],
        ),
      ];
      final host = _buildHost(seedCatalog: _catalog, providers: providers);

      await host.searchBackend.searchUnified(
        'Alpha',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      final remoteId = BloodCoreHost.deriveTrackId(ProviderHost.ytmPluginId, 'r1');
      expect(_contextForTrack(host, remoteId), <String>[remoteId]);

      // A new local-only search replaces the entire context, remote included.
      await host.searchBackend.searchLocal('Beta', SearchUniverse.music, SearchKind.tracks);
      expect(_contextForTrack(host, remoteId), isNull);
      expect(_contextForTrack(host, '3'), <String>['3']);
    });
  });

  group('search context — remote ids', () {
    test('local and remote contexts stay separate and ordered', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchItems[ProviderHost.ytmPluginId] = <ProviderSearchItem>[
        const ProviderSearchItem(
          providerId: 'r1',
          pluginId: ProviderHost.ytmPluginId,
          kind: 'track',
          title: 'Alpha Remote One',
          artists: <String>['Remote Artist'],
          album: 'Remote Album',
          durationMs: 1000,
        ),
        const ProviderSearchItem(
          providerId: 'r2',
          pluginId: ProviderHost.ytmPluginId,
          kind: 'track',
          title: 'Alpha Remote Two',
          artists: <String>['Remote Artist'],
          album: 'Remote Album',
          durationMs: 1000,
        ),
      ];
      final host = _buildHost(seedCatalog: _catalog, providers: providers);

      final res = await host.searchBackend.searchUnified(
        'Alpha',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.localHits.map((h) => h.id).toList(), <String>['1', '2']);
      expect(res.remoteHits, hasLength(2));

      final remoteId1 = BloodCoreHost.deriveTrackId(ProviderHost.ytmPluginId, 'r1');
      final remoteId2 = BloodCoreHost.deriveTrackId(ProviderHost.ytmPluginId, 'r2');

      // Local taps never leak remote ids into the suffix, and vice versa.
      expect(_contextForTrack(host, '1'), <String>['1', '2']);
      expect(_contextForTrack(host, '2'), <String>['2']);
      expect(_contextForTrack(host, remoteId1), <String>[remoteId1, remoteId2]);
      expect(_contextForTrack(host, remoteId2), <String>[remoteId2]);
      expect(_contextForTrack(host, '3'), isNull);
    });

    test('remote context ids are registered in the host catalog', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchItems[ProviderHost.ytmPluginId] = <ProviderSearchItem>[
        const ProviderSearchItem(
          providerId: 'r1',
          pluginId: ProviderHost.ytmPluginId,
          kind: 'track',
          title: 'Alpha Remote One',
          artists: <String>['Remote Artist'],
        ),
      ];
      final host = _buildHost(seedCatalog: _catalog, providers: providers);

      await host.searchBackend.searchUnified(
        'Alpha',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      final remoteId = BloodCoreHost.deriveTrackId(ProviderHost.ytmPluginId, 'r1');

      // metaForTrackId synthesizes a 'Track #<id>' fallback for unknown ids;
      // the real title proves the remote id lives in the host catalog.
      expect(host.metaForTrackId(remoteId).title, 'Alpha Remote One');
      expect(_contextForTrack(host, remoteId), <String>[remoteId]);
    });
  });

  group('search context — no side effects', () {
    test('searches and context lookups never emit playback events', () async {
      final host = _buildHost(seedCatalog: _catalog);
      final events = <PlaybackEvent>[];
      final sub = host.events.listen(events.add);
      addTearDown(sub.cancel);

      await host.searchBackend.searchLocal('Alpha', SearchUniverse.music, SearchKind.tracks);
      _contextForTrack(host, '1');
      _contextForTrack(host, '2');
      await host.searchBackend.searchUnified(
        'Alpha',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      _contextForTrack(host, '1');

      // No autoplay, no queue mutation, no player snapshot: the context is
      // pure data for the root agent to wire into the play flow.
      expect(events.whereType<Player>().isEmpty, isTrue);
      expect(events.whereType<QueueChanged>().isEmpty, isTrue);
      expect(events.whereType<Position>().isEmpty, isTrue);
    });
  });

  group('empty-response problem distinction', () {
    test('no provider adapter at all reports noProvider, not zero hits', () async {
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[]);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.isEmpty, isTrue);
      expect(res.problem, SearchProblem.noProvider);
    });

    test('no active plugin reports noProvider', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music', active: false),
      ]);
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, SearchProblem.noProvider);
    });

    test('active plugin without the search capability reports noProvider', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, SearchProblem.noProvider);
    });

    test('all attempted providers timing out reports timeout', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music'),
        _plugin('org.example.other', 'Other'),
      ]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.timeout,
        'search',
      );
      providers.searchThrows['org.example.other'] = const ProviderHostException(
        ProviderHostException.timeout,
        'search',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, SearchProblem.timeout);
      expect(res.failedProviders, <String>['YouTube Music', 'Other']);
    });

    test('all attempted providers offline reports offline', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.offline,
        'search',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, SearchProblem.offline);
    });

    test('mixed timeout and offline stays a zero-hit response with banners', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music'),
        _plugin('org.example.other', 'Other'),
      ]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.timeout,
        'search',
      );
      providers.searchThrows['org.example.other'] = const ProviderHostException(
        ProviderHostException.offline,
        'search',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, isNull);
      expect(res.failedProviders, <String>['YouTube Music', 'Other']);
    });

    test('other failure codes never become a response problem', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.rateLimited,
        'search',
        'upstream rate limited',
        'HTTP_429',
        5000,
        'rate_limited',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, isNull);
      expect(res.failedProviders, <String>['YouTube Music']);
    });

    test('a clean empty provider answer is a genuine zero hit', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.isEmpty, isTrue);
      expect(res.problem, isNull);
      expect(res.failedProviders, isEmpty);
    });

    test('one clean empty answer among failures keeps zero-hit semantics', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music'),
        _plugin('org.example.other', 'Other'),
      ]);
      providers.searchThrows['org.example.other'] = const ProviderHostException(
        ProviderHostException.timeout,
        'search',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, isNull);
      expect(res.failedProviders, <String>['Other']);
    });

    test('lyrics no_match is a legitimate empty answer, not a problem', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      providers.lyricsSearchThrow = const ProviderHostException(
        ProviderHostException.hostError,
        'lyricsSearch',
        'no matching tracks found',
        'TrackNotFound',
        null,
        'no_match',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'obscure lyrics',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );
      expect(res.problem, isNull);
      expect(res.failedProviders, isEmpty);
    });

    test('lyrics kind with all providers timing out reports timeout', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      providers.lyricsSearchThrow = const ProviderHostException(
        ProviderHostException.timeout,
        'lyricsSearch',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'some lyrics',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );
      expect(res.problem, SearchProblem.timeout);
      expect(res.failedProviders, <String>['LRCLIB']);
    });

    test('partial local success preserves results and keeps problem null', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.timeout,
        'search',
      );
      final host = _buildHost(seedCatalog: _catalog, providers: providers);
      final res = await host.searchBackend.searchUnified(
        'Alpha',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, isNull);
      expect(res.localHits.map((h) => h.id).toList(), <String>['1', '2']);
      expect(res.failedProviders, <String>['YouTube Music']);
    });

    test('partial remote success preserves results and keeps problem null', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music'),
        _plugin('org.example.other', 'Other'),
      ]);
      providers.searchItems[ProviderHost.ytmPluginId] = <ProviderSearchItem>[
        const ProviderSearchItem(
          providerId: 'r1',
          pluginId: ProviderHost.ytmPluginId,
          kind: 'track',
          title: 'Remote One',
          artists: <String>['Remote Artist'],
        ),
      ];
      providers.searchThrows['org.example.other'] = const ProviderHostException(
        ProviderHostException.offline,
        'search',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'Remote',
        SearchUniverse.music,
        SearchKind.tracks,
        false,
      );
      expect(res.problem, isNull);
      expect(res.remoteHits, hasLength(1));
      expect(res.failedProviders, <String>['Other']);
    });

    test('kind capability gaps stay on kindGapProviders, never a problem', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.unsupported,
        'search',
      );
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.albums,
        false,
      );
      expect(res.problem, isNull);
      expect(res.kindGapProviders, <String>['YouTube Music']);
      expect(res.failedProviders, isEmpty);
    });

    test('lyrics enrichment failures do not feed the problem derivation', () async {
      final providers = _FakeProviders([
        _plugin(
          ProviderHost.ytmPluginId,
          'YouTube Music',
          capabilities: const <String>['search', 'lyrics'],
        ),
      ]);
      // Search answers cleanly empty; only the optional enrichment fails.
      providers.lyricsThrow = const ProviderHostException(ProviderHostException.offline, 'lyrics');
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        true,
      );
      expect(res.problem, isNull);
      expect(res.failedProviders, <String>['YouTube Music']);
    });

    test('non-music universes never derive a provider problem', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[], providers: providers);
      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.video,
        SearchKind.tracks,
        false,
      );
      expect(res.isEmpty, isTrue);
      expect(res.problem, isNull);
    });

    test('searchLocal never reports a provider problem', () async {
      final host = _buildHost(seedCatalog: const <BloodTrackMeta>[]);
      final res = await host.searchBackend.searchLocal(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
      );
      expect(res.isEmpty, isTrue);
      expect(res.problem, isNull);
    });
  });
}
