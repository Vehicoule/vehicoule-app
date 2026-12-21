import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/cover.dart';
import 'package:vehicoule/explore/explore_hub.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/explore_repository.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music/weighted_card_carousel.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/connected_button_group.dart';
import 'package:vehicoule/ui/edge_tuck.dart';

import 'player_test_support.dart';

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

bool _hasDuplicateRepaintBoundary(RenderObject root) {
  var duplicate = false;
  void walk(RenderObject node) {
    if (duplicate) return;
    node.visitChildren((child) {
      if (node is RenderRepaintBoundary && child is RenderRepaintBoundary) {
        duplicate = true;
        return;
      }
      walk(child);
    });
  }

  walk(root);
  return duplicate;
}

class _LayoutPaintProbe extends SingleChildRenderObjectWidget {
  const _LayoutPaintProbe({required this.onLayout, required this.onPaint, required super.child});

  final VoidCallback onLayout;
  final VoidCallback onPaint;

  @override
  _RenderLayoutPaintProbe createRenderObject(BuildContext context) =>
      _RenderLayoutPaintProbe(onLayout: onLayout, onPaint: onPaint);

  @override
  void updateRenderObject(BuildContext context, _RenderLayoutPaintProbe renderObject) {
    renderObject
      ..onLayout = onLayout
      ..onPaint = onPaint;
  }
}

class _RenderLayoutPaintProbe extends RenderProxyBox {
  _RenderLayoutPaintProbe({required this.onLayout, required this.onPaint});

  VoidCallback onLayout;
  VoidCallback onPaint;

  @override
  void performLayout() {
    onLayout();
    super.performLayout();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    onPaint();
    super.paint(context, offset);
  }
}

List<MediaCardItem> _makeItems(
  List<Track> tracks, {
  void Function(String)? onTap,
  int? activeIndex,
  int identityVersion = 0,
}) => [
  for (final (i, track) in tracks.indexed)
    MediaCardItem(
      title: track.title,
      subtitle: track.artist,
      artworkAsset: track.artworkAsset,
      badge: '#${i + 1}',
      active: i == activeIndex,
      pressIdentity: (track.id, identityVersion),
      onTap: onTap == null ? () {} : () => onTap(track.id),
    ),
];

Future<void> _mountHost(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(412, 890),
  bool disableAnimations = true,
  double textScale = 1.0,
  TextDirection textDirection = TextDirection.ltr,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.light),
      locale: const Locale('en'),
      supportedLocales: const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          devicePixelRatio: 3,
        ),
        child: Directionality(
          textDirection: textDirection,
          child: DefaultAssetBundle(
            bundle: ArtworkBundle(),
            child: Scaffold(body: child),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('horizontal carousel scroll isolates sibling layout/paint and outer RenderViewport', (
    tester,
  ) async {
    final tracks = playerTracks().take(4).toList();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    const carouselKey = ValueKey('isolated-carousel');

    var aboveLayouts = 0;
    var abovePaints = 0;
    var belowLayouts = 0;
    var belowPaints = 0;

    await _mountHost(
      tester,
      Feed(
        scroll: scroll,
        header: 100,
        slivers: [
          SliverToBoxAdapter(
            child: _LayoutPaintProbe(
              onLayout: () => aboveLayouts++,
              onPaint: () => abovePaints++,
              child: const SizedBox(height: 56, child: Text('Above sibling')),
            ),
          ),
          SliverToBoxAdapter(
            child: WeightedCardCarousel(carouselKey: carouselKey, items: _makeItems(tracks)),
          ),
          SliverToBoxAdapter(
            child: _LayoutPaintProbe(
              onLayout: () => belowLayouts++,
              onPaint: () => belowPaints++,
              child: const SizedBox(height: 56, child: Text('Below sibling')),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 1200)),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final viewport = tester.renderObject(find.byType(Viewport).first) as RenderViewport;
    final carouselController = tester.widget<Scrollable>(find.byKey(carouselKey)).controller!;

    aboveLayouts = 0;
    abovePaints = 0;
    belowLayouts = 0;
    belowPaints = 0;
    var viewportRepaints = 0;

    final step = carouselController.position.maxScrollExtent / (tracks.length - 1);
    for (var i = 1; i <= 12; i++) {
      final before = _snapshotBoundary(viewport);
      carouselController.jumpTo(step * (i / 12));
      await tester.pump();
      if (_picturesChanged(before, _snapshotBoundary(viewport))) {
        viewportRepaints++;
      }
    }

    expect(aboveLayouts, 0, reason: 'Horizontal scroll must not relayout siblings above');
    expect(abovePaints, 0, reason: 'Horizontal scroll must not repaint siblings above');
    expect(belowLayouts, 0, reason: 'Horizontal scroll must not relayout siblings below');
    expect(belowPaints, 0, reason: 'Horizontal scroll must not repaint siblings below');
    expect(viewportRepaints, 0, reason: 'Horizontal scroll must not repaint outer RenderViewport');
    expect(_hasClipPathLayer(tester.binding.renderViews.first.debugLayer), isFalse);
    expect(_hasDuplicateRepaintBoundary(viewport), isFalse);
  });

  testWidgets(
    'ExploreHub horizontal carousel scroll keeps RenderViewport and ConnectedButtonGroup clean with zero duplicate boundaries',
    (tester) async {
      final tracks = playerTracks();
      final base = const LocalDebugExploreSource().build(tracks);
      final discover = [
        ...base.discoverCarousel,
        for (var i = base.discoverCarousel.length; i < 4; i++)
          ExploreCurrent.fromAlbum(
            ExploreAlbum(
              id: 'extra-discover-$i',
              title: tracks[i].title,
              artist: tracks[i].artist,
              kind: ExploreAlbumKind.album,
              categoryId: 'ambient',
              tracks: [tracks[i]],
              artworkAsset: tracks[i].artworkAsset,
            ),
            badge: ExploreBadge.curated,
          ),
      ];
      final catalog = ExploreCatalog(
        tracks: base.tracks,
        categories: base.categories,
        primaryGenreByTrackId: {
          for (final track in base.tracks) track.id: ?base.primaryGenreIdForTrack(track.id),
        },
        discoverCarousel: discover,
        newAlbums: base.newAlbums,
        newSingles: base.newSingles,
        topTracks: base.topTracks,
        topAlbums: base.topAlbums,
        regions: base.regions,
      );
      expect(catalog.discoverCarousel.length, greaterThanOrEqualTo(4));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await _mountHost(
        tester,
        ExploreHub.actions(
          scroll: scroll,
          header: 100,
          catalog: catalog,
          rankedGenres: const [],
          actions: TrackActions(
            current: tracks.first,
            playing: false,
            play: (_) => () {},
            favorite: (_) => () {},
          ),
          onOpenCategory: (_) {},
          onOpenMoodsGenres: () {},
          onOpenReleases: () {},
          onOpenCharts: () {},
        ),
      );
      await tester.pumpAndSettle();

      final exploreRender = tester.renderObject(find.byType(ExploreHub));
      expect(_hasDuplicateRepaintBoundary(exploreRender), isFalse);

      final viewport = tester.renderObject(
        find.descendant(of: find.byType(ExploreHub), matching: find.byType(Viewport)).first,
      ) as RenderViewport;
      final buttonGroupBoundary = tester.renderObject(
        find
            .ancestor(of: find.byType(ConnectedButtonGroup), matching: find.byType(RepaintBoundary))
            .first,
      );
      expect(buttonGroupBoundary, isNot(same(viewport)));

      final carouselController = tester
          .widget<Scrollable>(find.byKey(const ValueKey('explore-discover-carousel')))
          .controller!;
      final step =
          carouselController.position.maxScrollExtent / (catalog.discoverCarousel.length - 1);

      var viewportRepaints = 0;
      var buttonGroupRepaints = 0;
      for (var i = 1; i <= 10; i++) {
        final beforeVp = _snapshotBoundary(viewport);
        final beforeBg = _snapshotBoundary(buttonGroupBoundary);
        carouselController.jumpTo(step * (i / 10));
        await tester.pump();
        if (_picturesChanged(beforeVp, _snapshotBoundary(viewport))) viewportRepaints++;
        if (_picturesChanged(beforeBg, _snapshotBoundary(buttonGroupBoundary))) {
          buttonGroupRepaints++;
        }
      }

      expect(viewportRepaints, 0);
      expect(buttonGroupRepaints, 0);
      expect(_hasClipPathLayer(tester.binding.renderViews.first.debugLayer), isFalse);
    },
  );

  testWidgets(
    'resizing cards do not wrap CoverBackdrop in an invalidating boundary, reuse constant-size overlay boundary, and skip off-window layout',
    (tester) async {
      final tracks = playerTracks().take(4).toList();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      const carouselKey = ValueKey('card-boundary-carousel');

      await _mountHost(
        tester,
        Feed(
          scroll: scroll,
          header: 100,
          slivers: [
            SliverToBoxAdapter(
              child: WeightedCardCarousel(carouselKey: carouselKey, items: _makeItems(tracks)),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 1200)),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final scrollableFinder = find.byKey(carouselKey);

      // No RepaintBoundary directly wraps a resizing CoverBackdrop.
      final backdrops = find.descendant(
        of: scrollableFinder,
        matching: find.byType(CoverBackdrop, skipOffstage: false),
        skipOffstage: false,
      );
      expect(backdrops, findsNWidgets(4));
      for (final element in backdrops.evaluate()) {
        expect(
          element.renderObject!.parent,
          isNot(isA<RenderRepaintBoundary>()),
          reason: 'Resizing CoverBackdrop must not be wrapped in an invalidating RepaintBoundary',
        );
      }

      // Off-window cards (2 and 3) have not laid out their inner card subtree at rest.
      final backdropList = backdrops.evaluate().toList();
      expect((backdropList[0].renderObject! as RenderBox).hasSize, isTrue);
      expect((backdropList[1].renderObject! as RenderBox).hasSize, isTrue);
      expect((backdropList[2].renderObject! as RenderBox).hasSize, isFalse);
      expect((backdropList[3].renderObject! as RenderBox).hasSize, isFalse);

      // Each visible card's OverflowBox wraps a constant-size RepaintBoundary around its overlay.
      final overflowBoxes = find
          .descendant(
            of: scrollableFinder,
            matching: find.byType(OverflowBox, skipOffstage: false),
            skipOffstage: false,
          )
          .evaluate()
          .toList();
      expect(overflowBoxes, hasLength(4));
      final overlay0 =
          (overflowBoxes[0].renderObject! as RenderObjectWithChildMixin<RenderBox>).child!
              as RenderRepaintBoundary;
      final overlay1 =
          (overflowBoxes[1].renderObject! as RenderObjectWithChildMixin<RenderBox>).child!
              as RenderRepaintBoundary;
      final expectedOverlaySize = overlay0.size;

      final controller = tester.widget<Scrollable>(scrollableFinder).controller!;
      final step = controller.position.maxScrollExtent / (tracks.length - 1);

      var overlay0Repaints = 0;
      var overlay1Repaints = 0;
      var overlay1PaintedOnce = _snapshotBoundary(overlay1) != null;

      // Scrub forward from card 0 -> card 1 and back to card 0.
      final offsets = [
        for (var i = 1; i <= 12; i++) step * (i / 12),
        for (var i = 11; i >= 0; i--) step * (i / 12),
      ];
      for (final offset in offsets) {
        final before0 = _snapshotBoundary(overlay0);
        final before1 = _snapshotBoundary(overlay1);
        controller.jumpTo(offset);
        await tester.pump();
        final after0 = _snapshotBoundary(overlay0);
        final after1 = _snapshotBoundary(overlay1);
        if (_picturesChanged(before0, after0)) overlay0Repaints++;
        if (after1 != null) {
          if (!overlay1PaintedOnce) {
            overlay1PaintedOnce = true;
          } else if (_picturesChanged(before1, after1)) {
            overlay1Repaints++;
          }
        }
        expect(overlay0.size, expectedOverlaySize);
        expect(overlay1.size, expectedOverlaySize);
      }

      expect(
        overlay0Repaints,
        0,
        reason: 'Already-revealed overlay must never repaint during fling',
      );
      expect(overlay1PaintedOnce, isTrue, reason: 'Incoming card overlay must paint on reveal');
      expect(
        overlay1Repaints,
        0,
        reason: 'Incoming card overlay must not repaint after its initial reveal',
      );
      // Card 2 became visible during the 0 -> 1 transition and laid out on demand.
      expect((backdropList[2].renderObject! as RenderBox).hasSize, isTrue);
      // Card 3 stayed off-window the entire time and never laid out.
      expect((backdropList[3].renderObject! as RenderBox).hasSize, isFalse);
    },
  );

  testWidgets(
    'vertical scroll keeps interior carousel, ConnectedButtonGroup, and card overlays free of repaints',
    (tester) async {
      final tracks = playerTracks().take(4).toList();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      const carouselKey = ValueKey('vertical-scroll-carousel');

      await _mountHost(
        tester,
        Feed(
          scroll: scroll,
          header: 100,
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
            SliverToBoxAdapter(
              child: RepaintBoundary(
                child: ConnectedButtonGroup(
                  segments: [
                    ConnectedButtonSegment(label: 'Releases', onPressed: () {}),
                    ConnectedButtonSegment(label: 'Charts', onPressed: () {}),
                  ],
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
            SliverToBoxAdapter(
              child: WeightedCardCarousel(carouselKey: carouselKey, items: _makeItems(tracks)),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 1200)),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final carouselBoundary = tester.renderObject(
        find
            .descendant(
              of: find.byType(WeightedCardCarousel),
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );
      final buttonBoundary = tester.renderObject(
        find
            .ancestor(of: find.byType(ConnectedButtonGroup), matching: find.byType(RepaintBoundary))
            .first,
      );
      final overlay0 =
          (tester.renderObject(
                find
                    .descendant(of: find.byKey(carouselKey), matching: find.byType(OverflowBox))
                    .first,
              ) as RenderObjectWithChildMixin<RenderBox>).child!
              as RenderRepaintBoundary;

      // Scroll while both ConnectedButtonGroup (y=220..272) and carousel (y=296..494)
      // stay strictly inside [header=100, viewport=890].
      var carouselInteriorRepaints = 0;
      var buttonInteriorRepaints = 0;
      var overlayRepaints = 0;
      for (var y = 10.0; y <= 100.0; y += 15.0) {
        final beforeC = _snapshotBoundary(carouselBoundary);
        final beforeB = _snapshotBoundary(buttonBoundary);
        final beforeO = _snapshotBoundary(overlay0);
        scroll.jumpTo(y);
        await tester.pump();
        if (_picturesChanged(beforeC, _snapshotBoundary(carouselBoundary))) {
          carouselInteriorRepaints++;
        }
        if (_picturesChanged(beforeB, _snapshotBoundary(buttonBoundary))) {
          buttonInteriorRepaints++;
        }
        if (_picturesChanged(beforeO, _snapshotBoundary(overlay0))) {
          overlayRepaints++;
        }
      }
      expect(carouselInteriorRepaints, 0);
      expect(buttonInteriorRepaints, 0);
      expect(overlayRepaints, 0);

      // Now scroll the carousel across the top EdgeTuck boundary (y=220..340):
      // overlay must still not repaint while RenderEdgeTuck fades/clips the card.
      for (var y = 220.0; y <= 340.0; y += 20.0) {
        final beforeO = _snapshotBoundary(overlay0);
        scroll.jumpTo(y);
        await tester.pump();
        if (_picturesChanged(beforeO, _snapshotBoundary(overlay0))) {
          overlayRepaints++;
        }
      }
      expect(overlayRepaints, 0);
    },
  );

  testWidgets(
    'ActiveEqualizer 30 Hz ticks stay isolated from carousel, overlay, and outer RenderViewport',
    (tester) async {
      final tracks = playerTracks().take(4).toList();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      const carouselKey = ValueKey('eq-carousel');

      await _mountHost(
        tester,
        disableAnimations: false,
        Feed(
          scroll: scroll,
          header: 100,
          slivers: [
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                carouselKey: carouselKey,
                items: _makeItems(tracks, activeIndex: 0),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 1200)),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final viewport = tester.renderObject(find.byType(Viewport).first) as RenderViewport;
      final carouselBoundary = tester.renderObject(
        find
            .descendant(
              of: find.byType(WeightedCardCarousel),
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );
      final eqBoundary = tester.renderObject(
        find
            .ancestor(
              of: find.byKey(const ValueKey('playing-bars')),
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );

      var viewportRepaints = 0;
      var carouselRepaints = 0;
      var eqRepaints = 0;
      for (var i = 0; i < 5; i++) {
        final beforeVp = _snapshotBoundary(viewport);
        final beforeC = _snapshotBoundary(carouselBoundary);
        final beforeEq = _snapshotBoundary(eqBoundary);
        await tester.pump(const Duration(milliseconds: 40));
        if (_picturesChanged(beforeVp, _snapshotBoundary(viewport))) viewportRepaints++;
        if (_picturesChanged(beforeC, _snapshotBoundary(carouselBoundary))) carouselRepaints++;
        if (_picturesChanged(beforeEq, _snapshotBoundary(eqBoundary))) eqRepaints++;
      }

      expect(eqRepaints, greaterThan(0), reason: 'ActiveEqualizer should animate while visible');
      expect(carouselRepaints, 0);
      expect(viewportRepaints, 0);
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'Shared timer clock registers zero VSYNC callbacks',
      );
    },
  );

  testWidgets(
    'preserves exact CoverBackdrop sizing, cover crop box, tap geometry, and press cancellation across LTR and RTL',
    (tester) async {
      for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
        final tracks = playerTracks().take(4).toList();
        final tapped = <String>[];
        final version = ValueNotifier<int>(0);
        addTearDown(version.dispose);
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        const carouselKey = ValueKey('geometry-check-carousel');

        await _mountHost(
          tester,
          textDirection: direction,
          Feed(
            scroll: scroll,
            header: 100,
            slivers: [
              SliverToBoxAdapter(
                child: ValueListenableBuilder<int>(
                  valueListenable: version,
                  builder: (_, v, _) => WeightedCardCarousel(
                    carouselKey: carouselKey,
                    items: _makeItems(tracks, onTap: tapped.add, identityVersion: v),
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 1200)),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final scrollableFinder = find.byKey(carouselKey);
        final carouselRect = tester.getRect(scrollableFinder);
        const gap = 8.0;
        final usable = carouselRect.width - gap;
        final heroW = usable * 0.7;
        final peekW = usable * 0.3;
        final step = heroW + gap;
        final controller = tester.widget<Scrollable>(scrollableFinder).controller!;

        // At mid-transition u=0.5, CoverBackdrop must have exact resized card width (not fixed heroW)
        // so BoxFit.cover crop matches the exact visible column width.
        controller.jumpTo(step * 0.5);
        await tester.pump();

        final visibleBackdrops = find
            .descendant(of: scrollableFinder, matching: find.byType(CoverBackdrop))
            .evaluate()
            .map((e) => (e.renderObject! as RenderBox).size.width)
            .toList();
        expect(visibleBackdrops, hasLength(3));
        expect(visibleBackdrops[0], closeTo(heroW * 0.5, 0.1));
        expect(visibleBackdrops[1], closeTo(peekW + (heroW - peekW) * 0.5, 0.1));
        expect(visibleBackdrops[2], closeTo(peekW * 0.5, 0.1));

        // Return to page 0, check tap-to-focus on peeking card and press cancellation on hero.
        controller.jumpTo(0);
        await tester.pumpAndSettle();

        final visibleCards = find.descendant(of: scrollableFinder, matching: find.byType(InkWell));
        expect(visibleCards, findsNWidgets(2));

        // Press cancellation when identity changes mid-press.
        final gesture = await tester.startGesture(tester.getCenter(visibleCards.at(0)));
        await tester.pump();
        version.value++;
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(tapped, isEmpty);

        // Tap peeking card #1 -> focuses #1 with reduced motion (jumpTo), does not fire onTap.
        await tester.tap(visibleCards.at(1));
        await tester.pumpAndSettle();
        expect(tapped, isEmpty);
        expect(controller.offset, closeTo(step, 0.1));

        // Tap focused card #1 -> fires onTap.
        final card1 = find.ancestor(
          of: find.text(tracks[1].title),
          matching: find.byType(ClipRSuperellipse),
        );
        await tester.tap(card1);
        await tester.pump();
        expect(tapped, [tracks[1].id]);
      }
    },
  );
}
