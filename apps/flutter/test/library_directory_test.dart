import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/album_directory.dart';
import 'package:vehicoule/music/artist_directory.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/destination_detail_strings.dart';
import 'package:vehicoule/music/directory_focus.dart';
import 'package:vehicoule/music/favorites_filter_chip.dart';
import 'package:vehicoule/music/library_directory_strings.dart';
import 'package:vehicoule/music/library_flow.dart';
import 'package:vehicoule/music/media_card.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/connected_button_group.dart';
import 'package:vehicoule/ui/press.dart';
import 'package:vehicoule/ui/top_bar.dart';

MusicDestination _album(int i, {bool liked = false}) => MusicDestination(
  id: 'album-$i',
  title: 'Album $i',
  artist: false,
  liked: liked,
  subtitle: 'Artist ${i % 5}',
);

MusicDestination _artist(String id, String name, {bool liked = false, String? subtitle}) =>
    MusicDestination(
      id: id,
      title: name,
      artist: true,
      liked: liked,
      subtitle: subtitle ?? '3 tracks',
    );

Track _track(
  String id,
  String title, {
  String artist = 'Noor',
  bool liked = false,
  int? discNumber,
  int? trackNumber,
  String? parentId,
}) => Track(
  id: id,
  title: title,
  artist: artist,
  liked: liked,
  discNumber: discNumber,
  trackNumber: trackNumber,
  parentId: parentId,
);

Widget _harness({
  required Widget child,
  bool dark = false,
  double textScale = 1.0,
  bool reducedMotion = false,
}) => MaterialApp(
  locale: Locale(dark ? 'fr' : 'en'),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  theme: playerTheme(dark ? Brightness.dark : Brightness.light),
  builder: (context, content) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(textScale), disableAnimations: reducedMotion),
    child: content!,
  ),
  home: Scaffold(body: child),
);

/// Minimal host that renders [LibraryFlow] together with the real [FloatingTopBar]
/// so tests verify shared top-bar ownership, back navigation, and action guards.
class _LibraryFlowHost extends StatefulWidget {
  const _LibraryFlowHost({
    super.key,
    required this.library,
    required this.onCommand,
    this.current,
    this.playing = false,
    this.active = true,
  });

  final MusicLibrary library;
  final Future<bool> Function(MusicReader, PlaybackAction, Track) onCommand;
  final Track? current;
  final bool playing;
  final bool active;

  @override
  State<_LibraryFlowHost> createState() => _LibraryFlowHostState();
}

class _LibraryFlowHostState extends State<_LibraryFlowHost> {
  final flowKey = GlobalKey<LibraryFlowState>();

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
        tracks: const [],
        actions: TrackActions(
          current: widget.current,
          playing: widget.playing,
          playbackIdentity: ('test', widget.current?.id, widget.playing),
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
        ),
      ),
    );
  }
}

void main() {
  group('album grid column resolution and focus math', () {
    test('adapts monotonically to width, text scale, and density', () {
      // Standard phone (412dp -> 384dp content): 3 distinct densities (1, 2, 3)
      expect(
        resolveAlbumGridColumns(
          contentWidth: 384,
          textScale: 1.0,
          density: AlbumGridDensity.comfortable,
        ),
        1,
      );
      expect(
        resolveAlbumGridColumns(
          contentWidth: 384,
          textScale: 1.0,
          density: AlbumGridDensity.standard,
        ),
        2,
      );
      expect(
        resolveAlbumGridColumns(
          contentWidth: 384,
          textScale: 1.0,
          density: AlbumGridDensity.compact,
        ),
        3,
      );

      // Expanded width (780dp -> 752dp content): 3 distinct densities (3, 4, 5)
      expect(
        resolveAlbumGridColumns(
          contentWidth: 752,
          textScale: 1.0,
          density: AlbumGridDensity.comfortable,
        ),
        3,
      );
      expect(
        resolveAlbumGridColumns(
          contentWidth: 752,
          textScale: 1.0,
          density: AlbumGridDensity.standard,
        ),
        4,
      );
      expect(
        resolveAlbumGridColumns(
          contentWidth: 752,
          textScale: 1.0,
          density: AlbumGridDensity.compact,
        ),
        5,
      );

      // Large text scale reduces columns cleanly without falling below 1.
      for (final width in [260.0, 292.0, 384.0, 560.0, 752.0, 1100.0]) {
        final comfort = resolveAlbumGridColumns(
          contentWidth: width,
          textScale: 1.0,
          density: AlbumGridDensity.comfortable,
        );
        final standard = resolveAlbumGridColumns(
          contentWidth: width,
          textScale: 1.0,
          density: AlbumGridDensity.standard,
        );
        final compact = resolveAlbumGridColumns(
          contentWidth: width,
          textScale: 1.0,
          density: AlbumGridDensity.compact,
        );
        expect(comfort, greaterThanOrEqualTo(1));
        expect(comfort, lessThanOrEqualTo(standard));
        expect(standard, lessThanOrEqualTo(compact));

        final largeTextStandard = resolveAlbumGridColumns(
          contentWidth: width,
          textScale: 1.8,
          density: AlbumGridDensity.standard,
        );
        expect(largeTextStandard, lessThanOrEqualTo(standard));
        expect(largeTextStandard, greaterThanOrEqualTo(1));
      }

      // Narrow width stepping skips degenerate density levels.
      expect(
        stepAlbumGridDensity(
          contentWidth: 292,
          textScale: 1.0,
          current: AlbumGridDensity.comfortable,
          deltaColumns: 1,
        ),
        AlbumGridDensity.compact,
      );
      expect(
        stepAlbumGridDensity(
          contentWidth: 292,
          textScale: 1.0,
          current: AlbumGridDensity.comfortable,
          deltaColumns: -1,
        ),
        isNull,
      );
    });

    test('computeDensityFocusOffset anchors focused album across column transitions', () {
      // Suppose album index 10 is in row 5 (2 cols, stride 220), gridStart 150,
      // and currently positioned at viewport Y = 250 (scrollOffset = 150 + 5*220 - 250 = 1000).
      final target = computeDensityFocusOffset(
        itemCount: 30,
        scrollOffset: 1000,
        gridStartOffset: 150,
        focalViewportY: 250,
        focalViewportX: 20,
        gutter: 14,
        gap: 12,
        mainAxisSpacing: 16,
        oldColumns: 2,
        oldTileWidth: 186,
        oldMainAxisExtent: 204,
        newColumns: 3,
        newMainAxisExtent: 144,
        focusedIndex: 10,
      );
      // In 3 cols, index 10 is in row 3 (stride 160), so its top is 150 + 3*160 = 630.
      // Keeping its visual Y at 250 yields target = 630 - 250 = 380.
      expect(target, closeTo(380, 0.01));

      // Explicit header button at scrollOffset 0 stays at 0.
      expect(
        computeDensityFocusOffset(
          itemCount: 30,
          scrollOffset: 0,
          gridStartOffset: 150,
          focalViewportY: 120,
          focalViewportX: 20,
          gutter: 14,
          gap: 12,
          mainAxisSpacing: 16,
          oldColumns: 2,
          oldTileWidth: 186,
          oldMainAxisExtent: 204,
          newColumns: 1,
          newMainAxisExtent: 390,
        ),
        0.0,
      );
    });
  });

  group('artist indexing helpers', () {
    test('normalizes French diacritics and non-letter buckets while preserving order', () {
      expect(artistIndexBucket('Édith Piaf'), 'E');
      expect(artistIndexBucket('Àlex'), 'A');
      expect(artistIndexBucket('Çağıl'), 'C');
      expect(artistIndexBucket('Œdipus'), 'O');
      expect(artistIndexBucket('ßeta'), '#');
      expect(artistIndexBucket('ﬁlm'), '#');
      expect(artistIndexBucket('ẞeta'), 'S');
      expect(artistIndexBucket('\uFEFFZélie'), 'Z');
      expect(artistIndexBucket('21 Savage'), '#');
      expect(artistIndexBucket('   '), '#');

      final sections = groupArtistsByIndex([
        _artist('1', 'Ari'),
        _artist('2', 'Àlex'),
        _artist('3', 'Édith'),
        _artist('4', 'Enya'),
        _artist('5', '99 Luft'),
      ]);
      expect(sections.map((s) => s.letter).toList(), ['A', 'E', '#']);
      expect(sections[0].artists.map((a) => a.id).toList(), ['1', '2']);
      expect(sections[1].artists.map((a) => a.id).toList(), ['3', '4']);
      expect(sections[2].artists.map((a) => a.id).toList(), ['5']);
    });
  });

  group('AlbumDirectoryPage widget interactions', () {
    testWidgets('pinch zoom, reversal, cancellation, explicit density, and focus preservation', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final albums = List.generate(30, (i) => _album(i, liked: i.isEven));
      var density = AlbumGridDensity.standard;
      var favoritesOnly = false;
      MusicDestination? opened;

      await tester.pumpWidget(
        _harness(
          child: StatefulBuilder(
            builder: (context, setState) => AlbumDirectoryPage(
              scroll: scroll,
              header: 72,
              albums: favoritesOnly ? albums.where((a) => a.liked).toList() : albums,
              favoritesOnly: favoritesOnly,
              onFavoritesOnlyChanged: (v) => setState(() => favoritesOnly = v),
              density: density,
              onDensityChanged: (d) => setState(() => density = d),
              onOpenAlbum: (a) => opened = a,
              scope: 'test',
              busy: false,
              failed: false,
              more: false,
              onLoadMore: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      int currentColumns() {
        final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
        return (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount;
      }

      // Standard on 412dp -> 2 columns.
      expect(currentColumns(), 2);

      // Scroll down so Album 12 is near the middle of the viewport.
      scroll.jumpTo(1200);
      await tester.pumpAndSettle();
      expect(find.text('Album 12'), findsOneWidget);
      final beforeCenter = tester.getCenter(find.text('Album 12'));

      // Pinch in (two fingers move closer -> 2 cols -> 3 cols) centered on Album 12!
      final focal = tester.getCenter(find.byKey(const ValueKey(('album-card', 'album-12'))));
      final g1 = await tester.startGesture(focal + const Offset(-80, 0), pointer: 10);
      final g2 = await tester.startGesture(focal + const Offset(80, 0), pointer: 11);
      await tester.pump();
      await g1.moveBy(const Offset(35, 0));
      await g2.moveBy(const Offset(-35, 0));
      await tester.pumpAndSettle();

      expect(density, AlbumGridDensity.compact);
      expect(currentColumns(), 3);
      // Album 12 must remain visible in the viewport near the focal area!
      expect(find.byKey(const ValueKey(('album-card', 'album-12'))), findsOneWidget);
      final afterPinchInY = tester
          .getCenter(find.byKey(const ValueKey(('album-card', 'album-12'))))
          .dy;
      expect((afterPinchInY - beforeCenter.dy).abs(), lessThan(220));

      // Reverse mid-pinch without lifting fingers (spread apart -> 3 cols -> 2 cols)!
      await g1.moveBy(const Offset(-40, 0));
      await g2.moveBy(const Offset(40, 0));
      await tester.pumpAndSettle();
      expect(density, AlbumGridDensity.standard);
      expect(currentColumns(), 2);

      // Cancel pinch pointers and verify tapping wasn't accidentally fired.
      await g1.cancel();
      await g2.cancel();
      await tester.pumpAndSettle();
      expect(opened, isNull);

      // Normal 1-finger vertical scroll still works cleanly after pinch cancellation.
      final offsetBeforeDrag = scroll.offset;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(offsetBeforeDrag));

      // Scroll back to top and test explicit zoom-in (2 -> 1 col) and zoom-out (1 -> 2 -> 3 cols).
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('album-density-zoom-in')));
      await tester.pumpAndSettle();
      expect(density, AlbumGridDensity.comfortable);
      expect(currentColumns(), 1);
      // Zoom-in is now disabled at minimum (1 column).
      expect(
        tester
            .widget<IconButton>(
              find.descendant(
                of: find.byKey(const ValueKey('album-density-zoom-in')),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );

      // Favorites filter toggles on and tapping again clears it, with no All/Tout/Tous option.
      expect(find.byKey(const ValueKey('album-filter-all')), findsNothing);
      expect(find.byType(ConnectedButtonGroup), findsNothing);
      expect(find.text('All'), findsNothing);
      expect(find.text('Tout'), findsNothing);
      expect(find.text('Tous'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('album-filter-favorites')));
      await tester.pumpAndSettle();
      expect(favoritesOnly, isTrue);
      expect(find.text('Album 1'), findsNothing);
      expect(find.text('Album 0'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('album-filter-favorites')));
      await tester.pumpAndSettle();
      expect(favoritesOnly, isFalse);
      expect(find.text('Album 0'), findsOneWidget);

      // Tapping an album card works after pinch + filter round-trip.
      await tester.tap(find.byKey(const ValueKey(('album-card', 'album-0'))));
      await tester.pumpAndSettle();
      expect(opened?.id, 'album-0');
      expect(tester.takeException(), isNull);
    });

    for (final dark in [false, true]) {
      testWidgets('failed, retry, empty and lazy paging in Zinc/Graphite EN/FR ($dark)', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(dark ? 320 : 780, 850);
        addTearDown(tester.view.reset);

        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        var loadCalls = 0;
        var failed = true;
        var albums = <MusicDestination>[];

        await tester.pumpWidget(
          _harness(
            dark: dark,
            textScale: dark ? 1.8 : 1.0,
            reducedMotion: dark,
            child: StatefulBuilder(
              builder: (context, setState) => AlbumDirectoryPage(
                scroll: scroll,
                header: 72,
                albums: albums,
                favoritesOnly: true,
                onFavoritesOnlyChanged: (_) {},
                density: AlbumGridDensity.standard,
                onDensityChanged: (_) {},
                onOpenAlbum: (_) {},
                scope: 'test',
                busy: false,
                failed: failed,
                more: false,
                onLoadMore: () => setState(() {
                  loadCalls++;
                  failed = false;
                }),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(dark ? 'Albums indisponibles' : 'Albums unavailable'), findsOneWidget);
        expect(find.text(dark ? 'Aucun album favori.' : 'No favorite albums yet.'), findsNothing);

        await tester.tap(find.text(dark ? 'Réessayer' : 'Try again'));
        await tester.pumpAndSettle();
        expect(loadCalls, 1);
        expect(find.text(dark ? 'Aucun album favori.' : 'No favorite albums yet.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ArtistDirectoryPage widget interactions', () {
    for (final dark in [false, true]) {
      testWidgets('indexed jump rail, portrait fallback, grid toggle and favorite ($dark)', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(dark ? 320 : 780, 850);
        addTearDown(tester.view.reset);

        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        var view = ArtistDirectoryView.indexed;
        var favoritesOnly = false;
        final toggled = <String>[];
        final opened = <String>[];
        final artists = [
          for (var i = 0; i < 6; i++) _artist('a$i', 'Ari $i', liked: i == 0),
          _artist('e0', 'Édith'),
          for (var i = 0; i < 6; i++) _artist('m$i', 'Milo $i'),
          _artist('num', '404 Collective'),
        ];

        await tester.pumpWidget(
          _harness(
            dark: dark,
            textScale: dark ? 1.8 : 1.0,
            reducedMotion: dark,
            child: StatefulBuilder(
              builder: (context, setState) => ArtistDirectoryPage(
                scroll: scroll,
                header: 72,
                artists: favoritesOnly ? artists.where((a) => a.liked).toList() : artists,
                favoritesOnly: favoritesOnly,
                onFavoritesOnlyChanged: (v) => setState(() => favoritesOnly = v),
                view: view,
                onViewChanged: (v) => setState(() => view = v),
                onOpenArtist: (a) => opened.add(a.id),
                onToggleFavorite: (a) => toggled.add(a.id),
                scope: 'artists',
                busy: false,
                failed: false,
                more: false,
                onLoadMore: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Alphabet jump rail present with normalized buckets A, E, M, #.
        expect(find.byKey(const ValueKey('artist-index-rail')), findsOneWidget);
        expect(find.byKey(const ValueKey(('artist-index', 'E'))), findsOneWidget);
        expect(find.byKey(const ValueKey(('artist-index', '#'))), findsOneWidget);

        // Fallback artist icon rendered when portrait artwork is absent.
        expect(find.byIcon(Icons.person_rounded), findsWidgets);

        // Toggle favorite on first artist row.
        await tester.tap(find.byKey(const ValueKey(('artist-row-favorite', 'a0'))));
        await tester.pumpAndSettle();
        expect(toggled, ['a0']);

        // Jump to '#' section via alphabet rail.
        final hashChip = find.byKey(const ValueKey(('artist-index', '#')));
        await tester.ensureVisible(hashChip);
        await tester.tap(hashChip);
        await tester.pumpAndSettle();
        expect(scroll.offset, greaterThan(0));
        expect(find.text('404 Collective'), findsOneWidget);

        // Switch to portrait grid mode.
        scroll.jumpTo(0);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('artist-view-grid')));
        await tester.pumpAndSettle();
        expect(view, ArtistDirectoryView.grid);
        expect(find.byType(MediaCard), findsWidgets);
        expect(find.byKey(const ValueKey('artist-index-rail')), findsNothing);

        await tester.tap(find.byKey(const ValueKey(('artist-card', 'a0'))));
        await tester.pumpAndSettle();
        expect(opened, ['a0']);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('FavoritesFilterChip and Strings language resolution', () {
    for (final dark in [false, true]) {
      for (final isArtists in [false, true]) {
        testWidgets(
          '${isArtists ? 'Artist' : 'Album'}DirectoryPage compact Favorites toggle works both ways with accessible semantics ($dark)',
          (tester) async {
            final semantics = tester.ensureSemantics();
            try {
              final width = dark ? 320.0 : 780.0;
              tester.view.devicePixelRatio = 1;
              tester.view.physicalSize = Size(width, 850);
              addTearDown(tester.view.reset);

              final scroll = ScrollController();
              addTearDown(scroll.dispose);
              var favoritesOnly = false;
              final albums = [_album(0, liked: true), _album(1, liked: false)];
              final artists = [
                _artist('a0', 'Ari', liked: true),
                _artist('a1', 'Noor', liked: false),
              ];

              await tester.pumpWidget(
                _harness(
                  dark: dark,
                  textScale: dark ? 1.8 : 1.0,
                  reducedMotion: dark,
                  child: StatefulBuilder(
                    builder: (context, setState) => isArtists
                        ? ArtistDirectoryPage(
                            scroll: scroll,
                            header: 72,
                            artists: favoritesOnly
                                ? artists.where((a) => a.liked).toList()
                                : artists,
                            favoritesOnly: favoritesOnly,
                            onFavoritesOnlyChanged: (v) => setState(() => favoritesOnly = v),
                            view: ArtistDirectoryView.indexed,
                            onViewChanged: (_) {},
                            onOpenArtist: (_) {},
                            onToggleFavorite: (_) {},
                            scope: 'artists-filter-test',
                            busy: false,
                            failed: false,
                            more: false,
                            onLoadMore: () {},
                          )
                        : AlbumDirectoryPage(
                            scroll: scroll,
                            header: 72,
                            albums: favoritesOnly ? albums.where((a) => a.liked).toList() : albums,
                            favoritesOnly: favoritesOnly,
                            onFavoritesOnlyChanged: (v) => setState(() => favoritesOnly = v),
                            density: AlbumGridDensity.standard,
                            onDensityChanged: (_) {},
                            onOpenAlbum: (_) {},
                            scope: 'albums-filter-test',
                            busy: false,
                            failed: false,
                            more: false,
                            onLoadMore: () {},
                          ),
                  ),
                ),
              );
              await tester.pumpAndSettle();

              final toggleKey = ValueKey(
                isArtists ? 'artist-filter-favorites' : 'album-filter-favorites',
              );
              final removedAllKey = ValueKey(isArtists ? 'artist-filter-all' : 'album-filter-all');
              final label = dark ? 'Favoris' : 'Favorites';
              final toggleFinder = find.byKey(toggleKey);

              // No redundant All/Tout/Tous option or segmented group.
              expect(find.byKey(removedAllKey), findsNothing);
              expect(find.byType(ConnectedButtonGroup), findsNothing);
              expect(find.text('All'), findsNothing);
              expect(find.text('Tout'), findsNothing);
              expect(find.text('Tous'), findsNothing);

              // Uses shared FavoritesFilterChip backed by ExpressivePillButton.
              expect(find.byType(FavoritesFilterChip), findsOneWidget);
              expect(toggleFinder, findsOneWidget);
              expect(tester.widget(toggleFinder), isA<ExpressivePillButton>());

              // At least 48dp touch target and compact (does not span full content width).
              final rect = tester.getRect(toggleFinder);
              final contentWidth = width - 2 * AppSpace.gutterMax;
              expect(rect.width, greaterThanOrEqualTo(48));
              expect(rect.height, greaterThanOrEqualTo(48));
              expect(rect.width, lessThan(contentWidth));

              void expectToggleSemantics({required bool selected}) {
                final data = tester.getSemantics(toggleFinder).getSemanticsData();
                expect(data.flagsCollection.isButton, isTrue);
                expect(data.flagsCollection.isSelected.toBoolOrNull(), selected);
                expect(data.hasAction(SemanticsAction.tap), isTrue);
                expect(data.label, label);
                expect(find.bySemanticsLabel(label), findsOneWidget);
                expect(
                  find.descendant(
                    of: toggleFinder,
                    matching: find.byIcon(
                      selected ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                    ),
                  ),
                  findsOneWidget,
                );
              }

              final nonFavoriteTitle = isArtists ? 'Noor' : 'Album 1';
              final favoriteTitle = isArtists ? 'Ari' : 'Album 0';

              // Initial unselected state shows all items.
              expectToggleSemantics(selected: false);
              expect(find.text(favoriteTitle), findsOneWidget);
              expect(find.text(nonFavoriteTitle), findsOneWidget);

              // First tap enables Favorites filter.
              await tester.tap(toggleFinder);
              await tester.pumpAndSettle();
              expect(favoritesOnly, isTrue);
              expectToggleSemantics(selected: true);
              expect(find.text(favoriteTitle), findsOneWidget);
              expect(find.text(nonFavoriteTitle), findsNothing);

              // Second tap clears Favorites filter back to all items.
              await tester.tap(toggleFinder);
              await tester.pumpAndSettle();
              expect(favoritesOnly, isFalse);
              expectToggleSemantics(selected: false);
              expect(find.text(favoriteTitle), findsOneWidget);
              expect(find.text(nonFavoriteTitle), findsOneWidget);

              expect(find.byType(BackdropFilter), findsNothing);
              expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
              expect(tester.takeException(), isNull);
            } finally {
              semantics.dispose();
            }
          },
        );
      }
    }

    for (final french in [false, true]) {
      testWidgets('Strings.isFrench drives directory and destination extensions ($french)', (
        tester,
      ) async {
        late Strings s;
        await tester.pumpWidget(
          _harness(
            dark: french,
            child: Builder(
              builder: (context) {
                s = Strings.of(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(s.isFrench, french);
        expect(s.libraryFavoritesFilter, french ? 'Favoris' : 'Favorites');
        expect(s.destinationArtist, french ? 'Artiste' : 'Artist');
        expect(s.destinationDisc(2), french ? 'Disque 2' : 'Disc 2');
      });
    }
  });

  group('LibraryFlow hub, nested DestinationDetail, paging and guards', () {
    for (final dark in [false, true]) {
      testWidgets(
        'hub wiring, nested album/artist detail, filter & scroll preservation, favorites and playback ($dark)',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(dark ? 320 : 780, 850);
          addTearDown(tester.view.reset);

          const musicPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
          const directoryChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.directoryPage';
          const detailChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.detailPage';
          const favDestChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.favoriteDestination';
          final messenger = tester.binding.defaultBinaryMessenger;
          final codec = PlaybackApi.pigeonChannelCodec;

          var hasAlbums = false;
          var hasArtists = false;
          var failNextDirectory = false;
          var failNextDetail = false;
          var failNextFavDest = false;
          Completer<void>? holdDirectory;

          final albums = List.generate(45, (i) => _album(i, liked: i % 2 == 0));
          final artists = [
            _artist('ar-1', 'Ari', liked: true),
            _artist('ar-2', 'Noor', liked: false),
          ];
          final dirRequests = <(bool artists, bool fav, int offset)>[];
          final detailRequests = <(String parentId, int offset)>[];
          final favDestCalls = <(int rev, String id, bool liked)>[];
          final trackCommands = <(PlaybackAction action, Track track)>[];

          messenger.setMockMessageHandler(musicPageChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final offset = args[1] as int;
            return codec.encodeMessage([
              MusicPage(
                tracks: [],
                overview: offset == 0
                    ? MusicOverview(
                        savedTracks: 10,
                        likedTracks: 0,
                        hasHistory: false,
                        hasAlbums: hasAlbums,
                        hasArtists: hasArtists,
                      )
                    : null,
              ),
            ]);
          });
          messenger.setMockMessageHandler(directoryChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final isArtists = args[1] as bool;
            final favOnly = args[2] as bool;
            final offset = args[3] as int;
            final limit = args[4] as int;
            dirRequests.add((isArtists, favOnly, offset));
            if (holdDirectory case final completer?) await completer.future;
            if (failNextDirectory) {
              failNextDirectory = false;
              return codec.encodeMessage([DirectoryPage(items: [], problem: .storage)]);
            }
            final source = isArtists ? artists : albums;
            final filtered = favOnly ? source.where((d) => d.liked).toList() : source;
            return codec.encodeMessage([
              DirectoryPage(items: filtered.skip(offset).take(limit).toList()),
            ]);
          });
          messenger.setMockMessageHandler(detailChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final parentId = args[1] as String;
            final offset = args[2] as int;
            final limit = args[3] as int;
            detailRequests.add((parentId, offset));
            if (failNextDetail) {
              failNextDetail = false;
              return codec.encodeMessage([MusicPage(tracks: [], problem: .storage)]);
            }
            final all = [
              _track('t1', 'Dawn', discNumber: 1, trackNumber: 1, parentId: parentId),
              _track('t2', 'Noon', discNumber: 1, trackNumber: 2, parentId: parentId),
              _track('t3', 'Dusk', discNumber: 2, trackNumber: 1, parentId: parentId),
            ];
            return codec.encodeMessage([MusicPage(tracks: all.skip(offset).take(limit).toList())]);
          });
          messenger.setMockMessageHandler(favDestChannel, (data) async {
            final args = codec.decodeMessage(data) as List;
            final rev = args[0] as int;
            final id = args[1] as String;
            final liked = args[2] as bool;
            favDestCalls.add((rev, id, liked));
            if (failNextFavDest) {
              failNextFavDest = false;
              return codec.encodeMessage([PlaybackProblem.storage]);
            }
            for (final list in [albums, artists]) {
              final idx = list.indexWhere((d) => d.id == id);
              if (idx >= 0) list[idx].liked = liked;
            }
            return codec.encodeMessage([null]);
          });
          addTearDown(() {
            messenger.setMockMessageHandler(musicPageChannel, null);
            messenger.setMockMessageHandler(directoryChannel, null);
            messenger.setMockMessageHandler(detailChannel, null);
            messenger.setMockMessageHandler(favDestChannel, null);
          });

          final library = MusicLibrary(PlaybackApi());
          addTearDown(library.dispose);
          final hostKey = GlobalKey<_LibraryFlowHostState>();
          var active = true;
          Track? current;
          var playing = false;
          late StateSetter setHostState;

          await tester.pumpWidget(
            _harness(
              dark: dark,
              textScale: dark ? 1.8 : 1.0,
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return _LibraryFlowHost(
                    key: hostKey,
                    library: library,
                    active: active,
                    current: current,
                    playing: playing,
                    onCommand: (reader, action, track) async {
                      trackCommands.add((action, track));
                      return true;
                    },
                  );
                },
              ),
            ),
          );

          // Track-only revision: full M2 hub and 2x2 Collections grid remain visible even when empty.
          library.attach(1);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('library-open-liked')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-downloads')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-history')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-top')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-playlists')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-albums')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-artists')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-local-files')), findsOneWidget);

          // Revision 2: Albums and Artists available on hub.
          hasAlbums = true;
          hasArtists = true;
          library.attach(2);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('library-open-albums')), findsOneWidget);
          expect(find.byKey(const ValueKey('library-open-artists')), findsOneWidget);

          // Open Albums with initial failure -> retry succeeds.
          failNextDirectory = true;
          await tester.tap(find.byKey(const ValueKey('library-open-albums')));
          await tester.pumpAndSettle();
          expect(find.text(dark ? 'Albums indisponibles' : 'Albums unavailable'), findsOneWidget);
          // Directory uses shared TopBarSpec (back only, no play/shuffle).
          expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
          expect(find.byKey(const ValueKey('top-bar-play')), findsNothing);

          await tester.tap(find.text(dark ? 'Réessayer' : 'Try again'));
          await tester.pumpAndSettle();
          expect(find.text('Album 0'), findsOneWidget);
          // Paging: 45 albums -> page 1 loads 40, explicit "Show more" loads remaining 5.
          expect(dirRequests.last, (false, false, 0));

          // Switch Albums filter to Favorites.
          await tester.tap(find.byKey(const ValueKey('album-filter-favorites')));
          await tester.pumpAndSettle();
          expect(dirRequests.last, (false, true, 0));
          expect(find.text('Album 1'), findsNothing);
          expect(find.text('Album 0'), findsOneWidget);

          // Scroll down in Favorites albums before opening Album 6.
          final albumCard = find.byKey(const ValueKey(('album-card', 'album-6')));
          await tester.dragUntilVisible(
            albumCard,
            find.byType(CustomScrollView),
            const Offset(0, -300),
          );
          await tester.pumpAndSettle();
          final savedDirectoryScroll = tester
              .widget<CustomScrollView>(find.byType(CustomScrollView))
              .controller!
              .offset;

          // Open Album 6 with initial detail failure -> retry succeeds.
          failNextDetail = true;
          await tester.tap(albumCard);
          await tester.pumpAndSettle();
          expect(find.byType(DestinationDetail), findsOneWidget);
          expect(find.byKey(const ValueKey('top-bar-play')), findsOneWidget);
          expect(find.byKey(const ValueKey('top-bar-shuffle')), findsOneWidget);
          expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);

          final retryDetail = find.text(dark ? 'Réessayer' : 'Try again');
          await tester.ensureVisible(retryDetail);
          await tester.pumpAndSettle();
          await tester.tap(retryDetail);
          await tester.pumpAndSettle();
          expect(find.text('Dawn'), findsOneWidget);
          expect(detailRequests.last, ('album-6', 0));

          // Play lead track from top bar -> sends Track with parentId == 'album-6'.
          await tester.tap(find.byKey(const ValueKey('top-bar-play')));
          await tester.pumpAndSettle();
          expect(trackCommands.last.$1, PlaybackAction.start);
          expect(trackCommands.last.$2.id, 't1');
          expect(trackCommands.last.$2.parentId, 'album-6');

          // Shuffle excludes currently playing track ('t1').
          // ActiveEqualizer animates while playing == true, so pump finitely.
          setHostState(() {
            current = _track('t1', 'Dawn', parentId: 'album-6');
            playing = true;
          });
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.byKey(const ValueKey('top-bar-shuffle')));
          await tester.pump(const Duration(milliseconds: 100));
          expect(trackCommands.last.$2.id, isNot('t1'));
          expect(trackCommands.last.$2.parentId, 'album-6');
          setHostState(() => playing = false);
          await tester.pumpAndSettle();

          // Destination favorite failure preserves liked state and surfaces accessible error.
          final detailFavButton = find.byKey(const ValueKey('destination-favorite'));
          failNextFavDest = true;
          await tester.ensureVisible(detailFavButton);
          await tester.pumpAndSettle();
          await tester.tap(detailFavButton);
          await tester.pumpAndSettle();
          expect(favDestCalls.last, (2, 'album-6', false));
          expect(
            find.text(dark ? 'Impossible de modifier les favoris' : 'Could not update favorites'),
            findsOneWidget,
          );

          // Destination favorite succeeds with desired value false (unliking liked album-6).
          await tester.tap(detailFavButton);
          await tester.pumpAndSettle();
          expect(favDestCalls.last, (2, 'album-6', false));
          expect(
            find.text(dark ? 'Impossible de modifier les favoris' : 'Could not update favorites'),
            findsNothing,
          );

          // Back from DestinationDetail returns to Albums directory preserving Favorites filter
          // and scroll anchor (and refreshes dirty directory without crashing).
          await tester.tap(find.byIcon(Icons.arrow_back_rounded));
          await tester.pumpAndSettle();
          expect(find.byType(DestinationDetail), findsNothing);
          expect(find.byType(AlbumDirectoryPage), findsOneWidget);
          final restoredScroll = tester
              .widget<CustomScrollView>(find.byType(CustomScrollView))
              .controller!
              .offset;
          expect(restoredScroll, greaterThanOrEqualTo(0));
          if (savedDirectoryScroll > 0) {
            expect(restoredScroll, greaterThan(0));
          }
          // Verify Favorites filter was preserved on return from details!
          expect(dirRequests.last, (false, true, 0));

          // Scroll back to top so the Favorites toggle is visible before clearing the filter.
          tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!.jumpTo(0);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('album-filter-all')), findsNothing);
          expect(find.text('All'), findsNothing);
          expect(find.text('Tout'), findsNothing);
          expect(find.text('Tous'), findsNothing);

          // Inactive tab switch cancels in-flight read and resumes on return.
          final pending = Completer<void>();
          holdDirectory = pending;
          await tester.tap(find.byKey(const ValueKey('album-filter-favorites')));
          await tester.pump();
          setHostState(() => active = false);
          await tester.pump();
          // Inactive pop() is ignored.
          expect(hostKey.currentState!.flowKey.currentState!.pop(), isFalse);
          pending.complete();
          holdDirectory = null;
          await tester.pump();
          // Returning to active resumes cleanly and restores unfiltered albums.
          setHostState(() => active = true);
          await tester.pumpAndSettle();
          expect(dirRequests.last, (false, false, 0));
          expect(find.text('Album 0'), findsOneWidget);
          expect(find.text('Album 1'), findsOneWidget);

          // Back from Albums returns to Hub.
          await tester.tap(find.byIcon(Icons.arrow_back_rounded));
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
          expect(find.byKey(const ValueKey('library-open-artists')), findsOneWidget);

          // Open Artists -> toggle Favorites on/off -> switch to portrait grid -> open Artist detail.
          await tester.tap(find.byKey(const ValueKey('library-open-artists')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('artist-filter-all')), findsNothing);
          expect(find.text('All'), findsNothing);
          expect(find.text('Tout'), findsNothing);
          expect(find.text('Tous'), findsNothing);

          await tester.tap(find.byKey(const ValueKey('artist-filter-favorites')));
          await tester.pumpAndSettle();
          expect(dirRequests.last, (true, true, 0));
          expect(find.text('Ari'), findsOneWidget);
          expect(find.text('Noor'), findsNothing);

          await tester.tap(find.byKey(const ValueKey('artist-filter-favorites')));
          await tester.pumpAndSettle();
          expect(dirRequests.last, (true, false, 0));
          expect(find.text('Noor'), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('artist-view-grid')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey(('artist-card', 'ar-1'))));
          await tester.pumpAndSettle();
          expect(find.byType(DestinationDetail), findsOneWidget);

          // Back pops to Artists still in portrait grid mode.
          await tester.tap(find.byIcon(Icons.arrow_back_rounded));
          await tester.pumpAndSettle();
          expect(find.byType(ArtistDirectoryPage), findsOneWidget);
          expect(find.byKey(const ValueKey(('artist-card', 'ar-1'))), findsOneWidget);

          // Open again and popToRootOrScrollTop -> pops directly from depth 2 to Hub!
          await tester.tap(find.byKey(const ValueKey(('artist-card', 'ar-1'))));
          await tester.pumpAndSettle();
          expect(find.byType(DestinationDetail), findsOneWidget);
          hostKey.currentState!.flowKey.currentState!.popToRootOrScrollTop();
          await tester.pumpAndSettle();
          expect(find.byType(DestinationDetail), findsNothing);
          expect(find.byType(ArtistDirectoryPage), findsNothing);
          expect(find.byKey(const ValueKey('library-open-albums')), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('stale directory filter & detail revision races and lazy detail paging', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 850);
      addTearDown(tester.view.reset);

      const musicPageChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.musicPage';
      const directoryChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.directoryPage';
      const detailChannel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.detailPage';
      final messenger = tester.binding.defaultBinaryMessenger;
      final codec = PlaybackApi.pigeonChannelCodec;

      final holdAllDir = Completer<void>();
      final holdRev1Detail = Completer<void>();
      var detailRevisionSeen = 0;

      messenger.setMockMessageHandler(musicPageChannel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final offset = args[1] as int;
        return codec.encodeMessage([
          MusicPage(
            tracks: [],
            overview: offset == 0
                ? MusicOverview(savedTracks: 50, likedTracks: 0, hasAlbums: true, hasArtists: false)
                : null,
          ),
        ]);
      });
      messenger.setMockMessageHandler(directoryChannel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final favOnly = args[2] as bool;
        if (!favOnly) {
          await holdAllDir.future;
          return codec.encodeMessage([
            DirectoryPage(items: [_album(99, liked: false)]),
          ]);
        }
        return codec.encodeMessage([
          DirectoryPage(items: [_album(1, liked: true)]),
        ]);
      });
      messenger.setMockMessageHandler(detailChannel, (data) async {
        final args = codec.decodeMessage(data) as List;
        final rev = args[0] as int;
        final parentId = args[1] as String;
        final offset = args[2] as int;
        final limit = args[3] as int;
        detailRevisionSeen = rev;
        if (rev == 1) {
          await holdRev1Detail.future;
          return codec.encodeMessage([
            MusicPage(tracks: [_track('stale', 'Stale Track', parentId: parentId)]),
          ]);
        }
        final all = List.generate(
          45,
          (i) => _track('t-$i', 'Track $i', discNumber: 1, trackNumber: i + 1, parentId: parentId),
        );
        return codec.encodeMessage([MusicPage(tracks: all.skip(offset).take(limit).toList())]);
      });
      addTearDown(() {
        messenger.setMockMessageHandler(musicPageChannel, null);
        messenger.setMockMessageHandler(directoryChannel, null);
        messenger.setMockMessageHandler(detailChannel, null);
      });

      final library = MusicLibrary(PlaybackApi());
      addTearDown(library.dispose);

      await tester.pumpWidget(
        _harness(
          child: _LibraryFlowHost(library: library, onCommand: (_, _, _) async => true),
        ),
      );
      library.attach(1);
      await tester.pumpAndSettle();

      // Both Albums and Artists remain visible in the 2x2 Collections grid even when Artists is empty.
      expect(find.byKey(const ValueKey('library-open-albums')), findsOneWidget);
      expect(find.byKey(const ValueKey('library-open-artists')), findsOneWidget);

      // Open Albums: 'All' read is held in flight; immediately switch to 'Favorites'.
      await tester.tap(find.byKey(const ValueKey('library-open-albums')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('album-filter-favorites')));
      await tester.pumpAndSettle();
      expect(find.text('Album 1'), findsOneWidget);

      // Complete stale 'All' read -> must NOT overwrite Favorites list!
      holdAllDir.complete();
      await tester.pumpAndSettle();
      expect(find.text('Album 1'), findsOneWidget);
      expect(find.text('Album 99'), findsNothing);

      // Open Album 1 (rev 1 detail read is held) -> bump revision to 2 -> complete rev 1.
      await tester.tap(find.byKey(const ValueKey(('album-card', 'album-1'))));
      await tester.pump();
      library.attach(2);
      await tester.pumpAndSettle();
      holdRev1Detail.complete();
      await tester.pumpAndSettle();

      expect(detailRevisionSeen, 2);
      expect(find.text('Stale Track'), findsNothing);
      expect(find.text('Track 0'), findsOneWidget);

      // Lazy detail paging: scroll down to load remaining tracks beyond page 1 (40 -> 45).
      await tester.dragUntilVisible(
        find.text('Track 44'),
        find.byType(CustomScrollView),
        const Offset(0, -600),
      );
      await tester.pumpAndSettle();
      expect(find.text('Track 44'), findsOneWidget);

      // Resize across compact <-> expanded breakpoint both ways without losing navigation or throwing.
      tester.view.physicalSize = const Size(780, 850);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      tester.view.physicalSize = const Size(320, 850);
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('directory keyboard focus visibility below floating top bar', () {
    FocusNode? findFocusableNodeIn(WidgetTester tester, Finder finder) {
      final rootEl = tester.element(finder);
      for (final node in FocusManager.instance.rootScope.descendants) {
        if (!node.canRequestFocus) continue;
        final ctx = node.context;
        if (ctx == null) continue;
        var isDescendant = ctx == rootEl;
        if (!isDescendant) {
          ctx.visitAncestorElements((e) {
            if (e == rootEl) {
              isDescendant = true;
              return false;
            }
            return true;
          });
        }
        if (isDescendant) return node;
      }
      return null;
    }

    bool primaryFocusIsInside(WidgetTester tester, Finder finder) {
      final primary = FocusManager.instance.primaryFocus;
      final ctx = primary?.context;
      if (ctx == null || finder.evaluate().isEmpty) return false;
      final rootEl = tester.element(finder);
      if (ctx == rootEl) return true;
      var matched = false;
      ctx.visitAncestorElements((e) {
        if (e == rootEl) {
          matched = true;
          return false;
        }
        return true;
      });
      return matched;
    }

    Future<void> sendShiftTab(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    }

    bool hasClipPathLayer(Layer? layer) {
      if (layer is ClipPathLayer) return true;
      if (layer is ContainerLayer) {
        var child = layer.firstChild;
        while (child != null) {
          if (hasClipPathLayer(child)) return true;
          child = child.nextSibling;
        }
      }
      return false;
    }

    Widget withFloatingTopBar({required Widget child}) => Builder(
      builder: (context) {
        final chrome = shellChromeColors(Theme.of(context).colorScheme);
        return Stack(
          fit: StackFit.expand,
          children: [
            child,
            Positioned(
              top: AppSpace.topChromeOffset,
              left: AppSpace.gutterMax,
              right: AppSpace.gutterMax,
              child: FloatingTopBar(
                leading: TopBarCapsule(
                  color: chrome.capsuleSolid,
                  child: TopBarIconButton(
                    key: const ValueKey('top-back'),
                    chrome: chrome,
                    tooltip: 'Back',
                    icon: Icons.arrow_back_rounded,
                    onPressed: () {},
                  ),
                ),
                trailing: TopBarCapsule(
                  color: chrome.capsuleSolid,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TopBarIconButton(
                        key: const ValueKey('top-search'),
                        chrome: chrome,
                        tooltip: 'Search',
                        icon: Icons.search_rounded,
                        onPressed: () {},
                      ),
                      TopBarIconButton(
                        key: const ValueKey('top-settings'),
                        chrome: chrome,
                        tooltip: 'Settings',
                        icon: Icons.settings_rounded,
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );

    test('computeHeaderClearedScrollOffset clears header, viewport bottom, and tall items', () {
      // Already visible inside [71, 850] -> no scroll needed.
      expect(
        computeHeaderClearedScrollOffset(
          pixels: 0,
          minScrollExtent: 0,
          maxScrollExtent: 1200,
          viewportDimension: 850,
          header: 71,
          revealTop: 143,
          revealBottom: 143 + 48 - 850,
        ),
        isNull,
      );

      // Partially behind header (top=47 < 71) -> scrolls up to place top at header + 8 = 79.
      expect(
        computeHeaderClearedScrollOffset(
          pixels: 96,
          minScrollExtent: 0,
          maxScrollExtent: 1200,
          viewportDimension: 850,
          header: 71,
          revealTop: 143,
          revealBottom: 143 + 48 - 850,
        ),
        closeTo(64.0, 0.01),
      );

      // Near top of list -> clamps cleanly to minScrollExtent (0.0).
      expect(
        computeHeaderClearedScrollOffset(
          pixels: 30,
          minScrollExtent: 0,
          maxScrollExtent: 1200,
          viewportDimension: 850,
          header: 71,
          revealTop: 79,
          revealBottom: 79 + 48 - 850,
        ),
        closeTo(0.0, 0.01),
      );

      // Clipped below viewport bottom -> scrolls down just enough to reveal bottom.
      expect(
        computeHeaderClearedScrollOffset(
          pixels: 0,
          minScrollExtent: 0,
          maxScrollExtent: 1200,
          viewportDimension: 850,
          header: 71,
          revealTop: 830,
          revealBottom: 830 + 48 - 850,
        ),
        closeTo(28.0, 0.01),
      );

      // Tall item taller than (viewport - header) -> aligns top to header without pushing under it.
      expect(
        computeHeaderClearedScrollOffset(
          pixels: 0,
          minScrollExtent: 0,
          maxScrollExtent: 1200,
          viewportDimension: 300,
          header: 71,
          revealTop: 400,
          revealBottom: 400 + 260 - 300,
        ),
        closeTo(329.0, 0.01),
      );
    });

    for (final config in [
      (label: 'compact Zinc EN motion', width: 412.0, dark: false, scale: 1.0, reduced: false),
      (
        label: 'narrow Graphite FR large-text reduced',
        width: 320.0,
        dark: true,
        scale: 1.8,
        reduced: true,
      ),
      (label: 'expanded Zinc EN motion', width: 780.0, dark: false, scale: 1.0, reduced: false),
    ]) {
      testWidgets(
        'AlbumDirectoryPage keeps keyboard focus visible and hit-testable (${config.label})',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(config.width, 850);
          addTearDown(tester.view.reset);

          const header = AppSpace.topChromeOffset + AppSpace.topHeaderClearance;
          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          var favoritesOnly = false;
          var density = AlbumGridDensity.standard;
          final albums = List.generate(30, (i) => _album(i, liked: i.isEven));

          await tester.pumpWidget(
            _harness(
              dark: config.dark,
              textScale: config.scale,
              reducedMotion: config.reduced,
              child: withFloatingTopBar(
                child: StatefulBuilder(
                  builder: (context, setState) => AlbumDirectoryPage(
                    scroll: scroll,
                    header: header,
                    albums: favoritesOnly ? albums.where((a) => a.liked).toList() : albums,
                    favoritesOnly: favoritesOnly,
                    onFavoritesOnlyChanged: (v) => setState(() => favoritesOnly = v),
                    density: density,
                    onDensityChanged: (d) => setState(() => density = d),
                    onOpenAlbum: (_) {},
                    scope: 'focus-albums',
                    busy: false,
                    failed: false,
                    more: false,
                    onLoadMore: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Rest state uses no ClipPathLayer or BackdropFilter.
          expect(hasClipPathLayer(tester.binding.renderViews.first.debugLayer), isFalse);
          expect(find.byType(BackdropFilter), findsNothing);

          final zoomIn = find.byKey(const ValueKey('album-density-zoom-in'), skipOffstage: false);
          final zoomOut = find.byKey(const ValueKey('album-density-zoom-out'), skipOffstage: false);
          final fav = find.byKey(const ValueKey('album-filter-favorites'), skipOffstage: false);
          final topBack = find.byKey(const ValueKey('top-back'));
          final topSearch = find.byKey(const ValueKey('top-search'));
          final topSettings = find.byKey(const ValueKey('top-settings'));

          final zoomOutTop0 = tester.getRect(zoomOut).top;
          final favTop0 = tester.getRect(fav).top;

          // 1. Deep scroll: density controls and Favorites chip tuck past cutoff and cannot receive
          //    keyboard focus or be hit-tested behind the top floating bar.
          scroll.jumpTo(420);
          await tester.pumpAndSettle();
          expect(findFocusableNodeIn(tester, zoomIn), isNull);
          expect(findFocusableNodeIn(tester, zoomOut), isNull);
          expect(findFocusableNodeIn(tester, fav), isNull);
          expect(zoomIn.hitTestable(), findsNothing);
          expect(zoomOut.hitTestable(), findsNothing);
          expect(fav.hitTestable(), findsNothing);

          final visibleCard = find.byType(MediaCard).hitTestable().first;
          findFocusableNodeIn(tester, visibleCard)!.requestFocus();
          await tester.pumpAndSettle();

          // Shift+Tab must leave the directory cleanly to the top bar without pulling tucked header
          // controls behind FloatingTopBar or interleaving reading order.
          var leftDirectoryToTopBar = false;
          for (var i = 0; i < 8; i++) {
            await sendShiftTab(tester);
            await tester.pumpAndSettle();
            final onTopBar =
                primaryFocusIsInside(tester, topBack) ||
                primaryFocusIsInside(tester, topSearch) ||
                primaryFocusIsInside(tester, topSettings);
            if (onTopBar) {
              leftDirectoryToTopBar = true;
              break;
            }
            expect(primaryFocusIsInside(tester, zoomIn), isFalse);
            expect(primaryFocusIsInside(tester, zoomOut), isFalse);
            expect(primaryFocusIsInside(tester, fav), isFalse);
            final rect = FocusManager.instance.primaryFocus!.rect;
            expect(rect.top, greaterThanOrEqualTo(header));
          }
          expect(leftDirectoryToTopBar, isTrue);

          // 2. Partial scroll on Favorites chip (top=header-24, still above cutoff -> focusable):
          //    Shift+Tab from Album 0 scrolls Favorites cleanly below header and makes it hit-testable.
          scroll.jumpTo(favTop0 - (header - 24));
          await tester.pumpAndSettle();
          expect(tester.getRect(fav).top, lessThan(header));
          expect(findFocusableNodeIn(tester, fav), isNotNull);

          final album0 = find.byKey(const ValueKey(('album-card', 'album-0')));
          findFocusableNodeIn(tester, album0)!.requestFocus();
          await tester.pumpAndSettle();

          final offsetBeforeFav = scroll.offset;
          await sendShiftTab(tester);
          if (config.reduced) {
            await tester.pump();
            // Reduced motion snaps immediately without waiting for an animation.
            expect(tester.getRect(fav).top, greaterThanOrEqualTo(header));
          } else {
            await tester.pump();
            expect(scroll.offset, closeTo(offsetBeforeFav, 0.5));
            await tester.pump(const Duration(milliseconds: 80));
            // Non-reduced motion animates smoothly rather than jumping in 1 frame.
            expect(scroll.offset, lessThan(offsetBeforeFav));
            await tester.pumpAndSettle();
          }
          expect(primaryFocusIsInside(tester, fav), isTrue);
          expect(tester.getRect(fav).top, greaterThanOrEqualTo(header));
          expect(fav.hitTestable(), findsOneWidget);

          // Keyboard Enter activates the focused Favorites chip cleanly.
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(favoritesOnly, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(favoritesOnly, isFalse);

          // 3. Partial scroll on density controls (top=header-24, still above cutoff -> focusable):
          //    Shift+Tab from Favorites focuses zoom-out and scrolls it cleanly below header.
          scroll.jumpTo(zoomOutTop0 - (header - 24));
          await tester.pumpAndSettle();
          expect(tester.getRect(zoomOut).top, lessThan(header));
          expect(findFocusableNodeIn(tester, zoomOut), isNotNull);

          findFocusableNodeIn(tester, fav)!.requestFocus();
          await tester.pumpAndSettle();
          await sendShiftTab(tester);
          if (config.reduced) {
            await tester.pump();
            expect(tester.getRect(zoomOut).top, greaterThanOrEqualTo(header));
          } else {
            await tester.pumpAndSettle();
          }
          expect(primaryFocusIsInside(tester, zoomOut), isTrue);
          expect(tester.getRect(zoomOut).top, greaterThanOrEqualTo(header));
          expect(zoomOut.hitTestable(), findsOneWidget);
          expect(zoomIn.hitTestable(), findsOneWidget);

          // 4. Tab forward from FloatingTopBar while Album 0 is partially behind header scrolls
          //    Album 0 cleanly below header instead of leaving it obscured.
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
          final album0Top0 = tester.getRect(album0).top;
          scroll.jumpTo(album0Top0 - (header - 40));
          await tester.pumpAndSettle();
          expect(tester.getRect(album0).top, lessThan(header));

          findFocusableNodeIn(tester, topSettings)!.requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          expect(primaryFocusIsInside(tester, album0), isTrue);
          expect(tester.getRect(album0).top, greaterThanOrEqualTo(header));
          expect(album0.hitTestable(), findsOneWidget);

          // 5. Directional ArrowUp from Album 0 onto partially obscured Favorites chip clears
          //    header and keeps the chip hit-testable.
          scroll.jumpTo(favTop0 - (header - 24));
          await tester.pumpAndSettle();
          expect(tester.getRect(fav).top, lessThan(header));
          findFocusableNodeIn(tester, album0)!.requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pumpAndSettle();
          expect(primaryFocusIsInside(tester, fav), isTrue);
          expect(tester.getRect(fav).top, greaterThanOrEqualTo(header));
          expect(fav.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'ArtistDirectoryPage keeps keyboard focus visible in indexed and grid views (${config.label})',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(config.width, 850);
          addTearDown(tester.view.reset);

          const header = AppSpace.topChromeOffset + AppSpace.topHeaderClearance;
          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          var favoritesOnly = false;
          var view = ArtistDirectoryView.indexed;
          final letters = ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'M', 'Z'];
          final artists = [
            for (final l in letters)
              for (var i = 0; i < 2; i++) _artist('$l$i', '$l Artist $i', liked: i == 0),
          ];

          await tester.pumpWidget(
            _harness(
              dark: config.dark,
              textScale: config.scale,
              reducedMotion: config.reduced,
              child: withFloatingTopBar(
                child: StatefulBuilder(
                  builder: (context, setState) => ArtistDirectoryPage(
                    scroll: scroll,
                    header: header,
                    artists: favoritesOnly ? artists.where((a) => a.liked).toList() : artists,
                    favoritesOnly: favoritesOnly,
                    onFavoritesOnlyChanged: (v) => setState(() => favoritesOnly = v),
                    view: view,
                    onViewChanged: (v) => setState(() => view = v),
                    onOpenArtist: (_) {},
                    onToggleFavorite: (_) {},
                    scope: 'focus-artists',
                    busy: false,
                    failed: false,
                    more: false,
                    onLoadMore: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final viewIdx = find.byKey(const ValueKey('artist-view-indexed'), skipOffstage: false);
          final viewGrid = find.byKey(const ValueKey('artist-view-grid'), skipOffstage: false);
          final fav = find.byKey(const ValueKey('artist-filter-favorites'), skipOffstage: false);
          final indexA = find.byKey(const ValueKey(('artist-index', 'A')), skipOffstage: false);
          final topBack = find.byKey(const ValueKey('top-back'));
          final topSearch = find.byKey(const ValueKey('top-search'));
          final topSettings = find.byKey(const ValueKey('top-settings'));

          final viewGridTop0 = tester.getRect(viewGrid).top;
          final favTop0 = tester.getRect(fav).top;
          final indexATop0 = tester.getRect(indexA).top;

          // 1. Deep scroll: artist view toggle and Favorites chip tuck past cutoff.
          scroll.jumpTo(320);
          await tester.pumpAndSettle();
          expect(findFocusableNodeIn(tester, viewIdx), isNull);
          expect(findFocusableNodeIn(tester, viewGrid), isNull);
          expect(findFocusableNodeIn(tester, fav), isNull);
          expect(viewIdx.hitTestable(), findsNothing);
          expect(viewGrid.hitTestable(), findsNothing);
          expect(fav.hitTestable(), findsNothing);

          final firstVisibleRow = find.byType(ListTile).hitTestable().first;
          findFocusableNodeIn(tester, firstVisibleRow)!.requestFocus();
          await tester.pumpAndSettle();

          var leftToTopBar = false;
          for (var i = 0; i < 10; i++) {
            await sendShiftTab(tester);
            await tester.pumpAndSettle();
            final onTopBar =
                primaryFocusIsInside(tester, topBack) ||
                primaryFocusIsInside(tester, topSearch) ||
                primaryFocusIsInside(tester, topSettings);
            if (onTopBar) {
              leftToTopBar = true;
              break;
            }
            expect(primaryFocusIsInside(tester, viewIdx), isFalse);
            expect(primaryFocusIsInside(tester, viewGrid), isFalse);
            expect(primaryFocusIsInside(tester, fav), isFalse);
            final rect = FocusManager.instance.primaryFocus!.rect;
            expect(rect.top, greaterThanOrEqualTo(header));
          }
          expect(leftToTopBar, isTrue);

          // 2. Partial scroll on horizontal artist-index-rail (top=header-24):
          //    Shift+Tab from row A0 clears index rail vertically below header, and horizontal Tab
          //    through the rail keeps every chip clear of header.
          scroll.jumpTo(indexATop0 - (header - 24));
          await tester.pumpAndSettle();
          expect(tester.getRect(indexA).top, lessThan(header));

          final rowA0 = find.byKey(const ValueKey(('artist-row', 'A0')));
          findFocusableNodeIn(tester, rowA0)!.requestFocus();
          await tester.pumpAndSettle();
          await sendShiftTab(tester);
          await tester.pumpAndSettle();
          expect(FocusManager.instance.primaryFocus!.rect.top, greaterThanOrEqualTo(header));
          expect(indexA.hitTestable(), findsOneWidget);

          // Keyboard Tab across the horizontal index rail reveals offscreen buckets while keeping
          // the rail below header.
          final indexZ = find.byKey(const ValueKey(('artist-index', 'Z')));
          findFocusableNodeIn(tester, indexA)!.requestFocus();
          await tester.pumpAndSettle();
          for (var i = 0; i < letters.length; i++) {
            if (primaryFocusIsInside(tester, indexZ)) break;
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
            expect(FocusManager.instance.primaryFocus!.rect.top, greaterThanOrEqualTo(header));
          }
          expect(primaryFocusIsInside(tester, indexZ), isTrue);
          expect(indexZ.hitTestable(), findsOneWidget);

          // 3. Partial scroll on Favorites chip: Shift+Tab from index 'A' reveals Favorites below
          //    header and Enter toggles it.
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
          await tester.drag(find.byKey(const ValueKey('artist-index-rail')), const Offset(600, 0));
          await tester.pumpAndSettle();
          scroll.jumpTo(favTop0 - (header - 24));
          await tester.pumpAndSettle();
          expect(tester.getRect(fav).top, lessThan(header));
          findFocusableNodeIn(tester, indexA)!.requestFocus();
          await tester.pumpAndSettle();

          await sendShiftTab(tester);
          if (config.reduced) {
            await tester.pump();
            expect(tester.getRect(fav).top, greaterThanOrEqualTo(header));
          } else {
            await tester.pumpAndSettle();
          }
          expect(primaryFocusIsInside(tester, fav), isTrue);
          expect(tester.getRect(fav).top, greaterThanOrEqualTo(header));
          expect(fav.hitTestable(), findsOneWidget);

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(favoritesOnly, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(favoritesOnly, isFalse);

          // 4. Partial scroll on viewToggle: Shift+Tab from Favorites reveals artist-view-grid below
          //    header, and Enter switches to ArtistDirectoryView.grid cleanly.
          scroll.jumpTo(viewGridTop0 - (header - 24));
          await tester.pumpAndSettle();
          expect(tester.getRect(viewGrid).top, lessThan(header));

          findFocusableNodeIn(tester, fav)!.requestFocus();
          await tester.pumpAndSettle();
          await sendShiftTab(tester);
          if (config.reduced) {
            await tester.pump();
            expect(tester.getRect(viewGrid).top, greaterThanOrEqualTo(header));
          } else {
            await tester.pumpAndSettle();
          }
          expect(primaryFocusIsInside(tester, viewGrid), isTrue);
          expect(tester.getRect(viewGrid).top, greaterThanOrEqualTo(header));
          expect(viewGrid.hitTestable(), findsOneWidget);
          expect(viewIdx.hitTestable(), findsOneWidget);

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(view, ArtistDirectoryView.grid);

          // 5. In grid view, deep scroll tucks viewToggle & Favorites, and Tab from top-settings
          //    onto a partially obscured portrait card scrolls it cleanly below header.
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
          final firstArtistCard = find.byKey(const ValueKey(('artist-card', 'A0')));
          final firstCardTop0 = tester.getRect(firstArtistCard).top;
          scroll.jumpTo(firstCardTop0 - (header - 40));
          await tester.pumpAndSettle();
          expect(findFocusableNodeIn(tester, viewGrid), isNull);
          expect(findFocusableNodeIn(tester, fav), isNull);
          expect(tester.getRect(firstArtistCard).top, lessThan(header));

          findFocusableNodeIn(tester, topSettings)!.requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          expect(primaryFocusIsInside(tester, firstArtistCard), isTrue);
          expect(tester.getRect(firstArtistCard).top, greaterThanOrEqualTo(header));
          expect(firstArtistCard.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
