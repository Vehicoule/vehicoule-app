import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/home/music_home.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell/compact_shell.dart';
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
    int? currentIndex,
    Size? viewport,
    double horizontalInset = 0,
  }) async {
    actions.clear();
    await tester.binding.setSurfaceSize(viewport ?? Size(scale > 1 ? 320 : 412, 800));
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
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(padding: EdgeInsets.symmetric(horizontal: horizontalInset)),
              child: child!,
            ),
          ),
        ),
        home: CompactShell(
          tracks: tracks.take(count).toList(),
          current: tracks[currentIndex ?? count - 1],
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

  testWidgets('icon-only selector cancels a held finger when Explore hides the header', (t) async {
    await mount(t, viewport: const Size(320, 740));
    await t.tap(find.byIcon(Icons.explore_outlined));
    await t.pumpAndSettle();
    final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
    expect(t.getSize(video).width, 48);
    expect(find.text('Music'), findsNothing);
    final finger = await t.startGesture(t.getCenter(video));
    await t.pump(const Duration(milliseconds: 40));
    await t.tap(find.byKey(const ValueKey('explore-open-releases')));
    await t.pumpAndSettle();
    expect(video, findsNothing);
    await finger.up();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(_selected(t, find.widgetWithIcon(TextButton, Icons.music_note_rounded)), isTrue);
  });

  testWidgets('two taps before a frame give the selector to the first pointer only', (t) async {
    await mount(t);
    final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
    final first = await t.startGesture(t.getCenter(video));
    final other = await t.startGesture(t.getCenter(find.byIcon(Icons.auto_stories_rounded)));
    await first.up();
    await other.up();
    await t.pumpAndSettle();
    expect(_selected(t, video), isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('Only disabled utilities yield to real universe targets under tight safe width', (
    t,
  ) async {
    await mount(t, viewport: const Size(280, 640), horizontalInset: 24, dark: true, scale: 2);
    expect(t.takeException(), isNull);
    final search = find.byIcon(Icons.search_rounded);
    final settings = find.byIcon(Icons.settings_rounded);
    expect(search, findsNothing);
    expect(settings, findsNothing);
    final video = find.byIcon(Icons.smart_display_rounded);
    final books = find.byIcon(Icons.auto_stories_rounded);
    for (final icon in [find.byIcon(Icons.music_note_rounded), video, books]) {
      final button = find.ancestor(of: icon, matching: find.byType(TextButton));
      final rect = t.getRect(button);
      expect(rect.height, greaterThanOrEqualTo(48));
      expect(rect.width, greaterThanOrEqualTo(48));
      expect(rect.left, greaterThanOrEqualTo(24));
      expect(rect.right, lessThanOrEqualTo(256));
      expect(icon.hitTestable(), findsOneWidget);
    }
    await t.tap(video);
    await t.pumpAndSettle();
    expect(find.text('Écouter').hitTestable(), findsNothing);
    await t.tap(find.byIcon(Icons.music_note_rounded));
    await t.pumpAndSettle();

    await t.binding.setSurfaceSize(const Size(320, 640));
    await t.pumpAndSettle();
    expect(search, findsOneWidget);
    expect(settings, findsOneWidget);
    expect(
      t.widget<IconButton>(find.ancestor(of: search, matching: find.byType(IconButton))).onPressed,
      isNull,
    );
    expect(
      t
          .widget<IconButton>(find.ancestor(of: settings, matching: find.byType(IconButton)))
          .onPressed,
      isNull,
    );
    expect(t.takeException(), isNull);
  });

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
    final scroll = tester.widget<CustomScrollView>(_feedScroller()).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('holding the selector compresses the pill without moving adjacent actions', (
    tester,
  ) async {
    await mount(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final search = find.byTooltip('Search');
    final start = tester.getCenter(search);
    final pill = find.byKey(const ValueKey('universe-indicator'));
    double height() => tester.getBottomLeft(pill).dy - tester.getTopLeft(pill).dy;
    final rest = height();
    final center = tester.getCenter(music);
    final finger = await tester.startGesture(tester.getCenter(music));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(height(), lessThan(rest - 1));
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
    final indicator = find.byKey(const ValueKey('universe-indicator'));
    final start = tester.getCenter(music);
    final pillStart = tester.getCenter(indicator);
    final first = await tester.startGesture(start);
    await tester.pump();
    // Clear the 18 px system touch slop so the drag starts and the pill tracks the finger.
    await first.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(tester.getCenter(indicator).dx, closeTo(pillStart.dx + 20, .01));
    final other = await tester.startGesture(start + const Offset(80, 0));
    await other.moveBy(const Offset(48, 0));
    await other.up();
    await tester.pump();
    expect(tester.getCenter(indicator).dx, closeTo(pillStart.dx + 20, .01));
    await first.cancel();
    await tester.pumpAndSettle();
    expect(_selected(tester, music), isTrue);
    expect(tester.getCenter(indicator).dx, closeTo(pillStart.dx, .01));
    await tester.tap(find.byIcon(Icons.smart_display_rounded));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsOneWidget);
  });

  testWidgets('moving selector ink leaves the Material targets and label layout intact', (t) async {
    await mount(t);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final finger = await t.startGesture(t.getCenter(music));
    // Clear the 18 px system touch slop so the drag is active before counting rebuilds.
    await finger.moveBy(const Offset(20, 0));
    await t.pump();
    var rebuilds = 0;
    final original = debugOnRebuildDirtyWidget;
    try {
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (element.widget is TextButton || element.widget is MediaQuery) rebuilds++;
      };
      for (var i = 0; i < 10; i++) {
        await finger.moveBy(const Offset(6, 0));
        await t.pump(const Duration(microseconds: 8333));
      }
    } finally {
      debugOnRebuildDirtyWidget = original;
      await finger.cancel();
      await t.pumpAndSettle();
    }
    expect(rebuilds, 0);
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
      expect(tester.getSize(to).width, 48, reason: 'preview keeps tap slots stable');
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

  testWidgets('a horizontal fling commits to the flung universe and settles cleanly', (
    tester,
  ) async {
    await mount(tester);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final video = find.widgetWithIcon(TextButton, Icons.smart_display_rounded);
    final indicator = find.byKey(const ValueKey('universe-indicator'));

    // Flick right past the 18 px system touch slop but under half a button width at
    // 500 px/s -> the velocity projection commits to Video. Few, large moves keep the
    // velocity tracker's recent window spanning the whole flick; tester.fling splits
    // it into 50 moves, which shrinks the windowed displacement below the slop and
    // zeroes the fling velocity.
    await tester.timedDrag(music, const Offset(20, 0), const Duration(milliseconds: 40));
    await tester.pumpAndSettle();
    expect(_selected(tester, video), isTrue);
    expect(tester.getRect(indicator).left, closeTo(tester.getRect(video).left, .01));
    expect(tester.binding.transientCallbackCount, 0);

    // Fling back left briskly -> commits back to Music.
    await tester.timedDrag(video, const Offset(-20, 0), const Duration(milliseconds: 40));
    await tester.pumpAndSettle();
    expect(_selected(tester, music), isTrue);
    expect(tester.getRect(indicator).left, closeTo(tester.getRect(music).left, .01));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced motion snaps the universe indicator immediately', (tester) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    await mount(tester);
    final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
    final indicator = find.byKey(const ValueKey('universe-indicator'));
    await tester.tap(find.byIcon(Icons.auto_stories_rounded));
    await tester.pump();
    expect(_selected(tester, books), isTrue);
    expect(tester.getRect(indicator).left, closeTo(tester.getRect(books).left, .01));
    expect(find.text('No content yet'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('the compact thumb follows the finger through a reversal at large text', (
    tester,
  ) async {
    await mount(tester, scale: 2);
    final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
    final indicator = find.byKey(const ValueKey('universe-indicator'));
    final start = tester.getCenter(music);
    final gesture = await tester.startGesture(start);
    for (final distance in [81.0, 36.0, 0.0]) {
      await gesture.moveTo(start + Offset(distance, 0));
      await tester.pump();
      expect(tester.getCenter(indicator).dx, closeTo(start.dx + distance, .01));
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
    final indicator = find.byKey(const ValueKey('universe-indicator'));
    final gesture = await tester.startGesture(tester.getCenter(music));
    await gesture.moveBy(const Offset(150, 0));
    await tester.pumpAndSettle();
    final edge = tester.getCenter(indicator).dx;
    await gesture.moveBy(const Offset(-12, 0));
    await tester.pump();
    // The compressed pill first unwinds its 0.28-slot overshoot.
    final unwinding = tester.getCenter(indicator).dx;
    expect(unwinding, inExclusiveRange(edge - 3, edge));
    await gesture.moveBy(const Offset(-12, 0));
    await tester.pump();
    expect(tester.getCenter(indicator).dx, inExclusiveRange(unwinding - 12, unwinding - 10));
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

  testWidgets('universe buttons announce selection on their own action node', (t) async {
    await mount(t);
    void check(String label, bool selected) {
      var node = find.semantics.byLabel(label).evaluate().single;
      while (node.isMergedIntoParent) {
        node = node.parent!;
      }
      final data = node.getSemanticsData();
      expect(data.label, label);
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.flagsCollection.isSelected.toBoolOrNull(), selected);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
    }

    check('Music', true);
    check('Video', false);
    await t.tap(find.byIcon(Icons.smart_display_rounded));
    await t.pumpAndSettle();
    check('Music', false);
    check('Video', true);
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
    await tester.tap(find.text('Track 3'));
    expect(actions, ['id0', 'id1', 'id3']);
    await tester.drag(_feedScroller(), const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(find.text('Listen').hitTestable(), findsNothing);
    expect(tester.getCenter(find.text('Transport')), transport);
    await tester.tap(find.byIcon(Icons.explore_outlined));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsNothing);
    expect(find.text('New releases'), findsOneWidget);
    expect(find.text('Charts'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.library_books_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Choose an audio file'), findsOneWidget);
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
    // Track 3 is the leading For you carousel card for six tracks. A narrow
    // carousel preview has its own focus action even while disconnected.
    await mount(tester, count: 6, currentIndex: 3, ready: false);
    final cover = tester.widget<Semantics>(
      find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Track 3, Artist 3'),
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
    await tester.drag(_feedScroller(), const Offset(0, -450));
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
    final scroll = tester.widget<CustomScrollView>(_feedScroller()).controller!;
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
    final indicator = find.byKey(const ValueKey('universe-indicator'));

    void checkVideo() {
      expect(tester.getSize(video).width, closeTo(48, .01));
      expect(_selected(tester, video), isFalse);
    }

    checkVideo();
    final startLeft = tester.getRect(indicator).left;
    expect(startLeft, closeTo(tester.getRect(music).left, .01));
    expect(_selected(tester, books), isFalse);
    await tester.tap(find.byIcon(Icons.auto_stories_rounded));
    await tester.pump();
    checkVideo();
    var sawIntermediate = false;
    final endTarget = startLeft + 96;
    for (var elapsed = 10; elapsed <= 320; elapsed += 10) {
      await tester.pump(const Duration(milliseconds: 10));
      checkVideo();
      final left = tester.getRect(indicator).left;
      if (left > startLeft + 4 && left < endTarget - 4) sawIntermediate = true;
      if (elapsed == 80) expect(find.text('Listen').hitTestable(), findsNothing);
    }
    expect(sawIntermediate, isTrue);
    await tester.pumpAndSettle();
    checkVideo();
    expect(_selected(tester, music), isFalse);
    expect(tester.getRect(indicator).left, closeTo(tester.getRect(books).left, .01));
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
      // Above the 18 px system touch slop (a real drag) but under the 24 px commit
      // threshold, so the release must keep the committed universe.
      await gesture.moveBy(const Offset(20, 0));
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

  testWidgets('scrolling the feed keeps grouped corners with lazy edge layers only', (
    tester,
  ) async {
    await mount(tester);
    final scroll = tester.widget<CustomScrollView>(_feedScroller()).controller!;

    RoundedSuperellipseBorder rowShape(String title) {
      final material = tester.widget<Material>(
        find.ancestor(of: find.text(title), matching: find.byType(Material)).first,
      );
      return material.shape! as RoundedSuperellipseBorder;
    }

    // Verify 3-row On repeat and 3-row Off the radar M3E grouped corner hierarchy (24 dp outer, 10 dp inner).
    final repeatFirst = rowShape('Track 1').borderRadius as BorderRadius;
    final repeatMid = rowShape('Track 2').borderRadius as BorderRadius;
    final repeatLast = rowShape('Track 3').borderRadius as BorderRadius;
    expect(repeatFirst.topLeft.x, 24);
    expect(repeatFirst.bottomLeft.x, AppRadius.groupInner);
    expect(repeatMid.topLeft.x, AppRadius.groupInner);
    expect(repeatMid.bottomLeft.x, AppRadius.groupInner);
    expect(repeatLast.topLeft.x, AppRadius.groupInner);
    expect(repeatLast.bottomLeft.x, 24);

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    final first = rowShape('Track 8').borderRadius as BorderRadius;
    final last = rowShape('Track 9').borderRadius as BorderRadius;
    expect(first.topLeft.x, 24);
    expect(first.bottomLeft.x, AppRadius.groupInner);
    expect(last.topLeft.x, AppRadius.groupInner);
    expect(last.bottomLeft.x, 24);

    // Sweep scroll positions: zero ClipPathLayers and at most edge-crossing opacity layers.
    for (final offset in [0.0, 60.0, 120.0, 240.0, 420.0, 680.0, scroll.position.maxScrollExtent]) {
      scroll.jumpTo(offset.clamp(0.0, scroll.position.maxScrollExtent));
      await tester.pump();
      expect(
        tester.layers
            .whereType<OpacityLayer>()
            .where((l) => (l.alpha ?? 255) > 0 && (l.alpha ?? 255) < 255)
            .length,
        lessThanOrEqualTo(3),
        reason: 'excessive partial OpacityLayers at offset $offset',
      );
      expect(
        tester.layers.whereType<ClipPathLayer>(),
        isEmpty,
        reason: 'ClipPathLayer at offset $offset',
      );
    }
  });

  testWidgets('Quick picks shelf scrolls horizontally, plays real tracks and sleeps off-screen', (
    tester,
  ) async {
    await mount(tester, count: 10);
    final scroll = tester.widget<CustomScrollView>(_feedScroller()).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();

    expect(find.text('Quick picks'), findsOneWidget);
    final shelf = find.byKey(const ValueKey('quick-picks-shelf'));
    expect(shelf, findsOneWidget);

    // First Quick pick leads with Track 6 (distinct from adjacent For you card Track 5).
    final firstPick = find.descendant(of: shelf, matching: find.text('Track 6'));
    expect(firstPick, findsOneWidget);
    await tester.tap(firstPick);
    expect(actions, ['id6']);

    // Drag horizontally to reveal further picks and tap one.
    await tester.drag(shelf, const Offset(-320, 0));
    await tester.pumpAndSettle();
    final laterPick = find.descendant(of: shelf, matching: find.text('Track 7'));
    expect(laterPick, findsOneWidget);
    await tester.tap(laterPick);
    expect(actions, ['id6', 'id7']);
  });

  testWidgets('home track sections partition every track without duplicates', (tester) async {
    final sectionTracks = tracks.take(10).toList();
    final partition = MusicHome.partitionTracks(sectionTracks);
    final groups = [partition.onRepeat, partition.forYou, partition.quickPicks, partition.offRadar];
    final ids = [
      for (final group in groups)
        for (final track in group) track.id,
    ];
    expect(ids, hasLength(sectionTracks.length - 1));
    expect(ids.toSet(), hasLength(sectionTracks.length - 1));
    expect(ids, isNot(contains(sectionTracks.first.id)), reason: 'banner lead');
    expect(
      {sectionTracks.first.id, ...ids},
      hasLength(sectionTracks.length),
      reason: '10 tracks are covered with zero duplicates',
    );
    expect(ids.toSet(), sectionTracks.skip(1).map((t) => t.id).toSet());
    expect(groups.every((group) => group.isNotEmpty), isTrue);
  });

  testWidgets('featured feed adapts cleanly across 1 to 10 tracks at 320 dp and 200% text', (
    tester,
  ) async {
    for (var count = 1; count <= 10; count++) {
      await mount(tester, count: count, scale: 2);
      expect(tester.takeException(), isNull, reason: 'overflow at initial mount for count=$count');
      final scroll = tester.widget<CustomScrollView>(_feedScroller()).controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'overflow at bottom for count=$count');
    }
  });

  testWidgets('resizing clamps Home scroll and restores the translucent chrome', (t) async {
    await mount(t);
    final scroll = t.widget<CustomScrollView>(_feedScroller()).controller!;
    final capsule = find.byKey(const ValueKey('shell-capsule')).first;
    double alpha() => t.widget<Material>(capsule).color!.a;
    scroll.jumpTo(300);
    await t.pumpAndSettle();
    expect(alpha(), 1);
    await t.binding.setSurfaceSize(const Size(412, 2400));
    await t.pumpAndSettle();
    expect(scroll.offset, 0);
    expect(alpha(), closeTo(.70, .001));
    await t.binding.setSurfaceSize(const Size(412, 800));
    await t.pumpAndSettle();
    expect(alpha(), closeTo(.70, .001));
  });

  testWidgets('scrolling within the header fade updates tint without rebuilding actions', (
    tester,
  ) async {
    await mount(tester);
    final scroll = tester.widget<CustomScrollView>(_feedScroller()).controller!;
    final search = find.widgetWithIcon(IconButton, Icons.search_rounded);
    final button = tester.widget<IconButton>(search);
    List<double> alphas() => [
      for (final capsule in tester.widgetList<Material>(
        find.byKey(const ValueKey('shell-capsule')),
      ))
        capsule.color!.a,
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
      final chrome = shellChromeColors(colors);
      void check(double solid) {
        expect(find.byType(BackdropFilter), findsNothing);
        final groups = find.byKey(const ValueKey('shell-capsule'));
        expect(groups, findsNWidgets(2));
        for (final capsule in tester.widgetList<Material>(groups)) {
          expect(capsule.color, chrome.capsuleFill(solid));
        }
        final indicator = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('universe-indicator')),
        );
        expect((indicator.decoration as ShapeDecoration).color, chrome.activePill);
        for (final icon in [Icons.search_rounded, Icons.settings_rounded]) {
          final action = tester.widget<IconButton>(find.widgetWithIcon(IconButton, icon));
          expect(action.onPressed, isNull);
          final disabledFg = action.style!.foregroundColor!.resolve(const {WidgetState.disabled})!;
          expect(disabledFg, chrome.capsuleInk.withValues(alpha: .60));
          expect(disabledFg.a, inExclusiveRange(0, chrome.capsuleInk.a));
        }
      }

      check(0);
      final scroll = tester.widget<CustomScrollView>(_feedScroller()).controller!;
      scroll.jumpTo(300);
      await tester.pumpAndSettle();
      check(1);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      check(0);
    });

    testWidgets('compact shell at 200% text and 320 dp, dark=$dark', (tester) async {
      await mount(tester, scale: 2, dark: dark);
      expect(tester.takeException(), isNull);
      await tester.drag(_feedScroller(), const Offset(0, -360));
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

  testWidgets('banner Listen button and canvas halo morph concentrically with G2 corners', (
    tester,
  ) async {
    await mount(tester);
    final button = find.ancestor(of: find.text('Listen'), matching: find.byType(FilledButton));
    final halo = find.ancestor(of: button, matching: find.byType(DecoratedBox)).first;

    double innerRadius() {
      final shape =
          tester.widget<FilledButton>(button).style!.shape!.resolve(const {})
              as RoundedSuperellipseBorder;
      return shape.borderRadius.resolve(TextDirection.ltr).topLeft.x;
    }

    double outerRadius() {
      final decoration = tester.widget<DecoratedBox>(halo).decoration as ShapeDecoration;
      final shape = decoration.shape as RoundedSuperellipseBorder;
      return shape.borderRadius.resolve(TextDirection.ltr).topLeft.x;
    }

    expect(innerRadius(), closeTo(27.0, 0.01));
    expect(outerRadius(), closeTo(31.0, 0.01));
    expect(outerRadius() - innerRadius(), closeTo(4.0, 0.01));

    final press = await tester.startGesture(tester.getCenter(button));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(innerRadius(), lessThan(22.0));
    expect(outerRadius() - innerRadius(), closeTo(4.0, 0.01));

    await press.cancel();
    await tester.pumpAndSettle();
    expect(innerRadius(), closeTo(27.0, 0.01));
    expect(outerRadius(), closeTo(31.0, 0.01));
  });

  testWidgets(
    'universe selector avoids overlapping labels at midpoint and catches mid-flight grabs without teleporting',
    (tester) async {
      await mount(tester);
      final music = find.widgetWithIcon(TextButton, Icons.music_note_rounded);
      final books = find.widgetWithIcon(TextButton, Icons.auto_stories_rounded);
      final indicator = find.byKey(const ValueKey('universe-indicator'));

      // Home list rows keep RepaintBoundary isolation so interior scroll skips repaints.
      final list = tester.widget<SliverFixedExtentList>(find.byType(SliverFixedExtentList).first);
      expect((list.delegate as SliverChildBuilderDelegate).addRepaintBoundaries, isTrue);

      // At midpoint between Music and Video (24 px drag), neither label should be visible.
      // The Music label is hit-testable at rest, so the midpoint check proves the fade
      // responds to the drag position instead of passing vacuously.
      expect(find.text('Music').hitTestable(), findsOneWidget);
      final midDrag = await tester.startGesture(tester.getCenter(music));
      await midDrag.moveBy(const Offset(24, 0));
      await tester.pump();
      for (final label in ['Music', 'Video']) {
        expect(find.text(label).hitTestable(), findsNothing);
      }
      await midDrag.cancel();
      await tester.pumpAndSettle();

      // Grabbing mid-flight while jumping Music -> Books must not teleport the indicator.
      // The first pump only starts the spring clock, so a second pump puts the pill
      // genuinely between slots before the grab.
      await tester.tap(books);
      await tester.pump(const Duration(milliseconds: 64));
      await tester.pump(const Duration(milliseconds: 64));
      final beforeGrab = tester.getRect(indicator).left;
      final grab = await tester.startGesture(tester.getCenter(books));
      // The grab must clear the 18 px system touch slop to win the drag arena; the
      // pill then tracks the finger one-to-one instead of jumping to a slot.
      await grab.moveBy(const Offset(-20, 0));
      await tester.pump();
      expect(tester.getRect(indicator).left, closeTo(beforeGrab - 20, .01));
      await grab.cancel();
      await tester.pumpAndSettle();
    },
  );

  testWidgets('cold-start track load enables the banner action on the first frame', (tester) async {
    final list = ValueNotifier<List<Track>>(const []);
    addTearDown(list.dispose);
    final played = <String>[];
    await tester.binding.setSurfaceSize(const Size(412, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: const [Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(412, 800),
            padding: EdgeInsets.only(top: 44, bottom: 24),
            devicePixelRatio: 3,
          ),
          child: ValueListenableBuilder<List<Track>>(
            valueListenable: list,
            builder: (_, current, _) => CompactShell(
              tracks: current,
              current: null,
              playing: false,
              play: (track) =>
                  () => played.add(track.id),
              favorite: (_) => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Listen'), findsNothing);

    list.value = tracks.take(10).toList();
    await tester.pump();
    final listen = find.text('Listen');
    expect(listen.hitTestable(), findsOneWidget);
    await tester.tap(listen);
    expect(played, [tracks.first.id]);
  });
}

Finder _feedScroller() =>
    find.byWidgetPredicate((w) => w is CustomScrollView && w.scrollDirection == Axis.vertical);

bool? _selected(WidgetTester tester, Finder button) {
  final target = tester.widget<TextButton>(button);
  final wrapper = find.byWidgetPredicate((widget) => widget is Semantics && widget.child == target);
  return tester.widget<Semantics>(wrapper).properties.selected;
}
