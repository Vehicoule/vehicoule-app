import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/blood/local_folder_import.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/audio_import.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

const _pickFolderChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.pickFolder';

class _FolderPickCounters {
  int injected = 0;
  int pigeon = 0;
}

TrackActions _noopActions() =>
    TrackActions(current: null, playing: false, play: (_) => null, favorite: (_) => null);

Future<_FolderPickCounters> _pumpFolderHub(
  WidgetTester tester, {
  required bool withScope,
  required FolderResult result,
}) async {
  final counters = _FolderPickCounters();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMessageHandler(_pickFolderChannel, (_) async {
    counters.pigeon++;
    return AudioImportApi.pigeonChannelCodec.encodeMessage([result]);
  });
  addTearDown(() => messenger.setMockMessageHandler(_pickFolderChannel, null));

  Future<FolderResult> injected() async {
    counters.injected++;
    return result;
  }

  final scroll = ScrollController();
  addTearDown(scroll.dispose);
  final hub = AudioImport(scroll: scroll, header: 0, tracks: const [], actions: _noopActions());
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: playerTheme(Brightness.light),
      home: Scaffold(
        body: withScope
            ? LocalFolderImportScope(
                pickFolder: injected,
                rescanFolder: (_) async => FolderResult.cancelled,
                stopFolder: (_) async => FolderResult.cancelled,
                child: hub,
              )
            : hub,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return counters;
}

Future<void> _tapFolderButton(WidgetTester tester) async {
  final button = find.byKey(const ValueKey('audio-import-track-folder'));
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('audio picker, failure, cancellation and playback without samples ($dark)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(dark ? 320 : 412, 850);
      addTearDown(tester.view.reset);
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(events.close);
      final commands = <PlaybackCommand>[];
      const channel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.pickAudio';
      final messenger = tester.binding.defaultBinaryMessenger;
      var result = AudioImportResult.cancelled;
      messenger.setMockMessageHandler(
        channel,
        (_) async => AudioImportApi.pigeonChannelCodec.encodeMessage([result]),
      );
      addTearDown(() => messenger.setMockMessageHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(dark ? 'fr' : 'en'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: playerTheme(dark ? Brightness.dark : Brightness.light),
          builder: (_, child) =>
              MediaQuery.withClampedTextScaling(minScaleFactor: dark ? 1.8 : 1, child: child!),
          home: PlaybackShell(
            events: events.stream,
            send: (command) async {
              commands.add(command);
              return null;
            },
          ),
        ),
      );
      Player snapshot(List<Track> tracks) => Player(
        choices: tracks,
        track: tracks.firstOrNull,
        selected: false,
        playing: false,
        seekable: false,
        libraryRevision: tracks.length,
      );
      events.add(snapshot([]));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.library_books_outlined));
      await tester.pumpAndSettle();
      final pick = find.text(dark ? 'Choisir un fichier audio' : 'Choose an audio file');
      Future<void> choose() async {
        await tester.ensureVisible(pick);
        await tester.pumpAndSettle();
        await tester.tap(pick);
        await tester.pumpAndSettle();
      }

      await choose();
      expect(commands, isEmpty);
      result = .invalidAudio;
      await choose();
      expect(find.textContaining(dark ? 'lisible' : 'playable'), findsOneWidget);
      result = .imported;
      await choose();
      expect(commands, isEmpty);
      events.add(
        snapshot([
          Track(id: 'saved', title: 'Afterglow', artist: 'Noor', liked: false, imported: true),
        ]),
      );
      await tester.pumpAndSettle();
      if (dark) {
        await tester.drag(find.byIcon(Icons.add_rounded), const Offset(0, -300));
        await tester.pumpAndSettle();
      }
      final title = find.text('Afterglow');
      await tester.ensureVisible(title);
      await tester.pumpAndSettle();
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(commands.single.mediaId, 'saved');
      expect(commands.single.action, PlaybackAction.start);
      expect(tester.takeException(), isNull);
    });
  }

  group('LocalFolderImportScope folder pick wiring', () {
    testWidgets('completed pick uses the injected scope and shows no error', (tester) async {
      final counters = await _pumpFolderHub(
        tester,
        withScope: true,
        result: FolderResult.completed,
      );
      await _tapFolderButton(tester);
      expect(counters.injected, 1);
      expect(counters.pigeon, 0);
      expect(find.textContaining('revoked'), findsNothing);
      expect(find.textContaining('Could not track'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('cancelled pick uses the injected scope and shows no error', (tester) async {
      final counters = await _pumpFolderHub(
        tester,
        withScope: true,
        result: FolderResult.cancelled,
      );
      await _tapFolderButton(tester);
      expect(counters.injected, 1);
      expect(counters.pigeon, 0);
      expect(find.textContaining('revoked'), findsNothing);
      expect(find.textContaining('Could not track'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('revoked pick uses the injected scope and shows the revoked error', (tester) async {
      final counters = await _pumpFolderHub(tester, withScope: true, result: FolderResult.revoked);
      await _tapFolderButton(tester);
      expect(counters.injected, 1);
      expect(counters.pigeon, 0);
      expect(find.textContaining('Access to this folder was revoked'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('failed pick uses the injected scope and shows the track-failed error', (
      tester,
    ) async {
      final counters = await _pumpFolderHub(tester, withScope: true, result: FolderResult.failed);
      await _tapFolderButton(tester);
      expect(counters.injected, 1);
      expect(counters.pigeon, 0);
      expect(find.textContaining('Could not track this folder'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hub falls back to the Pigeon channel without a scope', (tester) async {
      final counters = await _pumpFolderHub(
        tester,
        withScope: false,
        result: FolderResult.cancelled,
      );
      await _tapFolderButton(tester);
      expect(counters.injected, 0);
      expect(counters.pigeon, 1);
      expect(tester.takeException(), isNull);
    });
  });
}
