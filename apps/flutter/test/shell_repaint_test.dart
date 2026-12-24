import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/explore_hub.dart';
import 'package:vehicoule/home/music_home.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/shell/universe_selector.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

void main() {
  final tracks = List.generate(
    10,
    (i) => Track(id: 'id$i', title: 'Track $i', artist: 'Artist $i', liked: i == 2),
  );

  Future<void> mountShell(
    WidgetTester tester, {
    Widget? miniPlayer,
    bool dark = false,
    bool disableAnimations = false,
    bool settle = true,
  }) async {
    await tester.binding.setSurfaceSize(const Size(412, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(dark ? Brightness.dark : Brightness.light),
        locale: const Locale('en'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
          child: child!,
        ),
        home: CompactShell(
          tracks: tracks,
          current: tracks.last,
          playing: false,
          play: (_) => () {},
          favorite: (_) => () {},
          miniPlayer: miniPlayer ?? const SizedBox(height: 78, child: Text('Transport')),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  testWidgets(
    'UniverseSelector drag avoids Icon/Transform/Material rebuilds and isolates repaints',
    (tester) async {
      final miniPaints = _Counter();
      await mountShell(
        tester,
        miniPlayer: _PaintCounter(
          counter: miniPaints,
          child: const SizedBox(height: 78, child: Text('Transport')),
        ),
      );

      final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
      final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
      final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
      final indicator = find.byKey(const ValueKey('universe-indicator'));
      final capsules = find.byKey(const ValueKey('shell-capsule'));

      final musicFlowBoundary = _boundaryFor(
        tester,
        find.descendant(of: music, matching: find.byType(Flow)),
      );
      final videoFlowBoundary = _boundaryFor(
        tester,
        find.descendant(of: video, matching: find.byType(Flow)),
      );
      final booksFlowBoundary = _boundaryFor(
        tester,
        find.descendant(of: books, matching: find.byType(Flow)),
      );
      final indicatorPillBoundary = _boundaryFor(tester, indicator);
      final utilitiesCapsuleBoundary = _boundaryFor(tester, capsules.last);
      final homeBoundary = _boundaryFor(tester, find.byType(MusicHome));
      final navBoundary = _boundaryFor(tester, find.byType(NavigationBar));

      // Cross touch slop so horizontal drag is active before measuring mid-drag frames.
      final finger = await tester.startGesture(tester.getCenter(music));
      await tester.pump();
      await finger.moveBy(const Offset(20, 0));
      await tester.pump();

      final startCenterX = tester.getCenter(indicator).dx;
      final beforeMiniPaints = miniPaints.value;
      final beforeIndicatorPill = _picturesOf(indicatorPillBoundary);
      final beforeBooksSlot = _picturesOf(booksFlowBoundary);
      final beforeUtilities = _picturesOf(utilitiesCapsuleBoundary);
      final beforeHome = _picturesOf(homeBoundary);
      final beforeNav = _picturesOf(navBoundary);
      final beforeMusicSlot = _picturesOf(musicFlowBoundary);
      final beforeVideoSlot = _picturesOf(videoFlowBoundary);

      var forbiddenRebuilds = 0;
      final originalRebuild = debugOnRebuildDirtyWidget;
      try {
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          final widget = element.widget;
          if (widget is Icon ||
              widget is RichText ||
              widget is AnimatedBuilder ||
              widget is Transform ||
              widget is TextButton ||
              widget is Material ||
              widget is MediaQuery ||
              widget is UniverseSelector) {
            forbiddenRebuilds++;
          }
        };

        // Drag through the 0 -> 1 transition where cover is continuously in (0, 1).
        for (var i = 0; i < 10; i++) {
          await finger.moveBy(const Offset(2, 0));
          await tester.pump(const Duration(microseconds: 8333));
        }
      } finally {
        debugOnRebuildDirtyWidget = originalRebuild;
      }

      expect(forbiddenRebuilds, 0, reason: 'drag must not rebuild icons, transforms or materials');
      expect(tester.getCenter(indicator).dx, closeTo(startCenterX + 20, .5));
      expect(
        _picturesOf(indicatorPillBoundary),
        orderedEquals(beforeIndicatorPill),
        reason: 'active pill G2 shape stays cached while TransformLayer translates',
      );
      expect(
        _picturesOf(booksFlowBoundary),
        orderedEquals(beforeBooksSlot),
        reason: 'uninvolved Books slot must not repaint during Music -> Video drag',
      );
      expect(
        _picturesOf(utilitiesCapsuleBoundary),
        orderedEquals(beforeUtilities),
        reason: 'utilities capsule must not repaint during selector drag',
      );
      expect(
        _picturesOf(homeBoundary),
        orderedEquals(beforeHome),
        reason: 'MusicHome must not repaint during selector drag',
      );
      expect(
        _picturesOf(navBoundary),
        orderedEquals(beforeNav),
        reason: 'NavigationBar must not repaint during selector drag',
      );
      expect(miniPaints.value, beforeMiniPaints, reason: 'mini-player must not repaint');
      expect(
        _picturesOf(musicFlowBoundary),
        isNot(orderedEquals(beforeMusicSlot)),
        reason: 'active Music slot should repaint as its ink shifts and fades',
      );
      expect(
        _picturesOf(videoFlowBoundary),
        isNot(orderedEquals(beforeVideoSlot)),
        reason: 'approaching Video slot should repaint as its ink shifts and tints',
      );

      // Press/drag cancellation restores the committed universe and settles cleanly.
      await finger.cancel();
      await tester.pumpAndSettle();
      expect(_isSelectedSlot(tester, music), isTrue);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('UniverseSelector press compression repaints only active slot and indicator', (
    tester,
  ) async {
    await mountShell(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
    final indicator = find.byKey(const ValueKey('universe-indicator'));

    final indicatorPillBoundary = _boundaryFor(tester, indicator);
    final videoFlowBoundary = _boundaryFor(
      tester,
      find.descendant(of: video, matching: find.byType(Flow)),
    );
    final booksFlowBoundary = _boundaryFor(
      tester,
      find.descendant(of: books, matching: find.byType(Flow)),
    );
    final homeBoundary = _boundaryFor(tester, find.byType(MusicHome));
    final navBoundary = _boundaryFor(tester, find.byType(NavigationBar));

    double indicatorHeight() =>
        tester.getBottomLeft(indicator).dy - tester.getTopLeft(indicator).dy;
    final restingHeight = indicatorHeight();
    final beforePill = _picturesOf(indicatorPillBoundary);
    final beforeVideo = _picturesOf(videoFlowBoundary);
    final beforeBooks = _picturesOf(booksFlowBoundary);
    final beforeHome = _picturesOf(homeBoundary);
    final beforeNav = _picturesOf(navBoundary);

    var rebuilds = 0;
    final originalRebuild = debugOnRebuildDirtyWidget;
    final finger = await tester.startGesture(tester.getCenter(music));
    try {
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final widget = element.widget;
        if (widget is Icon || widget is AnimatedBuilder || widget is Transform) rebuilds++;
      };
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    } finally {
      debugOnRebuildDirtyWidget = originalRebuild;
    }

    expect(rebuilds, 0);
    expect(indicatorHeight(), lessThan(restingHeight - 1));
    expect(_picturesOf(indicatorPillBoundary), orderedEquals(beforePill));
    expect(_picturesOf(videoFlowBoundary), orderedEquals(beforeVideo));
    expect(_picturesOf(booksFlowBoundary), orderedEquals(beforeBooks));
    expect(_picturesOf(homeBoundary), orderedEquals(beforeHome));
    expect(_picturesOf(navBoundary), orderedEquals(beforeNav));

    await finger.cancel();
    await tester.pumpAndSettle();
    expect(indicatorHeight(), closeTo(restingHeight, .01));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets(
    'NavigationBar tab switch isolates bar and home fade repaints while keeping UniqueKey guards',
    (tester) async {
      final miniPaints = _Counter();
      await mountShell(
        tester,
        miniPlayer: _PaintCounter(
          counter: miniPaints,
          child: const SizedBox(height: 78, child: Text('Transport')),
        ),
      );

      // Warm up Explore once so subsequent switches measure steady-state tab animations.
      await tester.tap(find.byIcon(Icons.explore_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.home_outlined));
      await tester.pumpAndSettle();

      List<Key?> destinationKeys() => [
        for (final destination in tester.widgetList<NavigationDestination>(
          find.byType(NavigationDestination),
        ))
          destination.key,
      ];

      final keysBeforeTouch = destinationKeys();
      expect(keysBeforeTouch, everyElement(isA<UniqueKey>()));

      // 1) Home -> Explore: NavigationBar animates while ExploreHub, capsules and mini-player stay still.
      await tester.tap(find.byIcon(Icons.explore_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final keysAfterTouch = destinationKeys();
      expect(keysAfterTouch[0], isNot(keysBeforeTouch[0]), reason: 'outgoing tab refreshes key');
      expect(keysAfterTouch[1], isNot(keysBeforeTouch[1]), reason: 'incoming tab refreshes key');
      expect(keysAfterTouch[2], keysBeforeTouch[2], reason: 'untouched tab keeps its key');

      final exploreBoundary = _boundaryFor(tester, find.byType(ExploreHub));
      final navBoundary = _boundaryFor(tester, find.byType(NavigationBar));
      final leadingCapsuleBoundary = _boundaryFor(
        tester,
        find.byKey(const ValueKey('shell-capsule')).first,
      );
      final trailingCapsuleBoundary = _boundaryFor(
        tester,
        find.byKey(const ValueKey('shell-capsule')).last,
      );

      final beforeExplore = _picturesOf(exploreBoundary);
      final beforeNav = _picturesOf(navBoundary);
      final beforeLeading = _picturesOf(leadingCapsuleBoundary);
      final beforeTrailing = _picturesOf(trailingCapsuleBoundary);
      final beforeMini = miniPaints.value;

      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(
        _picturesOf(navBoundary),
        isNot(orderedEquals(beforeNav)),
        reason: 'NavigationBar indicator should actively animate',
      );
      expect(
        _picturesOf(exploreBoundary),
        orderedEquals(beforeExplore),
        reason: 'NavigationBar indicator must not repaint ExploreHub',
      );
      expect(
        _picturesOf(leadingCapsuleBoundary),
        orderedEquals(beforeLeading),
        reason: 'NavigationBar indicator must not repaint leading capsule',
      );
      expect(
        _picturesOf(trailingCapsuleBoundary),
        orderedEquals(beforeTrailing),
        reason: 'NavigationBar indicator must not repaint trailing capsule',
      );
      expect(miniPaints.value, beforeMini, reason: 'NavigationBar must not repaint mini-player');

      await tester.pumpAndSettle();

      // 2) Explore -> Home: home fade scrim and capsule tint animate without repainting MusicHome or capsule contents.
      await tester.tap(find.byIcon(Icons.home_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final homeBoundary = _boundaryFor(tester, find.byType(MusicHome));
      final selectorBoundary = _boundaryFor(
        tester,
        find.descendant(of: find.byType(UniverseSelector), matching: find.byType(Stack)),
      );
      final searchBoundary = _boundaryFor(tester, find.byTooltip('Search'));
      final beforeHome = _picturesOf(homeBoundary);
      final beforeSelector = _picturesOf(selectorBoundary);
      final beforeSearch = _picturesOf(searchBoundary);
      final beforeMiniReturn = miniPaints.value;

      var homeRebuilds = 0;
      var iconRebuilds = 0;
      final originalRebuild = debugOnRebuildDirtyWidget;
      try {
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          final widget = element.widget;
          if (widget is MusicHome || widget is Offstage) homeRebuilds++;
          if (widget is Icon || widget is IconButton) iconRebuilds++;
        };
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      } finally {
        debugOnRebuildDirtyWidget = originalRebuild;
      }

      expect(homeRebuilds, 0, reason: 'home destination stays stable during mid-fade');
      expect(iconRebuilds, 0, reason: 'top bar icons must not rebuild during capsule tint fade');
      expect(
        _picturesOf(homeBoundary),
        orderedEquals(beforeHome),
        reason: 'home fade scrim must not repaint MusicHome',
      );
      expect(
        _picturesOf(selectorBoundary),
        orderedEquals(beforeSelector),
        reason: 'capsule tint fade must not repaint UniverseSelector contents',
      );
      expect(
        _picturesOf(searchBoundary),
        orderedEquals(beforeSearch),
        reason: 'capsule tint fade must not repaint utility buttons',
      );
      expect(miniPaints.value, beforeMiniReturn);

      await tester.pumpAndSettle();

      // Keyboard activation still keeps focus on the new destination.
      Focus.of(tester.element(find.byIcon(Icons.explore_outlined))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(find.byIcon(Icons.explore_rounded))).hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'TopBarCapsule isolates child and sibling repaints and skips clamped Material rebuilds',
    (tester) async {
      final solid = ValueNotifier<double>(0.0);
      addTearDown(solid.dispose);
      final childPaints = _Counter();
      final siblingPaints = _Counter();
      final theme = playerTheme(Brightness.light);
      final chrome = shellChromeColors(theme.colorScheme);

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Column(
              children: [
                TopBarCapsule(
                  materialKey: const ValueKey('shell-capsule'),
                  chrome: chrome,
                  solid: solid,
                  child: _PaintCounter(
                    counter: childPaints,
                    child: const SizedBox.square(dimension: 48),
                  ),
                ),
                RepaintBoundary(
                  child: _PaintCounter(
                    counter: siblingPaints,
                    child: const SizedBox.square(dimension: 48),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final capsuleFinder = find.byKey(const ValueKey('shell-capsule'));
      expect(tester.widget<Material>(capsuleFinder).animateColor, isFalse);
      expect(tester.widget<Material>(capsuleFinder).color, chrome.capsuleFill(0.0));

      final initialChildPaints = childPaints.value;
      final initialSiblingPaints = siblingPaints.value;

      for (final next in [0.25, 0.5, 0.75, 1.0]) {
        solid.value = next;
        await tester.pump();
        expect(tester.widget<Material>(capsuleFinder).color, chrome.capsuleFill(next));
      }

      expect(
        childPaints.value,
        initialChildPaints,
        reason: 'capsule tint animation must not repaint its child controls',
      );
      expect(
        siblingPaints.value,
        initialSiblingPaints,
        reason: 'capsule tint animation must not repaint sibling content',
      );

      // Clamped out-of-range values resolve to the same color and skip Material rebuilds.
      var materialRebuilds = 0;
      final originalRebuild = debugOnRebuildDirtyWidget;
      try {
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          if (element.widget is Material) materialRebuilds++;
        };
        for (final clamped in [1.2, 1.5, 1.0]) {
          solid.value = clamped;
          await tester.pump();
        }
        solid.value = 0.0;
        await tester.pump();
        final afterZero = materialRebuilds;
        for (final clamped in [-0.2, -0.5, 0.0]) {
          solid.value = clamped;
          await tester.pump();
        }
        expect(materialRebuilds, afterZero);
      } finally {
        debugOnRebuildDirtyWidget = originalRebuild;
      }
    },
  );

  testWidgets('enabling reduced motion settles an in-flight universe change', (tester) async {
    await mountShell(tester);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
    final indicator = find.byKey(const ValueKey('universe-indicator'));
    final start = tester.getRect(indicator).left;
    await tester.tap(books);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    final end = tester.getRect(books).left;
    expect(tester.getRect(indicator).left, allOf(greaterThan(start), lessThan(end)));
    final selector = tester.state(find.byType(UniverseSelector));
    await mountShell(tester, disableAnimations: true, settle: false);
    expect(tester.state(find.byType(UniverseSelector)), same(selector));
    expect(tester.getRect(indicator).left, closeTo(end, .01));
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced motion and theme switches keep selector and shell chrome consistent', (
    tester,
  ) async {
    await mountShell(tester, dark: false, disableAnimations: true);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
    final indicator = find.byKey(const ValueKey('universe-indicator'));

    await tester.tap(find.byIcon(Icons.auto_stories_rounded));
    await tester.pump();
    expect(_isSelectedSlot(tester, books), isTrue);
    expect(tester.getRect(indicator).left, closeTo(tester.getRect(books).left, .01));
    expect(find.text('No content yet'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);

    // Switch to Graphite theme while on Books (solid) and return to Music Home (over hero).
    await mountShell(tester, dark: true, disableAnimations: true);
    final colors = Theme.of(tester.element(find.byType(CompactShell))).colorScheme;
    final chrome = shellChromeColors(colors);
    final capsules = find.byKey(const ValueKey('shell-capsule'));
    for (final material in tester.widgetList<Material>(capsules)) {
      expect(material.color, chrome.capsuleSolid);
    }
    await tester.tap(find.byIcon(Icons.music_note_rounded));
    await tester.pump();
    for (final material in tester.widgetList<Material>(capsules)) {
      expect(material.color, chrome.capsuleOverHero);
    }
    final pill = tester.widget<DecoratedBox>(indicator);
    expect((pill.decoration as ShapeDecoration).color, chrome.activePill);
    expect(tester.takeException(), isNull);
  });
}

RenderRepaintBoundary _boundaryFor(WidgetTester tester, Finder finder) {
  RenderObject? node = tester.renderObject(finder);
  while (node != null && node is! RenderRepaintBoundary) {
    node = node.parent;
  }
  expect(node, isA<RenderRepaintBoundary>(), reason: 'missing RepaintBoundary for $finder');
  return node! as RenderRepaintBoundary;
}

List<ui.Picture?> _picturesOf(RenderRepaintBoundary boundary) {
  final pictures = <ui.Picture?>[];
  void visit(Layer? layer) {
    if (layer == null) return;
    if (layer is PictureLayer) {
      pictures.add(layer.picture);
    } else if (layer is ContainerLayer) {
      var child = layer.firstChild;
      while (child != null) {
        visit(child);
        child = child.nextSibling;
      }
    }
  }

  visit(boundary.debugLayer);
  return pictures;
}

bool? _isSelectedSlot(WidgetTester tester, Finder button) {
  final target = tester.widget<TextButton>(button);
  final wrapper = find.byWidgetPredicate((widget) => widget is Semantics && widget.child == target);
  return tester.widget<Semantics>(wrapper).properties.selected;
}

class _Counter {
  int value = 0;
}

class _PaintCounter extends SingleChildRenderObjectWidget {
  const _PaintCounter({required this.counter, required super.child});

  final _Counter counter;

  @override
  _RenderPaintCounter createRenderObject(BuildContext context) => _RenderPaintCounter(counter);

  @override
  void updateRenderObject(BuildContext context, _RenderPaintCounter renderObject) {
    renderObject.counter = counter;
  }
}

class _RenderPaintCounter extends RenderProxyBox {
  _RenderPaintCounter(this.counter);

  _Counter counter;

  @override
  void paint(PaintingContext context, Offset offset) {
    counter.value++;
    super.paint(context, offset);
  }
}
