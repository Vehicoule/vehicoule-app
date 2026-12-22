import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/downloads/downloads_flow.dart';
import 'package:vehicoule/downloads/downloads_page.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell/universe_selector.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

const _musicPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
const _offlinePageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.offlinePage';
const _manageDownloadChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.manageDownload';

OfflineEntry _copyEntry({
  required String id,
  required String title,
  required OfflineUniverse universe,
  String artist = 'Artist',
  int reclaimableBytes = 5 * 1024 * 1024,
  bool playable = true,
  bool liked = false,
}) => OfflineEntry(
  id: id,
  version: 'v1-$id',
  item: Track(id: 'media-$id', title: title, artist: artist, liked: liked),
  universe: universe,
  status: OfflineStatus.completed,
  downloadedBytes: reclaimableBytes,
  totalBytes: reclaimableBytes,
  reclaimableBytes: reclaimableBytes,
  playable: playable,
  canCancel: false,
  canRetry: false,
  canRemove: true,
);

OfflineEntry _transferEntry({
  required String id,
  required String title,
  required OfflineUniverse universe,
  OfflineStatus status = OfflineStatus.downloading,
  int downloadedBytes = 2 * 1024 * 1024,
  int totalBytes = 8 * 1024 * 1024,
}) => OfflineEntry(
  id: id,
  version: 'v1-$id',
  item: Track(id: 'media-$id', title: title, artist: 'Creator', liked: false),
  universe: universe,
  status: status,
  downloadedBytes: downloadedBytes,
  totalBytes: totalBytes,
  reclaimableBytes: downloadedBytes,
  playable: false,
  canCancel: status == OfflineStatus.downloading || status == OfflineStatus.queued,
  canRetry: status == OfflineStatus.failed,
  canRemove: status == OfflineStatus.failed || status == OfflineStatus.cancelled,
);

class _Harness {
  _Harness(this.tester);

  final WidgetTester tester;
  final events = StreamController<PlaybackEvent>.broadcast(sync: true);
  final commands = <PlaybackCommand>[];
  final offlineRequests = <(int revision, bool transfers, int offset, int limit)>[];
  final managedActions = <(int revision, String id, String version, OfflineAction action)>[];

  int likedTracks = 0;
  bool hasHistory = false;
  bool hasAlbums = false;
  bool hasArtists = false;
  List<Track> likedList = const [];
  List<OfflineEntry> transfers = const [];
  List<OfflineEntry> copies = const [];

  void installMocks() {
    final messenger = tester.binding.defaultBinaryMessenger;
    final codec = PlaybackApi.pigeonChannelCodec;

    messenger.setMockMessageHandler(_musicPageChannel, (data) async {
      final args = codec.decodeMessage(data) as List;
      final offset = args[1] as int;
      final limit = args[2] as int;
      final slice = likedList.skip(offset).take(limit).toList();
      return codec.encodeMessage([
        MusicPage(
          tracks: slice,
          overview: offset == 0
              ? MusicOverview(
                  savedTracks: likedTracks + (hasAlbums ? 2 : 0),
                  likedTracks: likedTracks,
                  hasHistory: hasHistory,
                  hasAlbums: hasAlbums,
                  hasArtists: hasArtists,
                )
              : null,
        ),
      ]);
    });

    messenger.setMockMessageHandler(_offlinePageChannel, (data) async {
      final args = codec.decodeMessage(data) as List;
      final revision = args[0] as int;
      final isTransfers = args[1] as bool;
      final offset = args[2] as int;
      final limit = args[3] as int;
      offlineRequests.add((revision, isTransfers, offset, limit));
      final source = isTransfers ? transfers : copies;
      return codec.encodeMessage([OfflinePage(items: source.skip(offset).take(limit).toList())]);
    });

    messenger.setMockMessageHandler(_manageDownloadChannel, (data) async {
      final args = codec.decodeMessage(data) as List;
      managedActions.add((
        args[0] as int,
        args[1] as String,
        args[2] as String,
        args[3] as OfflineAction,
      ));
      return codec.encodeMessage([null]);
    });

    addTearDown(() {
      messenger.setMockMessageHandler(_musicPageChannel, null);
      messenger.setMockMessageHandler(_offlinePageChannel, null);
      messenger.setMockMessageHandler(_manageDownloadChannel, null);
      events.close();
    });
  }

  Future<void> mount({
    required bool dark,
    bool french = false,
    double textScale = 1.0,
    Size viewport = const Size(412, 860),
    bool disableAnimations = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = viewport;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(french ? 'fr' : 'en'),
        supportedLocales: const [Locale('en'), Locale('fr')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: playerTheme(dark ? Brightness.dark : Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: child!,
        ),
        home: PlaybackShell(
          events: events.stream,
          send: (command) async {
            commands.add(command);
            return null;
          },
        ),
      ),
    );
  }

  void publish(
    int revision, {
    List<Track> choices = const [],
    Track? track,
    bool selected = false,
    bool playing = false,
  }) {
    events.add(
      Player(
        choices: choices,
        track: track ?? choices.firstOrNull,
        selected: selected,
        playing: playing,
        seekable: selected,
        libraryRevision: revision,
      ),
    );
  }
}

Finder _universeButton(IconData icon) => find.widgetWithIcon(TextButton, icon);

bool? _isUniverseSelected(WidgetTester tester, IconData icon) {
  final target = tester.widget<TextButton>(_universeButton(icon));
  final wrapper = find.byWidgetPredicate((widget) => widget is Semantics && widget.child == target);
  return tester.widget<Semantics>(wrapper).properties.selected;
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
  group('Music Library hub Downloads entry across empty, sparse, and populated hubs', () {
    final configs = [
      (
        label: 'Zinc EN 412dp 1.0x',
        dark: false,
        french: false,
        viewport: const Size(412, 860),
        textScale: 1.0,
        reduced: false,
      ),
      (
        label: 'Graphite FR 320dp 2.0x reduced',
        dark: true,
        french: true,
        viewport: const Size(320, 860),
        textScale: 2.0,
        reduced: true,
      ),
      (
        label: 'Zinc FR wide 840dp 1.0x',
        dark: false,
        french: true,
        viewport: const Size(840, 800),
        textScale: 1.0,
        reduced: false,
      ),
    ];

    for (final cfg in configs) {
      testWidgets('empty, sparse, and populated hub placement (${cfg.label})', (tester) async {
        final h = _Harness(tester)..installMocks();
        h.copies = [
          _copyEntry(id: 'dl-music', title: 'Offline Song', universe: OfflineUniverse.music),
          _copyEntry(
            id: 'dl-video',
            title: 'Offline Film',
            universe: OfflineUniverse.video,
            playable: false,
          ),
        ];

        await h.mount(
          dark: cfg.dark,
          french: cfg.french,
          viewport: cfg.viewport,
          textScale: cfg.textScale,
          disableAnimations: cfg.reduced,
        );
        h.publish(1);
        await tester.pumpAndSettle();

        // Navigate to Music Library (empty first-use hub).
        await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
        expect(tester.takeException(), isNull);

        final likedCardFinder = find.byKey(const ValueKey('library-open-liked'));
        final likedFinder = find.text(cfg.french ? 'Titres aimés' : 'Liked tracks');
        final historyFinder = find.text(cfg.french ? 'Historique' : 'History');
        final top50Finder = find.text(cfg.french ? 'Mon Top 50' : 'My Top 50');
        final downloadsFinder = find.byKey(const ValueKey('library-open-downloads'));
        expect(likedCardFinder, findsOneWidget);
        expect(likedFinder, findsOneWidget);
        expect(downloadsFinder, findsOneWidget);
        expect(find.text(cfg.french ? 'Téléchargements' : 'Downloads'), findsOneWidget);
        expect(historyFinder, findsOneWidget);
        expect(top50Finder, findsOneWidget);
        expect(tester.getSize(downloadsFinder).height, greaterThanOrEqualTo(48));

        final isPairedLayout = cfg.viewport.width >= 320 && cfg.textScale <= 1.35;
        if (isPairedLayout) {
          expect(
            tester.getTopRight(likedCardFinder).dx,
            lessThan(tester.getTopLeft(downloadsFinder).dx),
          );
        } else {
          expect(
            tester.getBottomLeft(likedCardFinder).dy,
            lessThan(tester.getTopLeft(downloadsFinder).dy),
          );
        }

        // Downloads appears above Collections in the empty hub.
        final collectionsHeading = find.text('Collections');
        expect(collectionsHeading, findsOneWidget);
        expect(
          tester.getTopLeft(downloadsFinder).dy,
          lessThan(tester.getTopLeft(collectionsHeading).dy),
        );

        // Downloads is ALWAYS the first of the 3 grouped rows (Downloads / History / My Top 50).
        final emptyTileRow = tester.widget<TileMediaRow>(
          find.ancestor(of: downloadsFinder, matching: find.byType(TileMediaRow)),
        );
        expect(emptyTileRow.first, isTrue);
        expect(emptyTileRow.last, isFalse);

        // Tapping opens shared DownloadsFlow from the empty hub.
        await _tapVisible(tester, downloadsFinder);
        expect(find.byType(DownloadsPage), findsOneWidget);
        expect(find.byType(UniverseSelector), findsNothing);
        expect(find.byKey(const ValueKey('downloads-top-refresh')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Back via shared top bar returns to Music Library hub.
        await _tapVisible(tester, find.byTooltip(cfg.french ? 'Retour' : 'Back'));
        expect(find.byType(DownloadsPage), findsNothing);
        expect(downloadsFinder, findsOneWidget);
        expect(_isUniverseSelected(tester, Icons.music_note_rounded), isTrue);

        // Sparse hub: liked tracks exist, no listening history yet.
        h.likedTracks = 2;
        h.likedList = [
          Track(id: 't1', title: 'One', artist: 'A', liked: true),
          Track(id: 't2', title: 'Two', artist: 'B', liked: true),
        ];
        h.hasHistory = false;
        h.publish(2);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(likedCardFinder, findsOneWidget);
        expect(likedFinder, findsOneWidget);
        expect(downloadsFinder, findsOneWidget);
        expect(
          tester.getTopLeft(downloadsFinder).dy,
          lessThan(tester.getTopLeft(collectionsHeading).dy),
        );
        final sparseTileRow = tester.widget<TileMediaRow>(
          find.ancestor(of: downloadsFinder, matching: find.byType(TileMediaRow)),
        );
        expect(sparseTileRow.first, isTrue);
        expect(sparseTileRow.last, isFalse);

        // Populated hub: Downloads is the FIRST grouped row before History and My Top 50.
        h.hasHistory = true;
        h.hasAlbums = true;
        h.hasArtists = true;
        h.publish(3);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(downloadsFinder, findsOneWidget);
        expect(historyFinder, findsOneWidget);
        expect(top50Finder, findsOneWidget);

        expect(
          tester.getTopLeft(downloadsFinder).dy,
          lessThan(tester.getTopLeft(historyFinder).dy),
        );
        expect(tester.getTopLeft(historyFinder).dy, lessThan(tester.getTopLeft(top50Finder).dy));

        final groupedDownloads = tester.widget<TileMediaRow>(
          find.ancestor(of: downloadsFinder, matching: find.byType(TileMediaRow)),
        );
        final groupedHistory = tester.widget<TileMediaRow>(
          find.ancestor(of: historyFinder, matching: find.byType(TileMediaRow)),
        );
        final groupedTop50 = tester.widget<TileMediaRow>(
          find.ancestor(of: top50Finder, matching: find.byType(TileMediaRow)),
        );
        expect(groupedDownloads.first, isTrue);
        expect(groupedDownloads.last, isFalse);
        expect(groupedHistory.first, isFalse);
        expect(groupedHistory.last, isFalse);
        expect(groupedTop50.first, isFalse);
        expect(groupedTop50.last, isTrue);
      });
    }
  });

  group('Video and Books Library minimal real Downloads entry preserving active universe', () {
    for (final french in [false, true]) {
      testWidgets(
        'Video and Books open shared Downloads and preserve active universe (fr=$french)',
        (tester) async {
          final h = _Harness(tester)..installMocks();
          h.transfers = [
            _transferEntry(id: 'tr-book', title: 'Field Guide', universe: OfflineUniverse.books),
          ];
          h.copies = [
            _copyEntry(id: 'dl-music', title: 'Harbour Song', universe: OfflineUniverse.music),
            _copyEntry(
              id: 'dl-video',
              title: 'Coastline Documentary',
              universe: OfflineUniverse.video,
              playable: false,
            ),
            _copyEntry(
              id: 'dl-book',
              title: 'Northern Atlas',
              universe: OfflineUniverse.books,
              playable: false,
            ),
          ];

          await h.mount(
            dark: french,
            french: french,
            viewport: Size(french ? 320 : 412, 860),
            textScale: french ? 1.8 : 1.0,
          );
          h.publish(1);
          await tester.pumpAndSettle();

          final noContentText = french ? 'Aucun contenu pour le moment' : 'No content yet';
          final emptySelectionBanner = french ? 'Aucune piste sélectionnée' : 'No track selected';
          final downloadsLabel = french ? 'Téléchargements' : 'Downloads';
          final downloadsSubtitle = french
              ? 'Copies hors ligne et transferts'
              : 'Offline copies and transfers';
          final backTooltip = french ? 'Retour' : 'Back';

          // Switch to Video universe -> Video Home still shows No content yet.
          await _tapVisible(tester, _universeButton(Icons.smart_display_rounded));
          expect(_isUniverseSelected(tester, Icons.smart_display_rounded), isTrue);
          expect(find.text(noContentText), findsOneWidget);

          // Video Library shows real Downloads entry instead of No content yet or empty track banner.
          await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
          expect(tester.takeException(), isNull);
          final videoEntry = find.byKey(const ValueKey('video-library-open-downloads'));
          expect(videoEntry, findsOneWidget);
          expect(find.text(downloadsLabel), findsOneWidget);
          expect(find.text(downloadsSubtitle), findsOneWidget);
          expect(find.text(noContentText), findsNothing);
          expect(find.text(emptySelectionBanner), findsNothing);
          expect(tester.getSize(videoEntry).height, greaterThanOrEqualTo(48));

          // Open shared Downloads from Video Library.
          await _tapVisible(tester, videoEntry);
          expect(find.byType(DownloadsPage), findsOneWidget);
          expect(find.byType(FloatingTopBar), findsOneWidget);
          expect(find.byType(UniverseSelector), findsNothing);
          expect(find.byTooltip(backTooltip), findsOneWidget);
          expect(find.byKey(const ValueKey('downloads-top-refresh')), findsOneWidget);
          // Shared Downloads shows all universes together without a redundant All filter.
          expect(find.text('Field Guide'), findsOneWidget);
          expect(find.text(french ? 'Tout' : 'All'), findsNothing);
          expect(tester.takeException(), isNull);

          // Top-bar Back returns to Video Library preserving Video universe.
          await _tapVisible(tester, find.byTooltip(backTooltip));
          expect(find.byType(DownloadsPage), findsNothing);
          expect(videoEntry, findsOneWidget);
          expect(_isUniverseSelected(tester, Icons.smart_display_rounded), isTrue);

          // System Back from Video Library returns to Video Home preserving Video universe.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(videoEntry, findsNothing);
          expect(find.text(noContentText), findsOneWidget);
          expect(_isUniverseSelected(tester, Icons.smart_display_rounded), isTrue);

          // Switch to Books universe and enter Books Library.
          await _tapVisible(tester, _universeButton(Icons.auto_stories_rounded));
          expect(_isUniverseSelected(tester, Icons.auto_stories_rounded), isTrue);
          await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
          expect(tester.takeException(), isNull);

          final booksEntry = find.byKey(const ValueKey('books-library-open-downloads'));
          expect(booksEntry, findsOneWidget);
          expect(find.text(downloadsLabel), findsOneWidget);
          expect(find.text(downloadsSubtitle), findsOneWidget);
          expect(find.text(noContentText), findsNothing);
          expect(tester.getSize(booksEntry).height, greaterThanOrEqualTo(48));

          // Open shared Downloads from Books Library, then exit via system Back.
          await _tapVisible(tester, booksEntry);
          expect(find.byType(DownloadsPage), findsOneWidget);
          expect(find.byType(UniverseSelector), findsNothing);

          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(DownloadsPage), findsNothing);
          expect(booksEntry, findsOneWidget);
          expect(_isUniverseSelected(tester, Icons.auto_stories_rounded), isTrue);

          // Second system Back returns to Books Home preserving Books universe.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(booksEntry, findsNothing);
          expect(find.text(noContentText), findsOneWidget);
          expect(_isUniverseSelected(tester, Icons.auto_stories_rounded), isTrue);
        },
      );
    }
  });

  group('Player Back precedence and inline removal confirmation Back dismissal', () {
    testWidgets(
      'Back closes full player first, then dismisses remove confirmation, then exits Downloads',
      (tester) async {
        final h = _Harness(tester)..installMocks();
        final activeTrack = Track(
          id: 'playing-1',
          title: 'Active Song',
          artist: 'Band',
          liked: false,
        );
        h.copies = [
          _copyEntry(
            id: 'dl-1',
            title: 'Saved Track',
            universe: OfflineUniverse.music,
            reclaimableBytes: 4 * 1024 * 1024,
          ),
        ];

        await h.mount(dark: false, french: false, viewport: const Size(412, 860));
        h.publish(1, choices: [activeTrack], track: activeTrack, selected: true, playing: false);
        await tester.pumpAndSettle();

        // Enter Video Library -> Downloads so we also verify universe preservation after player Back.
        await _tapVisible(tester, _universeButton(Icons.smart_display_rounded));
        await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
        await _tapVisible(tester, find.byKey(const ValueKey('video-library-open-downloads')));
        expect(find.byType(DownloadsPage), findsOneWidget);

        // Open inline removal confirmation panel.
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'dl-1'))));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);

        // Open full player on top of Downloads via the mini-player.
        await _tapVisible(tester, find.bySemanticsLabel('Open player'));
        expect(find.byTooltip('Collapse').hitTestable(), findsOneWidget);

        // 1st Back: closes full player FIRST without exiting Downloads or dismissing confirmation.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byTooltip('Collapse').hitTestable(), findsNothing);
        expect(find.byType(DownloadsPage), findsOneWidget);
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);

        // 2nd Back: dismisses inline removal confirmation FIRST while staying in Downloads.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);
        expect(find.byType(DownloadsPage), findsOneWidget);

        // Re-open confirmation and verify top-bar Back also dismisses confirmation first.
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-remove', 'dl-1'))));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsOneWidget);
        await _tapVisible(tester, find.byTooltip('Back'));
        expect(find.byKey(const ValueKey('downloads-remove-confirm-panel')), findsNothing);
        expect(find.byType(DownloadsPage), findsOneWidget);

        // Next Back: exits Downloads back to Video Library preserving Video universe.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(DownloadsPage), findsNothing);
        expect(find.byKey(const ValueKey('video-library-open-downloads')), findsOneWidget);
        expect(_isUniverseSelected(tester, Icons.smart_display_rounded), isTrue);
        expect(h.managedActions, isEmpty);
      },
    );
  });

  group('Tab switching, Library tab re-tap, per-universe place, and hub scroll preservation', () {
    testWidgets(
      'preserves hub scroll, restores Downloads across tabs, and exits on Library re-tap',
      (tester) async {
        final h = _Harness(tester)..installMocks();
        h.likedTracks = 3;
        h.hasHistory = true;
        h.hasAlbums = true;
        h.hasArtists = true;
        h.likedList = [
          Track(id: 't1', title: 'Track 1', artist: 'A', liked: true),
          Track(id: 't2', title: 'Track 2', artist: 'B', liked: true),
          Track(id: 't3', title: 'Track 3', artist: 'C', liked: true),
        ];
        h.copies = [
          _copyEntry(id: 'dl-1', title: 'Offline Track', universe: OfflineUniverse.music),
        ];

        // Compact height so the populated Music Library hub has real scroll extent.
        await h.mount(dark: false, french: false, viewport: const Size(360, 520));
        h.publish(1);
        await tester.pumpAndSettle();

        await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
        final downloadsTile = find.byKey(const ValueKey('library-open-downloads'));
        expect(downloadsTile, findsOneWidget);

        // Scroll Music Library hub slightly while keeping Downloads visible and tappable.
        final hubScrollable = tester.state<ScrollableState>(
          find.ancestor(of: downloadsTile, matching: find.byType(Scrollable)).first,
        );
        expect(hubScrollable.position.maxScrollExtent, greaterThan(16));
        hubScrollable.position.jumpTo(16);
        await tester.pumpAndSettle();
        final offsetBeforeEnter = hubScrollable.position.pixels;
        expect(offsetBeforeEnter, closeTo(16, 1.0));

        // Enter Downloads from scrolled Music Library hub.
        await tester.tap(downloadsTile);
        await tester.pumpAndSettle();
        expect(find.byType(DownloadsPage), findsOneWidget);

        // Switching to Home and back to Library keeps Downloads open.
        await _tapVisible(tester, find.byIcon(Icons.home_outlined));
        expect(find.byType(DownloadsPage), findsNothing);
        await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
        expect(find.byType(DownloadsPage), findsOneWidget);

        // Switching universe while on Home preserves Music's Downloads place independently of Video.
        await _tapVisible(tester, find.byIcon(Icons.home_outlined));
        await _tapVisible(tester, _universeButton(Icons.smart_display_rounded));
        await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
        expect(find.byType(DownloadsPage), findsNothing);
        expect(find.byKey(const ValueKey('video-library-open-downloads')), findsOneWidget);

        // Open Downloads in Video Library, then re-tap Library tab -> exits back to Video Library.
        await _tapVisible(tester, find.byKey(const ValueKey('video-library-open-downloads')));
        expect(find.byType(DownloadsPage), findsOneWidget);
        await _tapVisible(tester, find.byIcon(Icons.library_books_rounded));
        expect(find.byType(DownloadsPage), findsNothing);
        expect(find.byKey(const ValueKey('video-library-open-downloads')), findsOneWidget);
        expect(_isUniverseSelected(tester, Icons.smart_display_rounded), isTrue);

        // Switch back to Music -> Music Library still remembers Downloads was open.
        await _tapVisible(tester, _universeButton(Icons.music_note_rounded));
        expect(find.byType(DownloadsPage), findsOneWidget);

        // Re-tapping Library tab in Music exits Downloads and preserves Music Library hub scroll!
        await _tapVisible(tester, find.byIcon(Icons.library_books_rounded));
        expect(find.byType(DownloadsPage), findsNothing);
        expect(downloadsTile, findsOneWidget);
        final restoredHubScrollable = tester.state<ScrollableState>(
          find.ancestor(of: downloadsTile, matching: find.byType(Scrollable)).first,
        );
        expect(restoredHubScrollable.position.pixels, closeTo(offsetBeforeEnter, 1.0));
      },
    );
  });

  group('Inactive and held-pointer cancellation guards', () {
    testWidgets('cancels held pointers on Downloads entries and inside Downloads on transitions', (
      tester,
    ) async {
      final h = _Harness(tester)..installMocks();
      h.copies = [
        _copyEntry(id: 'dl-play', title: 'Playable Offline', universe: OfflineUniverse.music),
      ];

      await h.mount(dark: false, french: false, viewport: const Size(412, 860));
      h.publish(1);
      await tester.pumpAndSettle();

      // 1. Held pointer on Music Library Downloads row cancelled by tab switch.
      await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
      final musicEntry = find.byKey(const ValueKey('library-open-downloads'));
      final finger1 = await tester.startGesture(tester.getCenter(musicEntry));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(find.byIcon(Icons.home_outlined));
      await tester.pumpAndSettle();
      await finger1.up();
      await tester.pumpAndSettle();

      await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
      expect(find.byType(DownloadsPage), findsNothing);
      expect(musicEntry, findsOneWidget);

      // 2. Held pointer on Video Library Downloads row cancelled by universe switch.
      await _tapVisible(tester, _universeButton(Icons.smart_display_rounded));
      final videoEntry = find.byKey(const ValueKey('video-library-open-downloads'));
      expect(videoEntry, findsOneWidget);
      final finger2 = await tester.startGesture(tester.getCenter(videoEntry));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(_universeButton(Icons.auto_stories_rounded));
      await tester.pumpAndSettle();
      await finger2.up();
      await tester.pumpAndSettle();

      // Switch back to Video: Downloads must NOT have opened from the cancelled gesture.
      await _tapVisible(tester, _universeButton(Icons.smart_display_rounded));
      expect(find.byType(DownloadsPage), findsNothing);
      expect(videoEntry, findsOneWidget);

      // 3. Held pointer on playable copy inside Downloads cancelled by Library tab re-tap.
      await _tapVisible(tester, videoEntry);
      expect(find.byType(DownloadsPage), findsOneWidget);
      final copyRow = find.byKey(const ValueKey(('downloads-copy-play', 'dl-play')));
      expect(copyRow, findsOneWidget);

      final finger3 = await tester.startGesture(tester.getCenter(copyRow));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(find.byIcon(Icons.library_books_rounded));
      await tester.pumpAndSettle();
      await finger3.up();
      await tester.pumpAndSettle();

      expect(find.byType(DownloadsPage), findsNothing);
      expect(h.commands, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'mounts a single shared DownloadsFlow across universes and routes playable Music copy commands',
      (tester) async {
        final h = _Harness(tester)..installMocks();
        h.copies = [
          _copyEntry(id: 'dl-music', title: 'Offline Track', universe: OfflineUniverse.music),
          _copyEntry(
            id: 'dl-video',
            title: 'Offline Video',
            universe: OfflineUniverse.video,
            playable: false,
          ),
        ];

        await h.mount(dark: false, french: false, viewport: const Size(412, 860));
        h.publish(1);
        await tester.pumpAndSettle();

        // Enter Music Library -> Downloads.
        await _tapVisible(tester, find.byIcon(Icons.library_books_outlined));
        await _tapVisible(tester, find.byKey(const ValueKey('library-open-downloads')));
        expect(find.byType(DownloadsFlow), findsOneWidget);
        expect(find.byType(DownloadsPage), findsOneWidget);

        // Tap playable Music copy -> emits origin-stamped downloadId PlaybackCommand.
        await _tapVisible(tester, find.byKey(const ValueKey(('downloads-copy-play', 'dl-music'))));
        expect(h.commands, hasLength(1));
        expect(h.commands.single.action, PlaybackAction.start);
        expect(h.commands.single.mediaId, 'media-dl-music');
        expect(h.commands.single.downloadId, 'dl-music');
        expect(h.commands.single.localOrigin, isNull);
        expect(h.commands.single.parentId, isNull);
        expect(h.commands.single.playlistId, isNull);
        expect(h.commands.single.fromListening, isNull);
        expect(h.commands.single.fromLikedTracks, isNull);

        // Video copy never exposes a play button.
        expect(find.byKey(const ValueKey(('downloads-copy-play', 'dl-video'))), findsNothing);
      },
    );
  });
}
