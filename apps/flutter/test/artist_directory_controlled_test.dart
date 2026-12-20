import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/artist_directory.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';

import 'player_test_support.dart';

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

MusicDestination _artist(String id, String name, {bool liked = false, String? subtitle}) =>
    MusicDestination(id: id, title: name, artist: true, liked: liked, subtitle: subtitle);

Widget _wrap({
  required Widget child,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  bool disableAnimations = true,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: playerTheme(brightness),
  locale: locale,
  supportedLocales: const [Locale('fr'), Locale('en')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  builder: (context, inner) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
    child: DefaultAssetBundle(bundle: ArtworkBundle(), child: inner!),
  ),
  home: Scaffold(body: child),
);

void _expectBucketChip(
  WidgetTester tester,
  String bucket, {
  required bool selected,
  bool checkSemantics = true,
}) {
  final finder = find.byKey(ValueKey(('artist-index', bucket)));
  expect(finder, findsOneWidget, reason: 'expected bucket chip $bucket');
  final button = tester.widget<ExpressivePillButton>(finder);
  expect(button.selected, selected, reason: 'chip $bucket selected state');
  if (checkSemantics) {
    final data = tester.getSemantics(finder).getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue, reason: 'chip $bucket isButton');
    expect(
      data.flagsCollection.isSelected.toBoolOrNull(),
      selected,
      reason: 'chip $bucket semantics selected',
    );
    expect(data.hasAction(SemanticsAction.tap), isTrue, reason: 'chip $bucket tap action');
    expect(data.label, bucket, reason: 'chip $bucket semantics label');
  }
}

void _expectNoAllChip(WidgetTester tester) {
  final rail = find.byKey(const ValueKey('artist-index-rail'));
  for (final label in const ['All', 'Tout', 'Tous']) {
    expect(find.descendant(of: rail, matching: find.text(label)), findsNothing);
  }
}

void main() {
  testWidgets(
    'controlled artistIndex rail works across pages, filters single bucket, clears on re-tap, and omits All',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.binding.setSurfaceSize(const Size(412, 890));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final (locale, brightness) in const [
          (Locale('en'), Brightness.light),
          (Locale('fr'), Brightness.dark),
        ]) {
          final scroll = ScrollController();
          addTearDown(scroll.dispose);

          final fullIndex = ['A', 'M', 'Z', '#'];
          final pageOneOnlyA = [
            _artist('a1', 'Air', subtitle: '3 tracks'),
            _artist('a2', 'Alvvays', subtitle: '4 tracks'),
          ];
          final bucketZ = [_artist('z1', 'Zero 7', subtitle: '2 tracks')];
          final bucketM = [_artist('m1', 'M83', subtitle: '5 tracks')];

          String? selectedBucket;
          var artists = pageOneOnlyA;
          var view = ArtistDirectoryView.indexed;
          var busy = false;
          var failed = false;
          var more = true;
          final calls = <String?>[];

          late StateSetter rebuild;
          await tester.pumpWidget(
            _wrap(
              locale: locale,
              brightness: brightness,
              child: StatefulBuilder(
                builder: (context, setState) {
                  rebuild = setState;
                  return ArtistDirectoryPage(
                    scroll: scroll,
                    header: 78,
                    artists: artists,
                    favoritesOnly: false,
                    onFavoritesOnlyChanged: (_) {},
                    view: view,
                    onViewChanged: (next) => setState(() => view = next),
                    onOpenArtist: (_) {},
                    onToggleFavorite: (_) {},
                    scope: ('controlled', selectedBucket, view),
                    busy: busy,
                    failed: failed,
                    more: more,
                    onLoadMore: () {},
                    artistIndex: fullIndex,
                    selectedBucket: selectedBucket,
                    onBucketChanged: (next) {
                      calls.add(next);
                      setState(() {
                        selectedBucket = next;
                        more = next == null;
                        artists = switch (next) {
                          'Z' => bucketZ,
                          'M' => bucketM,
                          _ => pageOneOnlyA,
                        };
                      });
                    },
                  );
                },
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Complete index rail is visible even though page 1 only loaded 'A' artists.
          expect(find.byKey(const ValueKey('artist-index-rail')), findsOneWidget);
          _expectNoAllChip(tester);
          for (final bucket in fullIndex) {
            _expectBucketChip(tester, bucket, selected: false);
          }
          expect(find.text('Air'), findsOneWidget);
          expect(find.text('Zero 7'), findsNothing);

          // Tap 'Z' to filter to a single-bucket page; full index rail stays accessible with active indicator.
          await tester.tap(find.byKey(const ValueKey(('artist-index', 'Z'))));
          await tester.pumpAndSettle();
          expect(calls, ['Z']);
          expect(find.byKey(const ValueKey('artist-index-rail')), findsOneWidget);
          _expectNoAllChip(tester);
          _expectBucketChip(tester, 'A', selected: false);
          _expectBucketChip(tester, 'M', selected: false);
          _expectBucketChip(tester, 'Z', selected: true);
          _expectBucketChip(tester, '#', selected: false);
          expect(find.text('Zero 7'), findsOneWidget);
          expect(find.text('Air'), findsNothing);

          // Rail remains accessible while busy, failed, empty, or in grid view when a bucket is active.
          rebuild(() {
            artists = const [];
            busy = true;
          });
          await tester.pump();
          expect(find.byKey(const ValueKey('artist-index-rail')), findsOneWidget);
          _expectBucketChip(tester, 'Z', selected: true);

          rebuild(() {
            busy = false;
            failed = true;
          });
          await tester.pump();
          expect(find.byKey(const ValueKey('artist-index-rail')), findsOneWidget);
          _expectBucketChip(tester, 'Z', selected: true);

          rebuild(() {
            failed = false;
            artists = bucketZ;
            view = ArtistDirectoryView.grid;
          });
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('artist-index-rail')), findsOneWidget);
          _expectBucketChip(tester, 'Z', selected: true);

          // Switch directly from 'Z' to 'M' while filtered.
          await tester.tap(find.byKey(const ValueKey(('artist-index', 'M'))));
          await tester.pumpAndSettle();
          expect(calls, ['Z', 'M']);
          _expectBucketChip(tester, 'M', selected: true);
          _expectBucketChip(tester, 'Z', selected: false);
          expect(find.text('M83'), findsOneWidget);

          // Re-tap active 'M' chip to clear selection.
          await tester.tap(find.byKey(const ValueKey(('artist-index', 'M'))));
          await tester.pumpAndSettle();
          expect(calls, ['Z', 'M', null]);
          // Unfiltered grid hides the index rail, matching standalone grid layout.
          expect(find.byKey(const ValueKey('artist-index-rail')), findsNothing);

          // Switch back to indexed view: rail is visible with none selected and page 1 shown.
          await tester.tap(find.byKey(const ValueKey('artist-view-indexed')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('artist-index-rail')), findsOneWidget);
          for (final bucket in fullIndex) {
            _expectBucketChip(tester, bucket, selected: false);
          }
          expect(find.text('Air'), findsOneWidget);

          _expectClean(tester, 'controlled artist index ${locale.languageCode} $brightness');
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('controlled artistIndex rail guards duplicate same-frame taps and stale callbacks', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(412, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final scroll = ScrollController();
    addTearDown(scroll.dispose);

    var scope = 'scope-1';
    var favoritesOnly = false;
    var index = ['A', 'M', 'Z'];
    String? selectedBucket;
    var acceptChanges = false;
    final calls = <String?>[];

    late StateSetter rebuild;
    await tester.pumpWidget(
      _wrap(
        child: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return ArtistDirectoryPage(
              scroll: scroll,
              header: 78,
              artists: [_artist('a1', 'Air')],
              favoritesOnly: favoritesOnly,
              onFavoritesOnlyChanged: (_) {},
              view: ArtistDirectoryView.indexed,
              onViewChanged: (_) {},
              onOpenArtist: (_) {},
              onToggleFavorite: null,
              scope: scope,
              busy: false,
              failed: false,
              more: false,
              onLoadMore: () {},
              artistIndex: index,
              selectedBucket: selectedBucket,
              onBucketChanged: (next) {
                calls.add(next);
                if (acceptChanges) {
                  setState(() => selectedBucket = next);
                }
              },
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Duplicate synchronous invocation in the same frame fires only once.
    final chipZ = tester.widget<ExpressivePillButton>(
      find.byKey(const ValueKey(('artist-index', 'Z'))),
    );
    chipZ.onPressed!();
    chipZ.onPressed!();
    expect(calls, ['Z']);

    // Next frame resets the same-frame guard even when parent ignored the tap (not wedged).
    await tester.pump();
    acceptChanges = true;
    await tester.tap(find.byKey(const ValueKey(('artist-index', 'Z'))));
    await tester.pumpAndSettle();
    expect(calls, ['Z', 'Z']);
    expect(selectedBucket, 'Z');

    // Capture callback before scope change; stale callback must be ignored.
    final staleScopeCallback = tester
        .widget<ExpressivePillButton>(find.byKey(const ValueKey(('artist-index', 'M'))))
        .onPressed!;
    rebuild(() => scope = 'scope-2');
    await tester.pump();
    staleScopeCallback();
    expect(calls, ['Z', 'Z']);

    // Capture callback before favoritesOnly change; stale callback must be ignored.
    final staleFavCallback = tester
        .widget<ExpressivePillButton>(find.byKey(const ValueKey(('artist-index', 'A'))))
        .onPressed!;
    rebuild(() => favoritesOnly = true);
    await tester.pump();
    staleFavCallback();
    expect(calls, ['Z', 'Z']);

    // Capture callback before artistIndex removes bucket 'Z'; stale callback must be ignored.
    final staleIndexCallback = tester
        .widget<ExpressivePillButton>(find.byKey(const ValueKey(('artist-index', 'Z'))))
        .onPressed!;
    rebuild(() {
      index = ['A', 'M'];
      selectedBucket = null;
    });
    await tester.pump();
    staleIndexCallback();
    expect(calls, ['Z', 'Z']);

    // Held pointer over chip 'M' canceled when selection changes mid-press.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey(('artist-index', 'M')))),
    );
    await tester.pump();
    rebuild(() => selectedBucket = 'A');
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(calls, ['Z', 'Z']);
    expect(selectedBucket, 'A');

    _expectClean(tester, 'controlled artistIndex stale guards');
  });

  testWidgets(
    'standalone ArtistDirectoryPage preserves local jump fallback when artistIndex or callback omitted',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      final artists = [
        for (var i = 0; i < 8; i++) _artist('a$i', 'Alpha $i'),
        for (var i = 0; i < 8; i++) _artist('m$i', 'Metro $i'),
        for (var i = 0; i < 4; i++) _artist('z$i', 'Zephyr $i'),
      ];

      await tester.pumpWidget(
        _wrap(
          child: ArtistDirectoryPage(
            scroll: scroll,
            header: 78,
            artists: artists,
            favoritesOnly: false,
            onFavoritesOnlyChanged: (_) {},
            view: ArtistDirectoryView.indexed,
            onViewChanged: (_) {},
            onOpenArtist: (_) {},
            onToggleFavorite: null,
            scope: 'standalone',
            busy: false,
            failed: false,
            more: false,
            onLoadMore: () {},
            // Pass artistIndex without onBucketChanged -> must stay in local jump fallback.
            artistIndex: const ['A', 'M', 'Z'],
            selectedBucket: 'Z',
            onBucketChanged: null,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('artist-index-rail')), findsOneWidget);
      // In fallback mode, no chip is marked selected and tapping 'Z' scrolls locally.
      _expectBucketChip(tester, 'Z', selected: false, checkSemantics: false);
      expect(scroll.offset, 0.0);

      await tester.tap(find.byKey(const ValueKey(('artist-index', 'Z'))));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0.0));
      expect(find.text('Zephyr 0'), findsOneWidget);
      _expectClean(tester, 'standalone local jump fallback');
    },
  );
}
