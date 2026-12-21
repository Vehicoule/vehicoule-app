import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/cover.dart';
import 'package:vehicoule/home/banner_progress.dart';
import 'package:vehicoule/home/music_home.dart';
import 'package:vehicoule/music/media_card.dart';
import 'package:vehicoule/music/media_collection.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/edge_tuck.dart';
import 'package:vehicoule/ui/text.dart';

import 'player_test_support.dart';

class _PaintCounterPainter extends CustomPainter {
  _PaintCounterPainter({required this.onPaint, super.repaint});

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF335577));
  }

  @override
  bool shouldRepaint(_PaintCounterPainter oldDelegate) => false;
}

Widget _appShell({
  required Size size,
  required Widget child,
  TextDirection textDirection = TextDirection.ltr,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: playerTheme(Brightness.light),
  locale: const Locale('en'),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  home: MediaQuery(
    data: MediaQueryData(
      size: size,
      padding: const EdgeInsets.only(top: 44, bottom: 24),
      devicePixelRatio: 3,
      disableAnimations: false,
    ),
    child: Directionality(
      textDirection: textDirection,
      child: DefaultAssetBundle(
        bundle: ArtworkBundle(),
        child: Scaffold(body: child),
      ),
    ),
  ),
);

List<RenderRepaintBoundary> _directItemBoundaries(RenderViewport viewport) {
  final result = <RenderRepaintBoundary>[];
  void visit(RenderObject ro) {
    if (ro is RenderRepaintBoundary) {
      result.add(ro);
      return;
    }
    ro.visitChildren(visit);
  }

  viewport.visitChildren(visit);
  return result;
}

RenderEdgeTuck _edgeAncestor(WidgetTester tester, Finder finder) {
  RenderObject? ro = tester.renderObject(finder);
  while (ro != null && ro is! RenderEdgeTuck) {
    ro = ro.parent;
  }
  expect(ro, isA<RenderEdgeTuck>());
  return ro! as RenderEdgeTuck;
}

int _countRepaintBoundariesBetween(RenderObject descendant, RenderObject stopAt) {
  var count = 0;
  RenderObject? ro = descendant.parent;
  while (ro != null && !identical(ro, stopAt)) {
    if (ro is RenderRepaintBoundary) count++;
    ro = ro.parent;
  }
  return count;
}

void main() {
  testWidgets(
    'EdgeTuck caches row and card children across edge fade/clip frames, invalidates on child updates, and skips labels',
    (tester) async {
      const size = Size(400, 800);
      const header = 100.0;
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = ScrollController();
      addTearDown(controller.dispose);
      final childTick = ValueNotifier<int>(0);
      addTearDown(childTick.dispose);

      var rowPaints = 0;
      var cardPaints = 0;

      await tester.pumpWidget(
        _appShell(
          size: size,
          child: FeedViewport(
            height: size.height,
            width: size.width,
            scroll: controller,
            header: header,
            child: CustomScrollView(
              controller: controller,
              slivers: [
                const SliverToBoxAdapter(child: SizedBox(height: 260)),
                SliverToBoxAdapter(
                  child: RepaintBoundary(
                    child: EdgeActions(
                      kind: EdgeKind.row,
                      first: false,
                      last: false,
                      child: SizedBox(
                        key: const ValueKey('tuck-row'),
                        height: 68,
                        child: CustomPaint(
                          painter: _PaintCounterPainter(
                            onPaint: () => rowPaints++,
                            repaint: childTick,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 40)),
                SliverToBoxAdapter(
                  child: RepaintBoundary(
                    child: EdgeActions(
                      kind: EdgeKind.card,
                      child: SizedBox(
                        key: const ValueKey('tuck-card'),
                        height: 120,
                        child: CustomPaint(
                          painter: _PaintCounterPainter(onPaint: () => cardPaints++),
                        ),
                      ),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 40)),
                const SliverToBoxAdapter(
                  child: EdgeTuck(
                    kind: EdgeKind.label,
                    child: SizedBox(key: ValueKey('tuck-label'), height: 32, child: Text('Label')),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 1400)),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rowEdge = _edgeAncestor(tester, find.byKey(const ValueKey('tuck-row')));
      final cardEdge = _edgeAncestor(tester, find.byKey(const ValueKey('tuck-card')));
      final labelEdge = _edgeAncestor(tester, find.byKey(const ValueKey('tuck-label')));

      // Interior: no transient compositing layers and zero child paints on interior scroll.
      expect(rowEdge.alwaysNeedsCompositing, isFalse);
      expect(cardEdge.alwaysNeedsCompositing, isFalse);
      expect(labelEdge.alwaysNeedsCompositing, isFalse);
      expect(tester.layers.whereType<ClipRSuperellipseLayer>(), isEmpty);

      final beforeInteriorScroll = (rowPaints, cardPaints);
      controller.jumpTo(10);
      await tester.pump();
      expect((rowPaints, cardPaints), beforeInteriorScroll);

      // Move row into top morph + clip + fade band (row starts at y=260, header=100).
      // Frame 1 entering the edge populates the transient child layer once.
      controller.jumpTo(140);
      await tester.pump();
      expect(rowEdge.alwaysNeedsCompositing, isTrue);
      expect(tester.layers.whereType<ClipRSuperellipseLayer>(), hasLength(1));
      final rowAfterEntry = rowPaints;

      // Subsequent frames traversing clip and opacity fade reuse _childLayer with 0 child paints.
      for (final offset in [165.0, 175.0, 185.0, 195.0, 205.0]) {
        controller.jumpTo(offset);
        await tester.pump();
        expect(
          rowPaints,
          rowAfterEntry,
          reason: 'Tucking row child repainted at offset $offset instead of reusing _childLayer',
        );
      }
      expect(
        tester.layers.whereType<OpacityLayer>().any((l) => (l.alpha ?? 255) > 0 && l.alpha! < 255),
        isTrue,
      );

      // Child invalidation while crossing the edge immediately repaints once, then caches again.
      childTick.value++;
      await tester.pump();
      expect(rowPaints, rowAfterEntry + 1);

      controller.jumpTo(208);
      await tester.pump();
      expect(rowPaints, rowAfterEntry + 1);

      // Scroll row past cutoff (y=260..328, cutoff=16, header=100 -> hidden at offset >= 213).
      controller.jumpTo(220);
      await tester.pump();
      await tester.pump();
      expect(rowEdge.alwaysNeedsCompositing, isFalse);

      // Now move card into top edge band (card at y=368..488, header=100).
      controller.jumpTo(280);
      await tester.pump();
      expect(cardEdge.alwaysNeedsCompositing, isTrue);
      final cardAfterEntry = cardPaints;
      for (final offset in [300.0, 320.0, 340.0, 360.0]) {
        controller.jumpTo(offset);
        await tester.pump();
        expect(
          cardPaints,
          cardAfterEntry,
          reason: 'Tucking card child repainted at offset $offset',
        );
      }

      // Label crossing top edge (y=528..560, header=100) must never allocate a child layer.
      controller.jumpTo(435);
      await tester.pump();
      expect(labelEdge.alwaysNeedsCompositing, isFalse);

      // Returning row and card to interior releases all transient compositing & layers.
      controller.jumpTo(0);
      await tester.pump();
      await tester.pump();
      expect(rowEdge.alwaysNeedsCompositing, isFalse);
      expect(cardEdge.alwaysNeedsCompositing, isFalse);
      expect(tester.layers.whereType<ClipRSuperellipseLayer>(), isEmpty);
    },
  );

  testWidgets(
    'Offscreen cached EdgeTuck enters bottom edge with a single child paint and stays idle while offscreen',
    (tester) async {
      const size = Size(400, 800);
      const header = 100.0;
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = ScrollController();
      addTearDown(controller.dispose);
      final semantics = tester.ensureSemantics();
      try {
        var cachedPaints = 0;

        await tester.pumpWidget(
          _appShell(
            size: size,
            child: FeedViewport(
              height: size.height,
              width: size.width,
              scroll: controller,
              header: header,
              child: CustomScrollView(
                controller: controller,
                slivers: [
                  const SliverToBoxAdapter(child: SizedBox(height: 920)),
                  SliverToBoxAdapter(
                    child: RepaintBoundary(
                      child: EdgeActions(
                        kind: EdgeKind.card,
                        child: SizedBox(
                          key: const ValueKey('cached-card'),
                          height: 120,
                          child: CustomPaint(
                            painter: _PaintCounterPainter(onPaint: () => cachedPaints++),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 600)),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final cachedEdge = _edgeAncestor(
          tester,
          find.byKey(const ValueKey('cached-card'), skipOffstage: false),
        );
        expect(cachedPaints, 0);
        expect(cachedEdge.alwaysNeedsCompositing, isFalse);

        // Small scroll while still offscreen in cacheExtent must not dirty semantics or enable compositing.
        controller.jumpTo(20);
        expect(cachedEdge.debugNeedsSemanticsUpdate, isFalse);
        expect(cachedEdge.alwaysNeedsCompositing, isFalse);
        await tester.pump();
        expect(cachedPaints, 0);

        // Scroll directly into bottom edge (y = 920 - offset; at offset 150, y = 770 -> 30 dp visible).
        controller.jumpTo(150);
        await tester.pump();
        expect(cachedEdge.alwaysNeedsCompositing, isTrue);
        expect(cachedPaints, 1, reason: 'First frame entering bottom edge should paint child once');

        // Next frames scrolling up into the viewport must reuse _childLayer (0 extra child paints).
        for (final offset in [165.0, 185.0, 210.0]) {
          controller.jumpTo(offset);
          await tester.pump();
          expect(
            cachedPaints,
            1,
            reason: 'Cached card entering bottom edge repainted at offset $offset',
          );
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'EdgeTuck child containing an inner RepaintBoundary caches cleanly during edge fade and releases on exit',
    (tester) async {
      const size = Size(400, 800);
      const header = 100.0;
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = ScrollController();
      addTearDown(controller.dispose);
      final innerTick = ValueNotifier<int>(0);
      addTearDown(innerTick.dispose);

      var outerChildPaints = 0;
      var innerBoundaryPaints = 0;

      await tester.pumpWidget(
        _appShell(
          size: size,
          child: FeedViewport(
            height: size.height,
            width: size.width,
            scroll: controller,
            header: header,
            child: CustomScrollView(
              controller: controller,
              slivers: [
                const SliverToBoxAdapter(child: SizedBox(height: 260)),
                SliverToBoxAdapter(
                  child: RepaintBoundary(
                    child: EdgeActions(
                      kind: EdgeKind.card,
                      child: SizedBox(
                        key: const ValueKey('nested-boundary-card'),
                        height: 140,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              child: CustomPaint(
                                painter: _PaintCounterPainter(
                                  onPaint: () => innerBoundaryPaints++,
                                  repaint: innerTick,
                                ),
                              ),
                            ),
                            CustomPaint(
                              painter: _PaintCounterPainter(onPaint: () => outerChildPaints++),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 1200)),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter top edge band (y=260..400, header=100 -> crossing top at offset 180).
      controller.jumpTo(180);
      await tester.pump();
      final outerAfterEntry = outerChildPaints;
      final innerAfterEntry = innerBoundaryPaints;

      // Scroll through edge: neither outer child nor inner boundary repaints.
      for (final offset in [200.0, 220.0, 240.0]) {
        controller.jumpTo(offset);
        await tester.pump();
        expect(outerChildPaints, outerAfterEntry);
        expect(innerBoundaryPaints, innerAfterEntry);
      }

      // Inner RepaintBoundary updates in place without repainting its sibling inside _childLayer.
      innerTick.value++;
      await tester.pump();
      expect(innerBoundaryPaints, innerAfterEntry + 1);
      expect(outerChildPaints, outerAfterEntry);

      // Simultaneous inner update + exit back to interior succeeds cleanly with zero exceptions.
      innerTick.value++;
      controller.jumpTo(0);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(tester.layers.whereType<ClipRSuperellipseLayer>(), isEmpty);
    },
  );

  testWidgets(
    'MusicHome banner caches ClipRSuperellipse inside RepaintBoundary and tucking rows/cards avoid child repaints',
    (tester) async {
      const size = Size(400, 890);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      final tracks = playerTracks();

      await tester.pumpWidget(
        _appShell(
          size: size,
          child: CompactShell(
            tracks: tracks,
            current: tracks.first,
            playing: false,
            play: (_) => () {},
            favorite: (_) => () {},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      final scrollerFinder = find.byWidgetPredicate(
        (w) => w is CustomScrollView && w.scrollDirection == Axis.vertical,
      );
      final controller = tester.widget<CustomScrollView>(scrollerFinder).controller!;

      // Banner's ClipRSuperellipse sits inside its RepaintBoundary, producing zero ClipRSuperellipseLayer.
      final bannerBackdrop = find.byType(CoverBackdrop).first;
      final bannerClip = find
          .ancestor(of: bannerBackdrop, matching: find.byType(ClipRSuperellipse))
          .first;
      final bannerBoundary = find
          .ancestor(of: bannerClip, matching: find.byType(RepaintBoundary))
          .first;
      expect(
        find.descendant(of: bannerBoundary, matching: find.byType(ClipRSuperellipse)),
        findsOneWidget,
      );
      List<Layer> bannerLayers() {
        final root = tester.renderObject<RenderRepaintBoundary>(bannerBoundary).debugLayer;
        final result = <Layer>[];
        void visit(Layer? layer) {
          if (layer == null) return;
          result.add(layer);
          if (layer is ContainerLayer) {
            var child = layer.firstChild;
            while (child != null) {
              visit(child);
              child = child.nextSibling;
            }
          }
        }

        visit(root);
        return result;
      }

      expect(bannerLayers().whereType<ClipRSuperellipseLayer>(), isEmpty);

      final bannerClipRo = tester.renderObject(bannerClip);
      final bannerBackdropRo = tester.renderObject(bannerBackdrop);
      var bannerClipPaints = 0;
      var bannerBackdropPaints = 0;
      var rowDescendantPaints = 0;
      var recording = false;

      final prevPaint = debugOnProfilePaint;
      debugOnProfilePaint = (ro) {
        if (!recording) return;
        if (ro.isRepaintBoundary && !ro.debugNeedsPaint) return;
        if (identical(ro, bannerClipRo)) bannerClipPaints++;
        if (identical(ro, bannerBackdropRo)) bannerBackdropPaints++;
        if (ro is! RenderEdgeTuck) {
          final creator = ro.debugCreator;
          if (creator is DebugCreator) {
            var insideRow = creator.element.widget is TrackMediaRow;
            if (!insideRow) {
              creator.element.visitAncestorElements((e) {
                if (e.widget is TrackMediaRow) {
                  insideRow = true;
                  return false;
                }
                return true;
              });
            }
            if (insideRow) rowDescendantPaints++;
          }
        }
      };
      addTearDown(() => debugOnProfilePaint = prevPaint);

      // Scroll through the banner fade range: clipped artwork never repaints and adds 0 ClipRSuperellipseLayer.
      recording = true;
      for (final offset in [20.0, 40.0, 60.0, 80.0]) {
        controller.jumpTo(offset);
        await tester.pump();
      }
      recording = false;
      expect(bannerClipPaints, 0);
      expect(bannerBackdropPaints, 0);
      expect(bannerLayers().whereType<ClipRSuperellipseLayer>(), isEmpty);

      // Scroll an on-repeat TrackMediaRow into the top edge band, then step within the edge band:
      // zero descendants inside TrackMediaRow should paint on the steady edge step.
      controller.jumpTo(320);
      await tester.pump();
      await tester.pump();

      rowDescendantPaints = 0;
      recording = true;
      controller.jumpTo(336);
      await tester.pump();
      recording = false;
      expect(
        rowDescendantPaints,
        0,
        reason: 'Steady edge-crossing TrackMediaRow should reuse _childLayer with 0 child paints',
      );
    },
  );

  testWidgets(
    'MediaShelf and MediaChipRail emit zero empty separator RepaintBoundaries and preserve LTR/RTL spacing',
    (tester) async {
      const size = Size(400, 800);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      final tracks = playerTracks();
      final items = [
        for (final t in tracks.take(6))
          MediaCardItem(
            title: t.title,
            subtitle: t.artist,
            artworkAsset: t.artworkAsset,
            pressIdentity: t.id,
            onTap: () {},
          ),
      ];

      for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _appShell(
            size: size,
            textDirection: direction,
            child: Feed(
              scroll: scroll,
              header: 80,
              slivers: [
                SliverToBoxAdapter(
                  child: MediaCollection.shelf(
                    listKey: const ValueKey('cover-shelf'),
                    items: items,
                  ),
                ),
                SliverToBoxAdapter(
                  child: MediaCollection.shelf(
                    listKey: const ValueKey('artist-shelf'),
                    artistCards: true,
                    items: items,
                  ),
                ),
                SliverToBoxAdapter(
                  child: MediaCollection.chips(listKey: const ValueKey('chip-rail'), items: items),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final (listKey, childFinder, expectedGap) in [
          (
            const ValueKey('cover-shelf'),
            find.descendant(
              of: find.byKey(const ValueKey('cover-shelf')),
              matching: find.byType(MediaCard),
            ),
            AppSpace.shelfCoverGap,
          ),
          (
            const ValueKey('artist-shelf'),
            find.descendant(
              of: find.byKey(const ValueKey('artist-shelf')),
              matching: find.byType(MediaCard),
            ),
            AppSpace.shelfArtistGap,
          ),
          (
            const ValueKey('chip-rail'),
            find.descendant(
              of: find.byKey(const ValueKey('chip-rail')),
              matching: find.byType(EdgeActions),
            ),
            AppSpace.chipGap,
          ),
        ]) {
          final viewportFinder = find.descendant(
            of: find.byKey(listKey),
            matching: find.byType(Viewport),
          );
          final viewport = tester.renderObject<RenderViewport>(viewportFinder);
          final itemBoundaries = _directItemBoundaries(viewport);
          final mountedItems = find
              .descendant(
                of: find.byKey(listKey),
                matching: listKey == const ValueKey('chip-rail')
                    ? find.byType(EdgeActions, skipOffstage: false)
                    : find.byType(MediaCard, skipOffstage: false),
                skipOffstage: false,
              )
              .evaluate()
              .length;
          // ListView.builder wraps each mounted item once; zero empty separator boundaries exist.
          expect(
            itemBoundaries.length,
            mountedItems,
            reason: '$listKey ($direction) should have 1 boundary per item and 0 separator layers',
          );

          final firstRect = tester.getRect(childFinder.at(0));
          final secondRect = tester.getRect(childFinder.at(1));
          final actualGap = direction == TextDirection.ltr
              ? secondRect.left - firstRect.right
              : firstRect.left - secondRect.right;
          expect(actualGap, moreOrLessEquals(expectedGap, epsilon: 0.5));
        }

        // Exact final scroll extent (zero trailing gap) once the last item materializes.
        final coverList = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('cover-shelf')),
            matching: find.byType(Scrollable),
          ),
        );
        final gutter = compactGutter(size.width);
        final expectedMax = 2 * gutter + 6 * 132.0 + 5 * AppSpace.shelfCoverGap - size.width;
        coverList.position.jumpTo(expectedMax);
        await tester.pump();
        expect(coverList.position.maxScrollExtent, moreOrLessEquals(expectedMax, epsilon: 0.5));
      }
    },
  );

  testWidgets(
    'MediaColumns (1-column and multi-column) and MediaPodium isolate static interiors with zero duplicate boundaries',
    (tester) async {
      const size = Size(400, 800);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      final tracks = playerTracks();
      final actions = TrackActions(
        current: tracks.first,
        playing: false,
        play: (_) => () {},
        favorite: (_) => () {},
      );
      final podiumItems = [
        for (var i = 0; i < 3; i++)
          MediaCardItem(
            title: tracks[i].title,
            subtitle: tracks[i].artist,
            artworkAsset: tracks[i].artworkAsset,
            badge: '#${i + 1}',
            pressIdentity: ('podium', i),
            onTap: () {},
          ),
      ];

      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        _appShell(
          size: size,
          child: Feed(
            scroll: scroll,
            header: 80,
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 120)),
              SliverToBoxAdapter(
                child: MediaCollection.columns(
                  key: const ValueKey('single-col'),
                  tracks: tracks.take(2).toList(),
                  actions: actions,
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
              SliverToBoxAdapter(
                child: MediaCollection.columns(
                  key: const ValueKey('multi-col'),
                  listKey: const ValueKey('multi-col-list'),
                  tracks: tracks.take(6).toList(),
                  actions: actions,
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
              SliverToBoxAdapter(
                child: MediaCollection.podium(key: const ValueKey('podium'), items: podiumItems),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 1200)),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify zero duplicate boundaries in MediaColumns (single and multi-column).
      final singleColRo = tester.renderObject(find.byKey(const ValueKey('single-col')));
      for (final el
          in find
              .descendant(
                of: find.byKey(const ValueKey('single-col')),
                matching: find.byType(TrackMediaRow),
              )
              .evaluate()) {
        expect(_countRepaintBoundariesBetween(el.renderObject!, singleColRo), 1);
      }

      final multiColViewport = tester.renderObject<RenderViewport>(
        find.descendant(
          of: find.byKey(const ValueKey('multi-col-list')),
          matching: find.byType(Viewport),
        ),
      );
      for (final el
          in find
              .descendant(
                of: find.byKey(const ValueKey('multi-col')),
                matching: find.byType(TrackMediaRow),
              )
              .evaluate()) {
        expect(
          _countRepaintBoundariesBetween(el.renderObject!, multiColViewport),
          1,
          reason: 'Multi-column MediaColumns must not stack a ListView boundary over row boundary',
        );
      }

      // Verify interior scroll produces 0 repaints of TrackMediaRows in both MediaColumns.
      var rowPaints = 0;
      var podiumTextPaints = 0;
      var recording = false;
      final podiumRo = tester.renderObject(find.byKey(const ValueKey('podium')));

      final prevPaint = debugOnProfilePaint;
      debugOnProfilePaint = (ro) {
        if (!recording) return;
        if (ro.isRepaintBoundary && !ro.debugNeedsPaint) return;
        final creator = ro.debugCreator;
        if (creator is DebugCreator) {
          var inRow = creator.element.widget is TrackMediaRow;
          if (!inRow) {
            creator.element.visitAncestorElements((e) {
              if (e.widget is TrackMediaRow) {
                inRow = true;
                return false;
              }
              return true;
            });
          }
          if (inRow) rowPaints++;
        }
        if (ro is RenderParagraph) {
          RenderObject? p = ro.parent;
          while (p != null) {
            if (identical(p, podiumRo)) {
              podiumTextPaints++;
              break;
            }
            p = p.parent;
          }
        }
      };
      addTearDown(() => debugOnProfilePaint = prevPaint);

      // Both MediaColumns sit in interior at offset 20 -> 30.
      scroll.jumpTo(20);
      await tester.pump();
      await tester.pump();

      rowPaints = 0;
      recording = true;
      scroll.jumpTo(30);
      await tester.pump();
      recording = false;
      expect(
        rowPaints,
        0,
        reason: 'Interior MediaColumns rows must not repaint on vertical scroll',
      );

      // When row 0 of multi-column MediaColumns tucks at the top edge, its interior sibling rows
      // (rows 1 and 2 in the same column) must not repaint.
      final multiRow0 = find
          .descendant(
            of: find.byKey(const ValueKey('multi-col')),
            matching: find.byType(TrackMediaRow),
          )
          .at(0);
      final multiRow1 = find
          .descendant(
            of: find.byKey(const ValueKey('multi-col')),
            matching: find.byType(TrackMediaRow),
          )
          .at(1);
      final multiRow2 = find
          .descendant(
            of: find.byKey(const ValueKey('multi-col')),
            matching: find.byType(TrackMediaRow),
          )
          .at(2);
      final row0Top = tester.getRect(multiRow0).top + scroll.offset;
      // Place row 0 right at header (y = 80) while row 1 sits at y = 150 (topGap = 70 > 46 dp morph band).
      scroll.jumpTo(row0Top - 80);
      await tester.pump();
      await tester.pump();

      final row0Boundary = tester
          .element(multiRow0)
          .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
      final row1Boundary = tester
          .element(multiRow1)
          .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
      final row2Boundary = tester
          .element(multiRow2)
          .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
      expect(row0Boundary.debugNeedsPaint, isFalse);
      expect(row1Boundary.debugNeedsPaint, isFalse);
      expect(row2Boundary.debugNeedsPaint, isFalse);

      // Step row 0 8 dp under the header (y = 72, row 1 still at y = 142 -> topGap = 62 > 46 dp).
      scroll.jumpTo(row0Top - 72);
      expect(row0Boundary.debugNeedsPaint, isTrue, reason: 'Tucking row 0 should update its edge');
      expect(
        row1Boundary.debugNeedsPaint,
        isFalse,
        reason: 'Interior sibling row 1 should stay clean while row 0 tucks',
      );
      expect(
        row2Boundary.debugNeedsPaint,
        isFalse,
        reason: 'Interior sibling row 2 should stay clean while row 0 tucks',
      );
      await tester.pump();

      // Scroll MediaPodium completely into the interior, then scroll slightly within interior:
      // 0 podium text/card repaints.
      scroll.jumpTo(460);
      await tester.pump();
      await tester.pump();

      podiumTextPaints = 0;
      recording = true;
      scroll.jumpTo(476);
      await tester.pump();
      recording = false;
      expect(
        podiumTextPaints,
        0,
        reason: 'Interior MediaPodium cards must not repaint on vertical scroll',
      );
    },
  );

  testWidgets('BannerProgress fade still updates banner scrim cleanly across scroll', (
    tester,
  ) async {
    const size = Size(400, 890);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await loadPlayerFonts(tester);
    final tracks = playerTracks();
    final scroll = ScrollController();
    final progress = BannerProgress(const AlwaysStoppedAnimation(1.0), featured: true)
      ..resize(360 - 96);
    addTearDown(() {
      scroll.dispose();
      progress.dispose();
    });

    await tester.pumpWidget(
      _appShell(
        size: size,
        child: MusicHome(
          scroll: scroll,
          progress: progress,
          header: 96,
          bannerHeight: 360,
          tracks: tracks,
          current: tracks.first,
          playing: false,
          play: (_) => () {},
          favorite: (_) => () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(progress.artwork.value, 1.0);
    scroll.jumpTo(260);
    await tester.pump();
    expect(progress.artwork.value, 0.0);
    expect(tester.takeException(), isNull);
  });
}
