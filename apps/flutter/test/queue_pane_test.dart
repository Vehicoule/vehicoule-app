import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player_sheet.dart';
import 'package:vehicoule/theme.dart';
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

void main() {
  for (final (french, textScale, lineHeight) in [(false, 1.0, null), (true, 1.45, 1.65)]) {
    testWidgets('Resting portrait queue keeps 8 dp gap and >= 48 dp visible opener '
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

      final gap = t.getRect(secondCard).top - t.getRect(firstCard).bottom;
      expect(gap, closeTo(8.0, 0.5));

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

  for (final (trackCount, expectedBottomRadius) in [(3, 24.0), (5, 7.0)]) {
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
          top: const Radius.circular(24),
          bottom: Radius.circular(expectedBottomRadius),
        ),
      );
      expect(t.widget<InkWell>(openerInkWell).customBorder, equals(shape));
    });
  }
}
