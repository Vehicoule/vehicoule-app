import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(bloodAudioMethodChannelName);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  });

  group('resolveAndroidSupportDirectory', () {
    test('returns the path when the channel yields a non-empty string', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          expect(call.method, 'supportDir');
          return '/data/user/0/org.vehicoule.flutter/no_backup';
        },
      );
      final result = await BloodAudioBridge.resolveAndroidSupportDirectory();
      expect(result, '/data/user/0/org.vehicoule.flutter/no_backup');
    });

    test('returns null when the channel yields null', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => null,
      );
      final result = await BloodAudioBridge.resolveAndroidSupportDirectory();
      expect(result, isNull);
    });

    test('returns null when the channel yields an empty string', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => '',
      );
      final result = await BloodAudioBridge.resolveAndroidSupportDirectory();
      expect(result, isNull);
    });

    for (final path in ['relative/path', '  ', '/invalid\u0000path']) {
      test('rejects invalid Android paths (${path.codeUnits})', () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async => path,
        );
        expect(await BloodAudioBridge.resolveAndroidSupportDirectory(), isNull);
      });
    }

    test('returns null on MissingPluginException', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          throw MissingPluginException('no channel registered');
        },
      );
      final result = await BloodAudioBridge.resolveAndroidSupportDirectory();
      expect(result, isNull);
    });

    test('returns null on PlatformException', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          throw PlatformException(code: 'blood_audio', message: 'boom');
        },
      );
      final result = await BloodAudioBridge.resolveAndroidSupportDirectory();
      expect(result, isNull);
    });

    test('returns null on type mismatch (non-String result)', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => 42,
      );
      final result = await BloodAudioBridge.resolveAndroidSupportDirectory();
      expect(result, isNull);
    });
  });

  group('main.dart Android support directory guard', () {
    final mainDart = File('${Directory.current.path}/lib/main.dart');

    test('lib/main.dart exists at the package root', () {
      expect(
        mainDart.existsSync(),
        isTrue,
        reason: 'Run flutter test from the apps/flutter package root.',
      );
    });

    test('Android openHostAsync guards null supportDir before openNative', () {
      final source = mainDart.readAsStringSync();

      // Locate the Android async opener closure.
      final asyncStart = source.indexOf('openHostAsync: android');
      expect(asyncStart, isNot(-1), reason: 'Android openHostAsync closure missing.');

      // Scope to the closure body (up to the macOS openHost sibling).
      final macosStart = source.indexOf('openHost: android', asyncStart);
      expect(macosStart, isNot(-1), reason: 'macOS openHost sibling missing.');
      final closure = source.substring(asyncStart, macosStart);

      // The closure must resolve the directory via the platform channel.
      expect(
        closure,
        contains('BloodAudioBridge.resolveAndroidSupportDirectory()'),
        reason: 'Android opener must resolve the support directory via the channel.',
      );

      // The closure must guard against null/empty before calling openNative.
      expect(
        closure,
        contains('supportDir == null'),
        reason: 'Android opener must check supportDir for null before openNative.',
      );

      // The guard must throw BloodHostUnavailableException, not silently
      // pass null through to openNative.
      expect(
        closure,
        contains('BloodHostUnavailableException'),
        reason: 'Null supportDir must throw BloodHostUnavailableException.',
      );

      // The guard block must appear before the openNative call.
      final guardIndex = closure.indexOf('supportDir == null');
      final openNativeIndex = closure.indexOf('BloodCoreHost.openNative(');
      expect(
        guardIndex,
        lessThan(openNativeIndex),
        reason: 'The null guard must appear before the openNative call.',
      );

      // The openNative call must still pass cleanApp: true and the resolved
      // supportDirectory.
      expect(closure, contains('cleanApp: true'));
      expect(closure, contains('supportDirectory: supportDir'));
      expect(closure, contains('providerLiveMode: _providerLiveMode'));
    });

    test('macOS openHost does not pass a supportDirectory override', () {
      final source = mainDart.readAsStringSync();
      final macosStart = source.indexOf('openHost: android');
      expect(macosStart, isNot(-1), reason: 'macOS openHost closure missing.');

      // Scope to the macOS closure (up to the closing of BloodHostApp args).
      final closureEnd = source.indexOf('),', macosStart);
      final closure = source.substring(macosStart, closureEnd);

      expect(closure, contains('cleanApp: true'));
      expect(closure, contains('providerLiveMode: _providerLiveMode'));
      expect(
        closure,
        isNot(contains('supportDirectory')),
        reason: 'macOS relies on the default support directory resolution.',
      );
    });
  });
}
