import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/downloads/downloads_flow.dart';
import 'package:vehicoule/downloads/downloads_strings.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

const _offlinePageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.offlinePage';
const _manageDownloadChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.manageDownload';

OfflineEntry _entry({
  required String id,
  String version = 'v1',
  String? mediaId,
  required String title,
  String artist = 'Artist',
  bool liked = false,
  OfflineUniverse universe = OfflineUniverse.music,
  OfflineStatus status = OfflineStatus.completed,
  int downloadedBytes = 4 * 1024 * 1024,
  int? totalBytes = 4 * 1024 * 1024,
  int reclaimableBytes = 4 * 1024 * 1024,
  bool playable = true,
  bool canCancel = false,
  bool canRetry = false,
  bool canRemove = true,
  String? downloadId,
  String? localOrigin,
  String? parentId,
  String? playlistId,
}) => OfflineEntry(
  id: id,
  version: version,
  item: Track(
    id: mediaId ?? 'media-$id',
    title: title,
    artist: artist,
    liked: liked,
    downloadId: downloadId,
    localOrigin: localOrigin,
    parentId: parentId,
    playlistId: playlistId,
  ),
  universe: universe,
  status: status,
  downloadedBytes: downloadedBytes,
  totalBytes: totalBytes,
  reclaimableBytes: reclaimableBytes,
  playable: playable,
  canCancel: canCancel,
  canRetry: canRetry,
  canRemove: canRemove,
);

Widget _buildHost({
  required GlobalKey<DownloadsFlowState> flowKey,
  required MusicLibrary library,
  required Future<bool> Function(MusicReader, PlaybackAction, Track) command,
  required bool open,
  required bool Function() isTabActive,
  required VoidCallback onExit,
  required bool dark,
  required double textScale,
  Track? current,
  bool playing = false,
  Object? playbackIdentity,
}) {
  final brightness = dark ? Brightness.dark : Brightness.light;
  return MaterialApp(
    locale: Locale(dark ? 'fr' : 'en'),
    supportedLocales: const [Locale('en'), Locale('fr')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: playerTheme(brightness),
    builder: (_, child) =>
        MediaQuery.withClampedTextScaling(minScaleFactor: textScale, child: child!),
    home: MusicLibraryScope(
      notifier: library,
      command: command,
      child: Builder(
        builder: (context) {
          final chrome = shellChromeColors(Theme.of(context).colorScheme);
          final s = Strings.of(context);
          return Scaffold(
            body: DownloadsFlow(
              key: flowKey,
              open: open,
              header: 68,
              actions: TrackActions(
                current: current,
                playing: playing,
                playbackIdentity: playbackIdentity,
                play: (_) => null,
                favorite: (_) => null,
              ),
              isTabActive: isTabActive,
              onExit: onExit,
              builder: (page, bar) => Stack(
                fit: StackFit.expand,
                children: [
                  page ?? const Center(child: Text('Library Hub')),
                  if (bar != null)
                    Positioned(
                      top: 8,
                      left: 12,
                      right: 12,
                      child: FloatingTopBar(
                        leading: TopBarCapsule(
                          color: chrome.capsuleSolid,
                          child: TopBarIconButton(
                            key: const ValueKey('test-top-back'),
                            chrome: chrome,
                            tooltip: s.back,
                            icon: Icons.arrow_back_rounded,
                            onPressed: bar.onBack,
                          ),
                        ),
                        trailing: bar.trailingActions != null && bar.trailingActions!.isNotEmpty
                            ? TopBarCapsule(
                                color: chrome.capsuleSolid,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    for (final action in bar.trailingActions!)
                                      TopBarIconButton(
                                        key: action.key,
                                        chrome: chrome,
                                        tooltip: action.tooltip,
                                        icon: action.icon,
                                        actionIdentity: action.actionIdentity,
                                        onPressed: action.onPressed,
                                      ),
                                  ],
                                ),
                              )
                            : null,
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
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

void main() {
  group('Adaptive Zinc/Graphite & EN/FR Downloads, universes, playability, and collapse', () {
    for (final dark in [false, true]) {
      testWidgets(
        'renders collapsible transfers above all-universe copies with strict playability (${dark ? "Graphite FR 320dp 1.8x" : "Zinc EN 412dp 1.0x"})',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(dark ? 320 : 412, dark ? 780 : 860);
          addTearDown(tester.view.reset);

          final messenger = tester.binding.defaultBinaryMessenger;
          final codec = PlaybackApi.pigeonChannelCodec;
          final sentCommands = <(PlaybackAction, Track)>[];

          final transfers = <OfflineEntry>[
            _entry(
              id: 'tr-1',
              version: 'tv1',
              title: 'Live Session EP',
              artist: 'Sora',
              universe: OfflineUniverse.music,
              status: OfflineStatus.downloading,
              downloadedBytes: 1536 * 1024,
              totalBytes: 6 * 1024 * 1024,
              reclaimableBytes: 1536 * 1024,
              playable: false,
              canCancel: true,
              canRetry: false,
              canRemove: false,
            ),
            _entry(
              id: 'tr-2',
              version: 'tv2',
              title: 'Northern Cinema Documentary',
              artist: 'Studio Nord',
              universe: OfflineUniverse.video,
              status: OfflineStatus.failed,
              downloadedBytes: 512 * 1024,
              totalBytes: 80 * 1024 * 1024,
              reclaimableBytes: 512 * 1024,
              playable: false,
              canCancel: false,
              canRetry: true,
              canRemove: true,
            ),
          ];
          final copies = <OfflineEntry>[
            _entry(
              id: 'cp-music',
              version: 'cv1',
              mediaId: 'm-music',
              title: 'Harbour Lights',
              artist: 'Noor',
              liked: false,
              universe: OfflineUniverse.music,
              status: OfflineStatus.completed,
              reclaimableBytes: 12 * 1024 * 1024,
              playable: true,
              canRemove: true,
              // Supply conflicting origin fields on input to verify exclusive downloadId stamping.
              localOrigin: 'stale-folder',
              parentId: 'stale-parent',
            ),
            _entry(
              id: 'cp-video',
              version: 'cv2',
              mediaId: 'm-video',
              title: 'Alpine Film',
              artist: 'Kinema',
              universe: OfflineUniverse.video,
              status: OfflineStatus.completed,
              reclaimableBytes: 420 * 1024 * 1024,
              // Even if playable were mistakenly true on Video, UI must never allow playback.
              playable: true,
              canRemove: true,
            ),
            _entry(
              id: 'cp-book',
              version: 'cv3',
              mediaId: 'm-book',
              title: 'Atlas of Tides',
              artist: 'M. Laurent',
              universe: OfflineUniverse.books,
              status: OfflineStatus.completed,
              reclaimableBytes: 8 * 1024 * 1024,
              playable: false,
              canRemove: true,
            ),
            _entry(
              id: 'cp-missing',
              version: 'cv4',
              mediaId: 'm-missing',
              title: 'Missing Master Track',
              artist: 'Archive',
              universe: OfflineUniverse.music,
              status: OfflineStatus.completed,
              reclaimableBytes: 0,
              playable: false,
              canRemove: true,
            ),
          ];

          messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final isTransfers = args[1] as bool;
            final offset = args[2] as int;
            final limit = args[3] as int;
            expect(limit, inInclusiveRange(1, 100));
            final source = isTransfers ? transfers : copies;
            return codec.encodeMessage([
              OfflinePage(items: source.skip(offset).take(limit).toList()),
            ]);
          });
          addTearDown(() => messenger.setMockMessageHandler(_offlinePageChannel, null));

          final library = MusicLibrary(PlaybackApi());
          addTearDown(library.dispose);
          library.attach(1);

          final flowKey = GlobalKey<DownloadsFlowState>();
          var playing = false;
          late StateSetter setHostState;
          await tester.pumpWidget(
            StatefulBuilder(
              builder: (_, setState) {
                setHostState = setState;
                return _buildHost(
                  flowKey: flowKey,
                  library: library,
                  command: (_, action, track) async {
                    sentCommands.add((action, track));
                    return true;
                  },
                  open: true,
                  isTabActive: () => true,
                  onExit: () {},
                  dark: dark,
                  textScale: dark ? 1.8 : 1.0,
                  current: copies.first.item,
                  playing: playing,
                );
              },
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // Shared top bar has Back and Refresh only; no unusable Search/Settings or All filter.
          expect(find.byKey(const ValueKey('test-top-back')), findsOneWidget);
          expect(find.byKey(const ValueKey('downloads-top-refresh')), findsOneWidget);
          expect(find.byIcon(Icons.search_rounded), findsNothing);
          expect(find.byIcon(Icons.settings_rounded), findsNothing);
          expect(find.text(dark ? 'Tout' : 'All'), findsNothing);

          // Localized title and Transfers section above Offline copies.
          expect(find.text(dark ? 'Téléchargements' : 'Downloads'), findsOneWidget);
          expect(find.text(dark ? 'Transferts' : 'Transfers'), findsOneWidget);

          final feedScrollable = find.descendant(
            of: find.byKey(const PageStorageKey(('shared', 'downloads'))),
            matching: find.byType(Scrollable),
          );
          if (!dark) {
            expect(find.text('Offline copies'), findsOneWidget);
            final transfersHeaderY = tester.getTopLeft(find.text('Transfers')).dy;
            final copiesHeadingY = tester.getTopLeft(find.text('Offline copies')).dy;
            expect(transfersHeaderY, lessThan(copiesHeadingY));
          }

          // Transfer actions strictly match Rust flags (tr-1 only Cancel; tr-2 Retry + Remove).
          expect(find.byKey(const ValueKey(('downloads-cancel', 'tr-1'))), findsOneWidget);
          expect(find.byKey(const ValueKey(('downloads-retry', 'tr-1'))), findsNothing);
          expect(find.byKey(const ValueKey(('downloads-remove', 'tr-1'))), findsNothing);

          final retryBtn = find.byKey(const ValueKey(('downloads-retry', 'tr-2')));
          final removeTransferBtn = find.byKey(const ValueKey(('downloads-remove', 'tr-2')));
          await tester.scrollUntilVisible(retryBtn, 160, scrollable: feedScrollable);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey(('downloads-cancel', 'tr-2'))), findsNothing);
          expect(retryBtn, findsOneWidget);
          expect(removeTransferBtn, findsOneWidget);

          // Scroll back to top and check touch target minimums >= 48dp.
          final toggleBtn = find.byKey(const ValueKey('downloads-transfers-toggle'));
          await tester.scrollUntilVisible(toggleBtn, -200, scrollable: feedScrollable);
          await tester.pumpAndSettle();
          expect(tester.getSize(toggleBtn).shortestSide, greaterThanOrEqualTo(48));
          expect(
            tester.getSize(find.byKey(const ValueKey(('downloads-cancel', 'tr-1')))).shortestSide,
            greaterThanOrEqualTo(48),
          );

          // Collapse transfers hides transfer rows while showing Offline copies directly below.
          await _tapVisible(tester, toggleBtn);
          expect(find.byKey(const ValueKey(('downloads-transfer-row', 'tr-1'))), findsNothing);
          expect(find.text(dark ? 'Copies hors ligne' : 'Offline copies'), findsOneWidget);
          expect(
            tester.getTopLeft(find.text(dark ? 'Transferts' : 'Transfers')).dy,
            lessThan(
              tester.getTopLeft(find.text(dark ? 'Copies hors ligne' : 'Offline copies')).dy,
            ),
          );
          expect(find.byKey(const ValueKey(('downloads-copy-row', 'cp-music'))), findsOneWidget);

          // Re-expand transfers restores transfer rows.
          await _tapVisible(tester, toggleBtn);
          expect(find.byKey(const ValueKey(('downloads-transfer-row', 'tr-1'))), findsOneWidget);

          // Scroll through all copies and verify universe labels, playability, and stamped origin.
          final musicPlay = find.byKey(const ValueKey(('downloads-copy-play', 'cp-music')));
          await tester.scrollUntilVisible(musicPlay, 220, scrollable: feedScrollable);
          await tester.pumpAndSettle();
          expect(find.text(dark ? 'Musique' : 'Music'), findsAtLeastNWidgets(1));

          // Active playing Music copy shows playing-bars equalizer without errors.
          setHostState(() => playing = true);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 66));
          expect(find.byKey(const ValueKey('playing-bars')), findsOneWidget);
          setHostState(() => playing = false);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('playing-bars')), findsNothing);

          await _tapVisible(tester, musicPlay);
          expect(sentCommands, hasLength(1));
          expect(sentCommands.last.$1, PlaybackAction.start);
          expect(sentCommands.last.$2.id, 'm-music');
          expect(sentCommands.last.$2.downloadId, 'cp-music');
          expect(sentCommands.last.$2.localOrigin, isNull);
          expect(sentCommands.last.$2.parentId, isNull);
          expect(sentCommands.last.$2.playlistId, isNull);
          expect(sentCommands.last.$2.listening, isNull);

          final favBtn = find.byKey(const ValueKey(('downloads-favorite', 'cp-music')));
          expect(tester.getSize(favBtn).shortestSide, greaterThanOrEqualTo(48));
          await _tapVisible(tester, favBtn);
          expect(sentCommands, hasLength(2));
          expect(sentCommands.last.$1, PlaybackAction.favorite);
          expect(sentCommands.last.$2.downloadId, 'cp-music');

          // Video copy: shown with localized universe label, NO play or favorite.
          final videoRow = find.byKey(const ValueKey(('downloads-copy-row', 'cp-video')));
          await tester.scrollUntilVisible(videoRow, 220, scrollable: feedScrollable);
          await tester.pumpAndSettle();
          expect(find.text(dark ? 'Vidéo' : 'Video'), findsAtLeastNWidgets(1));
          expect(find.byKey(const ValueKey(('downloads-copy-play', 'cp-video'))), findsNothing);
          expect(find.byKey(const ValueKey(('downloads-favorite', 'cp-video'))), findsNothing);
          await _tapVisible(tester, find.text('Alpine Film'));
          expect(sentCommands, hasLength(2));

          // Books copy: shown with localized universe label, NO play or favorite.
          final bookRow = find.byKey(const ValueKey(('downloads-copy-row', 'cp-book')));
          await tester.scrollUntilVisible(bookRow, 220, scrollable: feedScrollable);
          await tester.pumpAndSettle();
          expect(find.text(dark ? 'Livres' : 'Books'), findsOneWidget);
          expect(find.byKey(const ValueKey(('downloads-copy-play', 'cp-book'))), findsNothing);
          expect(find.byKey(const ValueKey(('downloads-favorite', 'cp-book'))), findsNothing);
          await _tapVisible(tester, find.text('Atlas of Tides'));
          expect(sentCommands, hasLength(2));

          // Completed missing Music file: NEVER playable, NO favorite, explicit unavailable hint.
          final missingRow = find.byKey(const ValueKey(('downloads-copy-row', 'cp-missing')));
          await tester.scrollUntilVisible(missingRow, 220, scrollable: feedScrollable);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey(('downloads-copy-play', 'cp-missing'))), findsNothing);
          expect(find.byKey(const ValueKey(('downloads-favorite', 'cp-missing'))), findsNothing);
          expect(
            find.text(
              dark
                  ? 'Fichier hors ligne introuvable ou non vérifié'
                  : 'Offline file missing or unverified',
            ),
            findsOneWidget,
          );
          await _tapVisible(tester, find.text('Missing Master Track'));
          expect(sentCommands, hasLength(2));
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('Removal confirmation, reclaimable bytes, pop ordering, and stale clearing', () {
    testWidgets(
      'confirms removal with actual reclaimable bytes and saved-item reassurance, pop dismisses first then exits, revision clears stale confirmation',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 840);
        addTearDown(tester.view.reset);

        final messenger = tester.binding.defaultBinaryMessenger;
        final codec = PlaybackApi.pigeonChannelCodec;
        final manageCalls = <(int, String, String, OfflineAction)>[];

        var transfers = <OfflineEntry>[
          _entry(
            id: 'tr-failed',
            version: 'tf-v1',
            title: 'Interrupted Podcast',
            universe: OfflineUniverse.music,
            status: OfflineStatus.cancelled,
            downloadedBytes: 512 * 1024,
            totalBytes: 2 * 1024 * 1024,
            reclaimableBytes: 512 * 1024,
            playable: false,
            canRetry: true,
            canRemove: true,
          ),
        ];
        var copies = <OfflineEntry>[
          _entry(
            id: 'cp-1',
            version: 'cp-v1',
            title: 'Solstice Suite',
            universe: OfflineUniverse.music,
            status: OfflineStatus.completed,
            reclaimableBytes: 12 * 1024 * 1024,
            playable: true,
            canRemove: true,
          ),
        ];

        messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final isTransfers = args[1] as bool;
          final offset = args[2] as int;
          final limit = args[3] as int;
          final source = isTransfers ? transfers : copies;
          return codec.encodeMessage([
            OfflinePage(items: source.skip(offset).take(limit).toList()),
          ]);
        });
        messenger.setMockMessageHandler(_manageDownloadChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final call = (
            args[0] as int,
            args[1] as String,
            args[2] as String,
            args[3] as OfflineAction,
          );
          manageCalls.add(call);
          if (call.$4 == OfflineAction.remove) {
            copies = copies.where((e) => e.id != call.$2).toList();
            transfers = transfers.where((e) => e.id != call.$2).toList();
          }
          return codec.encodeMessage([null]);
        });
        addTearDown(() {
          messenger.setMockMessageHandler(_offlinePageChannel, null);
          messenger.setMockMessageHandler(_manageDownloadChannel, null);
        });

        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        library.attach(1);

        var exits = 0;
        final flowKey = GlobalKey<DownloadsFlowState>();
        await tester.pumpWidget(
          _buildHost(
            flowKey: flowKey,
            library: library,
            command: (_, _, _) async => true,
            open: true,
            isTabActive: () => true,
            onExit: () => exits++,
            dark: false,
            textScale: 1.0,
          ),
        );
        await tester.pumpAndSettle();

        // Open confirmation on verified copy -> shows exact 12 MB and saved-item reassurance.
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'cp-1'))));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);
        expect(find.textContaining('12 MB'), findsAtLeastNWidgets(1));
        expect(find.textContaining('stays saved in your library'), findsOneWidget);
        expect(manageCalls, isEmpty);

        // First pop() dismisses confirmation without exiting.
        expect(flowKey.currentState!.pop(), isTrue);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);
        expect(exits, 0);

        // Second pop() exits via onExit.
        expect(flowKey.currentState!.pop(), isTrue);
        expect(exits, 1);

        // Shared top-bar Back follows the exact same order: dismisses confirmation first, then exits.
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'cp-1'))));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey('test-top-back')));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);
        expect(exits, 1);
        await _tapVisible(tester, find.byKey(const ValueKey('test-top-back')));
        expect(exits, 2);

        // Open confirmation on transfer -> collapsing transfers clears hidden confirmation.
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'tr-failed'))));
        expect(find.textContaining('512 KB'), findsAtLeastNWidgets(1));
        expect(find.textContaining('stays saved in your library'), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-transfers-toggle')));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-transfers-toggle')));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);

        // Open confirmation on copy, then bump Library revision -> stale confirmation clears immediately!
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'cp-1'))));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);
        copies = [
          _entry(
            id: 'cp-1',
            version: 'cp-v2',
            title: 'Solstice Suite',
            reclaimableBytes: 14 * 1024 * 1024,
            playable: true,
            canRemove: true,
          ),
        ];
        library.attach(2);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);
        expect(manageCalls, isEmpty);

        // Re-open confirmation at v2 -> shows updated 14 MB -> confirm sends v2 and removes copy.
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'cp-1'))));
        expect(find.textContaining('14 MB'), findsAtLeastNWidgets(1));
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-remove-confirm')));
        expect(manageCalls, [(2, 'cp-1', 'cp-v2', OfflineAction.remove)]);
        expect(find.byKey(const ValueKey(('downloads-copy-row', 'cp-1'))), findsNothing);
        expect(find.textContaining('14 MB'), findsOneWidget);
        expect(find.textContaining('stays in your library'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Cancel/retry guards against restarts, double triggers, and stale outcomes', () {
    testWidgets(
      'guards in-flight cancel/retry against duplicate triggers, redundant restarts on revision bump, and stale failure notices',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 840);
        addTearDown(tester.view.reset);

        final messenger = tester.binding.defaultBinaryMessenger;
        final codec = PlaybackApi.pigeonChannelCodec;
        final pageRequests = <(int, bool, int)>[];
        final manageCalls = <(int, String, String, OfflineAction)>[];
        Completer<PlaybackProblem?>? manageGate;

        var transfers = <OfflineEntry>[
          _entry(
            id: 'tr-active',
            version: 'v1',
            title: 'Night Ferry',
            status: OfflineStatus.downloading,
            downloadedBytes: 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 1024 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
          _entry(
            id: 'tr-retry',
            version: 'rv1',
            title: 'Glass Harbor',
            status: OfflineStatus.failed,
            downloadedBytes: 0,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 0,
            playable: false,
            canCancel: false,
            canRetry: true,
            canRemove: true,
          ),
        ];

        messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final rev = args[0] as int;
          final isTransfers = args[1] as bool;
          final offset = args[2] as int;
          final limit = args[3] as int;
          pageRequests.add((rev, isTransfers, offset));
          final source = isTransfers ? transfers : const <OfflineEntry>[];
          return codec.encodeMessage([
            OfflinePage(items: source.skip(offset).take(limit).toList()),
          ]);
        });
        messenger.setMockMessageHandler(_manageDownloadChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          manageCalls.add((
            args[0] as int,
            args[1] as String,
            args[2] as String,
            args[3] as OfflineAction,
          ));
          final problem = await manageGate!.future;
          return codec.encodeMessage([problem]);
        });
        addTearDown(() {
          messenger.setMockMessageHandler(_offlinePageChannel, null);
          messenger.setMockMessageHandler(_manageDownloadChannel, null);
        });

        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        library.attach(1);

        var open = true;
        var active = true;
        late StateSetter setHostState;
        final flowKey = GlobalKey<DownloadsFlowState>();
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (_, setState) {
              setHostState = setState;
              return _buildHost(
                flowKey: flowKey,
                library: library,
                command: (_, _, _) async => true,
                open: open,
                isTabActive: () => active,
                onExit: () {},
                dark: false,
                textScale: 1.0,
              );
            },
          ),
        );
        await tester.pumpAndSettle();
        pageRequests.clear();

        // Start Cancel, tap Cancel again and tap Refresh while in flight -> blocked (no duplicate/restart).
        manageGate = Completer<PlaybackProblem?>();
        await tester.tap(find.byKey(const ValueKey(('downloads-cancel', 'tr-active'))));
        await tester.pump();
        expect(find.text('Cancelling…'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey(('downloads-cancel', 'tr-active'))),
          warnIfMissed: false,
        );
        await tester.tap(find.byKey(const ValueKey('downloads-top-refresh')), warnIfMissed: false);
        await tester.pump();
        expect(manageCalls, hasLength(1));
        expect(pageRequests, isEmpty);

        // Revision 2 arrives while Cancel is still awaiting reply -> refreshes once for rev 2.
        transfers = [
          _entry(
            id: 'tr-active',
            version: 'v2',
            title: 'Night Ferry',
            status: OfflineStatus.cancelled,
            downloadedBytes: 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 1024 * 1024,
            playable: false,
            canCancel: false,
            canRetry: true,
            canRemove: true,
          ),
          transfers[1],
        ];
        library.attach(2);
        await tester.pumpAndSettle();
        expect(pageRequests, [(2, true, 0), (2, false, 0)]);

        // Now Cancel returns success -> does NOT restart rev 2 reads!
        manageGate.complete(null);
        await tester.pumpAndSettle();
        expect(pageRequests, [(2, true, 0), (2, false, 0)]);
        expect(find.textContaining('Cancelled download'), findsOneWidget);

        // Stale failure outcome during Retry: rev 3 arrives before rev 2 Retry returns unavailable -> ignored!
        manageGate = Completer<PlaybackProblem?>();
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-retry', 'tr-retry'))));
        // Note: _tapVisible called pumpAndSettle, wait - no, use tap + pump while gate is open!
        // Since gate was not completed yet, pumpAndSettle settles immediately because there is no infinite ticker.
        expect(manageCalls.last, (2, 'tr-retry', 'rv1', OfflineAction.retry));
        library.attach(3);
        await tester.pumpAndSettle();
        manageGate.complete(PlaybackProblem.unavailable);
        await tester.pumpAndSettle();
        expect(find.textContaining('cannot be retried'), findsNothing);

        // Real failure on SAME revision IS surfaced, and dismissible.
        manageGate = Completer<PlaybackProblem?>();
        await tester.tap(find.byKey(const ValueKey(('downloads-retry', 'tr-retry'))));
        await tester.pump();
        manageGate.complete(PlaybackProblem.offline);
        await tester.pumpAndSettle();
        expect(find.textContaining('You are offline'), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-notice-dismiss')));
        expect(find.byKey(const ValueKey('downloads-notice')), findsNothing);

        // Late outcome after close & reopen is completely discarded.
        manageGate = Completer<PlaybackProblem?>();
        await tester.tap(find.byKey(const ValueKey(('downloads-retry', 'tr-retry'))));
        await tester.pump();
        setHostState(() => open = false);
        await tester.pumpAndSettle();
        setHostState(() => open = true);
        await tester.pumpAndSettle();
        manageGate.complete(PlaybackProblem.storage);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('downloads-notice')), findsNothing);
        expect(find.text('Retrying…'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'allows cancelling same transfer on fresh revision while retry is pending without enabling stale removals or letting late retry override cancel or wedge UI',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 840);
        addTearDown(tester.view.reset);

        final messenger = tester.binding.defaultBinaryMessenger;
        final codec = PlaybackApi.pigeonChannelCodec;
        final pageRequests = <(int, bool, int)>[];
        final manageCalls = <(int, String, String, OfflineAction)>[];
        final retryGates = <Completer<PlaybackProblem?>>[];
        final cancelGates = <Completer<PlaybackProblem?>>[];

        var transfers = <OfflineEntry>[
          _entry(
            id: 'tr-1',
            version: 'rv1',
            title: 'Glass Harbor',
            status: OfflineStatus.failed,
            downloadedBytes: 512 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 512 * 1024,
            playable: false,
            canCancel: false,
            canRetry: true,
            canRemove: true,
          ),
        ];
        final copies = <OfflineEntry>[
          _entry(
            id: 'cp-1',
            version: 'cv1',
            title: 'Harbour Lights',
            universe: OfflineUniverse.music,
            status: OfflineStatus.completed,
            reclaimableBytes: 8 * 1024 * 1024,
            playable: true,
            canRemove: true,
          ),
        ];

        messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final rev = args[0] as int;
          final isTransfers = args[1] as bool;
          final offset = args[2] as int;
          final limit = args[3] as int;
          pageRequests.add((rev, isTransfers, offset));
          final source = isTransfers ? transfers : copies;
          return codec.encodeMessage([
            OfflinePage(items: source.skip(offset).take(limit).toList()),
          ]);
        });
        messenger.setMockMessageHandler(_manageDownloadChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final action = args[3] as OfflineAction;
          manageCalls.add((args[0] as int, args[1] as String, args[2] as String, action));
          final gate = Completer<PlaybackProblem?>();
          if (action == OfflineAction.retry) {
            retryGates.add(gate);
          } else if (action == OfflineAction.cancel) {
            cancelGates.add(gate);
          } else {
            gate.complete(null);
          }
          final problem = await gate.future;
          return codec.encodeMessage([problem]);
        });
        addTearDown(() {
          messenger.setMockMessageHandler(_offlinePageChannel, null);
          messenger.setMockMessageHandler(_manageDownloadChannel, null);
        });

        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        library.attach(1);

        final flowKey = GlobalKey<DownloadsFlowState>();
        await tester.pumpWidget(
          _buildHost(
            flowKey: flowKey,
            library: library,
            command: (_, _, _) async => true,
            open: true,
            isTabActive: () => true,
            onExit: () {},
            dark: false,
            textScale: 1.0,
          ),
        );
        await tester.pumpAndSettle();
        pageRequests.clear();

        // Phase 1: Start Retry (held by retryGates[0]).
        await tester.tap(find.byKey(const ValueKey(('downloads-retry', 'tr-1'))));
        await tester.pump();
        expect(manageCalls, [(1, 'tr-1', 'rv1', OfflineAction.retry)]);
        expect(retryGates, hasLength(1));
        expect(find.text('Retrying…'), findsOneWidget);

        // Duplicate Retry and stale Removals (transfer & copy) remain blocked while Retry is pending.
        await tester.tap(
          find.byKey(const ValueKey(('downloads-retry', 'tr-1'))),
          warnIfMissed: false,
        );
        await tester.tap(
          find.byKey(const ValueKey(('downloads-remove', 'tr-1'))),
          warnIfMissed: false,
        );
        await tester.tap(
          find.byKey(const ValueKey(('downloads-remove', 'cp-1'))),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(manageCalls, hasLength(1));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);

        // Manual Refresh IS allowed while Retry is pending to fetch fresh availability.
        await tester.tap(find.byKey(const ValueKey('downloads-top-refresh')));
        await tester.pumpAndSettle();
        expect(pageRequests, [(1, true, 0), (1, false, 0)]);
        pageRequests.clear();

        // Fresh revision 2 makes the SAME transfer cancellable while Retry is still pending.
        transfers = [
          _entry(
            id: 'tr-1',
            version: 'rv2',
            title: 'Glass Harbor',
            status: OfflineStatus.downloading,
            downloadedBytes: 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 1024 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
        ];
        library.attach(2);
        await tester.pumpAndSettle();
        pageRequests.clear();

        // Real tap on Cancel BEFORE retry returns sends concurrent Cancel with fresh rev 2 & rv2.
        await tester.tap(find.byKey(const ValueKey(('downloads-cancel', 'tr-1'))));
        await tester.pump();
        expect(manageCalls, [
          (1, 'tr-1', 'rv1', OfflineAction.retry),
          (2, 'tr-1', 'rv2', OfflineAction.cancel),
        ]);
        expect(cancelGates, hasLength(1));
        expect(find.text('Cancelling…'), findsOneWidget);

        // Duplicate Cancel and manual Refresh are blocked while Cancel is in flight.
        await tester.tap(
          find.byKey(const ValueKey(('downloads-cancel', 'tr-1'))),
          warnIfMissed: false,
        );
        await tester.tap(find.byKey(const ValueKey('downloads-top-refresh')), warnIfMissed: false);
        await tester.pump();
        expect(manageCalls, hasLength(2));
        expect(pageRequests, isEmpty);

        // Cancel succeeds and rev 3 marks the transfer cancelled while old Retry is still pending.
        transfers = [
          _entry(
            id: 'tr-1',
            version: 'rv3',
            title: 'Glass Harbor',
            status: OfflineStatus.cancelled,
            downloadedBytes: 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 1024 * 1024,
            playable: false,
            canCancel: false,
            canRetry: true,
            canRemove: true,
          ),
        ];
        library.attach(3);
        await tester.pumpAndSettle();
        cancelGates.last.complete(null);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Glass Harbor”.'), findsOneWidget);
        expect(find.text('Retrying…'), findsNothing);

        // Late Retry failure MUST NOT overwrite Cancel notice or wedge the UI.
        retryGates.last.complete(PlaybackProblem.failed);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Glass Harbor”.'), findsOneWidget);
        expect(find.textContaining('Could not retry'), findsNothing);

        // UI is unwedged: opening and dismissing Remove confirmation works immediately.
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'tr-1'))));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-remove-cancel')));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);

        // Phase 2: Late Retry SUCCESS after Cancel succeeds must NOT overwrite Cancel notice.
        await tester.tap(find.byKey(const ValueKey(('downloads-retry', 'tr-1'))));
        await tester.pump();
        expect(manageCalls.last, (3, 'tr-1', 'rv3', OfflineAction.retry));

        transfers = [
          _entry(
            id: 'tr-1',
            version: 'rv4',
            title: 'Glass Harbor',
            status: OfflineStatus.downloading,
            downloadedBytes: 512 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 512 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
        ];
        library.attach(4);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey(('downloads-cancel', 'tr-1'))));
        await tester.pump();
        expect(manageCalls.last, (4, 'tr-1', 'rv4', OfflineAction.cancel));

        transfers = [
          _entry(
            id: 'tr-1',
            version: 'rv5',
            title: 'Glass Harbor',
            status: OfflineStatus.cancelled,
            downloadedBytes: 512 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 512 * 1024,
            playable: false,
            canCancel: false,
            canRetry: true,
            canRemove: true,
          ),
        ];
        library.attach(5);
        await tester.pumpAndSettle();
        cancelGates.last.complete(null);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Glass Harbor”.'), findsOneWidget);

        retryGates.last.complete(null);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Glass Harbor”.'), findsOneWidget);
        expect(find.textContaining('Retried download'), findsNothing);

        // Phase 3: Retry finishing BEFORE concurrent Cancel returns does not clear Cancel busy state.
        await tester.tap(find.byKey(const ValueKey(('downloads-retry', 'tr-1'))));
        await tester.pump();
        expect(manageCalls.last, (5, 'tr-1', 'rv5', OfflineAction.retry));

        transfers = [
          _entry(
            id: 'tr-1',
            version: 'rv6',
            title: 'Glass Harbor',
            status: OfflineStatus.downloading,
            downloadedBytes: 512 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 512 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
        ];
        library.attach(6);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey(('downloads-cancel', 'tr-1'))));
        await tester.pump();
        expect(find.text('Cancelling…'), findsOneWidget);
        final callsBeforeRetryReturn = manageCalls.length;

        retryGates.last.complete(null);
        await tester.pumpAndSettle();
        expect(find.text('Cancelling…'), findsOneWidget);
        expect(find.textContaining('Retried download'), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey(('downloads-cancel', 'tr-1'))),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(manageCalls, hasLength(callsBeforeRetryReturn));

        cancelGates.last.complete(null);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Glass Harbor”.'), findsOneWidget);
        expect(find.text('Cancelling…'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'allows cancelling an unrelated transfer and manual refresh for fresh availability while retry is pending',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 840);
        addTearDown(tester.view.reset);

        final messenger = tester.binding.defaultBinaryMessenger;
        final codec = PlaybackApi.pigeonChannelCodec;
        final manageCalls = <(int, String, String, OfflineAction)>[];
        final retryGates = <Completer<PlaybackProblem?>>[];
        final cancelGates = <Completer<PlaybackProblem?>>[];

        var transfers = <OfflineEntry>[
          _entry(
            id: 'tr-retry',
            version: 'rv1',
            title: 'Glass Harbor',
            status: OfflineStatus.failed,
            downloadedBytes: 0,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 0,
            playable: false,
            canCancel: false,
            canRetry: true,
            canRemove: true,
          ),
          _entry(
            id: 'tr-other',
            version: 'ov1',
            title: 'Night Ferry',
            status: OfflineStatus.downloading,
            downloadedBytes: 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 1024 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
        ];

        messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final isTransfers = args[1] as bool;
          final offset = args[2] as int;
          final limit = args[3] as int;
          final source = isTransfers ? transfers : const <OfflineEntry>[];
          return codec.encodeMessage([
            OfflinePage(items: source.skip(offset).take(limit).toList()),
          ]);
        });
        messenger.setMockMessageHandler(_manageDownloadChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final action = args[3] as OfflineAction;
          manageCalls.add((args[0] as int, args[1] as String, args[2] as String, action));
          final gate = Completer<PlaybackProblem?>();
          if (action == OfflineAction.retry) {
            retryGates.add(gate);
          } else {
            cancelGates.add(gate);
          }
          final problem = await gate.future;
          return codec.encodeMessage([problem]);
        });
        addTearDown(() {
          messenger.setMockMessageHandler(_offlinePageChannel, null);
          messenger.setMockMessageHandler(_manageDownloadChannel, null);
        });

        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        library.attach(1);

        final flowKey = GlobalKey<DownloadsFlowState>();
        await tester.pumpWidget(
          _buildHost(
            flowKey: flowKey,
            library: library,
            command: (_, _, _) async => true,
            open: true,
            isTabActive: () => true,
            onExit: () {},
            dark: false,
            textScale: 1.0,
          ),
        );
        await tester.pumpAndSettle();

        // Start Retry on tr-retry (held pending).
        await tester.tap(find.byKey(const ValueKey(('downloads-retry', 'tr-retry'))));
        await tester.pump();
        expect(manageCalls, [(1, 'tr-retry', 'rv1', OfflineAction.retry)]);
        expect(find.text('Retrying…'), findsOneWidget);

        // Real tap on unrelated cancellable transfer tr-other BEFORE retry returns.
        await tester.tap(find.byKey(const ValueKey(('downloads-cancel', 'tr-other'))));
        await tester.pump();
        expect(manageCalls, [
          (1, 'tr-retry', 'rv1', OfflineAction.retry),
          (1, 'tr-other', 'ov1', OfflineAction.cancel),
        ]);
        expect(find.text('Cancelling…'), findsOneWidget);
        expect(find.text('Retrying…'), findsOneWidget);

        // Complete unrelated Cancel -> notice reflects tr-other cancellation.
        transfers = [
          transfers[0],
          _entry(
            id: 'tr-other',
            version: 'ov2',
            title: 'Night Ferry',
            status: OfflineStatus.cancelled,
            downloadedBytes: 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 1024 * 1024,
            playable: false,
            canCancel: false,
            canRetry: true,
            canRemove: true,
          ),
        ];
        cancelGates.last.complete(null);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Night Ferry”.'), findsOneWidget);

        // Manual refresh while Retry is still pending pulls fresh cancellable state for tr-retry.
        transfers = [
          _entry(
            id: 'tr-retry',
            version: 'rv2',
            title: 'Glass Harbor',
            status: OfflineStatus.downloading,
            downloadedBytes: 512 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 512 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
          transfers[1],
        ];
        await tester.tap(find.byKey(const ValueKey('downloads-top-refresh')));
        await tester.pumpAndSettle();

        // Cancel tr-retry using the fresh rv2 fetched by manual refresh.
        await tester.tap(find.byKey(const ValueKey(('downloads-cancel', 'tr-retry'))));
        await tester.pump();
        expect(manageCalls.last, (1, 'tr-retry', 'rv2', OfflineAction.cancel));
        cancelGates.last.complete(null);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Glass Harbor”.'), findsOneWidget);

        // Late Retry completion does not overwrite Cancel notice and leaves UI unwedged.
        retryGates.last.complete(null);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Glass Harbor”.'), findsOneWidget);
        expect(find.textContaining('Retried download'), findsNothing);
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'tr-other'))));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'guards against stale version, revision, and visit sends while refresh is in flight during pending retry',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 840);
        addTearDown(tester.view.reset);

        final messenger = tester.binding.defaultBinaryMessenger;
        final codec = PlaybackApi.pigeonChannelCodec;
        final manageCalls = <(int, String, String, OfflineAction)>[];
        Completer<PlaybackProblem?>? retryGate;
        Completer<void>? transfersPageGate;

        var transfers = <OfflineEntry>[
          _entry(
            id: 'tr-retry',
            version: 'rv1',
            title: 'Glass Harbor',
            status: OfflineStatus.failed,
            downloadedBytes: 0,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 0,
            playable: false,
            canCancel: false,
            canRetry: true,
            canRemove: true,
          ),
          _entry(
            id: 'tr-other',
            version: 'ov1',
            title: 'Night Ferry',
            status: OfflineStatus.downloading,
            downloadedBytes: 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 1024 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
        ];

        messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final isTransfers = args[1] as bool;
          final offset = args[2] as int;
          final limit = args[3] as int;
          final gate = isTransfers ? transfersPageGate : null;
          if (gate != null && !gate.isCompleted) {
            await gate.future;
          }
          final source = isTransfers ? transfers : const <OfflineEntry>[];
          return codec.encodeMessage([
            OfflinePage(items: source.skip(offset).take(limit).toList()),
          ]);
        });
        messenger.setMockMessageHandler(_manageDownloadChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final action = args[3] as OfflineAction;
          manageCalls.add((args[0] as int, args[1] as String, args[2] as String, action));
          if (action == OfflineAction.retry) {
            final problem = await retryGate!.future;
            return codec.encodeMessage([problem]);
          }
          return codec.encodeMessage([null]);
        });
        addTearDown(() {
          messenger.setMockMessageHandler(_offlinePageChannel, null);
          messenger.setMockMessageHandler(_manageDownloadChannel, null);
        });

        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        library.attach(1);

        final flowKey = GlobalKey<DownloadsFlowState>();
        await tester.pumpWidget(
          _buildHost(
            flowKey: flowKey,
            library: library,
            command: (_, _, _) async => true,
            open: true,
            isTabActive: () => true,
            onExit: () {},
            dark: false,
            textScale: 1.0,
          ),
        );
        await tester.pumpAndSettle();

        // Start Retry on tr-retry (held pending).
        retryGate = Completer<PlaybackProblem?>();
        await tester.tap(find.byKey(const ValueKey(('downloads-retry', 'tr-retry'))));
        await tester.pump();
        expect(manageCalls, [(1, 'tr-retry', 'rv1', OfflineAction.retry)]);

        // Held press on tr-other Cancel across manual Refresh (new visit) is cancelled by PressGuard.
        final cancelOther = find.byKey(const ValueKey(('downloads-cancel', 'tr-other')));
        final heldCancel = await tester.startGesture(tester.getCenter(cancelOther));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('downloads-top-refresh')));
        await tester.pump();
        await heldCancel.up();
        await tester.pumpAndSettle();
        expect(manageCalls, hasLength(1));

        // Revision 2 arrives, but its transfers read is still in flight: stale rev 1 entries (ov1 / rv1)
        // MUST NOT be allowed to send under rev 2!
        transfersPageGate = Completer<void>();
        transfers = [
          _entry(
            id: 'tr-retry',
            version: 'rv2',
            title: 'Glass Harbor',
            status: OfflineStatus.downloading,
            downloadedBytes: 512 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 512 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
          _entry(
            id: 'tr-other',
            version: 'ov2',
            title: 'Night Ferry',
            status: OfflineStatus.downloading,
            downloadedBytes: 2 * 1024 * 1024,
            totalBytes: 4 * 1024 * 1024,
            reclaimableBytes: 2 * 1024 * 1024,
            playable: false,
            canCancel: true,
            canRetry: false,
            canRemove: false,
          ),
        ];
        library.attach(2);
        await tester.pump();

        // Attempting to tap Cancel on stale ov1 or Remove on stale rv1 before rev 2 loads does nothing.
        await tester.tap(cancelOther, warnIfMissed: false);
        await tester.tap(
          find.byKey(const ValueKey(('downloads-remove', 'tr-retry'))),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(manageCalls, [(1, 'tr-retry', 'rv1', OfflineAction.retry)]);
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);

        // Once rev 2 transfers finish loading, Cancel sends the fresh rev 2 & ov2.
        transfersPageGate.complete();
        transfersPageGate = null;
        await tester.pumpAndSettle();

        await tester.tap(cancelOther);
        await tester.pumpAndSettle();
        expect(manageCalls, [
          (1, 'tr-retry', 'rv1', OfflineAction.retry),
          (2, 'tr-other', 'ov2', OfflineAction.cancel),
        ]);
        expect(find.text('Cancelled download for “Night Ferry”.'), findsOneWidget);

        // Complete pending Retry with stale unavailable error -> ignored, cancel notice intact.
        retryGate.complete(PlaybackProblem.unavailable);
        await tester.pumpAndSettle();
        expect(find.text('Cancelled download for “Night Ferry”.'), findsOneWidget);
        expect(find.textContaining('cannot be retried'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Guarded paging, loading/failed/empty states, refresh, held-press & lifecycle races', () {
    testWidgets(
      'handles loading/empty/partial failure recovery, bounded 1..100 paging, and top-bar refresh',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 840);
        addTearDown(tester.view.reset);

        final messenger = tester.binding.defaultBinaryMessenger;
        final codec = PlaybackApi.pigeonChannelCodec;

        var transfers = <OfflineEntry>[];
        var copies = <OfflineEntry>[];
        var failTransfers = false;
        var failCopies = false;
        final recordedLimits = <int>[];
        var transferReads = 0;
        var copyReads = 0;

        messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final isTransfers = args[1] as bool;
          final offset = args[2] as int;
          final limit = args[3] as int;
          recordedLimits.add(limit);
          expect(limit, inInclusiveRange(1, 100));
          if (isTransfers) {
            transferReads++;
            if (failTransfers) {
              return codec.encodeMessage([
                OfflinePage(items: const [], problem: PlaybackProblem.storage),
              ]);
            }
          } else {
            copyReads++;
            if (failCopies) {
              return codec.encodeMessage([
                OfflinePage(items: const [], problem: PlaybackProblem.failed),
              ]);
            }
          }
          final source = isTransfers ? transfers : copies;
          return codec.encodeMessage([
            OfflinePage(items: source.skip(offset).take(limit).toList()),
          ]);
        });
        addTearDown(() => messenger.setMockMessageHandler(_offlinePageChannel, null));

        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        final flowKey = GlobalKey<DownloadsFlowState>();

        await tester.pumpWidget(
          _buildHost(
            flowKey: flowKey,
            library: library,
            command: (_, _, _) async => true,
            open: true,
            isTabActive: () => true,
            onExit: () {},
            dark: false,
            textScale: 1.0,
          ),
        );
        await tester.pumpAndSettle();

        // Disconnected / unattached shows loading distinct from empty.
        expect(find.text('Loading downloads…'), findsOneWidget);
        expect(find.text('No downloads yet.'), findsNothing);

        // Attach with empty results shows empty state distinct from loading/failed.
        library.attach(1);
        await tester.pumpAndSettle();
        expect(find.text('No downloads yet.'), findsOneWidget);

        // Partial failure: Transfers fails while Copies succeeds.
        failTransfers = true;
        copies = [_entry(id: 'c-ok', title: 'Verified Track', playable: true)];
        library.attach(2);
        await tester.pumpAndSettle();
        expect(find.text('Transfers unavailable'), findsOneWidget);
        expect(find.text('Verified Track'), findsOneWidget);

        // Retrying Transfers recovers cleanly.
        failTransfers = false;
        transfers = List.generate(
          43,
          (i) => _entry(
            id: 't-$i',
            title: 'Transfer $i',
            status: OfflineStatus.queued,
            playable: false,
            canCancel: true,
            canRemove: false,
          ),
        );
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-transfers-retry')));
        expect(find.text('Transfer 0'), findsOneWidget);
        expect(find.text('Transfer 42'), findsNothing);

        // Partial failure on Copies while Transfers stays visible.
        failCopies = true;
        library.attach(3);
        await tester.pumpAndSettle();
        expect(find.text('Transfer 0'), findsOneWidget);

        // Collapse transfers so Copies error row is visible cleanly, then verify Show more transfers too.
        final feedScrollable = find.descendant(
          of: find.byKey(const PageStorageKey(('shared', 'downloads'))),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('downloads-transfers-more')),
          450,
          scrollable: feedScrollable,
          maxScrolls: 60,
        );
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-transfers-more')));
        await tester.scrollUntilVisible(
          find.text('Transfer 42'),
          300,
          scrollable: feedScrollable,
          maxScrolls: 30,
        );
        expect(find.text('Transfer 42'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('downloads-copies-retry')),
          350,
          scrollable: feedScrollable,
          maxScrolls: 30,
        );
        expect(find.text('Offline copies unavailable'), findsOneWidget);

        // Populate 45 copies and retry Copies -> loads 40, then scroll loads remaining 5.
        failCopies = false;
        copies = List.generate(
          45,
          (i) => _entry(
            id: 'c-$i',
            title: 'Copy $i',
            universe: i % 3 == 0
                ? OfflineUniverse.music
                : i % 3 == 1
                ? OfflineUniverse.video
                : OfflineUniverse.books,
            playable: i % 3 == 0,
          ),
        );
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-copies-retry')));
        expect(find.text('Copy 0'), findsOneWidget);
        expect(find.text('Copy 44'), findsNothing);

        // Scroll to bottom of Copies and auto-page to Copy 44.
        await tester.scrollUntilVisible(
          find.text('Copy 44'),
          450,
          scrollable: feedScrollable,
          maxScrolls: 80,
        );
        expect(find.text('Copy 44'), findsOneWidget);

        // Top-bar Refresh reloads both Transfers and Copies cleanly with bounded limits.
        final beforeTransferReads = transferReads;
        final beforeCopyReads = copyReads;
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-top-refresh')));
        expect(transferReads, greaterThan(beforeTransferReads));
        expect(copyReads, greaterThan(beforeCopyReads));
        for (final limit in recordedLimits) {
          expect(limit, inInclusiveRange(1, 100));
        }
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'guards held press across revisions, blocks inactive pop/reads, stays idle when closed, and restores across disconnect/reattach',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 840);
        addTearDown(tester.view.reset);

        final messenger = tester.binding.defaultBinaryMessenger;
        final codec = PlaybackApi.pigeonChannelCodec;
        final commands = <PlaybackAction>[];
        final manageCalls = <OfflineAction>[];
        final readRevisions = <int>[];
        Completer<void>? staleReadGate;
        Completer<bool>? commandGate;

        messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          final rev = args[0] as int;
          final isTransfers = args[1] as bool;
          readRevisions.add(rev);
          final gate = staleReadGate;
          if (gate != null && !gate.isCompleted) {
            await gate.future;
          }
          if (isTransfers) {
            return codec.encodeMessage([
              OfflinePage(
                items: [
                  _entry(
                    id: 'tr-guard',
                    version: 'tv$rev',
                    title: 'Guarded Transfer',
                    status: OfflineStatus.downloading,
                    downloadedBytes: 512 * 1024,
                    totalBytes: 2 * 1024 * 1024,
                    reclaimableBytes: 512 * 1024,
                    playable: false,
                    canCancel: true,
                    canRemove: false,
                  ),
                ],
              ),
            ]);
          }
          return codec.encodeMessage([
            OfflinePage(
              items: [
                _entry(id: 'cp-guard', version: 'v$rev', title: 'Guarded Track', playable: true),
              ],
            ),
          ]);
        });
        messenger.setMockMessageHandler(_manageDownloadChannel, (data) async {
          final args = codec.decodeMessage(data) as List;
          manageCalls.add(args[3] as OfflineAction);
          return codec.encodeMessage([null]);
        });
        addTearDown(() {
          messenger.setMockMessageHandler(_offlinePageChannel, null);
          messenger.setMockMessageHandler(_manageDownloadChannel, null);
        });

        final library = MusicLibrary(PlaybackApi());
        addTearDown(library.dispose);
        library.attach(1);

        var open = false;
        var active = true;
        var exits = 0;
        late StateSetter setHostState;
        final flowKey = GlobalKey<DownloadsFlowState>();

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (_, setState) {
              setHostState = setState;
              return _buildHost(
                flowKey: flowKey,
                library: library,
                command: (_, action, _) async {
                  commands.add(action);
                  final gate = commandGate;
                  if (gate != null) {
                    return gate.future;
                  }
                  return true;
                },
                open: open,
                isTabActive: () => active,
                onExit: () => exits++,
                dark: false,
                textScale: 1.0,
              );
            },
          ),
        );
        await tester.pumpAndSettle();

        // Closed DownloadsFlow performs zero reads and pop() returns false.
        expect(readRevisions, isEmpty);
        expect(flowKey.currentState!.pop(), isFalse);
        expect(find.text('Library Hub'), findsOneWidget);

        // Open DownloadsFlow -> loads revision 1.
        setHostState(() => open = true);
        await tester.pumpAndSettle();
        expect(find.text('Guarded Track'), findsOneWidget);

        // Held press on playable Music copy across revision change -> cancelled by PressGuard!
        final playTarget = find.byKey(const ValueKey(('downloads-copy-play', 'cp-guard')));
        final held = await tester.startGesture(tester.getCenter(playTarget));
        await tester.pump();
        library.attach(2);
        await tester.pump();
        await held.up();
        await tester.pumpAndSettle();
        expect(commands, isEmpty);

        // Held press on Cancel transfer button across revision change -> cancelled by PressGuard!
        final cancelTarget = find.byKey(const ValueKey(('downloads-cancel', 'tr-guard')));
        final heldCancel = await tester.startGesture(tester.getCenter(cancelTarget));
        await tester.pump();
        library.attach(3);
        await tester.pump();
        await heldCancel.up();
        await tester.pumpAndSettle();
        expect(manageCalls, isEmpty);

        // Favorite failure on same revision shows notice; stale favorite failure after revision change is discarded.
        commandGate = Completer<bool>();
        await tester.tap(find.byKey(const ValueKey(('downloads-favorite', 'cp-guard'))));
        await tester.pump();
        commandGate.complete(false);
        commandGate = null;
        await tester.pumpAndSettle();
        expect(find.text('Could not update favorites'), findsOneWidget);
        await _tapVisible(tester, find.byKey(const ValueKey('downloads-notice-dismiss')));

        commandGate = Completer<bool>();
        await tester.tap(find.byKey(const ValueKey(('downloads-favorite', 'cp-guard'))));
        await tester.pump();
        library.attach(4);
        await tester.pumpAndSettle();
        commandGate.complete(false);
        commandGate = null;
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('downloads-notice')), findsNothing);

        // Deactivate tab while a read is in flight -> blocks pop(), ignores stale reply, resumes cleanly on return.
        staleReadGate = Completer<void>();
        library.attach(5);
        await tester.pump();
        setHostState(() => active = false);
        await tester.pump();
        expect(flowKey.currentState!.pop(), isFalse);
        expect(exits, 0);
        staleReadGate.complete();
        staleReadGate = null;
        await tester.pumpAndSettle();

        setHostState(() => active = true);
        await tester.pumpAndSettle();
        expect(find.text('Guarded Track'), findsOneWidget);

        // Disconnect clears content into loading; reattach restores content cleanly.
        library.value = null;
        await tester.pumpAndSettle();
        expect(find.text('Loading downloads…'), findsOneWidget);
        expect(find.text('Guarded Track'), findsNothing);

        library.attach(6);
        await tester.pumpAndSettle();
        expect(find.text('Guarded Track'), findsOneWidget);
        expect(readRevisions, contains(6));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('DownloadsStrings EN/FR coverage', () {
    testWidgets('provides complete localized labels and byte formatting', (tester) async {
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

      expect(en.downloadsTitle, 'Downloads');
      expect(fr.downloadsTitle, 'Téléchargements');
      expect(en.downloadsUniverse(OfflineUniverse.music), 'Music');
      expect(fr.downloadsUniverse(OfflineUniverse.music), 'Musique');
      expect(en.downloadsUniverse(OfflineUniverse.video), 'Video');
      expect(fr.downloadsUniverse(OfflineUniverse.video), 'Vidéo');
      expect(en.downloadsUniverse(OfflineUniverse.books), 'Books');
      expect(fr.downloadsUniverse(OfflineUniverse.books), 'Livres');

      expect(en.downloadsFormatBytes(0), '0 B');
      expect(fr.downloadsFormatBytes(0), '0 o');
      expect(en.downloadsFormatBytes(512), '512 B');
      expect(fr.downloadsFormatBytes(512), '512 o');
      expect(en.downloadsFormatBytes(1536), '1.5 KB');
      expect(fr.downloadsFormatBytes(1536), '1,5 Ko');
      expect(en.downloadsFormatBytes(12 * 1024 * 1024), '12 MB');
      expect(fr.downloadsFormatBytes(12 * 1024 * 1024), '12 Mo');
      expect(en.downloadsFormatBytes(2560 * 1024 * 1024), '2.5 GB');
      expect(fr.downloadsFormatBytes(2560 * 1024 * 1024), '2,5 Go');

      expect(
        en.downloadsRemoveConfirmBody('Harbour', 2 * 1024 * 1024, isCopy: true),
        allOf(contains('2 MB'), contains('stays saved in your library')),
      );
      expect(
        fr.downloadsRemoveConfirmBody('Harbour', 2 * 1024 * 1024, isCopy: true),
        allOf(contains('2 Mo'), contains('reste enregistré dans ta bibliothèque')),
      );
      expect(
        en.downloadsRemoveConfirmBody('Draft', 0, isCopy: false),
        allOf(contains('0 B'), contains('stays saved in your library')),
      );
      expect(
        fr.downloadsRemoveConfirmBody('Brouillon', 0, isCopy: false),
        allOf(contains('0 o'), contains('reste enregistré dans ta bibliothèque')),
      );

      for (final status in OfflineStatus.values) {
        expect(en.downloadsStatus(status), isNotEmpty);
        expect(fr.downloadsStatus(status), isNotEmpty);
      }
      for (final action in OfflineAction.values) {
        for (final problem in PlaybackProblem.values) {
          expect(en.downloadsActionFailed(action, problem), isNotEmpty);
          expect(fr.downloadsActionFailed(action, problem), isNotEmpty);
        }
      }
    });
  });
}
