import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/position_checkpoint.dart';
import 'package:vehicoule/playback.g.dart';

final class _PendingPosition {
  _PendingPosition({
    required this.id,
    required this.load,
    required this.positionMs,
    required this.seekSerial,
    required this.changed,
  });

  final String id;
  final LoadRef load;
  final int positionMs;
  final String? seekSerial;
  final bool changed;
  final Completer<List<String>> completer = Completer<List<String>>();
}

final class _IntegrationWire {
  _IntegrationWire({
    List<String> queue = const <String>['42', '43'],
    bool playing = true,
    int selectedIndex = 0,
    this.positionMs = 0,
  }) {
    for (final id in queue) {
      entries.add((entry: LoadRef(session, '${entries.length + 1}'), trackId: id));
    }
    if (entries.isNotEmpty) {
      selected = entries[selectedIndex].entry;
      currentTrackId = entries[selectedIndex].trackId;
    }
    activeLoad = playing ? LoadRef(session, '100') : null;
    _nextEntrySerial = entries.length + 1;
  }

  final String session = '101';
  final List<({LoadRef entry, String trackId})> entries = <({LoadRef entry, String trackId})>[];
  final List<String> operations = <String>[];
  final List<String> singleEnqueues = <String>[];
  final List<List<String>> batches = <List<String>>[];
  final List<_PendingPosition> positionReports = <_PendingPosition>[];
  final List<LoadRef> endedLoads = <LoadRef>[];

  LoadRef? selected;
  LoadRef? activeLoad;
  String? currentTrackId;
  int positionMs;
  bool failBatch = false;
  bool deferPosition = false;
  bool closed = false;
  Completer<void>? batchGate;
  Completer<void>? batchStarted;
  Completer<void>? seekGate;
  Completer<void>? seekStarted;
  Completer<void>? endedGate;
  Completer<void>? endedStarted;

  int _generation = 0;
  int _seq = 0;
  int _nextEntrySerial = 1;
  int _nextLoadSerial = 101;
  int _nextSeekSerial = 0;
  String? _confirmedSeekSerial;
  bool _seekPending = false;

  Future<List<String>> exchange(String raw) async {
    final command = (jsonDecode(raw) as Map).cast<String, Object?>();
    final id = command['id'] as String;
    final op = command['op'] as String;
    final args = (command['args'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    operations.add(op);
    switch (op) {
      case 'hello':
        return <String>[_result(id)];
      case 'attach':
        _generation++;
        return <String>[
          _result(
            id,
            value: <String, Object?>{
              'client': <String, Object?>{'session': session, 'generation': '$_generation'},
              'active': _activeValue(),
              'playing': _playingValue(),
              'favorite': false,
            },
          ),
        ];
      case 'queue.page':
        return <String>[
          _result(
            id,
            value: <String, Object?>{
              'revision': '1',
              'total': '${entries.length}',
              'has_more': false,
              'rows': <Object?>[
                for (final row in entries)
                  <String, Object?>{'entry': _loadValue(row.entry), 'track_id': row.trackId},
              ],
              'selected': selected == null ? null : _loadValue(selected!),
              'active': _activeValue(),
              'shuffle': false,
              'repeat': 'off',
            },
          ),
        ];
      case 'library.saved_page':
        return <String>[
          _result(
            id,
            value: <String, Object?>{
              'revision': '1',
              'total': '0',
              'has_more': false,
              'rows': <Object?>[],
            },
          ),
        ];
      case 'settings.get':
        return <String>[
          _result(
            id,
            value: <String, Object?>{
              'language': 'en',
              'theme': 'system',
              'region': 'world',
              'disabled_providers': <Object?>[],
            },
          ),
        ];
      case 'queue.enqueue':
        final trackId = args['track_id'] as String;
        singleEnqueues.add(trackId);
        final entry = LoadRef(session, '$_nextEntrySerial');
        _nextEntrySerial++;
        entries.add((entry: entry, trackId: trackId));
        return _enqueuedReply(id, entry, trackId);
      case 'queue.enqueue_many':
        final trackIds = (args['track_ids'] as List).cast<String>();
        batches.add(trackIds);
        final started = batchStarted;
        if (started != null && !started.isCompleted) started.complete();
        await batchGate?.future;
        if (failBatch) return _refused(id, 'queue_exhausted');
        final firstEntry = LoadRef(session, '$_nextEntrySerial');
        for (final trackId in trackIds) {
          entries.add((entry: LoadRef(session, '$_nextEntrySerial'), trackId: trackId));
          _nextEntrySerial++;
        }
        return _enqueuedReply(id, firstEntry, trackIds.first);
      case 'playback.play':
        final entryMap = (args['entry'] as Map).cast<String, Object?>();
        final target = LoadRef(entryMap['session'] as String, entryMap['serial'] as String);
        final index = entries.indexWhere((row) => row.entry == target);
        if (index < 0) return _refused(id, 'stale_load');
        selected = entries[index].entry;
        currentTrackId = entries[index].trackId;
        activeLoad = LoadRef(session, '$_nextLoadSerial');
        _nextLoadSerial++;
        positionMs = 0;
        _confirmedSeekSerial = null;
        _seekPending = false;
        return _playbackReply(id);
      case 'playback.pause':
        final request = _loadArgument(args);
        if (activeLoad != request) return _refused(id, 'stale_load');
        activeLoad = null;
        _confirmedSeekSerial = null;
        _seekPending = false;
        return _playbackReply(id, playing: false);
      case 'playback.ended':
        final request = _loadArgument(args);
        endedLoads.add(request);
        final started = endedStarted;
        if (started != null && !started.isCompleted) started.complete();
        await endedGate?.future;
        if (activeLoad != request) return _refused(id, 'stale_load');
        final index = entries.indexWhere((row) => row.entry == selected);
        if (index >= 0 && index + 1 < entries.length) {
          selected = entries[index + 1].entry;
          currentTrackId = entries[index + 1].trackId;
          activeLoad = LoadRef(session, '$_nextLoadSerial');
          _nextLoadSerial++;
          positionMs = 0;
          _confirmedSeekSerial = null;
          _seekPending = false;
          return _playbackReply(id);
        }
        activeLoad = null;
        positionMs = 0;
        _confirmedSeekSerial = null;
        _seekPending = false;
        return _playbackReply(id, playing: false);
      case 'seek':
        final request = _loadArgument(args);
        final started = seekStarted;
        if (started != null && !started.isCompleted) started.complete();
        await seekGate?.future;
        if (activeLoad != request) return _refused(id, 'stale_load');
        final target = args['target_ms'] as String;
        final serial = '${++_nextSeekSerial}';
        positionMs = int.parse(target);
        _confirmedSeekSerial = serial;
        _seekPending = false;
        _seq++;
        return <String>[
          _result(
            id,
            value: <String, Object?>{
              'load': _loadValue(request),
              'target_ms': target,
              'serial': serial,
            },
          ),
          _event(<String, Object?>{
            'kind': 'position',
            'load': _loadValue(request),
            'seek_serial': serial,
          }),
        ];
      case 'position':
        final request = _loadArgument(args);
        final sampleMs = int.parse(args['ms'] as String);
        final seekSerial = args['seek_serial'] as String?;
        var changed = false;
        if (activeLoad == request) {
          final accepted = _seekPending
              ? false
              : seekSerial == null
              ? _confirmedSeekSerial == null
              : seekSerial == _confirmedSeekSerial;
          if (accepted && positionMs != sampleMs) {
            positionMs = sampleMs;
            changed = true;
          }
        }
        final pending = _PendingPosition(
          id: id,
          load: request,
          positionMs: sampleMs,
          seekSerial: seekSerial,
          changed: changed,
        );
        positionReports.add(pending);
        if (activeLoad != request) return _refused(id, 'stale_load');
        if (deferPosition) return pending.completer.future;
        return _positionReply(pending);
      default:
        throw StateError('unexpected operation $op');
    }
  }

  void completePosition(int index) {
    final pending = positionReports[index];
    if (!pending.completer.isCompleted) {
      pending.completer.complete(_positionReply(pending));
    }
  }

  void releasePositions() {
    deferPosition = false;
    for (var i = 0; i < positionReports.length; i++) {
      completePosition(i);
    }
  }

  void releaseGates() {
    for (final gate in <Completer<void>?>[batchGate, seekGate, endedGate]) {
      if (gate != null && !gate.isCompleted) gate.complete();
    }
  }

  List<String> _positionReply(_PendingPosition pending) {
    if (!pending.changed) return <String>[_result(pending.id)];
    final change = <String, Object?>{'kind': 'position', 'load': _loadValue(pending.load)};
    _seq++;
    return <String>[_result(pending.id, change: change), _event(change, sequence: _seq)];
  }

  List<String> _enqueuedReply(String id, LoadRef entry, String trackId) {
    final change = <String, Object?>{
      'kind': 'enqueued',
      'entry': _loadValue(entry),
      'track_id': trackId,
      'queue_len': '${entries.length}',
    };
    _seq++;
    return <String>[_result(id, change: change), _event(change, sequence: _seq)];
  }

  List<String> _playbackReply(String id, {bool playing = true}) {
    final change = <String, Object?>{
      'kind': 'playback',
      'playing': playing ? _playingValue() : null,
      'active': playing ? _activeValue() : null,
    };
    _seq++;
    return <String>[_result(id, change: change), _event(change, sequence: _seq)];
  }

  Map<String, Object?>? _activeValue() {
    final active = activeLoad;
    if (active == null) return null;
    return <String, Object?>{'load': _loadValue(active), 'position_ms': '$positionMs'};
  }

  Map<String, Object?>? _playingValue() {
    final trackId = currentTrackId;
    if (trackId == null) return null;
    return <String, Object?>{'kind': 'track', 'id': trackId};
  }

  LoadRef _loadArgument(Map<String, Object?> args) {
    final map = (args['load'] as Map).cast<String, Object?>();
    return LoadRef(map['session'] as String, map['serial'] as String);
  }

  Map<String, Object?> _loadValue(LoadRef load) => <String, Object?>{
    'session': load.session,
    'serial': load.serial,
  };

  String _result(String id, {Map<String, Object?>? change, Map<String, Object?>? value}) =>
      jsonEncode(<String, Object?>{
        'v': 1,
        'kind': 'result',
        'id': id,
        'session': session,
        'status': 'applied',
        'change': change,
        'value': ?value,
      });

  String _event(Map<String, Object?> change, {int? sequence}) => jsonEncode(<String, Object?>{
    'v': 1,
    'kind': 'event',
    'session': session,
    'seq': '${sequence ?? _seq}',
    'change': change,
  });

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
}

final class _IntegrationAudio implements BloodAudioPort {
  final StreamController<BloodAudioRemoteCommand> _remote =
      StreamController<BloodAudioRemoteCommand>.broadcast(sync: true);
  final List<String> plays = <String>[];
  final List<int> pausePositions = <int>[];
  final List<Completer<BloodAudioStatus?>> statusRequests = <Completer<BloodAudioStatus?>>[];
  bool deferStatus = false;
  int statusPositionMs = 0;
  Completer<void>? playGate;
  Completer<void>? playStarted;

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
    String? artworkAsset,
    String? pluginId,
    String? providerId,
    int? providerHandle,
  }) async {
    plays.add(title ?? '');
    if (positionMs != null) statusPositionMs = positionMs;
    final started = playStarted;
    if (started != null && !started.isCompleted) started.complete();
    await playGate?.future;
    return null;
  }

  @override
  Future<BloodAudioStatus?> pause({int? positionMs}) async {
    pausePositions.add(positionMs ?? -1);
    if (positionMs != null) statusPositionMs = positionMs;
    return null;
  }

  @override
  Future<int?> seek(int positionMs) async {
    statusPositionMs = positionMs;
    return positionMs;
  }

  @override
  Future<void> updateTrack({
    required String title,
    required String artist,
    required int durationMs,
    int positionMs = 0,
  }) async {
    statusPositionMs = positionMs;
  }

  @override
  Future<BloodAudioStatus?> duck(double gain) async => null;

  @override
  Future<BloodAudioStatus?> status() {
    if (!deferStatus) return Future<BloodAudioStatus?>.value(_status(statusPositionMs));
    final completer = Completer<BloodAudioStatus?>();
    statusRequests.add(completer);
    return completer.future;
  }

  void completeStatus(int index, int positionMs) {
    statusPositionMs = positionMs;
    final request = statusRequests[index];
    if (!request.isCompleted) request.complete(_status(positionMs));
  }

  void releaseStatus() {
    deferStatus = false;
    final gate = playGate;
    if (gate != null && !gate.isCompleted) gate.complete();
    for (var i = 0; i < statusRequests.length; i++) {
      completeStatus(i, statusPositionMs);
    }
  }

  BloodAudioStatus _status(int positionMs) => BloodAudioStatus(
    playing: true,
    sessionActive: true,
    playbackState: 3,
    playState: 3,
    framesWritten: 0,
    positionMs: positionMs,
    durationMs: 60000,
    gain: 1,
    title: 'Track',
    artist: 'Artist',
    nowPlayingTitle: 'Track',
    mode: 'test',
  );

  @override
  Future<BloodAudioStatus?> stop() async => null;

  @override
  Future<void> dispose() => _remote.close();
}

final class _TestClock {
  int nowMs = 0;
  int call() => nowMs;
}

BloodTrackMeta _meta(String id, {int durationMs = 60000}) => BloodTrackMeta(
  id: id,
  title: 'Track $id',
  artist: 'Artist',
  album: 'Album',
  albumId: 'album:test',
  artistId: 'artist:test',
  durationMs: durationMs,
);

BloodCoreHost _host(
  _IntegrationWire wire,
  _IntegrationAudio audio,
  _TestClock clock, {
  Duration? positionTickInterval,
  List<BloodTrackMeta>? seeds,
  String? supportDirectory,
  bool? nativePositionPolling,
  bool continueSimilar = false,
}) => BloodCoreHost(
  transport: CallbackBloodTransport(
    wire.exchange,
    onClose: () async {
      wire.closed = true;
    },
  ),
  sessionId: 101,
  audioBridge: audio,
  seedCatalog: seeds ?? <BloodTrackMeta>[_meta('42'), _meta('43'), _meta('44'), _meta('45')],
  supportDirectory: supportDirectory,
  positionTickInterval: positionTickInterval,
  monotonicNowMs: clock.call,
  nativePositionPolling: nativePositionPolling,
  continueWithSimilarTracks: continueSimilar,
);

PlaybackCommand _start(String id, [List<String>? queueIds]) => PlaybackCommand(
  action: PlaybackAction.start,
  mediaId: id,
  playing: false,
  liked: false,
  queueIds: queueIds,
);

Future<void> _pump() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition was not met', const Duration(seconds: 2));
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  await _pump();
}

Future<Player> _playerWhere(BloodCoreHost host, bool Function(Player) predicate) async {
  final completer = Completer<Player>();
  late final StreamSubscription<PlaybackEvent> subscription;
  subscription = host.events.listen((event) {
    if (event is Player && predicate(event) && !completer.isCompleted) {
      completer.complete(event);
    }
  });
  try {
    return await completer.future.timeout(const Duration(seconds: 2));
  } finally {
    await subscription.cancel();
  }
}

void _addTeardown(BloodCoreHost host, _IntegrationWire wire, _IntegrationAudio audio) {
  addTearDown(() async {
    wire.releaseGates();
    wire.releasePositions();
    audio.releaseStatus();
    if (!host.isDisposed) await host.dispose();
    wire.releasePositions();
    audio.releaseStatus();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('context start preserves occurrences, skips missing metadata, and batches once', () async {
    final tempDir = await Directory.systemTemp.createTemp('blood_context_integration');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final wire = _IntegrationWire(
      queue: <String>['42', '43', '42'],
      playing: false,
      selectedIndex: 1,
    );
    final originalEntries = List<LoadRef>.of(wire.entries.map((row) => row.entry));
    final audio = _IntegrationAudio();
    final clock = _TestClock();
    final host = _host(
      wire,
      audio,
      clock,
      positionTickInterval: null,
      supportDirectory: tempDir.path,
    );
    _addTeardown(host, wire, audio);
    await host.start();
    host.registerTrackMeta(_meta('44'));
    host.registerTrackMeta(_meta('45'));

    final problem = await host.playbackApi.send(
      _start('43', <String>['42', '43', '42', '999', '44', '45']),
    );

    expect(problem, isNull);
    expect(wire.singleEnqueues, isEmpty);
    expect(wire.batches, <List<String>>[
      <String>['44', '45'],
    ]);
    expect(wire.entries.map((row) => row.trackId).toList(), <String>['42', '43', '42', '44', '45']);
    expect(wire.entries.take(3).map((row) => row.entry).toList(), originalEntries);
    expect(wire.selected, originalEntries[1]);
    expect(
      wire.operations.indexOf('playback.play'),
      lessThan(wire.operations.indexOf('queue.enqueue_many')),
    );

    for (var i = 0; i < 2000; i++) {
      host.registerTrackMeta(_meta('${1000 + i}'));
    }
    await host.dispose();
    final file = File('${tempDir.path}${Platform.pathSeparator}track_meta_catalog.json');
    final decoded = jsonDecode(await file.readAsString()) as Map<String, Object?>;
    final rows = (decoded['tracks'] as List).cast<List<Object?>>();
    expect(rows, hasLength(2000));
    expect(rows.any((row) => row[0] == '44'), isTrue);
    expect(rows.any((row) => row[0] == '45'), isTrue);
  });

  test('ordered context match skips its prefix without collapsing later duplicates', () async {
    final wire = _IntegrationWire(
      queue: <String>['42', '43', '42', '45'],
      playing: false,
      selectedIndex: 0,
    );
    final originalEntries = List<LoadRef>.of(wire.entries.map((row) => row.entry));
    final audio = _IntegrationAudio();
    final clock = _TestClock();
    final host = _host(wire, audio, clock, positionTickInterval: null);
    _addTeardown(host, wire, audio);
    await host.start();

    final problem = await host.playbackApi.send(
      _start('42', <String>['42', '43', '42', '44', '42']),
    );

    expect(problem, isNull);
    expect(wire.singleEnqueues, isEmpty);
    expect(wire.batches, <List<String>>[
      <String>['44', '42'],
    ]);
    expect(wire.selected, originalEntries.first);
    expect(wire.entries.map((row) => row.trackId).toList(), <String>[
      '42',
      '43',
      '42',
      '45',
      '44',
      '42',
    ]);
    expect(wire.entries.take(4).map((row) => row.entry).toList(), originalEntries);
  });

  test('received suffix starts at zero and context batch is bounded to fifty', () async {
    final wire = _IntegrationWire(queue: <String>[], playing: false);
    final audio = _IntegrationAudio();
    final clock = _TestClock();
    final seeds = <BloodTrackMeta>[for (var i = 1; i <= 61; i++) _meta('$i')];
    final host = _host(wire, audio, clock, positionTickInterval: null, seeds: seeds);
    _addTeardown(host, wire, audio);
    await host.start();

    final problem = await host.playbackApi.send(
      _start('1', <String>[for (var i = 1; i <= 61; i++) '$i']),
    );

    expect(problem, isNull);
    expect(wire.singleEnqueues, <String>['1']);
    expect(wire.batches, hasLength(1));
    expect(wire.batches.single, hasLength(50));
    expect(wire.batches.single.first, '2');
    expect(wire.batches.single.last, '51');
    expect(wire.entries.map((row) => row.trackId).toList(), <String>[
      for (var i = 1; i <= 51; i++) '$i',
    ]);
    final playIndex = wire.operations.indexOf('playback.play');
    final batchIndex = wire.operations.indexOf('queue.enqueue_many');
    expect(playIndex, greaterThan(wire.operations.indexOf('queue.enqueue')));
    expect(batchIndex, greaterThan(playIndex));
  });

  test('context batch failure is contained after playback starts', () async {
    final wire = _IntegrationWire(queue: <String>['43'], playing: false)..failBatch = true;
    final audio = _IntegrationAudio();
    final clock = _TestClock();
    final host = _host(wire, audio, clock, positionTickInterval: null);
    _addTeardown(host, wire, audio);
    await host.start();

    final problem = await host.playbackApi.send(_start('43', <String>['43', '44']));

    expect(problem, isNull);
    expect(wire.batches, <List<String>>[
      <String>['44'],
    ]);
    expect(wire.entries.map((row) => row.trackId).toList(), <String>['43']);
    expect(wire.currentTrackId, '43');
    expect(wire.activeLoad, isNotNull);
    expect(audio.plays.last, 'Track 43');
  });

  test('position reports use monotonic throttle and seek tags and pause flushes', () async {
    final wire = _IntegrationWire(queue: <String>['42'], playing: true);
    final audio = _IntegrationAudio();
    final clock = _TestClock();
    final host = _host(
      wire,
      audio,
      clock,
      positionTickInterval: const Duration(milliseconds: 5),
      nativePositionPolling: false,
    );
    _addTeardown(host, wire, audio);
    await host.start();
    final load = wire.activeLoad!;

    clock.nowMs = 14999;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(wire.positionReports, isEmpty);
    clock.nowMs = 15000;
    await _waitUntil(() => wire.positionReports.length == 1);
    expect(wire.positionReports.single.load, load);
    expect(wire.positionReports.single.seekSerial, isNull);

    clock.nowMs = 15001;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(wire.positionReports, hasLength(1));
    expect(
      await host.playbackApi.send(
        PlaybackCommand(
          action: PlaybackAction.seek,
          mediaId: '42',
          playing: true,
          liked: false,
          positionMs: 5000,
        ),
      ),
      isNull,
    );
    clock.nowMs = 30000;
    await _waitUntil(() => wire.positionReports.length == 2);
    expect(wire.positionReports[1].load, load);
    expect(wire.positionReports[1].seekSerial, '1');
    expect(wire.positionReports[1].positionMs, greaterThanOrEqualTo(5000));

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      await host.playbackApi.send(
        PlaybackCommand(action: PlaybackAction.toggle, mediaId: '42', playing: true, liked: false),
      ),
      isNull,
    );
    expect(wire.positionReports, hasLength(3));
    expect(wire.positionReports.last.seekSerial, '1');
    expect(
      wire.operations.lastIndexOf('position'),
      lessThan(wire.operations.lastIndexOf('playback.pause')),
    );
  });

  test('dispose flushes the active position before closing transport', () async {
    final wire = _IntegrationWire(queue: <String>['42'], playing: true, positionMs: 4000);
    final audio = _IntegrationAudio();
    final clock = _TestClock();
    final host = _host(wire, audio, clock, positionTickInterval: null);
    _addTeardown(host, wire, audio);
    await host.start();
    final load = wire.activeLoad!;
    wire.positionMs = 0;

    await host.dispose();

    expect(wire.positionReports, hasLength(1));
    expect(wire.positionReports.single.load, load);
    expect(wire.positionReports.single.positionMs, 4000);
    expect(wire.operations.last, 'position');
    expect(wire.closed, isTrue);
  });

  test('late native status is ignored across seek', () async {
    final wire = _IntegrationWire(queue: <String>['42'], playing: true)
      ..seekGate = Completer<void>()
      ..seekStarted = Completer<void>();
    final audio = _IntegrationAudio()..deferStatus = true;
    final clock = _TestClock();
    final host = _host(
      wire,
      audio,
      clock,
      positionTickInterval: const Duration(milliseconds: 5),
      nativePositionPolling: true,
    );
    _addTeardown(host, wire, audio);
    await host.start();
    await _waitUntil(() => audio.statusRequests.isNotEmpty);
    final positions = <Position>[];
    final subscription = host.events.listen((event) {
      if (event is Position) positions.add(event);
    });
    addTearDown(subscription.cancel);

    final seeking = host.playbackApi.send(
      PlaybackCommand(
        action: PlaybackAction.seek,
        mediaId: '42',
        playing: true,
        liked: false,
        positionMs: 5000,
      ),
    );
    await wire.seekStarted!.future.timeout(const Duration(seconds: 2));
    audio.completeStatus(0, 9000);
    await _pump();
    expect(positions.where((position) => position.positionMs == 9000), isEmpty);
    wire.seekGate!.complete();
    expect(await seeking, isNull);
    expect(positions.last.positionMs, 5000);
    expect(wire.positionReports.where((report) => report.positionMs == 9000), isEmpty);
  });

  test('late native status is ignored across load replacement', () async {
    final wire = _IntegrationWire(queue: <String>['42', '43'], playing: true);
    final audio = _IntegrationAudio()..deferStatus = true;
    final clock = _TestClock();
    final host = _host(
      wire,
      audio,
      clock,
      positionTickInterval: const Duration(milliseconds: 5),
      nativePositionPolling: true,
    );
    _addTeardown(host, wire, audio);
    await host.start();
    await _waitUntil(() => audio.statusRequests.isNotEmpty);
    final positions = <Position>[];
    final subscription = host.events.listen((event) {
      if (event is Position) positions.add(event);
    });
    addTearDown(subscription.cancel);
    audio.playGate = Completer<void>();
    audio.playStarted = Completer<void>();

    final starting = host.playbackApi.send(_start('43'));
    await audio.playStarted!.future.timeout(const Duration(seconds: 2));
    audio.completeStatus(0, 9000);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(positions.where((position) => position.positionMs == 9000), isEmpty);
    expect(audio.statusRequests, hasLength(1));
    expect(wire.positionReports.where((report) => report.positionMs == 9000), isEmpty);
    audio.deferStatus = false;
    audio.playGate!.complete();
    expect(await starting, isNull);
    expect(wire.currentTrackId, '43');
  });

  test('late acknowledgement cannot release a newer load report', () async {
    final wire = _IntegrationWire(queue: <String>['42', '43'], playing: true)..deferPosition = true;
    final audio = _IntegrationAudio();
    final clock = _TestClock();
    final host = _host(
      wire,
      audio,
      clock,
      positionTickInterval: const Duration(milliseconds: 5),
      nativePositionPolling: false,
    );
    _addTeardown(host, wire, audio);
    await host.start();
    final firstLoad = wire.activeLoad!;

    clock.nowMs = 15000;
    await _waitUntil(() => wire.positionReports.length == 1);
    expect(wire.positionReports[0].load, firstLoad);
    expect(await host.playbackApi.send(_start('43')), isNull);
    final secondLoad = wire.activeLoad!;
    expect(secondLoad, isNot(firstLoad));

    clock.nowMs = 30000;
    await _waitUntil(() => wire.positionReports.length == 2);
    expect(wire.positionReports[1].load, secondLoad);
    wire.completePosition(0);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(wire.positionReports, hasLength(2));

    wire.completePosition(1);
    await _pump();
    clock.nowMs = 45000;
    await _waitUntil(() => wire.positionReports.length == 3);
    expect(wire.positionReports[2].load, secondLoad);
  });

  test('released samples remain retryable at the last acknowledged position', () {
    final checkpoint = PositionCheckpoint(
      firstReportDelay: Duration.zero,
      reportInterval: const Duration(seconds: 15),
    );
    final load = LoadRef('101', '100');
    final generation = checkpoint.beginLoad(load, nowMs: 0);
    final first = checkpoint.poll(generation: generation, nowMs: 0, positionMs: 5000);
    expect(first, isNotNull);
    checkpoint.acknowledge(generation: generation, nowMs: 0, positionMs: 5000);

    final second = checkpoint.poll(generation: generation, nowMs: 15000, positionMs: 6000);
    expect(second, isNotNull);
    checkpoint.release(generation: generation, nowMs: 15000);

    final retry = checkpoint.poll(generation: generation, nowMs: 30000, positionMs: 5000);
    expect(retry, isNotNull);
    expect(retry!.positionMs, 5000);
  });

  for (final mode in ['off', 'enabled', 'refused']) {
    test('end of queue with recommendation mode $mode', () async {
      final wire = _IntegrationWire(queue: ['42'])..failBatch = mode == 'refused';
      final audio = _IntegrationAudio();
      final host = _host(wire, audio, _TestClock(), continueSimilar: mode == 'off');
      _addTeardown(host, wire, audio);
      await host.start();
      await host.continuationPreference.setEnabled(mode != 'off');
      expect(host.continueWithSimilarTracks, mode != 'off');
      final next = _playerWhere(
        host,
        (p) => mode == 'enabled' ? p.playing && p.track?.id == '43' : !p.playing,
      );
      const ended = BloodAudioRemoteCommand(action: BloodAudioRemoteAction.ended);
      audio._remote.add(ended);
      audio._remote.add(ended);
      await next;
      expect(wire.endedLoads, hasLength(1));
      expect(
        wire.batches,
        mode == 'off'
            ? isEmpty
            : equals([
                ['43', '44', '45'],
              ]),
      );
      expect(wire.activeLoad != null, mode == 'enabled');
    });
  }

  test('natural end does not report the ended position against a fresh load', () async {
    final wire = _IntegrationWire(queue: <String>['42', '43'], playing: true)
      ..endedGate = Completer<void>()
      ..endedStarted = Completer<void>();
    final audio = _IntegrationAudio();
    final clock = _TestClock();
    final host = _host(
      wire,
      audio,
      clock,
      positionTickInterval: const Duration(milliseconds: 5),
      nativePositionPolling: false,
      seeds: <BloodTrackMeta>[_meta('42', durationMs: 25), _meta('43', durationMs: 60000)],
    );
    _addTeardown(host, wire, audio);
    await host.start();
    final firstLoad = wire.activeLoad!;
    await wire.endedStarted!.future.timeout(const Duration(seconds: 2));

    clock.nowMs = 15000;
    // The ended reply is held until the test releases it.
    expect(wire.positionReports, isEmpty);
    wire.endedGate!.complete();
    await _playerWhere(host, (player) => player.playing && player.track?.id == '43');
    final secondLoad = wire.activeLoad!;
    expect(secondLoad, isNot(firstLoad));
    expect(wire.positionReports, isEmpty);

    // Dispose in the microtask following a real tick. A timed pump can
    // allow another tick between the last observed position and teardown.
    final latest = await host.events
        .where((event) => event is Position && event.positionMs > 0)
        .cast<Position>()
        .first
        .timeout(const Duration(seconds: 2));
    await host.dispose();
    expect(wire.positionReports, hasLength(1));
    expect(wire.positionReports.single.load, secondLoad);
    expect(wire.positionReports.single.positionMs, latest.positionMs);
  });
}
