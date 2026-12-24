import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/blood_wire.dart';

// Focused tests for `queue.enqueue_many` (batch atomic enqueue, reply and
// event validated against the first track only) and the optional page
// bookmark `layout` (`bookmark.add` argument, `bookmark.list` row decode)
// against the pure-Dart Blood API v1 client. The transport is scripted:
// every command is decoded and each step returns canned response lines.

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

/// A protocol-level error envelope, e.g. the `not_ready` answer a batch
/// enqueue receives when the session serial range is exhausted.
String _errorLine(String id, String session, String code) {
  return jsonEncode(<String, Object?>{
    'v': 1,
    'kind': 'error',
    'id': id,
    'session': session,
    'error': code,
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

Map<String, Object?> _enqueuedChange({
  String serial = '9',
  String trackId = '42',
  String queueLen = '3',
}) {
  return <String, Object?>{
    'kind': 'enqueued',
    'entry': <String, Object?>{'session': '6', 'serial': serial},
    'track_id': trackId,
    'queue_len': queueLen,
  };
}

Map<String, Object?> _pageRow({String page = '5', Object? layout}) {
  return <String, Object?>{
    'id': '2',
    'name': 'Cover',
    'edition': '8',
    'kind': 'page',
    'page': page,
    'layout': ?layout,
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
  test('enqueueMany sends every track id and validates the first track reply and event', () async {
    final events = <BridgeEvent>[];
    var step = 0;
    final client = await _connectedClient((command) async {
      step += 1;
      final id = command['id'] as String;
      final session = command['session'] as String;
      final op = command['op'] as String;
      final args = command['args'] as Map<String, Object?>;
      expect(op, 'queue.enqueue_many');
      if (step == 1) {
        expect(args, <String, Object?>{
          'track_ids': <String>['42', '43', '42'],
        });
        final change = _enqueuedChange(queueLen: '3');
        return [_result(id, session, 'applied', change: change), _eventLine(session, '1', change)];
      }
      if (step == 2) {
        expect(args, <String, Object?>{
          'track_ids': <String>['7'],
        });
        return [
          _result(
            id,
            session,
            'applied',
            change: _enqueuedChange(serial: '10', trackId: '7', queueLen: '4'),
          ),
        ];
      }
      return [_errorLine(id, session, 'not_ready')];
    }, onEvent: events.add);

    final batch = await client.enqueueMany(['42', '43', '42']);
    expect(batch.trackId, '42');
    expect(batch.entry, LoadRef('6', '9'));
    expect(batch.queueLen, '3');

    final single = await client.enqueueMany(['7']);
    expect(single.trackId, '7');
    expect(single.entry, LoadRef('6', '10'));

    await expectLater(
      client.enqueueMany(['42', '43']),
      throwsA(isA<BridgeErrorException>().having((e) => e.code, 'code', 'not_ready')),
    );

    expect(events.length, 1);
    expect(events[0].change['kind'], 'enqueued');
    client.detach();
  });

  test('enqueueMany enforces the 1..64 batch bounds client-side', () async {
    final transport = _scriptedHost((command) async {
      throw StateError('unexpected op ${command['op']}');
    });
    final client = BridgeClient(transport.exchange);
    await client.connect('6');
    await client.attach();

    await expectLater(client.enqueueMany([]), throwsArgumentError);
    await expectLater(client.enqueueMany(List<String>.filled(65, '1')), throwsArgumentError);
    await expectLater(client.enqueueMany(['42', '043']), throwsArgumentError);
    await expectLater(client.enqueueMany(['42', '18446744073709551616']), throwsArgumentError);
    expect(transport.sent.length, 2);

    final accepted = _scriptedHost((command) async {
      final id = command['id'] as String;
      final session = command['session'] as String;
      final args = command['args'] as Map<String, Object?>;
      final trackIds = args['track_ids'] as List<Object?>;
      expect(trackIds.length, 64);
      return [
        _result(
          id,
          session,
          'applied',
          change: _enqueuedChange(trackId: '1', queueLen: '64'),
        ),
      ];
    });
    final wide = BridgeClient(accepted.exchange);
    await wide.connect('6');
    await wide.attach();
    final result = await wide.enqueueMany(List<String>.generate(64, (i) => '${i + 1}'));
    expect(result.trackId, '1');
    expect(result.queueLen, '64');
    wide.detach();
    client.detach();
  });

  test('enqueueMany rejects a reply echoing a non-first track', () async {
    final client = await _connectedClient((command) async {
      final id = command['id'] as String;
      final session = command['session'] as String;
      return [_result(id, session, 'applied', change: _enqueuedChange(trackId: '43'))];
    });
    await expectLater(client.enqueueMany(['42', '43']), throwsA(isA<BridgeProtocolException>()));
    client.detach();
  });

  test('enqueueMany rejects a contradicting event and suppresses it', () async {
    final events = <BridgeEvent>[];
    final client = await _connectedClient((command) async {
      final id = command['id'] as String;
      final session = command['session'] as String;
      return [
        _result(id, session, 'applied', change: _enqueuedChange()),
        _eventLine(session, '1', _enqueuedChange(serial: '11')),
      ];
    }, onEvent: events.add);
    await expectLater(client.enqueueMany(['42', '43']), throwsA(isA<BridgeProtocolException>()));
    expect(events, isEmpty);
    client.detach();
  });

  test('enqueueMany rejects a foreign-session occurrence and requires attach', () async {
    final foreign = await _connectedClient((command) async {
      final id = command['id'] as String;
      final session = command['session'] as String;
      return [
        _result(
          id,
          session,
          'applied',
          change: <String, Object?>{
            'kind': 'enqueued',
            'entry': <String, Object?>{'session': '7', 'serial': '9'},
            'track_id': '42',
            'queue_len': '3',
          },
        ),
      ];
    });
    await expectLater(foreign.enqueueMany(['42']), throwsA(isA<BridgeProtocolException>()));
    foreign.detach();

    final unattached = BridgeClient(
      _scriptedHost((command) async {
        throw StateError('unexpected op ${command['op']}');
      }).exchange,
    );
    await unattached.connect('6');
    await expectLater(unattached.enqueueMany(['42']), throwsStateError);
    unattached.detach();
  });

  test('bookmark.add carries an optional layout on page bookmarks only', () async {
    var step = 0;
    final transport = _scriptedHost((command) async {
      step += 1;
      final id = command['id'] as String;
      final session = command['session'] as String;
      final op = command['op'] as String;
      final args = command['args'] as Map<String, Object?>;
      expect(op, 'bookmark.add');
      if (step == 1) {
        expect(args, <String, Object?>{
          'id': '2',
          'name': 'Cover',
          'edition': '8',
          'page': '5',
          'layout': '3',
        });
      }
      if (step == 2) {
        expect(args, <String, Object?>{'id': '3', 'name': 'Plain', 'edition': '8', 'page': '6'});
      }
      if (step == 3) {
        expect(args, <String, Object?>{
          'id': '4',
          'name': 'Default',
          'edition': '8',
          'page': '7',
          'layout': '0',
        });
      }
      final change = <String, Object?>{
        'kind': 'bookmark_added',
        'id': args['id'],
        'name': args['name'],
        'edition': args['edition'],
      };
      return [
        _result(id, session, 'applied', change: change),
        _eventLine(session, '$step', change),
      ];
    });
    final client = BridgeClient(transport.exchange);
    await client.connect('6');
    await client.attach();

    final withLayout = await client.addBookmark(
      id: '2',
      name: 'Cover',
      edition: '8',
      page: '5',
      layout: '3',
    );
    expect(withLayout.id, '2');

    final plain = await client.addBookmark(id: '3', name: 'Plain', edition: '8', page: '6');
    expect(plain.id, '3');

    final zeroLayout = await client.addBookmark(
      id: '4',
      name: 'Default',
      edition: '8',
      page: '7',
      layout: '0',
    );
    expect(zeroLayout.id, '4');

    await expectLater(
      client.addBookmark(
        id: '5',
        name: 'Passage',
        edition: '8',
        section: '2',
        offset: '15',
        layout: '3',
      ),
      throwsArgumentError,
    );
    await expectLater(
      client.addBookmark(id: '5', name: 'Bad', edition: '8', page: '5', layout: '03'),
      throwsArgumentError,
    );
    await expectLater(
      client.addBookmark(id: '5', name: 'Bad', edition: '8', layout: '3'),
      throwsArgumentError,
    );
    expect(transport.sent.length, 5);
    client.detach();
  });

  test('bookmarkList decodes the optional page layout; absent means layout zero', () async {
    var step = 0;
    final client = await _connectedClient((command) async {
      step += 1;
      final id = command['id'] as String;
      final session = command['session'] as String;
      if (step == 1) {
        return [
          _result(
            id,
            session,
            'applied',
            change: null,
            value: <String, Object?>{
              'bookmarks': <Object?>[
                _pageRow(layout: '3'),
                _pageRow(page: '6'),
                <String, Object?>{
                  'id': '1',
                  'name': 'Intro',
                  'edition': '8',
                  'kind': 'passage',
                  'section': '2',
                  'offset': '14',
                },
              ],
            },
          ),
        ];
      }
      return [
        _result(
          id,
          session,
          'applied',
          change: null,
          value: <String, Object?>{
            'bookmarks': <Object?>[_pageRow(layout: '0')],
          },
        ),
      ];
    });

    final list = await client.bookmarkList();
    expect(list.bookmarks.length, 3);
    final laidOut = list.bookmarks[0];
    expect(laidOut.isPage, isTrue);
    expect(laidOut.layout, '3');
    expect(laidOut.page, '5');
    final plain = list.bookmarks[1];
    expect(plain.isPage, isTrue);
    expect(plain.layout, isNull);
    final passage = list.bookmarks[2];
    expect(passage.isPassage, isTrue);
    expect(passage.layout, isNull);

    expect(
      laidOut,
      BookmarkRow(id: '2', name: 'Cover', edition: '8', kind: 'page', page: '5', layout: '3'),
    );
    expect(laidOut == plain, isFalse);

    await expectLater(client.bookmarkList(), throwsA(isA<BridgeProtocolException>()));
    client.detach();

    expect(
      () => BookmarkRow(id: '2', name: 'Cover', edition: '8', kind: 'page', page: '5', layout: '0'),
      throwsArgumentError,
    );
    expect(
      () => BookmarkRow(
        id: '1',
        name: 'Intro',
        edition: '8',
        kind: 'passage',
        section: '2',
        offset: '14',
        layout: '3',
      ),
      throwsArgumentError,
    );
  });

  test('wire decoder validates the optional page layout strictly', () {
    const head =
        '{"v":1,"kind":"result","id":"39","session":"6","status":"applied","change":null,"value":{"bookmarks":[';

    final withLayout = decodeReply(
      '$head{"id":"2","name":"Cover","edition":"8","kind":"page","page":"5","layout":"3"}]}}',
    );
    final rows = (withLayout['value'] as Map<String, Object?>)['bookmarks'] as List<Object?>;
    expect((rows[0] as Map<String, Object?>)['layout'], '3');

    final oldShape = decodeReply(
      '$head{"id":"2","name":"Cover","edition":"8","kind":"page","page":"5"}]}}',
    );
    final oldRows = (oldShape['value'] as Map<String, Object?>)['bookmarks'] as List<Object?>;
    expect((oldRows[0] as Map<String, Object?>).containsKey('layout'), isFalse);

    expect(
      () => decodeReply(
        '$head{"id":"2","name":"Cover","edition":"8","kind":"page","page":"5","layout":"0"}]}}',
      ),
      throwsFormatException,
    );
    expect(
      () => decodeReply(
        '$head{"id":"2","name":"Cover","edition":"8","kind":"page","page":"5","layout":"03"}]}}',
      ),
      throwsFormatException,
    );
    expect(
      () => decodeReply(
        '$head{"id":"2","name":"Cover","edition":"8","kind":"page","page":"5","layout":3}]}}',
      ),
      throwsFormatException,
    );
    expect(
      () => decodeReply(
        '$head{"id":"1","name":"Intro","edition":"8","kind":"passage","section":"2","offset":"14","layout":"3"}]}}',
      ),
      throwsFormatException,
    );
    expect(
      () => decodeReply(
        '$head{"id":"2","name":"Cover","edition":"8","kind":"page","page":"5","layout":"3","extra":1}]}}',
      ),
      throwsFormatException,
    );

    // Golden reply produced by the Blood host (app/wire_batch_layout_tests.blood):
    // zero layouts are omitted and nonzero layouts ride along after page.
    final golden = decodeReply(
      '{"v":1,"kind":"result","id":"8","session":"6","status":"applied","change":null,'
      '"value":{"bookmarks":[{"id":"1","name":"Legacy","edition":"7","kind":"page","page":"4"},'
      '{"id":"2","name":"Zero","edition":"7","kind":"page","page":"5"},'
      '{"id":"3","name":"Forty","edition":"7","kind":"page","page":"6","layout":"40"},'
      '{"id":"4","name":"Forty-one","edition":"7","kind":"page","page":"7","layout":"41"},'
      '{"id":"5","name":"Passage","edition":"7","kind":"passage","section":"2","offset":"14"}]}}',
    );
    final goldenRows = (golden['value'] as Map<String, Object?>)['bookmarks'] as List<Object?>;
    expect(goldenRows.length, 5);
    expect((goldenRows[0] as Map<String, Object?>).containsKey('layout'), isFalse);
    expect((goldenRows[2] as Map<String, Object?>)['layout'], '40');
    expect((goldenRows[4] as Map<String, Object?>)['kind'], 'passage');
  });
}
