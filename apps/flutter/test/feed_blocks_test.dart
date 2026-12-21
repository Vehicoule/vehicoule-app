import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/cover.dart';
import 'package:vehicoule/music/media_card.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/music/media_collection.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music/weighted_card_carousel.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/connected_button_group.dart';
import 'package:vehicoule/ui/edge_tuck.dart';
import 'package:vehicoule/ui/press.dart';
import 'package:vehicoule/ui/text.dart';
import 'package:vehicoule/ui/top_bar.dart';

import 'player_test_support.dart';

Future<void> _mountFeed(
  WidgetTester tester, {
  required List<Widget> slivers,
  ScrollController? controller,
  bool bindViewportScroll = false,
  double header = 0,
  double? gutter,
  Size size = const Size(400, 890),
  double textScale = 1.0,
  bool spacing = false,
  bool disableAnimations = true,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('fr'),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(brightness),
      locale: locale,
      supportedLocales: const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
          lineHeightScaleFactorOverride: spacing ? 1.65 : null,
          letterSpacingOverride: spacing ? 2 : null,
          boldText: spacing,
          devicePixelRatio: 3,
        ),
        child: DefaultAssetBundle(
          bundle: ArtworkBundle(),
          child: Scaffold(
            body: LayoutBuilder(
              builder: (_, bounds) => FeedViewport(
                header: header,
                width: bounds.maxWidth,
                gutter: gutter ?? compactGutter(bounds.maxWidth),
                height: bounds.maxHeight,
                scroll: bindViewportScroll ? controller : null,
                child: ScrollNotificationObserver(
                  child: CustomScrollView(controller: controller, slivers: slivers),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

BorderRadius _superellipseRadiusOf(WidgetTester tester, Finder materialFinder) {
  final material = tester.widget<Material>(materialFinder);
  expect(material.shape, isA<RoundedSuperellipseBorder>());
  return (material.shape! as RoundedSuperellipseBorder).borderRadius.resolve(TextDirection.ltr);
}

List<PictureLayer> _directPictures(ContainerLayer layer) {
  final pictures = <PictureLayer>[];
  void walk(ContainerLayer node) {
    for (var child = node.firstChild; child != null; child = child.nextSibling) {
      if (child is PictureLayer) {
        pictures.add(child);
      } else if (child is ContainerLayer && child is! OffsetLayer) {
        walk(child);
      }
    }
  }

  walk(layer);
  return pictures;
}

bool _picturesChanged(List<PictureLayer>? before, List<PictureLayer>? after) {
  if (before == null || after == null) return before != after;
  if (before.length != after.length) return true;
  for (var i = 0; i < before.length; i++) {
    if (!identical(before[i], after[i])) return true;
  }
  return false;
}

List<PictureLayer>? _snapshotBoundary(RenderObject boundary) {
  final layer = boundary.debugLayer;
  return layer is ContainerLayer ? _directPictures(layer) : null;
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('French headings, badges and rank changes at 200% in $brightness', (t) async {
      await _mountFeed(
        t,
        brightness: brightness,
        size: const Size(280, 890),
        textScale: 2,
        slivers: [
          const SliverToBoxAdapter(child: FeedHeadingBox(title: 'Albums')),
          const SliverToBoxAdapter(child: SubpageHeaderBar(title: 'Nouveautés')),
          const SliverToBoxAdapter(
            child: MediaCardSemantics(
              item: MediaCardItem(title: 'Piano', badge: 'Tendance', pressIdentity: 1, onTap: null),
              child: SizedBox(height: 48),
            ),
          ),
          SliverToBoxAdapter(
            child: TrackMediaRow(
              track: playerTracks().first,
              first: true,
              last: true,
              selected: false,
              active: false,
              playIdentity: 1,
              onPlay: null,
              onFavorite: null,
              rank: 1,
              rankDelta: 2,
              deltaSemanticLabel: 'Gain de deux places',
            ),
          ),
        ],
      );
      for (final title in ['Albums', 'Nouveautés']) {
        expect(
          t.getSemantics(find.text(title)).getSemanticsData().flagsCollection.isHeader,
          isTrue,
        );
      }
      final title = t.renderObject<RenderParagraph>(find.text('Nouveautés'));
      expect(
        title.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 10)),
        hasLength(1),
      );
      expect(title.didExceedMaxLines, isFalse);
      expect(find.bySemanticsLabel('Piano, Tendance'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Gain de deux places')), findsOneWidget);
    });
  }

  group('TrackActions, FavoriteButton & ActiveEqualizer', () {
    test('TrackActions computes activeId, selection, and scoped playIdentity', () {
      final tracks = playerTracks().take(2).toList();
      final playing = TrackActions(
        current: tracks[0],
        playbackIdentity: 'session-1',
        playing: true,
        play: (t) => t.id == tracks[0].id ? () {} : null,
        favorite: (_) => () {},
      );
      expect(playing.currentId, tracks[0].id);
      expect(playing.activeId, tracks[0].id);
      expect(playing.isSelected(tracks[0]), isTrue);
      expect(playing.isSelected(tracks[1]), isFalse);
      expect(playing.isActive(tracks[0]), isTrue);
      expect(playing.isActive(tracks[1]), isFalse);
      expect(
        playing.playIdentity(tracks[0]),
        trackPlayIdentity('session-1', tracks[0], tracks[0], true),
      );
      expect(playing.playIdentity(tracks[0], 'repeat'), (
        'repeat',
        trackPlayIdentity('session-1', tracks[0], tracks[0], true),
      ));

      final disabled = TrackActions(
        current: tracks[0],
        playing: true,
        play: (_) => null,
        favorite: (_) => null,
      );
      expect(disabled.activeId, isNull);
      expect(disabled.isActive(tracks[0]), isFalse);
    });

    testWidgets('FavoriteButton scopes ExpressiveIconButton to track.id', (tester) async {
      final tracks = playerTracks().take(2).toList();
      tracks[0].liked = false;
      tracks[1].liked = true;
      final current = ValueNotifier<Track>(tracks[0]);
      addTearDown(current.dispose);
      var taps = 0;

      await _mountFeed(
        tester,
        disableAnimations: false,
        slivers: [
          SliverToBoxAdapter(
            child: ValueListenableBuilder<Track>(
              valueListenable: current,
              builder: (_, track, _) => FavoriteButton(track: track, onPressed: () => taps++),
            ),
          ),
        ],
      );

      final btn0 = tester.widget<ExpressiveIconButton>(find.byType(ExpressiveIconButton));
      expect(btn0.itemScope, tracks[0].id);
      expect(btn0.selected, isFalse);

      // Recycling to a different track swaps scope cleanly without launching a pop spring.
      current.value = tracks[1];
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      final btn1 = tester.widget<ExpressiveIconButton>(find.byType(ExpressiveIconButton));
      expect(btn1.itemScope, tracks[1].id);
      expect(btn1.selected, isTrue);

      await tester.tap(find.byType(IconButton));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('ActiveEqualizer runs when visible and sleeps when scrolled off-screen', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await _mountFeed(
        tester,
        controller: controller,
        bindViewportScroll: true,
        disableAnimations: false,
        size: const Size(400, 500),
        slivers: const [
          SliverToBoxAdapter(child: SizedBox(height: 60, child: ActiveEqualizer(card: true))),
          SliverToBoxAdapter(child: SizedBox(height: 1200)),
        ],
      );

      final eqBoundary = tester.renderObject(
        find
            .ancestor(
              of: find.byKey(const ValueKey('playing-bars')),
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );

      // Zero VSYNC ticker callbacks — the shared clock uses Timer.periodic.
      expect(tester.binding.transientCallbackCount, 0);

      // While visible, pumping 40 ms advances the 33 ms timer and repaints.
      var repaints = 0;
      for (var i = 0; i < 5; i++) {
        final before = _snapshotBoundary(eqBoundary);
        await tester.pump(const Duration(milliseconds: 40));
        if (_picturesChanged(before, _snapshotBoundary(eqBoundary))) repaints++;
      }
      expect(repaints, greaterThan(0), reason: 'Equalizer should repaint while visible');
      expect(tester.binding.transientCallbackCount, 0);

      // Scrolled off-screen: no repaints, zero VSYNC callbacks, timer cancelled.
      controller.jumpTo(400);
      await tester.pump();
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      var offscreenRepaints = 0;
      for (var i = 0; i < 3; i++) {
        final before = _snapshotBoundary(eqBoundary);
        await tester.pump(const Duration(milliseconds: 100));
        if (_picturesChanged(before, _snapshotBoundary(eqBoundary))) offscreenRepaints++;
      }
      expect(offscreenRepaints, 0, reason: 'Off-screen equalizer must not repaint');
      expect(tester.binding.transientCallbackCount, 0);

      // Scrolled back on-screen: repainting resumes with zero VSYNC callbacks.
      controller.jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      var resumedRepaints = 0;
      for (var i = 0; i < 5; i++) {
        final before = _snapshotBoundary(eqBoundary);
        await tester.pump(const Duration(milliseconds: 40));
        if (_picturesChanged(before, _snapshotBoundary(eqBoundary))) resumedRepaints++;
      }
      expect(resumedRepaints, greaterThan(0), reason: 'Equalizer should resume repainting');
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('ActiveEqualizer respects TickerMode and shares phase across instances', (
      tester,
    ) async {
      final tickerEnabled = ValueNotifier(true);
      addTearDown(tickerEnabled.dispose);
      await _mountFeed(
        tester,
        disableAnimations: false,
        size: const Size(400, 500),
        slivers: [
          SliverToBoxAdapter(
            child: ValueListenableBuilder<bool>(
              valueListenable: tickerEnabled,
              builder: (_, enabled, _) => TickerMode(
                enabled: enabled,
                child: const Column(
                  children: [
                    SizedBox(height: 60, child: ActiveEqualizer(card: true)),
                    SizedBox(height: 60, child: ActiveEqualizer(card: true)),
                  ],
                ),
              ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 1200)),
        ],
      );

      final boundaries = find.byKey(const ValueKey('playing-bars')).evaluate().map((e) {
        RenderObject? node = e.renderObject;
        while (node != null && node is! RenderRepaintBoundary) {
          node = node.parent;
        }
        return node!;
      }).toList();
      expect(boundaries, hasLength(2));

      // Both visible: zero VSYNC callbacks, both repaint in sync.
      expect(tester.binding.transientCallbackCount, 0);
      var repaints0 = 0;
      var repaints1 = 0;
      for (var i = 0; i < 5; i++) {
        final before0 = _snapshotBoundary(boundaries[0]);
        final before1 = _snapshotBoundary(boundaries[1]);
        await tester.pump(const Duration(milliseconds: 40));
        if (_picturesChanged(before0, _snapshotBoundary(boundaries[0]))) repaints0++;
        if (_picturesChanged(before1, _snapshotBoundary(boundaries[1]))) repaints1++;
      }
      expect(repaints0, greaterThan(0));
      expect(repaints1, greaterThan(0));
      expect(repaints0, repaints1, reason: 'Both instances share the same phase clock');
      expect(tester.binding.transientCallbackCount, 0);

      // TickerMode disabled: repaints stop, timer cancelled.
      tickerEnabled.value = false;
      await tester.pump();
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      var mutedRepaints = 0;
      for (var i = 0; i < 3; i++) {
        final before0 = _snapshotBoundary(boundaries[0]);
        final before1 = _snapshotBoundary(boundaries[1]);
        await tester.pump(const Duration(milliseconds: 100));
        if (_picturesChanged(before0, _snapshotBoundary(boundaries[0]))) mutedRepaints++;
        if (_picturesChanged(before1, _snapshotBoundary(boundaries[1]))) mutedRepaints++;
      }
      expect(mutedRepaints, 0, reason: 'TickerMode.disabled must stop all repaints');
      expect(tester.binding.transientCallbackCount, 0);

      // Re-enable: repainting resumes.
      tickerEnabled.value = true;
      await tester.pump();
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      var resumedRepaints = 0;
      for (var i = 0; i < 5; i++) {
        final before0 = _snapshotBoundary(boundaries[0]);
        await tester.pump(const Duration(milliseconds: 40));
        if (_picturesChanged(before0, _snapshotBoundary(boundaries[0]))) resumedRepaints++;
      }
      expect(resumedRepaints, greaterThan(0), reason: 'Re-enabling TickerMode resumes repaints');
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('ActiveEqualizer pauses shared clock while app is backgrounded and resumes', (
      tester,
    ) async {
      try {
        await _mountFeed(
          tester,
          disableAnimations: false,
          size: const Size(400, 500),
          slivers: const [
            SliverToBoxAdapter(child: SizedBox(height: 60, child: ActiveEqualizer(card: true))),
          ],
        );
        expect(ActiveEqualizer.subscriberCount, 1);
        expect(ActiveEqualizer.clockRunning, isTrue);

        final boundary = find.byKey(const ValueKey('playing-bars')).evaluate().map((e) {
          RenderObject? node = e.renderObject;
          while (node != null && node is! RenderRepaintBoundary) {
            node = node.parent;
          }
          return node!;
        }).single;

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(ActiveEqualizer.subscriberCount, 1);
        expect(ActiveEqualizer.clockRunning, isFalse);

        var bgRepaints = 0;
        for (var i = 0; i < 3; i++) {
          final before = _snapshotBoundary(boundary);
          await tester.pump(const Duration(milliseconds: 100));
          if (_picturesChanged(before, _snapshotBoundary(boundary))) bgRepaints++;
        }
        expect(bgRepaints, 0, reason: 'Backgrounded app must not run the equalizer timer');

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(ActiveEqualizer.clockRunning, isTrue);

        var resumedRepaints = 0;
        for (var i = 0; i < 5; i++) {
          final before = _snapshotBoundary(boundary);
          await tester.pump(const Duration(milliseconds: 40));
          if (_picturesChanged(before, _snapshotBoundary(boundary))) resumedRepaints++;
        }
        expect(resumedRepaints, greaterThan(0));
        expect(tester.binding.transientCallbackCount, 0);
      } finally {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
    });
  });

  group('TrackMediaRow & MediaRows', () {
    testWidgets(
      'applies concentric 24/10 G2 corners, G2 cover clips, stacked 32 dp rank/delta, and callbacks',
      (tester) async {
        final tracks = playerTracks().take(3).toList();
        final played = <String>[];
        final favorited = <String>[];
        final actions = TrackActions(
          current: tracks[0],
          playing: false,
          play: (t) =>
              () => played.add(t.id),
          favorite: (t) =>
              () => favorited.add(t.id),
        );

        await _mountFeed(
          tester,
          slivers: [
            MediaCollection.rows(
              tracks: tracks,
              actions: actions,
              startRank: 4,
              rankDeltas: const [2, 0, -1],
            ),
          ],
        );

        expect(tester.takeException(), isNull);
        expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);

        final cards = find.descendant(
          of: find.byType(TrackMediaRow),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Material &&
                w.type == MaterialType.canvas &&
                w.shape is RoundedSuperellipseBorder,
          ),
        );
        expect(cards, findsNWidgets(3));

        // Grouped G2 corners: 24/10, 10/10, 10/24.
        final r0 = _superellipseRadiusOf(tester, cards.at(0));
        expect(r0.topLeft.x, AppRadius.card);
        expect(r0.topRight.x, AppRadius.card);
        expect(r0.bottomLeft.x, AppRadius.groupInner);
        expect(r0.bottomRight.x, AppRadius.groupInner);

        final r1 = _superellipseRadiusOf(tester, cards.at(1));
        expect(r1.topLeft.x, AppRadius.groupInner);
        expect(r1.topRight.x, AppRadius.groupInner);
        expect(r1.bottomLeft.x, AppRadius.groupInner);
        expect(r1.bottomRight.x, AppRadius.groupInner);

        final r2 = _superellipseRadiusOf(tester, cards.at(2));
        expect(r2.topLeft.x, AppRadius.groupInner);
        expect(r2.topRight.x, AppRadius.groupInner);
        expect(r2.bottomLeft.x, AppRadius.card);
        expect(r2.bottomRight.x, AppRadius.card);

        // Ranked 50x50 covers use G2 ClipRSuperellipse with AppRadius.thumbInner (8).
        expect(
          find.descendant(of: find.byType(TrackMediaRow), matching: find.byType(ClipRRect)),
          findsNothing,
        );
        final thumbClips = tester
            .widgetList<ClipRSuperellipse>(
              find.descendant(
                of: find.byType(TrackMediaRow),
                matching: find.byType(ClipRSuperellipse),
              ),
            )
            .toList();
        expect(thumbClips, hasLength(3));
        for (final clip in thumbClips) {
          expect(clip.borderRadius, BorderRadius.circular(AppRadius.thumbInner));
        }

        // Stacked rank numbers 4, 5, 6: up arrow, 4x4 circle dot (no remove_rounded), down arrow.
        expect(find.text('4'), findsOneWidget);
        expect(find.text('5'), findsOneWidget);
        expect(find.text('6'), findsOneWidget);
        expect(find.byIcon(Icons.arrow_drop_up_rounded), findsOneWidget);
        expect(find.byIcon(Icons.arrow_drop_down_rounded), findsOneWidget);
        expect(find.byIcon(Icons.remove_rounded), findsNothing);
        expect(
          find.descendant(
            of: find.byType(TrackMediaRow),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is DecoratedBox && (w.decoration as BoxDecoration?)?.shape == BoxShape.circle,
            ),
          ),
          findsOneWidget,
        );

        // Play callback on row tap.
        await tester.tap(find.text(tracks[0].title));
        await tester.pump();
        expect(played, [tracks[0].id]);

        // Favorite callback on heart tap (without triggering row play).
        final favButtons = find.descendant(
          of: find.byType(TrackMediaRow),
          matching: find.byType(IconButton),
        );
        await tester.tap(favButtons.at(1));
        await tester.pump();
        expect(favorited, [tracks[1].id]);
        expect(played, [tracks[0].id]);

        // Unranked rows give concentric 15 dp outer G2 corners on first/last thumbnails.
        await _mountFeed(
          tester,
          slivers: [MediaCollection.rows(tracks: tracks, actions: actions)],
        );
        expect(
          find.descendant(of: find.byType(TrackMediaRow), matching: find.byType(ClipRRect)),
          findsNothing,
        );
        final unrankedClips = tester
            .widgetList<ClipRSuperellipse>(
              find.descendant(
                of: find.byType(TrackMediaRow),
                matching: find.byType(ClipRSuperellipse),
              ),
            )
            .toList();
        expect(unrankedClips, hasLength(3));
        const outerThumb = Radius.circular(15);
        const innerThumb = Radius.circular(AppRadius.thumbInner);
        expect(
          unrankedClips[0].borderRadius,
          const BorderRadius.only(
            topLeft: outerThumb,
            bottomLeft: innerThumb,
            topRight: innerThumb,
            bottomRight: innerThumb,
          ),
        );
        expect(unrankedClips[1].borderRadius, BorderRadius.circular(AppRadius.thumbInner));
        expect(
          unrankedClips[2].borderRadius,
          const BorderRadius.only(
            topLeft: innerThumb,
            bottomLeft: outerThumb,
            topRight: innerThumb,
            bottomRight: innerThumb,
          ),
        );
      },
    );

    testWidgets('PressGuard cancels held tap when playIdentity changes mid-press', (tester) async {
      final track = playerTracks().first;
      final identity = ValueNotifier<int>(1);
      addTearDown(identity.dispose);
      var plays = 0;

      await _mountFeed(
        tester,
        slivers: [
          SliverToBoxAdapter(
            child: ValueListenableBuilder<int>(
              valueListenable: identity,
              builder: (_, id, _) => TrackMediaRow(
                track: track,
                first: true,
                last: true,
                selected: false,
                active: false,
                playIdentity: id,
                onPlay: () => plays++,
                onFavorite: () {},
              ),
            ),
          ),
        ],
      );

      final gesture = await tester.startGesture(tester.getCenter(find.text(track.title)));
      await tester.pump();
      identity.value = 2;
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(plays, 0);

      await tester.tap(find.text(track.title));
      await tester.pump();
      expect(plays, 1);
    });
  });

  group('MediaColumns', () {
    testWidgets('snap follows both width changes on the mounted Scrollable', (tester) async {
      const key = ValueKey('resize-columns');
      final tracks = playerTracks();
      await _mountFeed(
        tester,
        gutter: 14,
        slivers: [
          SliverToBoxAdapter(
            child: MediaCollection.columns(
              listKey: key,
              tracks: tracks,
              rowsPerColumn: 1,
              actions: TrackActions(
                current: null,
                playing: false,
                play: (_) => () {},
                favorite: (_) => () {},
              ),
            ),
          ),
        ],
      );
      expect(tracks.length, greaterThanOrEqualTo(3));
      final scroll = find.descendant(of: find.byKey(key), matching: find.byType(Scrollable));
      final state = tester.state<ScrollableState>(scroll);
      for (final width in [280.0, 400.0]) {
        await tester.binding.setSurfaceSize(Size(width, 890));
        await tester.pumpAndSettle();
        expect(tester.state<ScrollableState>(scroll), same(state));
        final step = (width - 28) * .88 + 10;
        state.position.jumpTo(step * .8);
        await tester.pumpAndSettle();
        expect(state.position.pixels, closeTo(step, .1));
        state.position.jumpTo(0);
        await tester.pumpAndSettle();
      }
    });

    testWidgets('uses per-row EdgeActions(row, r=24), scrolls to page 2, and plays page 2 track', (
      tester,
    ) async {
      final tracks = playerTracks().take(6).toList();
      final played = <String>[];
      const listKey = ValueKey('columns-carousel');

      await _mountFeed(
        tester,
        slivers: [
          SliverToBoxAdapter(
            child: MediaCollection.columns(
              listKey: listKey,
              tracks: tracks,
              actions: TrackActions(
                current: null,
                playing: false,
                play: (t) =>
                    () => played.add(t.id),
                favorite: (_) => () {},
              ),
            ),
          ),
        ],
      );

      expect(tester.takeException(), isNull);
      final rowEdges = find.descendant(
        of: find.byType(MediaColumns),
        matching: find.byType(EdgeActions),
      );
      expect(rowEdges, findsNWidgets(6));
      for (final edge in tester.widgetList<EdgeActions>(rowEdges)) {
        expect(edge.kind, EdgeKind.row);
        expect(edge.radius, AppRadius.card);
      }

      expect(find.text(tracks[0].title), findsOneWidget);
      expect(find.text(tracks[2].title), findsOneWidget);

      await tester.drag(find.byKey(listKey), const Offset(-340, 0));
      await tester.pumpAndSettle();

      expect(find.text(tracks[4].title), findsOneWidget);
      await tester.tap(find.text(tracks[4].title));
      await tester.pump();
      expect(played, [tracks[4].id]);
    });

    testWidgets('zero overflow at 280 dp width with 2.0x textScale and accessibility spacing', (
      tester,
    ) async {
      final tracks = playerTracks().take(6).toList();

      await _mountFeed(
        tester,
        size: const Size(280, 640),
        textScale: 2.0,
        spacing: true,
        slivers: [
          SliverToBoxAdapter(
            child: MediaCollection.columns(
              listKey: const ValueKey('narrow-columns'),
              tracks: tracks,
              actions: TrackActions(
                current: null,
                playing: false,
                play: (_) => () {},
                favorite: (_) => () {},
              ),
            ),
          ),
        ],
      );

      expect(tester.takeException(), isNull);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
    });
  });

  group('WeightedCardCarousel', () {
    List<MediaCardItem> makeItems(
      List<Track> tracks, {
      required void Function(String) onTap,
      int identityVersion = 0,
    }) => [
      for (final (i, track) in tracks.indexed)
        MediaCardItem(
          title: track.title,
          subtitle: track.artist,
          artworkAsset: track.artworkAsset,
          pressIdentity: (track.id, identityVersion),
          onTap: () => onTap(track.id),
          badge: '#${i + 1}',
        ),
    ];

    testWidgets(
      'uses custom Scrollable [7, 3] layout, per-card EdgeActions, EdgeTuck label indicators, zero LayoutBuilder inside cards, tap-peeking-to-focus, and PressGuard',
      (tester) async {
        final tracks = playerTracks().take(4).toList();
        final tapped = <String>[];
        final version = ValueNotifier<int>(0);
        addTearDown(version.dispose);
        const carouselKey = ValueKey('weighted-carousel');

        await _mountFeed(
          tester,
          size: const Size(400, 890),
          slivers: [
            SliverToBoxAdapter(
              child: ValueListenableBuilder<int>(
                valueListenable: version,
                builder: (_, v, _) => WeightedCardCarousel(
                  carouselKey: carouselKey,
                  items: makeItems(tracks, onTap: tapped.add, identityVersion: v),
                ),
              ),
            ),
          ],
        );

        expect(tester.takeException(), isNull);
        expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
        expect(find.byType(CarouselView), findsNothing);

        final scrollableFinder = find.byKey(carouselKey);
        expect(scrollableFinder, findsOneWidget);
        final scrollable = tester.widget<Scrollable>(scrollableFinder);
        expect(scrollable.axisDirection, AxisDirection.right);
        expect(scrollable.controller, isNotNull);

        // Per-card EdgeActions(EdgeKind.card, r=28) inside Scrollable + EdgeTuck(label) on indicator dots.
        final cardEdges = find.descendant(
          of: scrollableFinder,
          matching: find.byType(EdgeActions, skipOffstage: false),
          skipOffstage: false,
        );
        expect(cardEdges, findsNWidgets(4));
        for (final edge in tester.widgetList<EdgeActions>(cardEdges)) {
          expect(edge.kind, EdgeKind.card);
          expect(edge.radius, AppRadius.hero);
        }
        final indicatorTuck = find.ancestor(
          of: find.byKey(const ValueKey('carousel-indicator-0')),
          matching: find.byType(EdgeTuck),
        );
        expect(indicatorTuck, findsOneWidget);
        expect(tester.widget<EdgeTuck>(indicatorTuck).kind, EdgeKind.label);

        // Zero LayoutBuilder inside carousel cards (paint-time _WidthRevealOpacity).
        expect(
          find.descendant(
            of: find.byType(PressGuard, skipOffstage: false),
            matching: find.byType(LayoutBuilder, skipOffstage: false),
            skipOffstage: false,
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byType(OverflowBox, skipOffstage: false),
            matching: find.byType(LayoutBuilder, skipOffstage: false),
            skipOffstage: false,
          ),
          findsNothing,
        );

        // Fixed decodeWidth on all CoverBackdrops.
        final backdrops = tester
            .widgetList<CoverBackdrop>(
              find.descendant(
                of: scrollableFinder,
                matching: find.byType(CoverBackdrop, skipOffstage: false),
                skipOffstage: false,
              ),
            )
            .toList();
        expect(backdrops, hasLength(4));
        final heroWidth = backdrops.first.decodeWidth;
        expect(heroWidth, isNotNull);
        for (final backdrop in backdrops) {
          expect(backdrop.decodeWidth, heroWidth);
        }

        // Pill + dots indicator: 1 active 20x6 pill + 3 inactive 6x6 dots.
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-0'))),
          const Size(20, 6),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-1'))),
          const Size(6, 6),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-2'))),
          const Size(6, 6),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-3'))),
          const Size(6, 6),
        );

        // Held tap on hero card is canceled when pressIdentity changes mid-press.
        final cards = find.descendant(of: scrollableFinder, matching: find.byType(InkWell));
        final gesture = await tester.startGesture(tester.getCenter(cards.at(0)));
        await tester.pump();
        version.value = 1;
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(tapped, isEmpty);

        // Tapping hero card #0 fires onTap.
        await tester.tap(cards.at(0));
        await tester.pump();
        expect(tapped, [tracks[0].id]);

        // Tapping peeking card #1 focuses it (moves pill to #1) and does NOT fire onTap!
        await tester.tap(cards.at(1));
        await tester.pumpAndSettle();
        expect(tapped, [tracks[0].id]);
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-0'))),
          const Size(6, 6),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-1'))),
          const Size(20, 6),
        );

        // Tapping card #1 again now that it is focused fires onTap!
        final focusedCard1 = find.ancestor(
          of: find.text(tracks[1].title),
          matching: find.byType(ClipRSuperellipse),
        );
        await tester.tap(focusedCard1);
        await tester.pump();
        expect(tapped, [tracks[0].id, tracks[1].id]);
      },
    );

    testWidgets(
      'last item fills 100% of carousel width with zero trailing gap, keeps indicator in sync even slightly shy of maxScrollExtent, and supports tapping left-peeking N-2 card',
      (tester) async {
        final tracks = playerTracks().take(6).toList();
        final tapped = <String>[];
        const carouselKey = ValueKey('last-item-carousel');

        await _mountFeed(
          tester,
          size: const Size(400, 890),
          slivers: [
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                carouselKey: carouselKey,
                items: makeItems(tracks, onTap: tapped.add),
              ),
            ),
          ],
        );

        final scrollableFinder = find.byKey(carouselKey);
        final controller = tester.widget<Scrollable>(scrollableFinder).controller!;
        final carouselRect = tester.getRect(scrollableFinder);
        expect(carouselRect.width, closeTo(372.0, 0.5));

        final allCards = find.descendant(
          of: scrollableFinder,
          matching: find.byType(ClipRSuperellipse, skipOffstage: false),
          skipOffstage: false,
        );
        expect(allCards, findsNWidgets(6));

        // 1. Scroll to the LAST item (index 5 of 6).
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pumpAndSettle();

        final visibleCards = find.descendant(
          of: scrollableFinder,
          matching: find.byType(ClipRSuperellipse),
        );
        expect(visibleCards, findsNWidgets(2));
        final card4Rect = tester.getRect(visibleCards.at(0));
        final card5Rect = tester.getRect(visibleCards.at(1));
        // Card 4 (30% on left) + 8 dp gap + Card 5 (70% on right) fills 100% of carousel width.
        expect(card4Rect.left, closeTo(carouselRect.left, 0.1));
        expect(card5Rect.right, closeTo(carouselRect.right, 0.1));
        expect(card5Rect.left - card4Rect.right, closeTo(8.0, 0.1));
        expect(card5Rect.width, greaterThan(card4Rect.width * 2));
        expect(
          card4Rect.width + 8.0 + card5Rect.width,
          closeTo(carouselRect.width, 0.1),
          reason: 'Zero trailing blank gap at the end of the carousel',
        );

        for (var i = 0; i < 6; i++) {
          expect(
            tester.getSize(find.byKey(ValueKey('carousel-indicator-$i'))),
            i == 5 ? const Size(20, 6) : const Size(6, 6),
          );
        }

        // 2. Settling slightly shy of maxScrollExtent (maxScrollExtent - 0.4) still focuses item 5
        // and highlights pill 5 with zero desync.
        controller.jumpTo(controller.position.maxScrollExtent - 0.4);
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          expect(
            tester.getSize(find.byKey(ValueKey('carousel-indicator-$i'))),
            i == 5 ? const Size(20, 6) : const Size(6, 6),
          );
        }

        // 3. While focused on N - 1 (index 5), tapping N - 1 fires onTap; tapping peeking N - 2
        // on the left focuses N - 2 without firing onTap.
        await tester.tap(visibleCards.at(1));
        await tester.pump();
        expect(tapped, [tracks[5].id]);

        await tester.tap(visibleCards.at(0));
        await tester.pumpAndSettle();
        expect(tapped, [tracks[5].id]);
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-4'))),
          const Size(20, 6),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-5'))),
          const Size(6, 6),
        );
      },
    );

    testWidgets(
      'keeps exact 70/30 geometry at 0%, 25%, 50%, 75%, 100% across normal and final transitions',
      (tester) async {
        final tracks = playerTracks().take(6).toList();
        const carouselKey = ValueKey('geometry-carousel');

        await _mountFeed(
          tester,
          size: const Size(400, 890),
          slivers: [
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                carouselKey: carouselKey,
                items: makeItems(tracks, onTap: (_) {}),
              ),
            ),
          ],
        );

        expect(tester.takeException(), isNull);
        final scrollableFinder = find.byKey(carouselKey);
        final controller = tester.widget<Scrollable>(scrollableFinder).controller!;
        final carouselRect = tester.getRect(scrollableFinder);
        const gap = 8.0;
        final usable = carouselRect.width - gap;
        final hero = usable * 0.7;
        final peek = usable * 0.3;
        final step = hero + gap;
        expect(carouselRect.width, closeTo(372.0, 0.5));

        Finder cardFinder(int index) => find.ancestor(
          of: find.text(tracks[index].title),
          matching: find.byType(ClipRSuperellipse),
        );
        void expectCard(int index, {required double left, required double width}) {
          final finder = cardFinder(index);
          expect(finder, findsOneWidget);
          final rect = tester.getRect(finder);
          expect(rect.left - carouselRect.left, closeTo(left, 0.1));
          expect(rect.width, closeTo(width, 0.1));
        }

        // Normal transition from k=0 through its 3-slot 70/30 geometry.
        for (final u in [0.0, 0.25, 0.5, 0.75, 1.0]) {
          controller.jumpTo(u * step);
          await tester.pump();
          expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);

          final w0 = hero * (1.0 - u);
          final gap01 = gap * (1.0 - u);
          final w1 = peek + (hero - peek) * u;
          final gap12 = gap * u;
          final w2 = peek * u;
          final x1 = w0 + gap01;
          final x2 = x1 + w1 + gap12;

          if (w0 >= 1.0) {
            expectCard(0, left: 0, width: w0);
          } else {
            expect(cardFinder(0), findsNothing);
          }
          expectCard(1, left: x1, width: w1);
          if (w2 >= 1.0) {
            expectCard(2, left: x2, width: w2);
          } else {
            expect(cardFinder(2), findsNothing);
          }
          expect(x2 + w2, closeTo(carouselRect.width, 0.1));
          for (final index in [3, 4, 5]) {
            expect(cardFinder(index), findsNothing);
          }
        }

        // Final transition (k=4, the last two cards) fills 100% of the width:
        // 30% left, 8dp gap, 70% right at u=1.
        for (final u in [0.0, 0.25, 0.5, 0.75, 1.0]) {
          controller.jumpTo((4 + u) * step);
          await tester.pump();
          expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);

          final w0 = hero - (hero - peek) * u;
          final w1 = peek + (hero - peek) * u;
          expectCard(4, left: 0, width: w0);
          expectCard(5, left: w0 + gap, width: w1);
          expect(w0 + gap + w1, closeTo(carouselRect.width, 0.1));
          for (final index in [0, 1, 2, 3]) {
            expect(cardFinder(index), findsNothing);
          }
        }
      },
    );

    const key = ValueKey('regression-carousel');
    ScrollController controllerFor(WidgetTester tester, [Key carouselKey = key]) =>
        tester.widget<Scrollable>(find.byKey(carouselKey)).controller!;

    testWidgets('horizontal clipping mutes and restores the active equalizer', (t) async {
      await _mountFeed(
        t,
        disableAnimations: false,
        slivers: [
          SliverToBoxAdapter(
            child: WeightedCardCarousel(
              carouselKey: key,
              items: [
                const MediaCardItem(title: 'Active', active: true, pressIdentity: 0, onTap: null),
                ...makeItems(playerTracks().take(5).toList(), onTap: (_) {}),
              ],
            ),
          ),
        ],
      );
      final controller = controllerFor(t);

      final eqBoundary = t.renderObject(
        find
            .ancestor(
              of: find.byKey(const ValueKey('playing-bars')),
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );

      // Zero VSYNC callbacks — timer-based shared clock.
      expect(t.binding.transientCallbackCount, 0);

      // While the active card is visible, the equalizer repaints.
      var visibleRepaints = 0;
      for (var i = 0; i < 5; i++) {
        final before = _snapshotBoundary(eqBoundary);
        await t.pump(const Duration(milliseconds: 40));
        if (_picturesChanged(before, _snapshotBoundary(eqBoundary))) visibleRepaints++;
      }
      expect(visibleRepaints, greaterThan(0), reason: 'Equalizer animates while card is visible');
      expect(t.binding.transientCallbackCount, 0);

      // Scroll the active card off-screen horizontally: repaints stop.
      controller.jumpTo(controller.position.maxScrollExtent);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      expect(t.binding.transientCallbackCount, 0);
      var mutedRepaints = 0;
      for (var i = 0; i < 3; i++) {
        final before = _snapshotBoundary(eqBoundary);
        await t.pump(const Duration(milliseconds: 100));
        if (_picturesChanged(before, _snapshotBoundary(eqBoundary))) mutedRepaints++;
      }
      expect(mutedRepaints, 0, reason: 'Off-screen card equalizer must not repaint');
      expect(t.binding.transientCallbackCount, 0);

      // Scroll back: repainting resumes.
      controller.jumpTo(0);
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(t.binding.transientCallbackCount, 0);
      var resumedRepaints = 0;
      for (var i = 0; i < 5; i++) {
        final before = _snapshotBoundary(eqBoundary);
        await t.pump(const Duration(milliseconds: 40));
        if (_picturesChanged(before, _snapshotBoundary(eqBoundary))) resumedRepaints++;
      }
      expect(resumedRepaints, greaterThan(0), reason: 'Equalizer resumes when card is visible');
      expect(t.binding.transientCallbackCount, 0);
    });

    testWidgets('RTL mirrors both ends, focuses peeks and snaps after fractional resize', (
      t,
    ) async {
      final tracks = playerTracks().take(6).toList();
      final taps = <String>[];
      await _mountFeed(
        t,
        slivers: [
          SliverToBoxAdapter(
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: WeightedCardCarousel(
                carouselKey: key,
                flexWeights: const [],
                items: makeItems(tracks, onTap: taps.add),
              ),
            ),
          ),
        ],
      );
      final controller = controllerFor(t);
      Rect viewport() => t.getRect(find.byKey(key));
      double step() => (viewport().width - 8) * .7 + 8;
      Rect card(int i) => t.getRect(
        find.ancestor(of: find.text(tracks[i].title), matching: find.byType(ClipRSuperellipse)),
      );
      void checkPair(int i, double share) {
        final right = card(i);
        final left = card(i + 1);
        expect(right.right, closeTo(viewport().right, .1));
        expect(left.left, closeTo(viewport().left, .1));
        expect(right.left - left.right, closeTo(8, .1));
        expect(right.width, closeTo((viewport().width - 8) * share, .1));
        expect(left.width, closeTo((viewport().width - 8) * (1 - share), .1));
      }

      checkPair(0, .7);
      await t.tapAt(card(1).center);
      await t.pumpAndSettle();
      expect(controller.offset, closeTo(step(), .1));
      checkPair(1, .7);
      final drag = await t.startGesture(viewport().center);
      await drag.moveBy(const Offset(24, 0));
      await t.pump();
      await drag.moveBy(Offset(step() * .65, 0));
      await t.pump();
      final page = controller.offset / step();
      expect(page, closeTo(1.65, .1));
      await t.binding.setSurfaceSize(const Size(499.5, 890));
      await t.pump();
      expect(controller.offset / step(), closeTo(page, .001));
      expect(card(1).right, closeTo(viewport().right, .1));
      expect(card(3).left, closeTo(viewport().left, .1));
      await t.pump(const Duration(milliseconds: 300));
      await drag.up();
      await t.pumpAndSettle();
      expect(controller.offset, closeTo(2 * step(), .1));
      checkPair(2, .7);
      controller.jumpTo(controller.position.maxScrollExtent);
      await t.pumpAndSettle();
      checkPair(4, .3);
      await t.tapAt(card(4).center);
      await t.pumpAndSettle();
      checkPair(4, .7);
      expect(taps, isEmpty);
    });

    Future<void> mountCarousel(WidgetTester tester, {Key carouselKey = key, int count = 6}) =>
        _mountFeed(
          tester,
          disableAnimations: false,
          slivers: [
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                carouselKey: carouselKey,
                items: makeItems(playerTracks().take(count).toList(), onTap: (_) {}),
              ),
            ),
          ],
        );

    testWidgets('only cards switching hero roles rebuild their press guards', (tester) async {
      await mountCarousel(tester);
      final guards = find.descendant(
        of: find.byKey(key),
        matching: find.byType(PressGuard, skipOffstage: false),
        skipOffstage: false,
      );
      final before = tester.widgetList<PressGuard>(guards).toList();
      expect(before, hasLength(6));
      final pill = find.byKey(const ValueKey('carousel-indicator-0'));
      final indicator = tester.widget(pill);
      final controller = controllerFor(tester);
      controller.jumpTo(controller.position.maxScrollExtent / 5);
      await tester.pumpAndSettle();
      expect(tester.widget(pill), same(indicator));
      final after = tester.widgetList<PressGuard>(guards).toList();
      expect(after[0], isNot(same(before[0])));
      expect(after[1], isNot(same(before[1])));
      for (var i = 2; i < before.length; i++) {
        expect(after[i], same(before[i]));
      }
    });

    testWidgets('swapping carouselKey isolates the position and resets the hero', (tester) async {
      await mountCarousel(tester);
      final original = controllerFor(tester);
      original.jumpTo(original.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(const ValueKey('carousel-indicator-5'))), const Size(20, 6));

      const replacement = ValueKey('replacement-carousel');
      await mountCarousel(tester, carouselKey: replacement);
      final current = controllerFor(tester, replacement);
      expect(current, isNot(same(original)));
      expect(current.keepScrollOffset, isFalse);
      expect(current.offset, 0);
      expect(tester.getSize(find.byKey(const ValueKey('carousel-indicator-0'))), const Size(20, 6));
      expect(find.text(playerTracks().first.title), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shrinking the list at the end clamps the position and active pill', (
      tester,
    ) async {
      await mountCarousel(tester);
      final controller = controllerFor(tester);
      final end = controller.position.maxScrollExtent;
      controller.jumpTo(end);
      await tester.pumpAndSettle();
      await mountCarousel(tester, count: 3);
      expect(controller.position.maxScrollExtent, closeTo(end * 2 / 5, 0.001));
      expect(controller.offset, controller.position.maxScrollExtent);
      expect(controller.position.outOfRange, isFalse);
      expect(tester.getSize(find.byKey(const ValueKey('carousel-indicator-2'))), const Size(20, 6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Tab traversal skips all off-window cards', (tester) async {
      await mountCarousel(tester);
      final cards = find.descendant(
        of: find.byKey(key),
        matching: find.byType(EdgeActions, skipOffstage: false),
        skipOffstage: false,
      );
      expect(cards, findsNWidgets(6));
      FocusNode slot(int i) => Focus.of(tester.element(cards.at(i)));
      Future<void> tab() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }

      await tab();
      expect(slot(0).hasFocus, isTrue);
      await tab();
      expect(slot(1).hasFocus, isTrue);
      await tab();
      for (var i = 2; i < 6; i++) {
        expect(slot(i).descendantsAreFocusable, isFalse);
        expect(slot(i).hasFocus, isFalse);
      }
      final controller = controllerFor(tester);
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await tab();
      expect(slot(4).hasFocus || slot(5).hasFocus, isTrue);
      for (var i = 0; i < 4; i++) {
        expect(slot(i).descendantsAreFocusable, isFalse);
      }
    });

    testWidgets('resize retargets a running animation to the same logical page', (tester) async {
      await mountCarousel(tester);
      final controller = controllerFor(tester);
      final oldEnd = controller.position.maxScrollExtent;
      final animation = controller.animateTo(
        oldEnd,
        duration: const Duration(seconds: 1),
        curve: Curves.linear,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(controller.offset, closeTo(oldEnd / 4, 0.01));
      await tester.binding.setSurfaceSize(const Size(700, 890));
      await tester.pump();
      expect(controller.position.maxScrollExtent, greaterThan(oldEnd));
      await tester.pumpAndSettle();
      await animation;
      expect(controller.offset, closeTo(controller.position.maxScrollExtent, 0.01));
      expect(tester.getSize(find.byKey(const ValueKey('carousel-indicator-5'))), const Size(20, 6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('preserves fractional page position when carousel width changes', (tester) async {
      final tracks = playerTracks().take(5).toList();
      const carouselKey = ValueKey('fractional-resize-carousel');

      await _mountFeed(
        tester,
        size: const Size(400, 890),
        slivers: [
          SliverToBoxAdapter(
            child: WeightedCardCarousel(
              carouselKey: carouselKey,
              items: makeItems(tracks, onTap: (_) {}),
            ),
          ),
        ],
      );

      final scrollableFinder = find.byKey(carouselKey);
      final controller = tester.widget<Scrollable>(scrollableFinder).controller!;
      double stepFor(double width) => ((width - 8.0) * 0.7) + 8.0;

      final oldStep = stepFor(tester.getRect(scrollableFinder).width);
      // Hold a drag at a fractional page, then resize mid-drag.
      final gesture = await tester.startGesture(tester.getCenter(scrollableFinder));
      await gesture.moveBy(const Offset(-24, 0));
      await tester.pump();
      await gesture.moveBy(Offset(-oldStep * 1.25, 0));
      await tester.pump();
      final oldPage = controller.offset / oldStep;
      expect(oldPage, closeTo(1.25, 0.1));
      expect((oldPage - oldPage.round()).abs(), greaterThan(0.05));

      await tester.binding.setSurfaceSize(const Size(500, 890));
      await tester.pump();

      final rect = tester.getRect(find.byKey(carouselKey));
      final step = stepFor(rect.width);
      expect(rect.width, closeTo(472.0, 0.5));
      expect(controller.offset / step, closeTo(oldPage, 0.001));

      // The fractional page is preserved on the wider layout.
      final u = oldPage - 1.0;
      final usable = rect.width - 8.0;
      final hero = usable * 0.7;
      final peek = usable * 0.3;
      final w0 = hero * (1.0 - u);
      final gap01 = 8.0 * (1.0 - u);
      final w1 = peek + (hero - peek) * u;
      final gap12 = 8.0 * u;
      final w2 = peek * u;
      Finder cardFinder(int index) => find.ancestor(
        of: find.text(tracks[index].title),
        matching: find.byType(ClipRSuperellipse),
      );
      final card1 = tester.getRect(cardFinder(1));
      final card2 = tester.getRect(cardFinder(2));
      final card3 = tester.getRect(cardFinder(3));
      expect(card1.left - rect.left, closeTo(0, 0.1));
      expect(card1.width, closeTo(w0, 0.1));
      expect(card2.left - rect.left, closeTo(w0 + gap01, 0.1));
      expect(card2.width, closeTo(w1, 0.1));
      expect(card3.left - rect.left, closeTo(w0 + gap01 + w1 + gap12, 0.1));
      expect(card3.width, closeTo(w2, 0.1));

      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('renders responsive fallback cleanly at 280 dp + 2.0x textScale', (tester) async {
      final tracks = playerTracks().take(3).toList();
      final tapped = <String>[];

      await _mountFeed(
        tester,
        size: const Size(280, 640),
        textScale: 2.0,
        slivers: [
          SliverToBoxAdapter(
            child: WeightedCardCarousel(items: makeItems(tracks, onTap: tapped.add)),
          ),
        ],
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(CarouselView), findsNothing);
      expect(find.byKey(const ValueKey('carousel-indicator-0')), findsNothing);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
      expect(find.text(tracks[0].title), findsOneWidget);
      expect(find.text(tracks[1].title), findsOneWidget);

      final firstCard = find
          .descendant(of: find.byType(WeightedCardCarousel), matching: find.byType(InkWell))
          .first;
      await tester.tap(firstCard);
      await tester.pump();
      expect(tapped, [tracks[0].id]);
    });
  });

  group('MediaShelf, MediaCard.artist, MediaGrid & MediaPodium', () {
    for (final artistCards in [false, true]) {
      testWidgets(
        'MediaCollection.shelf(artistCards: $artistCards) renders cleanly, fires onTap, safe at 280x2',
        (tester) async {
          final tracks = playerTracks().take(5).toList();
          final tapped = <String>[];

          List<MediaCardItem> items() => [
            for (final t in tracks)
              MediaCardItem(
                title: artistCards ? t.artist : t.title,
                subtitle: artistCards ? null : t.artist,
                artworkAsset: t.artworkAsset,
                pressIdentity: t.id,
                onTap: () => tapped.add(t.id),
              ),
          ];

          await _mountFeed(
            tester,
            size: const Size(400, 890),
            slivers: [
              SliverToBoxAdapter(
                child: MediaCollection.shelf(items: items(), artistCards: artistCards),
              ),
            ],
          );

          expect(tester.takeException(), isNull);
          expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
          expect(
            find.descendant(
              of: find.byType(MediaShelf),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is MediaCard &&
                    w.variant == (artistCards ? MediaCardVariant.artist : MediaCardVariant.cover),
              ),
            ),
            findsWidgets,
          );
          if (artistCards) {
            final cardMat = find.descendant(
              of: find
                  .byWidgetPredicate((w) => w is MediaCard && w.variant == MediaCardVariant.artist)
                  .first,
              matching: find.byWidgetPredicate(
                (w) => w is Material && w.shape is RoundedSuperellipseBorder,
              ),
            );
            expect(_superellipseRadiusOf(tester, cardMat).topLeft.x, AppRadius.card);
            expect(
              find.descendant(
                of: find.byWidgetPredicate(
                  (w) => w is MediaCard && w.variant == MediaCardVariant.artist,
                ),
                matching: find.byType(ClipRRect),
              ),
              findsWidgets,
            );
          } else {
            // Unframed square cover uses separate EdgeKind.card on artwork and EdgeKind.label on caption.
            final cardTucks = tester
                .widgetList<EdgeTuck>(
                  find.descendant(
                    of: find
                        .byWidgetPredicate(
                          (w) => w is MediaCard && w.variant == MediaCardVariant.cover,
                        )
                        .first,
                    matching: find.byType(EdgeTuck),
                  ),
                )
                .toList();
            expect(
              cardTucks.any((t) => t.kind == EdgeKind.card && t.radius == AppRadius.cover),
              isTrue,
            );
            expect(cardTucks.any((t) => t.kind == EdgeKind.label), isTrue);
          }

          final firstLabel = artistCards ? tracks[0].artist : tracks[0].title;
          await tester.tap(find.text(firstLabel).first);
          await tester.pump();
          expect(tapped, [tracks[0].id]);

          // Re-mount at 280 dp + 2.0x textScale.
          await _mountFeed(
            tester,
            size: const Size(280, 640),
            textScale: 2.0,
            slivers: [
              SliverToBoxAdapter(
                child: MediaCollection.shelf(items: items(), artistCards: artistCards),
              ),
            ],
          );

          expect(tester.takeException(), isNull);
          expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
        },
      );
    }

    testWidgets('MediaGrid uses 2 columns at 400 dp, collapses at 280 dp x2, fires onTap', (
      tester,
    ) async {
      final tracks = playerTracks().take(4).toList();
      final tapped = <String>[];

      List<MediaCardItem> items() => [
        for (final (i, t) in tracks.indexed)
          MediaCardItem(
            title: t.title,
            subtitle: t.artist,
            artworkAsset: t.artworkAsset,
            pressIdentity: t.id,
            onTap: () => tapped.add(t.id),
            badge: '#${i + 4}',
          ),
      ];

      await _mountFeed(
        tester,
        size: const Size(400, 890),
        slivers: [MediaCollection.grid(items: items())],
      );

      expect(tester.takeException(), isNull);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
      expect(find.text('#4'), findsOneWidget);

      final rect0 = tester.getRect(find.text(tracks[0].title));
      final rect1 = tester.getRect(find.text(tracks[1].title));
      expect((rect1.top - rect0.top).abs(), lessThan(1));
      expect(rect1.left, greaterThan(rect0.right));

      await tester.tap(find.text(tracks[1].title));
      await tester.pump();
      expect(tapped, [tracks[1].id]);

      await _mountFeed(
        tester,
        size: const Size(280, 890),
        textScale: 2.0,
        slivers: [MediaCollection.grid(items: items())],
      );

      expect(tester.takeException(), isNull);
      final narrow0 = tester.getRect(find.text(tracks[0].title));
      final narrow1 = tester.getRect(find.text(tracks[1].title));
      expect(narrow1.top, greaterThan(narrow0.bottom));
    });

    testWidgets('MediaPodium renders #1 hero over #2|#3, handles 0..3 items, stacks at 280x2', (
      tester,
    ) async {
      final tracks = playerTracks().take(3).toList();
      final tapped = <String>[];

      List<MediaCardItem> make(int count) => [
        for (var i = 0; i < count; i++)
          MediaCardItem(
            title: tracks[i].title,
            subtitle: tracks[i].artist,
            artworkAsset: tracks[i].artworkAsset,
            pressIdentity: ('bento', tracks[i].id),
            onTap: () => tapped.add(tracks[i].id),
            badge: '#${i + 1}',
          ),
      ];

      // 3-item standard bento layout.
      await _mountFeed(
        tester,
        size: const Size(400, 890),
        slivers: [SliverToBoxAdapter(child: MediaCollection.podium(items: make(3)))],
      );

      expect(tester.takeException(), isNull);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
      final cards = find.descendant(
        of: find.byType(MediaPodium),
        matching: find.byType(EdgeActions),
      );
      expect(cards, findsNWidgets(3));
      final r0 = tester.getRect(cards.at(0));
      final r1 = tester.getRect(cards.at(1));
      final r2 = tester.getRect(cards.at(2));
      expect(r1.top, greaterThan(r0.bottom));
      expect((r2.top - r1.top).abs(), lessThan(1));
      expect(r2.left, greaterThan(r1.right));
      expect(r0.width, closeTo(400 - 28, 1.0));

      await tester.tap(cards.at(2));
      await tester.pump();
      expect(tapped, [tracks[2].id]);

      // 0, 1, 2 items all render cleanly.
      for (final count in [0, 1, 2]) {
        await _mountFeed(
          tester,
          size: const Size(400, 890),
          slivers: [SliverToBoxAdapter(child: MediaCollection.podium(items: make(count)))],
        );
        expect(tester.takeException(), isNull);
        expect(
          find.descendant(of: find.byType(MediaPodium), matching: find.byType(EdgeActions)),
          findsNWidgets(count),
        );
      }

      // Narrow 280 dp + 2.0x textScale + spacing stacks cleanly vertically.
      await _mountFeed(
        tester,
        size: const Size(280, 890),
        textScale: 2.0,
        spacing: true,
        slivers: [SliverToBoxAdapter(child: MediaCollection.podium(items: make(3)))],
      );
      expect(tester.takeException(), isNull);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
      final stacked = find.descendant(
        of: find.byType(MediaPodium),
        matching: find.byType(EdgeActions),
      );
      expect(tester.getRect(stacked.at(1)).top, greaterThan(tester.getRect(stacked.at(0)).bottom));
      expect(tester.getRect(stacked.at(2)).top, greaterThan(tester.getRect(stacked.at(1)).bottom));
    });
  });

  group('Category blocks: MediaChipRail, MediaIconGrid, MediaTiles, SliverFeedHeading', () {
    testWidgets('MediaChipRail supports action icons & selectable filter chips, safe at 280x2', (
      tester,
    ) async {
      final tapped = <int>[];
      List<MediaCardItem> chips() => [
        MediaCardItem(
          key: const ValueKey('chip-0'),
          title: 'Tout',
          selected: true,
          pressIdentity: ('chip', 0),
          onTap: () => tapped.add(0),
        ),
        MediaCardItem(
          key: const ValueKey('chip-1'),
          title: 'Détente',
          icon: Icons.spa_rounded,
          pressIdentity: ('chip', 1),
          onTap: () => tapped.add(1),
        ),
        MediaCardItem(
          key: const ValueKey('chip-2'),
          title: 'Énergie',
          icon: Icons.bolt_rounded,
          pressIdentity: ('chip', 2),
          onTap: () => tapped.add(2),
        ),
      ];

      await _mountFeed(
        tester,
        size: const Size(400, 890),
        slivers: [
          SliverToBoxAdapter(
            child: MediaCollection.chips(listKey: const ValueKey('mood-chip-rail'), items: chips()),
          ),
        ],
      );

      expect(tester.takeException(), isNull);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
      final edges = find.descendant(
        of: find.byType(MediaChipRail),
        matching: find.byType(EdgeActions),
      );
      expect(edges, findsNWidgets(3));
      for (final edge in tester.widgetList<EdgeActions>(edges)) {
        expect(edge.kind, EdgeKind.card);
        expect(edge.radius, AppRadius.chip);
      }

      final c0 = tester.getRect(find.byKey(const ValueKey('chip-0')));
      final c1 = tester.getRect(find.byKey(const ValueKey('chip-1')));
      expect(c0.height, greaterThanOrEqualTo(48));
      expect((c1.top - c0.top).abs(), lessThan(1));
      expect(c1.left, greaterThan(c0.right));

      await tester.tap(find.byKey(const ValueKey('chip-1')));
      await tester.pump();
      expect(tapped, [1]);

      await _mountFeed(
        tester,
        size: const Size(280, 640),
        textScale: 2.0,
        spacing: true,
        slivers: [SliverToBoxAdapter(child: MediaCollection.chips(items: chips()))],
      );
      expect(tester.takeException(), isNull);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
    });

    testWidgets('MediaIconGrid is a lazy SliverGrid with 2 cols at 400 dp and 1 col at 280x2', (
      tester,
    ) async {
      final tapped = <int>[];
      List<MediaCardItem> items() => [
        for (var i = 0; i < 4; i++)
          MediaCardItem(
            key: ValueKey('mood-$i'),
            title: i.isEven ? 'Bonne humeur $i' : 'Concentration $i',
            icon: Icons.auto_awesome_rounded,
            pressIdentity: ('mood', i),
            onTap: () => tapped.add(i),
          ),
      ];

      await _mountFeed(
        tester,
        size: const Size(400, 890),
        slivers: [MediaCollection.icons(items: items())],
      );

      expect(tester.takeException(), isNull);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
      expect(find.byType(SliverGrid), findsOneWidget);

      final mood = tester.getSemantics(find.bySemanticsLabel('Bonne humeur 0')).getSemanticsData();
      expect(mood.flagsCollection.isButton, isTrue);
      expect(mood.flagsCollection.isSelected.toBoolOrNull(), isNull);
      expect(mood.hasAction(SemanticsAction.tap), isTrue);

      final m0 = tester.getRect(find.byKey(const ValueKey('mood-0')));
      final m1 = tester.getRect(find.byKey(const ValueKey('mood-1')));
      expect(m0.height, greaterThanOrEqualTo(56));
      expect((m1.top - m0.top).abs(), lessThan(1));
      expect(m1.left, greaterThan(m0.right));

      await tester.tap(find.byKey(const ValueKey('mood-2')));
      await tester.pump();
      expect(tapped, [2]);

      await _mountFeed(
        tester,
        size: const Size(280, 640),
        textScale: 2.0,
        spacing: true,
        slivers: [MediaCollection.icons(items: items())],
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byKey(const ValueKey('mood-1'))).top,
        greaterThan(tester.getRect(find.byKey(const ValueKey('mood-0'))).bottom),
      );
    });

    testWidgets(
      'MediaTiles uses lazy SliverList, 24/10 corners, 46x46 concentric thumbs, 2 cols at 400 and 1 at 280',
      (tester) async {
        final tracks = playerTracks().take(4).toList();
        final tapped = <String>[];

        List<MediaCardItem> items() => [
          for (final t in tracks)
            MediaCardItem(
              title: t.title,
              subtitle: t.artist,
              artworkAsset: t.artworkAsset,
              pressIdentity: t.id,
              onTap: () => tapped.add(t.id),
            ),
        ];

        await _mountFeed(
          tester,
          size: const Size(400, 890),
          slivers: [MediaCollection.tiles(items: items())],
        );

        expect(tester.takeException(), isNull);
        expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
        expect(find.byType(SliverVariedExtentList), findsOneWidget);

        final tiles = find.descendant(
          of: find.byType(MediaTiles),
          matching: find.byWidgetPredicate(
            (w) => w is Material && w.shape is RoundedSuperellipseBorder,
          ),
        );
        expect(tiles, findsNWidgets(4));

        // 2-column layout check.
        final r0 = tester.getRect(tiles.at(0));
        final r1 = tester.getRect(tiles.at(1));
        expect((r1.top - r0.top).abs(), lessThan(1));
        expect(r1.left, greaterThan(r0.right));

        // 24 dp outer / 10 dp inner corners on 2x2 grid.
        final rad0 = _superellipseRadiusOf(tester, tiles.at(0));
        expect(rad0.topLeft.x, AppRadius.card);
        expect(rad0.topRight.x, AppRadius.groupInner);
        expect(rad0.bottomLeft.x, AppRadius.groupInner);
        expect(rad0.bottomRight.x, AppRadius.groupInner);

        final rad1 = _superellipseRadiusOf(tester, tiles.at(1));
        expect(rad1.topLeft.x, AppRadius.groupInner);
        expect(rad1.topRight.x, AppRadius.card);
        expect(rad1.bottomLeft.x, AppRadius.groupInner);
        expect(rad1.bottomRight.x, AppRadius.groupInner);

        final rad2 = _superellipseRadiusOf(tester, tiles.at(2));
        expect(rad2.topLeft.x, AppRadius.groupInner);
        expect(rad2.topRight.x, AppRadius.groupInner);
        expect(rad2.bottomLeft.x, AppRadius.card);
        expect(rad2.bottomRight.x, AppRadius.groupInner);

        final rad3 = _superellipseRadiusOf(tester, tiles.at(3));
        expect(rad3.topLeft.x, AppRadius.groupInner);
        expect(rad3.topRight.x, AppRadius.groupInner);
        expect(rad3.bottomLeft.x, AppRadius.groupInner);
        expect(rad3.bottomRight.x, AppRadius.card);

        // Per-tile EdgeActions(EdgeKind.row, r=24).
        final edges = tester
            .widgetList<EdgeActions>(
              find.descendant(of: find.byType(MediaTiles), matching: find.byType(EdgeActions)),
            )
            .toList();
        expect(edges, hasLength(4));
        for (final edge in edges) {
          expect(edge.kind, EdgeKind.row);
          expect(edge.radius, AppRadius.card);
        }

        await tester.tap(tiles.at(2));
        await tester.pump();
        expect(tapped, [tracks[2].id]);

        // Collapse to 1 column at 280 dp + 2.0x textScale with zero overflow.
        await _mountFeed(
          tester,
          size: const Size(280, 640),
          textScale: 2.0,
          spacing: true,
          slivers: [MediaCollection.tiles(items: items())],
        );

        expect(tester.takeException(), isNull);
        final narrowTiles = find.descendant(
          of: find.byType(MediaTiles),
          matching: find.byWidgetPredicate(
            (w) => w is Material && w.shape is RoundedSuperellipseBorder,
          ),
        );
        expect(
          tester.getRect(narrowTiles.at(1)).top,
          greaterThan(tester.getRect(narrowTiles.at(0)).bottom),
        );
        final firstNarrow = _superellipseRadiusOf(tester, narrowTiles.at(0));
        expect(firstNarrow.topLeft.x, AppRadius.card);
        expect(firstNarrow.topRight.x, AppRadius.card);
        expect(firstNarrow.bottomLeft.x, AppRadius.groupInner);
        expect(firstNarrow.bottomRight.x, AppRadius.groupInner);
      },
    );

    testWidgets(
      'SliverFeedHeading uses sectionGap/headingBottom defaults and quiet trailing arrow icon button',
      (tester) async {
        var actionTaps = 0;
        const actionKey = ValueKey('heading-see-all');

        await _mountFeed(
          tester,
          size: const Size(400, 890),
          slivers: [
            const MediaCollection.heading(title: 'Défaut'),
            MediaCollection.heading(
              title: 'Nouvelles sorties',
              top: 18,
              actionLabel: 'Voir tout',
              actionKey: actionKey,
              onAction: () => actionTaps++,
            ),
          ],
        );

        expect(tester.takeException(), isNull);
        expect(tester.getRect(find.text('Défaut')).top, AppSpace.sectionGap);

        final actionFinder = find.byKey(actionKey);
        expect(actionFinder, findsOneWidget);
        expect(tester.getSize(actionFinder), const Size(48, 48));
        expect(
          find.descendant(of: actionFinder, matching: find.byIcon(Icons.arrow_forward_rounded)),
          findsOneWidget,
        );
        expect(find.byTooltip('Voir tout'), findsOneWidget);
        expect(find.ancestor(of: actionFinder, matching: find.byType(EdgeActions)), findsOneWidget);

        await tester.tap(actionFinder);
        await tester.pump();
        expect(actionTaps, 1);

        // Narrow 280 dp + 2.0x textScale: zero overflow.
        await _mountFeed(
          tester,
          size: const Size(280, 640),
          textScale: 2.0,
          spacing: true,
          slivers: [
            MediaCollection.heading(
              title: 'Ambiances et genres musicaux',
              top: 18,
              actionLabel: 'Voir tout',
              actionKey: actionKey,
              onAction: () => actionTaps++,
            ),
          ],
        );

        expect(tester.takeException(), isNull);
        expect(find.byKey(actionKey), findsOneWidget);
        expect(tester.getSize(find.byKey(actionKey)), const Size(48, 48));
      },
    );
  });

  group('SubpageHeaderBar & FloatingTopBar', () {
    for (final (brightness, locale) in [
      (Brightness.light, const Locale('fr')),
      (Brightness.dark, const Locale('en')),
    ]) {
      testWidgets(
        'SubpageHeaderBar renders cleanly in $brightness / ${locale.languageCode} with EdgeTuck, EdgeActions & >=48dp trailing',
        (tester) async {
          var trailingCalls = 0;
          final isFr = locale.languageCode == 'fr';

          Widget buildTrailing(BuildContext context) {
            final theme = Theme.of(context);
            return EdgeActions(
              header: 115,
              kind: EdgeKind.card,
              radius: AppRadius.chip,
              child: ExpressivePillButton(
                onPressed: () => trailingCalls++,
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                background: theme.colorScheme.surface,
                foreground: theme.colorScheme.onSurface,
                textStyle: theme.textTheme.labelLarge,
                restingRadius: AppRadius.chip,
                pressedRadius: AppRadius.pressed,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.public_rounded, size: 18),
                    const SizedBox(width: 6),
                    Flexible(child: ellipsizedText(isFr ? 'France' : 'World', null)),
                    const SizedBox(width: 2),
                    const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
                  ],
                ),
              ),
            );
          }

          await _mountFeed(
            tester,
            header: 115,
            brightness: brightness,
            locale: locale,
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 119)),
              SliverToBoxAdapter(
                child: Builder(
                  builder: (context) => SubpageHeaderBar(
                    title: isFr ? 'Classements' : 'Charts',
                    subtitle: isFr ? 'Tendances en France' : 'Trending in France',
                    trailing: buildTrailing(context),
                  ),
                ),
              ),
            ],
          );

          expect(tester.takeException(), isNull);
          expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);

          final titleFinder = find.text(isFr ? 'Classements' : 'Charts');
          final headingTuck = find.ancestor(of: titleFinder, matching: find.byType(EdgeTuck));
          expect(headingTuck, findsOneWidget);
          expect(tester.widget<EdgeTuck>(headingTuck).kind, EdgeKind.label);
          expect(tester.renderObject<RenderEdgeTuck>(headingTuck).header, 115);

          final chipFinder = find.text(isFr ? 'France' : 'World');
          final actionEdge = find.ancestor(of: chipFinder, matching: find.byType(EdgeActions));
          expect(actionEdge, findsOneWidget);
          expect(tester.widget<EdgeActions>(actionEdge).kind, EdgeKind.card);
          expect(tester.widget<EdgeActions>(actionEdge).radius, AppRadius.chip);
          expect(tester.widget<EdgeActions>(actionEdge).header, 115);

          final button = find.ancestor(of: chipFinder, matching: find.byType(FilledButton));
          final buttonSize = tester.getSize(button);
          expect(buttonSize.width, greaterThanOrEqualTo(48));
          expect(buttonSize.height, greaterThanOrEqualTo(48));

          await tester.tap(chipFinder);
          await tester.pump();
          expect(trailingCalls, 1);

          await _mountFeed(
            tester,
            header: 115,
            size: const Size(280, 640),
            textScale: 2.0,
            brightness: brightness,
            locale: locale,
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 119)),
              SliverToBoxAdapter(
                child: Builder(
                  builder: (context) => SubpageHeaderBar(
                    title: isFr ? 'Classements' : 'Charts',
                    subtitle: isFr ? 'Tendances en France' : 'Trending in France',
                    trailing: buildTrailing(context),
                  ),
                ),
              ),
            ],
          );

          expect(tester.takeException(), isNull);
          expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
        },
      );
    }

    testWidgets(
      'FloatingTopBar aligns leading 54x54 and trailing 102x54 capsules and fits 280 dp x 2.0x scale',
      (tester) async {
        const leadingKey = ValueKey('top-leading');
        const trailingKey = ValueKey('top-trailing');
        const surfaceWidth = 400.0;
        const gutter = 14.0;
        const expectedTwoIconWidth = 2 * AppSpace.topControlSize + 2 * AppSpace.topCapsulePadding;

        Widget buildBar(BuildContext context, double hGutter) {
          final chrome = shellChromeColors(Theme.of(context).colorScheme);
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: hGutter),
            child: FloatingTopBar(
              leading: TopBarCapsule(
                materialKey: leadingKey,
                color: chrome.capsuleSolid,
                child: TopBarIconButton(
                  chrome: chrome,
                  tooltip: 'Retour',
                  icon: Icons.arrow_back_rounded,
                  onPressed: () {},
                ),
              ),
              trailing: TopBarCapsule(
                materialKey: trailingKey,
                color: chrome.capsuleSolid,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TopBarIconButton(
                      key: const ValueKey('top-bar-play'),
                      chrome: chrome,
                      tooltip: 'Écouter',
                      icon: Icons.play_arrow_rounded,
                      onPressed: () {},
                    ),
                    TopBarIconButton(
                      key: const ValueKey('top-bar-shuffle'),
                      chrome: chrome,
                      tooltip: 'Lecture aléatoire',
                      icon: Icons.shuffle_rounded,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        await _mountFeed(
          tester,
          size: const Size(surfaceWidth, 890),
          slivers: [SliverToBoxAdapter(child: Builder(builder: (c) => buildBar(c, gutter)))],
        );

        expect(tester.takeException(), isNull);
        expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
        final leadingRect = tester.getRect(find.byKey(leadingKey));
        final trailingRect = tester.getRect(find.byKey(trailingKey));
        expect(leadingRect.left, closeTo(gutter, 0.5));
        expect(leadingRect.width, closeTo(AppSpace.topBarHeight, 0.5));
        expect(leadingRect.height, closeTo(AppSpace.topBarHeight, 0.5));
        expect(trailingRect.right, closeTo(surfaceWidth - gutter, 0.5));
        expect(trailingRect.width, closeTo(expectedTwoIconWidth, 0.5));
        expect(trailingRect.height, closeTo(AppSpace.topBarHeight, 0.5));
        expect(trailingRect.top, closeTo(leadingRect.top, 0.5));

        const narrowWidth = 280.0;
        final narrowGutter = compactGutter(narrowWidth);
        await _mountFeed(
          tester,
          size: const Size(narrowWidth, 640),
          textScale: 2.0,
          slivers: [SliverToBoxAdapter(child: Builder(builder: (c) => buildBar(c, narrowGutter)))],
        );

        expect(tester.takeException(), isNull);
        expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
        final narrowLeadingRect = tester.getRect(find.byKey(leadingKey));
        final narrowTrailingRect = tester.getRect(find.byKey(trailingKey));
        expect(narrowLeadingRect.left, closeTo(narrowGutter, 0.5));
        expect(narrowLeadingRect.width, closeTo(AppSpace.topBarHeight, 0.5));
        expect(narrowLeadingRect.height, closeTo(AppSpace.topBarHeight, 0.5));
        expect(narrowTrailingRect.right, closeTo(narrowWidth - narrowGutter, 0.5));
        expect(narrowTrailingRect.width, closeTo(expectedTwoIconWidth, 0.5));
        expect(narrowTrailingRect.height, closeTo(AppSpace.topBarHeight, 0.5));
        expect(narrowTrailingRect.left, greaterThanOrEqualTo(narrowLeadingRect.right + 12 - 0.5));
      },
    );
  });

  group('Image decoding, gaplessPlayback & vertical EdgeActions binding', () {
    testWidgets(
      'quantizes Cover.thumbnail into 32 px buckets and sets gaplessPlayback on all Images',
      (tester) async {
        final tracks = playerTracks().take(4).toList();
        late ResizeImage resizedSmall;
        late ResizeImage resizedSubpixelA;
        late ResizeImage resizedSubpixelB;

        await _mountFeed(
          tester,
          slivers: [
            SliverToBoxAdapter(
              child: Builder(
                builder: (context) {
                  resizedSmall =
                      Cover.thumbnail(context, tracks[0].artworkAsset!, 2) as ResizeImage;
                  resizedSubpixelA =
                      Cover.thumbnail(context, tracks[0].artworkAsset!, 100.1) as ResizeImage;
                  resizedSubpixelB =
                      Cover.thumbnail(context, tracks[0].artworkAsset!, 101.9) as ResizeImage;
                  return const SizedBox.shrink();
                },
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 120,
                child: CoverBackdrop(artworkAsset: tracks[0].artworkAsset, decodeWidth: 220),
              ),
            ),
            SliverToBoxAdapter(child: Cover(asset: tracks[0].artworkAsset, size: 50)),
            SliverToBoxAdapter(
              child: MediaCollection.shelf(
                items: [
                  for (final t in tracks)
                    MediaCardItem(
                      title: t.title,
                      subtitle: t.artist,
                      artworkAsset: t.artworkAsset,
                      pressIdentity: t.id,
                      onTap: () {},
                    ),
                ],
              ),
            ),
            MediaCollection.grid(
              items: [
                for (final t in tracks.take(2))
                  MediaCardItem(
                    title: t.title,
                    subtitle: t.artist,
                    artworkAsset: t.artworkAsset,
                    pressIdentity: t.id,
                    onTap: () {},
                  ),
              ],
            ),
            MediaCollection.tiles(
              items: [
                for (final t in tracks.take(2))
                  MediaCardItem(
                    title: t.title,
                    subtitle: t.artist,
                    artworkAsset: t.artworkAsset,
                    pressIdentity: t.id,
                    onTap: () {},
                  ),
              ],
            ),
          ],
        );

        expect(tester.takeException(), isNull);
        expect(resizedSmall.width, 32);
        expect(resizedSubpixelA.width, 320);
        expect(resizedSubpixelB.width, 320);
        expect(
          find.descendant(of: find.byType(CoverBackdrop), matching: find.byType(LayoutBuilder)),
          findsNothing,
        );

        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        expect(images, isNotEmpty);
        for (final image in images) {
          expect(image.gaplessPlayback, isTrue);
        }
      },
    );

    for (final bindViewportScroll in [false, true]) {
      testWidgets(
        'EdgeTuck across horizontal shelves binds to vertical ScrollPosition (bindViewportScroll=$bindViewportScroll)',
        (tester) async {
          final tracks = playerTracks().take(6).toList();
          final vertical = ScrollController();
          addTearDown(vertical.dispose);

          await _mountFeed(
            tester,
            controller: vertical,
            bindViewportScroll: bindViewportScroll,
            header: 80,
            size: const Size(400, 800),
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 120)),
              SliverToBoxAdapter(
                child: MediaCollection.columns(
                  tracks: tracks,
                  actions: TrackActions(
                    current: null,
                    playing: false,
                    play: (_) => () {},
                    favorite: (_) => () {},
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
              SliverToBoxAdapter(
                child: WeightedCardCarousel(
                  items: [
                    for (final t in tracks.take(3))
                      MediaCardItem(
                        title: t.title,
                        subtitle: t.artist,
                        artworkAsset: t.artworkAsset,
                        pressIdentity: t.id,
                        onTap: () {},
                      ),
                  ],
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
              SliverToBoxAdapter(
                child: MediaCollection.shelf(
                  artistCards: true,
                  items: [
                    for (final t in tracks.take(4))
                      MediaCardItem(
                        title: t.artist,
                        artworkAsset: t.artworkAsset,
                        pressIdentity: t.id,
                        onTap: () {},
                      ),
                  ],
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
              SliverToBoxAdapter(
                child: MediaCollection.chips(
                  items: [
                    for (var i = 0; i < 4; i++)
                      MediaCardItem(
                        title: 'Mood $i',
                        icon: Icons.bolt_rounded,
                        pressIdentity: ('mood', i),
                        onTap: () {},
                      ),
                  ],
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 1200)),
            ],
          );

          expect(tester.takeException(), isNull);
          for (final type in [MediaColumns, WeightedCardCarousel, MediaShelf, MediaChipRail]) {
            final tucks = find.descendant(of: find.byType(type), matching: find.byType(EdgeTuck));
            expect(tucks, findsWidgets, reason: 'Expected EdgeTuck inside $type');
            for (final element in tucks.evaluate()) {
              final render = element.renderObject! as RenderEdgeTuck;
              expect(
                render.position,
                same(vertical.position),
                reason: '$type EdgeTuck must bind to the vertical ScrollPosition',
              );
            }
          }

          vertical.jumpTo(260);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
        },
      );
    }

    testWidgets(
      'WeightedCardCarousel keeps focused index and tap-to-play in sync across compact ↔ wide',
      (tester) async {
        final tracks = playerTracks().take(4).toList();
        final tapped = <String>[];

        await _mountFeed(
          tester,
          size: const Size(400, 890),
          slivers: [
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                carouselKey: const ValueKey('resize-weighted'),
                items: [
                  for (final (i, track) in tracks.indexed)
                    MediaCardItem(
                      title: track.title,
                      subtitle: track.artist,
                      artworkAsset: track.artworkAsset,
                      pressIdentity: track.id,
                      onTap: () => tapped.add(track.id),
                      badge: '#${i + 1}',
                    ),
                ],
              ),
            ),
          ],
        );

        // Focus card #1 by tapping the peeking card in wide mode.
        const resizeKey = ValueKey('resize-weighted');
        final cards = find.descendant(of: find.byKey(resizeKey), matching: find.byType(InkWell));
        await tester.tap(cards.at(1));
        await tester.pumpAndSettle();
        expect(tapped, isEmpty);

        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-1'))),
          const Size(20, 6),
        );

        // Shrink below 360 dp into compact fallback mode.
        await tester.binding.setSurfaceSize(const Size(300, 890));
        await tester.pumpAndSettle();
        expect(find.byKey(resizeKey), findsNothing);

        // Grow back to wide mode -> Scrollable re-attaches at focused index 1 (not 0).
        await tester.binding.setSurfaceSize(const Size(400, 890));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(resizeKey), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-0'))),
          const Size(6, 6),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('carousel-indicator-1'))),
          const Size(20, 6),
        );

        // Tapping focused card #1 immediately plays tracks[1] (no desync).
        final focusedCard1 = find.ancestor(
          of: find.text(tracks[1].title),
          matching: find.byType(ClipRSuperellipse),
        );
        await tester.tap(focusedCard1);
        await tester.pump();
        expect(tapped, [tracks[1].id]);
      },
    );

    testWidgets('MediaChipRail merges isSelected onto the focusable button node', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await _mountFeed(
          tester,
          size: const Size(400, 890),
          slivers: [
            SliverToBoxAdapter(
              child: MediaCollection.chips(
                items: [
                  MediaCardItem(
                    key: const ValueKey('sem-chip-0'),
                    title: 'All',
                    selected: true,
                    pressIdentity: 0,
                    onTap: () {},
                  ),
                  MediaCardItem(
                    key: const ValueKey('sem-chip-1'),
                    title: 'Chill',
                    semanticLabel: 'Chill mood',
                    icon: Icons.spa_rounded,
                    pressIdentity: 1,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ],
        );

        final chip0 = tester
            .getSemantics(find.byKey(const ValueKey('sem-chip-0')))
            .getSemanticsData();
        final chip1 = tester
            .getSemantics(find.byKey(const ValueKey('sem-chip-1')))
            .getSemanticsData();
        expect(chip0.flagsCollection.isButton, isTrue);
        expect(chip0.flagsCollection.isSelected.toBoolOrNull(), isTrue);
        expect(chip0.hasAction(SemanticsAction.tap), isTrue);
        expect(chip1.flagsCollection.isButton, isTrue);
        expect(chip1.flagsCollection.isSelected.toBoolOrNull(), isFalse);
        expect(chip1.label, 'Chill mood');
        expect(chip1.hasAction(SemanticsAction.tap), isTrue);
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('Plain icon and halo-free pill compress before scroll wins the gesture', (
      tester,
    ) async {
      await _mountFeed(
        tester,
        disableAnimations: false,
        slivers: [
          SliverToBoxAdapter(
            child: Row(
              children: [
                ExpressiveIconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close),
                  onPressed: () {},
                ),
                ExpressivePillButton(onPressed: () {}, child: const Text('Lyrics')),
              ],
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 1200)),
        ],
      );
      for (final finder in [find.byType(IconButton), find.byType(FilledButton)]) {
        double scale() => tester.renderObject<RenderBox>(finder).getTransformTo(null).entry(0, 0);
        double radius() => _superellipseRadiusOf(
          tester,
          find.descendant(of: finder, matching: find.byType(Material)).first,
        ).topLeft.x;
        expect(radius(), 24);
        final held = await tester.startGesture(tester.getCenter(finder));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 48));
        expect(scale(), lessThan(1));
        expect(radius(), lessThan(24));
        await held.cancel();
        await tester.pumpAndSettle();
        expect(scale(), 1);
        expect(radius(), 24);
      }
    });

    testWidgets('Icon selection interpolates its resting shape in both directions', (tester) async {
      final selected = ValueNotifier(false);
      addTearDown(selected.dispose);
      await _mountFeed(
        tester,
        disableAnimations: false,
        slivers: [
          SliverToBoxAdapter(
            child: ValueListenableBuilder<bool>(
              valueListenable: selected,
              builder: (_, value, _) => ExpressiveIconButton(
                tooltip: 'Shuffle',
                selected: value,
                onPressed: () {},
                icon: const Icon(Icons.shuffle),
              ),
            ),
          ),
        ],
      );
      double radius() => _superellipseRadiusOf(
        tester,
        find.descendant(of: find.byType(IconButton), matching: find.byType(Material)).first,
      ).topLeft.x;
      for (final value in [true, false]) {
        selected.value = value;
        await tester.pump();
        await tester.pump(AppMotion.short ~/ 2);
        expect(radius(), inExclusiveRange(15, 24));
        await tester.pumpAndSettle();
        expect(radius(), value ? 15 : 24);
      }
    });

    testWidgets('Connected press expands the segment and tightens its seam until release', (
      tester,
    ) async {
      await _mountFeed(
        tester,
        disableAnimations: false,
        slivers: [
          SliverToBoxAdapter(
            child: ConnectedButtonGroup(
              segments: [
                for (final label in ['Play', 'Shuffle', 'Save'])
                  ConnectedButtonSegment(label: label, onPressed: () {}),
              ],
            ),
          ),
        ],
      );
      final buttons = find.byType(FilledButton);
      final middle = buttons.at(1);
      double width(Finder finder) => tester.getSize(finder).width;
      double seam() => _superellipseRadiusOf(
        tester,
        find.descendant(of: middle, matching: find.byType(Material)).first,
      ).topLeft.x;
      final rest = width(middle);
      expect(seam(), AppRadius.groupInner);
      final held = await tester.startGesture(tester.getCenter(middle));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(width(middle), greaterThan(rest));
      expect(width(buttons.first), lessThan(rest));
      expect(width(buttons.last), lessThan(rest));
      expect(seam(), inExclusiveRange(AppRadius.seamPressed, AppRadius.groupInner));
      await tester.pumpAndSettle();
      expect(seam(), closeTo(AppRadius.seamPressed, .01));
      await held.cancel();
      await tester.pumpAndSettle();
      expect(width(middle), closeTo(rest, .01));
      expect(seam(), AppRadius.groupInner);
    });

    testWidgets('Unbounded connected actions cancel a held tap when the action changes', (
      tester,
    ) async {
      final revision = ValueNotifier(0);
      addTearDown(revision.dispose);
      final tapped = <int>[];
      const key = ValueKey('changing-action');
      await _mountFeed(
        tester,
        slivers: [
          SliverToBoxAdapter(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ValueListenableBuilder<int>(
                valueListenable: revision,
                builder: (_, value, _) => ConnectedButtonGroup(
                  segments: [
                    ConnectedButtonSegment(
                      key: key,
                      label: 'Play',
                      actionIdentity: value,
                      onPressed: () => tapped.add(value),
                    ),
                    ConnectedButtonSegment(label: 'Shuffle', onPressed: () {}),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
      final button = find.byKey(key);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(52));
      expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
      final held = await tester.startGesture(tester.getCenter(button));
      revision.value++;
      await tester.pump();
      await held.up();
      await tester.pumpAndSettle();
      expect(tapped, isEmpty);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(tapped, [1]);
      expect(tester.layers.whereType<ClipPathLayer>(), isEmpty);
    });

    testWidgets(
      'ConnectedButtonGroup merges semantics, handles segment count changes, and survives Row ↔ Column mid-press',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final count = ValueNotifier<int>(2);
        final width = ValueNotifier<double>(400);
        addTearDown(count.dispose);
        addTearDown(width.dispose);
        final tapped = <int>[];

        try {
          await _mountFeed(
            tester,
            size: const Size(400, 890),
            disableAnimations: false,
            slivers: [
              SliverToBoxAdapter(
                child: ListenableBuilder(
                  listenable: Listenable.merge([count, width]),
                  builder: (_, _) => Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: width.value,
                      child: ConnectedButtonGroup(
                        selectedIndex: 0,
                        segments: [
                          for (var i = 0; i < count.value; i++)
                            ConnectedButtonSegment(
                              key: ValueKey('seg-$i'),
                              label: 'Segment $i',
                              icon: Icons.music_note_rounded,
                              onPressed: () => tapped.add(i),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );

          final seg0 = tester.getSemantics(find.byKey(const ValueKey('seg-0'))).getSemanticsData();
          final seg1 = tester.getSemantics(find.byKey(const ValueKey('seg-1'))).getSemanticsData();
          expect(seg0.flagsCollection.isButton, isTrue);
          expect(seg0.flagsCollection.isSelected.toBoolOrNull(), isTrue);
          expect(seg0.hasAction(SemanticsAction.tap), isTrue);
          expect(seg1.flagsCollection.isButton, isTrue);
          expect(seg1.flagsCollection.isSelected.toBoolOrNull(), isFalse);
          expect(seg1.hasAction(SemanticsAction.tap), isTrue);

          // Hold segment 0 down while crossing the Row -> Column width threshold.
          final held = await tester.startGesture(
            tester.getCenter(find.byKey(const ValueKey('seg-0'))),
          );
          await tester.pump(const Duration(milliseconds: 60));
          width.value = 180;
          await tester.pump();
          await held.up();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // Change segment count dynamically (2 -> 3) and return to Row layout.
          width.value = 400;
          count.value = 3;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('seg-2')), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('seg-2')));
          await tester.pumpAndSettle();
          expect(tapped, contains(2));
        } finally {
          semantics.dispose();
        }
      },
    );
  });
}
