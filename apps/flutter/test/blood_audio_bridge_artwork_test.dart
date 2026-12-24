import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/artwork/artwork_source.dart';
import 'package:vehicoule/artwork/artwork_store.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';

/// Scripted [ArtworkByteSource] recording every requested media ID.
final class _FakeArtworkSource implements ArtworkByteSource {
  final Map<String, Future<ArtworkPayload?> Function()> handlers =
      <String, Future<ArtworkPayload?> Function()>{};
  final List<String> calls = <String>[];

  @override
  Future<ArtworkPayload?> loadMediaArtwork(String mediaId) {
    calls.add(mediaId);
    final handler = handlers[mediaId];
    if (handler == null) return Future<ArtworkPayload?>.value(null);
    return handler();
  }
}

ArtworkPayload _payload(List<int> bytes) => ArtworkPayload(
  bytes: Uint8List.fromList(bytes),
  accentR: 10,
  accentG: 20,
  accentB: 30,
  accentIsFallback: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(bloodAudioMethodChannelName);
  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        calls.add(call);
        return <String, Object?>{
          'playing': call.method == 'play',
          'sessionActive': call.method != 'stop',
          'playbackState': call.method == 'play' ? 3 : 2,
          'playState': call.method == 'play' ? 3 : 2,
          'framesWritten': 1024,
          'positionMs': 0,
          'durationMs': 214000,
          'gain': 1.0,
          'title': 'Midnight Transit',
          'artist': 'Nocturne Ensemble',
          'nowPlayingTitle': 'Midnight Transit',
          'mode': 'tone',
        };
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  });

  List<MethodCall> playCalls() => calls.where((c) => c.method == 'play').toList();

  Map<Object?, Object?> argsOf(MethodCall call) => call.arguments as Map<Object?, Object?>;

  group('BloodAudioBridge artwork on play', () {
    test('sends cached store bytes as artworkBytes for a media: reference', () async {
      final source = _FakeArtworkSource();
      source.handlers['track-1'] = () async => _payload([1, 2, 3, 4]);
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      final status = await bridge.play(title: 'Midnight Transit', artworkAsset: 'media:track-1');

      expect(status?.playing, isTrue);
      expect(source.calls, <String>['track-1']);
      final args = argsOf(playCalls().single);
      expect(args['title'], 'Midnight Transit');
      expect(args['artworkBytes'], isA<Uint8List>());
      expect((args['artworkBytes'] as Uint8List).toList(), <int>[1, 2, 3, 4]);
    });

    test('reuses the cached entry on a second play without new source calls', () async {
      final source = _FakeArtworkSource();
      source.handlers['track-1'] = () async => _payload([7, 7]);
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      await bridge.play(title: 'A', artworkAsset: 'media:track-1');
      await bridge.play(title: 'A', artworkAsset: 'media:track-1');

      expect(source.calls, <String>['track-1']);
      expect(playCalls(), hasLength(2));
      for (final call in playCalls()) {
        expect((argsOf(call)['artworkBytes'] as Uint8List).toList(), <int>[7, 7]);
      }
    });

    test('sends an explicit null artworkBytes on a store miss', () async {
      final source = _FakeArtworkSource();
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      final status = await bridge.play(title: 'A', artworkAsset: 'media:missing');

      expect(status?.playing, isTrue);
      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isTrue);
      expect(args['artworkBytes'], isNull);
    });

    test('tolerates a source failure and still plays without a cover', () async {
      final source = _FakeArtworkSource();
      source.handlers['boom'] = () => throw StateError('host read failed');
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      final status = await bridge.play(title: 'A', artworkAsset: 'media:boom');

      expect(status?.playing, isTrue);
      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isTrue);
      expect(args['artworkBytes'], isNull);
    });

    test('bounds the artwork wait with the configured timeout', () async {
      final source = _FakeArtworkSource();
      final pending = Completer<ArtworkPayload?>();
      source.handlers['slow'] = () => pending.future;
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(
        methodChannel: channel,
        artworkLoadTimeout: const Duration(milliseconds: 50),
      )..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      final status = await bridge.play(title: 'A', artworkAsset: 'media:slow');

      // Without the bound this play would hang on the never-completing load.
      expect(status?.playing, isTrue);
      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isTrue);
      expect(args['artworkBytes'], isNull);

      // Release the in-flight store load so nothing dangles past the test.
      pending.complete(_payload([9]));
      await Future<void>.delayed(Duration.zero);
    });

    test('drops payloads over the native input cap', () async {
      final source = _FakeArtworkSource();
      source.handlers['big'] = () async => ArtworkPayload(
        bytes: Uint8List(bloodAudioMaxArtworkBytes + 1),
        accentR: 0,
        accentG: 0,
        accentB: 0,
        accentIsFallback: true,
      );
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      await bridge.play(title: 'A', artworkAsset: 'media:big');

      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isTrue);
      expect(args['artworkBytes'], isNull);
    });

    test('drops empty payloads', () async {
      final source = _FakeArtworkSource();
      source.handlers['empty'] = () async => _payload(<int>[]);
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      await bridge.play(title: 'A', artworkAsset: 'media:empty');

      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isTrue);
      expect(args['artworkBytes'], isNull);
    });

    test('ignores over-long asset references without touching the store', () async {
      final source = _FakeArtworkSource();
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      final longRef = 'media:${'x' * bloodAudioMaxArtworkAssetLength}';
      await bridge.play(title: 'A', artworkAsset: longRef);

      expect(source.calls, isEmpty);
      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isTrue);
      expect(args['artworkBytes'], isNull);
    });

    test('sends an explicit null for bundled (non-media:) references', () async {
      final source = _FakeArtworkSource();
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      await bridge.play(title: 'A', artworkAsset: 'assets/cover.jpg');

      expect(source.calls, isEmpty);
      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isTrue);
      expect(args['artworkBytes'], isNull);
    });

    test('omits the artworkBytes key entirely when artworkAsset is null', () async {
      final source = _FakeArtworkSource();
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      await bridge.play(title: 'A');

      expect(source.calls, isEmpty);
      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isFalse);
    });

    test('sends an explicit null when no store is attached', () async {
      final bridge = BloodAudioBridge(methodChannel: channel);
      addTearDown(bridge.dispose);

      final status = await bridge.play(title: 'A', artworkAsset: 'media:track-1');

      expect(status?.playing, isTrue);
      final args = argsOf(playCalls().single);
      expect(args.containsKey('artworkBytes'), isTrue);
      expect(args['artworkBytes'], isNull);
    });

    test('never sends a previous track bytes for a new track (no stale cover)', () async {
      final source = _FakeArtworkSource();
      source.handlers['a'] = () async => _payload([1, 2, 3]);
      // 'b' has no handler: the store reports a miss.
      final store = ArtworkStore(source);
      final bridge = BloodAudioBridge(methodChannel: channel)..artworkStore = store;
      addTearDown(() async {
        await bridge.dispose();
        store.dispose();
      });

      await bridge.play(title: 'A', artworkAsset: 'media:a');
      await bridge.play(title: 'B', artworkAsset: 'media:b');

      expect(source.calls, <String>['a', 'b']);
      expect(playCalls(), hasLength(2));
      expect((argsOf(playCalls()[0])['artworkBytes'] as Uint8List).toList(), <int>[1, 2, 3]);
      final second = argsOf(playCalls()[1]);
      expect(second.containsKey('artworkBytes'), isTrue);
      expect(second['artworkBytes'], isNull);
    });

    test('NoopBloodAudioBridge accepts artworkAsset and stays a no-op', () async {
      final bridge = NoopBloodAudioBridge();
      addTearDown(bridge.dispose);

      expect(await bridge.play(title: 'A', artworkAsset: 'media:track-1'), isNull);
    });
  });
}
