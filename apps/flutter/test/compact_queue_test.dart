import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/transport.dart';

import 'player_test_support.dart';

void main() {
  for (final (label, size, padding, scale, fr, brightness, reduced) in [
    (
      '480x320 EN 1.0x top+bottom light',
      const Size(480, 320),
      const EdgeInsets.only(top: 44, bottom: 24),
      1.0,
      false,
      Brightness.light,
      false,
    ),
    (
      '480x320 FR 1.0x all-insets dark',
      const Size(480, 320),
      const EdgeInsets.only(top: 44, bottom: 24, left: 34, right: 16),
      1.0,
      true,
      Brightness.dark,
      false,
    ),
    (
      '480x320 EN 1.6x top+bottom dark',
      const Size(480, 320),
      const EdgeInsets.only(top: 44, bottom: 24),
      1.6,
      false,
      Brightness.dark,
      false,
    ),
    (
      '480x320 FR 2.0x all-insets light reduced',
      const Size(480, 320),
      const EdgeInsets.only(top: 44, bottom: 24, left: 34, right: 16),
      2.0,
      true,
      Brightness.light,
      true,
    ),
    (
      '480x320 EN 2.0x large-insets dark',
      const Size(480, 320),
      const EdgeInsets.only(top: 48, bottom: 32, left: 24, right: 24),
      2.0,
      false,
      Brightness.dark,
      false,
    ),
    (
      '600x320 FR 1.6x split-tight light',
      const Size(600, 320),
      const EdgeInsets.only(top: 44, bottom: 24),
      1.6,
      true,
      Brightness.light,
      false,
    ),
  ]) {
    testWidgets('Debug queue is reachable and scrollable ($label)', (t) async {
      await t.binding.setSurfaceSize(size);
      addTearDown(() => t.binding.setSurfaceSize(null));
      await loadPlayerFonts(t);
      final tracks = playerTracks();
      final bundle = ArtworkBundle();
      Track? chosen;
      var toggles = 0;
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 17400, durationMs: 45000, advancing: true),
      );
      addTearDown(progress.dispose);

      await t.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: playerTheme(brightness),
          locale: Locale(fr ? 'fr' : 'en'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: MediaQueryData(
              disableAnimations: reduced,
              size: size,
              padding: padding,
              textScaler: TextScaler.linear(scale),
              devicePixelRatio: 3,
            ),
            child: DefaultAssetBundle(
              bundle: bundle,
              child: PlayerSheet(
                tracks: tracks,
                current: tracks[5],
                playing: false,
                play: (track) =>
                    () => chosen = track,
                favorite: (_) => () {},
                progress: progress,
                onToggle: () => toggles++,
                onLike: () {},
              ),
            ),
          ),
        ),
      );
      await settleSheet(t);

      // Open full player (detent 1).
      final openPlayer = find.bySemanticsLabel(fr ? 'Ouvrir le lecteur' : 'Open player');
      await t.tap(openPlayer);
      await settleSheet(t);

      final collapse = find.byTooltip(fr ? 'Réduire' : 'Collapse');
      final collapseRect = t.getRect(collapse);
      expect(collapseRect.top, greaterThanOrEqualTo(padding.top));
      expect(collapseRect.left, greaterThanOrEqualTo(padding.left));
      expect(collapseRect.overlaps(t.getRect(find.byType(TransportGroup))), isFalse);
      expect(collapseRect.overlaps(t.getRect(find.byType(PlayButton))), isFalse);

      // Queue heading must be visible, inside system margins, and clear of adjacent controls.
      final heading = find.text(fr ? 'À suivre' : 'Up next');
      expect(heading, findsOneWidget);
      final headingButton = find.ancestor(of: heading, matching: find.byType(InkWell)).first;
      void verifyHeading() {
        final opacities = t.widgetList<FadeTransition>(
          find.ancestor(of: heading, matching: find.byType(FadeTransition)),
        );
        expect(opacities, isNotEmpty);
        expect(opacities.every((o) => o.opacity.value > 0.9), isTrue);
        expect(heading.hitTestable(), findsOneWidget);
        expect(
          t.getSemantics(headingButton).getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
      }

      final headingRect = t.getRect(headingButton);
      expect(headingRect.top, greaterThanOrEqualTo(padding.top));
      expect(headingRect.bottom, lessThanOrEqualTo(size.height - padding.bottom));
      verifyHeading();
      expect(headingRect.overlaps(t.getRect(find.byType(TransportGroup))), isFalse);
      expect(headingRect.overlaps(t.getRect(find.byType(PlayButton))), isFalse);
      expect(headingRect.overlaps(t.getRect(find.byType(Slider))), isFalse);

      final lyricsButton = find.ancestor(
        of: find.byIcon(Icons.lyrics_outlined),
        matching: find.byType(FilledButton),
      );
      final shuffle = find.byTooltip(fr ? 'Aléatoire' : 'Shuffle');
      final repeat = find.byTooltip(fr ? 'Répéter' : 'Repeat');
      expect(headingRect.overlaps(t.getRect(lyricsButton)), isFalse);
      expect(headingRect.overlaps(t.getRect(shuffle)), isFalse);
      expect(headingRect.overlaps(t.getRect(repeat)), isFalse);

      // Action controls stay tappable alongside the inline heading.
      await t.tap(shuffle);
      await t.pump();
      await t.tap(repeat);
      await t.pump();

      // Tap heading to open debug queue (detent 2).
      await t.tap(heading);
      await settleSheet(t);

      // Queue heading remains visible, clear of header/play, and tappable at detent 2.
      final openHeadingRect = t.getRect(headingButton);
      expect(openHeadingRect.top, greaterThanOrEqualTo(padding.top));
      expect(openHeadingRect.bottom, lessThanOrEqualTo(size.height - padding.bottom));
      expect(openHeadingRect.overlaps(t.getRect(collapse)), isFalse);
      expect(openHeadingRect.overlaps(t.getRect(find.byType(PlayButton))), isFalse);
      verifyHeading();

      // Play button stays interactive while the compact queue is open.
      await t.tap(find.byTooltip(fr ? 'Lire' : 'Play'));
      await t.pump();
      expect(toggles, 1);

      // Queue list has usable height, exposes first track, and scrolls to later tracks.
      final listFinder = find.byType(ListView).last;
      final listRect = t.getRect(listFinder);
      expect(listRect.top, greaterThanOrEqualTo(openHeadingRect.bottom - 1));
      expect(size.height - padding.bottom - listRect.top, greaterThanOrEqualTo(100));

      final first = find.descendant(of: listFinder, matching: find.text('Mirage'));
      expect(first, findsOneWidget);
      expect(t.getRect(first).bottom, lessThanOrEqualTo(size.height - padding.bottom));

      await t.tap(first);
      await t.pump();
      expect(chosen, tracks[6]);

      final controller = t.widget<ListView>(listFinder).controller!;
      expect(controller.position.maxScrollExtent, greaterThan(0));
      for (var i = 0; i < 4; i++) {
        await t.drag(listFinder, const Offset(0, -100));
        await settleSheet(t);
      }
      expect(controller.offset, greaterThan(100));
      // Scrolling must not drop out of detent 2.
      expect(t.getRect(headingButton).top, closeTo(openHeadingRect.top, 0.5));

      // Tap heading returns to detent 1 and resets scroll offset.
      await t.tap(heading);
      await settleSheet(t);
      expect(controller.offset, 0);
      expect(t.getRect(headingButton).top, closeTo(headingRect.top, 0.5));

      // Drag up from the heading also reaches detent 2, and overscroll pull-down closes it.
      if (!reduced) {
        final up = await t.startGesture(t.getCenter(headingButton));
        await up.moveBy(const Offset(0, -24), timeStamp: const Duration(milliseconds: 20));
        await t.pump();
        await up.moveBy(const Offset(0, -120), timeStamp: const Duration(milliseconds: 60));
        await t.pump();
        await up.up(timeStamp: const Duration(milliseconds: 90));
        await settleSheet(t);
        expect(t.getRect(headingButton).top, closeTo(openHeadingRect.top, 0.5));

        final down = await t.startGesture(Offset(listRect.center.dx, listRect.top + 20));
        for (var i = 1; i <= 6; i++) {
          await down.moveBy(const Offset(0, 20), timeStamp: Duration(milliseconds: i * 16));
          await t.pump(const Duration(milliseconds: 16));
        }
        await down.up(timeStamp: const Duration(milliseconds: 112));
        await settleSheet(t);
        expect(t.getRect(headingButton).top, closeTo(headingRect.top, 0.5));
      }

      // Back closes full player back to mini-player.
      await t.binding.handlePopRoute();
      await settleSheet(t);
      expect(find.byType(Slider), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Resizing across regular, compact 480x320 and split preserves preview and queue', (
    t,
  ) async {
    const regularSize = Size(400, 890);
    const compactSize = Size(480, 320);
    const splitSize = Size(800, 360);
    final viewport = ValueNotifier<Size>(regularSize);
    addTearDown(viewport.dispose);
    await t.binding.setSurfaceSize(regularSize);
    addTearDown(() => t.binding.setSurfaceSize(null));
    await loadPlayerFonts(t);

    final tracks = playerTracks();
    final bundle = ArtworkBundle();
    Track? chosen;
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 17400, durationMs: 45000, advancing: true),
    );
    addTearDown(progress.dispose);

    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: playerTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('fr')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: ValueListenableBuilder<Size>(
          valueListenable: viewport,
          builder: (_, size, _) => MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: EdgeInsets.only(top: 44, bottom: 24, left: size.width > 600 ? 34 : 0),
              devicePixelRatio: 3,
            ),
            child: DefaultAssetBundle(
              bundle: bundle,
              child: PlayerSheet(
                tracks: tracks,
                current: tracks[5],
                playing: false,
                play: (track) =>
                    () => chosen = track,
                favorite: (_) => () {},
                progress: progress,
                onToggle: () {},
                onLike: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await settleSheet(t);

    Future<void> resize(Size next) async {
      await t.binding.setSurfaceSize(next);
      viewport.value = next;
      await settleSheet(t);
    }

    // Open full player on regular 400x890: regular 2-row queue preview is intact.
    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);
    final list = find.byType(ListView).last;
    expect(t.widget<ListView>(list).childrenDelegate.estimatedChildCount, 2);
    expect(t.getRect(find.byType(TransportGroup)), const Rect.fromLTWH(14, 519, 149, 62));

    // Resize to compact 480x320 while at detent 1, open queue, and scroll.
    await resize(compactSize);
    await t.tap(find.text('Up next'));
    await settleSheet(t);
    expect(t.widget<ListView>(list).childrenDelegate.estimatedChildCount, tracks.length - 1);
    await t.drag(list, const Offset(0, -100));
    await settleSheet(t);
    final controller = t.widget<ListView>(list).controller!;
    expect(controller.offset, greaterThan(0));

    // Resize to split 800x360 while queue is open: queue stays open and playable.
    await resize(splitSize);
    expect(t.widget<ListView>(list).childrenDelegate.estimatedChildCount, tracks.length - 1);

    // Resize back to compact 480x320, scroll back to top, tap Mirage, then close queue.
    await resize(compactSize);
    controller.jumpTo(0);
    await settleSheet(t);
    final mirage = find.descendant(of: list, matching: find.text('Mirage'));
    await t.tap(mirage);
    await t.pump();
    expect(chosen, tracks[6]);

    await t.tap(find.text('Up next'));
    await settleSheet(t);

    // Resize back to regular 400x890: regular queue preview and layout are preserved.
    await resize(regularSize);
    expect(t.widget<ListView>(list).childrenDelegate.estimatedChildCount, 2);
    expect(t.getRect(find.byType(TransportGroup)), const Rect.fromLTWH(14, 519, 149, 62));
    await t.pumpWidget(const SizedBox());
  });
  for (final brightness in Brightness.values) {
    for (final (height, top, bottom, scale) in [
      (320.0, 44.0, 24.0, 1.0),
      (320.0, 44.0, 24.0, 2.0),
      (280.0, 44.0, 24.0, 2.0),
      (300.0, 44.0, 24.0, 2.0),
      (320.0, 48.0, 44.0, 2.0),
    ]) {
      testWidgets('Compact details-off player: $brightness x$scale at $height with $top/$bottom', (
        t,
      ) async {
        final size = Size(480, height);
        final padding = EdgeInsets.only(top: top, bottom: bottom);
        await t.binding.setSurfaceSize(size);
        addTearDown(() => t.binding.setSurfaceSize(null));
        await loadPlayerFonts(t);
        final track = Track(id: 'distinct', title: 'Rivage', artist: 'Orée', liked: false);
        final progress = ValueNotifier<Position?>(
          Position(positionMs: 2000, durationMs: 60000, advancing: false),
        );
        addTearDown(progress.dispose);
        var favorites = 0;
        var toggles = 0;
        await t.pumpWidget(
          MaterialApp(
            theme: playerTheme(brightness),
            locale: const Locale('fr'),
            supportedLocales: const [Locale('en'), Locale('fr')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: MediaQuery(
              data: MediaQueryData(
                size: size,
                padding: padding,
                textScaler: TextScaler.linear(scale),
              ),
              child: PlayerSheet(
                showDetails: false,
                tracks: sheetTracks(),
                current: track,
                playing: false,
                play: (_) => () {},
                favorite: (_) => () {},
                progress: progress,
                onToggle: () => toggles++,
                onLike: () => favorites++,
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.bySemanticsLabel('Ouvrir le lecteur'));
        await settleSheet(t);
        final collapse = find.byTooltip('Réduire');
        final like = find.byKey(const ValueKey('favorite-drag'));
        for (final control in [find.text(track.title), find.text(track.artist), like]) {
          final rect = t.getRect(control);
          expect(rect.top, greaterThanOrEqualTo(padding.top));
          expect(rect.overlaps(t.getRect(collapse)), isFalse);
          expect(rect.overlaps(t.getRect(find.byType(TransportGroup))), isFalse);
          expect(rect.overlaps(t.getRect(find.byType(PlayButton))), isFalse);
        }
        expect(find.byIcon(Icons.lyrics_outlined), findsNothing);
        expect(find.text('À suivre'), findsNothing);
        await t.tap(like);
        await t.pumpAndSettle();
        expect(favorites, 1);
        expect(toggles, 0);
        await t.tap(find.byTooltip('Lire'));
        expect(toggles, 1);
        expect(favorites, 1);
        await t.tap(collapse);
        await settleSheet(t);
        expect(find.bySemanticsLabel('Ouvrir le lecteur').hitTestable(), findsOneWidget);
      });
    }
  }
}
