// End-to-end host wiring tests for M6 provider downloads: typed native
// channel validation (including URL-key rejection), the durable downloads
// catalog, the Blood `download.*` orchestration flows, native event pump with
// error mapping, cold-start reconciliation, offlinePage/manageDownload
// mapping, playLocal preference for published copies, and the player-actions
// gateway. All fakes are in-memory; no network, device or real media.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/blood_provider_client.dart';
import 'package:vehicoule/blood/download_client.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_actions.dart';

// -----------------------------------------------------------------------------
// Fake Blood wire server with a download.* registry
// -----------------------------------------------------------------------------

final class _FakeJob {
  _FakeJob(this.jobId, this.sourceId, this.trackId);

  final String jobId;
  final String sourceId;
  final String trackId;
  String phase = 'active';
  int serial = 1;
  String bytes = '0';
  String? error;

  bool get unfinished => phase == 'active' || phase == 'paused' || phase == 'verifying';
}

final class _FakeWire {
  final String session = '301';
  int _generation = 0;
  int _nextEntrySerial = 1;
  int _nextLoadSerial = 100;
  int _seq = 0;

  final List<({LoadRef entry, String trackId})> entries = <({LoadRef entry, String trackId})>[];
  LoadRef? selected;
  LoadRef? activeLoad;
  String? currentTrackId;

  final Map<String, _FakeJob> jobs = <String, _FakeJob>{};
  final List<({String job, String sourceId, String trackId, String pluginId, String providerId})>
  startLog =
      <({String job, String sourceId, String trackId, String pluginId, String providerId})>[];
  final List<({String job, String event, String? bytes, String? error})> pumpLog =
      <({String job, String event, String? bytes, String? error})>[];
  final List<String> restoreLog = <String>[];
  final List<String> removeLog = <String>[];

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

  Map<String, Object?> _attemptJson(_FakeJob job) => <String, Object?>{
    'job': job.jobId,
    'serial': '${job.serial}',
  };

  ({String job, String serial})? _ticket(Map<String, Object?> args) {
    final raw = args['attempt'];
    if (raw is! Map) return null;
    final job = raw['job'];
    final serial = raw['serial'];
    if (job is! String || serial is! String) return null;
    return (job: job, serial: serial);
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
        activeLoad = null;
        currentTrackId = null;
        final change = <String, Object?>{'kind': 'playback', 'playing': null, 'active': null};
        return <String>[..._applied(id, change: change), ..._event(change)];
      case 'position':
        return _applied(id);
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
      case 'download.start':
        return _downloadStart(id, args);
      case 'download.list':
        return _applied(
          id,
          value: <String, Object?>{
            'revision': '1',
            'total': '${jobs.length}',
            'has_more': false,
            'rows': <Object?>[
              for (final job in jobs.values)
                <String, Object?>{
                  'job': job.jobId,
                  'source_id': job.sourceId,
                  'item': <String, Object?>{'kind': 'track', 'id': job.trackId},
                  'phase': job.phase,
                  'bytes': job.bytes,
                  'attempt': _attemptJson(job),
                  if (job.error != null) 'error': job.error,
                },
            ],
          },
        );
      case 'download.pause':
        return _downloadPause(id, args, resume: false);
      case 'download.resume':
        return _downloadPause(id, args, resume: true);
      case 'download.cancel':
        return _downloadCancel(id, args);
      case 'download.retry':
        return _downloadRetry(id, args);
      case 'download.remove':
        return _downloadRemove(id, args);
      case 'download.event':
        return _downloadEvent(id, args);
      case 'download.restore':
        return _downloadRestore(id, args);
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

  List<String> _downloadStart(String id, Map<String, Object?> args) {
    final job = args['job'] as String;
    final sourceId = args['source_id'] as String;
    final item = (args['item'] as Map).cast<String, Object?>();
    final trackId = item['id'] as String;
    final pluginId = args['plugin_id'] as String;
    final providerId = args['provider_id'] as String;
    final existing = jobs[job];
    if (existing != null) {
      if (existing.sourceId != sourceId || existing.trackId != trackId) {
        return _refused(id, 'download_conflict');
      }
      if (existing.phase == 'cancelled' ||
          existing.phase == 'failed' ||
          existing.phase == 'revoked') {
        existing.serial += 1;
        existing.phase = 'active';
        existing.bytes = '0';
        existing.error = null;
      }
      return _applied(
        id,
        value: <String, Object?>{
          'job': job,
          'source_id': sourceId,
          'attempt': _attemptJson(existing),
          'phase': existing.phase,
        },
      );
    }
    if (jobs.values.any((j) => j.trackId == trackId) ||
        jobs.values.any((j) => j.sourceId == sourceId)) {
      return _refused(id, 'download_conflict');
    }
    if (jobs.values.where((j) => j.unfinished).length >= 3) {
      return _refused(id, 'download_bound');
    }
    final created = _FakeJob(job, sourceId, trackId);
    jobs[job] = created;
    startLog.add((
      job: job,
      sourceId: sourceId,
      trackId: trackId,
      pluginId: pluginId,
      providerId: providerId,
    ));
    return _applied(
      id,
      value: <String, Object?>{
        'job': job,
        'source_id': sourceId,
        'attempt': _attemptJson(created),
        'phase': created.phase,
      },
    );
  }

  List<String> _downloadPause(String id, Map<String, Object?> args, {required bool resume}) {
    final jobId = args['job'] as String;
    final job = jobs[jobId];
    if (job == null) return _refused(id, 'missing_download');
    final ticket = _ticket(args);
    if (ticket == null ||
        ticket.job != jobId ||
        ticket.serial != '${job.serial}' ||
        args['source_id'] != job.sourceId) {
      return _refused(id, 'stale_attempt');
    }
    if (resume) {
      if (job.phase == 'paused') {
        job.serial += 1;
        job.phase = 'active';
      }
    } else if (job.phase == 'active') {
      job.phase = 'paused';
    }
    return _applied(
      id,
      value: <String, Object?>{'job': jobId, 'phase': job.phase, 'attempt': _attemptJson(job)},
    );
  }

  List<String> _downloadCancel(String id, Map<String, Object?> args) {
    final jobId = args['job'] as String;
    final job = jobs[jobId];
    if (job == null) return _applied(id);
    final ticket = _ticket(args);
    if (ticket == null || ticket.serial != '${job.serial}' || args['source_id'] != job.sourceId) {
      return _refused(id, 'stale_attempt');
    }
    if (job.phase == 'active' || job.phase == 'paused' || job.phase == 'verifying') {
      job.phase = 'cancelled';
      job.error = 'cancelled';
    }
    return _applied(id, value: <String, Object?>{'job': jobId, 'phase': job.phase});
  }

  List<String> _downloadRetry(String id, Map<String, Object?> args) {
    final jobId = args['job'] as String;
    final job = jobs[jobId];
    if (job == null) return _refused(id, 'missing_download');
    if (args['source_id'] != job.sourceId) return _refused(id, 'stale_attempt');
    if (job.phase == 'cancelled' || job.phase == 'failed' || job.phase == 'revoked') {
      job.serial += 1;
      job.phase = 'active';
      job.bytes = '0';
      job.error = null;
    }
    return _applied(
      id,
      value: <String, Object?>{
        'job': jobId,
        'source_id': job.sourceId,
        'attempt': _attemptJson(job),
        'phase': job.phase,
      },
    );
  }

  List<String> _downloadRemove(String id, Map<String, Object?> args) {
    final jobId = args['job'] as String;
    final job = jobs[jobId];
    if (job == null) return _applied(id);
    final ticket = _ticket(args);
    if (ticket == null || ticket.serial != '${job.serial}' || args['source_id'] != job.sourceId) {
      return _refused(id, 'stale_attempt');
    }
    removeLog.add(jobId);
    jobs.remove(jobId);
    return _applied(id, value: <String, Object?>{'job': jobId, 'phase': 'revoked'});
  }

  List<String> _downloadEvent(String id, Map<String, Object?> args) {
    final jobId = args['job'] as String;
    final job = jobs[jobId];
    final event = args['event'] as String;
    final bytes = args['bytes'] as String?;
    final error = args['error'] as String?;
    pumpLog.add((job: jobId, event: event, bytes: bytes, error: error));
    if (job == null) return _applied(id);
    final ticket = _ticket(args);
    if (ticket == null || ticket.serial != '${job.serial}' || args['source_id'] != job.sourceId) {
      return _applied(id);
    }
    switch (event) {
      case 'progress':
        final next = int.parse(bytes ?? '0');
        if (job.phase != 'active' || next <= int.parse(job.bytes)) return _applied(id);
        job.bytes = bytes!;
      case 'complete':
        if (job.phase != 'active') return _applied(id);
        job.phase = 'verifying';
      case 'verified':
        if (job.phase != 'verifying') return _applied(id);
        job.phase = 'published';
      case 'failed':
        if (job.phase != 'active' && job.phase != 'verifying') return _applied(id);
        job.phase = 'failed';
        job.error = error;
    }
    return _applied(
      id,
      value: <String, Object?>{
        'job': jobId,
        'phase': job.phase,
        'bytes': job.bytes,
        if (job.error != null) 'error': job.error,
      },
    );
  }

  List<String> _downloadRestore(String id, Map<String, Object?> args) {
    final jobId = args['job'] as String;
    final sourceId = args['source_id'] as String;
    final item = (args['item'] as Map).cast<String, Object?>();
    final trackId = item['id'] as String;
    if (jobs.containsKey(jobId) ||
        jobs.values.any((j) => j.trackId == trackId) ||
        jobs.values.any((j) => j.sourceId == sourceId)) {
      return _refused(id, 'download_conflict');
    }
    final restored = _FakeJob(jobId, sourceId, trackId)
      ..phase = 'published'
      ..bytes = '0';
    jobs[jobId] = restored;
    restoreLog.add(jobId);
    return _applied(
      id,
      value: <String, Object?>{'job': jobId, 'source_id': sourceId, 'phase': 'published'},
    );
  }
}

// -----------------------------------------------------------------------------
// Fake native download channel driver
// -----------------------------------------------------------------------------

final class _FakeDownloadDriver implements BloodDownloadChannelDriver {
  final StreamController<Object?> _events = StreamController<Object?>.broadcast(sync: true);
  final List<({String method, Map<String, Object?> args})> calls =
      <({String method, Map<String, Object?> args})>[];
  final List<Map<String, Object?>> listRows = <Map<String, Object?>>[];
  final Map<String, PlatformException> errors = <String, PlatformException>{};
  Object? Function(String method, Map<String, Object?> args)? onInvoke;

  @override
  Future<Object?> invoke(String method, Map<String, Object?> arguments) async {
    calls.add((method: method, args: Map<String, Object?>.of(arguments)));
    final error = errors[method];
    if (error != null) throw error;
    final override = onInvoke;
    if (override != null) return override(method, arguments);
    switch (method) {
      case 'startDownload':
        return <String, Object?>{'jobId': arguments['jobId'], 'state': 'downloading', 'bytes': '0'};
      case 'pauseDownload':
        return <String, Object?>{'jobId': arguments['jobId'], 'state': 'paused', 'bytes': '0'};
      case 'resumeDownload':
        return <String, Object?>{'jobId': arguments['jobId'], 'state': 'downloading', 'bytes': '0'};
      case 'cancelDownload':
        return <String, Object?>{'jobId': arguments['jobId'], 'state': 'cancelled'};
      case 'removeDownload':
        return <String, Object?>{'jobId': arguments['jobId'], 'state': 'removed'};
      case 'listDownloads':
        return <String, Object?>{'downloads': List<Map<String, Object?>>.of(listRows)};
    }
    throw UnimplementedError(method);
  }

  void emit(Map<String, Object?> event) => _events.add(event);

  List<({String method, Map<String, Object?> args})> callsTo(String method) =>
      calls.where((call) => call.method == method).toList();

  @override
  Stream<Object?> get events => _events.stream;

  Future<void> close() => _events.close();
}

// -----------------------------------------------------------------------------
// Fake audio bridge and provider adapter
// -----------------------------------------------------------------------------

final class _FakeAudio implements BloodAudioPort, LocalAudioPort {
  final StreamController<BloodAudioRemoteCommand> _remote =
      StreamController<BloodAudioRemoteCommand>.broadcast(sync: true);
  final List<Map<String, Object?>> remotePlays = <Map<String, Object?>>[];
  final List<Map<String, Object?>> localPlays = <Map<String, Object?>>[];
  String? localEngineError;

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
    });
    final error = localEngineError;
    if (error == null) return null;
    return BloodAudioStatus(
      playing: false,
      sessionActive: false,
      playbackState: 1,
      playState: 1,
      framesWritten: 0,
      positionMs: 0,
      durationMs: durationMs,
      gain: 1,
      title: title,
      artist: artist,
      nowPlayingTitle: title,
      mode: 'local',
      engineError: error,
    );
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

final class _FakeProviders implements BloodProviderAdapter {
  @override
  int get nativeHandle => 4242;

  @override
  String? get libraryPath => null;

  @override
  ProviderStatus status() =>
      ProviderStatus(liveMode: false, plugins: const <ProviderPluginStatus>[]);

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
  }) => throw UnimplementedError('search');

  @override
  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient}) =>
      throw UnimplementedError('resolve');

  @override
  ProviderLyricsResult lyrics(
    String pluginId, {
    required String title,
    required String artist,
    List<String>? artists,
    String? album,
    int? durationMs,
    String? isrc,
  }) => throw UnimplementedError('lyrics');

  @override
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  }) => throw UnimplementedError('lyricsSearch');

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
      throw UnimplementedError('catalogExplore');

  @override
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl}) =>
      throw UnimplementedError('catalogMoodsGenres');

  @override
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) => throw UnimplementedError('catalogCategory');

  @override
  ProviderArtworkBytes? fetchArtwork(String token) => null;

  @override
  bool close() => true;
}

// -----------------------------------------------------------------------------
// Harness
// -----------------------------------------------------------------------------

final class _Clock {
  int now = 100000;
}

final class _Harness {
  _Harness(this.supportDir)
    : wire = _FakeWire(),
      driver = _FakeDownloadDriver(),
      audio = _FakeAudio(),
      providers = _FakeProviders(),
      clock = _Clock();

  final String supportDir;
  final _FakeWire wire;
  final _FakeDownloadDriver driver;
  final _FakeAudio audio;
  final _FakeProviders providers;
  final _Clock clock;
  BloodCoreHost? host;

  static const String pluginId = 'org.vehicoule.ytm';

  String trackIdFor(String providerId) => BloodCoreHost.deriveTrackId(pluginId, providerId);

  void registerTrack(String providerId, {String title = 'Song'}) {
    final trackId = trackIdFor(providerId);
    host!.registerTrackMeta(
      BloodTrackMeta(
        id: trackId,
        title: title,
        artist: 'Artist',
        album: 'Album',
        albumId: 'album:x',
        artistId: 'artist:x',
        durationMs: 210000,
        pluginId: pluginId,
        providerId: providerId,
      ),
    );
  }

  Future<void> start() async {
    host = BloodCoreHost(
      transport: CallbackBloodTransport(wire.exchange),
      sessionId: 301,
      providers: providers,
      audioBridge: audio,
      downloadClient: BloodDownloadClient(driver: driver),
      supportDirectory: supportDir,
      positionTickInterval: null,
      monotonicNowMs: () => clock.now,
    );
    await host!.start();
  }

  Future<void> dispose() async {
    await host?.dispose();
    host = null;
    await driver.close();
  }
}

/// Flushes microtask and event-loop work: pump chains, unawaited persists and
/// broadcast event delivery all settle within a bounded number of turns.
Future<void> flush() async {
  for (var i = 0; i < 60; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  // Let unawaited best-effort catalog tmp+rename writes reach the filesystem
  // before tests inspect downloads_catalog.json directly (slower on CI hosts).
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

/// Polls the durable catalog until [matches] accepts its single row (or a
/// short timeout elapses), avoiding filesystem timing flakes on CI.
Future<List<Object?>> _waitForSingleCatalogRow(
  String supportDir,
  bool Function(List<Object?> row) matches, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    try {
      final rows = catalogRows(supportDir);
      if (rows.length == 1 && matches(rows.single)) return rows.single;
    } catch (_) {
      // The file may be between rename steps; retry until the deadline.
    }
    if (!DateTime.now().isBefore(deadline)) {
      return catalogRows(supportDir).single;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<_Harness> _makeHarness() async {
  final root = await Directory.systemTemp.createTemp('vehicoule-downloads-');
  final harness = _Harness(root.path);
  addTearDown(() async {
    await harness.dispose();
    await root.delete(recursive: true);
  });
  await harness.start();
  return harness;
}

Map<String, Object?> readCatalog(String supportDir) =>
    (jsonDecode(File('$supportDir/downloads_catalog.json').readAsStringSync()) as Map)
        .cast<String, Object?>();

List<List<Object?>> catalogRows(String supportDir) =>
    (readCatalog(supportDir)['downloads'] as List).cast<List<Object?>>();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BloodDownloadClient validation', () {
    test('accepts well-formed replies and decodes events', () async {
      final driver = _FakeDownloadDriver();
      addTearDown(driver.close);
      final client = BloodDownloadClient(driver: driver);
      addTearDown(client.dispose);

      final reply = await client.startDownload(
        jobId: '11',
        attempt: '1',
        sourceId: '12',
        pluginId: 'org.vehicoule.ytm',
        providerId: 'video-1',
        providerHandle: 4242,
      );
      expect(reply.jobId, '11');
      expect(reply.state, 'downloading');
      expect(reply.bytes, '0');
      final call = driver.callsTo('startDownload').single;
      expect(call.args['pluginId'], 'org.vehicoule.ytm');
      expect(call.args['providerHandle'], 4242);

      driver.listRows.add(<String, Object?>{
        'jobId': '11',
        'sourceId': '12',
        'state': 'published',
        'bytes': '4096',
        'totalBytes': '4096',
        'sha256': 'a' * 64,
      });
      final rows = await client.listDownloads();
      expect(rows, hasLength(1));
      expect(rows.single.state, 'published');
      expect(rows.single.sha256, 'a' * 64);

      final events = <BloodDownloadEvent>[];
      final sub = client.events.listen(events.add);
      addTearDown(sub.cancel);
      driver.emit(<String, Object?>{
        'jobId': '11',
        'attempt': '1',
        'action': 'progress',
        'bytes': '1024',
        'totalBytes': '4096',
      });
      driver.emit(<String, Object?>{
        'jobId': '11',
        'attempt': '1',
        'action': 'failed',
        'bytes': '1024',
        'error': 'digest_mismatch',
        'retryAfterMs': 5000,
      });
      await flush();
      expect(events, hasLength(2));
      expect(events[0].action, 'progress');
      expect(events[0].bytes, '1024');
      expect(events[0].totalBytes, '4096');
      expect(events[1].action, 'failed');
      expect(events[1].error, 'digest_mismatch');
      expect(events[1].retryAfterMs, 5000);
    });

    test('rejects replies carrying url/headers/path/uri/credentials keys', () async {
      final driver = _FakeDownloadDriver();
      addTearDown(driver.close);
      final client = BloodDownloadClient(driver: driver);
      addTearDown(client.dispose);

      driver.onInvoke = (method, args) => <String, Object?>{
        'jobId': args['jobId'],
        'state': 'downloading',
        'bytes': '0',
        'url': 'https://evil.example/stream',
      };
      await expectLater(
        client.pauseDownload('11', '1'),
        throwsA(isA<BloodDownloadException>().having((e) => e.code, 'code', 'invalid_reply')),
      );

      driver.onInvoke = (method, args) => <String, Object?>{
        'downloads': <Object?>[
          <String, Object?>{
            'jobId': '11',
            'sourceId': '12',
            'state': 'published',
            'bytes': '1',
            'meta': <String, Object?>{'path': '/etc/passwd'},
          },
        ],
      };
      await expectLater(
        client.listDownloads(),
        throwsA(isA<BloodDownloadException>().having((e) => e.code, 'code', 'invalid_reply')),
      );

      // Events carrying forbidden keys are skipped, never surfaced.
      driver.onInvoke = null;
      final events = <BloodDownloadEvent>[];
      final sub = client.events.listen(events.add);
      addTearDown(sub.cancel);
      driver.emit(<String, Object?>{
        'jobId': '11',
        'attempt': '1',
        'action': 'progress',
        'bytes': '1',
        'headers': <String, Object?>{'Authorization': 'secret'},
      });
      driver.emit(<String, Object?>{
        'jobId': '11',
        'attempt': '1',
        'action': 'progress',
        'bytes': '2',
      });
      await flush();
      expect(events, hasLength(1));
      expect(events.single.bytes, '2');
    });

    test('rejects non-canonical u64, bad states, bad sha256 and unbounded retryAfterMs', () async {
      final driver = _FakeDownloadDriver();
      addTearDown(driver.close);
      final client = BloodDownloadClient(driver: driver);
      addTearDown(client.dispose);

      driver.onInvoke = (method, args) => <String, Object?>{
        'jobId': args['jobId'],
        'state': 'downloading',
        'bytes': '007',
      };
      await expectLater(
        client.pauseDownload('11', '1'),
        throwsA(isA<BloodDownloadException>().having((e) => e.code, 'code', 'invalid_reply')),
      );

      driver.onInvoke = (method, args) => <String, Object?>{
        'jobId': args['jobId'],
        'state': 'bogus',
        'bytes': '0',
      };
      await expectLater(
        client.pauseDownload('11', '1'),
        throwsA(isA<BloodDownloadException>().having((e) => e.code, 'code', 'invalid_reply')),
      );

      driver.onInvoke = (method, args) => <String, Object?>{
        'downloads': <Object?>[
          <String, Object?>{
            'jobId': '11',
            'sourceId': '12',
            'state': 'published',
            'bytes': '1',
            'sha256': 'NOTHEX',
          },
        ],
      };
      await expectLater(
        client.listDownloads(),
        throwsA(isA<BloodDownloadException>().having((e) => e.code, 'code', 'invalid_reply')),
      );

      // Unbounded retryAfterMs events are skipped.
      driver.onInvoke = null;
      final events = <BloodDownloadEvent>[];
      final sub = client.events.listen(events.add);
      addTearDown(sub.cancel);
      driver.emit(<String, Object?>{
        'jobId': '11',
        'attempt': '1',
        'action': 'paused',
        'bytes': '1',
        'retryAfterMs': 99999999,
      });
      driver.emit(<String, Object?>{
        'jobId': '11',
        'attempt': '1',
        'action': 'paused',
        'bytes': '1',
        'retryAfterMs': 60000,
      });
      await flush();
      expect(events, hasLength(1));
      expect(events.single.retryAfterMs, 60000);
    });

    test(
      'missing native channel surfaces channel_unavailable; native errors keep their code',
      () async {
        final driver = _FakeDownloadDriver();
        addTearDown(driver.close);
        final client = BloodDownloadClient(driver: driver);
        addTearDown(client.dispose);

        driver.onInvoke = (method, args) {
          throw MissingPluginException('no channel');
        };
        await expectLater(
          client.listDownloads(),
          throwsA(
            isA<BloodDownloadException>().having((e) => e.code, 'code', 'channel_unavailable'),
          ),
        );

        driver.onInvoke = null;
        driver.errors['listDownloads'] = PlatformException(
          code: 'quota_exceeded',
          message: 'offline-v1 quota exhausted',
        );
        await expectLater(
          client.listDownloads(),
          throwsA(
            isA<BloodDownloadException>()
                .having((e) => e.code, 'code', 'quota_exceeded')
                .having((e) => e.message, 'message', 'offline-v1 quota exhausted'),
          ),
        );
      },
    );
  });

  group('BloodCoreHost download orchestration', () {
    test(
      'start → progress → complete → verified → published with offlinePage and playLocal',
      () async {
        final h = await _makeHarness();
        final host = h.host!;
        h.registerTrack('video-1');
        final trackId = h.trackIdFor('video-1');

        expect(await host.startTrackDownload(trackId), isTrue);

        // Blood received the start with u64 wire identities; native received
        // the catalogue tokens and the provider handle.
        expect(h.wire.startLog, hasLength(1));
        final started = h.wire.startLog.single;
        expect(started.trackId, trackId);
        expect(started.pluginId, '1'); // org.vehicoule.ytm numeric identity
        expect(RegExp(r'^[1-9][0-9]*$').hasMatch(started.providerId), isTrue);
        expect(RegExp(r'^[1-9][0-9]*$').hasMatch(started.job), isTrue);
        expect(RegExp(r'^[1-9][0-9]*$').hasMatch(started.sourceId), isTrue);
        expect(started.job, isNot(started.sourceId));
        final nativeStart = h.driver.callsTo('startDownload').single;
        expect(nativeStart.args['jobId'], started.job);
        expect(nativeStart.args['sourceId'], started.sourceId);
        expect(nativeStart.args['attempt'], '1');
        expect(nativeStart.args['pluginId'], 'org.vehicoule.ytm');
        expect(nativeStart.args['providerId'], 'video-1');
        expect(nativeStart.args['providerHandle'], 4242);

        // Catalog persisted with the active record.
        final rows = catalogRows(h.supportDir);
        expect(rows, hasLength(1));
        expect(rows.single, contains(started.job));

        // Transfers page lists the unfinished job; copies page is empty.
        final rev = host.libraryRevision;
        final transfers = await host.playbackApi.offlinePage(rev, true, 0, 10);
        expect(transfers, isNotNull);
        expect(transfers!.items, hasLength(1));
        final entry = transfers.items.single;
        expect(entry.id, started.job);
        expect(entry.version, '1');
        expect(entry.universe, OfflineUniverse.music);
        expect(entry.status, OfflineStatus.downloading);
        expect(entry.playable, isFalse);
        expect(entry.canCancel, isTrue);
        expect(entry.canRetry, isFalse);
        expect(entry.canRemove, isFalse);
        expect(entry.downloadedBytes, 0);
        expect(entry.item.id, trackId);
        expect(entry.item.downloadId, started.job);
        final copies = await host.playbackApi.offlinePage(rev, false, 0, 10);
        expect(copies!.items, isEmpty);

        // Progress pumps to Blood (throttled) and updates the catalog.
        h.clock.now += 1000;
        h.driver.emit(<String, Object?>{
          'jobId': started.job,
          'attempt': '1',
          'action': 'progress',
          'bytes': '1024',
          'totalBytes': '4096',
        });
        await flush();
        expect(h.wire.jobs[started.job]!.bytes, '1024');
        expect(h.wire.jobs[started.job]!.phase, 'active');
        final transfers2 = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
        expect(transfers2!.items.single.downloadedBytes, 1024);
        expect(transfers2.items.single.totalBytes, 4096);

        // Complete → verifying on both sides.
        h.driver.emit(<String, Object?>{
          'jobId': started.job,
          'attempt': '1',
          'action': 'complete',
          'bytes': '4096',
          'totalBytes': '4096',
        });
        await flush();
        expect(h.wire.jobs[started.job]!.phase, 'verifying');
        final verifying = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
        expect(verifying!.items.single.status, OfflineStatus.downloading);

        // Verified → published; the digest refresh reads the native list row.
        h.driver.listRows.add(<String, Object?>{
          'jobId': started.job,
          'sourceId': started.sourceId,
          'state': 'published',
          'bytes': '4096',
          'totalBytes': '4096',
          'sha256': 'a' * 64,
        });
        h.driver.emit(<String, Object?>{
          'jobId': started.job,
          'attempt': '1',
          'action': 'verified',
          'bytes': '4096',
          'totalBytes': '4096',
        });
        await flush();
        expect(h.wire.jobs[started.job]!.phase, 'published');
        final publishedRow = await _waitForSingleCatalogRow(
          h.supportDir,
          (row) => row.contains('published') && row.contains('a' * 64),
        );
        expect(publishedRow, contains('published'));
        expect(publishedRow, contains('a' * 64));

        final copiesPage = await host.playbackApi.offlinePage(host.libraryRevision, false, 0, 10);
        expect(copiesPage!.items, hasLength(1));
        final copy = copiesPage.items.single;
        expect(copy.status, OfflineStatus.completed);
        expect(copy.playable, isTrue);
        expect(copy.reclaimableBytes, 4096);
        expect(copy.downloadedBytes, 4096);
        expect(copy.canRemove, isTrue);
        expect(copy.canCancel, isFalse);
        final transfersPage = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
        expect(transfersPage!.items, isEmpty);

        // Revision fence.
        expect(await host.playbackApi.offlinePage(host.libraryRevision - 1, false, 0, 10), isNull);

        // Playback prefers the published copy through playLocal.
        final publishedFile = File('${h.supportDir}/offline-v1/files/${started.sourceId}.bin');
        await publishedFile.parent.create(recursive: true);
        await publishedFile.writeAsBytes(List<int>.filled(64, 7));
        final problem = await host.playbackApi.send(
          PlaybackCommand(
            action: PlaybackAction.start,
            mediaId: trackId,
            playing: true,
            liked: false,
          ),
        );
        expect(problem, isNull);
        expect(h.audio.localPlays, hasLength(1));
        expect(h.audio.localPlays.single['localFileId'], started.sourceId);
        expect(h.audio.remotePlays, isEmpty);
      },
    );

    test('native start failure pumps failed to Blood and marks the catalog failed', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      final trackId = h.trackIdFor('video-1');

      h.driver.errors['startDownload'] = PlatformException(
        code: 'failed',
        message: 'storage_unavailable',
      );
      expect(await host.startTrackDownload(trackId), isFalse);
      await flush();

      final started = h.wire.startLog.single;
      expect(h.wire.jobs[started.job]!.phase, 'failed');
      final failedPumps = h.wire.pumpLog.where((p) => p.event == 'failed').toList();
      expect(failedPumps, hasLength(1));
      expect(failedPumps.single.error, 'transfer'); // unknown name stays transfer
      expect(catalogRows(h.supportDir).single, contains('failed'));

      final transfers = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
      expect(transfers!.items.single.status, OfflineStatus.failed);
      expect(transfers.items.single.canRetry, isTrue);
      expect(transfers.items.single.canRemove, isTrue);
    });

    test('native reply with a URL key fails the start cleanly', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      final trackId = h.trackIdFor('video-1');

      h.driver.onInvoke = (method, args) => <String, Object?>{
        'jobId': args['jobId'],
        'state': 'downloading',
        'bytes': '0',
        'url': 'https://evil.example/stream',
      };
      expect(await host.startTrackDownload(trackId), isFalse);
      await flush();
      final started = h.wire.startLog.single;
      expect(h.wire.jobs[started.job]!.phase, 'failed');
      expect(catalogRows(h.supportDir).single, contains('failed'));
    });

    test('native failure error names map onto Blood error names', () async {
      final h = await _makeHarness();
      final host = h.host!;
      const cases = <String, String>{
        'digest_mismatch': 'corrupted',
        'publish_conflict': 'corrupted',
        'unsupported_stream': 'unsupported',
        'stream_expired': 'unsupported',
        'access_denied': 'transfer',
        'http_error': 'transfer',
        'timeout': 'transfer',
        'cancelled': 'cancelled',
      };
      var index = 0;
      for (final entry in cases.entries) {
        final providerId = 'video-$index';
        index++;
        h.registerTrack(providerId);
        final trackId = h.trackIdFor(providerId);
        expect(await host.startTrackDownload(trackId), isTrue);
        final started = h.wire.startLog.last;
        h.clock.now += 1000;
        h.driver.emit(<String, Object?>{
          'jobId': started.job,
          'attempt': '1',
          'action': 'failed',
          'bytes': '128',
          'error': entry.key,
        });
        await flush();
        expect(h.wire.jobs[started.job]!.phase, 'failed', reason: entry.key);
        final failedPumps = h.wire.pumpLog
            .where((p) => p.job == started.job && p.event == 'failed')
            .toList();
        expect(failedPumps, hasLength(1), reason: entry.key);
        expect(failedPumps.single.error, entry.value, reason: entry.key);
        expect(
          catalogRows(h.supportDir)
              .any((row) => row.contains(started.job) && row.contains('failed')),
          isTrue,
        );
      }
    });

    test('pause/resume mint a fresh attempt and fence stale events', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      final trackId = h.trackIdFor('video-1');
      expect(await host.startTrackDownload(trackId), isTrue);
      final started = h.wire.startLog.single;

      expect(await host.pauseTrackDownload(started.job, '1'), isTrue);
      final nativePause = h.driver.callsTo('pauseDownload').single;
      expect(nativePause.args, <String, Object?>{'jobId': started.job, 'attempt': '1'});
      expect(h.wire.jobs[started.job]!.phase, 'paused');
      final paused = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
      expect(paused!.items.single.status, OfflineStatus.queued);

      expect(await host.resumeTrackDownload(started.job, '1'), isTrue);
      expect(h.wire.jobs[started.job]!.serial, 2);
      expect(h.wire.jobs[started.job]!.phase, 'active');
      final nativeResume = h.driver.callsTo('resumeDownload').single;
      // Only jobId+attempt are sent so both native adapters accept the call.
      expect(nativeResume.args, <String, Object?>{'jobId': started.job, 'attempt': '2'});
      final activeRow = catalogRows(h.supportDir).single;
      expect(activeRow, contains('active'));

      // A stale-attempt event is fenced out of the catalog and the pump.
      final pumpsBefore = h.wire.pumpLog.length;
      h.clock.now += 1000;
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '999',
      });
      await flush();
      expect(h.wire.pumpLog.length, pumpsBefore);
      expect(h.wire.jobs[started.job]!.bytes, '0');

      // The current attempt progresses normally.
      h.clock.now += 1000;
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '2',
        'action': 'progress',
        'bytes': '512',
      });
      await flush();
      expect(h.wire.jobs[started.job]!.bytes, '512');
    });

    test('manageDownload cancel/retry/remove with version and revision fences', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      final trackId = h.trackIdFor('video-1');
      expect(await host.startTrackDownload(trackId), isTrue);
      final started = h.wire.startLog.single;

      // Stale revision and stale version are refused.
      expect(
        await host.playbackApi.manageDownload(
          host.libraryRevision - 1,
          started.job,
          '1',
          OfflineAction.cancel,
        ),
        PlaybackProblem.failed,
      );
      expect(
        await host.playbackApi.manageDownload(
          host.libraryRevision,
          started.job,
          '99',
          OfflineAction.cancel,
        ),
        PlaybackProblem.failed,
      );

      // Cancel.
      expect(
        await host.playbackApi.manageDownload(
          host.libraryRevision,
          started.job,
          '1',
          OfflineAction.cancel,
        ),
        isNull,
      );
      expect(h.wire.jobs[started.job]!.phase, 'cancelled');
      expect(h.driver.callsTo('cancelDownload'), hasLength(1));
      expect(catalogRows(h.supportDir).single, contains('cancelled'));
      final cancelled = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
      expect(cancelled!.items.single.status, OfflineStatus.cancelled);
      expect(cancelled.items.single.canRetry, isTrue);

      // Retry: fresh attempt on the same identities, native restarted.
      expect(
        await host.playbackApi.manageDownload(
          host.libraryRevision,
          started.job,
          '1',
          OfflineAction.retry,
        ),
        isNull,
      );
      expect(h.wire.jobs[started.job]!.serial, 2);
      expect(h.wire.jobs[started.job]!.phase, 'active');
      final retryStart = h.driver.callsTo('startDownload').last;
      expect(retryStart.args['jobId'], started.job);
      expect(retryStart.args['attempt'], '2');
      expect(retryStart.args['pluginId'], 'org.vehicoule.ytm');
      expect(retryStart.args['providerId'], 'video-1');
      // The native registry was cleared before the restart.
      expect(h.driver.callsTo('removeDownload'), hasLength(1));

      // Remove: Blood retires the registration, native cleans up, and the
      // catalog row disappears from both pages.
      expect(
        await host.playbackApi.manageDownload(
          host.libraryRevision,
          started.job,
          '2',
          OfflineAction.remove,
        ),
        isNull,
      );
      expect(h.wire.removeLog, <String>[started.job]);
      expect(h.wire.jobs, isEmpty);
      expect(h.driver.callsTo('removeDownload'), hasLength(2));
      expect(catalogRows(h.supportDir), isEmpty);
      expect(
        (await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10))!.items,
        isEmpty,
      );
      expect(
        (await host.playbackApi.offlinePage(host.libraryRevision, false, 0, 10))!.items,
        isEmpty,
      );
    });

    test('progress pump and UI refresh are throttled to one per second per job', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      expect(await host.startTrackDownload(h.trackIdFor('video-1')), isTrue);
      final started = h.wire.startLog.single;

      h.clock.now += 1000;
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '100',
      });
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '200',
      });
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '300',
      });
      await flush();
      final progressPumps = h.wire.pumpLog.where((p) => p.event == 'progress').toList();
      expect(progressPumps, hasLength(1));
      // The catalog still tracks the latest bytes in memory.
      final transfers = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
      expect(transfers!.items.single.downloadedBytes, 300);

      h.clock.now += 1000;
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '400',
      });
      await flush();
      expect(h.wire.pumpLog.where((p) => p.event == 'progress'), hasLength(2));
      expect(h.wire.jobs[started.job]!.bytes, '400');
    });

    test('minted identities are unique, canonical and never reused', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      h.registerTrack('video-2');
      expect(await host.startTrackDownload(h.trackIdFor('video-1')), isTrue);
      expect(await host.startTrackDownload(h.trackIdFor('video-2')), isTrue);
      final first = h.wire.startLog[0];
      final second = h.wire.startLog[1];
      final ids = <String>{first.job, first.sourceId, second.job, second.sourceId};
      expect(ids, hasLength(4));
      for (final id in ids) {
        expect(RegExp(r'^(0|[1-9][0-9]*)$').hasMatch(id), isTrue);
      }

      // Removing a job and starting again never reuses the retired identity.
      expect(
        await host.playbackApi.manageDownload(
          host.libraryRevision,
          first.job,
          '1',
          OfflineAction.remove,
        ),
        isNull,
      );
      expect(await host.startTrackDownload(h.trackIdFor('video-1')), isTrue);
      final third = h.wire.startLog[2];
      expect(third.job, isNot(first.job));
      expect(third.sourceId, isNot(first.sourceId));
      expect(<String>{third.job, third.sourceId}.intersection(ids), isEmpty);
    });

    test('start fails cleanly without provider identity or handle', () async {
      final h = await _makeHarness();
      final host = h.host!;
      // Track without provider identities.
      host.registerTrackMeta(
        BloodTrackMeta(
          id: '42',
          title: 'Local',
          artist: 'Artist',
          album: 'Album',
          albumId: 'album:x',
          artistId: 'artist:x',
          durationMs: 1000,
        ),
      );
      expect(await host.startTrackDownload('42'), isFalse);
      expect(h.wire.startLog, isEmpty);
      expect(h.driver.callsTo('startDownload'), isEmpty);
    });

    test(
      'progress events do not bump library revision; manageDownload succeeds mid-download',
      () async {
        final h = await _makeHarness();
        final host = h.host!;
        h.registerTrack('video-1');
        final trackId = h.trackIdFor('video-1');
        expect(await host.startTrackDownload(trackId), isTrue);
        final started = h.wire.startLog.single;

        final revAfterStart = host.libraryRevision;

        // Emit several progress events, advancing the clock past the publish
        // throttle window each time so the publish path fires every time.
        for (var i = 1; i <= 5; i++) {
          h.clock.now += 1000;
          h.driver.emit(<String, Object?>{
            'jobId': started.job,
            'attempt': '1',
            'action': 'progress',
            'bytes': '${i * 1024}',
            'totalBytes': '10240',
          });
          await flush();
        }

        // P2: progress-only updates must not bump the library revision.
        expect(host.libraryRevision, revAfterStart);

        // The catalog record carries the latest bytes in memory, so an
        // offlinePage read at the unchanged revision sees them.
        final transfers = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
        expect(transfers!.items.single.downloadedBytes, 5120);
        expect(transfers.items.single.totalBytes, 10240);

        // manageDownload cancel succeeds with the current revision mid-download.
        expect(
          await host.playbackApi.manageDownload(
            host.libraryRevision,
            started.job,
            '1',
            OfflineAction.cancel,
          ),
          isNull,
        );
        expect(h.wire.jobs[started.job]!.phase, 'cancelled');

        // Retry also succeeds at the (new) current revision.
        expect(
          await host.playbackApi.manageDownload(
            host.libraryRevision,
            started.job,
            '1',
            OfflineAction.retry,
          ),
          isNull,
        );
        expect(h.wire.jobs[started.job]!.phase, 'active');
        expect(h.wire.jobs[started.job]!.serial, 2);

        // Remove succeeds too.
        expect(
          await host.playbackApi.manageDownload(
            host.libraryRevision,
            started.job,
            '2',
            OfflineAction.remove,
          ),
          isNull,
        );
        expect(h.wire.jobs, isEmpty);
      },
    );

    test('progress catalog persists are throttled to one per second per job', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      expect(await host.startTrackDownload(h.trackIdFor('video-1')), isTrue);
      final started = h.wire.startLog.single;

      // First progress event persists immediately (no prior persist timestamp).
      h.clock.now += 1000;
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '100',
      });
      await flush();
      var rows = catalogRows(h.supportDir);
      expect(rows.single[7], '100');

      // Two more events within the same one-second window are throttled: the
      // durable file keeps the first persisted value while the in-memory
      // record tracks the latest bytes.
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '200',
      });
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '300',
      });
      await flush();
      rows = catalogRows(h.supportDir);
      expect(rows.single[7], '100');

      final transfers = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
      expect(transfers!.items.single.downloadedBytes, 300);

      // After the window elapses, the next progress event persists again and
      // the durable file catches up to the latest in-memory bytes.
      h.clock.now += 1000;
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '400',
      });
      await flush();
      rows = catalogRows(h.supportDir);
      expect(rows.single[7], '400');
    });

    test('retry on native source_conflict retires and restarts with fresh identities', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      final trackId = h.trackIdFor('video-1');
      expect(await host.startTrackDownload(trackId), isTrue);
      final started = h.wire.startLog.single;

      // Fail the job so it becomes retryable.
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'failed',
        'bytes': '128',
        'error': 'timeout',
      });
      await flush();
      expect(h.wire.jobs[started.job]!.phase, 'failed');

      // Arm the native channel to refuse startDownload for the stale job with
      // source_conflict; every other call keeps the default fake behavior.
      h.driver.onInvoke = (method, args) {
        if (method == 'startDownload' && args['jobId'] == started.job) {
          throw PlatformException(code: 'source_conflict', message: 'published file exists');
        }
        switch (method) {
          case 'startDownload':
            return <String, Object?>{'jobId': args['jobId'], 'state': 'downloading', 'bytes': '0'};
          case 'removeDownload':
            return <String, Object?>{'jobId': args['jobId'], 'state': 'removed'};
          case 'listDownloads':
            return <String, Object?>{'downloads': List<Map<String, Object?>>.of(h.driver.listRows)};
          default:
            throw UnimplementedError(method);
        }
      };

      // P3: retry must not loop on the same identities. The stale record is
      // retired and the start flow mints fresh job/source IDs.
      expect(
        await host.playbackApi.manageDownload(
          host.libraryRevision,
          started.job,
          '1',
          OfflineAction.retry,
        ),
        isNull,
      );
      await flush();

      expect(h.wire.startLog, hasLength(2));
      final fresh = h.wire.startLog[1];
      expect(fresh.job, isNot(started.job));
      expect(fresh.sourceId, isNot(started.sourceId));
      expect(fresh.trackId, trackId);
      expect(h.wire.jobs.containsKey(started.job), isFalse);
      expect(h.wire.jobs[fresh.job]!.phase, 'active');

      // The catalog only carries the fresh record.
      final rows = catalogRows(h.supportDir);
      expect(rows, hasLength(1));
      expect(rows.single, contains(fresh.job));
      expect(rows.single, contains('active'));
    });

    test('rate_limited pause maps to failed with canRetry; retry restarts the transfer', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      final trackId = h.trackIdFor('video-1');
      expect(await host.startTrackDownload(trackId), isTrue);
      final started = h.wire.startLog.single;

      // Native emits paused + rate_limited (429 with a bounded Retry-After).
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'paused',
        'bytes': '2048',
        'error': 'rate_limited',
        'retryAfterMs': 5000,
      });
      await flush();

      // P3: the catalog marks the row failed (recoverable), not paused, and
      // Blood receives a failed pump so download.retry mints a fresh attempt.
      expect(catalogRows(h.supportDir).single, contains('failed'));
      expect(h.wire.jobs[started.job]!.phase, 'failed');

      // The offline page surfaces canRetry + canRemove, not canCancel.
      final transfers = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
      final entry = transfers!.items.single;
      expect(entry.status, OfflineStatus.failed);
      expect(entry.canRetry, isTrue);
      expect(entry.canRemove, isTrue);
      expect(entry.canCancel, isFalse);
      expect(entry.downloadedBytes, 2048);

      // User-driven retry restarts the transfer on the same identities with a
      // fresh attempt serial.
      expect(
        await host.playbackApi.manageDownload(
          host.libraryRevision,
          started.job,
          '1',
          OfflineAction.retry,
        ),
        isNull,
      );
      await flush();
      expect(h.wire.jobs[started.job]!.phase, 'active');
      expect(h.wire.jobs[started.job]!.serial, 2);
      expect(catalogRows(h.supportDir).single, contains('active'));
    });
  });

  group('cold start reconciliation', () {
    test('restores published copies, cleans expired partials and retries fresh', () async {
      final root = await Directory.systemTemp.createTemp('vehicoule-downloads-');
      addTearDown(() => root.delete(recursive: true));
      final supportDir = root.path;

      // First process: one published copy and one unfinished partial.
      final first = _Harness(supportDir);
      await first.start();
      first.registerTrack('video-1');
      first.registerTrack('video-2');
      final host1 = first.host!;
      expect(await host1.startTrackDownload(first.trackIdFor('video-1')), isTrue);
      expect(await host1.startTrackDownload(first.trackIdFor('video-2')), isTrue);
      final published = first.wire.startLog[0];
      final partial = first.wire.startLog[1];
      first.driver.listRows.add(<String, Object?>{
        'jobId': published.job,
        'sourceId': published.sourceId,
        'state': 'published',
        'bytes': '4096',
        'sha256': 'b' * 64,
      });
      first.driver.emit(<String, Object?>{
        'jobId': published.job,
        'attempt': '1',
        'action': 'complete',
        'bytes': '4096',
      });
      first.driver.emit(<String, Object?>{
        'jobId': published.job,
        'attempt': '1',
        'action': 'verified',
        'bytes': '4096',
      });
      first.clock.now += 1000;
      first.driver.emit(<String, Object?>{
        'jobId': partial.job,
        'attempt': '1',
        'action': 'progress',
        'bytes': '512',
      });
      await flush();
      expect(first.wire.jobs[published.job]!.phase, 'published');
      // The published file exists on disk (written by the native adapter in
      // production; staged here for the host-side existence check).
      final publishedFile = File('$supportDir/offline-v1/files/${published.sourceId}.bin');
      await publishedFile.parent.create(recursive: true);
      await publishedFile.writeAsBytes(List<int>.filled(64, 3));
      await first.dispose();

      final rowsAfterFirst = catalogRows(supportDir);
      expect(rowsAfterFirst, hasLength(2));

      // Second process over the same support directory.
      final second = _Harness(supportDir);
      addTearDown(second.dispose);
      second.driver.listRows.addAll(<Map<String, Object?>>[
        <String, Object?>{
          'jobId': published.job,
          'sourceId': published.sourceId,
          'state': 'published',
          'bytes': '4096',
          'sha256': 'b' * 64,
        },
        <String, Object?>{
          'jobId': partial.job,
          'sourceId': partial.sourceId,
          'state': 'paused',
          'bytes': '512',
        },
      ]);
      await second.start();
      second.registerTrack('video-1');
      second.registerTrack('video-2');
      final host2 = second.host!;
      // Reconciliation ran during start(): restore + partial cleanup.
      await flush();
      expect(second.wire.restoreLog, <String>[published.job]);
      expect(
        second.driver.callsTo('removeDownload').map((c) => c.args['jobId']),
        contains(partial.job),
      );

      // Published copy survives on the copies page and plays locally.
      final copies = await host2.playbackApi.offlinePage(host2.libraryRevision, false, 0, 10);
      expect(copies!.items, hasLength(1));
      expect(copies.items.single.id, published.job);
      expect(copies.items.single.status, OfflineStatus.completed);
      final transfers = await host2.playbackApi.offlinePage(host2.libraryRevision, true, 0, 10);
      expect(transfers!.items, hasLength(1));
      expect(transfers.items.single.id, partial.job);
      expect(transfers.items.single.status, OfflineStatus.failed);
      expect(transfers.items.single.canRetry, isTrue);

      final problem = await host2.playbackApi.send(
        PlaybackCommand(
          action: PlaybackAction.start,
          mediaId: second.trackIdFor('video-1'),
          playing: true,
          liked: false,
        ),
      );
      expect(problem, isNull);
      expect(second.audio.localPlays, hasLength(1));
      expect(second.audio.localPlays.single['localFileId'], published.sourceId);
      expect(second.audio.remotePlays, isEmpty);

      // Retrying the expired partial restarts fresh with new identities:
      // Blood lost the registration (D59), so the host mints new IDs.
      expect(
        await host2.playbackApi.manageDownload(
          host2.libraryRevision,
          partial.job,
          '1',
          OfflineAction.retry,
        ),
        isNull,
      );
      expect(second.wire.startLog, hasLength(1));
      final fresh = second.wire.startLog.single;
      expect(fresh.job, isNot(partial.job));
      expect(fresh.sourceId, isNot(partial.sourceId));
      expect(fresh.trackId, second.trackIdFor('video-2'));
      final rowsAfterRetry = catalogRows(supportDir);
      expect(rowsAfterRetry.any((row) => row.contains(partial.job)), isFalse);
      expect(
        rowsAfterRetry.any((row) => row.contains(fresh.job) && row.contains('active')),
        isTrue,
      );
    });

    test('missing native channel keeps catalog state without crashing', () async {
      final root = await Directory.systemTemp.createTemp('vehicoule-downloads-');
      addTearDown(() => root.delete(recursive: true));
      final supportDir = root.path;

      final first = _Harness(supportDir);
      await first.start();
      first.registerTrack('video-1');
      expect(await first.host!.startTrackDownload(first.trackIdFor('video-1')), isTrue);
      final started = first.wire.startLog.single;
      await first.dispose();

      // Second process whose native channel is unavailable.
      final second = _Harness(supportDir);
      addTearDown(second.dispose);
      second.driver.errors['listDownloads'] = PlatformException(
        code: 'failed',
        message: 'no app support directory',
      );
      await second.start();
      await flush();
      // Catalog state kept: the active record is still listed as a transfer.
      final transfers = await second.host!.playbackApi.offlinePage(
        second.host!.libraryRevision,
        true,
        0,
        10,
      );
      expect(transfers!.items, hasLength(1));
      expect(transfers.items.single.id, started.job);
      expect(second.wire.restoreLog, isEmpty);
    });

    test('corrupt catalog file is tolerated and bad rows are skipped', () async {
      final root = await Directory.systemTemp.createTemp('vehicoule-downloads-');
      addTearDown(() => root.delete(recursive: true));
      final supportDir = root.path;
      await File('$supportDir/downloads_catalog.json').writeAsString('{not json');

      final h = _Harness(supportDir);
      await h.start();
      addTearDown(h.dispose);
      expect(
        (await h.host!.playbackApi.offlinePage(h.host!.libraryRevision, true, 0, 10))!.items,
        isEmpty,
      );
      await h.dispose();

      // A file with bad rows and one good row loads the good row only.
      final goodRow = <Object?>[
        '9001',
        '9002',
        '42',
        'org.vehicoule.ytm',
        'video-1',
        '1',
        'published',
        '4096',
        '4096',
        'c' * 64,
      ];
      await File('$supportDir/downloads_catalog.json').writeAsString(
        jsonEncode(<String, Object?>{
          'v': 1,
          'downloads': <Object?>[
            <Object?>['bad', 'row'],
            goodRow,
            <Object?>['9003', '9004', '43', 'p', 'v', '1', 'bogus-phase', '0'],
          ],
        }),
      );
      final second = _Harness(supportDir);
      addTearDown(second.dispose);
      second.driver.listRows.add(<String, Object?>{
        'jobId': '9001',
        'sourceId': '9002',
        'state': 'published',
        'bytes': '4096',
        'sha256': 'c' * 64,
      });
      await second.start();
      await flush();
      final copies = await second.host!.playbackApi.offlinePage(
        second.host!.libraryRevision,
        false,
        0,
        10,
      );
      expect(copies!.items, hasLength(1));
      expect(copies.items.single.id, '9001');
      expect(second.wire.restoreLog, <String>['9001']);
    });
  });

  group('published copy playback fallback', () {
    Future<({String job, String sourceId})> publishCopy(_Harness h, String providerId) async {
      final host = h.host!;
      h.registerTrack(providerId);
      final trackId = h.trackIdFor(providerId);
      expect(await host.startTrackDownload(trackId), isTrue);
      final started = h.wire.startLog.single;
      h.driver.listRows.add(<String, Object?>{
        'jobId': started.job,
        'sourceId': started.sourceId,
        'state': 'published',
        'bytes': '4096',
        'sha256': 'd' * 64,
      });
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'complete',
        'bytes': '4096',
      });
      h.driver.emit(<String, Object?>{
        'jobId': started.job,
        'attempt': '1',
        'action': 'verified',
        'bytes': '4096',
      });
      await flush();
      expect(h.wire.jobs[started.job]!.phase, 'published');
      return (job: started.job, sourceId: started.sourceId);
    }

    test('missing published file marks the copy revoked and falls back to remote', () async {
      final h = await _makeHarness();
      final host = h.host!;
      final copy = await publishCopy(h, 'video-1');
      final trackId = h.trackIdFor('video-1');
      // No file on disk: the host-side existence check fails.

      final problem = await host.playbackApi.send(
        PlaybackCommand(
          action: PlaybackAction.start,
          mediaId: trackId,
          playing: true,
          liked: false,
        ),
      );
      expect(problem, isNull);
      expect(h.audio.localPlays, isEmpty);
      expect(h.audio.remotePlays, hasLength(1));
      expect(h.audio.remotePlays.single['pluginId'], 'org.vehicoule.ytm');
      expect(catalogRows(h.supportDir).single, contains('revoked'));
      // A revoked copy is not playable and appears on the transfers page.
      final copies = await host.playbackApi.offlinePage(host.libraryRevision, false, 0, 10);
      expect(copies!.items, isEmpty);
      final transfers = await host.playbackApi.offlinePage(host.libraryRevision, true, 0, 10);
      expect(transfers!.items.single.status, OfflineStatus.failed);
      expect(transfers.items.single.playable, isFalse);
      expect(transfers.items.single.id, copy.job);
    });

    test('native invalid_local_file error marks revoked and falls back to remote', () async {
      final h = await _makeHarness();
      final host = h.host!;
      final copy = await publishCopy(h, 'video-1');
      final trackId = h.trackIdFor('video-1');
      final publishedFile = File('${h.supportDir}/offline-v1/files/${copy.sourceId}.bin');
      await publishedFile.parent.create(recursive: true);
      await publishedFile.writeAsBytes(List<int>.filled(64, 5));
      h.audio.localEngineError = 'invalid_local_file';

      final problem = await host.playbackApi.send(
        PlaybackCommand(
          action: PlaybackAction.start,
          mediaId: trackId,
          playing: true,
          liked: false,
        ),
      );
      expect(problem, isNull);
      expect(h.audio.localPlays, hasLength(1));
      expect(h.audio.remotePlays, hasLength(1));
      expect(catalogRows(h.supportDir).single, contains('revoked'));
    });
  });

  group('PlayerActionsGateway downloads', () {
    test('read/start/cancel/remove drive PlayerDownloadState through the controller', () async {
      final h = await _makeHarness();
      final host = h.host!;
      h.registerTrack('video-1');
      final trackId = h.trackIdFor('video-1');
      final controller = host.createPlayerActionsController();
      addTearDown(controller.dispose);

      controller.setTrack(trackId);
      await flush();
      expect(controller.downloadState.phase, PlayerDownloadPhase.none);

      // Start through the toggle.
      await controller.toggleDownload();
      await flush();
      expect(controller.downloadState.phase, PlayerDownloadPhase.downloading);
      final downloadId = controller.downloadState.downloadId;
      expect(downloadId, isNotNull);
      expect(controller.downloadState.version, 1);
      expect(h.wire.startLog, hasLength(1));

      // readDownloadState reflects the live job.
      controller.setTrack(null);
      controller.setTrack(trackId);
      await flush();
      expect(controller.downloadState.phase, PlayerDownloadPhase.downloading);
      expect(controller.downloadState.downloadId, downloadId);

      // Cancel through the toggle.
      await controller.toggleDownload();
      await flush();
      expect(controller.downloadState.phase, PlayerDownloadPhase.none);
      expect(h.wire.jobs[downloadId]!.phase, 'cancelled');

      // Start again, publish, then remove the copy after confirmation.
      await controller.toggleDownload();
      await flush();
      expect(controller.downloadState.phase, PlayerDownloadPhase.downloading);
      final second = h.wire.startLog.last;
      final attempt = controller.downloadState.version.toString();
      h.driver.listRows.add(<String, Object?>{
        'jobId': second.job,
        'sourceId': second.sourceId,
        'state': 'published',
        'bytes': '2048',
        'sha256': 'f' * 64,
      });
      h.driver.emit(<String, Object?>{
        'jobId': second.job,
        'attempt': attempt,
        'action': 'complete',
        'bytes': '2048',
      });
      h.driver.emit(<String, Object?>{
        'jobId': second.job,
        'attempt': attempt,
        'action': 'verified',
        'bytes': '2048',
      });
      await flush();
      controller.setTrack(null);
      controller.setTrack(trackId);
      await flush();
      expect(controller.downloadState.phase, PlayerDownloadPhase.completed);
      expect(controller.downloadState.reclaimableBytes, 2048);
      expect(controller.downloadState.bytesDownloaded, 2048);

      await controller.confirmRemoveOfflineCopy();
      await flush();
      expect(controller.downloadState.phase, PlayerDownloadPhase.none);
      expect(h.wire.jobs, isEmpty);
    });

    test('startDownload returns a failed state when the provider is unavailable', () async {
      final root = await Directory.systemTemp.createTemp('vehicoule-downloads-');
      addTearDown(() => root.delete(recursive: true));
      final wire = _FakeWire();
      final driver = _FakeDownloadDriver();
      addTearDown(driver.close);
      final audio = _FakeAudio();
      // No providers adapter: the native handle is unavailable.
      final host = BloodCoreHost(
        transport: CallbackBloodTransport(wire.exchange),
        sessionId: 301,
        audioBridge: audio,
        downloadClient: BloodDownloadClient(driver: driver),
        supportDirectory: root.path,
        positionTickInterval: null,
      );
      addTearDown(host.dispose);
      await host.start();
      host.registerTrackMeta(
        BloodTrackMeta(
          id: '42',
          title: 'Song',
          artist: 'Artist',
          album: 'Album',
          albumId: 'album:x',
          artistId: 'artist:x',
          durationMs: 1000,
          pluginId: 'org.vehicoule.ytm',
          providerId: 'video-1',
        ),
      );
      final controller = host.createPlayerActionsController();
      addTearDown(controller.dispose);
      controller.setTrack('42');
      await flush();
      await controller.toggleDownload();
      await flush();
      expect(controller.downloadState.phase, PlayerDownloadPhase.failed);
      expect(wire.startLog, isEmpty);
    });
  });
}
