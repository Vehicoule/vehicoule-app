import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/home/edge_fade.dart';

RenderEdgeTuck _edgeRenderObject(WidgetTester t, Finder descendant) {
  RenderObject? ro = t.renderObject(descendant);
  while (ro != null && ro is! RenderEdgeTuck) {
    ro = ro.parent;
  }
  expect(ro, isA<RenderEdgeTuck>(), reason: 'Expected a RenderEdgeTuck ancestor');
  return ro! as RenderEdgeTuck;
}

RenderObject _enclosingBoundary(RenderObject start) {
  RenderObject? ro = start;
  while (ro != null && !ro.isRepaintBoundary) {
    ro = ro.parent;
  }
  expect(ro, isNotNull, reason: 'Expected an enclosing RepaintBoundary');
  return ro!;
}

void main() {
  for (final enableSemantics in [true, false]) {
    testWidgets(
      'interior row, card, and label skip paint and semantics ticks on fractional viewport height '
      '(semantics=$enableSemantics)',
      semanticsEnabled: enableSemantics,
      (t) async {
        expect(t.binding.semanticsEnabled, enableSemantics);
        const fractionalSize = Size(400, 2671 / 3);
        const header = 44.3;
        await t.binding.setSurfaceSize(fractionalSize);
        addTearDown(() => t.binding.setSurfaceSize(null));

        final controller = ScrollController();
        addTearDown(controller.dispose);

        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: fractionalSize,
                padding: EdgeInsets.only(top: header, bottom: 24),
                devicePixelRatio: 3,
              ),
              child: Scaffold(
                body: FeedViewport(
                  height: fractionalSize.height,
                  child: CustomScrollView(
                    controller: controller,
                    slivers: [
                      const SliverToBoxAdapter(child: SizedBox(height: 360)),
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: EdgeTuck(
                            header: header,
                            kind: EdgeKind.label,
                            child: const SizedBox(height: 32, child: Text('Interior Heading')),
                          ),
                        ),
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 16)),
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: EdgeActions(
                            header: header,
                            kind: EdgeKind.row,
                            child: SizedBox(
                              height: 68,
                              child: TextButton(
                                onPressed: () {},
                                child: const Text('Interior Row'),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 16)),
                      SliverToBoxAdapter(
                        child: RepaintBoundary(
                          child: EdgeActions(
                            header: header,
                            kind: EdgeKind.card,
                            child: SizedBox(
                              height: 140,
                              child: TextButton(
                                onPressed: () {},
                                child: const Text('Interior Card'),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 1600)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();

        final targets = [
          ('label', find.text('Interior Heading')),
          ('row', find.text('Interior Row')),
          ('card', find.text('Interior Card')),
        ];

        for (var step = 0; step < 12; step++) {
          final base = 120.0 + step * 0.13;
          controller.jumpTo(base);
          await t.pumpAndSettle();

          final tracked = <(String, RenderEdgeTuck, RenderObject)>[];
          for (final (name, finder) in targets) {
            final rect = t.getRect(finder);
            expect(
              rect.top,
              greaterThan(header + 60),
              reason: '$name must be well below header at offset $base',
            );
            expect(
              rect.bottom,
              lessThan(fractionalSize.height - 60),
              reason: '$name must be well above bottom edge at offset $base',
            );
            final edge = _edgeRenderObject(t, finder);
            final boundary = _enclosingBoundary(edge);
            expect(edge.debugNeedsPaint, isFalse);
            expect(boundary.debugNeedsPaint, isFalse);
            if (enableSemantics) {
              expect(edge.debugNeedsSemanticsUpdate, isFalse);
              expect(boundary.debugNeedsSemanticsUpdate, isFalse);
            }
            tracked.add((name, edge, boundary));
          }

          controller.jumpTo(base + 1.0);
          for (final (name, edge, boundary) in tracked) {
            expect(
              edge.debugNeedsPaint,
              isFalse,
              reason: 'Interior $name EdgeTuck dirtied paint at offset ${base + 1.0}',
            );
            expect(
              boundary.debugNeedsPaint,
              isFalse,
              reason: 'Interior $name RepaintBoundary dirtied paint at offset ${base + 1.0}',
            );
            if (enableSemantics) {
              expect(
                edge.debugNeedsSemanticsUpdate,
                isFalse,
                reason: 'Interior $name EdgeTuck dirtied semantics at offset ${base + 1.0}',
              );
              expect(
                boundary.debugNeedsSemanticsUpdate,
                isFalse,
                reason: 'Interior $name RepaintBoundary dirtied semantics at offset ${base + 1.0}',
              );
            }
          }
        }
      },
    );
  }

  testWidgets(
    'tucking row inside the 44 dp fade band paints without spurious semantics updates until cutoff',
    (t) async {
      const size = Size(400, 800);
      const header = 100.0;
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));

      final controller = ScrollController();
      addTearDown(controller.dispose);
      final semantics = t.ensureSemantics();
      try {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FeedViewport(
                height: size.height,
                child: CustomScrollView(
                  controller: controller,
                  slivers: [
                    const SliverToBoxAdapter(child: SizedBox(height: 300)),
                    SliverToBoxAdapter(
                      child: RepaintBoundary(
                        child: EdgeActions(
                          header: header,
                          kind: EdgeKind.row,
                          child: SizedBox(
                            height: 68,
                            child: TextButton(onPressed: () {}, child: const Text('Tucking Row')),
                          ),
                        ),
                      ),
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 1500)),
                  ],
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();

        final labelFinder = find.text('Tucking Row');
        final edge = _edgeRenderObject(t, labelFinder);
        final boundary = _enclosingBoundary(edge);
        final cutoff = edgeCutoff(EdgeKind.row, 68);
        final fadeEnd = edgeFadeEnd(EdgeKind.row, 68);
        expect(cutoff, 16.0);
        expect(fadeEnd, 44.0);

        // Position row at visibleH = 34 dp (inside the 44 dp fade band, well above cutoff + 2 = 18).
        // Row spans [300 - offset, 368 - offset], so visibleH = (368 - offset) - 100 = 268 - offset.
        controller.jumpTo(234.0);
        await t.pumpAndSettle();
        expect(find.semantics.byLabel('Tucking Row'), findsOneWidget);
        expect(Focus.of(t.element(labelFinder)).canRequestFocus, isTrue);

        // Scroll 2 dp deeper (visibleH = 32 dp, still well above cutoff + 2 = 18).
        controller.jumpTo(236.0);
        expect(
          edge.debugNeedsPaint,
          isTrue,
          reason: 'Tucking row inside fade band must repaint for visual morph/fade',
        );
        expect(boundary.debugNeedsPaint, isTrue);
        expect(
          edge.debugNeedsSemanticsUpdate,
          isFalse,
          reason: 'Tucking row well above cutoff + 2 must not markNeedsSemanticsUpdate',
        );
        expect(boundary.debugNeedsSemanticsUpdate, isFalse);

        await t.pump();
        expect(
          t.layers.whereType<OpacityLayer>().where(
            (l) => (l.alpha ?? 255) > 0 && (l.alpha ?? 255) < 255,
          ),
          isNotEmpty,
          reason: 'Expected active fade OpacityLayer inside the 44 dp fade band',
        );
        expect(t.layers.whereType<ClipPathLayer>(), isEmpty);

        // Scroll into the cutoff crossing band (visibleH = 17 dp, within cutoff +/- 2).
        controller.jumpTo(251.0);
        expect(edge.debugNeedsPaint, isTrue);
        expect(
          edge.debugNeedsSemanticsUpdate,
          isTrue,
          reason: 'Entering the cutoff band must trigger semantics re-evaluation',
        );

        await t.pump();
        // Scroll past cutoff (visibleH = 12 dp <= 16 dp).
        controller.jumpTo(256.0);
        await t.pump();
        expect(find.semantics.byLabel('Tucking Row'), findsNothing);
        expect(Focus.of(t.element(labelFinder)).canRequestFocus, isFalse);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('crossing cutoff and fast jumpTo flip focusability and semantics inclusion', (
    t,
  ) async {
    const size = Size(400, 800);
    const header = 100.0;
    await t.binding.setSurfaceSize(size);
    addTearDown(() => t.binding.setSurfaceSize(null));

    final controller = ScrollController();
    addTearDown(controller.dispose);
    final semantics = t.ensureSemantics();
    try {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FeedViewport(
              height: size.height,
              child: CustomScrollView(
                controller: controller,
                scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                slivers: [
                  const SliverToBoxAdapter(child: SizedBox(height: 160)),
                  SliverToBoxAdapter(
                    child: RepaintBoundary(
                      child: EdgeTuck(
                        header: header,
                        kind: EdgeKind.label,
                        child: const SizedBox(height: 32, child: Text('Jump Heading')),
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: RepaintBoundary(
                      child: EdgeActions(
                        header: header,
                        kind: EdgeKind.row,
                        child: SizedBox(
                          height: 68,
                          child: TextButton(onPressed: () {}, child: const Text('Action Row')),
                        ),
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 2200)),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();

      final rowFinder = find.text('Action Row');
      final headingSpoken = find.semantics.byLabel('Jump Heading');
      final rowSpoken = find.semantics.byLabel('Action Row');
      final rowFocus = Focus.of(t.element(rowFinder));

      // Initially visible: both semantics and focus are enabled.
      expect(headingSpoken, findsOneWidget);
      expect(rowSpoken, findsOneWidget);
      expect(rowFocus.canRequestFocus, isTrue);
      rowFocus.requestFocus();
      await t.pump();
      expect(rowFocus.hasPrimaryFocus, isTrue);

      // Scroll row just past cutoff: row spans [192 - offset, 260 - offset].
      // At offset = 150, visibleH = 260 - 150 - 100 = 10 dp <= 16 dp cutoff (heading is also hidden).
      controller.jumpTo(150.0);
      await t.pump();
      expect(headingSpoken, findsNothing);
      expect(rowSpoken, findsNothing);
      expect(rowFinder.hitTestable(), findsNothing);
      expect(rowFocus.hasFocus, isFalse);
      expect(rowFocus.canRequestFocus, isFalse);

      // Scroll back in above cutoff.
      controller.jumpTo(0.0);
      await t.pumpAndSettle();
      expect(headingSpoken, findsOneWidget);
      expect(rowSpoken, findsOneWidget);
      expect(rowFocus.canRequestFocus, isTrue);
      rowFocus.requestFocus();
      await t.pump();
      expect(rowFocus.hasPrimaryFocus, isTrue);

      // Fast jumpTo far past the item so its paint is skipped completely.
      controller.jumpTo(controller.position.maxScrollExtent);
      await t.pump();
      expect(headingSpoken, findsNothing);
      expect(rowSpoken, findsNothing);
      expect(rowFinder.hitTestable(), findsNothing);
      expect(rowFocus.hasFocus, isFalse);
      expect(rowFocus.canRequestFocus, isFalse);

      // Fast jump back restores both semantics and focusability.
      controller.jumpTo(0.0);
      await t.pumpAndSettle();
      expect(headingSpoken, findsOneWidget);
      expect(rowSpoken, findsOneWidget);
      expect(rowFocus.canRequestFocus, isTrue);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('genuine viewport height resize invalidates and re-evaluates paint and semantics', (
    t,
  ) async {
    const header = 100.0;
    await t.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));

    final viewportHeight = ValueNotifier<double>(800.0);
    addTearDown(viewportHeight.dispose);
    final innerHeight = ValueNotifier<double>(800.0);
    addTearDown(innerHeight.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final semantics = t.ensureSemantics();
    try {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: ValueListenableBuilder<double>(
                valueListenable: viewportHeight,
                builder: (_, feedH, _) => FeedViewport(
                  height: feedH,
                  child: ValueListenableBuilder<double>(
                    valueListenable: innerHeight,
                    builder: (_, boxH, _) => SizedBox(
                      width: 400,
                      height: boxH,
                      child: CustomScrollView(
                        controller: controller,
                        slivers: [
                          const SliverToBoxAdapter(child: SizedBox(height: 600)),
                          SliverToBoxAdapter(
                            child: RepaintBoundary(
                              child: EdgeActions(
                                header: header,
                                kind: EdgeKind.row,
                                child: SizedBox(
                                  height: 68,
                                  child: TextButton(
                                    onPressed: () {},
                                    child: const Text('Bottom Row'),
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
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();

      final rowFinder = find.text('Bottom Row');
      final rowSpoken = find.semantics.byLabel('Bottom Row');
      final edge = _edgeRenderObject(t, rowFinder);

      // Initially well inside 800 dp viewport (y = 600..668).
      expect(rowSpoken, findsOneWidget);
      expect(Focus.of(t.element(rowFinder)).canRequestFocus, isTrue);

      // 1. FeedViewport height shrinks to 610 (only 10 dp visible <= 16 dp cutoff) without scrolling.
      viewportHeight.value = 610.0;
      innerHeight.value = 610.0;
      await t.pump();
      expect(rowSpoken, findsNothing);
      expect(rowFinder.hitTestable(), findsNothing);
      expect(Focus.of(t.element(rowFinder)).canRequestFocus, isFalse);

      // Restore to 800 dp -> row returns cleanly.
      viewportHeight.value = 800.0;
      innerHeight.value = 800.0;
      await t.pumpAndSettle();
      expect(rowSpoken, findsOneWidget);
      expect(Focus.of(t.element(rowFinder)).canRequestFocus, isTrue);

      // 2. Shrink inner viewport paintBounds.height directly without updating FeedViewport,
      // then verify _onScroll detects the genuine viewport height mismatch and invalidates.
      innerHeight.value = 610.0;
      await t.pump();
      controller.jumpTo(1.0);
      expect(
        edge.debugNeedsPaint,
        isTrue,
        reason: 'Genuine viewport height change must invalidate paint on scroll',
      );
      expect(
        edge.debugNeedsSemanticsUpdate,
        isTrue,
        reason: 'Genuine viewport height change must invalidate semantics on scroll',
      );
      await t.pump();
      expect(rowSpoken, findsNothing);
      expect(Focus.of(t.element(rowFinder)).canRequestFocus, isFalse);

      // Restore inner viewport to 800 dp, pump layout, then scroll back so _onScroll
      // observes the restored viewport height and re-evaluates cleanly.
      innerHeight.value = 800.0;
      await t.pump();
      controller.jumpTo(0.0);
      await t.pumpAndSettle();
      expect(rowSpoken, findsOneWidget);
      expect(Focus.of(t.element(rowFinder)).canRequestFocus, isTrue);

      controller.jumpTo(1.0);
      expect(edge.debugNeedsPaint, isFalse);
      expect(edge.debugNeedsSemanticsUpdate, isFalse);
    } finally {
      semantics.dispose();
    }
  });
}
