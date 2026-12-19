import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/connected_button_group.dart';
import 'package:vehicoule/ui/edge_tuck.dart';
import 'package:vehicoule/ui/text.dart';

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
  testWidgets('viewport reports vertical updates without EdgeTuck or a controller', (t) async {
    final offsets = <double>[];
    await t.pumpWidget(
      MaterialApp(
        home: FeedViewport(
          height: 600,
          onOffset: offsets.add,
          child: ListView(children: const [SizedBox(height: 2000)]),
        ),
      ),
    );
    await t.pumpAndSettle();
    offsets.clear();
    await t.drag(find.byType(ListView), const Offset(0, -180));
    await t.pumpAndSettle();
    expect(offsets.last, greaterThan(0));
    expect(offsets.last, t.state<ScrollableState>(find.byType(Scrollable)).position.pixels);
  });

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

  testWidgets(
    'sibling sliver height shift reveals and unclips a RepaintBoundary EdgeTuck without scrolling',
    (t) async {
      const size = Size(400, 800);
      const header = 100.0;
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));

      final topSliverHeight = ValueNotifier<double>(785.0);
      addTearDown(topSliverHeight.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final semantics = t.ensureSemantics();
      try {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FeedViewport(
                height: size.height,
                scroll: controller,
                header: header,
                child: CustomScrollView(
                  controller: controller,
                  slivers: [
                    SliverToBoxAdapter(
                      child: ValueListenableBuilder<double>(
                        valueListenable: topSliverHeight,
                        builder: (_, h, _) => SizedBox(height: h),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: RepaintBoundary(
                        child: EdgeActions(
                          kind: EdgeKind.row,
                          child: SizedBox(
                            height: 68,
                            child: TextButton(onPressed: () {}, child: const Text('Shifted Row')),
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
        );
        await t.pumpAndSettle();

        final rowFinder = find.text('Shifted Row');
        final rowSpoken = find.semantics.byLabel('Shifted Row');

        // At topSliverHeight = 785, visible height is 15 dp <= 16 dp cutoff -> hidden & blank.
        expect(controller.offset, 0.0);
        expect(rowSpoken, findsNothing);
        expect(rowFinder.hitTestable(), findsNothing);
        expect(Focus.of(t.element(rowFinder)).canRequestFocus, isFalse);

        // Shrink the sibling sliver above without scrolling at all -> ScrollMetricsNotification
        // must immediately invalidate the cached RepaintBoundary and reveal the row unclipped.
        topSliverHeight.value = 240.0;
        await t.pumpAndSettle();

        expect(controller.offset, 0.0);
        expect(rowSpoken, findsOneWidget);
        expect(rowFinder.hitTestable(), findsOneWidget);
        expect(Focus.of(t.element(rowFinder)).canRequestFocus, isTrue);
        expect(
          t.layers.whereType<OpacityLayer>().where(
            (l) => (l.alpha ?? 255) > 0 && (l.alpha ?? 255) < 255,
          ),
          isEmpty,
        );
        expect(t.layers.whereType<ClipRSuperellipseLayer>(), isEmpty);

        // Shift into the tucking band (765 -> 35 dp visible, inside 16..44 dp fade band),
        // then back into the interior.
        topSliverHeight.value = 765.0;
        await t.pumpAndSettle();
        expect(controller.offset, 0.0);
        expect(
          t.layers.whereType<OpacityLayer>().where(
            (l) => (l.alpha ?? 255) > 0 && (l.alpha ?? 255) < 255,
          ),
          isNotEmpty,
        );

        topSliverHeight.value = 240.0;
        await t.pumpAndSettle();
        expect(controller.offset, 0.0);
        expect(
          t.layers.whereType<OpacityLayer>().where(
            (l) => (l.alpha ?? 255) > 0 && (l.alpha ?? 255) < 255,
          ),
          isEmpty,
        );
        expect(t.layers.whereType<ClipRSuperellipseLayer>(), isEmpty);
        expect(rowSpoken, findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('measureText cache returns consistent sizes and avoids redundant layout passes', (
    t,
  ) async {
    clearMeasureTextCache();
    addTearDown(clearMeasureTextCache);

    late BuildContext captured;
    Future<void> mount({double scale = 1.0, bool bold = false}) => t.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(400, 800),
            textScaler: TextScaler.linear(scale),
            boldText: bold,
          ),
          child: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    await mount();
    final style = Theme.of(captured).textTheme.titleMedium!;
    final first = measureText(captured, 'Ag', style);
    final second = measureText(captured, 'Ag', style);
    expect(second, first);
    expect(measureTextCacheMisses, 1);
    expect(measureTextCacheLength, 1);

    // Changing maxWidth creates a distinct cache entry.
    final constrained = measureText(captured, 'Ag', style, maxWidth: 120);
    expect(constrained.height, first.height);
    expect(measureTextCacheMisses, 2);
    expect(measureText(captured, 'Ag', style, maxWidth: 120), constrained);
    expect(measureTextCacheMisses, 2);

    // Changing textScaler invalidates/separates the key and returns scaled height.
    await mount(scale: 1.5);
    final scaled = measureText(captured, 'Ag', style);
    expect(scaled.height, greaterThan(first.height));
    expect(measureTextCacheMisses, 3);

    // Changing boldText separates the cache key.
    await mount(scale: 1.5, bold: true);
    measureText(captured, 'Ag', style);
    expect(measureTextCacheMisses, 4);

    // Bounded LRU stays capped at 128 entries.
    for (var i = 0; i < 140; i++) {
      measureText(captured, 'Entry $i', style);
    }
    expect(measureTextCacheLength, 128);
  });

  testWidgets(
    'ConnectedButtonGroup supports action mode, toggle mode, >=48 dp targets, and narrow/200% stacked fallback',
    (t) async {
      await t.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));

      // 1. Action mode (selectedIndex == null) inside FeedViewport.
      var releasesTapped = 0;
      var chartsTapped = 0;
      await t.pumpWidget(
        MaterialApp(
          theme: playerTheme(Brightness.light),
          home: Scaffold(
            body: FeedViewport(
              height: 800,
              header: 80,
              child: CustomScrollView(
                slivers: [
                  const SliverToBoxAdapter(child: SizedBox(height: 120)),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: ConnectedButtonGroup(
                        segments: [
                          ConnectedButtonSegment(
                            key: const ValueKey('seg-releases'),
                            label: 'Nouveautés',
                            icon: Icons.new_releases_rounded,
                            onPressed: () => releasesTapped++,
                          ),
                          ConnectedButtonSegment(
                            key: const ValueKey('seg-charts'),
                            label: 'Classements',
                            icon: Icons.trending_up_rounded,
                            onPressed: () => chartsTapped++,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();

      final seg0 = find.byKey(const ValueKey('seg-releases'));
      final seg1 = find.byKey(const ValueKey('seg-charts'));
      final rect0 = t.getRect(seg0);
      final rect1 = t.getRect(seg1);
      expect(rect0.height, greaterThanOrEqualTo(52));
      expect(rect0.width, greaterThanOrEqualTo(48));
      expect(rect1.height, greaterThanOrEqualTo(52));
      expect(rect1.width, greaterThanOrEqualTo(48));
      // Side by side horizontally with AppSpace.segmentGap (3 dp) between them.
      expect(rect0.center.dy, closeTo(rect1.center.dy, 0.5));
      expect(rect1.left - rect0.right, closeTo(AppSpace.segmentGap, 0.5));
      expect(find.ancestor(of: seg0, matching: find.byType(EdgeActions)), findsOneWidget);

      final theme = playerTheme(Brightness.light);
      final btn0 = t.widget<FilledButton>(seg0);
      final btn1 = t.widget<FilledButton>(seg1);
      expect(btn0.style?.backgroundColor?.resolve(const {}), theme.colorScheme.surface);
      expect(btn1.style?.backgroundColor?.resolve(const {}), theme.colorScheme.surface);
      expect(btn0.style?.foregroundColor?.resolve(const {}), theme.colorScheme.onSurface);

      await t.tap(seg0);
      await t.tap(seg1);
      await t.pumpAndSettle();
      expect(releasesTapped, 1);
      expect(chartsTapped, 1);

      // 2. Toggle mode (selectedIndex != null): selected uses primary/onPrimary + AppRadius.pill.
      var selected = 0;
      await t.pumpWidget(
        MaterialApp(
          theme: playerTheme(Brightness.dark),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Center(
                child: SizedBox(
                  width: 372,
                  child: ConnectedButtonGroup(
                    selectedIndex: selected,
                    segments: [
                      ConnectedButtonSegment(
                        key: const ValueKey('toggle-tracks'),
                        label: 'Top titres',
                        onPressed: () => setState(() => selected = 0),
                      ),
                      ConnectedButtonSegment(
                        key: const ValueKey('toggle-albums'),
                        label: 'Top albums',
                        onPressed: () => setState(() => selected = 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();

      final darkColors = playerTheme(Brightness.dark).colorScheme;
      final t0 = find.byKey(const ValueKey('toggle-tracks'));
      final t1 = find.byKey(const ValueKey('toggle-albums'));
      var w0 = t.widget<FilledButton>(t0);
      var w1 = t.widget<FilledButton>(t1);
      expect(w0.style?.backgroundColor?.resolve(const {}), darkColors.primary);
      expect(w0.style?.foregroundColor?.resolve(const {}), darkColors.onPrimary);
      expect(
        (w0.style?.shape?.resolve(const {}) as RoundedSuperellipseBorder).borderRadius,
        BorderRadius.circular(AppRadius.pill),
      );
      expect(w1.style?.backgroundColor?.resolve(const {}), darkColors.surface);
      expect(w1.style?.foregroundColor?.resolve(const {}), darkColors.onSurface);
      expect(
        (w1.style?.shape?.resolve(const {}) as RoundedSuperellipseBorder).borderRadius,
        const BorderRadiusDirectional.horizontal(
          start: Radius.circular(AppRadius.groupInner),
          end: Radius.circular(AppRadius.pill),
        ),
      );

      await t.tap(t1);
      await t.pumpAndSettle();
      expect(selected, 1);
      w1 = t.widget<FilledButton>(t1);
      expect(w1.style?.backgroundColor?.resolve(const {}), darkColors.primary);

      // 3. Narrow width (< 320 dp) stacks vertically with zero overflow.
      await t.pumpWidget(
        MaterialApp(
          theme: playerTheme(Brightness.light),
          home: Scaffold(
            body: SizedBox(
              width: 280,
              child: ConnectedButtonGroup(
                selectedIndex: 0,
                segments: [
                  ConnectedButtonSegment(
                    key: const ValueKey('narrow-a'),
                    label: 'Top titres',
                    onPressed: () {},
                  ),
                  ConnectedButtonSegment(
                    key: const ValueKey('narrow-b'),
                    label: 'Top albums',
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final narrowA = t.getRect(find.byKey(const ValueKey('narrow-a')));
      final narrowB = t.getRect(find.byKey(const ValueKey('narrow-b')));
      expect(narrowB.top, greaterThanOrEqualTo(narrowA.bottom));
      expect(narrowA.height, greaterThanOrEqualTo(52));
      expect(narrowB.height, greaterThanOrEqualTo(52));

      // 4. 200% text scale (> 1.5x) stacks vertically with zero overflow.
      await t.pumpWidget(
        MaterialApp(
          theme: playerTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(size: Size(400, 800), textScaler: TextScaler.linear(2.0)),
            child: Scaffold(
              body: SizedBox(
                width: 372,
                child: ConnectedButtonGroup(
                  segments: [
                    ConnectedButtonSegment(
                      key: const ValueKey('scale-a'),
                      label: 'Nouveautés',
                      icon: Icons.new_releases_rounded,
                      onPressed: () {},
                    ),
                    ConnectedButtonSegment(
                      key: const ValueKey('scale-b'),
                      label: 'Classements',
                      icon: Icons.trending_up_rounded,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final scaleA = t.getRect(find.byKey(const ValueKey('scale-a')));
      final scaleB = t.getRect(find.byKey(const ValueKey('scale-b')));
      expect(scaleB.top, greaterThanOrEqualTo(scaleA.bottom));
      expect(scaleA.height, greaterThanOrEqualTo(52));
      expect(scaleB.height, greaterThanOrEqualTo(52));
    },
  );

  testWidgets(
    'EdgeTuck clips asymmetric per-corner BorderRadius on EdgeKind.card and EdgeKind.row',
    (t) async {
      const size = Size(400, 800);
      const header = 100.0;
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));

      final controller = ScrollController();
      addTearDown(controller.dispose);

      const cardBorderRadius = BorderRadius.only(
        topLeft: Radius.circular(24),
        topRight: Radius.circular(12),
        bottomLeft: Radius.circular(18),
        bottomRight: Radius.circular(6),
      );
      const leftColumnRowRadius = BorderRadius.horizontal(
        left: Radius.circular(24),
        right: Radius.circular(10),
      );

      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FeedViewport(
              height: size.height,
              scroll: controller,
              header: header,
              child: CustomScrollView(
                controller: controller,
                slivers: [
                  const SliverToBoxAdapter(child: SizedBox(height: 300)),
                  SliverToBoxAdapter(
                    child: EdgeTuck(
                      kind: EdgeKind.card,
                      borderRadius: cardBorderRadius,
                      child: const RepaintBoundary(
                        child: SizedBox(height: 120, child: ColoredBox(color: Colors.red)),
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 400)),
                  SliverToBoxAdapter(
                    child: EdgeTuck(
                      kind: EdgeKind.row,
                      first: false,
                      last: false,
                      borderRadius: leftColumnRowRadius,
                      child: const RepaintBoundary(
                        child: SizedBox(height: 68, child: ColoredBox(color: Colors.blue)),
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 1600)),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();

      // 1. Card crossing top edge (card at y = 300..420; at offset 230, y = 70..190, header = 100 -> windowTop = 30).
      controller.jumpTo(230.0);
      await t.pump();
      final cardTopClips = t.layers.whereType<ClipRSuperellipseLayer>().toList();
      expect(cardTopClips, hasLength(1));
      final cardTopShape = cardTopClips.single.clipRSuperellipse!;
      expect(cardTopShape.tlRadiusX, 24.0);
      expect(cardTopShape.trRadiusX, 12.0);
      expect(cardTopShape.blRadiusX, 0.0);
      expect(cardTopShape.brRadiusX, 0.0);

      // 2. Card crossing bottom edge: scroll back to offset 0, then verify bottom tuck using a dedicated card.
      controller.jumpTo(0.0);
      await t.pump();
      // Row is at y = 820..888 (off bottom) at offset 0 -> move row into bottom edge at offset 60:
      // card is at y = 240..360 (interior), row is at y = 760..828 (bottom clipped by vh = 800).
      controller.jumpTo(60.0);
      await t.pump();
      final rowBottomClips = t.layers.whereType<ClipRSuperellipseLayer>().toList();
      expect(rowBottomClips, hasLength(1));
      final rowBottomShape = rowBottomClips.single.clipRSuperellipse!;
      expect(rowBottomShape.blRadiusX, 24.0);
      expect(rowBottomShape.brRadiusX, 10.0);

      // 3. Row interior (offset = 400 -> card hidden above, row at y = 420..488 -> zero clips).
      controller.jumpTo(400.0);
      await t.pump();
      expect(t.layers.whereType<ClipRSuperellipseLayer>(), isEmpty);

      // 4. Row approaching top edge inside morph band (row at y = 820 - offset; at offset 700, y = 120, gap = 20 < 46).
      controller.jumpTo(700.0);
      await t.pump();
      final rowMorphClips = t.layers.whereType<ClipRSuperellipseLayer>().toList();
      expect(rowMorphClips, hasLength(1));
      final rowMorphShape = rowMorphClips.single.clipRSuperellipse!;
      expect(rowMorphShape.tlRadiusX, greaterThan(10.0));
      expect(rowMorphShape.tlRadiusX, lessThan(24.0));
      expect(rowMorphShape.trRadiusX, 10.0);

      // 5. Row cut at top edge (at offset 740, y = 80, windowTop = 20 -> outer top corners 24 / 10).
      controller.jumpTo(740.0);
      await t.pump();
      final rowCutClips = t.layers.whereType<ClipRSuperellipseLayer>().toList();
      expect(rowCutClips, hasLength(1));
      final rowCutShape = rowCutClips.single.clipRSuperellipse!;
      expect(rowCutShape.tlRadiusX, 24.0);
      expect(rowCutShape.trRadiusX, 10.0);

      // 6. Card crossing bottom edge verifies bottomLeft=18 and bottomRight=6.
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FeedViewport(
              height: size.height,
              header: header,
              child: CustomScrollView(
                slivers: [
                  const SliverToBoxAdapter(child: SizedBox(height: 740)),
                  SliverToBoxAdapter(
                    child: EdgeTuck(
                      kind: EdgeKind.card,
                      borderRadius: cardBorderRadius,
                      child: const RepaintBoundary(
                        child: SizedBox(height: 120, child: ColoredBox(color: Colors.red)),
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 400)),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pump();
      final cardBottomClips = t.layers.whereType<ClipRSuperellipseLayer>().toList();
      expect(cardBottomClips, hasLength(1));
      final cardBottomShape = cardBottomClips.single.clipRSuperellipse!;
      expect(cardBottomShape.tlRadiusX, 0.0);
      expect(cardBottomShape.trRadiusX, 0.0);
      expect(cardBottomShape.blRadiusX, 18.0);
      expect(cardBottomShape.brRadiusX, 6.0);
    },
  );
}
