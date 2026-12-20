import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/track_actions.dart';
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

Track _track(
  String id, {
  required String title,
  int? discNumber,
  int? trackNumber,
  String artist = 'Daft Punk',
}) => Track(
  id: id,
  title: title,
  artist: artist,
  liked: false,
  discNumber: discNumber,
  trackNumber: trackNumber,
);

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

TrackActions _actions() =>
    TrackActions(current: null, playing: false, play: (_) => () {}, favorite: (_) => () {});

void _expectDiscChip(
  WidgetTester tester,
  String keyName, {
  required bool selected,
  required String label,
}) {
  final finder = find.byKey(ValueKey(keyName));
  expect(finder, findsOneWidget, reason: 'expected disc chip $keyName');
  final button = tester.widget<ExpressivePillButton>(finder);
  expect(button.selected, selected, reason: '$keyName selected');
  final data = tester.getSemantics(finder).getSemanticsData();
  expect(data.flagsCollection.isButton, isTrue, reason: '$keyName isButton');
  expect(
    data.flagsCollection.isSelected.toBoolOrNull(),
    selected,
    reason: '$keyName semantics selected',
  );
  expect(data.label, label, reason: '$keyName semantics label');
}

void _expectNoAllChip(WidgetTester tester) {
  final rail = find.byKey(const ValueKey('destination-disc-rail'));
  expect(find.byKey(const ValueKey('destination-disc-all')), findsNothing);
  for (final label in const ['All', 'Tout', 'Tous']) {
    expect(find.descendant(of: rail, matching: find.text(label)), findsNothing);
  }
}

void main() {
  testWidgets(
    'controlled disc chips render when first disc fills page and when selected disc rows are unloaded',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.binding.setSurfaceSize(const Size(412, 890));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final (locale, brightness, disc1Label, disc2Label, otherLabel, loadingText, failedText)
            in const [
              (
                Locale('en'),
                Brightness.light,
                'Disc 1',
                'Disc 2',
                'Other tracks',
                'Loading tracks…',
                'Tracks unavailable',
              ),
              (
                Locale('fr'),
                Brightness.dark,
                'Disque 1',
                'Disque 2',
                'Autres titres',
                'Chargement des titres…',
                'Titres indisponibles',
              ),
            ]) {
          final scroll = ScrollController();
          addTearDown(scroll.dispose);

          final destination = MusicDestination(
            id: 'album-controlled',
            title: 'Alive Anthology',
            subtitle: 'Daft Punk',
            artist: false,
            liked: false,
          );
          final disc1Page = [
            _track('d1t1', title: 'Robot Rock', discNumber: 1, trackNumber: 1),
            _track('d1t2', title: 'Technologic', discNumber: 1, trackNumber: 2),
          ];
          final disc2Page = [
            _track('d2t1', title: 'Around the World', discNumber: 2, trackNumber: 1),
          ];

          var tracks = disc1Page;
          int? selectedDisc;
          var loading = false;
          var failed = false;
          var hasMore = true;
          var loadMoreCalls = 0;
          var retryCalls = 0;
          final discCalls = <int?>[];

          late StateSetter rebuild;
          await tester.pumpWidget(
            _wrap(
              locale: locale,
              brightness: brightness,
              child: StatefulBuilder(
                builder: (context, setState) {
                  rebuild = setState;
                  return DestinationDetail(
                    destination: destination,
                    tracks: tracks,
                    discs: const [1, 2, 0],
                    selectedDisc: selectedDisc,
                    onDiscChanged: (next) {
                      discCalls.add(next);
                      setState(() {
                        selectedDisc = next;
                        if (next == 2) {
                          tracks = const [];
                          loading = true;
                          failed = false;
                          hasMore = false;
                        } else if (next == null) {
                          tracks = disc1Page;
                          loading = false;
                          failed = false;
                          hasMore = true;
                        }
                      });
                    },
                    actions: _actions(),
                    header: 78,
                    scroll: scroll,
                    onFavorite: null,
                    onLoadMore: hasMore ? () => loadMoreCalls++ : null,
                    loading: loading,
                    failed: failed,
                    onRetry: () => retryCalls++,
                  );
                },
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Page 1 only has Disc 1 rows, yet all 3 disc chips are visible (no All chip).
          expect(find.byKey(const ValueKey('destination-disc-rail')), findsOneWidget);
          _expectNoAllChip(tester);
          _expectDiscChip(tester, 'destination-disc-1', selected: false, label: disc1Label);
          _expectDiscChip(tester, 'destination-disc-2', selected: false, label: disc2Label);
          _expectDiscChip(tester, 'destination-disc-other', selected: false, label: otherLabel);
          expect(find.text('Robot Rock'), findsOneWidget);
          // Only Disc 1 has loaded rows, so only Disc 1 heading renders (not an empty Disc 2 heading).
          expect(find.text(disc1Label), findsNWidgets(2)); // chip + section heading
          expect(find.text(disc2Label), findsOneWidget); // chip only

          // Tap Disc 2 -> rows are not loaded yet (tracks empty, loading=true), chips stay visible.
          await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
          await tester.pump();
          expect(discCalls, [2]);
          expect(find.byKey(const ValueKey('destination-disc-rail')), findsOneWidget);
          _expectDiscChip(tester, 'destination-disc-2', selected: true, label: disc2Label);
          expect(find.text(loadingText), findsOneWidget);
          expect(find.text('Robot Rock'), findsNothing);

          // Disc 2 fails to load while still empty -> error + retry shown, chips still visible.
          rebuild(() {
            loading = false;
            failed = true;
          });
          await tester.pump();
          expect(find.text(failedText), findsOneWidget);
          expect(find.byKey(const ValueKey('destination-retry')), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('destination-retry')));
          await tester.pump();
          expect(retryCalls, 1);
          _expectDiscChip(tester, 'destination-disc-2', selected: true, label: disc2Label);

          // Selected disc rows missing while tracks still only hold Disc 1 + hasMore=true:
          // Disc 1 rows must NOT leak through, Load More shown once, chips stay visible.
          rebuild(() {
            failed = false;
            loading = false;
            tracks = disc1Page;
            hasMore = true;
          });
          await tester.pump();
          expect(find.text('Robot Rock'), findsNothing);
          expect(find.byKey(const ValueKey('destination-load-more')), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('destination-load-more')));
          await tester.pump();
          expect(loadMoreCalls, 1);

          // Disc 2 page finishes loading -> Disc 2 track renders and hero omits partial track count.
          rebuild(() {
            tracks = disc2Page;
            hasMore = false;
          });
          await tester.pumpAndSettle();
          expect(find.text('Around the World'), findsOneWidget);
          expect(find.text('Robot Rock'), findsNothing);
          expect(find.textContaining('1 track'), findsNothing);
          expect(find.textContaining('1 titre'), findsNothing);

          // Tap Disc 2 again -> clears selection back to null.
          await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
          await tester.pumpAndSettle();
          expect(discCalls, [2, null]);
          _expectDiscChip(tester, 'destination-disc-2', selected: false, label: disc2Label);
          expect(find.text('Robot Rock'), findsOneWidget);

          _expectClean(tester, 'controlled disc chips ${locale.languageCode} $brightness');
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('controlled disc mode delegates ownership to parent and guards stale callbacks', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(412, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final scroll = ScrollController();
    addTearDown(scroll.dispose);

    var destination = MusicDestination(
      id: 'album-a',
      title: 'Album A',
      artist: false,
      liked: false,
    );
    var discs = <int>[1, 2];
    int? selectedDisc;
    var acceptSelection = false;
    final calls = <int?>[];

    late StateSetter rebuild;
    await tester.pumpWidget(
      _wrap(
        child: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return DestinationDetail(
              destination: destination,
              tracks: [
                _track('t1', title: 'Track 1', discNumber: 1, trackNumber: 1),
                _track('t2', title: 'Track 2', discNumber: 2, trackNumber: 1),
              ],
              discs: discs,
              selectedDisc: selectedDisc,
              onDiscChanged: (next) {
                calls.add(next);
                if (acceptSelection) {
                  setState(() => selectedDisc = next);
                }
              },
              actions: _actions(),
              header: 78,
              scroll: scroll,
              onFavorite: null,
              onLoadMore: null,
              loading: false,
              failed: false,
              onRetry: null,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Parent ignores selection change -> widget does NOT mutate internal selection.
    final disc2Button = tester.widget<ExpressivePillButton>(
      find.byKey(const ValueKey('destination-disc-2')),
    );
    disc2Button.onPressed!();
    // Duplicate synchronous invocation in same frame is blocked.
    disc2Button.onPressed!();
    await tester.pump();
    expect(calls, [2]);
    expect(
      tester
          .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
          .selected,
      isFalse,
    );
    expect(find.text('Track 1'), findsOneWidget);
    expect(find.text('Track 2'), findsOneWidget);

    // Next frame allows a fresh tap (not wedged) when parent accepts selection.
    acceptSelection = true;
    await tester.tap(find.byKey(const ValueKey('destination-disc-2')));
    await tester.pumpAndSettle();
    expect(calls, [2, 2]);
    expect(selectedDisc, 2);
    expect(find.text('Track 1'), findsNothing);
    expect(find.text('Track 2'), findsOneWidget);

    // Stale callback captured before destination switch is ignored.
    final staleDestinationCallback = tester
        .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-1')))
        .onPressed!;
    rebuild(() {
      destination = MusicDestination(id: 'album-b', title: 'Album B', artist: false, liked: false);
      selectedDisc = null;
    });
    await tester.pump();
    staleDestinationCallback();
    expect(calls, [2, 2]);

    // Stale callback captured before discs change is ignored.
    final staleDiscsCallback = tester
        .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-2')))
        .onPressed!;
    rebuild(() => discs = const [1, 2, 3]);
    await tester.pump();
    staleDiscsCallback();
    expect(calls, [2, 2]);

    // Held pointer over Disc 2 cancels when selectedDisc changes mid-press.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('destination-disc-2'))),
    );
    await tester.pump();
    rebuild(() => selectedDisc = 1);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(calls, [2, 2]);
    expect(selectedDisc, 1);

    _expectClean(tester, 'controlled disc ownership and stale guards');
  });

  testWidgets(
    'standalone mode preserves internal disc toggle with explicit discs and nullable onRetry omits dead Retry button',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      var failed = false;
      VoidCallback? onRetry;
      var tracks = [_track('d1t1', title: 'First Disc Song', discNumber: 1, trackNumber: 1)];

      late StateSetter rebuild;
      await tester.pumpWidget(
        _wrap(
          child: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return DestinationDetail(
                destination: MusicDestination(
                  id: 'album-standalone',
                  title: 'Standalone Set',
                  artist: false,
                  liked: false,
                ),
                tracks: tracks,
                // Explicit discs without onDiscChanged -> standalone internal selection mode.
                discs: const [1, 2],
                actions: _actions(),
                header: 78,
                scroll: scroll,
                onFavorite: null,
                onLoadMore: null,
                loading: false,
                failed: failed,
                onRetry: onRetry,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Disc chips render from explicit discs even though only Disc 1 is currently in tracks.
      expect(find.byKey(const ValueKey('destination-disc-rail')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('destination-disc-1')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-1')))
            .selected,
        isTrue,
      );
      expect(find.text('First Disc Song'), findsOneWidget);

      // Re-tap Disc 1 clears standalone selection.
      await tester.tap(find.byKey(const ValueKey('destination-disc-1')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ExpressivePillButton>(find.byKey(const ValueKey('destination-disc-1')))
            .selected,
        isFalse,
      );

      // Failed state with onRetry: null shows unavailable message without Retry button.
      rebuild(() {
        tracks = const [];
        failed = true;
        onRetry = null;
      });
      await tester.pumpAndSettle();
      expect(find.text('Tracks unavailable'), findsOneWidget);
      expect(find.byKey(const ValueKey('destination-retry')), findsNothing);

      // Providing onRetry renders the Retry button.
      var retried = 0;
      rebuild(() => onRetry = () => retried++);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('destination-retry')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('destination-retry')));
      await tester.pump();
      expect(retried, 1);

      _expectClean(tester, 'standalone explicit discs and nullable onRetry');
    },
  );
}
