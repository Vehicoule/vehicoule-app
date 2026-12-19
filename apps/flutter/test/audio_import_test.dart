import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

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
}
