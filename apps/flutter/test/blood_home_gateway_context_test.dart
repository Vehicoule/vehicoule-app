import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/home/home_models.dart';

/// Minimal in-memory Blood API v1 wire for exercising the Home gateway's
/// ordered-context playback through a real [BloodCoreHost].
final class _GatewayWire {
  final String session = '101';
  final List<({LoadRef entry, String trackId})> entries = <({LoadRef entry, String trackId})>[];
  final List<String> operations = <String>[];
  final List<String> singleEnqueues = <String>[];
  final List<List<String>> batches = <List<String>>[];

  LoadRef? selected;
  LoadRef? activeLoad;
  String? currentTrackId;
  int positionMs = 0;

  int _generation = 0;
  int _seq = 0;
  int _nextEntrySerial = 1;
  int _nextLoadSerial = 100;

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
              'active': null,
              'playing': null,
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
        return _playbackReply(id);
      case 'position':
        // Unchanged sample: no position change event.
        return <String>[_result(id)];
      default:
        throw StateError('unexpected operation $op');
    }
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

  List<String> _playbackReply(String id) {
    final change = <String, Object?>{
      'kind': 'playback',
      'playing': _playingValue(),
      'active': _activeValue(),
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

HomeShelfItem _item(String providerId, String title) => HomeShelfItem(
  pluginId: 'plug-soundwave',
  providerId: providerId,
  kind: HomeItemKind.track,
  title: title,
  subtitle: 'Lina Mora',
);

String _derived(String providerId) => BloodCoreHost.deriveTrackId('plug-soundwave', providerId);

BloodCoreHost _host(_GatewayWire wire) => BloodCoreHost(
  transport: CallbackBloodTransport(wire.exchange),
  sessionId: 101,
  audioBridge: NoopBloodAudioBridge(),
  seedCatalog: <BloodTrackMeta>[],
  positionTickInterval: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ordered context enqueues following tracks after playback starts', () async {
    final wire = _GatewayWire();
    final host = _host(wire);
    addTearDown(host.dispose);
    await host.start();

    final rows = [
      _item('t1', 'Alpha'),
      _item('t2', 'Beta'),
      _item('t1', 'Alpha'),
      _item('t3', 'Gamma'),
    ];
    final gateway = host.homeGateway;
    expect(gateway, isA<RemoteDetailContextGateway>());
    final problem = await (gateway as RemoteDetailContextGateway).ingestAndPlayTrackInContext(
      rows[0],
      rows,
    );

    expect(problem, isNull);
    // The tapped track starts alone; the ordered context follows in one batch.
    expect(wire.singleEnqueues, <String>[_derived('t1')]);
    expect(wire.batches, <List<String>>[
      <String>[_derived('t2'), _derived('t1'), _derived('t3')],
    ]);
    expect(
      wire.operations.indexOf('playback.play'),
      lessThan(wire.operations.indexOf('queue.enqueue_many')),
    );
    // Duplicate occurrences stay distinct queue entries.
    expect(wire.entries.map((row) => row.trackId).toList(), <String>[
      _derived('t1'),
      _derived('t2'),
      _derived('t1'),
      _derived('t3'),
    ]);
    // No artificial likes or saves cross the wire.
    expect(wire.operations.where((op) => op == 'favorite.set' || op == 'save.set'), isEmpty);
    // Every context row got real catalog metadata, not a synthesized fallback.
    expect(host.metaForTrackId(_derived('t2')).title, 'Beta');
    expect(host.metaForTrackId(_derived('t3')).title, 'Gamma');
    expect(host.metaForTrackId(_derived('t2')).providerId, 't2');
  });

  test('context batch is bounded to fifty following tracks', () async {
    final wire = _GatewayWire();
    final host = _host(wire);
    addTearDown(host.dispose);
    await host.start();

    final rows = [for (var i = 0; i < 55; i++) _item('t$i', 'Track $i')];
    final gateway = host.homeGateway as RemoteDetailContextGateway;
    final problem = await gateway.ingestAndPlayTrackInContext(rows[0], rows);

    expect(problem, isNull);
    expect(wire.singleEnqueues, <String>[_derived('t0')]);
    expect(wire.batches, hasLength(1));
    expect(wire.batches.single, hasLength(50));
    expect(wire.batches.single.first, _derived('t1'));
    expect(wire.batches.single.last, _derived('t50'));
  });

  test('single-track ingest keeps the previous command shape', () async {
    final wire = _GatewayWire();
    final host = _host(wire);
    addTearDown(host.dispose);
    await host.start();

    final problem = await host.homeGateway.ingestAndPlayTrack(_item('t1', 'Alpha'));

    expect(problem, isNull);
    expect(wire.singleEnqueues, <String>[_derived('t1')]);
    expect(wire.batches, isEmpty);
    expect(wire.operations.where((op) => op == 'favorite.set' || op == 'save.set'), isEmpty);
  });

  test('a context not starting at the tapped item degrades to single-track play', () async {
    final wire = _GatewayWire();
    final host = _host(wire);
    addTearDown(host.dispose);
    await host.start();

    final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta'), _item('t3', 'Gamma')];
    final gateway = host.homeGateway as RemoteDetailContextGateway;
    final problem = await gateway.ingestAndPlayTrackInContext(rows[1], rows);

    expect(problem, isNull);
    expect(wire.singleEnqueues, <String>[_derived('t2')]);
    expect(wire.batches, isEmpty);
  });

  test('an empty context degrades to single-track play', () async {
    final wire = _GatewayWire();
    final host = _host(wire);
    addTearDown(host.dispose);
    await host.start();

    final gateway = host.homeGateway as RemoteDetailContextGateway;
    final problem = await gateway.ingestAndPlayTrackInContext(
      _item('t1', 'Alpha'),
      const <HomeShelfItem>[],
    );

    expect(problem, isNull);
    expect(wire.singleEnqueues, <String>[_derived('t1')]);
    expect(wire.batches, isEmpty);
  });
}
