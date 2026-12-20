import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/cover.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';

import 'player_test_support.dart';

double _contrast(Color a, Color b) {
  final ratio = (a.computeLuminance() + 0.05) / (b.computeLuminance() + 0.05);
  return ratio < 1 ? 1 / ratio : ratio;
}

class _StubLibraryApi extends PlaybackApi {
  _StubLibraryApi({required this.albums, required this.artists, required this.tracksByParent});

  final List<MusicDestination> albums;
  final List<MusicDestination> artists;
  final Map<String, List<Track>> tracksByParent;

  @override
  Future<MusicPage> musicPage(int revision, int offset, int limit) async => MusicPage(
    tracks: const [],
    overview: MusicOverview(
      savedTracks: 10,
      likedTracks: 0,
      hasHistory: false,
      hasAlbums: albums.isNotEmpty,
      hasArtists: artists.isNotEmpty,
    ),
  );

  @override
  Future<DirectoryPage> directoryPage(
    int revision,
    bool artists,
    bool favoritesOnly,
    int offset,
    int limit,
  ) async {
    final source = artists ? this.artists : albums;
    final filtered = favoritesOnly ? source.where((d) => d.liked).toList() : source;
    return DirectoryPage(items: filtered.skip(offset).take(limit).toList());
  }

  @override
  Future<MusicPage> detailPage(int revision, String parentId, int offset, int limit) async {
    final tracks = tracksByParent[parentId] ?? const <Track>[];
    return MusicPage(tracks: tracks.skip(offset).take(limit).toList());
  }
}

bool _hasClipPathLayer(Layer? layer) {
  if (layer == null) return false;
  if (layer is ClipPathLayer) return true;
  if (layer is ContainerLayer) {
    for (var child = layer.firstChild; child != null; child = child.nextSibling) {
      if (_hasClipPathLayer(child)) return true;
    }
  }
  return false;
}

void _expectClean(WidgetTester tester, String label) {
  expect(tester.takeException(), isNull, reason: 'unexpected exception ($label)');
  expect(
    _hasClipPathLayer(tester.binding.renderViews.first.debugLayer),
    isFalse,
    reason: 'ClipPathLayer detected ($label)',
  );
  expect(find.byType(BackdropFilter), findsNothing, reason: 'BackdropFilter detected ($label)');
}

int _countSemanticsHeaders(WidgetTester tester, String title) {
  var count = 0;
  void visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.flagsCollection.isHeader && data.label.contains(title)) {
      count++;
    }
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  final root = tester.binding.renderViews.first.owner?.semanticsOwner?.rootSemanticsNode;
  if (root != null) visit(root);
  return count;
}

Track _track(
  String id, {
  String? title,
  String artist = 'The Midnight',
  bool liked = false,
  int? discNumber,
  int? trackNumber,
  String? artworkAsset,
}) => Track(
  id: id,
  title: title ?? 'Track $id',
  artist: artist,
  liked: liked,
  discNumber: discNumber,
  trackNumber: trackNumber,
  artworkAsset: artworkAsset,
);

Widget _wrap({
  required Widget child,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  double textScale = 1.0,
  bool disableAnimations = false,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: playerTheme(brightness),
  locale: locale,
  supportedLocales: const [Locale('fr'), Locale('en')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  builder: (context, inner) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(textScale), disableAnimations: disableAnimations),
    child: DefaultAssetBundle(bundle: ArtworkBundle(), child: inner!),
  ),
  home: Scaffold(body: child),
);

TrackActions _actions({
  Track? current,
  bool playing = false,
  void Function(Track)? onPlay,
  void Function(Track)? onFavorite,
}) => TrackActions(
  current: current,
  playing: playing,
  play: (track) =>
      () => onPlay?.call(track),
  favorite: (track) =>
      () => onFavorite?.call(track),
);

void main() {
  testWidgets('album hero renders artwork, track numbers, and no lower back button', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final base = playerTracks();
    final art = base.first.artworkAsset;
    final destination = MusicDestination(
      id: 'album-1',
      title: 'Endless Summer',
      subtitle: 'The Midnight · Synthwave',
      artist: false,
      liked: false,
      artworkAsset: art,
    );
    final tracks = [
      _track('t1', title: 'Sunset', trackNumber: 1, artworkAsset: art),
      _track('t2', title: 'Jason', trackNumber: 2, artworkAsset: art),
      _track('t3', title: 'Vampires', trackNumber: 3, artworkAsset: art),
    ];

    await tester.pumpWidget(
      _wrap(
        child: DestinationDetail(
          destination: destination,
          tracks: tracks,
          actions: _actions(),
          header: 78,
          scroll: scroll,
          onFavorite: null,
          onLoadMore: null,
          loading: false,
          failed: false,
          onRetry: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('destination-hero')), findsOneWidget);
    expect(find.byType(CoverBackdrop), findsOneWidget);
    expect(find.text('Endless Summer'), findsOneWidget);
    expect(find.text('The Midnight · Synthwave'), findsOneWidget);
    expect(find.byKey(const ValueKey('destination-favorite')), findsNothing);
    expect(find.byKey(const ValueKey('destination-disc-rail')), findsNothing);
    // Body only: callers own back navigation.
    expect(find.byTooltip('Back'), findsNothing);
    expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
    expect(find.byIcon(Icons.arrow_back), findsNothing);

    final rows = tester.widgetList<TrackMediaRow>(find.byType(TrackMediaRow)).toList();
    expect(rows.map((r) => r.rank), [1, 2, 3]);
    _expectClean(tester, 'album hero with artwork');
  });

  testWidgets('album and artist artwork fallbacks render cleanly in Zinc and Graphite', (
    tester,
  ) async {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      for (final isArtist in [false, true]) {
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        final destination = MusicDestination(
          id: isArtist ? 'artist-fallback' : 'album-fallback',
          title: isArtist ? 'Boards of Canada' : 'Music Has the Right to Children',
          subtitle: isArtist ? 'Electronic' : 'Boards of Canada',
          artist: isArtist,
          liked: false,
          artworkAsset: null,
        );

        await tester.pumpWidget(
          _wrap(
            brightness: brightness,
            child: DestinationDetail(
              destination: destination,
              tracks: [_track('t1', title: 'Roygbiv', trackNumber: 1)],
              actions: _actions(),
              header: 78,
              scroll: scroll,
              onFavorite: null,
              onLoadMore: null,
              loading: false,
              failed: false,
              onRetry: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(CoverBackdrop), findsNothing);
        expect(find.byIcon(isArtist ? Icons.person_rounded : Icons.album_rounded), findsWidgets);
        expect(find.text(isArtist ? 'ARTIST' : 'ALBUM'), findsOneWidget);
        _expectClean(tester, 'fallback ${isArtist ? "artist" : "album"} $brightness');
      }
    }
  });

  testWidgets('artist detail hides album track numbers and disc rail', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final destination = MusicDestination(
      id: 'artist-1',
      title: 'Daft Punk',
      subtitle: 'Electronic',
      artist: true,
      liked: false,
      artworkAsset: playerTracks().first.artworkAsset,
    );
    final tracks = [
      _track('t1', title: 'One More Time', discNumber: 1, trackNumber: 1),
      _track('t2', title: 'Digital Love', discNumber: 2, trackNumber: 3),
    ];

    await tester.pumpWidget(
      _wrap(
        child: DestinationDetail(
          destination: destination,
          tracks: tracks,
          actions: _actions(),
          header: 78,
          scroll: scroll,
          onFavorite: null,
          onLoadMore: null,
          loading: false,
          failed: false,
          onRetry: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('destination-disc-rail')), findsNothing);
    final rows = tester.widgetList<TrackMediaRow>(find.byType(TrackMediaRow)).toList();
    expect(rows.every((r) => r.rank == null), isTrue);
    _expectClean(tester, 'artist hides disc rail and track numbers');
  });

  testWidgets(
    'compact heading transitions on scroll with single semantics header and reduced motion snap',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        final art = playerTracks().first.artworkAsset;
        final destination = MusicDestination(
          id: 'album-scroll',
          title: 'Nocturnal Echoes',
          subtitle: 'Neon Horizon',
          artist: false,
          liked: false,
          artworkAsset: art,
        );
        final tracks = [
          for (var i = 1; i <= 18; i++)
            _track('t$i', title: 'Song $i', trackNumber: i, artworkAsset: art),
        ];

        await tester.pumpWidget(
          _wrap(
            child: DestinationDetail(
              destination: destination,
              tracks: tracks,
              actions: _actions(),
              header: 78,
              scroll: scroll,
              onFavorite: null,
              onLoadMore: null,
              loading: false,
              failed: false,
              onRetry: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // At rest (expanded): compact heading absent, zero Opacity widgets, single semantics header.
        expect(find.byKey(const ValueKey('destination-hero')), findsOneWidget);
        expect(find.byKey(const ValueKey('destination-compact-heading')), findsNothing);
        expect(find.byType(Opacity), findsNothing);
        expect(_countSemanticsHeaders(tester, 'Nocturnal Echoes'), 1);

        // Sample across the collapse range to confirm zero semantics gap or duplicate headers.
        for (final offset in [60.0, 110.0, 130.0, 150.0, 180.0, 240.0]) {
          scroll.jumpTo(offset);
          await tester.pump();
          expect(
            _countSemanticsHeaders(tester, 'Nocturnal Echoes'),
            1,
            reason: 'expected exactly one active semantics header at offset $offset',
          );
        }

        // Fully collapsed: compact heading pinned, hero unmounted, zero Opacity widgets.
        scroll.jumpTo(420);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('destination-compact-heading')), findsOneWidget);
        expect(find.byKey(const ValueKey('destination-hero')), findsNothing);
        expect(find.byType(Opacity), findsNothing);
        expect(_countSemanticsHeaders(tester, 'Nocturnal Echoes'), 1);
        _expectClean(tester, 'collapsed compact heading');

        // Reduced motion snaps cleanly with zero Opacity layers at any offset.
        await tester.pumpWidget(
          _wrap(
            disableAnimations: true,
            child: DestinationDetail(
              destination: destination,
              tracks: tracks,
              actions: _actions(),
              header: 78,
              scroll: scroll,
              onFavorite: null,
              onLoadMore: null,
              loading: false,
              failed: false,
              onRetry: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final offset in [0.0, 80.0, 130.0, 180.0, 360.0]) {
          scroll.jumpTo(offset);
          await tester.pump();
          expect(
            find.byType(Opacity),
            findsNothing,
            reason: 'reduced motion should omit Opacity at $offset',
          );
          expect(_countSemanticsHeaders(tester, 'Nocturnal Echoes'), 1);
        }
        _expectClean(tester, 'reduced motion collapse');
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('multi-disc navigation filters across pages and resets on destination change', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      var destination = MusicDestination(
        id: 'album-multi',
        title: 'The Wall',
        subtitle: 'Pink Floyd',
        artist: false,
        liked: false,
      );
      var tracks = <Track>[
        _track('d1t1', title: 'In the Flesh?', discNumber: 1, trackNumber: 1),
        _track('d1t2', title: 'The Thin Ice', discNumber: 1, trackNumber: 2),
        _track('d2t1', title: 'Hey You', discNumber: 2, trackNumber: 1),
      ];
      var loadMoreCalls = 0;
      var hasMore = true;

      void expectChipSelected(String keyName, {required bool selected, required String label}) {
        final finder = find.byKey(ValueKey(keyName));
        expect(finder, findsOneWidget, reason: 'expected chip $keyName');
        final button = tester.widget<ExpressivePillButton>(finder);
        expect(button.selected, selected, reason: '$keyName widget selected');
        final data = tester.getSemantics(finder).getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue, reason: '$keyName semantics button');
        expect(
          data.flagsCollection.isSelected.toBoolOrNull(),
          selected,
          reason: '$keyName semantics selected',
        );
        expect(data.hasAction(SemanticsAction.tap), isTrue, reason: '$keyName semantics tap');
        expect(data.label, label, reason: '$keyName semantics label');
      }

      void expectNoAllChip() {
        final rail = find.byKey(const ValueKey('destination-disc-rail'));
        expect(find.byKey(const ValueKey('destination-disc-all')), findsNothing);
        for (final label in const ['All', 'Tout', 'Tous']) {
          expect(find.descendant(of: rail, matching: find.text(label)), findsNothing);
        }
      }

      late StateSetter rebuild;
      await tester.pumpWidget(
        _wrap(
          child: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return DestinationDetail(
                destination: destination,
                tracks: tracks,
                actions: _actions(),
                header: 78,
                scroll: scroll,
                onFavorite: null,
                onLoadMore: hasMore
                    ? () {
                        loadMoreCalls++;
                        setState(() {
                          tracks = [
                            ...tracks,
                            _track(
                              'd2t2',
                              title: 'Comfortably Numb',
                              discNumber: 2,
                              trackNumber: 2,
                            ),
                            _track('d3t1', title: 'Bonus Live', discNumber: 3, trackNumber: 1),
                            _track('d0t1', title: 'Hidden Demo'),
                          ];
                          hasMore = false;
                        });
                      }
                    : null,
                loading: false,
                failed: false,
                onRetry: () {},
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default: no redundant All chip, none selected, all discs and headings shown.
      expect(find.byKey(const ValueKey('destination-disc-rail')), findsOneWidget);
      expectNoAllChip();
      expectChipSelected('destination-disc-1', selected: false, label: 'Disc 1');
      expectChipSelected('destination-disc-2', selected: false, label: 'Disc 2');
      expect(find.text('In the Flesh?'), findsOneWidget);
      expect(find.text('Hey You'), findsOneWidget);

      // Tap Disc 2 to filter.
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pumpAndSettle();
      expectChipSelected('destination-disc-1', selected: false, label: 'Disc 1');
      expectChipSelected('destination-disc-2', selected: true, label: 'Disc 2');
      expect(find.text('In the Flesh?'), findsNothing);
      expect(find.text('Hey You'), findsOneWidget);

      // Switch directly from Disc 2 to Disc 1.
      await tester.tap(find.byKey(const ValueKey('destination-disc-1')));
      await tester.pumpAndSettle();
      expectChipSelected('destination-disc-1', selected: true, label: 'Disc 1');
      expectChipSelected('destination-disc-2', selected: false, label: 'Disc 2');
      expect(find.text('In the Flesh?'), findsOneWidget);
      expect(find.text('Hey You'), findsNothing);

      // Tap Disc 1 again to clear selection and restore all discs.
      await tester.tap(find.byKey(const ValueKey('destination-disc-1')));
      await tester.pumpAndSettle();
      expectChipSelected('destination-disc-1', selected: false, label: 'Disc 1');
      expectChipSelected('destination-disc-2', selected: false, label: 'Disc 2');
      expect(find.text('In the Flesh?'), findsOneWidget);
      expect(find.text('Hey You'), findsOneWidget);

      // Select Disc 2 and paginate: filter persists and new Disc 2 track + Disc 3/Other chips appear.
      await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('destination-load-more')));
      await tester.tap(find.byKey(const ValueKey('destination-load-more')));
      await tester.pumpAndSettle();
      expect(loadMoreCalls, 1);
      expectNoAllChip();
      expectChipSelected('destination-disc-1', selected: false, label: 'Disc 1');
      expectChipSelected('destination-disc-2', selected: true, label: 'Disc 2');
      expectChipSelected('destination-disc-3', selected: false, label: 'Disc 3');
      expect(find.text('In the Flesh?'), findsNothing);
      expect(find.text('Hey You'), findsOneWidget);
      expect(find.text('Comfortably Numb'), findsOneWidget);

      // Reveal and switch to untagged "Other tracks", then tap again to clear back to all discs.
      await tester.drag(find.byKey(const ValueKey('destination-disc-rail')), const Offset(-220, 0));
      await tester.pumpAndSettle();
      expectChipSelected('destination-disc-other', selected: false, label: 'Other tracks');

      await tester.tap(find.byKey(const ValueKey('destination-disc-other')));
      await tester.pumpAndSettle();
      expectChipSelected('destination-disc-other', selected: true, label: 'Other tracks');
      expect(find.text('Hidden Demo'), findsOneWidget);
      expect(find.text('Hey You'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('destination-disc-other')));
      await tester.pumpAndSettle();
      expectChipSelected('destination-disc-other', selected: false, label: 'Other tracks');
      expect(find.text('In the Flesh?'), findsOneWidget);
      expect(find.text('Hey You'), findsOneWidget);

      // Scroll rail back to Disc 1, select Disc 1, then switch to a new album -> selection resets.
      await tester.drag(find.byKey(const ValueKey('destination-disc-rail')), const Offset(220, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('destination-disc-1')));
      await tester.pumpAndSettle();
      expectChipSelected('destination-disc-1', selected: true, label: 'Disc 1');
      expect(find.text('Hey You'), findsNothing);

      rebuild(() {
        destination = MusicDestination(
          id: 'album-other',
          title: 'Dark Side',
          subtitle: 'Pink Floyd',
          artist: false,
          liked: false,
        );
        tracks = [
          _track('a1', title: 'Speak to Me', discNumber: 1, trackNumber: 1),
          _track('a2', title: 'Breathe', discNumber: 2, trackNumber: 1),
        ];
      });
      await tester.pumpAndSettle();
      expectNoAllChip();
      expectChipSelected('destination-disc-1', selected: false, label: 'Disc 1');
      expectChipSelected('destination-disc-2', selected: false, label: 'Disc 2');
      expect(find.text('Speak to Me'), findsOneWidget);
      expect(find.text('Breathe'), findsOneWidget);
      _expectClean(tester, 'multi-disc pagination and reset');
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'multi-disc rail omits All/Tout/Tous across EN/FR and updates compact heading subtitle on toggle',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.binding.setSurfaceSize(const Size(412, 890));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final (locale, brightness, disc1Label, disc2Label, otherLabel) in const [
          (Locale('en'), Brightness.light, 'Disc 1', 'Disc 2', 'Other tracks'),
          (Locale('fr'), Brightness.dark, 'Disque 1', 'Disque 2', 'Autres titres'),
        ]) {
          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          final tracks = <Track>[
            for (var i = 1; i <= 10; i++)
              _track('d1t$i', title: 'First $i', discNumber: 1, trackNumber: i),
            for (var i = 1; i <= 10; i++)
              _track('d2t$i', title: 'Second $i', discNumber: 2, trackNumber: i),
            for (var i = 1; i <= 10; i++) _track('d0t$i', title: 'Bonus $i'),
          ];

          await tester.pumpWidget(
            _wrap(
              locale: locale,
              brightness: brightness,
              child: DestinationDetail(
                key: ValueKey('detail-${locale.languageCode}'),
                destination: MusicDestination(
                  id: 'album-header-${locale.languageCode}',
                  title: 'The Wall',
                  subtitle: 'Pink Floyd',
                  artist: false,
                  liked: false,
                ),
                tracks: tracks,
                actions: _actions(),
                header: 78,
                scroll: scroll,
                onFavorite: null,
                onLoadMore: null,
                loading: false,
                failed: false,
                onRetry: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();

          final rail = find.byKey(const ValueKey('destination-disc-rail'));
          expect(rail, findsOneWidget);
          expect(find.byKey(const ValueKey('destination-disc-all')), findsNothing);
          for (final forbidden in const ['All', 'Tout', 'Tous']) {
            expect(find.descendant(of: rail, matching: find.text(forbidden)), findsNothing);
          }

          // Default (no chip selected): compact heading omits active disc suffix.
          scroll.jumpTo(420);
          await tester.pumpAndSettle();
          final compactBar = find.byKey(const ValueKey('destination-compact-heading'));
          expect(compactBar, findsOneWidget);
          expect(
            find.descendant(of: compactBar, matching: find.text('Pink Floyd')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: compactBar, matching: find.text('Pink Floyd · $disc2Label')),
            findsNothing,
          );
          expect(_countSemanticsHeaders(tester, 'The Wall'), 1);

          // Scroll back to top, select Disc 2, verify compact heading appends active disc label.
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
          expect(
            tester
                .getSemantics(find.byKey(const ValueKey('destination-disc-1')))
                .getSemanticsData()
                .label,
            disc1Label,
          );
          await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
          await tester.pumpAndSettle();

          scroll.jumpTo(420);
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: compactBar, matching: find.text('Pink Floyd · $disc2Label')),
            findsOneWidget,
          );
          expect(_countSemanticsHeaders(tester, 'The Wall'), 1);

          // Switch to Other tracks and verify compact heading updates, then clear back to plain subtitle.
          scroll.jumpTo(0);
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.byKey(const ValueKey('destination-disc-other')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('destination-disc-other')));
          await tester.pumpAndSettle();

          scroll.jumpTo(420);
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: compactBar, matching: find.text('Pink Floyd · $otherLabel')),
            findsOneWidget,
          );

          scroll.jumpTo(0);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('destination-disc-other')));
          await tester.pumpAndSettle();
          expect(
            tester
                .getSemantics(find.byKey(const ValueKey('destination-disc-other')))
                .getSemanticsData()
                .flagsCollection
                .isSelected
                .toBoolOrNull(),
            isFalse,
          );

          scroll.jumpTo(420);
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: compactBar, matching: find.text('Pink Floyd')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: compactBar, matching: find.text('Pink Floyd · $otherLabel')),
            findsNothing,
          );
          _expectClean(tester, 'multi-disc compact heading ${locale.languageCode}');
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'multi-disc chips guard against stale taps across destination and selection changes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      var destination = MusicDestination(
        id: 'album-a',
        title: 'Album A',
        subtitle: 'Artist A',
        artist: false,
        liked: false,
      );
      var tracks = <Track>[
        _track('a-d1', title: 'A Disc 1', discNumber: 1, trackNumber: 1),
        _track('a-d2', title: 'A Disc 2', discNumber: 2, trackNumber: 1),
      ];

      late StateSetter rebuild;
      await tester.pumpWidget(
        _wrap(
          child: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return DestinationDetail(
                destination: destination,
                tracks: tracks,
                actions: _actions(),
                header: 78,
                scroll: scroll,
                onFavorite: null,
                onLoadMore: null,
                loading: false,
                failed: false,
                onRetry: () {},
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Held pointer on Disc 2 while destination switches to Album B must not filter Album B.
      final disc2Finder = find.byKey(const ValueKey('destination-disc-2'));
      final staleAlbumATap = tester.widget<ExpressivePillButton>(disc2Finder).onPressed!;
      final heldOnAlbumA = await tester.startGesture(tester.getCenter(disc2Finder));
      await tester.pump();

      rebuild(() {
        destination = MusicDestination(
          id: 'album-b',
          title: 'Album B',
          subtitle: 'Artist B',
          artist: false,
          liked: false,
        );
        tracks = [
          _track('b-d1', title: 'B Disc 1', discNumber: 1, trackNumber: 1),
          _track('b-d2', title: 'B Disc 2', discNumber: 2, trackNumber: 1),
          _track('b-d3', title: 'B Disc 3', discNumber: 3, trackNumber: 1),
        ];
      });
      await tester.pump();
      await heldOnAlbumA.up();
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
            .selected,
        isFalse,
      );
      expect(find.text('B Disc 1'), findsOneWidget);
      expect(find.text('B Disc 2'), findsOneWidget);

      // 2. Stale callback captured from Album A cannot toggle Album B's Disc 2.
      staleAlbumATap();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
            .selected,
        isFalse,
      );
      expect(find.text('B Disc 1'), findsOneWidget);

      // 3. Duplicate invocation of the same frame's callback before rebuild is ignored.
      final sameFrameDisc2Tap = tester
          .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
          .onPressed!;
      sameFrameDisc2Tap();
      sameFrameDisc2Tap();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
            .selected,
        isTrue,
      );
      expect(find.text('B Disc 1'), findsNothing);
      expect(find.text('B Disc 2'), findsOneWidget);

      // 4. Held pointer on Disc 1 while active Disc 2 disappears mid-press must cancel stale tap.
      final disc1Finder = find.byKey(const ValueKey('destination-disc-1'));
      final heldOnDisc1 = await tester.startGesture(tester.getCenter(disc1Finder));
      await tester.pump();

      rebuild(() {
        tracks = [
          _track('b-d1', title: 'B Disc 1', discNumber: 1, trackNumber: 1),
          _track('b-d3', title: 'B Disc 3', discNumber: 3, trackNumber: 1),
        ];
      });
      await tester.pump();
      await heldOnDisc1.up();
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-1')))
            .selected,
        isFalse,
      );
      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-3')))
            .selected,
        isFalse,
      );
      expect(find.text('B Disc 1'), findsOneWidget);
      expect(find.text('B Disc 3'), findsOneWidget);
      _expectClean(tester, 'multi-disc stale tap guards');
    },
  );

  testWidgets(
    'favorite button renders only when onFavorite is non-null and updates in hero and compact bar',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      var liked = false;
      final tracks = [
        for (var i = 1; i <= 16; i++) _track('t$i', title: 'Track $i', trackNumber: i),
      ];

      await tester.pumpWidget(
        _wrap(
          child: StatefulBuilder(
            builder: (context, setState) => DestinationDetail(
              destination: MusicDestination(
                id: 'album-fav',
                title: 'Discovery',
                subtitle: 'Daft Punk',
                artist: false,
                liked: liked,
              ),
              tracks: tracks,
              actions: _actions(),
              header: 78,
              scroll: scroll,
              onFavorite: () => setState(() => liked = !liked),
              onLoadMore: null,
              loading: false,
              failed: false,
              onRetry: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('destination-favorite')), findsOneWidget);
      expect(find.byTooltip('Add album to favorites'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('destination-favorite')));
      await tester.pumpAndSettle();
      expect(liked, isTrue);
      expect(find.byTooltip('Remove album from favorites'), findsOneWidget);

      // Scroll to compact heading and toggle back to unliked.
      scroll.jumpTo(420);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('destination-compact-favorite')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('destination-compact-favorite')));
      await tester.pumpAndSettle();
      expect(liked, isFalse);
      expect(find.byTooltip('Add album to favorites'), findsOneWidget);
      _expectClean(tester, 'destination favorite toggle');
    },
  );

  testWidgets('real track actions play and favorite tracks inside DestinationDetail', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final played = <String>[];
    final favorited = <String>[];
    final tracks = [
      _track('t1', title: 'Alpha', trackNumber: 1, liked: false),
      _track('t2', title: 'Beta', trackNumber: 2, liked: true),
    ];

    await tester.pumpWidget(
      _wrap(
        child: DestinationDetail(
          destination: MusicDestination(
            id: 'album-actions',
            title: 'Actions Test',
            artist: false,
            liked: false,
          ),
          tracks: tracks,
          actions: _actions(
            current: tracks.first,
            playing: true,
            onPlay: (t) => played.add(t.id),
            onFavorite: (t) => favorited.add(t.id),
          ),
          header: 78,
          scroll: scroll,
          onFavorite: null,
          onLoadMore: null,
          loading: false,
          failed: false,
          onRetry: () {},
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ActiveEqualizer), findsOneWidget);
    await tester.tap(find.text('Beta'));
    await tester.pump();
    expect(played, ['t2']);

    await tester.tap(find.byIcon(Icons.favorite_border_rounded));
    await tester.pump();
    expect(favorited, ['t1']);
  });

  testWidgets('loading, failed retry, empty, and incremental error states render calmly', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var retries = 0;

    Widget buildState({
      required List<Track> tracks,
      required bool loading,
      required bool failed,
      bool artist = false,
      VoidCallback? onLoadMore,
    }) => _wrap(
      child: DestinationDetail(
        destination: MusicDestination(
          id: 'dest-state',
          title: 'State Album',
          artist: artist,
          liked: false,
        ),
        tracks: tracks,
        actions: _actions(),
        header: 78,
        scroll: scroll,
        onFavorite: null,
        onLoadMore: onLoadMore,
        loading: loading,
        failed: failed,
        onRetry: () => retries++,
      ),
    );

    // 1. Initial loading (no infinite spinner blocking pumpAndSettle).
    await tester.pumpWidget(buildState(tracks: const [], loading: true, failed: false));
    await tester.pumpAndSettle();
    expect(find.text('Loading tracks…'), findsOneWidget);

    // 2. Initial failure with Retry.
    await tester.pumpWidget(buildState(tracks: const [], loading: false, failed: true));
    await tester.pumpAndSettle();
    expect(find.text('Tracks unavailable'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('destination-retry')));
    await tester.pumpAndSettle();
    expect(retries, 1);

    // 3. Empty album and empty artist.
    await tester.pumpWidget(buildState(tracks: const [], loading: false, failed: false));
    await tester.pumpAndSettle();
    expect(find.text('No tracks in this album.'), findsOneWidget);

    await tester.pumpWidget(
      buildState(tracks: const [], loading: false, failed: false, artist: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('No tracks for this artist.'), findsOneWidget);

    // 4. Non-empty + incremental failure keeps tracks visible and offers Retry.
    await tester.pumpWidget(
      buildState(tracks: [_track('t1', title: 'Loaded Track')], loading: false, failed: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('Loaded Track'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('destination-retry')));
    await tester.pumpAndSettle();
    expect(retries, 2);

    _expectClean(tester, 'loading/error/empty states');
  });

  testWidgets('fits 280x640 at 2.0x text across EN/FR and Zinc/Graphite with zero ClipPathLayer', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(280, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final art = playerTracks().first.artworkAsset;
    final tracks = [
      for (var i = 1; i <= 10; i++)
        _track(
          't$i',
          title: 'Long Track Title Number $i',
          discNumber: i <= 5 ? 1 : 2,
          trackNumber: i <= 5 ? i : i - 5,
          artworkAsset: art,
        ),
    ];

    for (final (locale, brightness, artist) in const [
      (Locale('en'), Brightness.light, false),
      (Locale('fr'), Brightness.dark, false),
      (Locale('en'), Brightness.dark, true),
      (Locale('fr'), Brightness.light, true),
    ]) {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _wrap(
          brightness: brightness,
          locale: locale,
          textScale: 2.0,
          child: DestinationDetail(
            destination: MusicDestination(
              id: 'stress-${locale.languageCode}-$artist',
              title: 'Extremely Long Release Title For Narrow Screens',
              subtitle: 'Featured Artist Ensemble · Extended Edition',
              artist: artist,
              liked: true,
              artworkAsset: art,
            ),
            tracks: tracks,
            actions: _actions(),
            header: 78,
            scroll: scroll,
            onFavorite: () {},
            onLoadMore: () {},
            loading: false,
            failed: false,
            onRetry: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      _expectClean(tester, '280x640 2x expanded $locale $brightness artist=$artist');

      scroll.jumpTo(360);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('destination-compact-heading')), findsOneWidget);
      _expectClean(tester, '280x640 2x collapsed $locale $brightness artist=$artist');
    }
  });

  testWidgets(
    'Graphite non-photo hero fills contrast with capsuleSolid, canvas, and fallback/button surfaces',
    (tester) async {
      final art = playerTracks().first.artworkAsset;
      for (final brightness in Brightness.values) {
        final theme = playerTheme(brightness);
        final colors = theme.colorScheme;
        final chrome = shellChromeColors(colors);
        final expectedFill = brightness == Brightness.dark
            ? colors.surfaceContainerLow
            : colors.surface;

        for (final (label, destination) in [
          (
            'no-art album',
            MusicDestination(
              id: 'album-no-art',
              title: 'Carnets acoustiques sans pochette',
              subtitle: 'Émile Laurent',
              artist: false,
              liked: false,
              artworkAsset: null,
            ),
          ),
          (
            'fallback artist',
            MusicDestination(
              id: 'artist-no-art',
              title: 'Émile Laurent',
              subtitle: 'Musique de chambre',
              artist: true,
              liked: false,
              artworkAsset: null,
            ),
          ),
          (
            'portrait artist',
            MusicDestination(
              id: 'artist-art',
              title: 'Lina Mora',
              subtitle: 'Pop',
              artist: true,
              liked: false,
              artworkAsset: art,
            ),
          ),
        ]) {
          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          await tester.pumpWidget(
            _wrap(
              brightness: brightness,
              child: DestinationDetail(
                destination: destination,
                tracks: [_track('t1', title: 'Prélude', trackNumber: 1)],
                actions: _actions(),
                header: 78,
                scroll: scroll,
                onFavorite: () {},
                onLoadMore: null,
                loading: false,
                failed: false,
                onRetry: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();

          final heroBox = tester
              .widgetList<ColoredBox>(
                find.descendant(
                  of: find.byKey(const ValueKey('destination-hero')),
                  matching: find.byType(ColoredBox),
                ),
              )
              .first;
          expect(heroBox.color, expectedFill, reason: '$brightness $label hero fill');
          expect(
            heroBox.color,
            isNot(chrome.capsuleSolid),
            reason: '$brightness $label hero fill must stay distinct from capsuleSolid',
          );
          expect(
            heroBox.color,
            isNot(theme.scaffoldBackgroundColor),
            reason: '$brightness $label hero fill must stay distinct from canvas',
          );
          expect(
            heroBox.color,
            isNot(colors.surfaceContainerHigh),
            reason: '$brightness $label hero fill must stay distinct from fallback/button fill',
          );
          expect(_contrast(colors.onSurface, heroBox.color), greaterThanOrEqualTo(7.0));
          expect(_contrast(colors.onSurfaceVariant, heroBox.color), greaterThanOrEqualTo(4.5));
          _expectClean(tester, 'hero fill contrast $brightness $label');
        }
      }
    },
  );

  testWidgets(
    'liked and unliked favorite controls stay legible over dark album scrim with distinct selected semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final art = playerTracks().first.artworkAsset;
        final darkScrimOverBlack = Colors.black;
        final darkScrimOverWhite = Color.alphaBlend(bannerPhotoScrim.colors.last, Colors.white);

        for (final brightness in Brightness.values) {
          final colors = playerTheme(brightness).colorScheme;
          final scroll = ScrollController();
          addTearDown(scroll.dispose);
          var liked = true;

          await tester.pumpWidget(
            _wrap(
              brightness: brightness,
              child: StatefulBuilder(
                builder: (context, setState) => DestinationDetail(
                  destination: MusicDestination(
                    id: 'album-scrim-${brightness.name}',
                    title: 'Rivages',
                    subtitle: 'Lina Mora · 2026',
                    artist: false,
                    liked: liked,
                    artworkAsset: art,
                  ),
                  tracks: [_track('t1', title: 'Ouverture', trackNumber: 1, artworkAsset: art)],
                  actions: _actions(),
                  header: 78,
                  scroll: scroll,
                  onFavorite: () => setState(() => liked = !liked),
                  onLoadMore: null,
                  loading: false,
                  failed: false,
                  onRetry: () {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final favFinder = find.byKey(const ValueKey('destination-favorite'));
          final iconButtonFinder = find.descendant(
            of: favFinder,
            matching: find.byType(IconButton),
          );
          ExpressiveIconButton readButton() => tester.widget<ExpressiveIconButton>(
            find.descendant(of: favFinder, matching: find.byType(ExpressiveIconButton)),
          );
          IconButton readIconButton() => tester.widget<IconButton>(iconButtonFinder);

          // Liked over dark album scrim: bright opaque pill, strong dark ink, filled heart, selected state.
          final likedButton = readButton();
          final likedBg = likedButton.background!;
          final likedFg = likedButton.foreground!;
          expect(likedBg.a, 1.0, reason: '$brightness liked background over photo must be opaque');
          expect(
            _contrast(likedBg, darkScrimOverBlack),
            greaterThanOrEqualTo(10.0),
            reason: '$brightness liked bg vs dark scrim',
          );
          expect(
            _contrast(likedBg, darkScrimOverWhite),
            greaterThanOrEqualTo(8.0),
            reason: '$brightness liked bg vs bright-photo dark scrim',
          );
          expect(_contrast(likedFg, likedBg), greaterThanOrEqualTo(7.0));
          expect(likedButton.selected, isTrue);
          expect(readIconButton().isSelected, isTrue);
          expect(
            find.descendant(of: favFinder, matching: find.byIcon(Icons.favorite_rounded)),
            findsOneWidget,
          );
          final likedTooltip = tester.getSemantics(iconButtonFinder).tooltip;
          expect(likedTooltip, isNotEmpty);

          // Toggle to unliked: distinct background, outlined heart, unselected state, legible contrast.
          await tester.tap(favFinder);
          await tester.pumpAndSettle();
          final unlikedButton = readButton();
          final unlikedBg = unlikedButton.background!;
          final unlikedFg = unlikedButton.foreground!;
          expect(unlikedBg, isNot(likedBg));
          expect(unlikedButton.selected, isFalse);
          expect(readIconButton().isSelected, isFalse);
          expect(
            find.descendant(of: favFinder, matching: find.byIcon(Icons.favorite_border_rounded)),
            findsOneWidget,
          );
          final unlikedTooltip = tester.getSemantics(iconButtonFinder).tooltip;
          expect(unlikedTooltip, isNotEmpty);
          expect(unlikedTooltip, isNot(likedTooltip));
          for (final scrim in [darkScrimOverBlack, darkScrimOverWhite]) {
            final composited = Color.alphaBlend(unlikedBg, scrim);
            expect(_contrast(unlikedFg, composited), greaterThanOrEqualTo(4.5));
          }
          expect(colors.primary, isNotNull);
          _expectClean(tester, 'scrim favorite contrast $brightness');
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'artist title keeps balanced horizontal clearance from favorite button in side-by-side layout',
    (tester) async {
      await loadPlayerFonts(tester);
      for (final size in const [Size(412, 890), Size(348, 740)]) {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final scroll = ScrollController();
        addTearDown(scroll.dispose);

        await tester.pumpWidget(
          _wrap(
            brightness: Brightness.dark,
            locale: const Locale('fr'),
            child: DestinationDetail(
              destination: MusicDestination(
                id: 'artist-clearance-${size.width}',
                title: 'Émile Laurent & Ensemble Boréal',
                subtitle: 'Musique de chambre · Montréal',
                artist: true,
                liked: true,
                artworkAsset: null,
              ),
              tracks: [for (var i = 1; i <= 6; i++) _track('t$i', title: 'Pièce $i')],
              actions: _actions(),
              header: 78,
              scroll: scroll,
              onFavorite: () {},
              onLoadMore: null,
              loading: false,
              failed: false,
              onRetry: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final heroRect = tester.getRect(find.byKey(const ValueKey('destination-hero')));
        final titleRect = tester.getRect(find.text('Émile Laurent & Ensemble Boréal'));
        final favRect = tester.getRect(find.byKey(const ValueKey('destination-favorite')));

        expect(
          favRect.left - titleRect.right,
          greaterThanOrEqualTo(11.9),
          reason: 'side-by-side artist title needs >= 12 dp clearance at $size',
        );
        expect(
          titleRect.center.dx,
          closeTo(heroRect.center.dx, 0.5),
          reason: 'artist title should remain symmetrically centered at $size',
        );
        _expectClean(tester, 'artist side-by-side clearance $size');
      }
    },
  );

  testWidgets(
    'DestinationDetail topBarSolid transitions smoothly on scroll, snaps with reduced motion, and stays solid off-photo',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final art = playerTracks().first.artworkAsset;
      final tracks = [
        for (var i = 1; i <= 18; i++)
          _track('t$i', title: 'Track $i', trackNumber: i, artworkAsset: art),
      ];

      Future<void> mountDetail({
        required MusicDestination destination,
        required ScrollController scroll,
        required ValueNotifier<double> solid,
        required bool reduced,
      }) async {
        await tester.pumpWidget(
          _wrap(
            disableAnimations: reduced,
            child: DestinationDetail(
              destination: destination,
              tracks: tracks,
              actions: _actions(),
              header: 78,
              scroll: scroll,
              topBarSolid: solid,
              onFavorite: null,
              onLoadMore: null,
              loading: false,
              failed: false,
              onRetry: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // 1. Photo-backed album with normal motion: 0 -> intermediate -> 1 -> 0.
      final scroll = ScrollController();
      final solid = ValueNotifier<double>(0.0);
      addTearDown(scroll.dispose);
      addTearDown(solid.dispose);
      final photoAlbum = MusicDestination(
        id: 'album-art',
        title: 'Rivages',
        subtitle: 'Lina Mora',
        artist: false,
        liked: false,
        artworkAsset: art,
      );
      await mountDetail(destination: photoAlbum, scroll: scroll, solid: solid, reduced: false);
      expect(solid.value, 0.0);

      var sawIntermediate = false;
      for (var offset = 20.0; offset <= 220.0; offset += 15.0) {
        scroll.jumpTo(offset);
        await tester.pump();
        if (solid.value > 0.0 && solid.value < 1.0) {
          sawIntermediate = true;
          break;
        }
      }
      expect(sawIntermediate, isTrue, reason: 'normal motion should fade smoothly');

      scroll.jumpTo(360);
      await tester.pump();
      expect(solid.value, 1.0);

      scroll.jumpTo(0);
      await tester.pump();
      expect(solid.value, 0.0);

      // 2. Reduced motion snaps cleanly with zero intermediate values.
      await mountDetail(destination: photoAlbum, scroll: scroll, solid: solid, reduced: true);
      expect(solid.value, 0.0);
      for (final offset in [0.0, 40.0, 80.0, 120.0, 180.0, 320.0]) {
        scroll.jumpTo(offset);
        await tester.pump();
        expect(
          solid.value == 0.0 || solid.value == 1.0,
          isTrue,
          reason: 'reduced motion must snap at offset $offset (got ${solid.value})',
        );
      }
      expect(solid.value, 1.0);

      // 3. No-art album and artist remain solid (1.0) at all offsets.
      for (final dest in [
        MusicDestination(
          id: 'album-fallback',
          title: 'Sans pochette',
          artist: false,
          liked: false,
          artworkAsset: null,
        ),
        MusicDestination(
          id: 'artist-portrait',
          title: 'Lina Mora',
          artist: true,
          liked: false,
          artworkAsset: art,
        ),
      ]) {
        scroll.jumpTo(0);
        await mountDetail(destination: dest, scroll: scroll, solid: solid, reduced: false);
        expect(solid.value, 1.0);
        scroll.jumpTo(200);
        await tester.pump();
        expect(solid.value, 1.0);
      }
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'Library CompactShell header capsules turn translucent over album artwork, solidify on scroll without rebuilding actions, respect reduced motion, and reset on navigation (${brightness.name})',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 890));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);

        final homeTracks = playerTracks();
        final art = homeTracks.first.artworkAsset!;
        final api = _StubLibraryApi(
          albums: [
            MusicDestination(
              id: 'lib-album-art',
              title: 'Rivages',
              subtitle: 'Lina Mora',
              artist: false,
              liked: true,
              artworkAsset: art,
            ),
            MusicDestination(
              id: 'lib-album-no-art',
              title: 'Carnets acoustiques',
              subtitle: 'Émile Laurent',
              artist: false,
              liked: false,
              artworkAsset: null,
            ),
          ],
          artists: [
            MusicDestination(
              id: 'lib-artist',
              title: 'Lina Mora',
              subtitle: 'Pop',
              artist: true,
              liked: true,
              artworkAsset: art,
            ),
          ],
          tracksByParent: {
            'lib-album-art': [
              for (var i = 1; i <= 18; i++)
                _track('la$i', title: 'Morceau $i', trackNumber: i, artworkAsset: art),
            ],
            'lib-album-no-art': [
              for (var i = 1; i <= 8; i++) _track('ln$i', title: 'Pièce $i', trackNumber: i),
            ],
            'lib-artist': [
              for (var i = 1; i <= 8; i++) _track('ar$i', title: 'Titre $i', artworkAsset: art),
            ],
          },
        );
        final library = MusicLibrary(api)..attach(1);
        addTearDown(library.dispose);

        var reduced = false;
        late StateSetter setHostState;
        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: playerTheme(brightness),
                locale: const Locale('en'),
                supportedLocales: const [Locale('en'), Locale('fr')],
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                home: MediaQuery(
                  data: MediaQueryData(
                    size: const Size(412, 890),
                    disableAnimations: reduced,
                    padding: const EdgeInsets.only(top: 44, bottom: 24),
                    devicePixelRatio: 3,
                  ),
                  child: DefaultAssetBundle(
                    bundle: ArtworkBundle(),
                    child: MusicLibraryScope(
                      notifier: library,
                      command: (_, _, _) async => true,
                      child: CompactShell(
                        tracks: homeTracks,
                        current: homeTracks.first,
                        playing: false,
                        play: (_) => () {},
                        favorite: (_) => () {},
                        miniPlayer: const SizedBox(height: 78, child: Text('Transport')),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pumpAndSettle();

        final colors = Theme.of(tester.element(find.byType(CompactShell))).colorScheme;
        final chrome = shellChromeColors(colors);
        final expectedOverHeroAlpha = brightness == Brightness.dark ? 0.78 : 0.70;

        List<Color> capsuleColors() => [
          for (final m in tester.widgetList<Material>(find.byKey(const ValueKey('shell-capsule'))))
            m.color!,
        ];

        // Home starts translucent over its featured banner.
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));
        expect(capsuleColors().first.a, closeTo(expectedOverHeroAlpha, 0.001));

        // Open Library -> Albums directory (solid capsules).
        await tester.tap(find.byIcon(Icons.library_books_outlined));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        await tester.tap(find.byKey(const ValueKey('library-open-albums')));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        // Open album WITH artwork -> translucent capsules (Zinc 0.70 / Graphite 0.78), zero BackdropFilter.
        await tester.tap(find.byKey(const ValueKey(('album-card', 'lib-album-art'))));
        await tester.pumpAndSettle();
        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));
        expect(capsuleColors().first.a, closeTo(expectedOverHeroAlpha, 0.001));

        // Scrolling updates capsule fill without rebuilding top-bar IconButtons.
        final detailScroll = tester
            .widget<DestinationDetail>(find.byType(DestinationDetail))
            .scroll;
        final backIcon = find.widgetWithIcon(IconButton, Icons.arrow_back_rounded);
        final playIcon = find.descendant(
          of: find.byKey(const ValueKey('top-bar-play')),
          matching: find.byType(IconButton),
        );
        final backBefore = tester.widget<IconButton>(backIcon);
        final playBefore = tester.widget<IconButton>(playIcon);

        var sawIntermediate = false;
        for (var offset = 25.0; offset <= 220.0; offset += 15.0) {
          detailScroll.jumpTo(offset);
          await tester.pump();
          final current = capsuleColors();
          expect(tester.widget<IconButton>(backIcon), same(backBefore));
          expect(tester.widget<IconButton>(playIcon), same(playBefore));
          if (current.first.a > expectedOverHeroAlpha + 0.01 && current.first.a < 0.99) {
            sawIntermediate = true;
            expect(current.every((c) => c == current.first), isTrue);
            break;
          }
        }
        expect(sawIntermediate, isTrue);

        // Fully collapsed onto compact heading -> solid capsules.
        detailScroll.jumpTo(360);
        await tester.pump();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));
        expect(tester.widget<IconButton>(backIcon), same(backBefore));

        // Scroll back to top -> restores translucent over artwork.
        detailScroll.jumpTo(0);
        await tester.pump();
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));

        // Reduced motion snaps between capsuleOverHero and capsuleSolid with zero intermediate alpha.
        setHostState(() => reduced = true);
        await tester.pumpAndSettle();
        for (final offset in [0.0, 40.0, 80.0, 120.0, 180.0, 340.0]) {
          detailScroll.jumpTo(offset);
          await tester.pump();
          for (final color in capsuleColors()) {
            expect(
              color == chrome.capsuleOverHero || color == chrome.capsuleSolid,
              isTrue,
              reason: 'reduced motion must snap at offset $offset',
            );
          }
        }
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));
        detailScroll.jumpTo(0);
        await tester.pump();
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));

        // Tab switch to Explore (hub) resets to solid; Home preserves translucent banner;
        // returning to Library restores album translucency.
        await tester.tap(find.byIcon(Icons.explore_outlined));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        await tester.tap(find.byIcon(Icons.home_outlined));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));

        await tester.tap(find.byIcon(Icons.library_books_outlined));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleOverHero));

        // Back to Albums directory resets to solid.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        // No-art album stays solid at scroll 0.
        await tester.tap(find.byKey(const ValueKey(('album-card', 'lib-album-no-art'))));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        // Back to Albums -> Back to Library Hub -> Artists -> Artist detail stays solid.
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('library-open-artists')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Lina Mora'));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));

        // Re-tapping Library tab pops to root cleanly with solid capsules.
        await tester.tap(find.byIcon(Icons.library_books_rounded));
        await tester.pumpAndSettle();
        expect(capsuleColors(), everyElement(chrome.capsuleSolid));
        _expectClean(tester, 'Library CompactShell capsules ${brightness.name}');
      },
    );
  }
}
