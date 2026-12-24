// Public API path tests for lyrics sync and download routes through the
// Flutter Blood host (BloodCoreHost), using controlled offline synthetic fakes.
//
// These tests trace the actual production routes:
//
//   Lyrics:  PlaybackShell.readLyrics -> _BloodPlaybackApi.fetchLyrics
//            -> BloodProviderAdapter.lyrics (LRCLIB) -> LyricsResult mapping
//
//   Downloads: DownloadsFlow -> MusicLibrary.offlinePage / manageDownload
//            -> _BloodPlaybackApi.offlinePage / manageDownload (currently stubs)
//
// Run from the apps/flutter package root:
//   flutter test --no-pub test/blood_media_paths_test.dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/blood_provider_client.dart';
import 'package:vehicoule/playback.g.dart';

import 'blood_fixture_catalog.dart';

// -----------------------------------------------------------------------------
// Minimal in-memory Blood API v1 fake wire server
//
// Implements only the ops BloodCoreHost.start() needs: hello, attach,
// queue.list, library.saved_page, settings.get. Everything else returns
// unknown_op. No network, no disk, no native libraries.
// -----------------------------------------------------------------------------

final class _MinimalFakeBloodServer {
  _MinimalFakeBloodServer({String? seedTrackId}) {
    if (seedTrackId != null) {
      final entry = LoadRef(session, '${_nextEntrySerial++}');
      entries.add((entry: entry, trackId: seedTrackId));
      selected = entry;
    }
  }

  final String session = '201';
  int _generation = 0;
  int _nextEntrySerial = 1;
  int _nextLoadSerial = 100;
  int _seq = 0;

  final List<({LoadRef entry, String trackId})> entries = <({LoadRef entry, String trackId})>[];
  LoadRef? selected;
  LoadRef? activeLoad;
  String? currentTrackId;

  /// Recorded `lyrics.project` argument maps, in arrival order.
  final List<Map<String, Object?>> lyricsProjections = <Map<String, Object?>>[];

  /// When set, `lyrics.project` is refused with this code.
  String? lyricsProjectRefusal;

  /// When true, final synced projections answer `unavailable`.
  bool rejectSyncedLyrics = false;

  Map<String, Object?> _loadValue(LoadRef load) => <String, Object?>{
    'session': load.session,
    'serial': load.serial,
  };

  Map<String, Object?>? _activeValue() {
    final active = activeLoad;
    if (active == null) return null;
    return <String, Object?>{'load': _loadValue(active), 'position_ms': '0'};
  }

  Map<String, Object?>? _playingValue() {
    final trackId = currentTrackId;
    if (trackId == null) return null;
    return <String, Object?>{'kind': 'track', 'id': trackId};
  }

  List<String> _applied(String id, {Map<String, Object?>? change, Map<String, Object?>? value}) =>
      <String>[
        jsonEncode(<String, Object?>{
          'v': 1,
          'kind': 'result',
          'id': id,
          'session': session,
          'status': 'applied',
          'change': change,
          'value': ?value,
        }),
      ];

  List<String> _refused(String id, String refusal) => <String>[
    jsonEncode(<String, Object?>{
      'v': 1,
      'kind': 'result',
      'id': id,
      'session': session,
      'status': 'refused',
      'refusal': refusal,
    }),
  ];

  List<String> _event(String id, Map<String, Object?> change) {
    _seq++;
    return <String>[
      jsonEncode(<String, Object?>{
        'v': 1,
        'kind': 'event',
        'session': session,
        'seq': '$_seq',
        'change': change,
      }),
    ];
  }

  Future<List<String>> exchange(String raw) async {
    final cmd = (jsonDecode(raw) as Map).cast<String, Object?>();
    final id = cmd['id'] as String;
    final op = cmd['op'] as String;
    final args = (cmd['args'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};

    switch (op) {
      case 'hello':
        return _applied(id);
      case 'attach':
        _generation++;
        return _applied(
          id,
          value: <String, Object?>{
            'client': <String, Object?>{'session': session, 'generation': '$_generation'},
            'active': _activeValue(),
            'playing': _playingValue(),
            'favorite': false,
          },
        );
      case 'queue.list':
        return _applied(
          id,
          value: <String, Object?>{
            'entries': <Object?>[
              for (final row in entries)
                <String, Object?>{'entry': _loadValue(row.entry), 'track_id': row.trackId},
            ],
            'selected': selected == null ? null : _loadValue(selected!),
            'active': _activeValue(),
          },
        );
      case 'playback.play':
        final selectedEntry = selected;
        final target = args['entry'] is Map
            ? LoadRef(
                (args['entry']! as Map)['session'] as String,
                (args['entry']! as Map)['serial'] as String,
              )
            : selectedEntry;
        final index = entries.indexWhere((row) => row.entry == target);
        if (index < 0) return _refused(id, 'stale_load');
        selected = entries[index].entry;
        currentTrackId = entries[index].trackId;
        activeLoad = LoadRef(session, '${_nextLoadSerial++}');
        final change = <String, Object?>{
          'kind': 'playback',
          'playing': _playingValue(),
          'active': _activeValue(),
        };
        return <String>[..._applied(id, change: change), ..._event(id, change)];
      case 'playback.pause':
        final load = (args['load'] as Map?)?.cast<String, Object?>();
        if (load == null ||
            activeLoad != LoadRef(load['session'] as String, load['serial'] as String)) {
          return _refused(id, 'stale_load');
        }
        activeLoad = null;
        currentTrackId = null;
        final change = <String, Object?>{'kind': 'playback', 'playing': null, 'active': null};
        return <String>[..._applied(id, change: change), ..._event(id, change)];
      case 'lyrics.project':
        lyricsProjections.add(<String, Object?>{...args});
        final refusal = lyricsProjectRefusal;
        if (refusal != null) return _refused(id, refusal);
        final loadMap = (args['load'] as Map).cast<String, Object?>();
        final load = LoadRef(loadMap['session'] as String, loadMap['serial'] as String);
        if (activeLoad != load) return _refused(id, 'stale_load');
        final text = args['text'] as String;
        final start = int.parse(args['start'] as String);
        final format = args['format'] as String;
        final isFinal = args['final'] as bool;
        final received = start + utf8.encode(text).length;
        final status = !isFinal
            ? 'pending'
            : (rejectSyncedLyrics && format == 'synced' ? 'unavailable' : format);
        return _applied(
          id,
          value: <String, Object?>{'lyrics_status': status, 'received_bytes': '$received'},
        );
      case 'library.saved_page':
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'revision': '1',
              'total': '0',
              'has_more': false,
              'rows': <Object?>[],
            },
          }),
        ];
      case 'settings.get':
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'language': 'en',
              'theme': 'system',
              'region': 'world',
              'disabled_providers': <Object?>[],
            },
          }),
        ];
      default:
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'error',
            'id': id,
            'session': session,
            'error': 'unknown_op',
          }),
        ];
    }
  }
}

// -----------------------------------------------------------------------------
// Configurable fake BloodProviderAdapter for controlled offline lyrics fakes
// -----------------------------------------------------------------------------

final class _FakeLyricsProviderAdapter implements BloodProviderAdapter {
  bool lrclibActive = true;
  bool ytmActive = false;

  /// When set, [lyrics] throws this instead of returning [lyricsResult].
  ProviderHostException? lyricsError;

  /// The successful lyrics payload returned by [lyrics].
  ProviderLyricsResult lyricsResult = const ProviderLyricsResult(
    providerId: '19080',
    trackName: 'Midnight Transit',
    artistName: 'Nocturne Ensemble',
    albumName: 'City Signals',
    durationMs: 214000,
    instrumental: false,
    plainLyrics: 'City lights reflect on the water',
    syncedLyrics: '[00:01.00]City lights\n[00:05.50]reflect on the water',
  );

  final List<({String title, String artist, String? album, int? durationMs})> recordedLyricsCalls =
      <({String title, String artist, String? album, int? durationMs})>[];

  @override
  int get nativeHandle => 0;

  @override
  String? get libraryPath => null;

  @override
  ProviderStatus status() => ProviderStatus(
    liveMode: false,
    plugins: <ProviderPluginStatus>[
      ProviderPluginStatus(
        id: ProviderHost.ytmPluginId,
        name: 'YouTube Music',
        version: '1.0.0',
        installed: true,
        active: ytmActive,
        capabilities: const <String>['search', 'stream'],
        cooldownMs: 0,
      ),
      ProviderPluginStatus(
        id: ProviderHost.lrclibPluginId,
        name: 'LRCLIB',
        version: '1.0.0',
        installed: true,
        active: lrclibActive,
        capabilities: const <String>['lyrics'],
        cooldownMs: 0,
      ),
    ],
  );

  @override
  void activate(String pluginId) {
    if (pluginId == ProviderHost.lrclibPluginId) lrclibActive = true;
    if (pluginId == ProviderHost.ytmPluginId) ytmActive = true;
  }

  @override
  void reactivate(String pluginId) => activate(pluginId);

  @override
  void deactivate(String pluginId) {
    if (pluginId == ProviderHost.lrclibPluginId) lrclibActive = false;
    if (pluginId == ProviderHost.ytmPluginId) ytmActive = false;
  }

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
    recordedLyricsCalls.add((title: title, artist: artist, album: album, durationMs: durationMs));
    if (lyricsError case final error?) throw error;
    if (!lrclibActive) {
      throw const ProviderHostException(ProviderHostException.notActive, 'lyrics');
    }
    return lyricsResult;
  }

  @override
  ProviderSearchResult search(
    String pluginId, {
    required String query,
    String? kind = 'tracks',
    int limit = 20,
    String? universe,
    String? locale,
  }) => throw UnimplementedError('search not needed for media path tests');

  @override
  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient}) =>
      throw UnimplementedError('resolve not needed for media path tests');

  @override
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  }) => throw UnimplementedError('lyricsSearch not needed for media path tests');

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
      throw UnimplementedError('catalogExplore not needed for media path tests');

  @override
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl}) =>
      throw UnimplementedError('catalogMoodsGenres not needed for media path tests');

  @override
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) => throw UnimplementedError('catalogCategory not needed for media path tests');

  @override
  ProviderArtworkBytes? fetchArtwork(String token) => null;

  @override
  bool close() => true;
}

// -----------------------------------------------------------------------------
// Host construction helper
// -----------------------------------------------------------------------------

Future<BloodCoreHost> _startHost({
  required _MinimalFakeBloodServer server,
  _FakeLyricsProviderAdapter? providers,
}) async {
  final host = BloodCoreHost(
    transport: CallbackBloodTransport(server.exchange),
    sessionId: 201,
    seedCatalog: bloodFixtureCatalog,
    providers: providers,
    audioBridge: NoopBloodAudioBridge(),
    positionTickInterval: null,
  );
  await host.start();
  return host;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ---------------------------------------------------------------------------
  // Lyrics sync route: _BloodPlaybackApi.fetchLyrics
  //
  // Production route traced:
  //   PlaybackShell.readLyrics (lib/main.dart)
  //     -> _BloodPlaybackApi.fetchLyrics (lib/blood/blood_playback_api.dart)
  //       -> providers.status() checks LRCLIB active
  //       -> providers.lyrics(lrclibPluginId, title/artist/album/durationMs)
  //       -> ProviderLyricsResult -> LyricsResult status mapping
  // ---------------------------------------------------------------------------

  group('fetchLyrics working paths', () {
    late _MinimalFakeBloodServer server;
    late _FakeLyricsProviderAdapter providers;
    late BloodCoreHost host;

    setUp(() async {
      server = _MinimalFakeBloodServer();
      providers = _FakeLyricsProviderAdapter();
      host = await _startHost(server: server, providers: providers);
    });

    tearDown(() async {
      await host.dispose();
    });

    test('synced + plain lyrics map to LyricsStatus.text with both payloads', () async {
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result, isNotNull);
      expect(result!.status, LyricsStatus.text);
      expect(result.synced, contains('[00:01.00]'));
      expect(result.plain, contains('City lights'));
      // Verify the provider received canonical track metadata.
      expect(providers.recordedLyricsCalls, hasLength(1));
      expect(providers.recordedLyricsCalls.single.title, 'Midnight Transit');
      expect(providers.recordedLyricsCalls.single.artist, 'Nocturne Ensemble');
      expect(providers.recordedLyricsCalls.single.album, 'City Signals');
      expect(providers.recordedLyricsCalls.single.durationMs, 214000);
    });

    test('plain-only lyrics map to LyricsStatus.text with plain and null synced', () async {
      providers.lyricsResult = const ProviderLyricsResult(
        providerId: '19080',
        trackName: 'Midnight Transit',
        artistName: 'Nocturne Ensemble',
        instrumental: false,
        plainLyrics: 'Only plain text here',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.text);
      expect(result.plain, 'Only plain text here');
      expect(result.synced, isNull);
    });

    test('synced-only lyrics map to LyricsStatus.text with synced and null plain', () async {
      providers.lyricsResult = const ProviderLyricsResult(
        providerId: '19080',
        trackName: 'Midnight Transit',
        artistName: 'Nocturne Ensemble',
        instrumental: false,
        syncedLyrics: '[00:02.00]Synced only line',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.text);
      expect(result.synced, '[00:02.00]Synced only line');
      expect(result.plain, isNull);
    });

    test('instrumental record maps to LyricsStatus.instrumental', () async {
      providers.lyricsResult = const ProviderLyricsResult(
        providerId: '19080',
        trackName: 'Midnight Transit',
        artistName: 'Nocturne Ensemble',
        instrumental: true,
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.instrumental);
      expect(result.plain, isNull);
      expect(result.synced, isNull);
    });

    test('empty record (no plain, no synced, not instrumental) maps to unavailable', () async {
      providers.lyricsResult = const ProviderLyricsResult(
        providerId: '19080',
        trackName: 'Midnight Transit',
        artistName: 'Nocturne Ensemble',
        instrumental: false,
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });

    for (final (label, value, accepted) in [
      ('blank', '   ', false),
      ('at byte limit', 'é' * 131072, true),
      ('over byte limit', 'é' * 131073, false),
      ('at line limit', 'x\r\n' * 4096, true),
      ('over line limit', 'x\n' * 4097, false),
    ]) {
      test('lyrics bounds: $label', () async {
        providers.lyricsResult = ProviderLyricsResult(
          providerId: '19080',
          trackName: 'Test',
          artistName: 'Artist',
          instrumental: false,
          plainLyrics: ' ',
          syncedLyrics: value,
        );
        final result = await host.playbackApi.fetchLyrics('42');
        expect(result!.status, accepted ? LyricsStatus.text : LyricsStatus.unavailable);
        expect(result.plain, isNull);
        expect(result.synced, accepted ? value : null);
      });
    }

    test('oversized synced lyrics preserve the plain fallback', () async {
      providers.lyricsResult = ProviderLyricsResult(
        providerId: '19080',
        trackName: 'Test',
        artistName: 'Artist',
        instrumental: false,
        syncedLyrics: 'x' * 262145,
        plainLyrics: 'plain example',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.plain, 'plain example');
      expect(result.synced, isNull);
    });

    test('null synced and null plain (both absent) map to unavailable', () async {
      providers.lyricsResult = const ProviderLyricsResult(
        providerId: '19080',
        trackName: 'Midnight Transit',
        artistName: 'Nocturne Ensemble',
        instrumental: false,
        plainLyrics: null,
        syncedLyrics: null,
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });
  });

  group('fetchLyrics failure states', () {
    late _MinimalFakeBloodServer server;
    late _FakeLyricsProviderAdapter providers;
    late BloodCoreHost host;

    setUp(() async {
      server = _MinimalFakeBloodServer();
      providers = _FakeLyricsProviderAdapter();
      host = await _startHost(server: server, providers: providers);
    });

    tearDown(() async {
      await host.dispose();
    });

    test('no provider adapter at all maps to unavailable', () async {
      final bareHost = await _startHost(server: _MinimalFakeBloodServer(), providers: null);
      addTearDown(bareHost.dispose);
      final result = await bareHost.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });

    test('LRCLIB plugin not active maps to unavailable without calling lyrics', () async {
      providers.lrclibActive = false;
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
      expect(providers.recordedLyricsCalls, isEmpty);
    });

    test('ProviderHostException.offline maps to LyricsStatus.offline', () async {
      providers.lyricsError = const ProviderHostException(ProviderHostException.offline, 'lyrics');
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.offline);
    });

    test('ProviderHostException with errorCode no_match maps to unavailable', () async {
      providers.lyricsError = const ProviderHostException(
        ProviderHostException.hostError,
        'lyrics',
        'no match',
        null,
        null,
        'no_match',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });

    test('ProviderHostException.rateLimited maps to LyricsStatus.failed', () async {
      providers.lyricsError = const ProviderHostException(
        ProviderHostException.rateLimited,
        'lyrics',
        'rate limited',
        'HTTP_429',
        5000,
        'rate_limited',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.failed);
    });

    test('ProviderHostException.coolingDown maps to LyricsStatus.failed', () async {
      providers.lyricsError = const ProviderHostException(
        ProviderHostException.coolingDown,
        'lyrics',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.failed);
    });

    test('ProviderHostException.notActive maps to LyricsStatus.unavailable', () async {
      providers.lyricsError = const ProviderHostException(
        ProviderHostException.notActive,
        'lyrics',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });

    test('ProviderHostException.revoked maps to LyricsStatus.unavailable', () async {
      providers.lyricsError = const ProviderHostException(ProviderHostException.revoked, 'lyrics');
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });

    test('ProviderHostException.policyDenied maps to LyricsStatus.unavailable', () async {
      providers.lyricsError = const ProviderHostException(
        ProviderHostException.policyDenied,
        'lyrics',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });

    test('ProviderHostException.unsupported maps to LyricsStatus.unavailable', () async {
      providers.lyricsError = const ProviderHostException(
        ProviderHostException.unsupported,
        'lyrics',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });

    test('ProviderHostException.timeout maps to LyricsStatus.failed', () async {
      providers.lyricsError = const ProviderHostException(ProviderHostException.timeout, 'lyrics');
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.failed);
    });

    test('ProviderHostException.hostError (generic) maps to LyricsStatus.failed', () async {
      providers.lyricsError = const ProviderHostException(
        ProviderHostException.hostError,
        'lyrics',
      );
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.failed);
    });

    test('non-ProviderHostException maps to LyricsStatus.failed', () async {
      providers.lyricsError = null;
      // Use a subclass that throws a non-ProviderHostException.
      final throwing = _ThrowingLyricsProviderAdapter();
      final throwingHost = await _startHost(server: _MinimalFakeBloodServer(), providers: throwing);
      addTearDown(throwingHost.dispose);
      final result = await throwingHost.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.failed);
    });

    test('unknown track ID still resolves via fallback metadata and calls provider', () async {
      final result = await host.playbackApi.fetchLyrics('999999');
      // The host synthesizes fallback metadata for unknown IDs rather than failing.
      expect(result, isNotNull);
      expect(providers.recordedLyricsCalls, hasLength(1));
      expect(providers.recordedLyricsCalls.single.title, 'Track #999999');
    });
  });

  group('fetchLyrics projects through the Blood core for the active load', () {
    late _MinimalFakeBloodServer server;
    late _FakeLyricsProviderAdapter providers;
    late BloodCoreHost host;

    setUp(() async {
      server = _MinimalFakeBloodServer(seedTrackId: '42');
      providers = _FakeLyricsProviderAdapter();
      host = await _startHost(server: server, providers: providers);
    });

    tearDown(() async {
      await host.dispose();
    });

    Future<void> startPlayback() async {
      final problem = await host.playbackApi.send(
        PlaybackCommand(action: PlaybackAction.start, mediaId: '42', playing: true, liked: false),
      );
      expect(problem, isNull);
    }

    test('synced lyrics are projected for the active load before display', () async {
      await startPlayback();
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.text);
      expect(result.synced, contains('[00:01.00]'));
      expect(result.plain, contains('City lights'));
      expect(server.lyricsProjections, hasLength(1));
      final args = server.lyricsProjections.single;
      expect(args['format'], 'synced');
      expect(args['text'], providers.lyricsResult.syncedLyrics);
      expect(args['start'], '0');
      expect(args['final'], isTrue);
      final load = (args['load']! as Map).cast<String, Object?>();
      expect(load['session'], server.session);
      expect(load['serial'], isNotEmpty);
    });

    test('plain-only lyrics project with the plain format', () async {
      providers.lyricsResult = const ProviderLyricsResult(
        providerId: '19080',
        trackName: 'Midnight Transit',
        artistName: 'Nocturne Ensemble',
        instrumental: false,
        plainLyrics: 'Only plain text here',
      );
      await startPlayback();
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.text);
      expect(result.plain, 'Only plain text here');
      expect(result.synced, isNull);
      expect(server.lyricsProjections.single['format'], 'plain');
      expect(server.lyricsProjections.single['text'], 'Only plain text here');
    });

    test('a rejected synced projection falls back to the bounded plain text', () async {
      server.rejectSyncedLyrics = true;
      await startPlayback();
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.text);
      expect(result.plain, contains('City lights'));
      expect(result.synced, isNull);
      expect(server.lyricsProjections, hasLength(2));
      expect(server.lyricsProjections[0]['format'], 'synced');
      expect(server.lyricsProjections[1]['format'], 'plain');
    });

    test('a stale_load refusal surfaces unavailable instead of stale text', () async {
      server.lyricsProjectRefusal = 'stale_load';
      await startPlayback();
      final result = await host.playbackApi.fetchLyrics('42');
      expect(result!.status, LyricsStatus.unavailable);
    });

    test(
      'without an active matching load the provider text is returned without projecting',
      () async {
        final result = await host.playbackApi.fetchLyrics('42');
        expect(result!.status, LyricsStatus.text);
        expect(server.lyricsProjections, isEmpty);
      },
    );

    test('lyrics for a non-active track are not projected onto the active load', () async {
      await startPlayback();
      final result = await host.playbackApi.fetchLyrics('43');
      expect(result!.status, LyricsStatus.text);
      expect(server.lyricsProjections, isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  // Download route: _BloodPlaybackApi.offlinePage / manageDownload
  //
  // Production route traced:
  //   DownloadsFlow._readTransfers/_readCopies
  //     -> MusicLibrary.offlinePage(reader, transfers, offset, limit)
  //       -> _BloodPlaybackApi.offlinePage(revision, transfers, offset, limit)
  //
  //   DownloadsFlow._manageDownload
  //     -> MusicLibrary.manageDownload(reader, id, version, action)
  //       -> _BloodPlaybackApi.manageDownload(revision, id, version, action)
  //
  // CURRENT STATE: Both are stubs in the Flutter Blood host. offlinePage
  // returns an empty page; manageDownload returns PlaybackProblem.unavailable.
  // The real DownloadManager lives in the Rust crate (vehicoule-core) and the
  // pure Download state machine lives in Blood core (core/downloads.blood),
  // but neither is wired through the Blood bridge/API v1 to Flutter.
  // ---------------------------------------------------------------------------

  group('offlinePage current stub behavior', () {
    late _MinimalFakeBloodServer server;
    late BloodCoreHost host;

    setUp(() async {
      server = _MinimalFakeBloodServer();
      host = await _startHost(server: server);
    });

    tearDown(() async {
      await host.dispose();
    });

    test('returns empty page for transfers at matching revision', () async {
      final page = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 40);
      expect(page, isNotNull);
      expect(page!.items, isEmpty);
      expect(page.problem, isNull);
    });

    test('returns empty page for verified copies at matching revision', () async {
      final page = await host.playbackApi.offlinePage(host.libraryRevision, false, 0, 40);
      expect(page, isNotNull);
      expect(page!.items, isEmpty);
      expect(page.problem, isNull);
    });

    test('returns null for stale revision (revision fencing)', () async {
      final page = await host.playbackApi.offlinePage(host.libraryRevision + 1, true, 0, 40);
      expect(page, isNull);
    });

    test('returns null for stale revision on copies read', () async {
      final page = await host.playbackApi.offlinePage(host.libraryRevision - 1, false, 0, 40);
      expect(page, isNull);
    });

    test('ignores offset and limit parameters (stub does not page)', () async {
      final page = await host.playbackApi.offlinePage(host.libraryRevision, true, 999, 1);
      expect(page, isNotNull);
      expect(page!.items, isEmpty);
    });
  });

  group('manageDownload current stub behavior', () {
    late _MinimalFakeBloodServer server;
    late BloodCoreHost host;

    setUp(() async {
      server = _MinimalFakeBloodServer();
      host = await _startHost(server: server);
    });

    tearDown(() async {
      await host.dispose();
    });

    test('returns PlaybackProblem.unavailable for cancel at matching revision', () async {
      final problem = await host.playbackApi.manageDownload(
        host.libraryRevision,
        'dl-1',
        'v1',
        OfflineAction.cancel,
      );
      expect(problem, PlaybackProblem.unavailable);
    });

    test('returns PlaybackProblem.unavailable for retry at matching revision', () async {
      final problem = await host.playbackApi.manageDownload(
        host.libraryRevision,
        'dl-1',
        'v1',
        OfflineAction.retry,
      );
      expect(problem, PlaybackProblem.unavailable);
    });

    test('returns PlaybackProblem.unavailable for remove at matching revision', () async {
      final problem = await host.playbackApi.manageDownload(
        host.libraryRevision,
        'dl-1',
        'v1',
        OfflineAction.remove,
      );
      expect(problem, PlaybackProblem.unavailable);
    });

    test('returns PlaybackProblem.failed for stale revision', () async {
      final problem = await host.playbackApi.manageDownload(
        host.libraryRevision + 1,
        'dl-1',
        'v1',
        OfflineAction.cancel,
      );
      expect(problem, PlaybackProblem.failed);
    });
  });
}

/// A provider adapter whose [lyrics] throws a non-ProviderHostException to
/// exercise the generic catch-all failure mapping in fetchLyrics.
final class _ThrowingLyricsProviderAdapter extends _FakeLyricsProviderAdapter {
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
    throw StateError('synthetic non-provider failure');
  }
}
