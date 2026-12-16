import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell.dart';
import 'package:vehicoule/theme.dart';

void main() {
  final tracks = List.generate(
    10,
    (i) => Track(id: 'id$i', title: 'Track $i', artist: 'Artist $i', liked: i == 2),
  );
  final actions = <String>[];
  Future<void> mount(
    WidgetTester tester, {
    double scale = 1,
    bool dark = false,
    int count = 10,
    bool ready = true,
    bool playing = false,
  }) async {
    actions.clear();
    await tester.binding.setSurfaceSize(Size(scale > 1 ? 320 : 412, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(dark ? Brightness.dark : Brightness.light),
        locale: Locale(dark ? 'fr' : 'en'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: child!,
        ),
        home: CompactShell(
          tracks: tracks.take(count).toList(),
          current: tracks[count - 1],
          playing: playing,
          play: (item) => ready ? () => actions.add(item.id) : null,
          favorite: (item) =>
              () => actions.add('like ${item.id}'),
          miniPlayer: const SizedBox(height: 78, child: Text('Transport')),
        ),
      ),
    );
    if (!playing) await tester.pumpAndSettle();
  }

  testWidgets('keyboard activation keeps focus on the new destination', (t) async {
    await mount(t);
    Focus.of(t.element(find.byIcon(Icons.explore_outlined))).requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(Focus.of(t.element(find.byIcon(Icons.explore_rounded))).hasPrimaryFocus, isTrue);
  });

  testWidgets('only the playing artwork animates, without shifting the row or card', (
    tester,
  ) async {
    for (final count in [2, 5]) {
      await mount(tester, count: count);
      final title = find.text('Track ${count - 1}');
      final position = tester.getCenter(title);
      await mount(tester, count: count, playing: true);
      final bars = find.byKey(const ValueKey('playing-bars'));
      expect(bars, findsOneWidget);
      expect(tester.getSemantics(title).value, 'Now playing');
      List<Offset> tips() {
        final canvas = TestRecordingCanvas();
        tester.widget<CustomPaint>(bars).painter!.paint(canvas, tester.getSize(bars));
        return [
          for (final call in canvas.invocations)
            call.invocation.positionalArguments.first as Offset,
        ];
      }

      final initial = tips();
      expect(initial, hasLength(4));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tips(), isNot(initial));
      expect(tester.getCenter(title), position);
      await mount(tester, count: count);
      expect(bars, findsNothing);
      expect(find.byIcon(Icons.pause_rounded), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
    }
  });

  testWidgets('reduced motion keeps the playing cue still', (tester) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    await mount(tester, count: 2, playing: true);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(find.text('Track 1')).value, 'Now playing');
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('the equalizer sleeps outside the feed and resumes on return', (tester) async {
    await mount(tester, playing: true);
    await tester.pumpAndSettle();
    final scroll = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('holding the selector lifts the pill without moving adjacent actions', (
    tester,
  ) async {
    await mount(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final search = find.byTooltip('Search');
    final start = tester.getCenter(search);
    double height() => tester.getBottomLeft(music).dy - tester.getTopLeft(music).dy;
    final rest = height();
    final center = tester.getCenter(music);
    final finger = await tester.startGesture(tester.getCenter(music));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(height(), greaterThan(rest + 3));
    expect(tester.getCenter(music).dx, closeTo(center.dx, .01));
    expect(tester.getCenter(search), start);
    await finger.cancel();
    await tester.pumpAndSettle();
    expect(height(), closeTo(rest, .01));
    expect(find.text('Listen'), findsOneWidget);
  });

  testWidgets('the pill follows a short drag and ignores a second finger', (tester) async {
    await mount(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final start = tester.getCenter(music);
    final first = await tester.startGesture(start);
    await tester.pump();
    await first.moveBy(const Offset(7, 0));
    await tester.pump();
    expect(tester.getCenter(music).dx, closeTo(start.dx + 7, .01));
    final other = await tester.startGesture(start + const Offset(80, 0));
    await other.moveBy(const Offset(48, 0));
    await other.up();
    await tester.pump();
    expect(tester.getCenter(music).dx, closeTo(start.dx + 7, .01));
    await first.cancel();
    await tester.pumpAndSettle();
    expect(_selected(tester, music), isTrue);
    await tester.tap(find.byIcon(Icons.smart_display_rounded));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsOneWidget);
  });

  testWidgets('a drag previews each universe and commits only on release', (tester) async {
    await mount(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
    final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
    for (final (from, dx, to) in [
      (music, 48.0, video),
      (video, -48.0, music),
      (music, 96.0, books),
      (books, -48.0, video),
      (video, -48.0, music),
    ]) {
      final gesture = await tester.startGesture(tester.getCenter(from));
      await gesture.moveBy(Offset(dx, 0));
      await tester.pump();
      expect(tester.getSize(to).width, greaterThan(48));
      expect(_selected(tester, from), isTrue);
      expect(_selected(tester, to), isFalse);
      expect(find.text('Listen'), from == music ? findsOneWidget : findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.getSize(to).width, greaterThan(48));
      expect(_selected(tester, to), isTrue);
      expect(find.text('Listen'), to == music ? findsOneWidget : findsNothing);
    }
    expect(actions, isEmpty);
  });

  testWidgets('the compact thumb follows the finger through a reversal at large text', (
    tester,
  ) async {
    await mount(tester, scale: 2);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
    final start = tester.getCenter(music);
    final gesture = await tester.startGesture(start);
    for (final (distance, button) in [(81.0, books), (36.0, video), (0.0, music)]) {
      await gesture.moveTo(start + Offset(distance, 0));
      await tester.pump();
      expect(tester.getCenter(button).dx, closeTo(start.dx + distance, .01));
      expect(find.text('Listen'), findsOneWidget);
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Listen'), findsOneWidget);
    expect(actions, isEmpty);
  });

  testWidgets('reversing a drag beyond the end moves the pill immediately', (tester) async {
    await mount(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
    final gesture = await tester.startGesture(tester.getCenter(music));
    await gesture.moveBy(const Offset(150, 0));
    await tester.pumpAndSettle();
    final edge = tester.getCenter(books).dx;
    await gesture.moveBy(const Offset(-12, 0));
    await tester.pump();
    expect(tester.getCenter(books).dx, lessThan(edge - 10));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(_selected(tester, music), isTrue);
  });

  testWidgets('a cancelled pointer cannot commit a preview after winning the drag', (tester) async {
    await mount(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final g = await tester.startGesture(tester.getCenter(music));
    await g.moveBy(const Offset(76, 0));
    await tester.pump();
    await g.cancel();
    await tester.pumpAndSettle();
    expect(_selected(tester, music), isTrue);
    expect(find.text('Listen'), findsOneWidget);
  });

  testWidgets('icon navigation keeps named, reachable destinations', (tester) async {
    await mount(tester, dark: true, scale: 2);
    expect(tester.getSize(find.byType(NavigationBar)).height, 56);
    for (final name in ['Accueil', 'Explorer', 'Bibliothèque']) {
      final destination = find.byWidgetPredicate((w) => w is Tooltip && w.message == name);
      expect(tester.getSize(destination).shortestSide, greaterThanOrEqualTo(48));
      expect(tester.getSemantics(destination).label, contains(name));
    }
  });

  testWidgets('banner scrolls away, transport stays fixed and Home retains its position', (
    tester,
  ) async {
    await mount(tester);
    final transport = tester.getCenter(find.text('Transport'));
    await tester.tap(find.text('Listen'));
    await tester.tap(find.text('Track 1'));
    await tester.tap(find.bySemanticsLabel('Track 3, Artist 3'));
    expect(actions, ['id0', 'id1', 'id3']);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(find.text('Listen').hitTestable(), findsNothing);
    expect(tester.getCenter(find.text('Transport')), transport);
    await tester.tap(find.byIcon(Icons.explore_outlined));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.library_books_outlined));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsOneWidget);
    expect(tester.getCenter(find.text('Transport')), transport);
    await tester.tap(find.byIcon(Icons.home_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Listen').hitTestable(), findsNothing);
  });

  testWidgets('the banner moves as one surface and the feed survives universe changes', (
    tester,
  ) async {
    await mount(tester);
    final title = find.text('Track 0');
    final button = find.text('Listen');
    final gap = tester.getCenter(button).dy - tester.getCenter(title).dy;
    final gesture = await tester.startGesture(const Offset(160, 400));
    await gesture.moveBy(const Offset(0, -62));
    await tester.pump();
    expect(tester.getCenter(button).dy - tester.getCenter(title).dy, closeTo(gap, .01));
    await gesture.moveBy(const Offset(0, -272));
    await gesture.cancel();
    await tester.pumpAndSettle();
    final position = tester.getTopLeft(find.text('For you'));
    await tester.tap(find.byIcon(Icons.smart_display_rounded));
    await tester.pumpAndSettle();
    expect(find.text('For you'), findsNothing);
    await tester.tap(find.byIcon(Icons.music_note_rounded));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('For you')), position);
    expect(actions, isEmpty);
  });

  testWidgets('small catalogs keep every track accessible', (tester) async {
    await mount(tester, count: 3);
    expect(find.byType(ListTile), findsNWidgets(3));
    await tester.tap(find.text('Track 2'));
    expect(actions, ['id2']);
  });

  testWidgets('a disconnected selected cover exposes its state without an action', (tester) async {
    await mount(tester, count: 5, ready: false);
    final cover = tester.widget<Semantics>(
      find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Track 4, Artist 4'),
    );
    expect(cover.properties.selected, isTrue);
    expect(cover.properties.enabled, isFalse);
    expect(cover.properties.onTap, isNull);
  });

  testWidgets('universe changes preserve the transport', (tester) async {
    await mount(tester);
    await tester.tap(find.byIcon(Icons.auto_stories_rounded));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsOneWidget);
    expect(find.text('Track 1'), findsNothing);
    expect(find.text('Transport'), findsOneWidget);
    expect(actions, isEmpty);
  });

  testWidgets('universe icons move continuously through a mid-flight reversal', (tester) async {
    await mount(tester);
    final music = find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == 'Music');
    final video = find.byIcon(Icons.smart_display_rounded);
    final start = tester.getCenter(music).dx;
    var previous = start;
    for (final target in [video, music]) {
      await tester.tap(target);
      await tester.pump();
      for (var frame = 0; frame < 10; frame++) {
        await tester.pump(const Duration(milliseconds: 8));
        final x = tester.getCenter(music).dx;
        expect((x - previous).abs(), lessThan(9));
        previous = x;
      }
    }
    await tester.pumpAndSettle();
    expect(tester.getCenter(music).dx, closeTo(start, .01));
    expect(find.text('Listen'), findsOneWidget);
  });

  testWidgets('floating actions stay visible without opening provisional pages', (tester) async {
    await mount(tester);
    final search = find.byTooltip('Search');
    final settings = find.byTooltip('Settings');
    final position = tester.getCenter(search);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(tester.getCenter(search), position);
    for (final action in [search, settings]) {
      final button = find.ancestor(of: action, matching: find.byType(IconButton));
      expect(tester.widget<IconButton>(button).onPressed, isNull);
      expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(48));
    }
  });

  testWidgets('the banner action stops receiving input before reaching the header', (tester) async {
    await mount(tester);
    final scroll = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .controller!;
    final action = find.text('Listen');
    final header = find.byTooltip('Settings');
    final distance = tester.getCenter(action).dy - tester.getBottomLeft(header).dy;
    scroll.jumpTo(distance - 28);
    await tester.pump();
    expect(action.hitTestable(), findsNothing);
    expect(header.hitTestable(), findsOneWidget);
    scroll.jumpTo(0);
    await tester.pump();
    await tester.tap(action);
    expect(actions, ['id0']);
  });

  testWidgets('Music to Books transfers the highlight without selecting Video', (tester) async {
    await mount(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);

    Color background(Finder button) =>
        tester.widget<TextButton>(button).style!.backgroundColor!.resolve({})!;

    void checkVideo() {
      expect(background(video).a, 0);
      expect(tester.getSize(video).width, closeTo(48, .01));
      expect(_selected(tester, video), isFalse);
    }

    checkVideo();
    expect(background(music), Colors.white);
    expect(background(books).a, 0);
    expect(_selected(tester, books), isFalse);
    await tester.tap(find.byIcon(Icons.auto_stories_rounded));
    await tester.pump();
    checkVideo();
    var sawPartialHighlight = false;
    for (var elapsed = 10; elapsed <= Durations.medium2.inMilliseconds; elapsed += 10) {
      await tester.pump(const Duration(milliseconds: 10));
      checkVideo();
      final alpha = background(books).a;
      if (alpha > 0 && alpha < 1) sawPartialHighlight = true;
      if (elapsed == 80) expect(find.text('Listen').hitTestable(), findsNothing);
    }
    expect(sawPartialHighlight, isTrue);
    await tester.pumpAndSettle();
    checkVideo();
    expect(background(music).a, 0);
    expect(_selected(tester, music), isFalse);
    expect(background(books), Colors.white);
    expect(_selected(tester, books), isTrue);
    expect(find.text('No content yet'), findsOneWidget);
  });

  testWidgets('a small interrupted drag keeps the committed universe in both directions', (
    tester,
  ) async {
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
    for (final (from, to) in [(music, books), (books, music)]) {
      await mount(tester);
      if (from == books) {
        await tester.tap(books);
        await tester.pumpAndSettle();
      }
      await tester.tap(to);
      await tester.pump(const Duration(milliseconds: 120));
      final gesture = await tester.startGesture(tester.getCenter(to));
      await gesture.moveBy(const Offset(7, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_selected(tester, to), isTrue);
      expect(_selected(tester, video), isFalse);
      expect(find.text(to == music ? 'Listen' : 'No content yet'), findsOneWidget);
    }
  });

  testWidgets('a resize during universe switching keeps all universes reachable', (tester) async {
    await mount(tester);
    await tester.tap(find.byIcon(Icons.smart_display_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.binding.setSurfaceSize(const Size(320, 640));
    await tester.pump();
    expect(tester.takeException(), isNull);
    for (final icon in [
      Icons.music_note_rounded,
      Icons.smart_display_rounded,
      Icons.auto_stories_rounded,
    ]) {
      expect(find.byIcon(icon).hitTestable(), findsOneWidget);
    }
    await tester.binding.setSurfaceSize(const Size(412, 800));
    await tester.pumpAndSettle();
    expect(find.text('Video'), findsOneWidget);
    expect(actions, isEmpty);
  });

  testWidgets('inner row corners adapt as its lower neighbour exits the feed', (tester) async {
    await mount(tester);
    final scroll = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .controller!;
    final viewport = tester.getRect(find.byType(SingleChildScrollView));
    const rowRadius = 9.0;
    const outerRadius = 24.0;

    Rect rowRect(String title) =>
        tester.getRect(find.ancestor(of: find.text(title), matching: find.byType(Material)).first);

    bool sameRect(Rect a, Rect b) =>
        (a.left - b.left).abs() < .01 &&
        (a.top - b.top).abs() < .01 &&
        (a.right - b.right).abs() < .01 &&
        (a.bottom - b.bottom).abs() < .01;

    ClipRSuperellipseLayer? adaptiveClip(Rect row) {
      for (final layer in tester.layers.whereType<ClipRSuperellipseLayer>()) {
        final shape = layer.clipRSuperellipse;
        if (shape != null && sameRect(shape.outerRect, row)) return layer;
      }
      return null;
    }

    Future<void> scrollNeighbourTopTo(double top) async {
      scroll.jumpTo(scroll.offset + rowRect('Track 8').top - top);
      await tester.pump();
    }

    // Rest: the inner row and both neighbours sit fully inside the viewport.
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    final inner = rowRect('Track 7');
    final lower = rowRect('Track 8');
    expect(lower.top, greaterThan(viewport.top));
    expect(lower.bottom, lessThan(viewport.bottom));
    expect(adaptiveClip(inner), isNull);
    expect(
      tester.layers.whereType<ClipPathLayer>().where(
        (layer) => sameRect(layer.clipPath?.getBounds() ?? Rect.zero, inner),
      ),
      isNotEmpty,
    );

    // Partial exit: the neighbour is cut by the bottom edge but still painted.
    await scrollNeighbourTopTo(viewport.bottom - inner.height * .85);
    final partialInner = rowRect('Track 7');
    final partialLower = rowRect('Track 8');
    expect(partialLower.top, lessThan(viewport.bottom));
    expect(partialLower.bottom, greaterThan(viewport.bottom));
    expect(partialInner.bottom, lessThan(viewport.bottom));
    final partial = adaptiveClip(partialInner);
    expect(partial, isNotNull);
    final partialShape = partial!.clipRSuperellipse!;
    expect(sameRect(partialShape.outerRect, partialInner), isTrue);
    expect(partialShape.tlRadiusX, closeTo(rowRadius, .01));
    expect(partialShape.trRadiusX, closeTo(rowRadius, .01));
    expect(partialShape.blRadiusX, greaterThan(rowRadius));
    expect(partialShape.blRadiusX, lessThan(outerRadius));
    expect(partialShape.brRadius, partialShape.blRadius);
    expect(partialShape.blRadiusY, closeTo(partialShape.blRadiusX, .01));

    // Full exit: the neighbour reaches the bottom edge and the inner row
    // adopts the group's outer bottom corners.
    await scrollNeighbourTopTo(viewport.bottom);
    final fullInner = rowRect('Track 7');
    expect(rowRect('Track 8').top, closeTo(viewport.bottom, .01));
    expect(fullInner.bottom, lessThan(viewport.bottom));
    final full = adaptiveClip(fullInner);
    expect(full, isNotNull);
    final fullShape = full!.clipRSuperellipse!;
    expect(sameRect(fullShape.outerRect, fullInner), isTrue);
    expect(fullShape.tlRadiusX, closeTo(rowRadius, .01));
    expect(fullShape.trRadiusX, closeTo(rowRadius, .01));
    expect(fullShape.blRadiusX, closeTo(outerRadius, .01));
    expect(fullShape.blRadiusY, closeTo(outerRadius, .01));
    expect(fullShape.brRadiusX, closeTo(outerRadius, .01));
    expect(fullShape.brRadiusY, closeTo(outerRadius, .01));
  });

  testWidgets('scrolling within the header fade updates tint without rebuilding actions', (
    tester,
  ) async {
    await mount(tester);
    final scroll = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .controller!;
    final search = find.widgetWithIcon(IconButton, Icons.search_rounded);
    final button = tester.widget<IconButton>(search);
    List<double> alphas() => [
      for (final filter in tester.widgetList<BackdropFilter>(find.byType(BackdropFilter)))
        (filter.child! as Material).color!.a,
    ];

    expect(alphas(), [closeTo(.70, .001), closeTo(.70, .001)]);
    var previous = .70;
    for (final offset in [186.0, 210.0]) {
      scroll.jumpTo(offset);
      await tester.pump();
      final current = alphas();
      expect(current, hasLength(2));
      expect(current, everyElement(allOf(greaterThan(previous), lessThan(1))));
      expect(tester.widget<IconButton>(search), same(button));
      previous = current.first;
    }
  });

  for (final dark in [false, true]) {
    testWidgets('floating groups turn solid together beyond the banner, dark=$dark', (
      tester,
    ) async {
      await mount(tester, dark: dark);
      final colors = Theme.of(tester.element(find.byType(CompactShell))).colorScheme;
      final filters = find.byType(BackdropFilter);
      void check(double alpha) {
        expect(filters, findsNWidgets(2));
        for (final filter in tester.widgetList<BackdropFilter>(filters)) {
          expect(filter.enabled, alpha < 1);
          expect((filter.child! as Material).color, colors.primary.withValues(alpha: alpha));
        }
        final button = tester.widget<TextButton>(
          find.widgetWithIcon(TextButton, Icons.music_note_rounded),
        );
        expect(button.style!.backgroundColor!.resolve({}), colors.onPrimary);
        for (final icon in [Icons.search_rounded, Icons.settings_outlined]) {
          final action = tester.widget<IconButton>(find.widgetWithIcon(IconButton, icon));
          expect(action.onPressed, isNull);
          expect(action.disabledColor!.a, inExclusiveRange(0, colors.onPrimary.a));
        }
      }

      check(.70);
      final scroll = tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!;
      scroll.jumpTo(300);
      await tester.pumpAndSettle();
      check(1);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      check(.70);
    });

    testWidgets('compact shell at 200% text and 320 dp, dark=$dark', (tester) async {
      await mount(tester, scale: 2, dark: dark);
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -360));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(Icons.explore_outlined));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.binding.setSurfaceSize(const Size(460, 840));
      await tester.pumpAndSettle();
      await tester.binding.setSurfaceSize(const Size(320, 640));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

bool? _selected(WidgetTester tester, Finder button) {
  final target = tester.widget<TextButton>(button);
  final wrapper = find.byWidgetPredicate((widget) => widget is Semantics && widget.child == target);
  return tester.widget<Semantics>(wrapper).properties.selected;
}
