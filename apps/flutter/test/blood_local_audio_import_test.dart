import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/blood/local_audio_import.dart';
import 'package:vehicoule/music/audio_import.dart';
import 'package:vehicoule/music/local_files_flow.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

const _uuid = '550e8400-e29b-41d4-a716-446655440000';
const _sha = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _pickAudioChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.pickAudio';
const _localFoldersChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.localFolders';
const _localTracksChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.localTracks';

Map<String, Object?> _validMap() => <String, Object?>{
  'fileName': '$_uuid.part',
  'title': 'Afterglow',
  'artist': 'Noor',
  'album': 'Singles',
  'durationMs': 1500,
  'size': 4,
  'sha256': _sha,
};

Map<String, Object?> _without(String key) => Map.of(_validMap())..remove(key);

Map<String, Object?> _with(String key, Object? value) => _validMap()..[key] = value;

Matcher _invalidAudio([String? messagePart]) => isA<PlatformException>()
    .having((e) => e.code, 'code', 'invalid_audio')
    .having((e) => e.message, 'message', messagePart == null ? isNotNull : contains(messagePart));

var _probeBuilds = 0;
Future<AudioImportResult> Function()? _probeSeen;

Future<AudioImportResult> _callbackA() async => AudioImportResult.cancelled;
Future<AudioImportResult> _callbackB() async => AudioImportResult.imported;

class _Probe extends StatelessWidget {
  const _Probe();

  @override
  Widget build(BuildContext context) {
    _probeBuilds++;
    _probeSeen = LocalAudioImportScope.maybeOf(context);
    return const SizedBox.shrink();
  }
}

class _ScopeHarness extends StatefulWidget {
  const _ScopeHarness();

  @override
  State<_ScopeHarness> createState() => _ScopeHarnessState();
}

class _ScopeHarnessState extends State<_ScopeHarness> {
  Future<AudioImportResult> Function() _callback = _callbackA;

  void setCallback(Future<AudioImportResult> Function() next) {
    setState(() => _callback = next);
  }

  @override
  Widget build(BuildContext context) =>
      LocalAudioImportScope(pickAudio: _callback, child: const _Probe());
}

class _PickCounters {
  int injected = 0;
  int pigeon = 0;
}

TrackActions _actions() =>
    TrackActions(current: null, playing: false, play: (_) => null, favorite: (_) => null);

Future<_PickCounters> _pumpAudioImportHub(WidgetTester tester, {required bool withScope}) async {
  final counters = _PickCounters();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMessageHandler(_pickAudioChannel, (_) async {
    counters.pigeon++;
    return AudioImportApi.pigeonChannelCodec.encodeMessage([AudioImportResult.cancelled]);
  });
  addTearDown(() => messenger.setMockMessageHandler(_pickAudioChannel, null));

  Future<AudioImportResult> injected() async {
    counters.injected++;
    return AudioImportResult.cancelled;
  }

  final scroll = ScrollController();
  addTearDown(scroll.dispose);
  final hub = AudioImport(scroll: scroll, header: 0, tracks: const [], actions: _actions());
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: playerTheme(Brightness.light),
      home: Scaffold(
        body: withScope ? LocalAudioImportScope(pickAudio: injected, child: hub) : hub,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return counters;
}

Future<_PickCounters> _pumpLocalFilesFlow(WidgetTester tester, {required bool withScope}) async {
  final counters = _PickCounters();
  final messenger = tester.binding.defaultBinaryMessenger;
  const playbackCodec = PlaybackApi.pigeonChannelCodec;
  messenger.setMockMessageHandler(
    _localFoldersChannel,
    (_) async => playbackCodec.encodeMessage([FolderPage(items: [])]),
  );
  messenger.setMockMessageHandler(
    _localTracksChannel,
    (_) async => playbackCodec.encodeMessage([MusicPage(tracks: [])]),
  );
  messenger.setMockMessageHandler(_pickAudioChannel, (_) async {
    counters.pigeon++;
    return AudioImportApi.pigeonChannelCodec.encodeMessage([AudioImportResult.cancelled]);
  });
  addTearDown(() {
    messenger.setMockMessageHandler(_localFoldersChannel, null);
    messenger.setMockMessageHandler(_localTracksChannel, null);
    messenger.setMockMessageHandler(_pickAudioChannel, null);
  });

  Future<AudioImportResult> injected() async {
    counters.injected++;
    return AudioImportResult.cancelled;
  }

  final library = MusicLibrary(PlaybackApi());
  addTearDown(library.dispose);
  library.attach(1);

  final flow = LocalFilesFlow(
    open: true,
    header: 0,
    actions: _actions(),
    isTabActive: () => true,
    onExit: () {},
    builder: (page, bar) => Scaffold(body: page ?? const SizedBox.shrink()),
  );
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: playerTheme(Brightness.light),
      home: MusicLibraryScope(
        notifier: library,
        command: (reader, action, track) async => true,
        child: withScope ? LocalAudioImportScope(pickAudio: injected, child: flow) : flow,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return counters;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(bloodLocalAudioMethodChannelName);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  });

  void mockPick(Object? Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => handler(call),
    );
  }

  group('LocalAudioPicker', () {
    late Directory temp;
    late String incoming;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('blood_local_audio_test_');
      incoming = '${temp.path}/offline-v1/incoming';
      await Directory(incoming).create(recursive: true);
    });

    tearDown(() async {
      if (temp.existsSync()) await temp.delete(recursive: true);
    });

    File stage(String name, int bytes) {
      final file = File('$incoming/$name');
      file.writeAsBytesSync(List.filled(bytes, 0xAB), flush: true);
      return file;
    }

    Future<File> stageSparse(String name, int size) async {
      final file = File('$incoming/$name');
      final raf = await file.open(mode: FileMode.write);
      await raf.setPosition(size - 1);
      await raf.writeByte(0);
      await raf.close();
      return file;
    }

    test('refuses an empty support directory', () {
      expect(() => LocalAudioPicker(supportDirectory: ''), throwsArgumentError);
    });

    test('returns null when the host reports a cancellation', () async {
      var called = false;
      mockPick((call) {
        called = true;
        expect(call.method, 'pickAudio');
        expect(call.arguments, isNull);
        return null;
      });
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      expect(await picker.pick(), isNull);
      expect(called, isTrue);
      expect(picker.incomingDirectory, incoming);
    });

    test('propagates a host invalid_audio PlatformException unchanged', () async {
      mockPick(
        (call) => throw PlatformException(
          code: 'invalid_audio',
          message: 'host refused the pick',
          details: 'detail',
        ),
      );
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(
        picker.pick(),
        throwsA(
          isA<PlatformException>()
              .having((e) => e.code, 'code', 'invalid_audio')
              .having((e) => e.message, 'message', 'host refused the pick')
              .having((e) => e.details, 'details', 'detail'),
        ),
      );
    });

    test('propagates a host failed PlatformException unchanged', () async {
      mockPick((call) => throw PlatformException(code: 'failed', message: 'copy failed'));
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(
        picker.pick(),
        throwsA(
          isA<PlatformException>()
              .having((e) => e.code, 'code', 'failed')
              .having((e) => e.message, 'message', 'copy failed'),
        ),
      );
    });

    test('returns the validated pick for a well-formed reply', () async {
      final staged = stage('$_uuid.part', 4);
      String? seenMethod;
      Object? seenArguments;
      mockPick((call) {
        seenMethod = call.method;
        seenArguments = call.arguments;
        return _validMap();
      });
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      final picked = await picker.pick();
      expect(seenMethod, 'pickAudio');
      expect(seenArguments, isNull);
      expect(picked, isNotNull);
      expect(picked!.file.path, staged.path);
      expect(picked.title, 'Afterglow');
      expect(picked.artist, 'Noor');
      expect(picked.album, 'Singles');
      expect(picked.durationMs, 1500);
      expect(picked.size, 4);
      expect(picked.sha256, _sha);
      // Ownership stays with the caller: the picker never deletes the file.
      expect(staged.existsSync(), isTrue);
    });

    test('accepts empty artist and album strings', () async {
      stage('$_uuid.part', 4);
      final map = _validMap()
        ..['artist'] = ''
        ..['album'] = '';
      mockPick((call) => map);
      final picked = await LocalAudioPicker(supportDirectory: temp.path).pick();
      expect(picked, isNotNull);
      expect(picked!.artist, isEmpty);
      expect(picked.album, isEmpty);
    });

    test('accepts an uppercase UUID file name', () async {
      const upper = '550E8400-E29B-41D4-A716-446655440000';
      final staged = stage('$upper.part', 4);
      final map = _validMap()..['fileName'] = '$upper.part';
      mockPick((call) => map);
      final picked = await LocalAudioPicker(supportDirectory: temp.path).pick();
      expect(picked, isNotNull);
      expect(picked!.file.path, staged.path);
    });

    test('uses an injected channel when provided', () async {
      const custom = MethodChannel('test.blood_local_audio');
      stage('$_uuid.part', 4);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(custom, (call) async => _validMap());
      addTearDown(() => messenger.setMockMethodCallHandler(custom, null));
      final picker = LocalAudioPicker(supportDirectory: temp.path, channel: custom);
      expect(await picker.pick(), isNotNull);
    });

    test('rejects a reply that is not a map', () async {
      mockPick((call) => 'not-a-map');
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(picker.pick(), throwsA(_invalidAudio('not a map')));
    });

    final invalidCases = <({String label, Map<String, Object?> map, String field})>[
      (label: 'a missing fileName', map: _without('fileName'), field: 'fileName'),
      (label: 'a non-string fileName', map: _with('fileName', 42), field: 'fileName'),
      (label: 'a null fileName', map: _with('fileName', null), field: 'fileName'),
      (label: 'a fileName without .part', map: _with('fileName', _uuid), field: 'fileName'),
      (
        label: 'a fileName with a suffix after .part',
        map: _with('fileName', '$_uuid.part.extra'),
        field: 'fileName',
      ),
      (label: 'a non-UUID fileName', map: _with('fileName', 'not-a-uuid.part'), field: 'fileName'),
      (label: 'a missing title', map: _without('title'), field: 'title'),
      (label: 'an empty title', map: _with('title', ''), field: 'title'),
      (label: 'a non-string title', map: _with('title', 42), field: 'title'),
      (label: 'a missing artist', map: _without('artist'), field: 'artist'),
      (label: 'a non-string artist', map: _with('artist', 42), field: 'artist'),
      (label: 'a missing album', map: _without('album'), field: 'album'),
      (label: 'a non-string album', map: _with('album', 42), field: 'album'),
      (label: 'a missing durationMs', map: _without('durationMs'), field: 'durationMs'),
      (label: 'a zero durationMs', map: _with('durationMs', 0), field: 'durationMs'),
      (label: 'a negative durationMs', map: _with('durationMs', -3), field: 'durationMs'),
      (label: 'a double durationMs', map: _with('durationMs', 1.5), field: 'durationMs'),
      (label: 'a string durationMs', map: _with('durationMs', '1500'), field: 'durationMs'),
      (label: 'a missing size', map: _without('size'), field: 'size'),
      (label: 'a zero size', map: _with('size', 0), field: 'size'),
      (label: 'a negative size', map: _with('size', -1), field: 'size'),
      (
        label: 'a size above 256 MiB',
        map: _with('size', bloodLocalAudioMaxPickBytes + 1),
        field: 'size',
      ),
      (label: 'a double size', map: _with('size', 4.0), field: 'size'),
      (label: 'a string size', map: _with('size', '4'), field: 'size'),
      (label: 'a missing sha256', map: _without('sha256'), field: 'sha256'),
      (
        label: 'an uppercase sha256',
        map: _with('sha256', List.filled(64, 'A').join()),
        field: 'sha256',
      ),
      (label: 'a short sha256', map: _with('sha256', _sha.substring(1)), field: 'sha256'),
      (label: 'a long sha256', map: _with('sha256', '${_sha}0'), field: 'sha256'),
      (
        label: 'a non-hex sha256',
        map: _with('sha256', List.filled(64, 'g').join()),
        field: 'sha256',
      ),
      (label: 'a non-string sha256', map: _with('sha256', 42), field: 'sha256'),
    ];

    for (final c in invalidCases) {
      test('rejects ${c.label}', () async {
        // A valid staged file stands behind the reply, so a validation slip
        // would succeed and fail this test instead of throwing for the
        // wrong reason.
        stage('$_uuid.part', 4);
        mockPick((call) => c.map);
        final picker = LocalAudioPicker(supportDirectory: temp.path);
        await expectLater(picker.pick(), throwsA(_invalidAudio(c.field)));
      });
    }

    test('rejects a missing staged file', () async {
      mockPick((call) => _validMap());
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(picker.pick(), throwsA(_invalidAudio('regular file')));
    });

    test('rejects a symlinked staged file', () async {
      final target = File('${temp.path}/outside.bin');
      target.writeAsBytesSync(List.filled(4, 0xAB), flush: true);
      await Link('$incoming/$_uuid.part').create(target.path);
      mockPick((call) => _validMap());
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(picker.pick(), throwsA(_invalidAudio('regular file')));
    });

    test('rejects a directory staged under the file name', () async {
      await Directory('$incoming/$_uuid.part').create();
      mockPick((call) => _validMap());
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(picker.pick(), throwsA(_invalidAudio('regular file')));
    });

    test('rejects a staged file whose length differs from the declared size', () async {
      stage('$_uuid.part', 4);
      final map = _validMap()..['size'] = 5;
      mockPick((call) => map);
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(picker.pick(), throwsA(_invalidAudio('length')));
    });

    test('rejects traversal file names even when the target file exists', () async {
      // A naive join would resolve ../escape.part outside incoming/.
      final escape = File('${temp.path}/offline-v1/escape.part');
      escape.writeAsBytesSync(List.filled(4, 0xAB), flush: true);
      final map = _validMap()
        ..['fileName'] = '../escape.part'
        ..['size'] = 4;
      mockPick((call) => map);
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(picker.pick(), throwsA(_invalidAudio('fileName')));
    });

    test('rejects file names with path separators even when the target exists', () async {
      await Directory('$incoming/nested').create();
      File('$incoming/nested/$_uuid.part').writeAsBytesSync(List.filled(4, 0xAB), flush: true);
      final map = _validMap()..['fileName'] = 'nested/$_uuid.part';
      mockPick((call) => map);
      final picker = LocalAudioPicker(supportDirectory: temp.path);
      await expectLater(picker.pick(), throwsA(_invalidAudio('fileName')));
    });

    test('accepts the 1-byte lower size bound', () async {
      stage('$_uuid.part', 1);
      final map = _validMap()..['size'] = 1;
      mockPick((call) => map);
      final picked = await LocalAudioPicker(supportDirectory: temp.path).pick();
      expect(picked, isNotNull);
      expect(picked!.size, 1);
    });

    test('accepts the 256 MiB upper size bound', () async {
      await stageSparse('$_uuid.part', bloodLocalAudioMaxPickBytes);
      final map = _validMap()..['size'] = bloodLocalAudioMaxPickBytes;
      mockPick((call) => map);
      final picked = await LocalAudioPicker(supportDirectory: temp.path).pick();
      expect(picked, isNotNull);
      expect(picked!.size, bloodLocalAudioMaxPickBytes);
    });
  });

  group('LocalAudioImportScope', () {
    testWidgets('maybeOf is null without a scope and returns the injected callback with one', (
      tester,
    ) async {
      Future<AudioImportResult> Function()? seen;
      final probe = Builder(
        builder: (context) {
          seen = LocalAudioImportScope.maybeOf(context);
          return const SizedBox.shrink();
        },
      );
      await tester.pumpWidget(MaterialApp(home: probe));
      expect(seen, isNull);
      await tester.pumpWidget(
        MaterialApp(
          home: LocalAudioImportScope(pickAudio: _callbackA, child: probe),
        ),
      );
      expect(identical(seen, _callbackA), isTrue);
    });

    testWidgets('dependents rebuild only when the callback identity changes', (tester) async {
      _probeBuilds = 0;
      _probeSeen = null;
      await tester.pumpWidget(const MaterialApp(home: _ScopeHarness()));
      final baseline = _probeBuilds;
      expect(baseline, greaterThan(0));
      expect(identical(_probeSeen, _callbackA), isTrue);
      final state = tester.state<_ScopeHarnessState>(find.byType(_ScopeHarness));
      state.setCallback(_callbackA);
      await tester.pump();
      expect(_probeBuilds, baseline);
      state.setCallback(_callbackB);
      await tester.pump();
      expect(_probeBuilds, baseline + 1);
      expect(identical(_probeSeen, _callbackB), isTrue);
    });
  });

  group('picker wiring', () {
    testWidgets('AudioImport hub prefers the injected callback and never double-invokes', (
      tester,
    ) async {
      final counters = await _pumpAudioImportHub(tester, withScope: true);
      final button = find.byKey(const ValueKey('audio-import-choose-audio'));
      expect(button, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(counters.injected, 1);
      expect(counters.pigeon, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AudioImport hub falls back to the Pigeon channel without a scope', (tester) async {
      final counters = await _pumpAudioImportHub(tester, withScope: false);
      final button = find.byKey(const ValueKey('audio-import-choose-audio'));
      expect(button, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(counters.injected, 0);
      expect(counters.pigeon, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('LocalFilesFlow prefers the injected callback and never double-invokes', (
      tester,
    ) async {
      final counters = await _pumpLocalFilesFlow(tester, withScope: true);
      final button = find.byKey(const ValueKey('local-files-empty-import-audio'));
      expect(button, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(counters.injected, 1);
      expect(counters.pigeon, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('LocalFilesFlow falls back to the Pigeon channel without a scope', (tester) async {
      final counters = await _pumpLocalFilesFlow(tester, withScope: false);
      final button = find.byKey(const ValueKey('local-files-empty-import-audio'));
      expect(button, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(counters.injected, 0);
      expect(counters.pigeon, 1);
      expect(tester.takeException(), isNull);
    });
  });
}
