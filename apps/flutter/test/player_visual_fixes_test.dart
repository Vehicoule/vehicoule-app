import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

/// Regression coverage for the full-player visual fixes: opaque top region at
/// rest, crisp header capsules and drag handle, two-line title wrap, and
/// explicit primary/onPrimary play-button tokens.
void main() {
  for (final brightness in Brightness.values) {
    testWidgets('Expanded sheet at rest is fully opaque over the host ($brightness)', (t) async {
      t.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(400, 890)
        ..padding = const FakeViewPadding(top: 44, bottom: 24);
      addTearDown(t.view.reset);
      await loadPlayerFonts(t);
      final tracks = sheetTracks();
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 10000, durationMs: 209000, advancing: false),
      );
      addTearDown(progress.dispose);
      final theme = playerTheme(brightness);
      await t.pumpWidget(
        MaterialApp(
          theme: theme,
          home: PlayerSheet(
            tracks: tracks,
            current: tracks.first,
            playing: false,
            play: (_) => () {},
            favorite: (_) => () {},
            progress: progress,
            onToggle: () {},
            onLike: () {},
          ),
        ),
      );
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);

      // Top backdrop scrim ramps to fully opaque black at p == 1 so the host
      // screen (search chips, rows) can never bleed through.
      final scrims = t
          .widgetList<ColoredBox>(find.byType(ColoredBox))
          .where((b) => b.color == Colors.black)
          .toList();
      expect(scrims, isNotEmpty, reason: 'expected a fully opaque black top scrim at rest');

      // Header capsules use a near-opaque over-hero fill (no bleed-through),
      // while the shared shell token keeps its translucent scroll design.
      final chrome = shellChromeColors(theme.colorScheme);
      final sheetCapsule = chrome.capsuleOverHero.withValues(alpha: .92);
      expect(sheetCapsule.a, greaterThanOrEqualTo(.9));
      final headerBox = t.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byKey(const ValueKey('sheet-header')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect((headerBox.decoration as ShapeDecoration).color, sheetCapsule);

      // Drag handle fades to a crisp .92 white at rest.
      final handleFade = t.widget<FadeTransition>(
        find
            .ancestor(
              of: find.byKey(const ValueKey('sheet-handle')),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      expect(handleFade.opacity.value, closeTo(.92, .001));
    });
  }

  testWidgets('Long titles wrap to two lines without overflow at rest', (t) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 890)
      ..padding = const FakeViewPadding(top: 44, bottom: 24);
    addTearDown(t.view.reset);
    await loadPlayerFonts(t);
    const title = 'Waves (Robin Schulz Radio Edit)';
    final tracks = [
      Track(id: 'waves', title: title, artist: 'Mr. Probz', liked: false),
      Track(id: 'other', title: 'Other', artist: 'Someone', liked: false),
    ];
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 10000, durationMs: 209000, advancing: false),
    );
    addTearDown(progress.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: PlayerSheet(
          tracks: tracks,
          current: tracks.first,
          playing: false,
          play: (_) => () {},
          favorite: (_) => () {},
          progress: progress,
          onToggle: () {},
          onLike: () {},
        ),
      ),
    );
    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);

    final metadata = find.byKey(const ValueKey('sheet-metadata'));
    final titleText = find.descendant(of: metadata, matching: find.text(title));
    expect(titleText, findsOneWidget);
    final widget = t.widget<Text>(titleText);
    expect(widget.maxLines, 2);
    expect(widget.overflow, TextOverflow.ellipsis);

    // The long title actually wraps: rendered height exceeds one line.
    final titleSize = t.getSize(titleText);
    expect(titleSize.height, greaterThan(60), reason: 'expected a wrapped two-line title');

    // The artist label still sits below the title inside the metadata box.
    final artistText = find.descendant(of: metadata, matching: find.text('Mr. Probz'));
    expect(artistText, findsOneWidget);
    final titleRect = t.getRect(titleText);
    final artistRect = t.getRect(artistText);
    expect(artistRect.top, greaterThanOrEqualTo(titleRect.bottom - 1));

    // Nothing overflows the 184 dp metadata box or throws.
    final boxRect = t.getRect(metadata);
    expect(titleRect.top, greaterThanOrEqualTo(boxRect.top - 1));
    expect(artistRect.bottom, lessThanOrEqualTo(boxRect.bottom + 1));
    expect(t.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('Play button resolves explicit primary/onPrimary tokens ($brightness)', (t) async {
      t.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(400, 890)
        ..padding = const FakeViewPadding(top: 44, bottom: 24);
      addTearDown(t.view.reset);
      await loadPlayerFonts(t);
      final tracks = sheetTracks();
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 10000, durationMs: 209000, advancing: false),
      );
      addTearDown(progress.dispose);
      final theme = playerTheme(brightness);
      await t.pumpWidget(
        MaterialApp(
          theme: theme,
          home: PlayerSheet(
            tracks: tracks,
            current: tracks.first,
            playing: false,
            play: (_) => () {},
            favorite: (_) => () {},
            progress: progress,
            onToggle: () {},
            onLike: () {},
          ),
        ),
      );
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);

      final colors = theme.colorScheme;
      final iconButton = t.widget<IconButton>(
        find.descendant(of: find.byType(PlayButton), matching: find.byType(IconButton)).first,
      );
      final style = iconButton.style!;
      // Explicit tokens, not material_ui defaults (which rendered a washed-out
      // grey for the play state on device).
      expect(style.backgroundColor, isNotNull);
      expect(style.backgroundColor!.resolve(<WidgetState>{}), colors.primary);
      expect(style.foregroundColor!.resolve(<WidgetState>{}), colors.onPrimary);
      expect(
        style.backgroundColor!.resolve(const <WidgetState>{WidgetState.disabled}),
        colors.onSurface.withValues(alpha: .1),
      );
      final icon = t.widget<AnimatedIcon>(
        find.descendant(of: find.byType(PlayButton), matching: find.byType(AnimatedIcon)),
      );
      expect(icon.color, colors.onPrimary);
    });
  }
}
