import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

Future<void> _mount(
  WidgetTester tester, {
  required Size size,
  required double scale,
  required bool fr,
  String? firstTitle,
  List<Track>? tracks,
  bool spacing = false,
  bool playing = false,
  int currentIndex = 5,
  bool reduceMotion = true,
  ValueNotifier<String?>? message,
  ValueNotifier<Widget?>? miniPlayer,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  final list = tracks ?? playerTracks(firstTitle: firstTitle);
  Widget shell() => CompactShell(
    tracks: list,
    current: list[currentIndex],
    playing: playing,
    play: (_) => () {},
    favorite: (_) => () {},
    message: message?.value,
    miniPlayer: miniPlayer?.value,
  );
  final changes = <Listenable>[?message, ?miniPlayer];
  final content = changes.isEmpty
      ? shell()
      : ListenableBuilder(
          listenable: Listenable.merge(changes),
          builder: (context, child) => shell(),
        );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.light),
      locale: Locale(fr ? 'fr' : 'en'),
      supportedLocales: const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(
          disableAnimations: reduceMotion,
          lineHeightScaleFactorOverride: spacing ? 1.65 : null,
          letterSpacingOverride: spacing ? 2 : null,
          boldText: spacing,
          textScaler: TextScaler.linear(scale),
          size: size,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          devicePixelRatio: 3,
        ),
        child: DefaultAssetBundle(bundle: ArtworkBundle(), child: content),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 450));
}

Finder _feedScroller() =>
    find.byWidgetPredicate((w) => w is CustomScrollView && w.scrollDirection == Axis.vertical);

ScrollController _scrollOf(WidgetTester tester) =>
    tester.widget<CustomScrollView>(_feedScroller()).controller!;

double _viewportHeight(WidgetTester tester) => tester.getSize(_feedScroller()).height;

double _header() => 44 + 6 + 65;

/// Mounts the playing shell with its last row 26 dp above the bottom edge and
/// returns the scroll controller, viewport height and resulting offset.
Future<(ScrollController, double, double)> _mountLastRowVisible(
  WidgetTester tester, {
  ValueNotifier<String?>? message,
  ValueNotifier<Widget?>? miniPlayer,
}) async {
  await _mount(
    tester,
    size: const Size(400, 890),
    scale: 1.0,
    fr: true,
    playing: true,
    currentIndex: 8,
    reduceMotion: false,
    message: message,
    miniPlayer: miniPlayer,
  );
  final scroll = _scrollOf(tester);
  final viewport = _viewportHeight(tester);
  scroll.jumpTo(scroll.position.maxScrollExtent);
  await tester.pump();
  final row = find.ancestor(of: find.text('Low Light'), matching: find.byType(ListTile));
  final offset = scroll.offset + tester.getTopLeft(row).dy - (viewport - 26);
  expect(offset, inInclusiveRange(0, scroll.position.maxScrollExtent));
  scroll.jumpTo(offset);
  await tester.pump();
  expect(tester.binding.transientCallbackCount, greaterThan(0));
  return (scroll, viewport, offset);
}

Future<void> _scrollToTop(WidgetTester tester, ScrollController scroll) async {
  scroll.jumpTo(0);
  await tester.pump();
  await tester.pump();
  expect(tester.binding.transientCallbackCount, 0);
}

Rect _leftGroup(WidgetTester tester) {
  final first = tester.getRect(find.widgetWithIcon(TextButton, Icons.music_note_rounded));
  final last = tester.getRect(find.widgetWithIcon(TextButton, Icons.auto_stories_rounded));
  return Rect.fromLTRB(first.left - 3, first.top - 3, last.right + 3, last.bottom + 3);
}

Rect _rightGroup(WidgetTester tester, bool fr) {
  Rect button(String tooltip) =>
      tester.getRect(find.ancestor(of: find.byTooltip(tooltip), matching: find.byType(IconButton)));
  final first = button(fr ? 'Rechercher' : 'Search');
  final last = button(fr ? 'Réglages' : 'Settings');
  return Rect.fromLTRB(first.left - 3, first.top - 3, last.right + 3, last.bottom + 3);
}

double _headerGap(WidgetTester tester, bool fr) =>
    _rightGroup(tester, fr).left - _leftGroup(tester).right;

TextPainter _requiredPainter(RenderParagraph paragraph) => TextPainter(
  text: paragraph.text,
  textDirection: TextDirection.ltr,
  textScaler: paragraph.textScaler,
  maxLines: 2,
  ellipsis: '…',
)..layout(maxWidth: paragraph.size.width);

void _expectRect(Rect actual, Rect expected) {
  expect(actual.left, closeTo(expected.left, .1));
  expect(actual.top, closeTo(expected.top, .1));
  expect(actual.right, closeTo(expected.right, .1));
  expect(actual.bottom, closeTo(expected.bottom, .1));
}

void main() {
  testWidgets('Home respects accessibility spacing when reserving title height', (t) async {
    const title = 'Quand la nuit descend';
    await _mount(
      t,
      size: const Size(400, 890),
      scale: 1,
      fr: true,
      firstTitle: title,
      spacing: true,
    );
    final paragraph = t.renderObject<RenderParagraph>(find.text(title).first);
    final required = _requiredPainter(paragraph);
    addTearDown(required.dispose);
    expect(paragraph.size.height, greaterThanOrEqualTo(required.height - .01));
    expect(t.takeException(), isNull);
  });

  for (final (size, scale, fr, title) in [
    (const Size(400, 890), 1.0, true, 'Quand la nuit descend'),
    (const Size(412, 890), 1.2, false, 'When the night falls'),
    (const Size(390, 812), 2.0, true, 'Quand la nuit descend'),
    (const Size(280, 640), 2.0, true, 'Sillage'),
  ]) {
    testWidgets('Home title reserves measured height at $size x$scale $title', (tester) async {
      await _mount(tester, size: size, scale: scale, fr: fr, firstTitle: title);
      final paragraph = tester.renderObject<RenderParagraph>(find.text(title).first);
      final required = _requiredPainter(paragraph);
      expect(
        paragraph.size.height,
        greaterThanOrEqualTo(required.height - .01),
        reason: 'title box ${paragraph.size} clips ${required.height}',
      );
      expect(required.computeLineMetrics().length, greaterThan(1));
      required.dispose();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('One-line Home keeps the standard layout', (tester) async {
    await _mount(tester, size: const Size(400, 890), scale: 1.0, fr: true, firstTitle: 'Sillage');
    final title = tester.renderObject<RenderParagraph>(find.text('Sillage').first);
    final required = _requiredPainter(title);
    expect(required.computeLineMetrics().length, 1);
    required.dispose();
    _expectRect(
      tester.getRect(find.text('Sillage').first),
      const Rect.fromLTRB(22, 177, 194.5, 244),
    );
    _expectRect(
      tester.getRect(find.text('Lina Mora').first),
      const Rect.fromLTRB(22, 244, 100.3, 264),
    );
    expect(tester.getRect(find.text('En boucle').first).top, 320);
    expect(tester.getRect(find.byType(ListTile).first).top, 360);
    _expectRect(
      tester.getRect(find.widgetWithIcon(TextButton, Icons.music_note_rounded)),
      const Rect.fromLTRB(17, 53, 129, 101),
    );
    _expectRect(tester.getRect(find.text('Musique').first), const Rect.fromLTRB(56, 69, 116, 85));
    expect(_headerGap(tester, true), closeTo(56, .01));
  });

  testWidgets('Header label expands and stays unscaled at 120% French', (tester) async {
    await _mount(tester, size: const Size(400, 890), scale: 1.2, fr: true, firstTitle: 'Sillage');
    final label = find.text('Musique').first;
    final natural = tester.renderObject<RenderParagraph>(label).size;
    final rendered = tester.getRect(label);
    expect(rendered.width, closeTo(natural.width, .01));
    expect(rendered.height, closeTo(natural.height, .01));
    final button = tester.getRect(find.widgetWithIcon(TextButton, Icons.music_note_rounded));
    expect(button.width, closeTo(48 + (natural.width + 4).ceil(), .01));
    expect(_headerGap(tester, true), greaterThanOrEqualTo(16));
    expect(tester.takeException(), isNull);
  });

  for (final (size, scale, fr, title, shown) in [
    (const Size(400, 890), 1.0, false, 'Sillage', true),
    (const Size(440, 890), 1.0, true, 'Sillage', true),
    (const Size(360, 800), 1.2, true, 'Sillage', false),
    (const Size(390, 812), 2.0, true, 'Quand la nuit descend', false),
    (const Size(280, 640), 2.0, true, 'Sillage', false),
  ]) {
    testWidgets('Header label fit and spacing at $size x$scale fr=$fr', (tester) async {
      await _mount(tester, size: size, scale: scale, fr: fr, firstTitle: title);
      final name = fr ? 'Musique' : 'Music';
      if (shown) {
        final label = find.text(name).first;
        final natural = tester.renderObject<RenderParagraph>(label).size;
        final rendered = tester.getRect(label);
        expect(rendered.width, closeTo(natural.width, .01));
        expect(rendered.height, closeTo(natural.height, .01));
      } else {
        expect(find.text(name), findsNothing);
      }
      expect(_headerGap(tester, fr), greaterThanOrEqualTo(size.width < 300 ? 12 : 16));
      if (size.width < 300) {
        final scroll = _scrollOf(tester);
        scroll.jumpTo(math.min(200, scroll.position.maxScrollExtent));
        await tester.pump();
        expect(
          tester.getRect(find.byType(ListTile).first).left,
          closeTo(_leftGroup(tester).left, .01),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('English standard label keeps the 64 dp pill', (tester) async {
    await _mount(tester, size: const Size(400, 890), scale: 1.0, fr: false, firstTitle: 'Sillage');
    final label = find.text('Music').first;
    final natural = tester.renderObject<RenderParagraph>(label).size;
    final rendered = tester.getRect(label);
    expect(rendered.width, closeTo(natural.width, .01));
    expect(tester.getRect(find.widgetWithIcon(TextButton, Icons.music_note_rounded)).width, 112);
    expect(_headerGap(tester, false), closeTo(56, .01));
  });

  for (final (edge, index, title) in [('top', 1, 'Outside In'), ('bottom', 8, 'Low Light')]) {
    testWidgets('equalizer stops when its row fades out at the $edge edge', (tester) async {
      await _mount(
        tester,
        size: const Size(400, 890),
        scale: 1.0,
        fr: true,
        playing: true,
        currentIndex: index,
        reduceMotion: false,
      );
      final scroll = _scrollOf(tester);
      final viewport = _viewportHeight(tester);
      expect(tester.binding.transientCallbackCount, edge == 'top' ? greaterThan(0) : 0);
      if (edge == 'bottom') {
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pump();
      }
      final row = find.ancestor(of: find.text(title), matching: find.byType(ListTile));
      expect(row, findsOneWidget);
      final rowTop = scroll.offset + tester.getTopLeft(row).dy;
      final rowHeight = tester.getSize(row).height;
      // Tighter cutoff (16 dp): row stays crisp and active at 30 dp visible,
      // then stops painting and animating once tucked past 16 dp.
      final cut = math.min(16.0, rowHeight * .26);
      final stillVisibleTarget = edge == 'top' ? _header() + 30.0 - rowHeight : viewport - 30.0;
      scroll.jumpTo(rowTop - stillVisibleTarget);
      await tester.pump();
      await tester.pump();
      // At the top edge, 'Outside In' is also the active lead for Milo Jane in
      // the tonal Artistes shelf once it scrolls into the viewport.
      final expectedBefore = edge == 'top' ? 2 : 1;
      expect(tester.binding.transientCallbackCount, expectedBefore);

      final visible = cut - 4;
      final target = edge == 'top' ? _header() + visible - rowHeight : viewport - visible;
      final offset = rowTop - target;
      expect(offset, inInclusiveRange(0, scroll.position.maxScrollExtent));
      scroll.jumpTo(offset);
      await tester.pump();
      await tester.pump();
      expect(tester.getTopLeft(row).dy, closeTo(target, .01));
      expect(tester.binding.transientCallbackCount, expectedBefore - 1);
    });
  }

  testWidgets('Quick picks equalizer wakes when scrolled into view and sleeps past the edge', (
    tester,
  ) async {
    final eleven = [
      ...playerTracks(),
      Track(
        id: 'extra',
        title: 'Extra',
        artist: 'Avril',
        liked: false,
        artworkAsset: 'sillage.jpg',
      ),
    ];
    await _mount(
      tester,
      size: const Size(240, 640),
      scale: 1.0,
      fr: true,
      tracks: eleven,
      playing: true,
      currentIndex: 8,
      reduceMotion: false,
    );
    final scroll = _scrollOf(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    await tester.pump();
    // Track 8 ('Low Light') is the third Quick pick card, clipped past the
    // horizontal edge cutoff until the shelf scrolls left.
    final shelf = find.byKey(const ValueKey('quick-picks-shelf'));
    expect(shelf, findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);

    await tester.drag(shelf, const Offset(-400, 0));
    await tester.pump();
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));

    await tester.drag(shelf, const Offset(400, 0));
    await tester.pump();
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('equalizer follows viewport height changes without scrolling', (tester) async {
    final message = ValueNotifier<String?>(null);
    addTearDown(message.dispose);
    final (scroll, viewport, offset) = await _mountLastRowVisible(tester, message: message);

    message.value = 'Track unavailable';
    await tester.pump();
    await tester.pump();
    expect(find.text('Track unavailable'), findsOneWidget);
    expect(_viewportHeight(tester), lessThan(viewport - 4));
    expect(scroll.offset, offset);
    expect(tester.binding.transientCallbackCount, 0);

    message.value = null;
    await tester.pump();
    await tester.pump();
    expect(_viewportHeight(tester), closeTo(viewport, .01));
    expect(scroll.offset, offset);
    expect(tester.binding.transientCallbackCount, greaterThan(0));

    await _scrollToTop(tester, scroll);
  });

  testWidgets('equalizer follows mini player viewport changes without scrolling', (tester) async {
    final miniPlayer = ValueNotifier<Widget?>(null);
    addTearDown(miniPlayer.dispose);
    final (scroll, viewport, offset) = await _mountLastRowVisible(tester, miniPlayer: miniPlayer);

    miniPlayer.value = const SizedBox(height: 78);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(_viewportHeight(tester), lessThan(viewport - 70));
    expect(scroll.offset, offset);
    expect(tester.binding.transientCallbackCount, 0);

    miniPlayer.value = null;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(_viewportHeight(tester), closeTo(viewport, .01));
    expect(scroll.offset, offset);
    expect(tester.binding.transientCallbackCount, greaterThan(0));

    await _scrollToTop(tester, scroll);
  });

  testWidgets('equalizer visibility follows a resize without scrolling', (tester) async {
    final (scroll, _, _) = await _mountLastRowVisible(tester);

    await tester.binding.setSurfaceSize(const Size(400, 850));
    await tester.pump();
    // A clipped row updates its native Focus descendants at the frame boundary.
    // Drain that one-shot layout callback without advancing the equalizer.
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);

    await tester.binding.setSurfaceSize(const Size(400, 890));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));

    await _scrollToTop(tester, scroll);
  });

  testWidgets('banner semantics follow its fades at zero opacity', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await _mount(tester, size: const Size(400, 890), scale: 1.0, fr: true);
      final scroll = _scrollOf(tester);
      expect(find.semantics.byLabel('Sillage'), findsOneWidget);
      expect(find.semantics.byLabel('Écouter'), findsOneWidget);

      // The title fades out at 76 px; the action is still visible and stays in semantics.
      scroll.jumpTo(130);
      await tester.pump();
      expect(find.semantics.byLabel('Sillage'), findsNothing);
      expect(find.semantics.byLabel('Écouter'), findsOneWidget);

      // Past the banner's zero-opacity point, nothing from the banner remains.
      scroll.jumpTo(200);
      await tester.pump();
      expect(find.semantics.byLabel('Sillage'), findsNothing);
      expect(find.semantics.byLabel('Écouter'), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('banner restores after window height growth snaps scroll via correctPixels()', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await _mount(tester, size: const Size(400, 890), scale: 1.0, fr: true);
      final scroll = _scrollOf(tester);

      scroll.jumpTo(220);
      await tester.pump();
      expect(find.semantics.byLabel('Sillage'), findsNothing);
      expect(find.semantics.byLabel('Écouter'), findsNothing);
      expect(find.text('Écouter').hitTestable(), findsNothing);

      // Grow the window so maxScrollExtent collapses to 0 and ScrollPosition
      // snaps pixels back to 0 via correctPixels() without scroll notifications.
      await tester.binding.setSurfaceSize(const Size(400, 2400));
      await tester.pump();
      await tester.pump();

      expect(scroll.offset, 0.0);
      expect(find.semantics.byLabel('Sillage'), findsOneWidget);
      expect(find.semantics.byLabel('Écouter'), findsOneWidget);
      expect(find.text('Écouter').hitTestable(), findsOneWidget);
      expect(Focus.of(tester.element(find.text('Écouter'))).canRequestFocus, isTrue);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('banner kicker wraps at 280dp 200% French without clipping', (tester) async {
    await _mount(tester, size: const Size(280, 640), scale: 2.0, fr: true, firstTitle: 'Sillage');
    final kicker = tester.renderObject<RenderParagraph>(find.text('DÉCOUVERTE DU JOUR').first);
    expect(kicker.maxLines, 2);
    expect(kicker.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  });
}
