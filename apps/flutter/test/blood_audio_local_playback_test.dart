import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/artwork/artwork_source.dart';
import 'package:vehicoule/artwork/artwork_store.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';

const _channel = MethodChannel(bloodAudioMethodChannelName);

final class _FakeArtworkSource implements ArtworkByteSource {
  final Map<String, ArtworkPayload?> payloads = <String, ArtworkPayload?>{};
  final List<String> calls = <String>[];

  @override
  Future<ArtworkPayload?> loadMediaArtwork(String mediaId) async {
    calls.add(mediaId);
    return payloads[mediaId];
  }
}

ArtworkPayload _payload(List<int> bytes) => ArtworkPayload(
  bytes: Uint8List.fromList(bytes),
  accentR: 10,
  accentG: 20,
  accentB: 30,
  accentIsFallback: false,
);

Map<String, Object?> _statusMap() => <String, Object?>{
  'playing': true,
  'sessionActive': true,
  'playbackState': 3,
  'playState': 3,
  'framesWritten': 1024,
  'positionMs': 1250,
  'durationMs': 240000,
  'gain': 1.0,
  'title': 'Local title',
  'artist': 'Local artist',
  'nowPlayingTitle': 'Local title',
  'mode': 'local',
};

void _setHandler(Future<Object?> Function(MethodCall call) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    _channel,
    handler,
  );
}

void _clearHandler() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    _channel,
    null,
  );
}

Future<BloodAudioStatus?> _playLocal(
  BloodAudioBridge bridge, {
  String localFileId = '42',
  String? artworkAsset,
}) => bridge.playLocal(
  localFileId: localFileId,
  title: 'Local title',
  artist: 'Local artist',
  durationMs: 240000,
  positionMs: 1250,
  artworkAsset: artworkAsset,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    _setHandler((call) async {
      calls.add(call);
      return _statusMap();
    });
  });

  tearDown(_clearHandler);

  BloodAudioBridge newBridge() {
    final bridge = BloodAudioBridge(methodChannel: _channel);
    addTearDown(bridge.dispose);
    return bridge;
  }

  test('playLocal sends the exact local play map through LocalAudioPort', () async {
    final bridge = newBridge();
    final LocalAudioPort port = bridge;

    final status = await port.playLocal(
      localFileId: '42',
      title: 'Local title',
      artist: 'Local artist',
      durationMs: 240000,
      positionMs: 1250,
    );

    expect(status?.playing, isTrue);
    expect(status?.positionMs, 1250);
    expect(calls, hasLength(1));
    expect(calls.single.method, 'play');
    expect(calls.single.arguments, <String, Object?>{
      'localFileId': '42',
      'title': 'Local title',
      'artist': 'Local artist',
      'durationMs': 240000,
      'positionMs': 1250,
    });
  });

  test('playLocal accepts the canonical u64 boundaries', () async {
    final bridge = newBridge();

    await _playLocal(bridge, localFileId: '0');
    await _playLocal(bridge, localFileId: '18446744073709551615');

    expect(calls, hasLength(2));
    expect(calls.map((call) => (call.arguments as Map<Object?, Object?>)['localFileId']), <String>[
      '0',
      '18446744073709551615',
    ]);
  });

  test('playLocal rejects invalid u64 strings before touching the channel', () async {
    final bridge = newBridge();
    const invalidIds = <String>[
      '',
      '00',
      '01',
      '+1',
      '-1',
      ' 1',
      '1 ',
      '1.0',
      '1e0',
      'abc',
      '18446744073709551616',
      '123456789012345678901',
    ];

    for (final id in invalidIds) {
      await expectLater(_playLocal(bridge, localFileId: id), throwsArgumentError);
    }

    expect(calls, isEmpty);
  });

  test('playLocal forwards cached artwork and clears a missing cover', () async {
    final source = _FakeArtworkSource()..payloads['cover'] = _payload(<int>[4, 5, 6]);
    final store = ArtworkStore(source);
    addTearDown(store.dispose);
    final bridge = newBridge()..artworkStore = store;

    await _playLocal(bridge, artworkAsset: 'media:cover');
    await _playLocal(bridge, localFileId: '43', artworkAsset: 'media:missing');

    expect(source.calls, <String>['cover', 'missing']);
    expect(calls, hasLength(2));
    final first = calls[0].arguments as Map<Object?, Object?>;
    expect(first['localFileId'], '42');
    expect(first['artworkBytes'], isA<Uint8List>());
    expect((first['artworkBytes'] as Uint8List).toList(), <int>[4, 5, 6]);
    final second = calls[1].arguments as Map<Object?, Object?>;
    expect(second['localFileId'], '43');
    expect(second.containsKey('artworkBytes'), isTrue);
    expect(second['artworkBytes'], isNull);
  });

  test('playLocal returns null for platform failures and non-map replies', () async {
    final bridge = newBridge();
    final failures = <Object>[
      MissingPluginException('missing audio bridge'),
      PlatformException(code: 'blood_audio', message: 'boom'),
    ];

    for (final failure in failures) {
      _setHandler((call) async {
        calls.add(call);
        throw failure;
      });
      expect(await _playLocal(bridge), isNull);
    }

    _setHandler((call) async {
      calls.add(call);
      return 'not a status map';
    });
    expect(await _playLocal(bridge), isNull);
    expect(calls, hasLength(3));
  });

  test('remote play replaces local play without leaking local identity', () async {
    final bridge = newBridge();

    await _playLocal(bridge);
    await bridge.play(
      title: 'Remote title',
      artist: 'Remote artist',
      durationMs: 180000,
      positionMs: 0,
      pluginId: 'ytm',
      providerId: 'remote-provider-id',
      providerHandle: 77,
    );

    expect(calls, hasLength(2));
    expect(calls[0].method, 'play');
    expect(calls[0].arguments, <String, Object?>{
      'localFileId': '42',
      'title': 'Local title',
      'artist': 'Local artist',
      'durationMs': 240000,
      'positionMs': 1250,
    });
    expect(calls[1].method, 'play');
    expect(calls[1].arguments, <String, Object?>{
      'title': 'Remote title',
      'artist': 'Remote artist',
      'durationMs': 180000,
      'positionMs': 0,
      'pluginId': 'ytm',
      'providerId': 'remote-provider-id',
      'providerHandle': 77,
    });
  });
}
