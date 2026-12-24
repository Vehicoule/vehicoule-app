import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/track_actions.dart';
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
        if (finder.hitTestable().evaluate().isEmpty) await tester.ensureVisible(finder);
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
      expect(find.byKey(const ValueKey('library-open-liked')), findsOneWidget);
      final recentImports = find.text(dark ? 'Imports récents' : 'Recent imports');
      if (recentImports.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          recentImports,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
      }
      expect(recentImports, findsOneWidget);
    });
    testWidgets('history occurrences and stale chart periods ($dark)', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(dark ? 320 : 780, 850);
      addTearDown(tester.view.reset);
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(events.close);
      final commands = <PlaybackCommand>[];
      const channel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
      const activity = 'dev.flutter.pigeon.vehicoule.PlaybackApi.listeningPage';
      final messenger = tester.binding.defaultBinaryMessenger;
      final codec = PlaybackApi.pigeonChannelCodec;
      final recent = Track(
        id: '0',
        title: 'Afterglow',
        artist: 'Noor',
        liked: true,
        imported: true,
      );
      var liked = true;
      final delayed = Completer<void>();
      final requests = <ListeningView>[];
      messenger.setMockMessageHandler(
        channel,
        (_) async => codec.encodeMessage([
          MusicPage(
            tracks: [recent],
            overview: MusicOverview(savedTracks: 5, likedTracks: 1, hasHistory: true),
          ),
        ]),
      );
      messenger.setMockMessageHandler(activity, (data) async {
        final args = codec.decodeMessage(data) as List;
        final view = args[3] as ListeningView;
        requests.add(view);
        if (view == ListeningView.shuffleHistory) {
          expect(args[2], 1);
          expect(args[4], isNull);
          return codec.encodeMessage([
            MusicPage(
              tracks: [
                Track(
                  id: 'older',
                  title: 'Echo',
                  artist: 'June',
                  liked: false,
                  listening: ListeningInfo(occurrence: 1, startedAtMs: 1, plays: 1),
                ),
              ],
            ),
          ]);
        }
        if (view == ListeningView.months6) await delayed.future;
        final history = view == ListeningView.history;
        final tracks = List.generate(view == ListeningView.year ? 0 : 6, (i) {
          final id = history && i == 2 ? 0 : i;
          return Track(
            id: '$id',
            title: ['Afterglow', 'Orion', 'Daybreak', 'Éclipse', 'Solstice', 'Distant Lights'][id],
            artist: ['Noor', 'June', 'Soleil', 'Ari', 'June', 'Ari'][id],
            liked: id == 0 && liked,
            listening: ListeningInfo(
              occurrence: history ? 100 - i : null,
              startedAtMs: history && liked
                  ? DateTime(2026, 12, 20 - i ~/ 3, 17 - i, 12).millisecondsSinceEpoch
                  : null,
              plays: history ? 1 : 24 - i * 3,
              delta: history ? null : [2, -1, null, 0, 1, -2][i],
            ),
          );
        });
        return codec.encodeMessage([MusicPage(tracks: tracks)]);
      });
      addTearDown(() {
        messenger.setMockMessageHandler(channel, null);
        messenger.setMockMessageHandler(activity, null);
      });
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
      void snapshot(int revision) => events.add(
        Player(
          choices: [recent],
          track: recent,
          selected: revision == 3,
          playing: false,
          seekable: false,
          libraryRevision: revision,
        ),
      );
      snapshot(1);
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      Future<void> tap(Finder finder) async {
        if (finder.hitTestable().evaluate().isEmpty) await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.byIcon(Icons.library_books_outlined));

      await tap(find.text(dark ? 'Historique' : 'History'));
      final back = find.byIcon(Icons.arrow_back_rounded);
      expect(find.ancestor(of: back, matching: find.byType(FloatingTopBar)), findsOneWidget);
      expect(find.text('Afterglow'), findsNWidgets(2));
      await tap(find.byType(FavoriteButton).first);
      expect(commands.single.action, PlaybackAction.favorite);
      expect(commands.single.fromListening, isTrue);
      liked = false;
      snapshot(2);
      await tester.pumpAndSettle();
      // Restored history preserves occurrence order without timestamps.
      expect(find.text(dark ? 'Plus tôt' : 'Earlier'), findsOneWidget);
      final repeated = tester
          .widgetList<FavoriteButton>(find.byType(FavoriteButton))
          .where((b) => b.track.id == '0');
      expect(repeated.length, 2);
      expect(repeated.every((b) => !b.track.liked), isTrue);
      commands.clear();
      await tap(find.text('Afterglow').last);
      expect(commands.single.fromListening, isTrue);
      expect(commands.single.mediaId, '0');
      events.add(Connection(ready: true));
      snapshot(3);
      await tester.pumpAndSettle();
      await tap(find.byKey(const ValueKey('top-bar-shuffle')));
      expect(commands.last.mediaId, 'older');
      await tap(back);
      await tap(find.text(dark ? 'Mon Top 50' : 'My Top 50'));
      expect(find.byType(MediaPodium), findsOneWidget);
      await tap(find.text(dark ? '6 mois' : '6 months'));
      await tap(find.byIcon(Icons.home_outlined));
      await tap(find.byIcon(Icons.library_books_outlined));
      await tap(find.text(dark ? '1 an' : '1 year'));
      delayed.complete();
      await tester.pumpAndSettle();
      expect(find.byType(MediaPodium), findsNothing);
      expect(
        find.text(dark ? 'Aucune écoute sur cette période.' : 'No plays in this period.'),
        findsOneWidget,
      );
      expect(requests, [
        ListeningView.history,
        ListeningView.history,
        ListeningView.history,
        ListeningView.shuffleHistory,
        ListeningView.days30,
        ListeningView.months6,
        ListeningView.months6,
        ListeningView.year,
      ]);
      await tap(back);
    });
  }

  for (final dark in [false, true]) {
    testWidgets(
      'compact M2 hub renders paired Liked hero, 3 grouped rows, and 2x2 Collections at 1.0x and stacks cleanly at 2.0x on 360dp ($dark)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 800);
        addTearDown(tester.view.reset);

        final events = StreamController<PlaybackEvent>.broadcast(sync: true);
        addTearDown(events.close);
        const channel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
        final messenger = tester.binding.defaultBinaryMessenger;
        const codec = PlaybackApi.pigeonChannelCodec;
        messenger.setMockMessageHandler(channel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final offset = args[1] as int;
          return codec.encodeMessage([
            MusicPage(
              tracks: [],
              overview: offset == 0
                  ? MusicOverview(
                      savedTracks: 0,
                      likedTracks: 0,
                      hasHistory: false,
                      hasAlbums: false,
                      hasArtists: false,
                    )
                  : null,
            ),
          ]);
        });
        addTearDown(() => messenger.setMockMessageHandler(channel, null));

        final scaleNotifier = ValueNotifier<double>(1.0);
        addTearDown(scaleNotifier.dispose);

        await tester.pumpWidget(
          ValueListenableBuilder<double>(
            valueListenable: scaleNotifier,
            builder: (context, scale, _) => MaterialApp(
              locale: Locale(dark ? 'fr' : 'en'),
              supportedLocales: const [Locale('en'), Locale('fr')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: playerTheme(dark ? Brightness.dark : Brightness.light),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: PlaybackShell(events: events.stream, send: (_) async => null),
            ),
          ),
        );
        events.add(
          Player(
            choices: const [],
            selected: false,
            playing: false,
            seekable: false,
            libraryRevision: 1,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byIcon(Icons.library_books_outlined));
        await tester.pumpAndSettle();

        final likedFinder = find.byKey(const ValueKey('library-open-liked'));
        final downloadsFinder = find.byKey(const ValueKey('library-open-downloads'));
        final historyFinder = find.byKey(const ValueKey('library-open-history'));
        final topFinder = find.byKey(const ValueKey('library-open-top'));
        final playlistsFinder = find.byKey(const ValueKey('library-open-playlists'));
        final albumsFinder = find.byKey(const ValueKey('library-open-albums'));
        final artistsFinder = find.byKey(const ValueKey('library-open-artists'));
        final localFilesFinder = find.byKey(const ValueKey('library-open-local-files'));
        final createPlaylistFinder = find.byKey(const ValueKey('library-create-playlist'));

        // All M2 hub entries are present even when empty.
        expect(likedFinder, findsOneWidget);
        expect(downloadsFinder, findsOneWidget);
        expect(historyFinder, findsOneWidget);
        expect(topFinder, findsOneWidget);
        expect(playlistsFinder, findsOneWidget);
        expect(albumsFinder, findsOneWidget);
        expect(artistsFinder, findsOneWidget);
        expect(localFilesFinder, findsOneWidget);
        expect(createPlaylistFinder, findsOneWidget);
        expect(find.byKey(const ValueKey('audio-import-track-folder')), findsOneWidget);
        expect(find.byKey(const ValueKey('audio-import-choose-audio')), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        // At 1.0x text scale on 360dp width:
        // Left Liked hero is paired beside the 3 stacked right-hand rows and stretches to match.
        final likedRect = tester.getRect(likedFinder);
        final downloadsRect = tester.getRect(downloadsFinder);
        final historyRect = tester.getRect(historyFinder);
        final topRect = tester.getRect(topFinder);
        expect(likedRect.right, lessThan(downloadsRect.left));
        expect(likedRect.top, closeTo(downloadsRect.top, 1.0));
        expect(likedRect.bottom, closeTo(topRect.bottom, 1.0));
        expect(downloadsRect.bottom, lessThanOrEqualTo(historyRect.top));
        expect(historyRect.bottom, lessThanOrEqualTo(topRect.top));
        expect(likedRect.height, greaterThanOrEqualTo(48));

        // Collections 2x2 grouped grid: Playlists | Albums on row 1, Artists | Local files on row 2.
        final playlistsRect = tester.getRect(playlistsFinder);
        final albumsRect = tester.getRect(albumsFinder);
        final artistsRect = tester.getRect(artistsFinder);
        final localFilesRect = tester.getRect(localFilesFinder);
        expect(playlistsRect.right, lessThan(albumsRect.left));
        expect(playlistsRect.top, closeTo(albumsRect.top, 1.0));
        expect(artistsRect.right, lessThan(localFilesRect.left));
        expect(artistsRect.top, closeTo(localFilesRect.top, 1.0));
        expect(playlistsRect.bottom, lessThanOrEqualTo(artistsRect.top));
        expect(tester.takeException(), isNull);

        // At 2.0x text scale on 360dp width: top hub and Collections stack cleanly without overflow.
        scaleNotifier.value = 2.0;
        await tester.pumpAndSettle();

        final stackedLikedRect = tester.getRect(likedFinder);
        final stackedDownloadsRect = tester.getRect(downloadsFinder);
        final stackedPlaylistsRect = tester.getRect(playlistsFinder);
        final stackedAlbumsRect = tester.getRect(albumsFinder);
        expect(stackedLikedRect.bottom, lessThanOrEqualTo(stackedDownloadsRect.top));
        expect(stackedPlaylistsRect.bottom, lessThanOrEqualTo(stackedAlbumsRect.top));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
