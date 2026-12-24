// ignore_for_file: library_private_types_in_public_api

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/local_audio_import.dart';
import 'package:vehicoule/blood/local_folder_import.dart';
import 'package:vehicoule/playback.g.dart';

// Synthetic, offline coverage for the M6 folder channel and host pipeline.

final class _Wire {
  final String session = '301';
  int _generation = 0;
  int _nextEntrySerial = 1;
  int _nextLoadSerial = 100;
  int _nextVerificationSerial = 1;
  int _seq = 0;

  final List<({LoadRef entry, String trackId})> entries = <({LoadRef entry, String trackId})>[];
  LoadRef? selected;
  LoadRef? activeLoad;
  String? currentTrackId;
  final Map<String, String> linked = <String, String>{};
  final Map<String, ({String trackId, String serial})> pending =
      <String, ({String trackId, String serial})>{};
  final List<String> ops = <String>[];
  final List<String> beginLog = <String>[];
  final List<String> verifyLog = <String>[];
  final List<String> revokeLog = <String>[];
  final List<String> removeLog = <String>[];
  final List<String> restoreLog = <String>[];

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

  List<String> _unknown(String id) => <String>[
    jsonEncode(<String, Object?>{
      'v': 1,
      'kind': 'error',
      'id': id,
      'session': session,
      'error': 'unknown_op',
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
    ops.add(op);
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
      case 'local_file.begin':
        final fileId = args['file_id'] as String;
        final item = (args['item'] as Map).cast<String, Object?>();
        final trackId = item['id'] as String;
        final serial = '${_nextVerificationSerial++}';
        pending[fileId] = (trackId: trackId, serial: serial);
        beginLog.add('$fileId:$trackId');
        return _applied(
          id,
          value: <String, Object?>{
            'file_id': fileId,
            'verification': <String, Object?>{'session': session, 'serial': serial},
          },
        );
      case 'local_file.verified':
        final fileId = args['file_id'] as String;
        final verification = (args['verification'] as Map).cast<String, Object?>();
        final ticket = pending[fileId];
        if (ticket == null ||
            verification['session'] != session ||
            verification['serial'] != ticket.serial) {
          return _refused(id, 'stale_verification');
        }
        pending.remove(fileId);
        linked[fileId] = ticket.trackId;
        verifyLog.add('$fileId:${ticket.trackId}');
        return _applied(id, value: <String, Object?>{'file_id': fileId, 'linked': true});
      case 'local_file.revoke':
      case 'local_file.remove':
        final fileId = args['file_id'] as String;
        pending.remove(fileId);
        linked.remove(fileId);
        (op == 'local_file.remove' ? removeLog : revokeLog).add(fileId);
        return _applied(id, value: <String, Object?>{'file_id': fileId});
      case 'local_file.restore':
        final fileId = args['file_id'] as String;
        final item = (args['item'] as Map).cast<String, Object?>();
        final trackId = item['id'] as String;
        linked[fileId] = trackId;
        restoreLog.add('$fileId:$trackId');
        return _applied(id, value: <String, Object?>{'file_id': fileId, 'linked': true});
      case 'local_file.list':
        return _applied(
          id,
          value: <String, Object?>{
            'revision': '1',
            'total': '${linked.length}',
            'has_more': false,
            'rows': <Object?>[
              for (final entry in linked.entries)
                <String, Object?>{
                  'file_id': entry.key,
                  'item': <String, Object?>{'kind': 'track', 'id': entry.value},
                },
            ],
          },
        );
      default:
        return _unknown(id);
    }
  }
}

final class _FolderDriver implements BloodLocalFolderChannelDriver {
  final StreamController<Object?> _events = StreamController<Object?>.broadcast(sync: true);
  final List<({String method, Map<String, Object?> args})> calls =
      <({String method, Map<String, Object?> args})>[];
  final List<Map<String, Object?>> listRows = <Map<String, Object?>>[];
  Object? Function(String method, Map<String, Object?> args)? onInvoke;
  String scanState = 'scanning';
  String pickState = 'granted';
  String? pickFolderId;
  String pickTitle = 'Folder';

  @override
  Future<Object?> invoke(String method, Map<String, Object?> arguments) async {
    calls.add((method: method, args: Map<String, Object?>.of(arguments)));
    final override = onInvoke;
    if (override != null) return override(method, arguments);
    switch (method) {
      case 'pickFolder':
        return <String, Object?>{
          'folderId': pickFolderId ?? arguments['folderId'],
          'title': pickTitle,
          'state': pickState,
        };
      case 'scanFolder':
        return <String, Object?>{
          'folderId': arguments['folderId'],
          'scanId': arguments['scanId'],
          'state': scanState,
        };
      case 'cancelScan':
        return <String, Object?>{
          'folderId': arguments['folderId'],
          'scanId': arguments['scanId'],
          'state': 'cancelled',
        };
      case 'stopFolder':
        return <String, Object?>{'folderId': arguments['folderId'], 'state': 'stopped'};
      case 'listFolders':
        return <String, Object?>{'folders': List<Map<String, Object?>>.of(listRows)};
    }
    throw UnimplementedError(method);
  }

  @override
  Stream<Object?> get events => _events.stream;

  void emit(Map<String, Object?> event) => _events.add(event);

  List<({String method, Map<String, Object?> args})> callsTo(String method) =>
      calls.where((call) => call.method == method).toList();

  Future<void> close() => _events.close();
}

final class _Audio implements BloodAudioPort, LocalAudioPort {
  final StreamController<BloodAudioRemoteCommand> _remote =
      StreamController<BloodAudioRemoteCommand>.broadcast(sync: true);
  final List<Map<String, Object?>> localPlays = <Map<String, Object?>>[];
  final List<Map<String, Object?>> remotePlays = <Map<String, Object?>>[];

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
    remotePlays.add(<String, Object?>{'title': title, 'pluginId': pluginId});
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
      'durationMs': durationMs,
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

final class _Harness {
  _Harness(this.supportDirectory, {Duration scanTimeout = const Duration(seconds: 3)})
    : wire = _Wire(),
      driver = _FolderDriver(),
      audio = _Audio() {
    picker = BloodLocalFolderPicker(driver: driver);
    host = BloodCoreHost(
      transport: CallbackBloodTransport(wire.exchange),
      sessionId: 301,
      audioBridge: audio,
      folderClient: picker,
      supportDirectory: supportDirectory,
      positionTickInterval: null,
      folderScanTimeout: scanTimeout,
    );
  }

  final String supportDirectory;
  final _Wire wire;
  final _FolderDriver driver;
  final _Audio audio;
  late final BloodLocalFolderPicker picker;
  late final BloodCoreHost host;
  bool disposed = false;

  Future<void> start() => host.start();

  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    await host.dispose();
    await picker.dispose();
    await driver.close();
  }
}

Future<void> flush() async {
  for (var i = 0; i < 80; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

Future<_Harness> makeHarness(String supportDirectory) async {
  final harness = _Harness(supportDirectory);
  await harness.start();
  return harness;
}

var _partSerial = 0;

Future<File> stageFile(String supportDirectory, List<int> bytes) async {
  final incoming = Directory('$supportDirectory/offline-v1/incoming');
  await incoming.create(recursive: true);
  final serial = _partSerial++;
  final uuid = '123e4567-e89b-12d3-a456-${serial.toString().padLeft(12, '0')}';
  final file = File('${incoming.path}/$uuid.part');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Map<String, Object?> fileEvent(
  String folderId,
  String scanId,
  File file,
  List<int> bytes, {
  String title = 'Song',
  String artist = 'Artist',
}) => <String, Object?>{
  'event': 'fileStaged',
  'folderId': folderId,
  'scanId': scanId,
  'fileName': file.uri.pathSegments.last,
  'title': title,
  'artist': artist,
  'album': 'Album',
  'durationMs': '42000',
  'size': '${bytes.length}',
  'sha256': sha256.convert(bytes).toString(),
};

Map<String, Object?> completeEvent(
  String folderId,
  String scanId,
  String state, {
  int seen = 0,
  int imported = 0,
  int skipped = 0,
}) => <String, Object?>{
  'event': 'scanComplete',
  'folderId': folderId,
  'scanId': scanId,
  'state': state,
  'seen': '$seen',
  'imported': '$imported',
  'skipped': '$skipped',
};

Future<({String folderId, String scanId})> waitForNextScan(
  _Harness harness,
  int previousCount,
) async {
  final stopwatch = Stopwatch()..start();
  while (stopwatch.elapsed < const Duration(seconds: 5)) {
    final calls = harness.driver.callsTo('scanFolder');
    if (calls.length > previousCount) {
      final call = calls.last;
      return (folderId: call.args['folderId'] as String, scanId: call.args['scanId'] as String);
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  throw StateError('timed out waiting for scanFolder call ${previousCount + 1}');
}

Future<({Future<FolderResult> future, String folderId, String scanId})> startPick(
  _Harness harness,
) async {
  final previousCount = harness.driver.callsTo('scanFolder').length;
  final future = harness.host.pickAndScanFolder();
  final call = await waitForNextScan(harness, previousCount);
  return (future: future, folderId: call.folderId, scanId: call.scanId);
}

Future<({Future<FolderResult> future, String folderId, String scanId})> startRescan(
  _Harness harness,
  String folderId,
) async {
  final previousCount = harness.driver.callsTo('scanFolder').length;
  final future = harness.host.rescanFolder(folderId);
  final call = await waitForNextScan(harness, previousCount);
  expect(call.folderId, folderId);
  return (future: future, folderId: folderId, scanId: call.scanId);
}

Future<void> finishPick(
  _Harness harness,
  ({Future<FolderResult> future, String folderId, String scanId}) scan,
  List<List<int>> files, {
  String terminal = 'completed',
}) async {
  for (final bytes in files) {
    final file = await stageFile(harness.supportDirectory, bytes);
    harness.driver.emit(fileEvent(scan.folderId, scan.scanId, file, bytes));
  }
  harness.driver.emit(
    completeEvent(scan.folderId, scan.scanId, terminal, seen: files.length, imported: files.length),
  );
  await flush();
}

List<File> publishedFiles(String supportDirectory) {
  final directory = Directory('$supportDirectory/offline-v1/files');
  if (!directory.existsSync()) return <File>[];
  return directory
      .listSync()
      .whereType<File>()
      .where((file) => file.path.endsWith('.bin'))
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BloodLocalFolderPicker validation', () {
    test('rejects forbidden keys recursively and non-canonical replies', () async {
      final root = await Directory.systemTemp.createTemp('blood-folder-validation-');
      final driver = _FolderDriver();
      final picker = BloodLocalFolderPicker(supportDirectory: root.path, driver: driver);
      addTearDown(() async {
        await picker.dispose();
        await driver.close();
        await root.delete(recursive: true);
      });
      driver.onInvoke = (method, args) => <String, Object?>{
        'folderId': '1',
        'title': 'Folder',
        'state': 'granted',
        'nested': <String, Object?>{'url': 'https://invalid'},
      };
      await expectLater(
        picker.pickFolder(folderId: '1'),
        throwsA(isA<BloodLocalFolderException>().having((e) => e.code, 'code', 'invalid_reply')),
      );
      driver.onInvoke = (method, args) => <String, Object?>{
        'folderId': '01',
        'title': 'Folder',
        'state': 'granted',
      };
      await expectLater(
        picker.pickFolder(folderId: '1'),
        throwsA(isA<BloodLocalFolderException>().having((e) => e.code, 'code', 'invalid_reply')),
      );
    });

    test('accepts both scan start states and maps native revoked errors', () async {
      final root = await Directory.systemTemp.createTemp('blood-folder-states-');
      final driver = _FolderDriver();
      final picker = BloodLocalFolderPicker(supportDirectory: root.path, driver: driver);
      addTearDown(() async {
        await picker.dispose();
        await driver.close();
        await root.delete(recursive: true);
      });
      driver.scanState = 'started';
      expect((await picker.scanFolder('1', '2')).state, 'started');
      driver.scanState = 'scanning';
      expect((await picker.scanFolder('1', '3')).state, 'scanning');
      driver.onInvoke = (method, args) {
        throw PlatformException(code: 'revoked', message: 'grant lost');
      };
      await expectLater(
        picker.scanFolder('1', '4'),
        throwsA(
          isA<BloodLocalFolderException>()
              .having((error) => error.code, 'code', 'revoked')
              .having((error) => error.message, 'message', 'grant lost'),
        ),
      );
    });

    test('skips malformed events and validates staged metadata', () async {
      final root = await Directory.systemTemp.createTemp('blood-folder-events-');
      final driver = _FolderDriver();
      final picker = BloodLocalFolderPicker(supportDirectory: root.path, driver: driver);
      addTearDown(() async {
        await picker.dispose();
        await driver.close();
        await root.delete(recursive: true);
      });
      final events = <BloodLocalFolderEvent>[];
      final subscription = picker.events.listen(events.add);
      addTearDown(subscription.cancel);
      final bytes = <int>[1, 2, 3, 4];
      final file = await stageFile(root.path, bytes);
      final valid = fileEvent('1', '2', file, bytes);
      driver.emit(Map<String, Object?>.of(valid)..['size'] = '04');
      driver.emit(
        Map<String, Object?>.of(valid)..['nested'] = <String, Object?>{'path': '/private/invalid'},
      );
      driver.emit(<String, Object?>{
        'event': 'scanProgress',
        'folderId': '1',
        'scanId': '2',
        'seen': '1',
        'imported': '0',
        'skipped': '1',
        'bytes': '0',
      });
      driver.emit(valid);
      await flush();
      expect(events.map((event) => event.kind), <String>['scanProgress', 'fileStaged']);
      expect(events.last.staged?.size, bytes.length);
      expect(events.last.staged?.file.path, file.path);
    });
  });

  test('pick scan import pages play and stop retains an individual copy', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-journey-');
    final harness = await makeHarness(root.path);
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });
    final revisionBeforePick = harness.host.libraryRevision;
    final scan = await startPick(harness);
    expect(harness.host.libraryRevision, greaterThan(revisionBeforePick));
    final pendingFolders = await harness.host.playbackApi.localFolders(
      harness.host.libraryRevision,
      0,
      10,
    );
    expect(pendingFolders!.items.single.count, 0);
    expect(
      await harness.host.playbackApi.localTracks(revisionBeforePick, scan.folderId, 0, 10),
      isNull,
    );
    final bytes = List<int>.generate(96, (i) => i & 0xff);
    await finishPick(harness, scan, <List<int>>[bytes]);
    expect(await scan.future, FolderResult.completed);
    final published = publishedFiles(root.path);
    expect(published, hasLength(1));
    final fileId = published.single.uri.pathSegments.last.replaceFirst('.bin', '');
    expect(harness.wire.beginLog, hasLength(1));
    expect(harness.wire.verifyLog, hasLength(1));
    expect(harness.wire.revokeLog, isEmpty);

    final folders = await harness.host.playbackApi.localFolders(
      harness.host.libraryRevision,
      0,
      10,
    );
    expect(folders!.items, hasLength(1));
    expect(folders.items.single.id, scan.folderId);
    expect(folders.items.single.count, 1);
    final folderTracks = await harness.host.playbackApi.localTracks(
      harness.host.libraryRevision,
      scan.folderId,
      0,
      10,
    );
    expect(folderTracks!.tracks, hasLength(1));
    expect(folderTracks.tracks.single.localOrigin, scan.folderId);
    final individuals = await harness.host.playbackApi.localTracks(
      harness.host.libraryRevision,
      null,
      0,
      10,
    );
    expect(individuals!.tracks, isEmpty);

    final problem = await harness.host.playbackApi.send(
      PlaybackCommand(
        action: PlaybackAction.start,
        mediaId: folderTracks.tracks.single.id,
        playing: true,
        liked: false,
      ),
    );
    expect(problem, isNull);
    expect(harness.audio.localPlays, hasLength(1));
    expect(harness.audio.localPlays.single['localFileId'], fileId);
    expect(harness.audio.remotePlays, isEmpty);

    expect(await harness.host.stopFolder(scan.folderId), FolderResult.completed);
    final afterStop = await harness.host.playbackApi.localTracks(
      harness.host.libraryRevision,
      null,
      0,
      10,
    );
    expect(afterStop!.tracks, hasLength(1));
    expect(afterStop.tracks.single.localOrigin, '');
    expect(publishedFiles(root.path), hasLength(1));
    expect(harness.wire.revokeLog, isEmpty);
    final catalog =
        jsonDecode(await File('${root.path}/local_folders_catalog.json').readAsString()) as Map;
    expect(catalog['v'], 1);
    expect(catalog['folders'], isEmpty);
  });

  test('local pages use stable legacy ordering and revision fencing', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-ordering-');
    final harness = await makeHarness(root.path);
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });

    harness.driver.pickTitle = 'beta';
    final scan = await startPick(harness);
    final specs = <({List<int> bytes, String title, String artist})>[
      (bytes: <int>[1], title: 'beta', artist: 'Artist'),
      (bytes: <int>[2, 3], title: 'alpha', artist: 'Zed'),
      (bytes: <int>[4, 5, 6], title: 'Alpha', artist: 'Zed'),
      (bytes: <int>[7], title: 'alpha', artist: 'Aaron'),
    ];
    for (final spec in specs) {
      final file = await stageFile(root.path, spec.bytes);
      harness.driver.emit(
        fileEvent(
          scan.folderId,
          scan.scanId,
          file,
          spec.bytes,
          title: spec.title,
          artist: spec.artist,
        ),
      );
    }
    harness.driver.emit(
      completeEvent(
        scan.folderId,
        scan.scanId,
        'completed',
        seen: specs.length,
        imported: specs.length,
      ),
    );
    await flush();
    expect(await scan.future, FolderResult.completed);

    harness.driver.pickTitle = 'Alpha';
    final second = await startPick(harness);
    await finishPick(harness, second, <List<int>>[]);
    expect(await second.future, FolderResult.completed);

    final revision = harness.host.libraryRevision;
    final firstFolderPage = await harness.host.playbackApi.localFolders(revision, 0, 1);
    final secondFolderPage = await harness.host.playbackApi.localFolders(revision, 1, 1);
    expect(firstFolderPage!.items.map((folder) => folder.title), <String>['Alpha']);
    expect(secondFolderPage!.items.map((folder) => folder.title), <String>['beta']);

    final firstTrackPage = await harness.host.playbackApi.localTracks(
      revision,
      scan.folderId,
      0,
      2,
    );
    final secondTrackPage = await harness.host.playbackApi.localTracks(
      revision,
      scan.folderId,
      2,
      2,
    );
    final tracks = <Track>[...firstTrackPage!.tracks, ...secondTrackPage!.tracks];
    expect(tracks.map((track) => track.title), <String>['Alpha', 'alpha', 'alpha', 'beta']);
    expect(tracks.map((track) => track.artist), <String>['Zed', 'Aaron', 'Zed', 'Artist']);
    expect(tracks.map((track) => track.localOrigin), List<String>.filled(4, scan.folderId));
    expect(await harness.host.playbackApi.localFolders(revision - 1, 0, 10), isNull);
    expect(await harness.host.playbackApi.localTracks(revision - 1, scan.folderId, 0, 10), isNull);

    expect(await harness.host.stopFolder(second.folderId), FolderResult.completed);
    expect(await harness.host.stopFolder(scan.folderId), FolderResult.completed);
    final individuals = await harness.host.playbackApi.localTracks(
      harness.host.libraryRevision,
      null,
      0,
      10,
    );
    expect(individuals!.tracks.map((track) => track.title), <String>[
      'Alpha',
      'alpha',
      'alpha',
      'beta',
    ]);
    expect(individuals.tracks.map((track) => track.artist), <String>[
      'Zed',
      'Aaron',
      'Zed',
      'Artist',
    ]);
    expect(individuals.tracks.map((track) => track.localOrigin), List<String>.filled(4, ''));
  });

  test('digest dedup spans folders and single picks', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-dedup-');
    final harness = await makeHarness(root.path);
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });
    final bytes = List<int>.generate(64, (i) => (i * 3) & 0xff);
    final first = await startPick(harness);
    await finishPick(harness, first, <List<int>>[bytes]);
    expect(await first.future, FolderResult.completed);
    final second = await startPick(harness);
    await finishPick(harness, second, <List<int>>[bytes]);
    expect(await second.future, FolderResult.completed);
    expect(first.folderId, isNot(second.folderId));
    expect(first.scanId, isNot(second.scanId));
    expect(publishedFiles(root.path), hasLength(1));
    final audioCatalog =
        jsonDecode(await File('${root.path}/local_audio_catalog.json').readAsString()) as Map;
    expect(audioCatalog['v'], 2);
    final audioRow = (audioCatalog['tracks'] as List).single as List;
    expect(audioRow[8], 'folder-import');
    expect(audioRow[9], first.folderId);

    final singleFile = await stageFile(root.path, bytes);
    final picked = PickedLocalAudio(
      file: singleFile,
      title: 'Single duplicate',
      artist: 'Artist',
      album: 'Album',
      durationMs: 42000,
      size: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
    expect(await harness.host.importLocalAudio(picked), AudioImportResult.imported);
    expect(publishedFiles(root.path), hasLength(1));
    final folders = await harness.host.playbackApi.localFolders(
      harness.host.libraryRevision,
      0,
      10,
    );
    expect(folders!.items, hasLength(2));
    expect(folders.items.map((folder) => folder.count), <int>[1, 1]);
    final individuals = await harness.host.playbackApi.localTracks(
      harness.host.libraryRevision,
      null,
      0,
      10,
    );
    expect(individuals!.tracks, isEmpty);
    expect(await harness.host.stopFolder(first.folderId), FolderResult.completed);
    expect(await harness.host.stopFolder(second.folderId), FolderResult.completed);
    final orphaned = await harness.host.playbackApi.localTracks(
      harness.host.libraryRevision,
      null,
      0,
      10,
    );
    expect(orphaned!.tracks, hasLength(1));
  });

  test('rescan prunes only on completed and revoked keeps membership', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-rescan-');
    final harness = await makeHarness(root.path);
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });
    final firstBytes = <int>[1, 2, 3];
    final secondBytes = <int>[4, 5, 6, 7];
    final initial = await startPick(harness);
    await finishPick(harness, initial, <List<int>>[firstBytes, secondBytes]);
    expect(await initial.future, FolderResult.completed);

    final rescan = await startRescan(harness, initial.folderId);
    final kept = await stageFile(root.path, firstBytes);
    harness.driver.emit(fileEvent(rescan.folderId, rescan.scanId, kept, firstBytes));
    harness.driver.emit(
      completeEvent(rescan.folderId, rescan.scanId, 'completed', seen: 1, imported: 1),
    );
    await flush();
    expect(await rescan.future, FolderResult.completed);
    final afterPrune = await harness.host.playbackApi.localTracks(
      harness.host.libraryRevision,
      initial.folderId,
      0,
      10,
    );
    expect(afterPrune!.tracks, hasLength(1));

    final revoked = await startRescan(harness, initial.folderId);
    harness.driver.emit(completeEvent(revoked.folderId, revoked.scanId, 'revoked'));
    await flush();
    expect(await revoked.future, FolderResult.revoked);
    final afterRevoke = await harness.host.playbackApi.localTracks(
      harness.host.libraryRevision,
      initial.folderId,
      0,
      10,
    );
    expect(afterRevoke!.tracks, hasLength(1));
    final folders = await harness.host.playbackApi.localFolders(
      harness.host.libraryRevision,
      0,
      10,
    );
    expect(folders!.items.single.revoked, isTrue);

    // Android can report a same-ID regrant as `granted`; it still clears the
    // durable revoked/failed flags and starts a fresh scan ID.
    harness.driver.pickFolderId = initial.folderId;
    harness.driver.pickState = 'granted';
    final regrant = await startPick(harness);
    expect(regrant.folderId, initial.folderId);
    expect(regrant.scanId, isNot(revoked.scanId));
    final regrantFile = await stageFile(root.path, firstBytes);
    harness.driver.emit(fileEvent(regrant.folderId, regrant.scanId, regrantFile, firstBytes));
    harness.driver.emit(
      completeEvent(regrant.folderId, regrant.scanId, 'completed', seen: 1, imported: 1),
    );
    await flush();
    expect(await regrant.future, FolderResult.completed);
    final regrantedFolders = await harness.host.playbackApi.localFolders(
      harness.host.libraryRevision,
      0,
      10,
    );
    expect(regrantedFolders!.items.single.revoked, isFalse);
    expect(regrantedFolders.items.single.failed, isFalse);
  });

  test('stale scan and foreign folder events are fenced', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-fencing-');
    final harness = await makeHarness(root.path);
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });
    final first = await startPick(harness);
    final second = await startRescan(harness, first.folderId);
    expect(await first.future, FolderResult.cancelled);
    final bytes = <int>[9, 8, 7];
    final staleFile = await stageFile(root.path, bytes);
    final foreignFile = await stageFile(root.path, bytes);
    harness.driver.emit(fileEvent(first.folderId, first.scanId, staleFile, bytes));
    harness.driver.emit(completeEvent(first.folderId, first.scanId, 'completed'));
    harness.driver.emit(fileEvent('999999', second.scanId, foreignFile, bytes));
    harness.driver.emit(completeEvent(second.folderId, second.scanId, 'completed'));
    await flush();
    await flush();
    expect(await second.future, FolderResult.completed);
    expect(publishedFiles(root.path), isEmpty);
    // Fenced fileStaged events hand staging ownership back by deleting their
    // .part files instead of stranding them until the next cold start.
    expect(staleFile.existsSync(), isFalse);
    expect(foreignFile.existsSync(), isFalse);
  });

  test('cold start releases native grants with no host catalog row', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-orphan-grant-');
    final harness = _Harness(root.path);
    harness.driver.listRows.add(<String, Object?>{'folderId': '777', 'grantValid': true});
    await harness.start();
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });
    await flush();
    expect(
      harness.driver.callsTo('stopFolder').where((call) => call.args['folderId'] == '777'),
      hasLength(1),
    );
  });

  test('stopFolder rolls back and fails when the folder catalog cannot persist', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-stop-fail-');
    final harness = await makeHarness(root.path);
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });
    final scan = await startPick(harness);
    await finishPick(harness, scan, <List<int>>[
      <int>[41, 42, 43],
    ]);
    expect(await scan.future, FolderResult.completed);
    final catalog = File('${root.path}/local_folders_catalog.json');
    await catalog.delete();
    await Directory(catalog.path).create();
    expect(await harness.host.stopFolder(scan.folderId), FolderResult.failed);
    final folders = await harness.host.playbackApi.localFolders(
      harness.host.libraryRevision,
      0,
      10,
    );
    expect(folders!.items.single.id, scan.folderId);
    expect(folders.items.single.count, 1);
  });

  test('cancel and failed terminal states settle without losing the folder', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-terminal-');
    final harness = await makeHarness(root.path);
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });
    final cancelled = await startPick(harness);
    expect(
      await harness.host.cancelFolderScan(cancelled.folderId, cancelled.scanId),
      FolderResult.cancelled,
    );
    expect(await cancelled.future, FolderResult.cancelled);
    final failed = await startRescan(harness, cancelled.folderId);
    harness.driver.emit(completeEvent(failed.folderId, failed.scanId, 'failed'));
    await flush();
    expect(await failed.future, FolderResult.failed);
    final folders = await harness.host.playbackApi.localFolders(
      harness.host.libraryRevision,
      0,
      10,
    );
    expect(folders!.items.single.failed, isTrue);
  });

  test('cold start restores valid copies and revoked grants', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-restore-');
    final first = await makeHarness(root.path);
    final scan = await startPick(first);
    final bytes = <int>[11, 12, 13, 14];
    await finishPick(first, scan, <List<int>>[bytes]);
    expect(await scan.future, FolderResult.completed);
    final fileId = publishedFiles(root.path).single.uri.pathSegments.last.replaceFirst('.bin', '');
    await first.dispose();

    final second = _Harness(root.path);
    second.driver.listRows.add(<String, Object?>{'folderId': scan.folderId, 'grantValid': true});
    await second.start();
    addTearDown(() async {
      await second.dispose();
      await root.delete(recursive: true);
    });
    expect(
      second.wire.restoreLog,
      contains('$fileId:${BloodCoreHost.deriveTrackId('local', fileId)}'),
    );
    final folders = await second.host.playbackApi.localFolders(second.host.libraryRevision, 0, 10);
    expect(folders!.items.single.revoked, isFalse);
    final tracks = await second.host.playbackApi.localTracks(
      second.host.libraryRevision,
      scan.folderId,
      0,
      10,
    );
    expect(tracks!.tracks, hasLength(1));
  });

  test('cold start hides tampered copies and revokes their local_file link', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-tamper-');
    final first = await makeHarness(root.path);
    final scan = await startPick(first);
    final bytes = <int>[21, 22, 23, 24];
    await finishPick(first, scan, <List<int>>[bytes]);
    expect(await scan.future, FolderResult.completed);
    final published = publishedFiles(root.path).single;
    final fileId = published.uri.pathSegments.last.replaceFirst('.bin', '');
    await first.dispose();
    await published.writeAsBytes(<int>[99, 99, 99, 99], flush: true);

    final second = _Harness(root.path);
    second.driver.listRows.add(<String, Object?>{'folderId': scan.folderId, 'grantValid': false});
    await second.start();
    addTearDown(() async {
      await second.dispose();
      await root.delete(recursive: true);
    });
    expect(second.wire.revokeLog, contains(fileId));
    final folders = await second.host.playbackApi.localFolders(second.host.libraryRevision, 0, 10);
    expect(folders!.items.single.revoked, isTrue);
    expect(folders.items.single.count, 0);
    final tracks = await second.host.playbackApi.localTracks(
      second.host.libraryRevision,
      scan.folderId,
      0,
      10,
    );
    expect(tracks!.tracks, isEmpty);
  });

  test('cold start hides a missing copy even when its folder grant is valid', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-missing-');
    final first = await makeHarness(root.path);
    final scan = await startPick(first);
    final bytes = <int>[31, 32, 33, 34];
    await finishPick(first, scan, <List<int>>[bytes]);
    expect(await scan.future, FolderResult.completed);
    final published = publishedFiles(root.path).single;
    final fileId = published.uri.pathSegments.last.replaceFirst('.bin', '');
    await first.dispose();
    await published.delete();

    final second = _Harness(root.path);
    second.driver.listRows.add(<String, Object?>{'folderId': scan.folderId, 'grantValid': true});
    await second.start();
    addTearDown(() async {
      await second.dispose();
      await root.delete(recursive: true);
    });
    expect(second.wire.revokeLog, contains(fileId));
    final folders = await second.host.playbackApi.localFolders(second.host.libraryRevision, 0, 10);
    expect(folders!.items.single.revoked, isFalse);
    expect(folders.items.single.count, 0);
    final tracks = await second.host.playbackApi.localTracks(
      second.host.libraryRevision,
      scan.folderId,
      0,
      10,
    );
    expect(tracks!.tracks, isEmpty);
  });

  test('scan wait is bounded and settles as failed', () async {
    final root = await Directory.systemTemp.createTemp('blood-folder-timeout-');
    final harness = _Harness(root.path, scanTimeout: const Duration(milliseconds: 40));
    await harness.start();
    addTearDown(() async {
      await harness.dispose();
      await root.delete(recursive: true);
    });
    expect(await harness.host.pickAndScanFolder(), FolderResult.failed);
    final folders = await harness.host.playbackApi.localFolders(
      harness.host.libraryRevision,
      0,
      10,
    );
    expect(folders!.items.single.failed, isTrue);
  });

  testWidgets('LocalFolderImportScope exposes pick, rescan and stop callbacks', (tester) async {
    Future<FolderResult> pick() async => FolderResult.completed;
    Future<FolderResult> rescan(String folderId) async => FolderResult.revoked;
    Future<FolderResult> stop(String folderId) async => FolderResult.cancelled;
    late LocalFolderImportScope? seen;
    await tester.pumpWidget(
      LocalFolderImportScope(
        pickFolder: pick,
        rescanFolder: rescan,
        stopFolder: stop,
        child: Builder(
          builder: (context) {
            seen = LocalFolderImportScope.maybeOf(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(seen, isNotNull);
    expect(await seen!.pickFolder(), FolderResult.completed);
    expect(await seen!.rescanFolder('7'), FolderResult.revoked);
    expect(await seen!.stopFolder('8'), FolderResult.cancelled);
  });
}
