import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/search/search_models.dart';

// -----------------------------------------------------------------------------
// Minimal fake Blood API v1 wire server for playlist.list support.
// Only implements the ops needed for BloodCoreHost.start() + playlist.list.
// -----------------------------------------------------------------------------

final class _MinimalFakeServer {
  _MinimalFakeServer({this.session = '101'});

  final String session;
  int _generation = 0;
  final List<({String id, String name})> _playlists = <({String id, String name})>[];

  void addPlaylist(String id, String name) {
    _playlists.add((id: id, name: name));
  }

  Future<List<String>> exchange(String raw) async {
    final cmd = (jsonDecode(raw) as Map).cast<String, Object?>();
    final id = cmd['id'] as String;
    final op = cmd['op'] as String;

    switch (op) {
      case 'hello':
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
          }),
        ];
      case 'attach':
        _generation++;
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
            'value': <String, Object?>{
              'client': <String, Object?>{'session': session, 'generation': '$_generation'},
              'active': null,
              'playing': null,
              'favorite': false,
            },
          }),
        ];
      case 'queue.page':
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
              'selected': null,
              'active': null,
              'shuffle': false,
              'repeat': 'off',
            },
          }),
        ];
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
      case 'playlist.directory_page':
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
              'total': '${_playlists.length}',
              'has_more': false,
              'rows': [
                for (final p in _playlists)
                  <String, Object?>{'id': p.id, 'name': p.name, 'revision': '1', 'count': '0'},
              ],
            },
          }),
        ];
      default:
        return <String>[
          jsonEncode(<String, Object?>{
            'v': 1,
            'kind': 'result',
            'id': id,
            'session': session,
            'status': 'applied',
            'change': null,
          }),
        ];
    }
  }
}

// -----------------------------------------------------------------------------
// Test fixtures
// -----------------------------------------------------------------------------

/// Seed catalog designed to expose premature-dedup bugs.
///
/// Tracks 101 and 102 share `albumId` but have different artist strings, so a
/// query matching only track 102's artist must still surface the shared album.
/// Tracks 201 and 202 share `artistId` but have different artist strings, so a
/// query matching only track 202's artist variant must still surface the
/// shared artist. Tracks 301/302 provide a normal album+artist pair for
/// kind-filter and opaque-ID assertions.
const List<BloodTrackMeta> _testCatalog = <BloodTrackMeta>[
  BloodTrackMeta(
    id: '101',
    title: 'First Light',
    artist: 'Alpha Artist',
    album: 'Shared Album',
    albumId: 'album:shared-album',
    artistId: 'artist:alpha-artist',
    durationMs: 200000,
  ),
  BloodTrackMeta(
    id: '102',
    title: 'Second Wind',
    artist: 'Beta Artist',
    album: 'Shared Album',
    albumId: 'album:shared-album',
    artistId: 'artist:beta-artist',
    durationMs: 210000,
  ),
  BloodTrackMeta(
    id: '201',
    title: 'Solo Piece',
    artist: 'The Collective',
    album: 'Album X',
    albumId: 'album:album-x',
    artistId: 'artist:the-collective',
    durationMs: 180000,
  ),
  BloodTrackMeta(
    id: '202',
    title: 'Collaboration',
    artist: 'The Collective feat. Guest Star',
    album: 'Album Y',
    albumId: 'album:album-y',
    artistId: 'artist:the-collective',
    durationMs: 220000,
  ),
  BloodTrackMeta(
    id: '301',
    title: 'Midnight Run',
    artist: 'Neon Skyline',
    album: 'Electric Dreams',
    albumId: 'album:electric-dreams',
    artistId: 'artist:neon-skyline',
    durationMs: 240000,
  ),
  BloodTrackMeta(
    id: '302',
    title: 'Daylight Fade',
    artist: 'Neon Skyline',
    album: 'Electric Dreams',
    albumId: 'album:electric-dreams',
    artistId: 'artist:neon-skyline',
    durationMs: 190000,
  ),
];

BloodCoreHost _buildHost({List<BloodTrackMeta>? seedCatalog}) => BloodCoreHost(
  transport: CallbackBloodTransport((_) async => const <String>[]),
  sessionId: 101,
  audioBridge: NoopBloodAudioBridge(),
  seedCatalog: seedCatalog ?? _testCatalog,
  positionTickInterval: null,
);

void main() {
  group('BloodSearchBackend local matching — premature dedup fix', () {
    test('album match is found when a later track matches but the first does not', () async {
      final host = _buildHost();
      // Query "Beta" matches only track 102's artist, not track 101's.
      // Both tracks share albumId 'album:shared-album'. The album must still
      // appear because the match check runs before the dedup check.
      final res = await host.searchBackend.searchLocal(
        'Beta',
        SearchUniverse.music,
        SearchKind.albums,
      );
      final albumHits = res.localHits.where((h) => h.kind == SearchKind.albums).toList();
      expect(albumHits, hasLength(1));
      expect(albumHits.single.id, 'album:shared-album');
      expect(albumHits.single.title, 'Shared Album');
      expect(albumHits.single.isLocal, isTrue);
    });

    test('artist match is found when a later track matches but the first does not', () async {
      final host = _buildHost();
      // Query "Guest Star" matches only track 202's artist variant, not
      // track 201's. Both share artistId 'artist:the-collective'.
      final res = await host.searchBackend.searchLocal(
        'Guest Star',
        SearchUniverse.music,
        SearchKind.artists,
      );
      final artistHits = res.localHits.where((h) => h.kind == SearchKind.artists).toList();
      expect(artistHits, hasLength(1));
      expect(artistHits.single.id, 'artist:the-collective');
      expect(artistHits.single.isLocal, isTrue);
    });

    test('album dedup still collapses duplicate album hits to one row', () async {
      final host = _buildHost();
      // "Shared Album" matches both tracks 101 and 102 via album name.
      // Only one album hit must be emitted despite two matching tracks.
      final res = await host.searchBackend.searchLocal(
        'Shared Album',
        SearchUniverse.music,
        SearchKind.albums,
      );
      final albumHits = res.localHits.where((h) => h.kind == SearchKind.albums).toList();
      expect(albumHits, hasLength(1));
      expect(albumHits.single.id, 'album:shared-album');
    });

    test('artist dedup still collapses duplicate artist hits to one row', () async {
      final host = _buildHost();
      // "Neon Skyline" matches both tracks 301 and 302 via artist name.
      // Only one artist hit must be emitted.
      final res = await host.searchBackend.searchLocal(
        'Neon Skyline',
        SearchUniverse.music,
        SearchKind.artists,
      );
      final artistHits = res.localHits.where((h) => h.kind == SearchKind.artists).toList();
      expect(artistHits, hasLength(1));
      expect(artistHits.single.id, 'artist:neon-skyline');
    });
  });

  group('BloodSearchBackend kind filters', () {
    test('SearchKind.tracks returns only track hits', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Neon',
        SearchUniverse.music,
        SearchKind.tracks,
      );
      expect(res.localHits, isNotEmpty);
      expect(res.localHits.every((h) => h.kind == SearchKind.tracks), isTrue);
    });

    test('SearchKind.albums returns only album hits', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Neon',
        SearchUniverse.music,
        SearchKind.albums,
      );
      expect(res.localHits, isNotEmpty);
      expect(res.localHits.every((h) => h.kind == SearchKind.albums), isTrue);
    });

    test('SearchKind.artists returns only artist hits', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Neon',
        SearchUniverse.music,
        SearchKind.artists,
      );
      expect(res.localHits, isNotEmpty);
      expect(res.localHits.every((h) => h.kind == SearchKind.artists), isTrue);
    });

    test('SearchKind.all returns tracks, albums, and artists', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Neon',
        SearchUniverse.music,
        SearchKind.all,
      );
      final kinds = res.localHits.map((h) => h.kind).toSet();
      expect(kinds, contains(SearchKind.tracks));
      expect(kinds, contains(SearchKind.albums));
      expect(kinds, contains(SearchKind.artists));
    });

    test('SearchKind.lyrics returns no local hits', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Neon',
        SearchUniverse.music,
        SearchKind.lyrics,
      );
      expect(res.localHits, isEmpty);
    });

    test('non-music universe returns no local hits', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Neon',
        SearchUniverse.video,
        SearchKind.all,
      );
      expect(res.localHits, isEmpty);
    });

    test('empty query returns no local hits', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal('   ', SearchUniverse.music, SearchKind.all);
      expect(res.localHits, isEmpty);
    });
  });

  group('BloodSearchBackend opaque ID preservation', () {
    test('track hits carry the canonical opaque track id', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Midnight Run',
        SearchUniverse.music,
        SearchKind.tracks,
      );
      final hit = res.localHits.single;
      expect(hit.id, '301');
      expect(hit.pluginId, isEmpty);
      expect(hit.providerId, isEmpty);
      expect(hit.isLocal, isTrue);
      expect(hit.hitKey, 'local/301');
    });

    test('album hits carry the opaque albumId', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Electric Dreams',
        SearchUniverse.music,
        SearchKind.albums,
      );
      final hit = res.localHits.single;
      expect(hit.id, 'album:electric-dreams');
      expect(hit.kind, SearchKind.albums);
      expect(hit.isLocal, isTrue);
    });

    test('artist hits carry the opaque artistId', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchLocal(
        'Neon Skyline',
        SearchUniverse.music,
        SearchKind.artists,
      );
      final hit = res.localHits.single;
      expect(hit.id, 'artist:neon-skyline');
      expect(hit.kind, SearchKind.artists);
      expect(hit.isLocal, isTrue);
    });
  });

  group('BloodSearchBackend playlist matching', () {
    late _MinimalFakeServer server;
    late BloodCoreHost host;

    setUp(() async {
      server = _MinimalFakeServer(session: '101');
      server.addPlaylist('5001', 'Late Night Drive');
      server.addPlaylist('9007199254740993', 'Morning Coffee');
      host = BloodCoreHost(
        transport: CallbackBloodTransport(server.exchange),
        sessionId: 101,
        audioBridge: NoopBloodAudioBridge(),
        seedCatalog: _testCatalog,
        positionTickInterval: null,
      );
      await host.start();
    });

    tearDown(() async {
      await host.dispose();
    });

    test('SearchKind.playlists returns only matching playlist hits', () async {
      final res = await host.searchBackend.searchLocal(
        'Late Night',
        SearchUniverse.music,
        SearchKind.playlists,
      );
      expect(res.localHits, hasLength(1));
      final hit = res.localHits.single;
      expect(hit.kind, SearchKind.playlists);
      expect(hit.id, '5001');
      expect(hit.title, 'Late Night Drive');
      expect(hit.isLocal, isTrue);
    });

    test('SearchKind.playlists excludes non-matching playlists', () async {
      final res = await host.searchBackend.searchLocal(
        'Nonexistent',
        SearchUniverse.music,
        SearchKind.playlists,
      );
      expect(res.localHits, isEmpty);
    });

    test('SearchKind.all includes playlist hits alongside track/album/artist hits', () async {
      final res = await host.searchBackend.searchLocal(
        'Neon',
        SearchUniverse.music,
        SearchKind.all,
      );
      // "Neon" matches tracks/albums/artists but no playlists.
      final kinds = res.localHits.map((h) => h.kind).toSet();
      expect(kinds, contains(SearchKind.tracks));
      expect(kinds, contains(SearchKind.albums));
      expect(kinds, contains(SearchKind.artists));
      expect(kinds, isNot(contains(SearchKind.playlists)));
    });

    test('SearchKind.all includes playlist hits when the query matches a playlist', () async {
      final res = await host.searchBackend.searchLocal(
        'Late Night',
        SearchUniverse.music,
        SearchKind.all,
      );
      final playlistHits = res.localHits.where((h) => h.kind == SearchKind.playlists).toList();
      expect(playlistHits, hasLength(1));
      expect(playlistHits.single.id, '5001');
    });

    test('playlist hits preserve the opaque playlist id', () async {
      final res = await host.searchBackend.searchLocal(
        'Morning Coffee',
        SearchUniverse.music,
        SearchKind.playlists,
      );
      final hit = res.localHits.single;
      expect(hit.id, '9007199254740993');
      expect(hit.pluginId, isEmpty);
      expect(hit.providerId, isEmpty);
      expect(hit.hitKey, 'local/9007199254740993');
    });
  });

  group('BloodSearchBackend searchUnified local hits', () {
    test('searchUnified includes local hits from _matchLocal', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchUnified(
        'Neon',
        SearchUniverse.music,
        SearchKind.all,
        false,
      );
      expect(res.localHits, isNotEmpty);
      final kinds = res.localHits.map((h) => h.kind).toSet();
      expect(kinds, contains(SearchKind.tracks));
    });

    test('searchUnified album dedup fix applies to local hits', () async {
      final host = _buildHost();
      final res = await host.searchBackend.searchUnified(
        'Beta',
        SearchUniverse.music,
        SearchKind.albums,
        false,
      );
      final albumHits = res.localHits.where((h) => h.kind == SearchKind.albums).toList();
      expect(albumHits, hasLength(1));
      expect(albumHits.single.id, 'album:shared-album');
    });
  });
}
