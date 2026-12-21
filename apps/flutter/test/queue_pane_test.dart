import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/cover.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/player/queue_pane.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/edge_tuck.dart';
import 'package:vehicoule/ui/press.dart';

import 'player_test_support.dart';

const _portrait = Size(400, 890);
const _padding = EdgeInsets.only(top: 44, bottom: 24);

Future<({int Function() plays})> _mountSheet(
  WidgetTester t, {
  required List<Track> tracks,
  bool french = false,
  double textScale = 1.0,
  double? lineHeight,
}) async {
  await t.binding.setSurfaceSize(_portrait);
  addTearDown(() => t.binding.setSurfaceSize(null));
  await loadPlayerFonts(t);

  final current = ValueNotifier<Track>(tracks.first);
  addTearDown(current.dispose);
  final progress = ValueNotifier<Position?>(
    Position(positionMs: 17400, durationMs: 45000, advancing: false, loadId: 1),
  );
  addTearDown(progress.dispose);
  var playCount = 0;

  await t.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(french ? Brightness.dark : Brightness.light),
      locale: Locale(french ? 'fr' : 'en'),
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data:
            MediaQueryData(
              disableAnimations: false,
              size: _portrait,
              padding: _padding,
              devicePixelRatio: 1,
              textScaler: TextScaler.linear(textScale),
            ).applyTextStyleOverrides(
              lineHeightScaleFactorOverride: lineHeight,
              letterSpacingOverride: null,
              wordSpacingOverride: null,
              paragraphSpacingOverride: null,
            ),
        child: ValueListenableBuilder<Track>(
          valueListenable: current,
          builder: (_, track, _) => PlayerSheet(
            tracks: tracks,
            showDetails: true,
            current: track,
            playing: false,
            play: (next) => () {
              playCount++;
              current.value = next;
            },
            favorite: (_) => () {},
            progress: progress,
            onToggle: () {},
            onLike: () {},
          ),
        ),
      ),
    ),
  );
  await t.pump();
  return (plays: () => playCount);
}

Future<void> _expandQueue(WidgetTester t) async {
  await t.tap(find.bySemanticsLabel('Open player'));
  await settleSheet(t);
  await t.tap(find.bySemanticsLabel('Up next'));
  await settleSheet(t);
}

void main() {
  testWidgets('expanded queue tucks each card without its gap using the sheet scroll position', (
    t,
  ) async {
    final catalog = sheetTracks(count: 6);
    await _mountSheet(t, tracks: catalog);
    await _expandQueue(t);
    final pane = find.byType(QueuePane);
    final queue = t.widget<QueuePane>(pane);
    expect(queue.f.q, 1);
    final list = find.descendant(of: pane, matching: find.byType(ListView));
    final viewport = FeedViewport.maybeOf(t.element(list))!;
    final scroll = queue.controller.queueScroll;
    expect(viewport.scroll, same(scroll));
    expect(viewport.height, t.getSize(list).height);
    expect(viewport.header, 0);
    for (final (i, track) in catalog.skip(1).indexed) {
      final title = find.descendant(of: list, matching: find.text(track.title));
      final row = find.ancestor(of: title, matching: find.byType(EdgeTuck));
      final edge = t.renderObject<RenderEdgeTuck>(row);
      expect(edge.scroll, same(scroll));
      expect(edge.position, same(scroll.position));
      expect(edge.kind, EdgeKind.row);
      expect(edge.radius, AppRadius.card);
      expect(edge.header, 0);
      expect(edge.paintEffects, isTrue);
      expect(edge.first, i == 0);
      expect(edge.last, i == catalog.length - 2);
      final card = find.ancestor(of: title, matching: find.byType(Material)).first;
      expect(t.getRect(row), t.getRect(card));
    }
  });

  testWidgets('a middle queue card morphs and fades at both edges without hidden taps', (t) async {
    final catalog = [
      ...sheetTracks(),
      for (var i = 0; i < 4; i++)
        Track(id: 'extra$i', title: 'Extra $i', artist: 'Artist', liked: false),
    ];
    final state = await _mountSheet(t, tracks: catalog);
    await _expandQueue(t);
    final pane = find.byType(QueuePane);
    final scroll = t.widget<QueuePane>(pane).controller.queueScroll;
    final list = find.descendant(of: pane, matching: find.byType(ListView));
    final bounds = t.getRect(list);
    Finder title(int index) =>
        find.descendant(of: list, matching: find.text(catalog[index + 1].title));
    Finder row(int index) => find.ancestor(of: title(index), matching: find.byType(EdgeTuck));
    List<Layer> layers(Finder card) {
      final boundary = find.ancestor(of: card, matching: find.byType(RepaintBoundary)).first;
      final layers = t.renderObject(boundary).debugLayer!.depthFirstIterateChildren();
      expect(layers.whereType<ClipPathLayer>(), isEmpty);
      return layers;
    }

    Future<void> alignTop(Finder card, double y) async {
      scroll.jumpTo(scroll.offset + t.getTopLeft(card).dy - y);
      await t.pumpAndSettle();
      expect(t.getTopLeft(card).dy, closeTo(y, .01));
    }

    final middle = row(4);
    final height = t.getSize(middle).height;
    expect(layers(row(0)).whereType<ClipRSuperellipseLayer>(), isEmpty);
    expect(layers(middle).whereType<ClipRSuperellipseLayer>(), isEmpty);

    await alignTop(middle, bounds.top + 32);
    final morph = layers(middle).whereType<ClipRSuperellipseLayer>().single;
    expect(morph.clipRSuperellipse!.tlRadiusX, greaterThan(AppRadius.groupInner));
    expect(morph.clipRSuperellipse!.tlRadiusX, lessThan(AppRadius.card));
    await alignTop(middle, bounds.top);
    final shape = layers(middle).whereType<ClipRSuperellipseLayer>().single.clipRSuperellipse!;
    expect(shape.tlRadiusX, AppRadius.card);
    expect(shape.trRadiusX, AppRadius.card);
    expect(shape.blRadiusX, AppRadius.groupInner);
    expect(shape.height, height);

    for (final (index, top) in [(4, true), (7, false)]) {
      final card = row(index);
      double y(double visible) => top ? bounds.top + visible - height : bounds.bottom - visible;
      await alignTop(card, y(30));
      final faded = layers(card);
      final clip = faded.whereType<ClipRSuperellipseLayer>().single.clipRSuperellipse!;
      expect(clip.height, 30);
      expect(top ? clip.tlRadiusX : clip.blRadiusX, AppRadius.card);
      expect(faded.whereType<OpacityLayer>().any((l) => l.alpha! > 0 && l.alpha! < 255), isTrue);
      final point = Offset(bounds.center.dx, top ? bounds.top + 6 : bounds.bottom - 6);
      final edge = t.renderObject<RenderEdgeTuck>(card);
      expect(Focus.of(t.element(title(index))).canRequestFocus, isTrue);
      expect(t.hitTestOnBinding(point).path.any((entry) => entry.target == edge), isTrue);
      await alignTop(card, y(12));
      expect(Focus.of(t.element(title(index))).canRequestFocus, isFalse);
      expect(t.hitTestOnBinding(point).path.any((entry) => entry.target == edge), isFalse);
      await t.tapAt(point);
      await settleSheet(t);
      expect(state.plays(), 0);
    }
  });

  testWidgets('sheet motion reuses queue delegates and defers the invisible list', (t) async {
    final catalog = sheetTracks();
    await _mountSheet(t, tracks: catalog);
    final queue = find.byKey(const ValueKey('queue-layer'));
    final list = find.descendant(of: queue, matching: find.byType(ListView));
    final drag = await t.startGesture(t.getCenter(find.bySemanticsLabel('Open player')));
    await drag.moveBy(const Offset(0, -30));
    await drag.moveBy(const Offset(0, -60));
    await t.pump();
    expect(queue, findsNothing);
    await drag.moveBy(const Offset(0, -350));
    await t.pump();
    final initial = t.widget<ListView>(list);
    for (final dy in [-20.0, -30.0, 40.0]) {
      await drag.moveBy(Offset(0, dy));
      await t.pump();
      expect(t.widget<ListView>(list).childrenDelegate, same(initial.childrenDelegate));
    }
    await drag.up();
    await settleSheet(t);
    await t.tap(find.bySemanticsLabel('Up next'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    final expanded = t.widget<ListView>(list);
    final first = find.descendant(of: list, matching: find.text(catalog[1].title));
    final title = t.widget<Text>(first);
    await t.pump(const Duration(milliseconds: 32));
    expect(t.widget<ListView>(list), same(expanded));
    expect(t.widget<Text>(first), same(title));
    await settleSheet(t);
    final row = t.getSemantics(first).getSemanticsData();
    expect(row.flagsCollection.isButton, isTrue);
    expect(row.hasAction(SemanticsAction.tap), isTrue);
  });

  testWidgets('queue thumbnails follow outer corners and only inner seams add a gap', (t) async {
    final catalog = sheetTracks(count: 3);
    await _mountSheet(t, tracks: catalog);
    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);
    final list = find.byType(ListView).last;
    final covers = find.descendant(of: list, matching: find.byType(Cover));
    void check(int index, BorderRadius radius, double gap) {
      final cover = covers.at(index);
      final clip = find.ancestor(of: cover, matching: find.byType(ClipRSuperellipse)).first;
      expect(t.widget<ClipRSuperellipse>(clip).borderRadius, radius);
      final card = find.ancestor(of: cover, matching: find.byType(Material)).first;
      final row = find.ancestor(of: card, matching: find.byType(Padding)).first;
      expect(t.getSize(row).height - t.getSize(card).height, closeTo(gap, .01));
    }

    const inner = Radius.circular(8);
    const outer = Radius.circular(16);
    const top = BorderRadius.only(
      topLeft: outer,
      topRight: inner,
      bottomLeft: inner,
      bottomRight: inner,
    );
    const bottom = BorderRadius.only(
      topLeft: inner,
      topRight: inner,
      bottomLeft: outer,
      bottomRight: inner,
    );
    check(0, top, 2);
    check(1, bottom, 0);
    await t.tap(find.bySemanticsLabel('Up next'));
    await settleSheet(t);
    check(0, top, 2);
    check(1, bottom, 0);
  });

  testWidgets('one track blocks a queue drag but still allows explicit lyrics', (t) async {
    await _mountSheet(t, tracks: sheetTracks(count: 1));
    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);
    final collapse = find.byTooltip('Collapse');
    final start = t.getCenter(collapse);
    final finger = await t.startGesture(const Offset(200, 400));
    await finger.moveBy(const Offset(0, -30));
    await finger.moveBy(const Offset(0, -300));
    await t.pump();
    expect(t.getCenter(collapse), start);
    await finger.up();
    await settleSheet(t);
    expect(t.getCenter(collapse), start);
    expect(find.byKey(const ValueKey('queue-layer')), findsNothing);
    await t.tap(find.text('Lyrics'));
    await settleSheet(t);
    expect(find.byKey(const ValueKey('lyrics-scroll')), findsOneWidget);
    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(t.getCenter(collapse), start);
  });

  for (final (french, textScale, lineHeight) in [(false, 1.0, null), (true, 1.45, 1.65)]) {
    testWidgets('Resting portrait queue keeps 2 dp gap and >= 48 dp visible opener '
        '(french=$french, scale=$textScale)', (t) async {
      final catalog = sheetTracks();
      await _mountSheet(
        t,
        tracks: catalog,
        french: french,
        textScale: textScale,
        lineHeight: lineHeight,
      );

      await t.tap(find.bySemanticsLabel(french ? 'Ouvrir le lecteur' : 'Open player'));
      await settleSheet(t);

      final label = french ? 'À suivre' : 'Up next';
      expect(find.text(label), findsNothing);
      expect(find.semantics.byLabel(label), findsOneWidget);

      final list = find.byType(ListView).last;
      final firstTitle = find.descendant(of: list, matching: find.text(catalog[1].title));
      final secondTitle = find.descendant(of: list, matching: find.text(catalog[2].title));
      final firstCard = find.ancestor(of: firstTitle, matching: find.byType(Material)).first;
      final secondCard = find.ancestor(of: secondTitle, matching: find.byType(Material)).first;

      expect(t.widget<QueuePane>(find.byType(QueuePane)).f.q, 0);
      expect(find.ancestor(of: firstCard, matching: find.byType(EdgeTuck)), findsOneWidget);
      expect(find.ancestor(of: secondCard, matching: find.byType(EdgeTuck)), findsNothing);
      final gap = t.getRect(secondCard).top - t.getRect(firstCard).bottom;
      expect(gap, closeTo(2.0, 0.5));

      final insets = Rect.fromLTRB(
        0,
        _padding.top,
        _portrait.width,
        _portrait.height - _padding.bottom,
      );
      final listRect = t.getRect(list);
      final cardRect = t.getRect(secondCard);
      final visible = cardRect.intersect(listRect.intersect(insets));
      expect(visible.height, greaterThanOrEqualTo(48.0));
      expect(cardRect.bottom, greaterThan(listRect.bottom));
    });
  }

  testWidgets('Peeking opener keeps one stable G2-clipped InkWell across drag and reversal', (
    t,
  ) async {
    final catalog = sheetTracks();
    final state = await _mountSheet(t, tracks: catalog);
    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);

    final list = find.byType(ListView).last;
    final secondTitle = find.descendant(of: list, matching: find.text(catalog[2].title));
    final openerCard = find.ancestor(of: secondTitle, matching: find.byType(Material)).first;
    final openerInkWell = find.ancestor(of: secondTitle, matching: find.byType(InkWell)).first;

    // Single Material card and single InkWell wrap the preview title inside the list.
    expect(
      find.descendant(
        of: list,
        matching: find.ancestor(of: secondTitle, matching: find.byType(Material)),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: list,
        matching: find.ancestor(of: secondTitle, matching: find.byType(InkWell)),
      ),
      findsOneWidget,
    );
    final material = t.widget<Material>(openerCard);
    final inkWell = t.widget<InkWell>(openerInkWell);
    expect(material.color, playerTheme(Brightness.light).colorScheme.surface);
    expect(material.clipBehavior, Clip.antiAlias);
    expect(material.shape, isA<RoundedSuperellipseBorder>());
    expect(inkWell.customBorder, equals(material.shape));
    expect(inkWell.canRequestFocus, isTrue);
    expect(
      find.descendant(of: openerCard, matching: find.byType(ExpressiveIconButton)),
      findsNothing,
    );
    expect(find.semantics.byLabel('Up next'), findsOneWidget);

    // Starting a sheet drag toggles rowsReady to false without unmounting the InkWell,
    // while temporarily excluding semantics and keyboard focus.
    final openerElement = t.element(openerInkWell);
    final drag = await t.startGesture(t.getCenter(find.byKey(const ValueKey('sheet-artwork'))));
    await drag.moveBy(const Offset(0, -24));
    await t.pump();
    expect(openerElement.mounted, isTrue);
    expect(t.widget<InkWell>(openerInkWell).canRequestFocus, isFalse);
    expect(find.semantics.byLabel('Up next'), findsNothing);
    await drag.cancel();
    await settleSheet(t);
    expect(openerElement.mounted, isTrue);
    expect(t.widget<InkWell>(openerInkWell).canRequestFocus, isTrue);
    expect(find.semantics.byLabel('Up next'), findsOneWidget);

    // Open the queue, begin collapsing it, and verify that during reversal (exposeOpener == false)
    // semantics/focus are excluded yet tapping the visual peek still reopens the queue.
    await t.tapAt(t.getCenter(secondTitle));
    await settleSheet(t);
    expect(t.getBottomLeft(list).dy, _portrait.height);
    expect(state.plays(), 0);

    await t.tap(find.byTooltip('Collapse'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 180));
    final reversalInkWell = find.ancestor(of: secondTitle, matching: find.byType(InkWell)).first;
    expect(t.widget<InkWell>(reversalInkWell).canRequestFocus, isFalse);
    expect(find.semantics.byLabel('Up next'), findsNothing);

    await t.tapAt(t.getCenter(secondTitle));
    await settleSheet(t);
    expect(t.getBottomLeft(list).dy, _portrait.height);
    expect(state.plays(), 0);
  });

  testWidgets('Option 1 keeps Up next heading visible when remaining == 1', (t) async {
    await _mountSheet(t, tracks: sheetTracks(count: 2));
    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);
    expect(find.text('Up next'), findsOneWidget);
    expect(find.semantics.byLabel('Up next'), findsOneWidget);
  });

  for (final (trackCount, expectedBottomRadius) in [(3, 24.0), (5, 10.0)]) {
    testWidgets('Option 1 peeking opener uses ${expectedBottomRadius.toInt()} dp bottom radius '
        'when remaining == ${trackCount - 1}', (t) async {
      final tracks = sheetTracks(count: trackCount);
      await _mountSheet(t, tracks: tracks);
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);

      expect(find.text('Up next'), findsNothing);
      final list = find.byType(ListView).last;
      final secondTitle = find.descendant(of: list, matching: find.text(tracks[2].title));
      final openerCard = find.ancestor(of: secondTitle, matching: find.byType(Material)).first;
      final openerInkWell = find.ancestor(of: secondTitle, matching: find.byType(InkWell)).first;
      final shape = t.widget<Material>(openerCard).shape as RoundedSuperellipseBorder;
      expect(
        shape.borderRadius,
        BorderRadius.vertical(
          top: const Radius.circular(10),
          bottom: Radius.circular(expectedBottomRadius),
        ),
      );
      expect(t.widget<InkWell>(openerInkWell).customBorder, equals(shape));
    });
  }

  testWidgets(
    'real queue renders entries with stable keys, overflow actions, and clear button without overlap',
    (t) async {
      await t.binding.setSurfaceSize(_portrait);
      addTearDown(() => t.binding.setSurfaceSize(null));
      await loadPlayerFonts(t);

      final tracks = sheetTracks(count: 4);
      final entries = [
        QueueEntry(entryId: 100, track: tracks[0]),
        QueueEntry(entryId: 101, track: tracks[1]),
        QueueEntry(entryId: 102, track: tracks[2]),
        QueueEntry(entryId: 103, track: tracks[1]), // duplicate track ID with distinct entryId
      ];
      final queue = QueueSnapshot(
        version: 7,
        currentIndex: 0,
        currentEntryId: 100,
        entries: entries,
      );
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 12000, durationMs: 45000, advancing: false, loadId: 1),
      );
      addTearDown(progress.dispose);

      final log = <String>[];
      await t.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: const MediaQueryData(size: _portrait, padding: _padding, devicePixelRatio: 1),
            child: PlayerSheet(
              tracks: tracks,
              current: tracks[0],
              playing: true,
              play: (_) => () {},
              favorite: (_) => () {},
              progress: progress,
              onToggle: () {},
              onLike: () {},
              queue: queue,
              repeatMode: PlaybackRepeatMode.off,
              shuffle: false,
              onNext: () => log.add('next'),
              onPrevious: () => log.add('previous'),
              onToggleShuffle: () => log.add('shuffle'),
              onCycleRepeat: () => log.add('repeat'),
              jumpToEntry: (e) =>
                  () => log.add('jump:${e.entryId}'),
              removeEntry: (e) =>
                  () => log.add('remove:${e.entryId}'),
              moveEntry: (e, to) =>
                  () => log.add('move:${e.entryId}->$to'),
              onClearQueue: () => log.add('clear'),
              favoriteQueueEntry: (e) =>
                  () => log.add('fav:${e.entryId}'),
            ),
          ),
        ),
      );
      await t.pump();
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);

      // Clear queue button is hidden while resting (f.q == 0).
      expect(find.byTooltip('Clear queue'), findsNothing);
      // Overflow actions are hidden while resting.
      expect(find.byTooltip('Queue actions'), findsNothing);

      // Expand queue.
      await t.tap(find.bySemanticsLabel('Up next'));
      await settleSheet(t);

      // Distinct entryIds render both duplicate track rows cleanly.
      expect(find.byKey(const ValueKey<Object>(101)), findsOneWidget);
      expect(find.byKey(const ValueKey<Object>(102)), findsOneWidget);
      expect(find.byKey(const ValueKey<Object>(103)), findsOneWidget);

      // Clear queue button is visible and does not overlap Shuffle or Repeat.
      final clearFinder = find.byTooltip('Clear queue');
      final shuffleFinder = find.byTooltip('Shuffle');
      expect(clearFinder, findsOneWidget);
      expect(t.getRect(clearFinder).overlaps(t.getRect(shuffleFinder)), isFalse);
      await t.tap(clearFinder);
      await t.pump();
      expect(log, ['clear']);

      // Tapping an entry jumps to that entryId (not the catalog play callback).
      await t.tap(find.byKey(const ValueKey<Object>(103)));
      await t.pump();
      expect(log, ['clear', 'jump:103']);

      // First upcoming row (entry 101) has Move down + Remove (no Move up).
      final firstMenu = find.descendant(
        of: find.byKey(const ValueKey<Object>(101)),
        matching: find.byTooltip('Queue actions'),
      );
      await t.tap(firstMenu);
      await t.pumpAndSettle();
      expect(find.text('Move up'), findsNothing);
      expect(find.text('Move down'), findsOneWidget);
      expect(find.text('Remove from queue'), findsOneWidget);
      await t.tap(find.text('Move down'));
      await t.pumpAndSettle();
      expect(log.last, 'move:101->2');

      // Last upcoming row (entry 103) has Move up + Remove (no Move down).
      final lastMenu = find.descendant(
        of: find.byKey(const ValueKey<Object>(103)),
        matching: find.byTooltip('Queue actions'),
      );
      await t.tap(lastMenu);
      await t.pumpAndSettle();
      expect(find.text('Move up'), findsOneWidget);
      expect(find.text('Move down'), findsNothing);
      await t.tap(find.text('Remove from queue'));
      await t.pumpAndSettle();
      expect(log.last, 'remove:103');
    },
  );

  testWidgets(
    'real queue disables Next on last track when repeat is off, enables when repeat is all',
    (t) async {
      await t.binding.setSurfaceSize(_portrait);
      addTearDown(() => t.binding.setSurfaceSize(null));
      await loadPlayerFonts(t);

      final tracks = sheetTracks(count: 2);
      final queue = QueueSnapshot(
        version: 3,
        currentIndex: 1,
        currentEntryId: 202,
        entries: [
          QueueEntry(entryId: 201, track: tracks[0]),
          QueueEntry(entryId: 202, track: tracks[1]),
        ],
      );
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 12000, durationMs: 45000, advancing: false, loadId: 1),
      );
      addTearDown(progress.dispose);
      final repeat = ValueNotifier<PlaybackRepeatMode>(PlaybackRepeatMode.off);
      addTearDown(repeat.dispose);
      var nextTaps = 0;

      await t.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: const MediaQueryData(size: _portrait, padding: _padding, devicePixelRatio: 1),
            child: ValueListenableBuilder<PlaybackRepeatMode>(
              valueListenable: repeat,
              builder: (_, mode, _) => PlayerSheet(
                tracks: tracks,
                current: tracks[1],
                playing: true,
                play: (_) => () {},
                favorite: (_) => () {},
                progress: progress,
                onToggle: () {},
                onLike: () {},
                queue: queue,
                repeatMode: mode,
                shuffle: false,
                onNext: () => nextTaps++,
                onPrevious: () {},
                onToggleShuffle: () {},
                onCycleRepeat: () {},
              ),
            ),
          ),
        ),
      );
      await t.pump();
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);

      await t.tap(find.byTooltip('Next'));
      await t.pump();
      expect(nextTaps, 0);

      repeat.value = PlaybackRepeatMode.all;
      await t.pump();
      await t.tap(find.byTooltip('Next'));
      await t.pump();
      expect(nextTaps, 1);
    },
  );

  testWidgets('single-entry real queue enables Next when repeat is all', (t) async {
    await t.binding.setSurfaceSize(_portrait);
    addTearDown(() => t.binding.setSurfaceSize(null));
    await loadPlayerFonts(t);

    final tracks = sheetTracks(count: 1);
    final queue = QueueSnapshot(
      version: 1,
      currentIndex: 0,
      currentEntryId: 301,
      entries: [QueueEntry(entryId: 301, track: tracks[0])],
    );
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 5000, durationMs: 45000, advancing: false, loadId: 1),
    );
    addTearDown(progress.dispose);
    var nextTaps = 0;

    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: playerTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('fr')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: MediaQuery(
          data: const MediaQueryData(size: _portrait, padding: _padding, devicePixelRatio: 1),
          child: PlayerSheet(
            tracks: tracks,
            current: tracks[0],
            playing: true,
            play: (_) => () {},
            favorite: (_) => () {},
            progress: progress,
            onToggle: () {},
            onLike: () {},
            queue: queue,
            repeatMode: PlaybackRepeatMode.all,
            shuffle: false,
            onNext: () => nextTaps++,
            onPrevious: () {},
            onToggleShuffle: () {},
            onCycleRepeat: () {},
          ),
        ),
      ),
    );
    await t.pump();
    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);

    await t.tap(find.byTooltip('Next'));
    await t.pump();
    expect(nextTaps, 1);
  });

  for (final (label, size, french, scale) in [
    ('compact FR dark 1.45x', const Size(360, 640), true, 1.45),
    ('split landscape FR dark', const Size(800, 360), true, 1.0),
  ]) {
    testWidgets('expanded real queue Clear action and overflow menu stay clear on $label', (
      t,
    ) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      await loadPlayerFonts(t);

      final tracks = sheetTracks(count: 3);
      final queue = QueueSnapshot(
        version: 4,
        currentIndex: 0,
        currentEntryId: 400,
        entries: [
          QueueEntry(entryId: 400, track: tracks[0]),
          QueueEntry(entryId: 401, track: tracks[1]),
          QueueEntry(entryId: 402, track: tracks[2]),
        ],
      );
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 12000, durationMs: 45000, advancing: false, loadId: 1),
      );
      addTearDown(progress.dispose);
      var cleared = 0;

      await t.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(Brightness.dark),
          locale: Locale(french ? 'fr' : 'en'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: const EdgeInsets.only(top: 24, bottom: 16),
              devicePixelRatio: 1,
              textScaler: TextScaler.linear(scale),
            ),
            child: PlayerSheet(
              tracks: tracks,
              current: tracks[0],
              playing: true,
              play: (_) => () {},
              favorite: (_) => () {},
              progress: progress,
              onToggle: () {},
              onLike: () {},
              queue: queue,
              repeatMode: PlaybackRepeatMode.off,
              shuffle: false,
              onNext: () {},
              onPrevious: () {},
              onToggleShuffle: () {},
              onCycleRepeat: () {},
              jumpToEntry: (_) => () {},
              removeEntry: (_) => () {},
              moveEntry: (_, _) => () {},
              onClearQueue: () => cleared++,
              favoriteQueueEntry: (_) => () {},
            ),
          ),
        ),
      );
      await t.pump();
      await t.tap(find.bySemanticsLabel('Ouvrir le lecteur'));
      await settleSheet(t);
      await t.tap(find.bySemanticsLabel('À suivre'));
      await settleSheet(t);

      final clear = find.byTooltip('Vider la file');
      expect(clear, findsOneWidget);
      final heading = find.text('À suivre');
      if (heading.evaluate().isNotEmpty) {
        expect(t.getRect(clear).overlaps(t.getRect(heading)), isFalse);
      }
      await t.tap(clear);
      await t.pump();
      expect(cleared, 1);

      expect(find.byTooltip('Actions de la file'), findsWidgets);
    });
  }
}
