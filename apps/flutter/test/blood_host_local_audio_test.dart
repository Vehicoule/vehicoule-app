// End-to-end host wiring tests for user-picked local audio: native picker
// staging metadata -> OfflineStore verification/publication -> durable local
// catalog -> LocalAudioPort playback (never a provider fallback), including a
// cold restart over the same support directory.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/local_audio_import.dart';
import 'package:vehicoule/playback.g.dart';

final class _Wire {
  final String session = '301';
  int _generation = 0;
  int _nextEntrySerial = 1;
  int _nextLoadSerial = 100;
  int _seq = 0;

  final List<({LoadRef entry, String trackId})> entries = <({LoadRef entry, String trackId})>[];
  LoadRef? selected;
  LoadRef? activeLoad;
  String? currentTrackId;

  Map<String, Object?> _load(LoadRef load) => <String, Object?>{
    'session': load.session,
    'serial': load.serial,
  };

  Map<String, Object?>? _active() {
    final active = activeLoad;
    if (active == null) return null;
    return <String, Object?>{'load': _load(active), 'position_ms': '0'};
  }

  Map<String, Object?>? _playing() {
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

  List<String> _event(Map<String, Object?> change) {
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
            'active': _active(),
            'playing': _playing(),
            'favorite': false,
          },
        );
      case 'queue.list':
        return _applied(
          id,
          value: <String, Object?>{
            'entries': <Object?>[
              for (final row in entries)
                <String, Object?>{'entry': _load(row.entry), 'track_id': row.trackId},
            ],
            'selected': selected == null ? null : _load(selected!),
            'active': _active(),
          },
        );
      case 'queue.enqueue':
        final trackId = args['track_id'] as String;
        final entry = LoadRef(session, '${_nextEntrySerial++}');
        entries.add((entry: entry, trackId: trackId));
        final change = <String, Object?>{
          'kind': 'enqueued',
          'entry': _load(entry),
          'track_id': trackId,
          'queue_len': '${entries.length}',
        };
        return <String>[..._applied(id, change: change), ..._event(change)];
      case 'playback.play':
        final rawEntry = args['entry'];
        final target = rawEntry is Map
            ? LoadRef(rawEntry['session'] as String, rawEntry['serial'] as String)
            : selected;
        final index = entries.indexWhere((row) => row.entry == target);
        if (index < 0) return _refused(id, 'stale_load');
        selected = entries[index].entry;
        currentTrackId = entries[index].trackId;
        activeLoad = LoadRef(session, '${_nextLoadSerial++}');
        final change = <String, Object?>{
          'kind': 'playback',
          'playing': _playing(),
          'active': _active(),
        };
        return <String>[..._applied(id, change: change), ..._event(change)];
      case 'playback.pause':
        final load = (args['load'] as Map?)?.cast<String, Object?>();
        if (load == null ||
            activeLoad != LoadRef(load['session'] as String, load['serial'] as String)) {
          return _refused(id, 'stale_load');
        }
        activeLoad = null;
        currentTrackId = null;
        final change = <String, Object?>{'kind': 'playback', 'playing': null, 'active': null};
        return <String>[..._applied(id, change: change), ..._event(change)];
      case 'settings.get':
        return _applied(
          id,
          value: <String, Object?>{
            'language': 'en',
            'theme': 'system',
            'region': 'world',
            'disabled_providers': <Object?>[],
          },
        );
      case 'library.saved_page':
        return _applied(
          id,
          value: <String, Object?>{
            'revision': '1',
            'total': '0',
            'has_more': false,
            'rows': <Object?>[],
          },
        );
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

final class _FakeLocalAudio implements BloodAudioPort, LocalAudioPort {
  final StreamController<BloodAudioRemoteCommand> _remote =
      StreamController<BloodAudioRemoteCommand>.broadcast(sync: true);
  final List<Map<String, Object?>> remotePlays = <Map<String, Object?>>[];
  final List<Map<String, Object?>> localPlays = <Map<String, Object?>>[];

  @override
  Stream<BloodAudioRemoteCommand> get remoteCommands => _remote.stream;

  @override
  void startListening() {}

  @override
  Future<BloodAudioStatus?> play({
    String? title,
    String? artist,
    int? durationMs,
    int? positionMs,
    String? pluginId,
    String? providerId,
    int? providerHandle,
    String? artworkAsset,
  }) async {
    remotePlays.add(<String, Object?>{
      'title': title,
      'pluginId': pluginId,
      'providerId': providerId,
    });
    return null;
  }

  @override
  Future<BloodAudioStatus?> playLocal({
    required String localFileId,
    required String title,
    required String artist,
    required int durationMs,
    required int positionMs,
    String? artworkAsset,
  }) async {
    localPlays.add(<String, Object?>{
      'localFileId': localFileId,
      'title': title,
      'artist': artist,
      'durationMs': durationMs,
      'positionMs': positionMs,
      'artworkAsset': artworkAsset,
    });
    return null;
  }

  @override
  Future<BloodAudioStatus?> pause({int? positionMs}) async => null;

  @override
  Future<int?> seek(int positionMs) async => positionMs;

  @override
  Future<void> updateTrack({
    required String title,
    required String artist,
    required int durationMs,
    int positionMs = 0,
  }) async {}

  @override
  Future<BloodAudioStatus?> duck(double gain) async => null;

  @override
  Future<BloodAudioStatus?> status() async => null;

  @override
  Future<BloodAudioStatus?> stop() async => null;

  @override
  Future<void> dispose() => _remote.close();
}

BloodCoreHost _host(_Wire wire, _FakeLocalAudio audio, String supportDirectory) => BloodCoreHost(
  transport: CallbackBloodTransport(wire.exchange),
  sessionId: 301,
  audioBridge: audio,
  supportDirectory: supportDirectory,
  positionTickInterval: null,
);

PickedLocalAudio _picked(
  File file, {
  required int size,
  required String sha256Hex,
  String title = 'Local Song',
}) => PickedLocalAudio(
  file: file,
  title: title,
  artist: 'Local Artist',
  album: 'Local Album',
  durationMs: 42000,
  size: size,
  sha256: sha256Hex,
);

Future<File> _stage(Directory support, List<int> bytes) async {
  final incoming = Directory('${support.path}/offline-v1/incoming');
  await incoming.create(recursive: true);
  final file = File('${incoming.path}/123e4567-e89b-12d3-a456-426614174000.part');
  await file.writeAsBytes(bytes);
  return file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('imports, lists, plays locally and survives a cold restart', () async {
    final root = await Directory.systemTemp.createTemp('vehicoule-local-audio-');
    addTearDown(() => root.delete(recursive: true));
    final support = root.path;
    final bytes = List<int>.generate(96, (i) => (i * 7) & 0xff);
    final staged = await _stage(Directory(support), bytes);
    final digest = sha256.convert(bytes).toString();

    final wire = _Wire();
    final audio = _FakeLocalAudio();
    final host = _host(wire, audio, support);
    Player? lastPlayer;
    final eventsSub = host.events.listen((event) {
      if (event is Player) lastPlayer = event;
    });
    addTearDown(eventsSub.cancel);
    await host.start();
    addTearDown(host.dispose);
    final initialRevision = host.libraryRevision;

    final picked = _picked(staged, size: bytes.length, sha256Hex: digest);
    expect(await host.importLocalAudio(picked), AudioImportResult.imported);
    // The caller owns and removes the staging file after import settles.
    expect(await staged.exists(), isTrue);

    final published = Directory('$support/offline-v1/files')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.bin'))
        .toList();
    expect(published, hasLength(1));
    expect(await published.single.readAsBytes(), bytes);
    final fileId = published.single.uri.pathSegments.last.replaceFirst(RegExp(r'\.bin$'), '');
    expect(fileId, matches(RegExp(r'^[1-9][0-9]*$')));
    expect(host.libraryRevision, greaterThan(initialRevision));

    final page = await host.playbackApi.localTracks(host.libraryRevision, null, 0, 10);
    expect(page, isNotNull);
    expect(page!.tracks, hasLength(1));
    final track = page.tracks.single;
    expect(track.id, BloodCoreHost.deriveTrackId('local', fileId));
    expect(track.imported, isTrue);
    expect(track.title, 'Local Song');
    expect(track.artist, 'Local Artist');
    await Future<void>.delayed(Duration.zero);
    expect(
      lastPlayer?.choices?.where((item) => item.id == track.id && item.imported == true),
      hasLength(1),
    );

    final problem = await host.playbackApi.send(
      PlaybackCommand(action: PlaybackAction.start, mediaId: track.id, playing: true, liked: false),
    );
    expect(problem, isNull);
    expect(audio.localPlays, hasLength(1));
    expect(audio.localPlays.single['localFileId'], fileId);
    expect(audio.localPlays.single['title'], 'Local Song');
    expect(audio.localPlays.single['durationMs'], 42000);
    expect(audio.remotePlays, isEmpty);
    await host.dispose();

    // Cold restart over the same support directory.
    final restartedWire = _Wire();
    final restartedAudio = _FakeLocalAudio();
    final restarted = _host(restartedWire, restartedAudio, support);
    addTearDown(restarted.dispose);
    await restarted.start();
    final restartedPage = await restarted.playbackApi.localTracks(
      restarted.libraryRevision,
      null,
      0,
      10,
    );
    expect(restartedPage, isNotNull);
    expect(restartedPage!.tracks.map((t) => t.id), <String>[track.id]);
    expect(restartedPage.tracks.single.imported, isTrue);
    final restartProblem = await restarted.playbackApi.send(
      PlaybackCommand(action: PlaybackAction.start, mediaId: track.id, playing: true, liked: false),
    );
    expect(restartProblem, isNull);
    expect(restartedAudio.localPlays, hasLength(1));
    expect(restartedAudio.localPlays.single['localFileId'], fileId);
    expect(restartedAudio.remotePlays, isEmpty);
  });

  test('digest mismatch refuses the import and never publishes a copy', () async {
    final root = await Directory.systemTemp.createTemp('vehicoule-local-audio-');
    addTearDown(() => root.delete(recursive: true));
    final support = root.path;
    final bytes = List<int>.generate(64, (i) => i);
    final staged = await _stage(Directory(support), bytes);

    final wire = _Wire();
    final audio = _FakeLocalAudio();
    final host = _host(wire, audio, support);
    await host.start();
    addTearDown(host.dispose);

    final picked = _picked(staged, size: bytes.length, sha256Hex: '0' * 64);
    expect(await host.importLocalAudio(picked), AudioImportResult.invalidAudio);
    final published = Directory('$support/offline-v1/files')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.bin'))
        .toList();
    expect(published, isEmpty);
    final page = await host.playbackApi.localTracks(host.libraryRevision, null, 0, 10);
    expect(page, isNotNull);
    expect(page!.tracks, isEmpty);
    final manifest = jsonDecode(await File('$support/offline-v1/manifest.json').readAsString());
    expect((manifest as Map)['jobs'], isEmpty);
  });

  test('missing staging file is rejected as invalid audio', () async {
    final root = await Directory.systemTemp.createTemp('vehicoule-local-audio-');
    addTearDown(() => root.delete(recursive: true));
    final support = root.path;
    final missing = File('$support/offline-v1/incoming/123e4567-e89b-12d3-a456-426614174000.part');

    final wire = _Wire();
    final audio = _FakeLocalAudio();
    final host = _host(wire, audio, support);
    await host.start();
    addTearDown(host.dispose);

    final picked = _picked(missing, size: 32, sha256Hex: 'a' * 64);
    expect(await host.importLocalAudio(picked), AudioImportResult.invalidAudio);
    expect(audio.localPlays, isEmpty);
    expect(audio.remotePlays, isEmpty);
  });
}
