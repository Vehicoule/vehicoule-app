import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/blood/local_folder_import.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/library_flow.dart';
import 'package:vehicoule/music/local_files_flow.dart';
import 'package:vehicoule/music/local_files_strings.dart';
import 'package:vehicoule/music/media_collection.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/feed.dart';
import 'package:vehicoule/ui/top_bar.dart';

const _musicPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
const _localFoldersChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.localFolders';
const _localTracksChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.localTracks';
const _pickAudioChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.pickAudio';
const _pickFolderChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.pickFolder';
const _rescanFolderChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.rescanFolder';
const _stopFolderChannel = 'dev.flutter.pigeon.vehicoule.AudioImportApi.stopFolder';

Widget _app({
  required bool dark,
  required double textScale,
  required Stream<PlaybackEvent> events,
  required Future<PlaybackProblem?> Function(PlaybackCommand) send,
}) => MaterialApp(
  locale: Locale(dark ? 'fr' : 'en'),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  theme: playerTheme(dark ? Brightness.dark : Brightness.light),
  builder: (_, child) =>
      MediaQuery.withClampedTextScaling(minScaleFactor: textScale, child: child!),
  home: PlaybackShell(events: events, send: send),
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.hitTestable().evaluate().isEmpty) {
    final element = tester.element(finder);
    if (Scrollable.maybeOf(element) != null) {
      await Scrollable.ensureVisible(element, alignment: 0.5);
      await tester.pumpAndSettle();
    } else {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
    }
  }
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(
  WidgetTester tester,
  Finder target,
  Finder scrollable, {
  double delta = 300,
  int maxScrolls = 40,
}) async {
  await tester.scrollUntilVisible(target, delta, scrollable: scrollable, maxScrolls: maxScrolls);
  await tester.pumpAndSettle();
  final element = tester.element(target);
  if (Scrollable.maybeOf(element) != null) {
    await Scrollable.ensureVisible(element, alignment: 0.5);
    await tester.pumpAndSettle();
  }
}

void main() {
  group('First-use hub folder tracking and adaptive Collections', () {
    for (final dark in [false, true]) {
      testWidgets(
        'first-use folder tracking alongside audio import and adaptive Collections ($dark)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(dark ? 320 : 412, 860);
          addTearDown(tester.view.reset);

          final events = StreamController<PlaybackEvent>.broadcast(sync: true);
          addTearDown(events.close);
          final commands = <PlaybackCommand>[];
          final messenger = tester.binding.defaultBinaryMessenger;
          final playbackCodec = PlaybackApi.pigeonChannelCodec;
          final importCodec = AudioImportApi.pigeonChannelCodec;

          var hasAlbums = false;
          var hasArtists = false;
          var folderResult = FolderResult.cancelled;
          Completer<void>? pickGate;
          var pickFolderCalls = 0;
          var pickAudioCalls = 0;

          messenger.setMockMessageHandler(_musicPageChannel, (data) async {
            final args = playbackCodec.decodeMessage(data) as List;
            final offset = args[1] as int;
            return playbackCodec.encodeMessage([
              MusicPage(
                tracks: [],
                overview: offset == 0
                    ? MusicOverview(
                        savedTracks: hasAlbums ? 4 : 0,
                        likedTracks: 0,
                        hasHistory: false,
                        hasAlbums: hasAlbums,
                        hasArtists: hasArtists,
                      )
                    : null,
              ),
            ]);
          });
          messenger.setMockMessageHandler(_pickFolderChannel, (_) async {
            pickFolderCalls++;
            final gate = pickGate;
            if (gate != null) await gate.future;
            return importCodec.encodeMessage([folderResult]);
          });
          messenger.setMockMessageHandler(_pickAudioChannel, (_) async {
            pickAudioCalls++;
            return importCodec.encodeMessage([AudioImportResult.cancelled]);
          });
          addTearDown(() {
            messenger.setMockMessageHandler(_musicPageChannel, null);
            messenger.setMockMessageHandler(_pickFolderChannel, null);
            messenger.setMockMessageHandler(_pickAudioChannel, null);
          });

          await tester.pumpWidget(
            _app(
              dark: dark,
              textScale: dark ? 1.8 : 1.0,
              events: events.stream,
              send: (command) async {
                commands.add(command);
                return null;
              },
            ),
          );

          void publish(int revision, {List<Track> choices = const []}) => events.add(
            Player(
              choices: choices,
              track: choices.firstOrNull,
              selected: false,
              playing: false,
              seekable: false,
              libraryRevision: revision,
            ),
          );

          publish(1);
          await tester.pumpAndSettle();

          await _tap(tester, find.byIcon(Icons.library_books_outlined));
          expect(tester.takeException(), isNull);

          // First-use Collections shows Playlists and Local files.
          expect(find.text('Collections'), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-playlists')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-local-files')), findsOneWidget);
          expect(find.text(dark ? 'Fichiers locaux' : 'Local files'), findsOneWidget);

          // First-use card offers both folder tracking and individual audio import with >= 48dp targets.
          final trackFolderBtn = find.byKey(const ValueKey('audio-import-track-folder'));
          final chooseAudioBtn = find.byKey(const ValueKey('audio-import-choose-audio'));
          await tester.scrollUntilVisible(
            trackFolderBtn,
            160,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(trackFolderBtn, findsOneWidget);
          expect(chooseAudioBtn, findsOneWidget);
          expect(tester.getSize(trackFolderBtn).shortestSide, greaterThanOrEqualTo(48));
          expect(tester.getSize(chooseAudioBtn).shortestSide, greaterThanOrEqualTo(48));

          // Busy guard blocks concurrent folder/audio picker launches.
          pickGate = Completer<void>();
          await tester.ensureVisible(trackFolderBtn);
          await tester.pumpAndSettle();
          await tester.tap(trackFolderBtn);
          await tester.pump();
          expect(find.text(dark ? 'Ajout du dossier…' : 'Adding folder…'), findsOneWidget);
          await tester.tap(chooseAudioBtn, warnIfMissed: false);
          await tester.pump();
          expect(pickFolderCalls, 1);
          expect(pickAudioCalls, 0);
          pickGate.complete();
          pickGate = null;
          await tester.pumpAndSettle();

          // Revoked and failed folder picks show localized errors without emitting playback commands.
          folderResult = FolderResult.revoked;
          await _tap(tester, trackFolderBtn);
          expect(find.textContaining(dark ? 'révoqué' : 'revoked'), findsOneWidget);

          folderResult = FolderResult.failed;
          await _tap(tester, trackFolderBtn);
          expect(
            find.textContaining(dark ? 'Impossible de suivre' : 'Could not track'),
            findsOneWidget,
          );

          folderResult = FolderResult.completed;
          await _tap(tester, trackFolderBtn);
          expect(
            find.textContaining(dark ? 'Impossible de suivre' : 'Could not track'),
            findsNothing,
          );
          expect(commands, isEmpty);

          // Populated hub with Albums + Artists renders all four Collections tiles cohesively.
          hasAlbums = true;
          hasArtists = true;
          publish(2);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final playlistsTile = find.byKey(const ValueKey('library-open-playlists'));
          final albumsTile = find.byKey(const ValueKey('library-open-albums'));
          final artistsTile = find.byKey(const ValueKey('library-open-artists'));
          final localTile = find.byKey(const ValueKey('library-open-local-files'));
          expect(playlistsTile, findsOneWidget);
          expect(albumsTile, findsOneWidget);
          expect(artistsTile, findsOneWidget);
          expect(localTile, findsOneWidget);

          if (!dark) {
            // Wide normal text: 2x2 paired grid with equal heights per pair.
            expect(
              tester.getTopLeft(playlistsTile).dy,
              closeTo(tester.getTopLeft(albumsTile).dy, 0.5),
            );
            expect(
              tester.getTopLeft(artistsTile).dy,
              closeTo(tester.getTopLeft(localTile).dy, 0.5),
            );
            expect(
              tester.getSize(artistsTile).height,
              closeTo(tester.getSize(localTile).height, 0.5),
            );
          } else {
            // 320dp + 1.8x large text: cleanly stacked full-width rows with no overflow.
            expect(
              tester.getTopLeft(albumsTile).dy,
              greaterThan(tester.getTopLeft(playlistsTile).dy),
            );
            expect(tester.getTopLeft(localTile).dy, greaterThan(tester.getTopLeft(artistsTile).dy));
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('Local files root, nested folder detail, recovery, and stop confirmation', () {
    for (final dark in [false, true]) {
      testWidgets(
        'loading, error, retry, separation, bounded reads, recovery, stop & commands ($dark)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(dark ? 320 : 412, 860);
          addTearDown(tester.view.reset);

          final events = StreamController<PlaybackEvent>.broadcast(sync: true);
          addTearDown(events.close);
          final commands = <PlaybackCommand>[];
          final messenger = tester.binding.defaultBinaryMessenger;
          final playbackCodec = PlaybackApi.pigeonChannelCodec;
          final importCodec = AudioImportApi.pigeonChannelCodec;

          var revision = 1;
          var failFoldersOnce = true;
          var failIndividualOnce = true;
          Completer<void>? foldersGate;

          final folderRequests = <(int rev, int offset, int limit)>[];
          final trackRequests = <(int rev, String? folderId, int offset, int limit)>[];
          final rescannedIds = <String>[];
          final stoppedIds = <String>[];
          var pickFolderCount = 0;

          var folders = <LocalFolder>[
            LocalFolder(
              id: 'f-ok',
              title: 'Studio Sessions',
              count: 45,
              revoked: false,
              failed: false,
            ),
            LocalFolder(
              id: 'f-rev',
              title: 'SD Card Demos',
              count: 2,
              revoked: true,
              failed: false,
            ),
            LocalFolder(id: 'f-fail', title: 'Field Tapes', count: 1, revoked: false, failed: true),
          ];

          final folderTracks = <String, List<Track>>{
            'f-ok': List.generate(
              45,
              (i) => Track(
                id: 'ft-$i',
                title: 'Folder Track $i',
                artist: 'Noor',
                liked: i == 0,
                imported: true,
                localOrigin: 'f-ok',
              ),
            ),
            'f-rev': [
              Track(
                id: 'rt-0',
                title: 'Revoked Echo',
                artist: 'June',
                liked: false,
                imported: true,
                localOrigin: 'f-rev',
              ),
            ],
            'f-fail': [
              Track(
                id: 'flt-0',
                title: 'Partial Tape',
                artist: 'Ari',
                liked: false,
                imported: true,
                localOrigin: 'f-fail',
              ),
            ],
          };

          var individualTracks = List.generate(
            42,
            (i) => Track(
              id: 'ind-$i',
              title: 'Single Copy $i',
              artist: 'Soleil',
              liked: i == 0,
              imported: true,
              localOrigin: '',
            ),
          );

          void publish({Track? current, bool selected = false, bool playing = false}) => events.add(
            Player(
              choices: [individualTracks.first],
              track: current ?? individualTracks.first,
              selected: selected,
              playing: playing,
              seekable: false,
              libraryRevision: revision,
            ),
          );

          messenger.setMockMessageHandler(_musicPageChannel, (data) async {
            final args = playbackCodec.decodeMessage(data) as List;
            final offset = args[1] as int;
            return playbackCodec.encodeMessage([
              MusicPage(
                tracks: offset == 0 ? [individualTracks.first] : [],
                overview: offset == 0
                    ? MusicOverview(savedTracks: 50, likedTracks: 1, hasHistory: false)
                    : null,
              ),
            ]);
          });

          messenger.setMockMessageHandler(_localFoldersChannel, (data) async {
            final args = playbackCodec.decodeMessage(data) as List;
            final rev = args[0] as int;
            final offset = args[1] as int;
            final limit = args[2] as int;
            expect(limit, inInclusiveRange(1, 100));
            folderRequests.add((rev, offset, limit));
            final gate = foldersGate;
            if (gate != null) await gate.future;
            if (failFoldersOnce) {
              failFoldersOnce = false;
              return playbackCodec.encodeMessage([
                FolderPage(items: [], problem: PlaybackProblem.storage),
              ]);
            }
            return playbackCodec.encodeMessage([
              FolderPage(items: folders.skip(offset).take(limit).toList()),
            ]);
          });

          messenger.setMockMessageHandler(_localTracksChannel, (data) async {
            final args = playbackCodec.decodeMessage(data) as List;
            final rev = args[0] as int;
            final folderId = args[1] as String?;
            final offset = args[2] as int;
            final limit = args[3] as int;
            expect(limit, inInclusiveRange(1, 100));
            trackRequests.add((rev, folderId, offset, limit));
            if (folderId == null && failIndividualOnce) {
              failIndividualOnce = false;
              return playbackCodec.encodeMessage([
                MusicPage(tracks: [], problem: PlaybackProblem.storage),
              ]);
            }
            final source = folderId == null
                ? individualTracks
                : (folderTracks[folderId] ?? const []);
            return playbackCodec.encodeMessage([
              MusicPage(tracks: source.skip(offset).take(limit).toList()),
            ]);
          });

          messenger.setMockMessageHandler(_pickFolderChannel, (_) async {
            pickFolderCount++;
            // Simulate regranting the revoked folder.
            folders = [
              for (final f in folders)
                if (f.id == 'f-rev')
                  LocalFolder(
                    id: f.id,
                    title: f.title,
                    count: f.count,
                    revoked: false,
                    failed: false,
                  )
                else
                  f,
            ];
            revision++;
            publish();
            return importCodec.encodeMessage([FolderResult.completed]);
          });

          messenger.setMockMessageHandler(_rescanFolderChannel, (data) async {
            final args = importCodec.decodeMessage(data) as List;
            final id = args[0] as String;
            rescannedIds.add(id);
            if (id == 'f-fail') {
              folders = [
                for (final f in folders)
                  if (f.id == 'f-fail')
                    LocalFolder(id: f.id, title: f.title, count: 2, revoked: false, failed: false)
                  else
                    f,
              ];
              revision++;
              publish();
            }
            return importCodec.encodeMessage([FolderResult.completed]);
          });

          messenger.setMockMessageHandler(_stopFolderChannel, (data) async {
            final args = importCodec.decodeMessage(data) as List;
            final id = args[0] as String;
            stoppedIds.add(id);
            // Stopping removes folder from watched list while retaining orphan copies under Individual imports.
            folders = folders.where((f) => f.id != id).toList();
            individualTracks = [
              Track(
                id: 'retained-from-$id',
                title: 'Retained Copy From Stop',
                artist: 'Noor',
                liked: true,
                imported: true,
                localOrigin: '',
              ),
              ...individualTracks,
            ];
            revision++;
            publish();
            return importCodec.encodeMessage([FolderResult.completed]);
          });

          addTearDown(() {
            messenger.setMockMessageHandler(_musicPageChannel, null);
            messenger.setMockMessageHandler(_localFoldersChannel, null);
            messenger.setMockMessageHandler(_localTracksChannel, null);
            messenger.setMockMessageHandler(_pickFolderChannel, null);
            messenger.setMockMessageHandler(_rescanFolderChannel, null);
            messenger.setMockMessageHandler(_stopFolderChannel, null);
          });

          await tester.pumpWidget(
            _app(
              dark: dark,
              textScale: dark ? 1.8 : 1.0,
              events: events.stream,
              send: (command) async {
                commands.add(command);
                if (command.action == PlaybackAction.start) {
                  publish(selected: true, playing: false);
                }
                return null;
              },
            ),
          );

          events.add(Connection(ready: true));
          publish();
          await tester.pumpAndSettle();

          await _tap(tester, find.byIcon(Icons.library_books_outlined));

          // Gate initial folders read to verify loading state is distinct from empty.
          foldersGate = Completer<void>();
          await _tap(tester, find.byKey(const ValueKey('library-open-local-files')));
          expect(
            find.text(dark ? 'Chargement des dossiers suivis…' : 'Loading watched folders…'),
            findsOneWidget,
          );
          expect(find.textContaining(dark ? 'Aucun dossier' : 'No watched folders'), findsNothing);

          // Release initial read -> hits storage errors on both sections.
          foldersGate.complete();
          foldersGate = null;
          await tester.pumpAndSettle();

          // Single shared floating top bar only; no secondary back button; real Feed; no "All" filter.
          final back = find.byIcon(Icons.arrow_back_rounded);
          expect(back, findsOneWidget);
          expect(find.ancestor(of: back, matching: find.byType(FloatingTopBar)), findsOneWidget);
          expect(
            tester.getBottomLeft(back).dy,
            lessThan(tester.getTopLeft(find.byType(SubpageHeaderBar)).dy),
          );
          expect(find.byType(Feed), findsOneWidget);
          expect(find.text(dark ? 'Tout' : 'All'), findsNothing);

          final rootFeed = find.byKey(const PageStorageKey(('music', 'library', 'local-files')));
          final rootScrollable = find.descendant(of: rootFeed, matching: find.byType(Scrollable));

          // Retry both failed sections.
          expect(find.byKey(const ValueKey('local-folders-retry')), findsOneWidget);
          expect(find.byKey(const ValueKey('local-individual-retry')), findsOneWidget);
          await _tap(tester, find.byKey(const ValueKey('local-folders-retry')));
          await _scrollTo(
            tester,
            find.byKey(const ValueKey('local-individual-retry')),
            rootScrollable,
          );
          await _tap(tester, find.byKey(const ValueKey('local-individual-retry')));
          expect(tester.takeException(), isNull);

          // Watched folders and Individual imports are clearly separated.
          await _scrollTo(
            tester,
            find.text(dark ? 'Dossiers suivis' : 'Watched folders'),
            rootScrollable,
            delta: -300,
          );
          expect(find.text(dark ? 'Dossiers suivis' : 'Watched folders'), findsOneWidget);
          expect(find.text('Studio Sessions'), findsOneWidget);
          await _scrollTo(tester, find.text('SD Card Demos'), rootScrollable);
          expect(find.text(dark ? 'Accès révoqué' : 'Access revoked'), findsOneWidget);
          await _scrollTo(tester, find.text('Field Tapes'), rootScrollable);
          expect(find.text(dark ? 'Échec de l’analyse' : 'Scan failed'), findsOneWidget);
          await _scrollTo(
            tester,
            find.text(dark ? 'Imports individuels' : 'Individual imports'),
            rootScrollable,
          );
          expect(find.text(dark ? 'Imports individuels' : 'Individual imports'), findsOneWidget);

          // Individual import playback and like carry localOrigin == '' exclusively.
          final singleCopy0 = find.text('Single Copy 0');
          await _scrollTo(tester, singleCopy0, rootScrollable);
          await _tap(tester, singleCopy0);
          expect(commands.last.action, PlaybackAction.start);
          expect(commands.last.mediaId, 'ind-0');
          expect(commands.last.localOrigin, '');
          expect(commands.last.fromLikedTracks, isNull);
          expect(commands.last.fromListening, isNull);
          expect(commands.last.parentId, isNull);
          expect(commands.last.playlistId, isNull);

          final firstHeart = find.byType(FavoriteButton).first;
          await _tap(tester, firstHeart);
          expect(commands.last.action, PlaybackAction.favorite);
          expect(commands.last.mediaId, 'ind-0');
          expect(commands.last.localOrigin, '');

          // Bounded paging on Individual imports (42 items -> page 1 loads 40, page 2 loads remaining 2).
          expect(find.text('Single Copy 41'), findsNothing);
          await _scrollTo(tester, find.text('Single Copy 41'), rootScrollable, delta: 400);
          expect(find.text('Single Copy 41'), findsOneWidget);
          expect(trackRequests.any((req) => req.$2 == null && req.$3 == 40), isTrue);

          // Open revoked folder -> shows revoked banner -> Regrant access calls pickFolder and recovers.
          await _scrollTo(tester, find.text('SD Card Demos'), rootScrollable, delta: -500);
          await _tap(tester, find.text('SD Card Demos'));
          expect(find.byKey(const ValueKey('local-folder-revoked-banner')), findsOneWidget);
          expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
          await _tap(tester, find.byKey(const ValueKey('local-folder-regrant')));
          expect(pickFolderCount, 1);
          expect(find.byKey(const ValueKey('local-folder-revoked-banner')), findsNothing);

          // Back to Local files root.
          await _tap(tester, find.byIcon(Icons.arrow_back_rounded));
          await _scrollTo(tester, find.text('Field Tapes'), rootScrollable);
          expect(find.text('Field Tapes'), findsOneWidget);

          // Open failed folder -> shows failed banner -> Rescan calls rescanFolder and recovers.
          await _tap(tester, find.text('Field Tapes'));
          expect(find.byKey(const ValueKey('local-folder-failed-banner')), findsOneWidget);
          await _tap(tester, find.byKey(const ValueKey('local-folder-rescan')));
          expect(rescannedIds, contains('f-fail'));
          expect(find.byKey(const ValueKey('local-folder-failed-banner')), findsNothing);

          // Back to Local files root and open healthy folder with 45 tracks.
          await _tap(tester, find.byIcon(Icons.arrow_back_rounded));
          await _scrollTo(tester, find.text('Studio Sessions'), rootScrollable, delta: -300);
          await _tap(tester, find.text('Studio Sessions'));
          final detailFeed = find.byKey(
            const PageStorageKey(('music', 'library', 'local-folder', 'f-ok')),
          );
          final detailScrollable = find.descendant(
            of: detailFeed,
            matching: find.byType(Scrollable),
          );
          expect(find.text('Studio Sessions'), findsOneWidget);
          await _scrollTo(tester, find.text('Folder Track 0'), detailScrollable);
          expect(find.text('Folder Track 0'), findsOneWidget);
          expect(find.text('Folder Track 44'), findsNothing);

          // Folder track playback and favorite carry opaque folder localOrigin == 'f-ok'.
          await _tap(tester, find.text('Folder Track 0'));
          expect(commands.last.action, PlaybackAction.start);
          expect(commands.last.mediaId, 'ft-0');
          expect(commands.last.localOrigin, 'f-ok');
          expect(commands.last.fromLikedTracks, isNull);
          expect(commands.last.parentId, isNull);
          expect(commands.last.playlistId, isNull);

          await _tap(tester, find.byType(FavoriteButton).first);
          expect(commands.last.action, PlaybackAction.favorite);
          expect(commands.last.mediaId, 'ft-0');
          expect(commands.last.localOrigin, 'f-ok');

          // Bounded paging on folder tracks loads track 44.
          await _scrollTo(tester, find.text('Folder Track 44'), detailScrollable, delta: 400);
          expect(find.text('Folder Track 44'), findsOneWidget);
          expect(trackRequests.any((req) => req.$2 == 'f-ok' && req.$3 == 40), isTrue);

          // Stop tracking shows confirmation explaining original AND imported copies retained.
          await _scrollTo(
            tester,
            find.byKey(const ValueKey('local-folder-stop')),
            detailScrollable,
            delta: -500,
          );
          await _tap(tester, find.byKey(const ValueKey('local-folder-stop')));
          await _scrollTo(
            tester,
            find.byKey(const ValueKey('local-folder-stop-confirm-panel')),
            detailScrollable,
          );
          expect(find.byKey(const ValueKey('local-folder-stop-confirm-panel')), findsOneWidget);
          expect(
            find.textContaining(
              dark ? 'fichiers d’origine restent intacts' : 'original files stay untouched',
            ),
            findsOneWidget,
          );
          expect(
            find.textContaining(dark ? 'Imports individuels' : 'Individual imports'),
            findsOneWidget,
          );

          // System back dismisses confirmation FIRST without leaving folder detail.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('local-folder-stop-confirm-panel')), findsNothing);
          expect(find.byKey(const ValueKey(('local-folder-detail', 'f-ok'))), findsOneWidget);

          // Confirm stop -> calls stopFolder, exits detail, removes folder, retains copy in Individual imports!
          await _scrollTo(
            tester,
            find.byKey(const ValueKey('local-folder-stop')),
            detailScrollable,
            delta: -300,
          );
          await _tap(tester, find.byKey(const ValueKey('local-folder-stop')));
          await _scrollTo(
            tester,
            find.byKey(const ValueKey('local-folder-stop-confirm')),
            detailScrollable,
          );
          await _tap(tester, find.byKey(const ValueKey('local-folder-stop-confirm')));
          expect(stoppedIds, ['f-ok']);
          expect(find.byKey(const ValueKey(('local-folder-row', 'f-ok'))), findsNothing);
          await _scrollTo(tester, find.text('Retained Copy From Stop'), rootScrollable);
          expect(find.text('Retained Copy From Stop'), findsOneWidget);
          await _tap(tester, find.text('Retained Copy From Stop'));
          expect(commands.last.mediaId, 'retained-from-f-ok');
          expect(commands.last.localOrigin, '');
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('Scroll preservation, gestures, inactivity, and stale read fencing', () {
    testWidgets(
      'preserves scroll across nested detail & tab switches, cancels pointers, and fences stale reads',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 820);
        addTearDown(tester.view.reset);

        final events = StreamController<PlaybackEvent>.broadcast(sync: true);
        addTearDown(events.close);
        final commands = <PlaybackCommand>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        final playbackCodec = PlaybackApi.pigeonChannelCodec;

        var revision = 1;
        Completer<void>? individualPage2Gate;
        var blockIndividualPage2Once = true;

        final folders = List.generate(
          18,
          (i) =>
              LocalFolder(id: 'f-$i', title: 'Folder $i', count: 10, revoked: false, failed: false),
        );
        final individualTracks = List.generate(
          50,
          (i) => Track(
            id: 'ind-$i',
            title: 'Individual $i',
            artist: 'Artist',
            liked: false,
            imported: true,
            localOrigin: '',
          ),
        );
        final detailTracks = List.generate(
          25,
          (i) => Track(
            id: 'det-$i',
            title: 'Detail Track $i',
            artist: 'Artist',
            liked: false,
            imported: true,
            localOrigin: 'f-6',
          ),
        );

        messenger.setMockMessageHandler(_musicPageChannel, (data) async {
          final args = playbackCodec.decodeMessage(data) as List;
          final offset = args[1] as int;
          return playbackCodec.encodeMessage([
            MusicPage(
              tracks: [],
              overview: offset == 0
                  ? MusicOverview(savedTracks: 50, likedTracks: 0, hasHistory: false)
                  : null,
            ),
          ]);
        });

        messenger.setMockMessageHandler(_localFoldersChannel, (data) async {
          final args = playbackCodec.decodeMessage(data) as List;
          final offset = args[1] as int;
          final limit = args[2] as int;
          return playbackCodec.encodeMessage([
            FolderPage(items: folders.skip(offset).take(limit).toList()),
          ]);
        });

        messenger.setMockMessageHandler(_localTracksChannel, (data) async {
          final args = playbackCodec.decodeMessage(data) as List;
          final reqRev = args[0] as int;
          final folderId = args[1] as String?;
          final offset = args[2] as int;
          final limit = args[3] as int;
          if (folderId == null && offset == 40 && blockIndividualPage2Once) {
            blockIndividualPage2Once = false;
            individualPage2Gate = Completer<void>();
            await individualPage2Gate!.future;
            // Return expired null if revision moved on, or valid page if same revision.
            if (reqRev != revision) {
              return playbackCodec.encodeMessage([null]);
            }
          }
          final source = folderId == null ? individualTracks : detailTracks;
          return playbackCodec.encodeMessage([
            MusicPage(tracks: source.skip(offset).take(limit).toList()),
          ]);
        });

        addTearDown(() {
          messenger.setMockMessageHandler(_musicPageChannel, null);
          messenger.setMockMessageHandler(_localFoldersChannel, null);
          messenger.setMockMessageHandler(_localTracksChannel, null);
        });

        await tester.pumpWidget(
          _app(
            dark: false,
            textScale: 1.0,
            events: events.stream,
            send: (command) async {
              commands.add(command);
              return null;
            },
          ),
        );

        void publish() => events.add(
          Player(
            choices: [individualTracks.first],
            track: individualTracks.first,
            selected: false,
            playing: false,
            seekable: false,
            libraryRevision: revision,
          ),
        );

        events.add(Connection(ready: true));
        publish();
        await tester.pumpAndSettle();

        await _tap(tester, find.byIcon(Icons.library_books_outlined));
        await _tap(tester, find.byKey(const ValueKey('library-open-local-files')));

        // Scroll Local files root down so Folder 6 is visible and root offset > 0.
        final rootFeed = find.byKey(const PageStorageKey(('music', 'library', 'local-files')));
        final rootScrollable = find.descendant(of: rootFeed, matching: find.byType(Scrollable));
        await tester.drag(rootScrollable, const Offset(0, -420));
        await tester.pumpAndSettle();
        final savedRootOffset = tester.state<ScrollableState>(rootScrollable).position.pixels;
        expect(savedRootOffset, greaterThan(200));

        // Press down on Folder 6, then bump libraryRevision before pointer up -> PressGuard cancels tap!
        final folder6 = find.byKey(const ValueKey(('local-folder-row', 'f-6')));
        await tester.ensureVisible(folder6);
        await tester.pumpAndSettle();
        final held = await tester.startGesture(tester.getCenter(folder6));
        await tester.pump();
        revision++;
        publish();
        await tester.pump();
        await held.up();
        await tester.pumpAndSettle();
        // Should still be on Local files root (held pointer did not navigate across revision).
        expect(
          find.byKey(const PageStorageKey(('music', 'library', 'local-files'))),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey(('local-folder-detail', 'f-6'))), findsNothing);
        expect(find.text('Detail Track 0'), findsNothing);

        // Scroll down to trigger Individual imports page 2, then open Folder 6 while page 2 is still in flight.
        for (var i = 0; i < 20 && individualPage2Gate == null; i++) {
          await tester.drag(rootScrollable, const Offset(0, -400));
          await tester.pump();
        }
        if (individualPage2Gate == null) {
          final moreIndividual = find.byKey(const ValueKey('local-individual-more'));
          if (moreIndividual.evaluate().isNotEmpty) {
            await tester.tap(moreIndividual);
            await tester.pump();
          }
        }
        expect(individualPage2Gate, isNotNull);

        // Scroll back to Folder 6 and open it while page 2 is still pending.
        await tester.scrollUntilVisible(folder6, -500, scrollable: rootScrollable, maxScrolls: 40);
        await Scrollable.ensureVisible(tester.element(folder6), alignment: 0.5);
        await tester.pump();
        final offsetBeforeDetail = tester.state<ScrollableState>(rootScrollable).position.pixels;
        await _tap(tester, folder6);
        expect(find.text('Detail Track 0'), findsOneWidget);

        // Complete the stale individual page 2 reply while inside folder detail.
        individualPage2Gate!.complete();
        await tester.pumpAndSettle();

        // Scroll inside folder detail, switch to Explore and back -> detail route and scroll preserved.
        final detailFeed = find.byKey(
          const PageStorageKey(('music', 'library', 'local-folder', 'f-6')),
        );
        final detailScrollable = find.descendant(of: detailFeed, matching: find.byType(Scrollable));
        await tester.drag(detailScrollable, const Offset(0, -320));
        await tester.pumpAndSettle();
        final savedDetailOffset = tester.state<ScrollableState>(detailScrollable).position.pixels;
        expect(savedDetailOffset, greaterThan(150));

        await _tap(tester, find.byIcon(Icons.explore_outlined));
        expect(find.text('Detail Track 0'), findsNothing);
        await _tap(tester, find.byIcon(Icons.library_books_outlined));
        expect(
          tester.state<ScrollableState>(detailScrollable).position.pixels,
          closeTo(savedDetailOffset, 1.0),
        );

        // Back to Local files root -> preserves root scroll and allows page 2 to load cleanly!
        await _tap(tester, find.byIcon(Icons.arrow_back_rounded));
        expect(
          tester.state<ScrollableState>(rootScrollable).position.pixels,
          closeTo(offsetBeforeDetail, 1.0),
        );
        await _scrollTo(tester, find.text('Individual 49'), rootScrollable, delta: 450);
        expect(find.text('Individual 49'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('inactive navigation and disconnect/reattach guards preserve route safely', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 820);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      final playbackCodec = PlaybackApi.pigeonChannelCodec;
      final folderCalls = <int>[];

      messenger.setMockMessageHandler(_musicPageChannel, (data) async {
        final args = playbackCodec.decodeMessage(data) as List;
        final offset = args[1] as int;
        return playbackCodec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(savedTracks: 2, likedTracks: 0, hasHistory: false)
                : null,
          ),
        ]);
      });
      messenger.setMockMessageHandler(_localFoldersChannel, (data) async {
        final args = playbackCodec.decodeMessage(data) as List;
        folderCalls.add(args[0] as int);
        return playbackCodec.encodeMessage([
          FolderPage(
            items: [
              LocalFolder(id: 'f-1', title: 'Ambient', count: 1, revoked: false, failed: false),
            ],
          ),
        ]);
      });
      messenger.setMockMessageHandler(_localTracksChannel, (_) async {
        return playbackCodec.encodeMessage([
          MusicPage(
            tracks: [
              Track(
                id: 't-1',
                title: 'Drift',
                artist: 'Noor',
                liked: false,
                imported: true,
                localOrigin: 'f-1',
              ),
            ],
          ),
        ]);
      });
      addTearDown(() {
        messenger.setMockMessageHandler(_musicPageChannel, null);
        messenger.setMockMessageHandler(_localFoldersChannel, null);
        messenger.setMockMessageHandler(_localTracksChannel, null);
      });

      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      library.attach(1);

      var active = true;
      late StateSetter setHostState;
      final flowKey = GlobalKey<LibraryFlowState>();

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return MaterialApp(
              locale: const Locale('en'),
              supportedLocales: const [Locale('en'), Locale('fr')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: playerTheme(Brightness.light),
              home: MusicLibraryScope(
                notifier: library,
                command: (_, _, _) async => true,
                child: Scaffold(
                  body: LibraryFlow(
                    key: flowKey,
                    isActive: () => active,
                    header: 64,
                    tracks: const [],
                    actions: TrackActions(
                      current: null,
                      playing: false,
                      play: (_) => null,
                      favorite: (_) => null,
                    ),
                    builder: (page, bar) => Stack(
                      fit: StackFit.expand,
                      children: [
                        page,
                        if (bar != null)
                          Positioned(
                            top: 8,
                            left: 12,
                            right: 12,
                            child: FloatingTopBar(
                              leading: IconButton(
                                icon: const Icon(Icons.arrow_back_rounded),
                                onPressed: bar.onBack,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      // Open Local files and nested folder.
      await _tap(tester, find.byKey(const ValueKey('library-open-local-files')));
      await _tap(tester, find.byKey(const ValueKey(('local-folder-row', 'f-1'))));
      expect(find.text('Drift'), findsOneWidget);

      // Deactivating tab blocks pop().
      setHostState(() => active = false);
      await tester.pumpAndSettle();
      expect(flowKey.currentState!.pop(), isFalse);

      // Disconnect (library.value = null) while active preserves route and shows loading, then reattach restores.
      setHostState(() => active = true);
      await tester.pumpAndSettle();
      library.value = null;
      await tester.pumpAndSettle();
      expect(find.text('Ambient'), findsOneWidget);
      expect(find.text('Loading folder tracks…'), findsOneWidget);

      library.attach(2);
      await tester.pumpAndSettle();
      expect(find.text('Drift'), findsOneWidget);
      expect(folderCalls, contains(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'empty states, folder paging, top-bar play/rescan, external disappearance & favorite error',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 840);
        addTearDown(tester.view.reset);

        final events = StreamController<PlaybackEvent>.broadcast(sync: true);
        addTearDown(events.close);
        final commands = <PlaybackCommand>[];
        final rescanned = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        final playbackCodec = PlaybackApi.pigeonChannelCodec;
        final importCodec = AudioImportApi.pigeonChannelCodec;

        var revision = 1;
        var folders = <LocalFolder>[];
        var detailTracks = <Track>[];
        var failFavorite = false;

        void publish() => events.add(
          Player(
            choices: const [],
            track: null,
            selected: false,
            playing: false,
            seekable: false,
            libraryRevision: revision,
          ),
        );

        messenger.setMockMessageHandler(_musicPageChannel, (data) async {
          final args = playbackCodec.decodeMessage(data) as List;
          final offset = args[1] as int;
          return playbackCodec.encodeMessage([
            MusicPage(
              tracks: const [],
              overview: offset == 0
                  ? MusicOverview(savedTracks: 0, likedTracks: 0, hasHistory: false)
                  : null,
            ),
          ]);
        });
        messenger.setMockMessageHandler(_localFoldersChannel, (data) async {
          final args = playbackCodec.decodeMessage(data) as List;
          final offset = args[1] as int;
          final limit = args[2] as int;
          expect(limit, inInclusiveRange(1, 100));
          return playbackCodec.encodeMessage([
            FolderPage(items: folders.skip(offset).take(limit).toList()),
          ]);
        });
        messenger.setMockMessageHandler(_localTracksChannel, (data) async {
          final args = playbackCodec.decodeMessage(data) as List;
          final folderId = args[1] as String?;
          final offset = args[2] as int;
          final limit = args[3] as int;
          expect(limit, inInclusiveRange(1, 100));
          final src = folderId == null ? const <Track>[] : detailTracks;
          return playbackCodec.encodeMessage([
            MusicPage(tracks: src.skip(offset).take(limit).toList()),
          ]);
        });
        messenger.setMockMessageHandler(_rescanFolderChannel, (data) async {
          final args = importCodec.decodeMessage(data) as List;
          rescanned.add(args[0] as String);
          return importCodec.encodeMessage([FolderResult.completed]);
        });
        addTearDown(() {
          messenger.setMockMessageHandler(_musicPageChannel, null);
          messenger.setMockMessageHandler(_localFoldersChannel, null);
          messenger.setMockMessageHandler(_localTracksChannel, null);
          messenger.setMockMessageHandler(_rescanFolderChannel, null);
        });

        await tester.pumpWidget(
          _app(
            dark: false,
            textScale: 1.0,
            events: events.stream,
            send: (command) async {
              commands.add(command);
              if (command.action == PlaybackAction.favorite && failFavorite) {
                return PlaybackProblem.storage;
              }
              return null;
            },
          ),
        );

        events.add(Connection(ready: true));
        publish();
        await tester.pumpAndSettle();

        await _tap(tester, find.byIcon(Icons.library_books_outlined));
        await _tap(tester, find.byKey(const ValueKey('library-open-local-files')));

        // Empty states are distinct and informative.
        expect(find.textContaining('No watched folders yet'), findsOneWidget);
        expect(find.textContaining('No individually imported files yet'), findsOneWidget);

        // Populate 42 watched folders -> page 1 shows 40, Show more folders loads remaining 2.
        folders = List.generate(
          42,
          (i) => LocalFolder(
            id: 'wf-$i',
            title: 'Watched $i',
            count: i == 41 ? 1 : 0,
            revoked: false,
            failed: false,
          ),
        );
        revision++;
        publish();
        await tester.pumpAndSettle();

        final rootFeed = find.byKey(const PageStorageKey(('music', 'library', 'local-files')));
        final rootScrollable = find.descendant(of: rootFeed, matching: find.byType(Scrollable));
        expect(find.text('Watched 41'), findsNothing);
        await _scrollTo(
          tester,
          find.byKey(const ValueKey('local-folders-more')),
          rootScrollable,
          delta: 450,
        );
        await _tap(tester, find.byKey(const ValueKey('local-folders-more')));
        await _scrollTo(tester, find.text('Watched 41'), rootScrollable);
        expect(find.text('Watched 41'), findsOneWidget);

        // Open folder 41 when it has 0 tracks -> empty folder state; then populate 1 track.
        await _tap(tester, find.text('Watched 41'));
        expect(find.textContaining('No playable tracks found'), findsOneWidget);

        detailTracks = [
          Track(
            id: 'solo-1',
            title: 'Solo Song',
            artist: 'Aria',
            liked: false,
            imported: true,
            localOrigin: 'wf-41',
          ),
        ];
        revision++;
        publish();
        await tester.pumpAndSettle();
        expect(find.text('Solo Song'), findsOneWidget);

        // Shared top-bar Play and Rescan actions work on nested folder detail.
        await _tap(tester, find.byKey(const ValueKey('top-bar-play')));
        expect(commands.last.action, PlaybackAction.start);
        expect(commands.last.mediaId, 'solo-1');
        expect(commands.last.localOrigin, 'wf-41');

        await _tap(tester, find.byKey(const ValueKey('local-folder-top-rescan')));
        expect(rescanned, ['wf-41']);

        // Failed favorite shows live-region error without crashing.
        failFavorite = true;
        await _tap(tester, find.byType(FavoriteButton).first);
        expect(find.textContaining('Could not update'), findsOneWidget);

        // External disappearance of open folder shows localFolderNotFound state safely.
        folders = folders.where((f) => f.id != 'wf-41').toList();
        detailTracks = [];
        revision++;
        publish();
        await tester.pumpAndSettle();
        expect(find.text('This folder is no longer tracked.'), findsAtLeastNWidgets(1));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('LocalFolderImportScope folder action wiring', () {
    testWidgets('pick, regrant, rescan and stop prefer the scope and never touch Pigeon', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 860);
      addTearDown(tester.view.reset);

      final messenger = tester.binding.defaultBinaryMessenger;
      const playbackCodec = PlaybackApi.pigeonChannelCodec;
      const importCodec = AudioImportApi.pigeonChannelCodec;

      // The fake host catalog is whatever these mocks report on refresh; the
      // point under test is scope vs Pigeon routing plus notice/state handling.
      var folders = <LocalFolder>[];
      final folderTracks = <String, List<Track>>{
        'f-rev': [
          Track(
            id: 'rt-0',
            title: 'Revoked Echo',
            artist: 'June',
            liked: false,
            imported: true,
            localOrigin: 'f-rev',
          ),
        ],
        'f-fail': [
          Track(
            id: 'flt-0',
            title: 'Partial Tape',
            artist: 'Ari',
            liked: false,
            imported: true,
            localOrigin: 'f-fail',
          ),
        ],
        'f-ok': [
          Track(
            id: 'ft-0',
            title: 'Folder Track 0',
            artist: 'Noor',
            liked: false,
            imported: true,
            localOrigin: 'f-ok',
          ),
        ],
      };

      var pigeonPick = 0;
      var pigeonRescan = 0;
      var pigeonStop = 0;

      messenger.setMockMessageHandler(_localFoldersChannel, (data) async {
        final args = playbackCodec.decodeMessage(data) as List;
        final offset = args[1] as int;
        final limit = args[2] as int;
        return playbackCodec.encodeMessage([
          FolderPage(items: folders.skip(offset).take(limit).toList()),
        ]);
      });
      messenger.setMockMessageHandler(_localTracksChannel, (data) async {
        final args = playbackCodec.decodeMessage(data) as List;
        final folderId = args[1] as String?;
        final offset = args[2] as int;
        final limit = args[3] as int;
        final source = folderId == null
            ? const <Track>[]
            : (folderTracks[folderId] ?? const <Track>[]);
        return playbackCodec.encodeMessage([
          MusicPage(tracks: source.skip(offset).take(limit).toList()),
        ]);
      });
      messenger.setMockMessageHandler(_pickFolderChannel, (_) async {
        pigeonPick++;
        return importCodec.encodeMessage([FolderResult.cancelled]);
      });
      messenger.setMockMessageHandler(_rescanFolderChannel, (_) async {
        pigeonRescan++;
        return importCodec.encodeMessage([FolderResult.cancelled]);
      });
      messenger.setMockMessageHandler(_stopFolderChannel, (_) async {
        pigeonStop++;
        return importCodec.encodeMessage([FolderResult.cancelled]);
      });
      addTearDown(() {
        messenger.setMockMessageHandler(_localFoldersChannel, null);
        messenger.setMockMessageHandler(_localTracksChannel, null);
        messenger.setMockMessageHandler(_pickFolderChannel, null);
        messenger.setMockMessageHandler(_rescanFolderChannel, null);
        messenger.setMockMessageHandler(_stopFolderChannel, null);
      });

      var pickResult = FolderResult.completed;
      var rescanResult = FolderResult.completed;
      var stopResult = FolderResult.completed;
      var pickCalls = 0;
      final rescanCalls = <String>[];
      final stopCalls = <String>[];

      void markHealthy(String id) {
        folders = [
          for (final f in folders)
            if (f.id == id)
              LocalFolder(id: f.id, title: f.title, count: f.count, revoked: false, failed: false)
            else
              f,
        ];
      }

      Future<FolderResult> injectedPick() async {
        pickCalls++;
        if (pickResult == FolderResult.completed) {
          if (pickCalls == 1) {
            folders = [
              LocalFolder(
                id: 'f-rev',
                title: 'SD Card Demos',
                count: 1,
                revoked: true,
                failed: false,
              ),
              LocalFolder(
                id: 'f-fail',
                title: 'Field Tapes',
                count: 1,
                revoked: false,
                failed: true,
              ),
              LocalFolder(
                id: 'f-ok',
                title: 'Studio Sessions',
                count: 1,
                revoked: false,
                failed: false,
              ),
            ];
          } else {
            // A successful regrant clears the revoked flag host-side.
            markHealthy('f-rev');
          }
        }
        return pickResult;
      }

      Future<FolderResult> injectedRescan(String id) async {
        rescanCalls.add(id);
        if (rescanResult == FolderResult.completed) markHealthy(id);
        return rescanResult;
      }

      Future<FolderResult> injectedStop(String id) async {
        stopCalls.add(id);
        if (stopResult == FolderResult.completed) {
          folders = folders.where((f) => f.id != id).toList();
        }
        return stopResult;
      }

      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);
      library.attach(1);

      final flow = LocalFilesFlow(
        open: true,
        header: 0,
        actions: TrackActions(
          current: null,
          playing: false,
          play: (_) => null,
          favorite: (_) => null,
        ),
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
            child: LocalFolderImportScope(
              pickFolder: injectedPick,
              rescanFolder: injectedRescan,
              stopFolder: injectedStop,
              child: flow,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rootFeed = find.byKey(const PageStorageKey(('music', 'library', 'local-files')));
      final rootScrollable = find.descendant(of: rootFeed, matching: find.byType(Scrollable));

      Future<void> scrollRootToTop() async {
        await tester.drag(rootScrollable, const Offset(0, 600));
        await tester.pumpAndSettle();
      }

      // Root pick through the empty-state button routes to the scope.
      await _tap(tester, find.byKey(const ValueKey('local-files-empty-track-folder')));
      expect(pickCalls, 1);
      expect(pigeonPick, 0);
      await scrollRootToTop();
      expect(find.textContaining('Folder added and scanned.'), findsOneWidget);

      // Regrant from the revoked folder row: a revoked scope result maps to the
      // warning notice, then a completed regrant clears the banner host-side.
      pickResult = FolderResult.revoked;
      await _tap(tester, find.byKey(const ValueKey(('local-folder-row-regrant', 'f-rev'))));
      expect(pickCalls, 2);
      expect(pigeonPick, 0);
      await scrollRootToTop();
      expect(find.textContaining('Access to this folder was revoked'), findsOneWidget);

      pickResult = FolderResult.completed;
      await _tap(tester, find.byKey(const ValueKey(('local-folder-row-regrant', 'f-rev'))));
      expect(pickCalls, 3);
      expect(pigeonPick, 0);
      await scrollRootToTop();
      expect(find.textContaining('Selected folder updated.'), findsOneWidget);
      expect(find.byKey(const ValueKey(('local-folder-row-regrant', 'f-rev'))), findsNothing);

      // Rescan from the failed folder row: revoked maps to the warning notice,
      // then a completed rescan clears the failed flag host-side.
      rescanResult = FolderResult.revoked;
      await _tap(tester, find.byKey(const ValueKey(('local-folder-row-rescan', 'f-fail'))));
      expect(rescanCalls, ['f-fail']);
      expect(pigeonRescan, 0);
      await scrollRootToTop();
      expect(find.textContaining('Access to this folder was revoked'), findsOneWidget);

      rescanResult = FolderResult.completed;
      await _tap(tester, find.byKey(const ValueKey(('local-folder-row-rescan', 'f-fail'))));
      expect(rescanCalls, ['f-fail', 'f-fail']);
      expect(pigeonRescan, 0);
      await scrollRootToTop();
      expect(find.textContaining('Folder rescanned.'), findsOneWidget);
      expect(find.byKey(const ValueKey(('local-folder-row-rescan', 'f-fail'))), findsNothing);

      // Confirm-stop from the healthy folder detail routes to the scope, drops
      // the folder, closes the detail, and shows the retained-copies notice.
      await _tap(tester, find.text('Studio Sessions'));
      expect(find.byKey(const ValueKey(('local-folder-detail', 'f-ok'))), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('local-folder-stop')));
      await _tap(tester, find.byKey(const ValueKey('local-folder-stop-confirm')));
      expect(stopCalls, ['f-ok']);
      expect(pigeonStop, 0);
      expect(find.byKey(const ValueKey(('local-folder-detail', 'f-ok'))), findsNothing);
      await scrollRootToTop();
      expect(find.textContaining('Stopped tracking'), findsOneWidget);
      expect(find.textContaining('kept'), findsOneWidget);
      expect(find.byKey(const ValueKey(('local-folder-row', 'f-ok'))), findsNothing);

      // A failed stop keeps the detail open and shows the error notice.
      await _tap(tester, find.text('SD Card Demos'));
      expect(find.byKey(const ValueKey(('local-folder-detail', 'f-rev'))), findsOneWidget);
      stopResult = FolderResult.failed;
      await _tap(tester, find.byKey(const ValueKey('local-folder-stop')));
      await _tap(tester, find.byKey(const ValueKey('local-folder-stop-confirm')));
      expect(stopCalls, ['f-ok', 'f-rev']);
      expect(pigeonStop, 0);
      expect(find.byKey(const ValueKey(('local-folder-detail', 'f-rev'))), findsOneWidget);
      expect(find.textContaining('Could not stop tracking this folder'), findsOneWidget);

      expect(pigeonPick, 0);
      expect(pigeonRescan, 0);
      expect(pigeonStop, 0);
      expect(tester.takeException(), isNull);
    });
  });

  group('LocalFilesStrings EN/FR coverage', () {
    testWidgets('provides complete English and French labels', (tester) async {
      late Strings en;
      late Strings fr;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              en = Strings.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fr'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              fr = Strings.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(en.libraryLocalFiles, 'Local files');
      expect(fr.libraryLocalFiles, 'Fichiers locaux');
      expect(en.localWatchedFolders, isNot(fr.localWatchedFolders));
      expect(en.localIndividualImports, isNot(fr.localIndividualImports));
      expect(en.localStopConfirmBody('Music'), contains('Individual imports'));
      expect(fr.localStopConfirmBody('Musique'), contains('Imports individuels'));
      expect(en.localFolderStoppedNotice('Music'), contains('kept'));
      expect(fr.localFolderStoppedNotice('Musique'), contains('conservés'));
    });
  });
}
