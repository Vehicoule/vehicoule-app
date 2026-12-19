import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/ui/top_bar.dart';
import 'package:vehicoule/music/media_collection.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('liked tracks retry, paging, removal and undo ($dark)', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(dark ? 320 : 780, 850);
      addTearDown(tester.view.reset);
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(events.close);
      var rejectUndo = false;
      final commands = <PlaybackCommand>[];
      const channel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
      final messenger = tester.binding.defaultBinaryMessenger;
      final codec = PlaybackApi.pigeonChannelCodec;
      final offsets = <int>[];
      final older = Track(id: 'old', title: 'Orion', artist: 'June', liked: true);
      final recent = Track(
        id: 'recent',
        title: 'Afterglow',
        artist: 'Noor',
        liked: true,
        imported: true,
      );
      var likes = [older, recent];
      messenger.setMockMessageHandler(channel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final offset = args[1] as int;
        offsets.add(offset);
        final page = offsets.length == 1
            ? MusicPage(tracks: [], problem: .storage)
            : MusicPage(
                tracks: likes.skip(offset).take(likes.length > 2 ? 40 : 1).toList(),
                overview: offset == 0
                    ? MusicOverview(savedTracks: 2, likedTracks: likes.length)
                    : null,
              );
        return codec.encodeMessage([page]);
      });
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
              if (rejectUndo) return PlaybackProblem.storage;
              return null;
            },
          ),
        ),
      );
      void snapshot(int revision) => events.add(
        Player(
          choices: [recent],
          track: recent,
          selected: false,
          playing: false,
          seekable: false,
          libraryRevision: revision,
        ),
      );
      snapshot(1);
      await tester.pumpAndSettle();
      expect(offsets, isEmpty);
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.byIcon(Icons.library_books_outlined));
      await tap(find.text(dark ? 'Réessayer' : 'Try again'));
      await tap(find.text(dark ? 'Titres aimés' : 'Liked tracks'));
      final back = find.byIcon(Icons.arrow_back_rounded);
      expect(back, findsOneWidget);
      expect(find.ancestor(of: back, matching: find.byType(FloatingTopBar)), findsOneWidget);
      expect(
        tester.getBottomLeft(back).dy,
        lessThan(tester.getTopLeft(find.byType(SubpageHeaderBar)).dy),
      );
      expect(find.byKey(const ValueKey('top-bar-play')), findsOneWidget);
      expect(find.byKey(const ValueKey('top-bar-shuffle')), findsOneWidget);
      await tap(back);
      expect(back, findsNothing);
      await tap(find.text(dark ? 'Titres aimés' : 'Liked tracks'));
      await tap(find.byIcon(Icons.explore_outlined));
      expect(back, findsNothing);
      await tap(find.byIcon(Icons.library_books_outlined));
      expect(back, findsOneWidget);
      final more = find.text(dark ? 'Afficher la suite' : 'Show more');
      likes = [older];
      await tap(more);
      expect(more, findsNothing);
      expect(find.text(dark ? 'Réessayer' : 'Try again'), findsNothing);
      likes = [older, recent];
      snapshot(2);
      await tester.pumpAndSettle();
      await tap(more);
      expect(offsets, [0, 0, 1, 0, 1]);
      expect(find.text('Afterglow'), findsOneWidget);
      await tap(find.byTooltip(dark ? 'Retirer des favoris' : 'Remove from favorites').first);
      expect(commands.single.mediaId, 'old');
      expect(commands.single.liked, isTrue);
      expect(commands.single.fromLikedTracks, isTrue);
      likes = [];
      snapshot(3);
      await tester.pumpAndSettle();
      expect(find.textContaining(dark ? 'Touche le cœur' : 'Tap the heart'), findsOneWidget);
      rejectUndo = true;
      final undo = find.text(dark ? 'Annuler' : 'Undo');
      await tap(undo);
      expect(undo, findsOneWidget);
      rejectUndo = false;
      await tap(undo);
      expect(undo, findsNothing);
      expect(commands.last.mediaId, 'old');
      expect(commands.last.liked, isFalse);
      expect(commands.last.fromLikedTracks, isTrue);
      likes = [older];
      snapshot(4);
      await tester.pumpAndSettle();
      await tap(find.byTooltip(dark ? 'Retirer des favoris' : 'Remove from favorites').first);
      likes = [];
      snapshot(5);
      await tester.pumpAndSettle();
      expect(find.text(dark ? 'Annuler' : 'Undo'), findsOneWidget);
      likes = [older];
      snapshot(6);
      await tester.pumpAndSettle();
      expect(find.text(dark ? 'Annuler' : 'Undo'), findsNothing);
      await tap(find.text('Orion'));
      expect(commands.last.action, PlaybackAction.start);
      expect(commands.last.mediaId, 'old');
      likes = List.generate(
        32,
        (i) => Track(id: 't$i', title: 'Track $i', artist: 'Noor', liked: true),
      );
      snapshot(7);
      await tester.pumpAndSettle();
      final position = tester.getCenter(back);
      await tester.drag(find.text('Track 2'), const Offset(0, -610));
      await tester.pumpAndSettle();
      expect(find.text('Track 0').hitTestable(), findsNothing);
      expect(tester.getCenter(back), position);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(dark ? 'Imports récents' : 'Recent imports'), findsOneWidget);
    });
  }
}
