import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_wire.dart';

// Focused tests for `playback.ended` and the `queue.list` queue modes
// (`includeMode` request flag, optional `shuffle`/`repeat` reply keys) against
// the pure-Dart Blood API v1 client. The transport is scripted: every command
// is decoded and each step returns canned response lines.

/// A fake transport that decodes each command and hands it to [handler],
/// which decides the response lines or the failure.
class _FakeTransport {
  _FakeTransport(this.handler);

  final Future<List<String>> Function(Map<String, Object?> command) handler;
  final List<Map<String, Object?>> sent = <Map<String, Object?>>[];

  Future<List<String>> exchange(String command) {
    final decoded = jsonDecode(command);
    if (decoded is! Map) throw StateError('command is not an object');
    final map = decoded.cast<String, Object?>();
    sent.add(map);
    return handler(map);
  }
}

/// A host that answers hello and attach immediately on the command's session
/// and delegates every other operation to [onOther].
_FakeTransport _scriptedHost(Future<List<String>> Function(Map<String, Object?> command) onOther) {
  return _FakeTransport((command) async {
    final id = command['id'] as String;
    final session = command['session'] as String;
    final op = command['op'] as String;
    if (op == 'hello') {
      return [_result(id, session, 'applied', change: null)];
    }
    if (op == 'attach') {
      return [_result(id, session, 'applied', change: null, value: _attachValue(session, '1'))];
    }
    return onOther(command);
  });
}

String _result(
  String id,
  String session,
  String status, {
  Object? change,
  Object? value,
  String? refusal,
}) {
  final map = <String, Object?>{
    'v': 1,
    'kind': 'result',
    'id': id,
    'session': session,
    'status': status,
  };
  switch (status) {
    case 'applied':
      map['change'] = change;
      if (value != null) map['value'] = value;
    case 'refused':
      map['refusal'] = refusal;
    default:
      throw StateError('unknown status $status');
  }
  return jsonEncode(map);
}

String _eventLine(String session, String seq, Object? change) {
  return jsonEncode(<String, Object?>{
    'v': 1,
    'kind': 'event',
    'session': session,
    'seq': seq,
    'change': change,
  });
}

Map<String, Object?> _attachValue(String session, String generation) {
  return <String, Object?>{
    'client': <String, Object?>{'session': session, 'generation': generation},
    'active': null,
    'playing': null,
    'favorite': false,
  };
}

Map<String, Object?> _playbackChange({Object? playing, Object? active}) {
  return <String, Object?>{'kind': 'playback', 'playing': playing, 'active': active};
}

Map<String, Object?> _queueListValue({Object? shuffle, Object? repeat, bool withModes = false}) {
  return <String, Object?>{
    'entries': <Object?>[
      <String, Object?>{
        'entry': <String, Object?>{'session': '6', 'serial': '1'},
        'track_id': '42',
      },
    ],
    'selected': <String, Object?>{'session': '6', 'serial': '1'},
    'active': null,
    if (withModes) 'shuffle': shuffle,
    if (withModes) 'repeat': repeat,
  };
}

Future<BridgeClient> _connectedClient(
  Future<List<String>> Function(Map<String, Object?> command) onOther, {
  void Function(BridgeEvent event)? onEvent,
}) async {
  final client = BridgeClient(_scriptedHost(onOther).exchange, onEvent: onEvent);
  await client.connect('6');
  await client.attach();
  return client;
}

void main() {
  test('playback.ended sends load args and parses advanced, ignored, stopped, refused', () async {
    final events = <BridgeEvent>[];
    var step = 0;
    final client = await _connectedClient((command) async {
      step += 1;
      final id = command['id'] as String;
      final session = command['session'] as String;
      final op = command['op'] as String;
      final args = command['args'] as Map<String, Object?>;
      expect(op, 'playback.ended');
      expect(args, <String, Object?>{
        'load': <String, Object?>{'session': '6', 'serial': '12'},
      });
      if (step == 1) {
        final change = _playbackChange(
          playing: <String, Object?>{'kind': 'track', 'id': '42'},
          active: <String, Object?>{
            'load': <String, Object?>{'session': '6', 'serial': '13'},
            'position_ms': '0',
          },
        );
        return [_result(id, session, 'applied', change: change), _eventLine(session, '1', change)];
      }
      if (step == 2) {
        return [_result(id, session, 'applied', change: null)];
      }
      if (step == 3) {
        final change = _playbackChange(playing: null, active: null);
        return [_result(id, session, 'applied', change: change), _eventLine(session, '2', change)];
      }
      return [_result(id, session, 'refused', refusal: 'stale_load')];
    }, onEvent: events.add);

    final advanced = await client.ended(LoadRef('6', '12'));
    expect(advanced.changed, isTrue);
    expect(advanced.playing?.id, '42');
    expect(advanced.active?.load, LoadRef('6', '13'));
    expect(advanced.active?.positionMs, '0');

    final ignored = await client.ended(LoadRef('6', '12'));
    expect(ignored.changed, isFalse);
    expect(ignored.playing, isNull);
    expect(ignored.active, isNull);

    final stopped = await client.ended(LoadRef('6', '12'));
    expect(stopped.changed, isTrue);
    expect(stopped.playing, isNull);
    expect(stopped.active, isNull);

    await expectLater(
      client.ended(LoadRef('6', '12')),
      throwsA(isA<BridgeRefusedException>().having((e) => e.refusal, 'refusal', 'stale_load')),
    );

    expect(events.length, 2);
    expect(events[0].change['kind'], 'playback');
    expect(events[1].change['kind'], 'playback');
    client.detach();
  });

  test('playback.ended rejects a contradicting event and suppresses it', () async {
    final events = <BridgeEvent>[];
    final client = await _connectedClient((command) async {
      final id = command['id'] as String;
      final session = command['session'] as String;
      return [
        _result(
          id,
          session,
          'applied',
          change: _playbackChange(
            playing: <String, Object?>{'kind': 'track', 'id': '42'},
            active: <String, Object?>{
              'load': <String, Object?>{'session': '6', 'serial': '13'},
              'position_ms': '0',
            },
          ),
        ),
        _eventLine(
          session,
          '1',
          _playbackChange(
            playing: <String, Object?>{'kind': 'track', 'id': '99'},
            active: <String, Object?>{
              'load': <String, Object?>{'session': '6', 'serial': '13'},
              'position_ms': '0',
            },
          ),
        ),
      ];
    }, onEvent: events.add);

    await expectLater(client.ended(LoadRef('6', '12')), throwsA(isA<BridgeProtocolException>()));
    expect(events, isEmpty);
    client.detach();
  });

  test('playback.ended rejects an active load on a foreign session', () async {
    final client = await _connectedClient((command) async {
      final id = command['id'] as String;
      final session = command['session'] as String;
      return [
        _result(
          id,
          session,
          'applied',
          change: _playbackChange(
            playing: <String, Object?>{'kind': 'track', 'id': '42'},
            active: <String, Object?>{
              'load': <String, Object?>{'session': '7', 'serial': '13'},
              'position_ms': '0',
            },
          ),
        ),
      ];
    });

    await expectLater(client.ended(LoadRef('6', '12')), throwsA(isA<BridgeProtocolException>()));
    client.detach();
  });

  test('playback.ended and queueList require a prior attach', () async {
    final client = BridgeClient(
      _scriptedHost((command) async {
        throw StateError('unexpected op ${command['op']}');
      }).exchange,
    );
    await client.connect('6');

    await expectLater(client.ended(LoadRef('6', '12')), throwsStateError);
    await expectLater(client.queueList(includeMode: true), throwsStateError);
    client.detach();
  });

  test('queueList sends includeMode only when enabled and exposes nullable modes', () async {
    var step = 0;
    final client = await _connectedClient((command) async {
      step += 1;
      final id = command['id'] as String;
      final session = command['session'] as String;
      final op = command['op'] as String;
      final args = command['args'] as Map<String, Object?>;
      expect(op, 'queue.list');
      if (step == 1) {
        expect(args, isEmpty);
        return [_result(id, session, 'applied', change: null, value: _queueListValue())];
      }
      if (step == 2) {
        expect(args, <String, Object?>{'includeMode': true});
        return [
          _result(
            id,
            session,
            'applied',
            change: null,
            value: _queueListValue(shuffle: true, repeat: 'all', withModes: true),
          ),
        ];
      }
      if (step == 3) {
        expect(args, <String, Object?>{'includeMode': true});
        // A host that predates queue modes answers the old shape.
        return [_result(id, session, 'applied', change: null, value: _queueListValue())];
      }
      expect(args, isEmpty);
      return [
        _result(
          id,
          session,
          'applied',
          change: null,
          value: _queueListValue(shuffle: false, repeat: 'one', withModes: true),
        ),
      ];
    });

    final plain = await client.queueList();
    expect(plain.entries.length, 1);
    expect(plain.shuffle, isNull);
    expect(plain.repeat, isNull);

    final withMode = await client.queueList(includeMode: true);
    expect(withMode.shuffle, isTrue);
    expect(withMode.repeat, 'all');
    expect(withMode.selected, LoadRef('6', '1'));

    final oldReply = await client.queueList(includeMode: true);
    expect(oldReply.shuffle, isNull);
    expect(oldReply.repeat, isNull);

    // Even when the reply carries modes, a disabled request omits the key.
    final disabled = await client.queueList(includeMode: false);
    expect(disabled.shuffle, isFalse);
    expect(disabled.repeat, 'one');
    client.detach();
  });

  test('queueList rejects malformed mode keys', () async {
    Future<BridgeClient> clientReturning(Object? value) => _connectedClient((command) async {
      final id = command['id'] as String;
      final session = command['session'] as String;
      return [_result(id, session, 'applied', change: null, value: value)];
    });

    final badShuffle = await clientReturning(
      _queueListValue(shuffle: 'yes', repeat: 'all', withModes: true),
    );
    await expectLater(
      badShuffle.queueList(includeMode: true),
      throwsA(isA<BridgeProtocolException>()),
    );
    badShuffle.detach();

    final badRepeat = await clientReturning(
      _queueListValue(shuffle: true, repeat: 'sometimes', withModes: true),
    );
    await expectLater(
      badRepeat.queueList(includeMode: true),
      throwsA(isA<BridgeProtocolException>()),
    );
    badRepeat.detach();

    final numericRepeat = await clientReturning(
      _queueListValue(shuffle: true, repeat: 5, withModes: true),
    );
    await expectLater(
      numericRepeat.queueList(includeMode: true),
      throwsA(isA<BridgeProtocolException>()),
    );
    numericRepeat.detach();

    expect(
      () => QueueListResult(
        entries: const <QueueRow>[],
        selected: null,
        active: null,
        repeat: 'sometimes',
      ),
      throwsArgumentError,
    );
  });

  test('wire decoder accepts optional mode keys and keeps the old shape', () {
    const head =
        '{"v":1,"kind":"result","id":"7","session":"6","status":"applied","change":null,"value":';

    final oldStyle = decodeReply(
      '$head{"entries":[{"entry":{"session":"6","serial":"1"},"track_id":"42"}],'
      '"selected":{"session":"6","serial":"1"},"active":null}}',
    );
    final oldValue = (oldStyle['value'] as Map).cast<String, Object?>();
    expect(oldValue.containsKey('shuffle'), isFalse);
    expect(oldValue.containsKey('repeat'), isFalse);

    final withModes = decodeReply(
      '$head{"entries":[],"selected":null,"active":null,"shuffle":true,"repeat":"all"}}',
    );
    final modeValue = (withModes['value'] as Map).cast<String, Object?>();
    expect(modeValue['shuffle'], isTrue);
    expect(modeValue['repeat'], 'all');

    expect(
      () => decodeReply(
        '$head{"entries":[],"selected":null,"active":null,"shuffle":"yes","repeat":"all"}}',
      ),
      throwsFormatException,
    );
    expect(
      () => decodeReply(
        '$head{"entries":[],"selected":null,"active":null,"shuffle":false,"repeat":"sometimes"}}',
      ),
      throwsFormatException,
    );
    expect(
      () => decodeReply(
        '$head{"entries":[],"selected":null,"active":null,"shuffle":false,"repeat":5}}',
      ),
      throwsFormatException,
    );
    expect(
      () => decodeReply('$head{"entries":[],"selected":null,"active":null,"modes":true}}'),
      throwsFormatException,
    );
    expect(() => decodeReply('$head{"entries":[],"selected":null}}'), throwsFormatException);
  });
}
