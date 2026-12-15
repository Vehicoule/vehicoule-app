import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell.dart';
import 'package:vehicoule/theme.dart';

class Assets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => key.endsWith('.jpg')
      ? ByteData.sublistView(
          File('android/app/src/debug/assets/flutter_assets/$key').readAsBytesSync(),
        )
      : rootBundle.load(key);
}

List<Track> _tracks(String? firstTitle) {
  const data = [
    ('sillage', 'Sillage', 'Lina Mora'),
    ('outside', 'Outside In', 'Milo Jane'),
    ('mauve', 'Mauve', 'Romy Vale'),
    ('altitude', 'Altitude', 'Orée & Milo Jane'),
    ('vallee', 'Vallée', 'Avril'),
    ('rivages', 'Rivages', 'Lina Mora'),
    ('mirage', 'Mirage', 'Lune'),
    ('braise', 'Braise', 'Nora Vale'),
    ('lowlights', 'Low Light', 'Nils Bay'),
    ('daybreak', 'Daybreak', 'Vehicoule'),
  ];
  return [
    for (final (i, a) in data.indexed)
      Track(
        id: a.$1,
        artist: a.$3,
        title: i == 0 && firstTitle != null ? firstTitle : a.$2,
        liked: a.$1 == 'outside',
        artworkAsset: '${a.$1}.jpg',
      ),
  ];
}

Future<void> _mount(
  WidgetTester tester, {
  required Size size,
  required double scale,
  required bool fr,
  String? firstTitle,
  bool spacing = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.runAsync(() async {
    for (final (name, path) in [
      ('Google Sans Flex', 'fonts/GoogleSansFlex.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
    ]) {
      final loader = FontLoader(name)..addFont(rootBundle.load(path));
      await loader.load();
    }
  });
  final tracks = _tracks(firstTitle);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.light),
      locale: Locale(fr ? 'fr' : 'en'),
      supportedLocales: const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(
          disableAnimations: true,
          lineHeightScaleFactorOverride: spacing ? 1.65 : null,
          letterSpacingOverride: spacing ? 2 : null,
          boldText: spacing,
          textScaler: TextScaler.linear(scale),
          size: size,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          devicePixelRatio: 3,
        ),
        child: DefaultAssetBundle(
          bundle: Assets(),
          child: CompactShell(
            tracks: tracks,
            current: tracks[5],
            playing: false,
            play: (_) => () {},
            favorite: (_) => () {},
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 450));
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
    expect(tester.getRect(find.byType(ListTile).first).top, 359);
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
}
