import 'package:flutter/rendering.dart' show ClipPathLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';

import 'player_test_support.dart';

double contrast(Color a, Color b) {
  final ratio = (a.computeLuminance() + .05) / (b.computeLuminance() + .05);
  return ratio < 1 ? 1 / ratio : ratio;
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('Expanded chrome and lyrics stay legible in ${brightness.name}', (t) async {
      t.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(400, 890)
        ..padding = const FakeViewPadding(top: 44, bottom: 24);
      addTearDown(t.view.reset);
      await loadPlayerFonts(t);
      final tracks = sheetTracks();
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 30000, durationMs: 60000, advancing: false),
      );
      addTearDown(progress.dispose);
      final theme = playerTheme(brightness);
      final chrome = shellChromeColors(theme.colorScheme);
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
            lyrics: testSyncedLyrics(durationMs: 60000),
            onToggle: () {},
            onLike: () {},
          ),
        ),
      );
      await t.tap(find.bySemanticsLabel('Open player'));
      Finder layer(String key) => find.byKey(ValueKey(key));
      Finder capsuleBox(Finder group) =>
          find.descendant(of: group, matching: find.byType(DecoratedBox)).first;
      final header = layer('sheet-header');
      final toggles = layer('header-toggles');
      // Sample the opening transition at 120 Hz, including the header fade.
      await t.pump();
      for (var frame = 0; frame < 240 && t.binding.hasScheduledFrame; frame++) {
        await t.pump(const Duration(microseconds: 8333));
        expect(t.layers.whereType<ClipPathLayer>(), isEmpty);
        for (final group in [header, toggles]) {
          if (group.evaluate().isNotEmpty) {
            expect(capsuleBox(group), paintsExactlyCountTimes(#saveLayer, 0));
          }
        }
      }
      expect(t.binding.hasScheduledFrame, isFalse);
      final headerRect = t.getRect(header);
      final togglesRect = t.getRect(toggles);
      expect(headerRect.size, const Size.square(54));
      expect(togglesRect.height, 54);
      expect(headerRect.top, closeTo(togglesRect.top, .5));
      for (final (group, count) in [(header, 1), (toggles, 2)]) {
        final decoration = t.widget<DecoratedBox>(capsuleBox(group)).decoration as ShapeDecoration;
        // The sheet header keeps its capsules near-opaque over the artwork top.
        final sheetCapsule = chrome.capsuleOverHero.withValues(alpha: .92);
        expect(decoration.color, sheetCapsule);
        expect(decoration.shape, g2Border(BorderRadius.circular(AppRadius.capsule)));
        final buttons = t.widgetList<ExpressiveIconButton>(
          find.descendant(of: group, matching: find.byType(ExpressiveIconButton)),
        );
        expect(buttons, hasLength(count));
        for (final button in buttons) {
          expect(button.foreground, chrome.capsuleInk);
          expect(button.iconSize, 22);
          expect(button.size, const Size.square(48));
        }
      }
      final capsule = Color.alphaBlend(
        chrome.capsuleOverHero.withValues(alpha: .92),
        Colors.white,
      );
      expect(contrast(chrome.capsuleInk, capsule), greaterThanOrEqualTo(4.5));
      LinearGradient scrim() =>
          t
                  .widgetList<DecoratedBox>(
                    find.descendant(
                      of: layer('sheet-artwork'),
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .map((box) => box.decoration)
                  .whereType<BoxDecoration>()
                  .single
                  .gradient!
              as LinearGradient;
      final handle = t.widget<Container>(layer('sheet-handle')).decoration! as ShapeDecoration;
      final top = Color.alphaBlend(scrim().colors.first, Colors.white);
      expect(contrast(Color.alphaBlend(handle.color!, top), top), greaterThanOrEqualTo(3));

      await t.tap(find.byIcon(Icons.lyrics_outlined));
      await t.pump();
      for (var frame = 0; frame < 20; frame++) {
        await t.pump(const Duration(milliseconds: 12));
        final button = t.widget<ExpressivePillButton>(
          find.descendant(of: layer('lyrics-toggle'), matching: find.byType(ExpressivePillButton)),
        );
        final fill = Color.alphaBlend(button.background!, Colors.white);
        expect(contrast(button.foreground!, fill), greaterThanOrEqualTo(4.5));
      }
      await settleSheet(t);
      expect(t.getCenter(layer('lyrics-toggle')).dy, closeTo(t.getCenter(header).dy, .5));
      final inks = t
          .widgetList<AnimatedDefaultTextStyle>(
            find.descendant(
              of: layer('lyrics-layer'),
              matching: find.byType(AnimatedDefaultTextStyle),
            ),
          )
          .where((w) => w.style.fontSize == 28)
          .map((w) => w.style.color!)
          .toSet();
      expect(inks, hasLength(3));
      for (final stop in scrim().colors) {
        final background = Color.alphaBlend(stop, Colors.white);
        for (final ink in inks) {
          expect(
            contrast(Color.alphaBlend(ink, background), background),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    });

    test('Mini-player text and boundary remain distinct in ${brightness.name}', () {
      final theme = playerTheme(brightness);
      final c = theme.colorScheme;
      final panel = c.surfaceContainer;
      final edge = Color.alphaBlend(playerEdge(c).color, panel);
      expect(contrast(c.primary, panel), greaterThanOrEqualTo(7));
      expect(contrast(c.onSurfaceVariant, panel), greaterThanOrEqualTo(4.5));
      if (brightness == Brightness.dark) {
        expect(contrast(edge, theme.scaffoldBackgroundColor), greaterThanOrEqualTo(3));
        expect(contrast(panel, c.surface), greaterThan(1.4));
      } else {
        expect(contrast(edge, panel), greaterThan(1.4));
      }
    });
  }
}
