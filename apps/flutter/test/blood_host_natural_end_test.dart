import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/playback.g.dart';

final class _FakeWire {
  _FakeWire({
    this.shuffle = false,
    this.repeat = 'off',
    this.omitModes = false,
    this.positionMs = 0,
    this.selectedIndex = 0,
  }) {
    selected = entries[selectedIndex].entry;
    currentTrackId = entries[selectedIndex].trackId;
    activeLoad = LoadRef(session, '100');
  }

  final String session = '101';
  final List<({LoadRef entry, String trackId})> entries = <({LoadRef entry, String trackId})>[
    (entry: LoadRef('101', '1'), trackId: '42'),
    (entry: LoadRef('101', '2'), trackId: '43'),
  ];

  bool shuffle;
  String repeat;
  final bool omitModes;
  int positionMs;
  final int selectedIndex;
  late LoadRef? selected;
  late LoadRef? activeLoad;
  late String? currentTrackId;
  int _nextLoadSerial = 101;
  int _generation = 0;
  int _seq = 0;
  int _seekSerial = 0;

  final List<String> operations = <String>[];
  final List<LoadRef> endedLoads = <LoadRef>[];
  final List<LoadRef> seekLoads = <LoadRef>[];
  final List<bool> queueModeRequests = <bool>[];
  Completer<void>? endedStarted;
  Completer<void>? endedGate;
  Completer<void>? seekStarted;
  Completer<void>? seekGate;
  String? endedRefusal;
  Object? endedFailure;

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
      case 'queue.list':
        final includeMode = args['includeMode'] == true;
        queueModeRequests.add(includeMode);
        return <String>[_queueList(id, includeMode: includeMode)];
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
      case 'playback.play':
        return _play(id, args);
      case 'playback.pause':
        return _pause(id, args);
      case 'playback.ended':
        return _ended(id, args);
      case 'seek':
        return _seek(id, args);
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

  List<String> _play(String id, Map<String, Object?> args) {
    final entryMap = (args['entry'] as Map).cast<String, Object?>();
    final target = LoadRef(entryMap['session'] as String, entryMap['serial'] as String);
    final index = entries.indexWhere((row) => row.entry == target);
    if (index < 0) return _refused(id, 'stale_load');
    selected = entries[index].entry;
    currentTrackId = entries[index].trackId;
    activeLoad = LoadRef(session, '${_nextLoadSerial++}');
    positionMs = 0;
    return _playbackReply(id);
  }

  List<String> _pause(String id, Map<String, Object?> args) {
    final request = _loadArgument(args);
    if (activeLoad != request) return _refused(id, 'stale_load');
    activeLoad = null;
    currentTrackId = null;
    return _playbackReply(id);
  }

  Future<List<String>> _ended(String id, Map<String, Object?> args) async {
    final request = _loadArgument(args);
    endedLoads.add(request);
    final started = endedStarted;
    if (started != null && !started.isCompleted) started.complete();
    await endedGate?.future;
    if (endedFailure case final failure?) throw failure;
    if (endedRefusal case final refusal?) return _refused(id, refusal);
    if (activeLoad != request) return _refused(id, 'stale_load');

    final index = entries.indexWhere((row) => row.entry == selected);
    if (repeat == 'one' && index >= 0) {
      activeLoad = LoadRef(session, '${_nextLoadSerial++}');
      positionMs = 0;
      return _playbackReply(id);
    }
    var nextIndex = index + 1;
    if (nextIndex >= entries.length) {
      if (repeat == 'all' && entries.isNotEmpty) {
        nextIndex = 0;
      } else {
        activeLoad = null;
        currentTrackId = null;
        positionMs = 0;
        return _playbackReply(id);
      }
    }
    selected = entries[nextIndex].entry;
    currentTrackId = entries[nextIndex].trackId;
    activeLoad = LoadRef(session, '${_nextLoadSerial++}');
    positionMs = 0;
    return _playbackReply(id);
  }

  Future<List<String>> _seek(String id, Map<String, Object?> args) async {
    final request = _loadArgument(args);
    seekLoads.add(request);
    final started = seekStarted;
    if (started != null && !started.isCompleted) started.complete();
    await seekGate?.future;
    if (activeLoad != request) return _refused(id, 'stale_load');
    final target = args['target_ms'] as String;
    positionMs = int.parse(target);
    final serial = '${++_seekSerial}';
    return <String>[
      _result(
        id,
        value: <String, Object?>{
          'load': _loadValue(request),
          'target_ms': target,
          'serial': serial,
        },
      ),
    ];
  }

  LoadRef _loadArgument(Map<String, Object?> args) {
    final map = (args['load'] as Map).cast<String, Object?>();
    return LoadRef(map['session'] as String, map['serial'] as String);
  }

  String _queueList(String id, {required bool includeMode}) {
    return _result(
      id,
      value: <String, Object?>{
        'entries': <Object?>[
          for (final row in entries)
            <String, Object?>{'entry': _loadValue(row.entry), 'track_id': row.trackId},
        ],
        'selected': selected == null ? null : _loadValue(selected!),
        'active': _activeValue(),
        if (includeMode && !omitModes) 'shuffle': shuffle,
        if (includeMode && !omitModes) 'repeat': repeat,
      },
    );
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

  Map<String, Object?> _loadValue(LoadRef load) => <String, Object?>{
    'session': load.session,
    'serial': load.serial,
  };

  List<String> _playbackReply(String id) {
    _seq++;
    final change = <String, Object?>{
      'kind': 'playback',
      'playing': _playingValue(),
      'active': _activeValue(),
    };
    return <String>[
      _result(id, change: change),
      jsonEncode(<String, Object?>{
        'v': 1,
        'kind': 'event',
        'session': session,
        'seq': '$_seq',
        'change': change,
      }),
    ];
  }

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

final class _RecordedPlay {
  const _RecordedPlay({required this.title, required this.artworkAsset, required this.positionMs});

  final String title;
  final String? artworkAsset;
  final int? positionMs;
}

final class _FakeAudio implements BloodAudioPort {
  final StreamController<BloodAudioRemoteCommand> _remote =
      StreamController<BloodAudioRemoteCommand>.broadcast(sync: true);
  final List<_RecordedPlay> plays = <_RecordedPlay>[];
  final List<int> pausePositions = <int>[];

  @override
  Stream<BloodAudioRemoteCommand> get remoteCommands => _remote.stream;

  void emitEnded() =>
      _remote.add(const BloodAudioRemoteCommand(action: BloodAudioRemoteAction.ended));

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
    plays.add(
      _RecordedPlay(title: title ?? '', artworkAsset: artworkAsset, positionMs: positionMs),
    );
    return null;
  }

  @override
  Future<BloodAudioStatus?> pause({int? positionMs}) async {
    pausePositions.add(positionMs ?? -1);
    return null;
  }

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

BloodTrackMeta _meta(String id, {int durationMs = 10000, String? title}) => BloodTrackMeta(
  id: id,
  title: title ?? 'Track $id',
  artist: 'Artist',
  album: 'Album',
  albumId: 'album:test',
  artistId: 'artist:test',
  durationMs: durationMs,
  artworkAsset: 'asset://artwork/$id',
);

BloodCoreHost _host(
  _FakeWire wire,
  _FakeAudio audio, {
  Duration? positionTickInterval,
  List<BloodTrackMeta>? seeds,
  String? supportDirectory,
}) => BloodCoreHost(
  transport: CallbackBloodTransport(wire.exchange),
  sessionId: 101,
  audioBridge: audio,
  seedCatalog: seeds ?? <BloodTrackMeta>[_meta('42'), _meta('43')],
  supportDirectory: supportDirectory,
  positionTickInterval: positionTickInterval,
);

PlaybackCommand _command(PlaybackAction action, String trackId, {int? positionMs}) =>
    PlaybackCommand(
      action: action,
      mediaId: trackId,
      playing: action != PlaybackAction.toggle,
      liked: false,
      positionMs: positionMs,
    );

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('timer and native duplicates end one load and artwork follows every play', () async {
    final wire = _FakeWire(positionMs: 19)
      ..endedStarted = Completer<void>()
      ..endedGate = Completer<void>();
    final audio = _FakeAudio();
    final host = _host(
      wire,
      audio,
      seeds: <BloodTrackMeta>[_meta('42', durationMs: 20), _meta('43')],
      positionTickInterval: const Duration(milliseconds: 10),
    );
    addTearDown(() async {
      if (!wire.endedGate!.isCompleted) wire.endedGate!.complete();
      await host.dispose();
    });
    await host.start();
    expect(audio.plays.single.title, 'Track 42');
    expect(audio.plays.single.artworkAsset, 'asset://artwork/42');

    await wire.endedStarted!.future.timeout(const Duration(seconds: 2));
    audio.emitEnded();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(wire.endedLoads, <LoadRef>[LoadRef('101', '100')]);

    wire.endedGate!.complete();
    await _playerWhere(host, (player) => player.track?.id == '43' && player.playing);
    expect(audio.plays.last.title, 'Track 43');
    expect(audio.plays.last.artworkAsset, 'asset://artwork/43');

    expect(await host.playbackApi.send(_command(PlaybackAction.toggle, '43')), isNull);
    expect(await host.playbackApi.send(_command(PlaybackAction.toggle, '43')), isNull);
    expect(audio.plays, hasLength(3));
    expect(audio.plays.last.title, 'Track 43');
    expect(audio.plays.last.artworkAsset, 'asset://artwork/43');
    expect(wire.endedLoads, hasLength(1));
  });

  test('restored repeat one uses ended with a fresh load instead of a local seek', () async {
    final wire = _FakeWire(shuffle: true, repeat: 'one');
    final audio = _FakeAudio();
    final host = _host(wire, audio);
    addTearDown(host.dispose);
    await host.start();

    final initial = await _playerWhere(host, (_) => true);
    expect(initial.shuffle, isTrue);
    expect(initial.repeatMode, PlaybackRepeatMode.one);
    expect(wire.queueModeRequests, isNotEmpty);
    expect(wire.queueModeRequests.every((include) => include), isTrue);

    audio.emitEnded();
    final repeated = await _playerWhere(
      host,
      (player) => player.playing && player.loadId != initial.loadId,
    );
    expect(repeated.track?.id, '42');
    expect(repeated.repeatMode, PlaybackRepeatMode.one);
    expect(wire.endedLoads, <LoadRef>[LoadRef('101', '100')]);
    expect(wire.seekLoads, isEmpty);
    expect(audio.plays, hasLength(2));
    expect(audio.plays.last.positionMs, 0);
    expect(audio.plays.last.artworkAsset, 'asset://artwork/42');
  });

  test('queue restoration accepts omitted nullable mode fields', () async {
    final wire = _FakeWire(shuffle: true, repeat: 'all', omitModes: true);
    final audio = _FakeAudio();
    final host = _host(wire, audio);
    addTearDown(host.dispose);
    await host.start();

    final player = await _playerWhere(host, (_) => true);
    expect(player.shuffle, isFalse);
    expect(player.repeatMode, PlaybackRepeatMode.off);
    expect(wire.queueModeRequests, <bool>[true]);
  });

  test('natural stop adopts the ended reply without next or a second pause', () async {
    final wire = _FakeWire(selectedIndex: 1);
    final audio = _FakeAudio();
    final host = _host(wire, audio);
    addTearDown(host.dispose);
    await host.start();

    audio.emitEnded();
    final stopped = await _playerWhere(host, (player) => !player.playing);
    expect(stopped.track?.id, '43');
    expect(wire.endedLoads, <LoadRef>[LoadRef('101', '100')]);
    expect(wire.operations, isNot(contains('playback.next')));
    expect(wire.operations, isNot(contains('playback.pause')));
    expect(audio.pausePositions, <int>[0]);
  });

  test('an end captured before serialization never ends a replacement load', () async {
    final wire = _FakeWire()
      ..seekStarted = Completer<void>()
      ..seekGate = Completer<void>();
    final audio = _FakeAudio();
    final host = _host(wire, audio);
    addTearDown(() async {
      if (!wire.seekGate!.isCompleted) wire.seekGate!.complete();
      await host.dispose();
    });
    await host.start();

    final seeking = host.playbackApi.send(_command(PlaybackAction.seek, '42', positionMs: 1000));
    await wire.seekStarted!.future.timeout(const Duration(seconds: 2));
    final starting = host.playbackApi.send(_command(PlaybackAction.start, '43'));
    audio.emitEnded();
    wire.seekGate!.complete();
    expect(await seeking, isNull);
    expect(await starting, isNull);
    await host.playbackApi.appSettings();

    expect(wire.endedLoads, isEmpty);
    final player = await _playerWhere(host, (snapshot) => snapshot.track?.id == '43');
    expect(player.playing, isTrue);
  });

  test('a stale-load ended refusal is contained and never retried', () async {
    final wire = _FakeWire()..endedRefusal = 'stale_load';
    final audio = _FakeAudio();
    final host = _host(wire, audio);
    addTearDown(host.dispose);
    await host.start();

    audio.emitEnded();
    await host.playbackApi.appSettings();
    expect(wire.endedLoads, <LoadRef>[LoadRef('101', '100')]);
    expect(wire.operations, isNot(contains('playback.next')));
    expect(wire.operations, isNot(contains('playback.pause')));
  });

  test('an asynchronous ended transport failure is contained', () async {
    final wire = _FakeWire()..endedFailure = StateError('controlled failure');
    final audio = _FakeAudio();
    final host = _host(wire, audio);
    addTearDown(host.dispose);
    await host.start();

    audio.emitEnded();
    await host.playbackApi.appSettings();
    expect(wire.endedLoads, <LoadRef>[LoadRef('101', '100')]);
  });

  test('queued metadata survives persistence-cap eviction', () async {
    final tempDir = await Directory.systemTemp.createTemp('blood_host_queue_meta_test');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final wire = _FakeWire();
    final audio = _FakeAudio();
    final host = _host(wire, audio, supportDirectory: tempDir.path);
    addTearDown(host.dispose);
    await host.start();

    host.registerTrackMeta(_meta('43', title: 'Queued track'));
    for (var i = 0; i < 2000; i++) {
      host.registerTrackMeta(_meta('${1000 + i}'));
    }
    await host.dispose();

    final file = File('${tempDir.path}${Platform.pathSeparator}track_meta_catalog.json');
    final decoded = jsonDecode(await file.readAsString()) as Map<String, Object?>;
    final rows = (decoded['tracks'] as List<Object?>).cast<List<Object?>>();
    expect(rows, hasLength(2000));
    expect(rows.any((row) => row[0] == '43'), isTrue);
    expect(rows.any((row) => row[0] == '1000'), isFalse);
    expect(rows.any((row) => row[0] == '2999'), isTrue);
  });
}
