import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/directory_focus.dart';
import 'package:vehicoule/music/favorites_filter_chip.dart';
import 'package:vehicoule/music/library_flow.dart';
import 'package:vehicoule/music/media_card.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/music/playlist_create_sheet.dart';
import 'package:vehicoule/music/playlist_detail.dart';
import 'package:vehicoule/music/playlist_directory.dart';
import 'package:vehicoule/music/playlist_directory_strings.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/sheet_layout.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/text.dart';
import 'package:vehicoule/ui/top_bar.dart';

MusicPlaylist _playlist(
  int index, {
  String? id,
  String? title,
  String version = 'v1',
  int count = 3,
  String? artworkAsset,
}) => MusicPlaylist(
  id: id ?? 'pl-$index',
  title: title ?? 'Playlist $index',
  version: version,
  count: count,
  artworkAsset: artworkAsset,
);

Track _track(String id, String title, {String artist = 'Noor', String? playlistId}) =>
    Track(id: id, title: title, artist: artist, liked: false, playlistId: playlistId);

Widget _harness({
  required Widget child,
  bool dark = false,
  double textScale = 1.0,
  bool reducedMotion = false,
  EdgeInsets padding = EdgeInsets.zero,
  bool persistentMiniPlayer = false,
}) => MaterialApp(
  locale: Locale(dark ? 'fr' : 'en'),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  theme: playerTheme(dark ? Brightness.dark : Brightness.light),
  builder: (context, content) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      textScaler: TextScaler.linear(textScale),
      disableAnimations: reducedMotion,
      padding: padding,
    ),
    child: content!,
  ),
  home: Builder(
    builder: (context) {
      final media = MediaQuery.of(context);
      return Scaffold(
        body: child,
        bottomNavigationBar: !persistentMiniPlayer
            ? null
            : SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      key: const ValueKey('test-mini-player'),
                      height: SheetMetrics.barHeight(media) + 9,
                      width: double.infinity,
                    ),
                    const SizedBox(
                      key: ValueKey('test-nav-bar'),
                      height: 56,
                      width: double.infinity,
                    ),
                  ],
                ),
              ),
      );
    },
  ),
);

/// Minimal host that renders [LibraryFlow] together with the real [FloatingTopBar]
/// so integration tests verify floating top-bar ownership, back delegation,
/// tab-activity rebuilds, and playlist detail lifecycle.
class _PlaylistFlowHost extends StatefulWidget {
  const _PlaylistFlowHost({
    super.key,
    required this.library,
    required this.onCommand,
    this.tracks = const [],
    this.active = true,
  });

  final MusicLibrary library;
  final Future<bool> Function(MusicReader, PlaybackAction, Track) onCommand;
  final List<Track> tracks;
  final bool active;

  @override
  State<_PlaylistFlowHost> createState() => _PlaylistFlowHostState();
}

class _PlaylistFlowHostState extends State<_PlaylistFlowHost> {
  final flowKey = GlobalKey<LibraryFlowState>();
  TopBarSpec? lastBar;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final chrome = shellChromeColors(Theme.of(context).colorScheme);
    return MusicLibraryScope(
      notifier: widget.library,
      command: widget.onCommand,
      child: LibraryFlow(
        key: flowKey,
        header: 72,
        isActive: () => widget.active,
        tracks: widget.tracks,
        actions: TrackActions(
          current: null,
          playing: false,
          playbackIdentity: const ('test', null, false),
          play: (_) => null,
          favorite: (_) => null,
        ),
        builder: (page, bar) {
          lastBar = bar;
          return Stack(
            fit: StackFit.expand,
            children: [
              page,
              if (bar != null)
                Positioned(
                  top: 8,
                  left: 14,
                  right: 14,
                  child: FloatingTopBar(
                    leading: TopBarCapsule(
                      color: chrome.capsuleSolid,
                      child: TopBarIconButton(
                        chrome: chrome,
                        tooltip: s.back,
                        icon: Icons.arrow_back_rounded,
                        onPressed: bar.onBack,
                      ),
                    ),
                    trailing: bar.trailingActions == null || bar.trailingActions!.isEmpty
                        ? null
                        : TopBarCapsule(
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
                          ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

void main() {
  group('Playlist directory layout & anchor math', () {
    test('resolvePlaylistGridColumns adapts across phone, large text, and tablet widths', () {
      expect(resolvePlaylistGridColumns(contentWidth: 0, textScale: 1.0), 1);
      expect(resolvePlaylistGridColumns(contentWidth: -50, textScale: 1.0), 1);

      final narrowRegular = resolvePlaylistGridColumns(contentWidth: 288, textScale: 1.0);
      final narrowLarge = resolvePlaylistGridColumns(contentWidth: 288, textScale: 1.8);
      final phoneRegular = resolvePlaylistGridColumns(contentWidth: 358, textScale: 1.0);
      final tabletRegular = resolvePlaylistGridColumns(contentWidth: 740, textScale: 1.0);

      expect(narrowLarge, lessThanOrEqualTo(narrowRegular));
      expect(narrowLarge, greaterThanOrEqualTo(1));
      expect(phoneRegular, greaterThanOrEqualTo(2));
      expect(tabletRegular, greaterThan(phoneRegular));
      expect(tabletRegular, lessThanOrEqualTo(6));
    });

    test('resolvePlaylistGridCoverSize constrains single-column covers to viewport budget', () {
      // Multi-column grids always use full tile width.
      expect(
        resolvePlaylistGridCoverSize(
          gridColumns: 2,
          tileWidth: 175,
          viewportHeight: 500,
          contentStartOffset: 210,
          captionHeight: 54,
        ),
        175,
      );
      // Unbounded or non-positive viewport falls back to tileWidth.
      expect(
        resolvePlaylistGridCoverSize(
          gridColumns: 1,
          tileWidth: 292,
          viewportHeight: double.infinity,
          contentStartOffset: 210,
          captionHeight: 54,
        ),
        292,
      );
      // Tall single-column viewport keeps natural tileWidth.
      expect(
        resolvePlaylistGridCoverSize(
          gridColumns: 1,
          tileWidth: 292,
          viewportHeight: 720,
          contentStartOffset: 210,
          captionHeight: 54,
        ),
        292,
      );
      // Narrow large-text viewport (320x640 @1.65x above mini-player) shrinks cover cleanly.
      final narrowCover = resolvePlaylistGridCoverSize(
        gridColumns: 1,
        tileWidth: 292,
        viewportHeight: 505,
        contentStartOffset: 210,
        captionHeight: 54,
      );
      expect(narrowCover, lessThan(292));
      expect(narrowCover, greaterThanOrEqualTo(96));
      expect(210 + narrowCover + 8 + 54, lessThanOrEqualTo(505 - 12));

      // Extreme short viewport clamps to minCoverSize floor (never collapses below floor).
      expect(
        resolvePlaylistGridCoverSize(
          gridColumns: 1,
          tileWidth: 292,
          viewportHeight: 280,
          contentStartOffset: 210,
          captionHeight: 54,
        ),
        96,
      );
    });

    test(
      'computePlaylistViewAnchorOffset preserves top-anchored playlist across grid/list switches',
      () {
        const contentStart = 120.0;
        const focalY = 96.0;
        const gridCols = 2;
        const gridStride = 220.0;
        const listStride = 76.0;

        // Grid row 5 (items 10 & 11) anchored at focalY.
        const gridOffset = contentStart + 5 * gridStride - focalY;
        final listOffset = computePlaylistViewAnchorOffset(
          itemCount: 30,
          scrollOffset: gridOffset,
          contentStartOffset: contentStart,
          focalViewportY: focalY,
          fromView: PlaylistDirectoryView.grid,
          toView: PlaylistDirectoryView.list,
          gridColumns: gridCols,
          gridRowStride: gridStride,
          listRowStride: listStride,
        );
        expect(listOffset, closeTo(contentStart + 10 * listStride - focalY, 0.01));

        // Switching back from item 10 in list view returns to row 5 in grid view.
        final roundTrip = computePlaylistViewAnchorOffset(
          itemCount: 30,
          scrollOffset: listOffset,
          contentStartOffset: contentStart,
          focalViewportY: focalY,
          fromView: PlaylistDirectoryView.list,
          toView: PlaylistDirectoryView.grid,
          gridColumns: gridCols,
          gridRowStride: gridStride,
          listRowStride: listStride,
        );
        expect(roundTrip, closeTo(gridOffset, 0.01));

        // Zero offset, empty list, or same view stays unchanged.
        expect(
          computePlaylistViewAnchorOffset(
            itemCount: 0,
            scrollOffset: 240,
            contentStartOffset: contentStart,
            focalViewportY: focalY,
            fromView: PlaylistDirectoryView.grid,
            toView: PlaylistDirectoryView.list,
            gridColumns: gridCols,
            gridRowStride: gridStride,
            listRowStride: listStride,
          ),
          240.0,
        );
        expect(
          computePlaylistViewAnchorOffset(
            itemCount: 10,
            scrollOffset: 0,
            contentStartOffset: contentStart,
            focalViewportY: focalY,
            fromView: PlaylistDirectoryView.grid,
            toView: PlaylistDirectoryView.list,
            gridColumns: gridCols,
            gridRowStride: gridStride,
            listRowStride: listStride,
          ),
          0.0,
        );
      },
    );
  });

  group('PlaylistDirectoryPage rendering, fallback art, states, and view anchor', () {
    for (final dark in [false, true]) {
      testWidgets(
        'renders grid/list toggle, real vs fallback artwork, anchor preservation, no lower back or All filter ($dark)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(dark ? 320 : 780, 820);
          addTearDown(tester.view.reset);

          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          var view = PlaylistDirectoryView.grid;
          final opened = <String>[];
          final items = List.generate(
            24,
            (i) => _playlist(
              i,
              title: 'Playlist $i',
              count: i,
              artworkAsset: i == 0 ? 'assets/images/cover_missing_in_test.png' : null,
            ),
          );

          await tester.pumpWidget(
            _harness(
              dark: dark,
              textScale: dark ? 1.8 : 1.0,
              child: StatefulBuilder(
                builder: (context, setState) => PlaylistDirectoryPage(
                  scroll: scroll,
                  header: 72,
                  playlists: items,
                  view: view,
                  onViewChanged: (next) => setState(() => view = next),
                  onOpenPlaylist: (playlist) => opened.add(playlist.id),
                  onCreate: () {},
                  scope: ('test', view),
                  busy: false,
                  failed: false,
                  more: false,
                  onLoadMore: () {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byType(DirectoryFocusScope), findsOneWidget);
          // No lower back arrow inside directory and no redundant All / Favorites filter chip.
          expect(find.byIcon(Icons.arrow_back), findsNothing);
          expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
          expect(find.byType(FavoritesFilterChip), findsNothing);
          expect(find.text(dark ? 'Tous' : 'All'), findsNothing);
          expect(find.text('Playlists'), findsOneWidget);

          // Grid view renders MediaCard tiles with standard queue_music_rounded fallback for artless items.
          expect(find.byType(MediaCard), findsWidgets);
          expect(find.byIcon(Icons.queue_music_rounded), findsWidgets);
          expect(find.byType(TileMediaRow), findsNothing);

          // Real artwork item passes its artworkAsset through to MediaCard.
          final firstCard = tester.widget<MediaCard>(
            find.ancestor(
              of: find.byKey(const ValueKey(('playlist-card', 'pl-0'))),
              matching: find.byType(MediaCard),
            ),
          );
          expect(firstCard.item.artworkAsset, 'assets/images/cover_missing_in_test.png');

          // Slightly scroll while header controls stay visible, then toggle to list view.
          scroll.jumpTo(24);
          await tester.pumpAndSettle();
          expect(scroll.offset, closeTo(24, 1));

          await tester.tap(find.byKey(const ValueKey('playlist-view-list')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(view, PlaylistDirectoryView.list);
          expect(find.byType(TileMediaRow), findsWidgets);

          // Tapping a visible playlist row calls onOpenPlaylist.
          final visibleRow = find.byType(TileMediaRow).first;
          await tester.tap(visibleRow);
          await tester.pump();
          expect(opened, isNotEmpty);

          // Switch back to grid view without overflow.
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('playlist-view-grid')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(view, PlaylistDirectoryView.grid);
        },
      );

      testWidgets('empty, loading, and error states render localized copy and actions ($dark)', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(dark ? 320 : 780, 760);
        addTearDown(tester.view.reset);

        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        var created = 0;
        var retried = 0;

        Widget buildPage({required bool busy, required bool failed}) => _harness(
          dark: dark,
          textScale: dark ? 1.8 : 1.0,
          child: PlaylistDirectoryPage(
            scroll: scroll,
            header: 72,
            playlists: const [],
            view: PlaylistDirectoryView.grid,
            onViewChanged: (_) {},
            onOpenPlaylist: (_) {},
            onCreate: () => created++,
            scope: (busy, failed),
            busy: busy,
            failed: failed,
            more: false,
            onLoadMore: () => retried++,
          ),
        );

        // Loading state never flashes empty message and hides view switcher while empty.
        await tester.pumpWidget(buildPage(busy: true, failed: false));
        await tester.pump();
        expect(
          find.text(dark ? 'Chargement de la bibliothèque…' : 'Loading library…'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('playlist-empty-create')), findsNothing);
        expect(find.byKey(const ValueKey('playlist-view-grid')), findsNothing);
        expect(find.byKey(const ValueKey('playlist-view-list')), findsNothing);

        // Empty state hides view switcher while retaining create playlist CTA.
        await tester.pumpWidget(buildPage(busy: false, failed: false));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.text(dark ? 'Aucune playlist pour le moment.' : 'No playlists yet.'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('playlist-view-grid')), findsNothing);
        expect(find.byKey(const ValueKey('playlist-view-list')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('playlist-empty-create')));
        await tester.pump();
        expect(created, 1);

        // Error state with zero playlists hides view switcher and offers retry action.
        await tester.pumpWidget(buildPage(busy: false, failed: true));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final message = dark ? 'Playlists indisponibles' : 'Playlists unavailable';
        expect(
          tester.getSemantics(find.text(message)),
          isSemantics(label: message, isLiveRegion: true),
        );
        final retry = tester.getSize(find.byKey(const ValueKey('playlist-directory-retry')));
        expect(retry.shortestSide, greaterThanOrEqualTo(48));
        expect(find.byKey(const ValueKey('playlist-view-grid')), findsNothing);
        expect(find.byKey(const ValueKey('playlist-view-list')), findsNothing);
        await tester.tap(find.text(dark ? 'Réessayer' : 'Try again'));
        await tester.pump();
        expect(retried, 1);
      });

      testWidgets(
        '320x640 @1.65x single-column grid keeps first title and count above persistent mini-player without scrolling and adapts across expanded breakpoint ($dark)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(320, 640);
          addTearDown(tester.view.reset);

          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          var view = PlaylistDirectoryView.grid;
          final opened = <String>[];
          final firstTitle = dark ? 'Trajet du matin' : 'Morning Mix';
          final firstCountLabel = dark ? '3 titres' : '3 tracks';
          final items = [
            _playlist(0, id: 'pl-first', title: firstTitle, count: 3),
            for (var i = 1; i < 16; i++)
              _playlist(i, title: dark ? 'Sélection $i' : 'Playlist $i', count: i + 1),
          ];

          Future<void> pumpLayout({EdgeInsets padding = EdgeInsets.zero}) async {
            final header = padding.top + AppSpace.topChromeOffset + AppSpace.topHeaderClearance;
            await tester.pumpWidget(
              _harness(
                dark: dark,
                textScale: 1.65,
                padding: padding,
                persistentMiniPlayer: true,
                child: StatefulBuilder(
                  builder: (context, setState) => PlaylistDirectoryPage(
                    scroll: scroll,
                    header: header,
                    playlists: items,
                    view: view,
                    onViewChanged: (next) => setState(() => view = next),
                    onOpenPlaylist: (playlist) => opened.add(playlist.id),
                    onCreate: () {},
                    scope: ('narrow-large', view),
                    busy: false,
                    failed: false,
                    more: false,
                    onLoadMore: () {},
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
          }

          // 1. Zero-inset 320x640 @1.65x (matching compact capture harness).
          await pumpLayout();
          expect(tester.takeException(), isNull);
          expect(scroll.offset, 0.0);
          expect(find.byKey(const ValueKey('playlist-view-grid')), findsOneWidget);
          expect(find.byKey(const ValueKey('playlist-view-list')), findsOneWidget);
          expect(find.byType(MediaCard), findsWidgets);
          expect(find.byType(TileMediaRow), findsNothing);

          final firstCardFinder = find.byKey(const ValueKey(('playlist-card', 'pl-first')));
          final firstTitleFinder = find.descendant(
            of: firstCardFinder,
            matching: find.text(firstTitle),
          );
          final firstCountFinder = find.descendant(
            of: firstCardFinder,
            matching: find.text(firstCountLabel),
          );

          final miniPlayerTop = tester
              .getTopLeft(find.byKey(const ValueKey('test-mini-player')))
              .dy;
          final firstCard = tester.widget<MediaCard>(
            find.ancestor(of: firstCardFinder, matching: find.byType(MediaCard)),
          );
          final narrowContentWidth = 320.0 - 2 * compactGutter(320.0);
          expect(firstCard.size, lessThan(narrowContentWidth));

          final titleRect = tester.getRect(firstTitleFinder);
          final countRect = tester.getRect(firstCountFinder);
          expect(
            titleRect.top,
            greaterThanOrEqualTo(AppSpace.topChromeOffset + AppSpace.topHeaderClearance),
          );
          expect(titleRect.bottom, lessThanOrEqualTo(miniPlayerTop));
          expect(countRect.top, greaterThanOrEqualTo(titleRect.bottom));
          expect(countRect.bottom, lessThanOrEqualTo(miniPlayerTop));

          // Tapping the first card works directly without scrolling.
          await tester.tap(firstCardFinder);
          await tester.pump();
          expect(opened, ['pl-first']);

          // 2. With realistic Android system insets (status bar + gesture bar), still visible above mini-player.
          await pumpLayout(padding: const EdgeInsets.only(top: 24, bottom: 16));
          expect(tester.takeException(), isNull);
          final insetMiniTop = tester.getTopLeft(find.byKey(const ValueKey('test-mini-player'))).dy;
          final insetTitleRect = tester.getRect(firstTitleFinder);
          final insetCountRect = tester.getRect(firstCountFinder);
          expect(insetTitleRect.bottom, lessThanOrEqualTo(insetMiniTop));
          expect(insetCountRect.bottom, lessThanOrEqualTo(insetMiniTop));

          // 3. Scroll while header controls stay visible and toggle grid <-> list.
          await pumpLayout();
          scroll.jumpTo(40);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('playlist-view-list')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(view, PlaylistDirectoryView.list);
          expect(find.byType(TileMediaRow), findsWidgets);
          expect(scroll.offset, greaterThanOrEqualTo(0));

          scroll.jumpTo(24);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('playlist-view-grid')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(view, PlaylistDirectoryView.grid);
          expect(find.byType(MediaCard), findsWidgets);

          // 4. Resize across breakpoint to expanded (840x900 @1.65x): multi-column fills slots.
          scroll.jumpTo(0);
          tester.view.physicalSize = const Size(840, 900);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(view, PlaylistDirectoryView.grid);
          final expandedContentWidth = 840.0 - 2 * compactGutter(840.0);
          final expandedCols = resolvePlaylistGridColumns(
            contentWidth: expandedContentWidth,
            textScale: 1.65,
          );
          expect(expandedCols, greaterThan(1));
          final expectedSlotWidth =
              (expandedContentWidth - (expandedCols - 1) * AppSpace.shelfCoverGap) / expandedCols;
          final expandedCard = tester.widget<MediaCard>(
            find.ancestor(of: firstCardFinder, matching: find.byType(MediaCard)),
          );
          expect(expandedCard.size, closeTo(expectedSlotWidth, 0.01));
          final expandedMiniTop = tester
              .getTopLeft(find.byKey(const ValueKey('test-mini-player')))
              .dy;
          expect(tester.getRect(firstTitleFinder).bottom, lessThanOrEqualTo(expandedMiniTop));
          expect(tester.getRect(firstCountFinder).bottom, lessThanOrEqualTo(expandedMiniTop));

          // 5. Resize back to narrow 320x640 @1.65x: re-constrains cover so caption stays visible.
          tester.view.physicalSize = const Size(320, 640);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final restoredMiniTop = tester
              .getTopLeft(find.byKey(const ValueKey('test-mini-player')))
              .dy;
          expect(tester.getRect(firstTitleFinder).bottom, lessThanOrEqualTo(restoredMiniTop));
          expect(tester.getRect(firstCountFinder).bottom, lessThanOrEqualTo(restoredMiniTop));
        },
      );

      testWidgets(
        'expanded empty directory hides grid/list switcher while retaining creation ($dark)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(840, 900);
          addTearDown(tester.view.reset);

          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          var created = 0;

          await tester.pumpWidget(
            _harness(
              dark: dark,
              textScale: 1.0,
              persistentMiniPlayer: true,
              child: PlaylistDirectoryPage(
                scroll: scroll,
                header: AppSpace.topChromeOffset + AppSpace.topHeaderClearance,
                playlists: const [],
                view: PlaylistDirectoryView.list,
                onViewChanged: (_) {},
                onOpenPlaylist: (_) {},
                onCreate: () => created++,
                scope: 'expanded-empty',
                busy: false,
                failed: false,
                more: false,
                onLoadMore: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('playlist-view-grid')), findsNothing);
          expect(find.byKey(const ValueKey('playlist-view-list')), findsNothing);
          expect(find.byKey(const ValueKey('playlist-empty-create')), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('playlist-empty-create')));
          await tester.pump();
          expect(created, 1);
        },
      );
    }
  });

  group('showCreatePlaylistSheet validation, errors, and large-text layout', () {
    for (final dark in [false, true]) {
      testWidgets('validates empty names, handles failures, and returns created id ($dark)', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(dark ? 320 : 600, 780);
        addTearDown(tester.view.reset);

        final submitted = <String>[];
        var nextOutcome = const PlaylistCreateOutcome.failed();
        Completer<PlaylistCreateOutcome>? pending;
        String? sheetResult;

        await tester.pumpWidget(
          _harness(
            dark: dark,
            textScale: dark ? 1.8 : 1.0,
            child: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  key: const ValueKey('open-sheet'),
                  onPressed: () async {
                    sheetResult = await showCreatePlaylistSheet(
                      context,
                      onCreate: (title) {
                        submitted.add(title);
                        if (pending case final completer?) {
                          pending = null;
                          return completer.future;
                        }
                        return Future.value(nextOutcome);
                      },
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open-sheet')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Whitespace-only submission shows localized validation error without calling onCreate.
        await tester.enterText(find.byKey(const ValueKey('playlist-create-input')), '   ');
        await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
        await tester.pumpAndSettle();
        expect(submitted, isEmpty);
        expect(
          find.text(dark ? 'Saisis un nom pour la playlist.' : 'Enter a playlist name.'),
          findsOneWidget,
        );

        // Failed create shows error and keeps sheet open for retry.
        await tester.enterText(
          find.byKey(const ValueKey('playlist-create-input')),
          '  Road Trip  ',
        );
        await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
        await tester.pumpAndSettle();
        expect(submitted, ['Road Trip']);
        expect(
          find.text(dark ? 'Impossible de créer la playlist.' : 'Could not create playlist.'),
          findsOneWidget,
        );

        // Unavailable create shows unavailable message.
        nextOutcome = const PlaylistCreateOutcome.unavailable();
        await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
        await tester.pumpAndSettle();
        expect(
          find.text(
            dark ? 'Bibliothèque indisponible. Réessaie.' : 'Library unavailable. Try again.',
          ),
          findsOneWidget,
        );

        // Pending create disables double-submit, then closes returning created id.
        final completer = Completer<PlaylistCreateOutcome>();
        pending = completer;
        await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
        await tester.pump();
        expect(find.text(dark ? 'Création…' : 'Creating…'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
        await tester.pump();
        expect(submitted, hasLength(3));

        completer.complete(const PlaylistCreateOutcome.created('pl-road'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(sheetResult, 'pl-road');
        expect(find.byKey(const ValueKey('playlist-create-input')), findsNothing);
      });
    }
  });

  group('LibraryFlow + PlaylistFlow + PlaylistDetail integration', () {
    for (final dark in [false, true]) {
      testWidgets(
        'first-use empty create routes to PlaylistDetail, backs to directory/hub, handles paging, revisions, inactivity, pop(), and deletion ($dark)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(dark ? 320 : 780, 860);
          addTearDown(tester.view.reset);

          const musicPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
          const playlistsChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlists';
          const playlistPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlistPage';
          const editPlaylistChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.editPlaylist';
          final messenger = tester.binding.defaultBinaryMessenger;
          final codec = PlaybackApi.pigeonChannelCodec;

          final storedPlaylists = <MusicPlaylist>[];
          final storedTracks = <String, List<Track>>{};
          var revision = 1;
          var nextCreatedNumber = 1;
          var expireNextDirectoryRead = false;
          final directoryRequests = <(int rev, int offset, int limit)>[];
          final detailRequests = <(int rev, String id, int offset, int limit)>[];
          final editCalls = <PlaylistEdit>[];

          final library = MusicLibrary(PlaybackApi());
          addTearDown(library.dispose);

          messenger.setMockMessageHandler(musicPageChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final offset = args[1] as int;
            return codec.encodeMessage([
              MusicPage(
                tracks: const [],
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

          messenger.setMockMessageHandler(playlistsChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final rev = args[0] as int;
            final offset = args[1] as int;
            final limit = args[2] as int;
            directoryRequests.add((rev, offset, limit));
            expect(limit, inInclusiveRange(1, 100));
            if (expireNextDirectoryRead) {
              expireNextDirectoryRead = false;
              return codec.encodeMessage([null]);
            }
            return codec.encodeMessage([
              PlaylistDirectory(items: storedPlaylists.skip(offset).take(limit).toList()),
            ]);
          });

          messenger.setMockMessageHandler(playlistPageChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final rev = args[0] as int;
            final id = args[1] as String;
            final offset = args[2] as int;
            final limit = args[3] as int;
            detailRequests.add((rev, id, offset, limit));
            expect(limit, inInclusiveRange(1, 100));
            final found = storedPlaylists.where((p) => p.id == id).firstOrNull;
            if (found == null) {
              return codec.encodeMessage([PlaylistPage(playlist: null, tracks: const [])]);
            }
            final tracks = storedTracks[id] ?? const [];
            return codec.encodeMessage([
              PlaylistPage(playlist: found, tracks: tracks.skip(offset).take(limit).toList()),
            ]);
          });

          messenger.setMockMessageHandler(editPlaylistChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final edit = args[1] as PlaylistEdit;
            editCalls.add(edit);
            if (edit.action == PlaylistAction.create) {
              final id = 'pl-created-${nextCreatedNumber++}';
              storedPlaylists.insert(
                0,
                MusicPlaylist(id: id, title: edit.title!, version: 'v1', count: 0),
              );
              storedTracks[id] = [];
              revision++;
              library.attach(revision);
              return codec.encodeMessage([PlaylistResult(stale: false, id: id)]);
            }
            if (edit.action == PlaylistAction.delete) {
              final id = edit.id!;
              storedPlaylists.removeWhere((p) => p.id == id);
              storedTracks.remove(id);
              revision++;
              library.attach(revision);
              return codec.encodeMessage([PlaylistResult(stale: false, id: id)]);
            }
            return codec.encodeMessage([PlaylistResult(stale: false, id: edit.id)]);
          });

          addTearDown(() {
            messenger.setMockMessageHandler(musicPageChannel, null);
            messenger.setMockMessageHandler(playlistsChannel, null);
            messenger.setMockMessageHandler(playlistPageChannel, null);
            messenger.setMockMessageHandler(editPlaylistChannel, null);
          });

          library.attach(revision);

          final hostKey = GlobalKey<_PlaylistFlowHostState>();
          var active = true;
          late void Function(VoidCallback) setHostState;

          await tester.pumpWidget(
            StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return _harness(
                  dark: dark,
                  textScale: dark ? 1.8 : 1.0,
                  child: _PlaylistFlowHost(
                    key: hostKey,
                    library: library,
                    active: active,
                    onCommand: (_, _, _) async => true,
                  ),
                );
              },
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 1. First-use empty hub shows M2 paired hub, Collections + create button, and import card.
          expect(find.text(dark ? 'Titres aimés' : 'Liked tracks'), findsOneWidget);
          expect(find.text('Collections'), findsOneWidget);
          expect(find.byKey(const ValueKey('library-create-playlist')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-playlists')), findsOneWidget);
          final chooseAudioFinder = find.text(
            dark ? 'Choisir un fichier audio' : 'Choose an audio file',
          );
          await tester.scrollUntilVisible(
            chooseAudioFinder,
            160,
            scrollable: find.byType(Scrollable).first,
          );
          expect(chooseAudioFinder, findsOneWidget);
          expect(find.byType(PlaylistDetail), findsNothing);
          expect(hostKey.currentState!.lastBar, isNull);

          // 1b. Empty Playlists directory hides grid/list switcher while retaining top-bar and in-body create.
          final openPlaylists = find.byKey(const ValueKey('library-open-playlists'));
          await tester.scrollUntilVisible(
            openPlaylists,
            -160,
            scrollable: find.byType(Scrollable).first,
          );
          await Scrollable.ensureVisible(tester.element(openPlaylists), alignment: 0.5);
          await tester.pumpAndSettle();
          await tester.tap(openPlaylists);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('playlist-view-grid')), findsNothing);
          expect(find.byKey(const ValueKey('playlist-view-list')), findsNothing);
          expect(find.byKey(const ValueKey('playlist-directory-create')), findsOneWidget);
          expect(find.byKey(const ValueKey('playlist-empty-create')), findsOneWidget);
          expect(hostKey.currentState!.flowKey.currentState!.pop(), isTrue);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('library-create-playlist')), findsOneWidget);

          // 2. Create playlist from Hub -> routes directly into mounted PlaylistDetail.
          await tester.tap(find.byKey(const ValueKey('library-create-playlist')));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('playlist-create-input')),
            'Morning Mix',
          );
          await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(editCalls.last.action, PlaylistAction.create);
          expect(editCalls.last.title, 'Morning Mix');
          expect(find.byType(PlaylistDetail), findsOneWidget);
          expect(find.text('Morning Mix'), findsWidgets);
          expect(hostKey.currentState!.lastBar, isNotNull);

          // 3. System Back inside PlaylistDetail delegates to PlaylistDetailState.pop() first.
          final editBtn = find.byKey(const ValueKey('playlist-edit-button'));
          final compactEditBtn = find.byKey(const ValueKey('playlist-compact-edit'));
          final activeEditBtn = editBtn.evaluate().isNotEmpty ? editBtn : compactEditBtn;
          await tester.ensureVisible(activeEditBtn);
          await tester.tap(activeEditBtn);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('playlist-delete-button')), findsOneWidget);

          // First pop exits edit mode while keeping PlaylistDetail mounted.
          expect(hostKey.currentState!.flowKey.currentState!.pop(), isTrue);
          await tester.pumpAndSettle();
          expect(find.byType(PlaylistDetail), findsOneWidget);
          expect(find.byKey(const ValueKey('playlist-delete-button')), findsNothing);

          // Second pop closes PlaylistDetail -> unmounts it and reveals refreshed Playlists directory.
          expect(hostKey.currentState!.flowKey.currentState!.pop(), isTrue);
          await tester.pumpAndSettle();
          expect(find.byType(PlaylistDetail), findsNothing);
          expect(find.text('Morning Mix'), findsOneWidget);
          expect(find.byKey(const ValueKey('playlist-directory-create')), findsOneWidget);
          expect(find.byKey(const ValueKey('playlist-view-grid')), findsOneWidget);
          expect(find.byKey(const ValueKey('playlist-view-list')), findsOneWidget);

          // Third pop returns from Playlists directory to Hub.
          expect(hostKey.currentState!.flowKey.currentState!.pop(), isTrue);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('library-open-playlists')), findsOneWidget);
          expect(hostKey.currentState!.lastBar, isNull);
          // Fourth pop at Hub returns false.
          expect(hostKey.currentState!.flowKey.currentState!.pop(), isFalse);

          // 4. Populate 45 playlists, open Playlists directory, test paging, list view, expired read & revision refresh.
          storedPlaylists
            ..clear()
            ..addAll(List.generate(45, (i) => _playlist(i, title: 'Mix $i', count: i + 1)));
          storedTracks['pl-0'] = [_track('t-1', 'Sunrise', playlistId: 'pl-0')];
          revision++;
          library.attach(revision);
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const ValueKey('library-open-playlists')));
          await tester.pumpAndSettle();
          expect(find.text('Mix 0'), findsOneWidget);

          // Switch to List view and load page 2 (> 40 playlists).
          await tester.tap(find.byKey(const ValueKey('playlist-view-list')));
          await tester.pumpAndSettle();
          expect(find.byType(TileMediaRow), findsWidgets);

          final dirScrollable = tester.state<ScrollableState>(
            find.descendant(
              of: find.byType(PlaylistDirectoryPage),
              matching: find.byType(Scrollable),
            ),
          );
          dirScrollable.position.jumpTo(dirScrollable.position.maxScrollExtent);
          await tester.pumpAndSettle();
          // Page 2 loaded (offset 40, limit 41).
          expect(directoryRequests.any((r) => r.$2 == 40 && r.$3 == 41), isTrue);
          final scrollBeforeRefresh = dirScrollable.position.pixels;
          expect(scrollBeforeRefresh, greaterThan(0));

          // Expired null reply on revision bump must not flash error; subsequent revision refreshes cleanly.
          expireNextDirectoryRead = true;
          revision++;
          library.attach(revision);
          await tester.pump();
          await tester.pump();
          expect(
            find.text(dark ? 'Playlists indisponibles' : 'Playlists unavailable'),
            findsNothing,
          );

          // Next revision completes refresh in place, preserving list view, loaded depth (>40), and scroll.
          storedPlaylists[0] = _playlist(0, title: 'Mix 0 Updated', version: 'v2', count: 2);
          revision++;
          library.attach(revision);
          await tester.pumpAndSettle();
          expect(find.byType(TileMediaRow), findsWidgets);
          expect(dirScrollable.position.pixels, greaterThan(0));

          // Verify directory preserves scroll anchor & list view when returning from PlaylistDetail.
          final deepScroll = dirScrollable.position.pixels;
          final allRows = find.byType(TileMediaRow);
          final deepVisibleRow = allRows.at(allRows.evaluate().length ~/ 2);
          await tester.tap(deepVisibleRow);
          await tester.pumpAndSettle();
          expect(find.byType(PlaylistDetail), findsOneWidget);
          expect(hostKey.currentState!.flowKey.currentState!.pop(), isTrue);
          await tester.pumpAndSettle();
          expect(find.byType(PlaylistDetail), findsNothing);
          expect(find.byType(TileMediaRow), findsWidgets);
          expect(dirScrollable.position.pixels, closeTo(deepScroll, 2));

          // 5. Scroll to top, open Mix 0 Updated, test tab inactivity/reactivation and deletion.
          dirScrollable.position.jumpTo(0);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey(('playlist-row', 'pl-0'))));
          await tester.pumpAndSettle();
          expect(find.byType(PlaylistDetail), findsOneWidget);
          expect(find.text('Mix 0 Updated'), findsWidgets);

          // Switch Library tab inactive: top bar clears and revisions do not trigger reads.
          final dirCountBeforeInactive = directoryRequests.length;
          final detailCountBeforeInactive = detailRequests.length;
          setHostState(() => active = false);
          await tester.pump();
          expect(hostKey.currentState!.lastBar, isNull);
          expect(find.byType(PlaylistDetail), findsOneWidget);

          revision++;
          library.attach(revision);
          await tester.pump();
          expect(directoryRequests.length, dirCountBeforeInactive);
          expect(detailRequests.length, detailCountBeforeInactive);

          // Reactivate Library tab: PlaylistDetail rebuilds, refreshes, and restores top bar.
          setHostState(() => active = true);
          await tester.pumpAndSettle();
          expect(hostKey.currentState!.lastBar, isNotNull);
          expect(detailRequests.length, greaterThan(detailCountBeforeInactive));

          // Delete playlist inside PlaylistDetail -> unmounts detail and removes it from directory.
          final editBtn2 = find.byKey(const ValueKey('playlist-edit-button'));
          final compactEditBtn2 = find.byKey(const ValueKey('playlist-compact-edit'));
          final activeEditBtn2 = editBtn2.evaluate().isNotEmpty ? editBtn2 : compactEditBtn2;
          await tester.ensureVisible(activeEditBtn2);
          await tester.pumpAndSettle();
          await tester.tap(activeEditBtn2);
          await tester.pumpAndSettle();

          final deleteBtn = find.byKey(const ValueKey('playlist-delete-button'));
          await tester.ensureVisible(deleteBtn);
          await tester.pumpAndSettle();
          await tester.tap(deleteBtn);
          await tester.pumpAndSettle();

          final confirmBtn = find.byKey(const ValueKey('playlist-delete-confirm'));
          final detailScrollable = find.descendant(
            of: find.byKey(const ValueKey('playlist-detail-feed')),
            matching: find.byType(Scrollable),
          );
          await tester.scrollUntilVisible(confirmBtn, 160, scrollable: detailScrollable);
          await tester.pumpAndSettle();
          await tester.tap(confirmBtn);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(editCalls.last.action, PlaylistAction.delete);
          expect(editCalls.last.id, 'pl-0');
          expect(find.byType(PlaylistDetail), findsNothing);
          expect(find.text('Mix 0 Updated'), findsNothing);
          expect(find.text('Mix 1'), findsOneWidget);

          // 6. Floating top-bar create button from directory also creates and routes directly to detail.
          await tester.tap(find.byKey(const ValueKey('playlist-directory-create')));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('playlist-create-input')),
            'Night Drive',
          );
          await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byType(PlaylistDetail), findsOneWidget);
          expect(find.text('Night Drive'), findsWidgets);
        },
      );
    }

    testWidgets('sparse imported tracks keep Playlists + create alongside Recent imports', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 820);
      addTearDown(tester.view.reset);

      const musicPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
      final messenger = tester.binding.defaultBinaryMessenger;
      final codec = PlaybackApi.pigeonChannelCodec;

      messenger.setMockMessageHandler(musicPageChannel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final offset = args[1] as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: const [],
            overview: offset == 0
                ? MusicOverview(
                    savedTracks: 1,
                    likedTracks: 0,
                    hasHistory: false,
                    hasAlbums: false,
                    hasArtists: false,
                  )
                : null,
          ),
        ]);
      });
      addTearDown(() => messenger.setMockMessageHandler(musicPageChannel, null));

      final library = MusicLibrary(PlaybackApi())..attach(1);
      addTearDown(library.dispose);

      final hostKey = GlobalKey<_PlaylistFlowHostState>();
      await tester.pumpWidget(
        _harness(
          child: _PlaylistFlowHost(
            key: hostKey,
            library: library,
            tracks: [
              Track(
                id: 'imp-1',
                title: 'Field Recording',
                artist: 'Local',
                liked: false,
                imported: true,
              ),
            ],
            onCommand: (_, _, _) async => true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Collections'), findsOneWidget);
      expect(find.byKey(const ValueKey('library-create-playlist')), findsOneWidget);
      expect(find.byKey(const ValueKey('library-open-playlists')), findsOneWidget);
      expect(find.text('Field Recording'), findsOneWidget);
    });
  });

  group('PlaylistFlow concurrency and deactivation regressions', () {
    /// Deterministic fake backend over the real Pigeon channels with per-request
    /// gates for playlist directory reads and playlist creation writes.
    Future<
      ({
        MusicLibrary library,
        GlobalKey<_PlaylistFlowHostState> hostKey,
        List<MusicPlaylist> storedPlaylists,
        List<(int rev, int offset, int limit)> directoryRequests,
        List<PlaylistEdit> editCalls,
        void Function(bool active) setActive,
        void Function(Future<PlaylistDirectory?> Function(int rev, int offset, int limit)? handler)
        setDirectoryHandler,
        void Function(Completer<void>? gate) setCreateGate,
        void Function(bool bump) setBumpRevisionOnCreate,
      })
    >
    mountFlow(WidgetTester tester, {required List<MusicPlaylist> initialPlaylists}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(780, 860);
      addTearDown(tester.view.reset);

      const musicPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
      const playlistsChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlists';
      const playlistPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.playlistPage';
      const editPlaylistChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.editPlaylist';
      final messenger = tester.binding.defaultBinaryMessenger;
      final codec = PlaybackApi.pigeonChannelCodec;

      final storedPlaylists = List<MusicPlaylist>.of(initialPlaylists);
      final directoryRequests = <(int rev, int offset, int limit)>[];
      final editCalls = <PlaylistEdit>[];
      var revision = 1;
      var nextCreatedNumber = 1;
      var bumpRevisionOnCreate = true;
      Future<PlaylistDirectory?> Function(int rev, int offset, int limit)? directoryHandler;
      Completer<void>? createGate;

      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);

      messenger.setMockMessageHandler(musicPageChannel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final offset = args[1] as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: const [],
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

      messenger.setMockMessageHandler(playlistsChannel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final rev = args[0] as int;
        final offset = args[1] as int;
        final limit = args[2] as int;
        directoryRequests.add((rev, offset, limit));
        expect(limit, inInclusiveRange(1, 100));
        if (directoryHandler != null) {
          final custom = await directoryHandler!(rev, offset, limit);
          return codec.encodeMessage([custom]);
        }
        return codec.encodeMessage([
          PlaylistDirectory(items: storedPlaylists.skip(offset).take(limit).toList()),
        ]);
      });

      messenger.setMockMessageHandler(playlistPageChannel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final id = args[1] as String;
        final found = storedPlaylists.where((p) => p.id == id).firstOrNull;
        return codec.encodeMessage([PlaylistPage(playlist: found, tracks: const [])]);
      });

      messenger.setMockMessageHandler(editPlaylistChannel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final edit = args[1] as PlaylistEdit;
        editCalls.add(edit);
        final gate = createGate;
        if (gate != null) {
          createGate = null;
          await gate.future;
        }
        if (edit.action == PlaylistAction.create) {
          final id = 'pl-created-${nextCreatedNumber++}';
          storedPlaylists.insert(
            0,
            MusicPlaylist(id: id, title: edit.title!, version: 'v1', count: 0),
          );
          if (bumpRevisionOnCreate) {
            revision++;
            library.attach(revision);
          }
          return codec.encodeMessage([PlaylistResult(stale: false, id: id)]);
        }
        return codec.encodeMessage([PlaylistResult(stale: false, id: edit.id)]);
      });

      addTearDown(() {
        if (createGate != null && !createGate!.isCompleted) {
          createGate!.complete();
        }
        messenger.setMockMessageHandler(musicPageChannel, null);
        messenger.setMockMessageHandler(playlistsChannel, null);
        messenger.setMockMessageHandler(playlistPageChannel, null);
        messenger.setMockMessageHandler(editPlaylistChannel, null);
      });

      library.attach(revision);

      final hostKey = GlobalKey<_PlaylistFlowHostState>();
      var active = true;
      late void Function(VoidCallback) setHostState;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return _harness(
              child: _PlaylistFlowHost(
                key: hostKey,
                library: library,
                active: active,
                onCommand: (_, _, _) async => true,
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      return (
        library: library,
        hostKey: hostKey,
        storedPlaylists: storedPlaylists,
        directoryRequests: directoryRequests,
        editCalls: editCalls,
        setActive: (next) => setHostState(() => active = next),
        setDirectoryHandler: (handler) => directoryHandler = handler,
        setCreateGate: (gate) => createGate = gate,
        setBumpRevisionOnCreate: (bump) => bumpRevisionOnCreate = bump,
      );
    }

    testWidgets(
      'opening detail while page 2 is in flight discards reply, resets loading on Back, preserves depth and scroll, and lets page 2 load',
      (tester) async {
        final playlists = List.generate(45, (i) => _playlist(i, title: 'Mix $i', count: i + 1));
        final env = await mountFlow(tester, initialPlaylists: playlists);

        // Open Playlists directory -> page 1 (40 items) loads.
        await tester.tap(find.byKey(const ValueKey('library-open-playlists')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('playlist-view-list')));
        await tester.pumpAndSettle();

        final page2Gates = <Completer<PlaylistDirectory?>>[];
        addTearDown(() {
          for (final gate in page2Gates) {
            if (!gate.isCompleted) {
              gate.complete(PlaylistDirectory(items: const []));
            }
          }
        });
        env.setDirectoryHandler((rev, offset, limit) {
          if (offset == 40) {
            final gate = Completer<PlaylistDirectory?>();
            page2Gates.add(gate);
            return gate.future;
          }
          return Future.value(
            PlaylistDirectory(items: env.storedPlaylists.skip(offset).take(limit).toList()),
          );
        });

        final dirScrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(PlaylistDirectoryPage),
            matching: find.byType(Scrollable),
          ),
        );
        dirScrollable.position.jumpTo(dirScrollable.position.maxScrollExtent);
        await tester.pump();
        await tester.pump();

        expect(page2Gates, hasLength(1));
        expect(find.text('Loading library…'), findsOneWidget);

        // Scroll slightly above the 300px auto-load threshold while page 2 is still in flight
        // so returning from detail does not auto-fire page 2 and we can assert idle state directly.
        final scrollBeforeOpen = dirScrollable.position.maxScrollExtent - 400;
        expect(scrollBeforeOpen, greaterThan(0));
        dirScrollable.position.jumpTo(scrollBeforeOpen);
        await tester.pump();

        // Open detail while page 2 is still in flight.
        final allRows = find.byType(TileMediaRow);
        await tester.tap(allRows.at(allRows.evaluate().length ~/ 2));
        await tester.pumpAndSettle();
        expect(find.byType(PlaylistDetail), findsOneWidget);

        // Page 2 reply arrives while detail is open -> must be discarded cleanly.
        page2Gates[0].complete(PlaylistDirectory(items: playlists.skip(40).take(41).toList()));
        await tester.pumpAndSettle();
        expect(find.byType(PlaylistDetail), findsOneWidget);

        // Back to directory: loading must NOT be stuck, depth/scroll preserved, no offset-0 reset.
        final offsetZeroBeforeBack = env.directoryRequests.where((r) => r.$2 == 0).length;
        expect(env.hostKey.currentState!.flowKey.currentState!.pop(), isTrue);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(PlaylistDetail), findsNothing);
        expect(find.text('Loading library…'), findsNothing);
        expect(page2Gates, hasLength(1));
        expect(find.byType(TileMediaRow), findsWidgets);
        expect(dirScrollable.position.pixels, closeTo(scrollBeforeOpen, 2));
        expect(env.directoryRequests.where((r) => r.$2 == 0).length, offsetZeroBeforeBack);

        // Scrolling back to bottom triggers a fresh page 2 load (proving _loading was not stuck).
        dirScrollable.position.jumpTo(dirScrollable.position.maxScrollExtent);
        await tester.pump();
        await tester.pump();
        expect(page2Gates, hasLength(2));
        expect(find.text('Loading library…'), findsOneWidget);
        expect(find.text('Mix 40'), findsNothing);

        page2Gates[1].complete(PlaylistDirectory(items: playlists.skip(40).take(41).toList()));
        await tester.pumpAndSettle();

        expect(find.text('Loading library…'), findsNothing);
        expect(find.byKey(const ValueKey('playlist-directory-more')), findsNothing);
        dirScrollable.position.jumpTo(dirScrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(find.text('Mix 44'), findsOneWidget);
      },
    );

    testWidgets(
      'delayed page 2 replies arriving after returning from detail are discarded without corrupting directory or blocking fresh page 2',
      (tester) async {
        final playlists = List.generate(45, (i) => _playlist(i, title: 'Mix $i', count: i + 1));
        final env = await mountFlow(tester, initialPlaylists: playlists);

        await tester.tap(find.byKey(const ValueKey('library-open-playlists')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('playlist-view-list')));
        await tester.pumpAndSettle();

        final page2Gates = <Completer<PlaylistDirectory?>>[];
        addTearDown(() {
          for (final gate in page2Gates) {
            if (!gate.isCompleted) {
              gate.complete(PlaylistDirectory(items: const []));
            }
          }
        });
        env.setDirectoryHandler((rev, offset, limit) {
          if (offset == 40) {
            final gate = Completer<PlaylistDirectory?>();
            page2Gates.add(gate);
            return gate.future;
          }
          return Future.value(
            PlaylistDirectory(items: env.storedPlaylists.skip(offset).take(limit).toList()),
          );
        });

        final dirScrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(PlaylistDirectoryPage),
            matching: find.byType(Scrollable),
          ),
        );
        dirScrollable.position.jumpTo(dirScrollable.position.maxScrollExtent);
        await tester.pump();
        await tester.pump();
        expect(page2Gates, hasLength(1));

        // 1. Scroll above auto-load threshold, open detail and return BEFORE request #1 resolves.
        final midScroll = dirScrollable.position.maxScrollExtent - 400;
        dirScrollable.position.jumpTo(midScroll);
        await tester.pump();
        final rows1 = find.byType(TileMediaRow);
        await tester.tap(rows1.at(rows1.evaluate().length ~/ 2));
        await tester.pumpAndSettle();
        expect(find.byType(PlaylistDetail), findsOneWidget);
        expect(env.hostKey.currentState!.flowKey.currentState!.pop(), isTrue);
        await tester.pumpAndSettle();

        expect(find.byType(PlaylistDetail), findsNothing);
        expect(find.text('Loading library…'), findsNothing);
        expect(page2Gates, hasLength(1));
        expect(dirScrollable.position.pixels, closeTo(midScroll, 2));

        // Delayed reply #1 arrives AFTER Back while idle -> discarded (no stale item appended).
        page2Gates[0].complete(
          PlaylistDirectory(
            items: [_playlist(40, id: 'pl-stale', title: 'Stale Mix 40')],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Stale Mix 40'), findsNothing);

        // 2. Scroll to maxScrollExtent to trigger request #2, open detail while in flight,
        // return to idle directory at the same scroll position, then start fresh request #3.
        dirScrollable.position.jumpTo(dirScrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(page2Gates, hasLength(2));
        final bottomScroll = dirScrollable.position.pixels;
        expect(bottomScroll, greaterThan(0));

        final rows2 = find.byType(TileMediaRow);
        await tester.tap(rows2.at(rows2.evaluate().length ~/ 2));
        await tester.pumpAndSettle();
        expect(find.byType(PlaylistDetail), findsOneWidget);

        expect(env.hostKey.currentState!.flowKey.currentState!.pop(), isTrue);
        await tester.pumpAndSettle();
        expect(find.byType(PlaylistDetail), findsNothing);
        expect(dirScrollable.position.pixels, closeTo(bottomScroll, 2));
        expect(find.text('Loading library…'), findsNothing);
        expect(find.byKey(const ValueKey('playlist-directory-more')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('playlist-directory-more')));
        await tester.pump();
        expect(page2Gates, hasLength(3));
        expect(find.text('Loading library…'), findsOneWidget);

        // Delayed error reply from invalidated request #2 arrives while fresh request #3 is in flight:
        // must be discarded without flashing failure or clearing loading for #3.
        page2Gates[1].complete(PlaylistDirectory(items: const [], problem: PlaybackProblem.failed));
        await tester.pump();
        await tester.pump();
        expect(find.text('Playlists unavailable'), findsNothing);
        expect(find.text('Loading library…'), findsOneWidget);

        // Fresh request #3 resolves cleanly with real page 2 items.
        page2Gates[2].complete(PlaylistDirectory(items: playlists.skip(40).take(41).toList()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Playlists unavailable'), findsNothing);
        expect(find.byKey(const ValueKey('playlist-directory-more')), findsNothing);
        dirScrollable.position.jumpTo(dirScrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(find.text('Mix 44'), findsOneWidget);
        expect(find.text('Stale Mix 40'), findsNothing);
      },
    );

    for (final bumpRevision in [false, true]) {
      testWidgets(
        'committed create from directory during tab deactivation closes sheet without hijacking navigation or duplicating writes and refreshes on return (bumpRevision=$bumpRevision)',
        (tester) async {
          final env = await mountFlow(
            tester,
            initialPlaylists: [
              _playlist(0, title: 'Mix 0'),
              _playlist(1, title: 'Mix 1'),
            ],
          );
          env.setBumpRevisionOnCreate(bumpRevision);

          await tester.tap(find.byKey(const ValueKey('library-open-playlists')));
          await tester.pumpAndSettle();
          expect(find.text('Mix 0'), findsOneWidget);

          final createGate = Completer<void>();
          env.setCreateGate(createGate);

          await tester.tap(find.byKey(const ValueKey('playlist-directory-create')));
          await tester.pumpAndSettle();
          await tester.enterText(find.byKey(const ValueKey('playlist-create-input')), 'Quiet Mix');
          await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
          await tester.pump();

          expect(env.editCalls, hasLength(1));
          expect(env.editCalls.single.action, PlaylistAction.create);
          expect(env.editCalls.single.title, 'Quiet Mix');

          // Deactivate Library tab while create write is in flight.
          env.setActive(false);
          await tester.pump();
          final dirRequestsWhileInactive = env.directoryRequests.length;

          // Backend commits the create while the tab is inactive.
          createGate.complete();
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(env.editCalls, hasLength(1));
          expect(find.byKey(const ValueKey('playlist-create-input')), findsNothing);
          expect(find.byType(PlaylistDetail), findsNothing);
          expect(env.hostKey.currentState!.lastBar, isNull);
          expect(env.directoryRequests.length, dirRequestsWhileInactive);

          // Reactivate Library tab: stays in directory (no hijacked detail) and loads fresh items.
          env.setActive(true);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(env.editCalls, hasLength(1));
          expect(find.byType(PlaylistDetail), findsNothing);
          expect(find.byKey(const ValueKey('playlist-directory-create')), findsOneWidget);
          expect(env.directoryRequests.length, greaterThan(dirRequestsWhileInactive));
          expect(find.text('Quiet Mix'), findsOneWidget);
          expect(find.text('Mix 0'), findsOneWidget);
        },
      );
    }

    testWidgets(
      'committed create from directory during tab deactivation while page 2 is in flight refreshes from offset 0 on return',
      (tester) async {
        final playlists = List.generate(45, (i) => _playlist(i, title: 'Mix $i', count: i + 1));
        final env = await mountFlow(tester, initialPlaylists: playlists);
        env.setBumpRevisionOnCreate(false);

        await tester.tap(find.byKey(const ValueKey('library-open-playlists')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('playlist-view-list')));
        await tester.pumpAndSettle();

        final page2Gate = Completer<PlaylistDirectory?>();
        addTearDown(() {
          if (!page2Gate.isCompleted) {
            page2Gate.complete(PlaylistDirectory(items: const []));
          }
        });
        var gatedPage2 = false;
        env.setDirectoryHandler((rev, offset, limit) {
          if (offset == 40 && !gatedPage2) {
            gatedPage2 = true;
            return page2Gate.future;
          }
          return Future.value(
            PlaylistDirectory(items: env.storedPlaylists.skip(offset).take(limit).toList()),
          );
        });

        final dirScrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(PlaylistDirectoryPage),
            matching: find.byType(Scrollable),
          ),
        );
        dirScrollable.position.jumpTo(dirScrollable.position.maxScrollExtent);
        await tester.pump();
        await tester.pump();
        expect(find.text('Loading library…'), findsOneWidget);

        // Start create while page 2 is still in flight, then deactivate tab before commit.
        final createGate = Completer<void>();
        env.setCreateGate(createGate);
        await tester.tap(find.byKey(const ValueKey('playlist-directory-create')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('playlist-create-input')), 'Fresh Top');
        await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
        await tester.pump();

        env.setActive(false);
        await tester.pump();
        final offsetZeroBeforeReturn = env.directoryRequests.where((r) => r.$2 == 0).length;

        page2Gate.complete(PlaylistDirectory(items: playlists.skip(40).take(41).toList()));
        createGate.complete();
        await tester.pumpAndSettle();

        // Return to active tab: must refresh from offset 0 (not just resume page 2).
        env.setActive(true);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(PlaylistDetail), findsNothing);
        expect(
          env.directoryRequests.where((r) => r.$2 == 0).length,
          greaterThan(offsetZeroBeforeReturn),
        );
        dirScrollable.position.jumpTo(0);
        await tester.pumpAndSettle();
        expect(find.text('Fresh Top'), findsOneWidget);
      },
    );

    testWidgets(
      'committed create from Library hub during tab deactivation does not hijack inactive navigation and shows fresh directory when opened',
      (tester) async {
        final env = await mountFlow(tester, initialPlaylists: const []);
        env.setBumpRevisionOnCreate(false);

        final createGate = Completer<void>();
        env.setCreateGate(createGate);

        await tester.tap(find.byKey(const ValueKey('library-create-playlist')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('playlist-create-input')), 'Hub Mix');
        await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
        await tester.pump();
        expect(env.editCalls, hasLength(1));

        env.setActive(false);
        await tester.pump();
        final dirRequestsBeforeCommit = env.directoryRequests.length;

        createGate.complete();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(env.editCalls, hasLength(1));
        expect(find.byKey(const ValueKey('playlist-create-input')), findsNothing);
        expect(find.byType(PlaylistDetail), findsNothing);
        expect(env.directoryRequests.length, dirRequestsBeforeCommit);

        // Return to Library tab: stays on Hub without hijacked detail/section switch.
        env.setActive(true);
        await tester.pumpAndSettle();
        expect(find.byType(PlaylistDetail), findsNothing);
        expect(env.hostKey.currentState!.lastBar, isNull);
        expect(find.byKey(const ValueKey('library-open-playlists')), findsOneWidget);

        // Opening Playlists loads fresh directory containing the committed playlist.
        await tester.tap(find.byKey(const ValueKey('library-open-playlists')));
        await tester.pumpAndSettle();
        expect(find.text('Hub Mix'), findsOneWidget);
        expect(env.editCalls, hasLength(1));
      },
    );

    testWidgets(
      'dismissing create sheet while create is in flight blocks duplicate writes and refreshes directory on completion',
      (tester) async {
        final env = await mountFlow(tester, initialPlaylists: [_playlist(0, title: 'Mix 0')]);
        env.setBumpRevisionOnCreate(false);

        await tester.tap(find.byKey(const ValueKey('library-open-playlists')));
        await tester.pumpAndSettle();

        final createGate = Completer<void>();
        env.setCreateGate(createGate);

        await tester.tap(find.byKey(const ValueKey('playlist-directory-create')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('playlist-create-input')),
          'In Flight Mix',
        );
        await tester.tap(find.byKey(const ValueKey('playlist-create-submit')));
        await tester.pump();
        expect(env.editCalls, hasLength(1));

        // Dismiss modal sheet while create write is still in flight.
        Navigator.of(tester.element(find.byKey(const ValueKey('playlist-create-input')))).pop();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('playlist-create-input')), findsNothing);

        // Create button stays disabled while write is in flight (even across tab bounce).
        await tester.tap(find.byKey(const ValueKey('playlist-directory-create')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('playlist-create-input')), findsNothing);
        expect(env.editCalls, hasLength(1));

        env.setActive(false);
        await tester.pump();
        env.setActive(true);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('playlist-directory-create')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('playlist-create-input')), findsNothing);
        expect(env.editCalls, hasLength(1));

        // When the in-flight create commits, directory refreshes in place and re-enables create.
        createGate.complete();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(env.editCalls, hasLength(1));
        expect(find.byType(PlaylistDetail), findsNothing);
        expect(find.text('In Flight Mix'), findsOneWidget);
        expect(find.text('Mix 0'), findsOneWidget);

        // Create button is usable again after the in-flight write settles.
        await tester.tap(find.byKey(const ValueKey('playlist-directory-create')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('playlist-create-input')), findsOneWidget);
        Navigator.of(tester.element(find.byKey(const ValueKey('playlist-create-input')))).pop();
        await tester.pumpAndSettle();
      },
    );
  });

  group('PlaylistDirectoryStrings localization', () {
    testWidgets('returns distinct EN and FR strings via isFrench', (tester) async {
      late Strings en;
      late Strings fr;
      await tester.pumpWidget(
        _harness(
          dark: false,
          child: Builder(
            builder: (context) {
              en = Strings.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpWidget(
        _harness(
          dark: true,
          child: Builder(
            builder: (context) {
              fr = Strings.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(en.libraryPlaylists, 'Playlists');
      expect(fr.libraryPlaylists, 'Playlists');
      expect(en.libraryCreatePlaylist, 'New playlist');
      expect(fr.libraryCreatePlaylist, 'Nouvelle playlist');
      expect(en.libraryCreatePlaylistTitle, 'Create playlist');
      expect(fr.libraryCreatePlaylistTitle, 'Créer une playlist');
      expect(en.libraryCollections, 'Collections');
      expect(fr.libraryCollections, 'Collections');
      expect(en.libraryPlaylistViewGrid, 'Grid view');
      expect(fr.libraryPlaylistViewGrid, 'Vue grille');
      expect(en.libraryPlaylistViewList, 'List view');
      expect(fr.libraryPlaylistViewList, 'Vue liste');
    });
  });
}
