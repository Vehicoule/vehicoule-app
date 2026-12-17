import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/player/sheet_layout.dart';
import 'package:vehicoule/player_sheet_layout.dart' as barrel;
import 'package:vehicoule/theme.dart';

final _textTheme = playerTheme(Brightness.light).textTheme;

SheetMetrics _metrics({
  Size size = const Size(400, 890),
  EdgeInsets padding = const EdgeInsets.only(top: 44, bottom: 24),
  double textScale = 1.0,
  bool showDetails = true,
  int remaining = 4,
  double firstRowHeight = 72,
}) => SheetMetrics.compute(
  media: MediaQueryData(size: size, padding: padding, textScaler: TextScaler.linear(textScale)),
  text: _textTheme,
  showDetails: showDetails,
  remaining: remaining,
  firstRowHeight: firstRowHeight,
);

void main() {
  group('barrel compatibility', () {
    test('player_sheet_layout.dart re-exports SheetLayoutMode, SheetMetrics, and SheetFrame', () {
      final m = barrel.SheetMetrics.compute(
        media: const MediaQueryData(size: Size(400, 890)),
        text: _textTheme,
        showDetails: true,
        remaining: 3,
        firstRowHeight: 72,
      );
      expect(m, isA<SheetMetrics>());
      expect(m.mode, barrel.SheetLayoutMode.portrait);
      expect(m.mode, SheetLayoutMode.portrait);

      final f = barrel.SheetFrame.evaluate(
        m,
        motion: 1,
        entrance: 1,
        lyricsBlend: 0,
        dragging: false,
        target: 1,
      );
      expect(f, isA<SheetFrame>());
      expect(f.controlY, m.rest);
    });
  });

  group('SheetLayoutMode classification and text scaling', () {
    test('classifies standard portrait phone as portrait', () {
      final m = _metrics(size: const Size(400, 890));
      expect(m.mode, SheetLayoutMode.portrait);
      expect(m.split, isFalse);
      expect(m.compactStack, isFalse);
      expect(m.short, isFalse);
      expect(m.bar, 68.0);
      expect(m.large, 1.0);
      expect(m.factor, 1.0);
    });

    test('classifies short portrait phone as short while staying portrait when room permits', () {
      final m = _metrics(size: const Size(400, 660));
      expect(m.split, isFalse);
      expect(m.short, isTrue);
      expect(m.compactStack, isFalse);
      expect(m.mode, SheetLayoutMode.portrait);
    });

    test('classifies tight vertical phone viewport as compact', () {
      final m = _metrics(size: const Size(360, 440));
      expect(m.split, isFalse);
      expect(m.compactStack, isTrue);
      expect(m.short, isTrue);
      expect(m.mode, SheetLayoutMode.compact);
    });

    test('classifies landscape phone as split', () {
      final m = _metrics(
        size: const Size(844, 390),
        padding: const EdgeInsets.only(left: 44, right: 44, bottom: 21),
      );
      expect(m.mode, SheetLayoutMode.split);
      expect(m.split, isTrue);
      expect(m.compactStack, isFalse);
      expect(m.short, isTrue);
      expect(m.inset, 0.0);
      expect(m.artEnd, m.divide);
      expect(m.artPadding, m.width - m.divide);
    });

    test('keeps wide and tall viewports in portrait rather than split', () {
      final m = _metrics(size: const Size(700, 700), padding: EdgeInsets.zero);
      expect(m.split, isFalse);
      expect(m.compactStack, isFalse);
      expect(m.mode, SheetLayoutMode.portrait);
    });

    test('classifies narrow landscape below 520 dp width as compact rather than split', () {
      final m = _metrics(size: const Size(500, 390), padding: EdgeInsets.zero);
      expect(m.split, isFalse);
      expect(m.compactStack, isTrue);
      expect(m.mode, SheetLayoutMode.compact);
    });

    test('handles text scales 1.0, 1.45, and 2.0 across portrait, compact, and split', () {
      final portrait10 = _metrics(size: const Size(400, 890), textScale: 1.0);
      final portrait145 = _metrics(size: const Size(400, 890), textScale: 1.45);
      final portrait20 = _metrics(size: const Size(400, 890), textScale: 2.0);

      expect(portrait10.short, isFalse);
      expect(portrait10.factor, 1.0);
      expect(portrait10.bar, 68.0);
      expect(portrait10.mode, SheetLayoutMode.portrait);

      // 1.45 is the inclusive boundary before large > 1.45 triggers short.
      expect(portrait145.large, closeTo(1.45, 1e-9));
      expect(portrait145.factor, 1.22);
      expect(portrait145.short, isFalse);
      expect(portrait145.bar, 68.0);
      expect(portrait145.mode, SheetLayoutMode.portrait);

      // 2.0 forces short = true, clamps factor at 1.22, and grows the mini bar above 68 dp.
      expect(portrait20.large, closeTo(2.0, 1e-9));
      expect(portrait20.factor, 1.22);
      expect(portrait20.short, isTrue);
      expect(portrait20.bar, greaterThan(68.0));
      expect(portrait20.mode, SheetLayoutMode.portrait);

      // Large text on a tight portrait viewport transitions from portrait (1.0) to compact (2.0).
      final borderline10 = _metrics(size: const Size(360, 480), textScale: 1.0);
      final borderline20 = _metrics(size: const Size(360, 480), textScale: 2.0);
      expect(borderline10.mode, SheetLayoutMode.portrait);
      expect(borderline20.mode, SheetLayoutMode.compact);
      expect(borderline20.compactStack, isTrue);
      expect(borderline20.split, isFalse);

      // Split landscape remains split across large text scales.
      for (final scale in [1.0, 1.45, 2.0]) {
        final split = _metrics(
          size: const Size(844, 390),
          padding: const EdgeInsets.only(left: 44, right: 44, bottom: 21),
          textScale: scale,
        );
        expect(split.mode, SheetLayoutMode.split);
        expect(split.split, isTrue);
        expect(split.compactStack, isFalse);
      }
    });

    test('mode getter always agrees with split and compactStack across viewport matrix', () {
      const sizes = [
        Size(360, 500),
        Size(360, 640),
        Size(400, 660),
        Size(400, 890),
        Size(500, 390),
        Size(844, 390),
        Size(900, 700),
      ];
      for (final size in sizes) {
        for (final scale in [1.0, 1.45, 2.0]) {
          for (final showDetails in [false, true]) {
            final m = _metrics(size: size, textScale: scale, showDetails: showDetails);
            expect(m.split && m.compactStack, isFalse);
            final expected = m.split
                ? SheetLayoutMode.split
                : m.compactStack
                ? SheetLayoutMode.compact
                : SheetLayoutMode.portrait;
            expect(m.mode, expected);
          }
        }
      }
    });
  });

  group('detail-surface capabilities', () {
    test('all detail flags stay false when showDetails is false across all modes', () {
      const cases = [
        (Size(400, 890), EdgeInsets.only(top: 44, bottom: 24)),
        (Size(400, 660), EdgeInsets.only(top: 44, bottom: 24)),
        (Size(360, 420), EdgeInsets.only(top: 44, bottom: 24)),
        (Size(844, 390), EdgeInsets.only(left: 44, right: 44, bottom: 21)),
        (Size(844, 240), EdgeInsets.zero),
      ];
      for (final (size, padding) in cases) {
        for (final remaining in [0, 1, 4]) {
          final m = _metrics(
            size: size,
            padding: padding,
            showDetails: false,
            remaining: remaining,
          );
          expect(m.showDetails, isFalse);
          expect(m.peek, isFalse);
          expect(m.inlineHeading, isFalse);
          expect(m.compactQueue, isFalse);
          expect(m.hideQueueHeading, isFalse);
          expect(m.previewBottom, m.end - 12);
        }
      }
    });

    test('remaining == 0, 1, and > 1 control peek and hideQueueHeading on standard portrait', () {
      final zero = _metrics(size: const Size(400, 890), showDetails: true, remaining: 0);
      expect(zero.mode, SheetLayoutMode.portrait);
      expect(zero.peek, isFalse);
      expect(zero.hideQueueHeading, isTrue);
      expect(zero.inlineHeading, isFalse);
      expect(zero.previewBottom, zero.end - 12);

      // A 1-item queue must keep hideQueueHeading == false so the 48 dp "Up next" opener stays.
      final one = _metrics(size: const Size(400, 890), showDetails: true, remaining: 1);
      expect(one.mode, SheetLayoutMode.portrait);
      expect(one.peek, isFalse);
      expect(one.hideQueueHeading, isFalse);
      expect(one.inlineHeading, isFalse);
      expect(one.previewBottom, one.end - 12);

      final many = _metrics(size: const Size(400, 890), showDetails: true, remaining: 3);
      expect(many.mode, SheetLayoutMode.portrait);
      expect(many.peek, isTrue);
      expect(many.hideQueueHeading, isTrue);
      expect(many.inlineHeading, isFalse);
      expect(many.previewBottom, many.end);
    });

    test('short portrait disables peek and hideQueueHeading for all remaining counts', () {
      for (final remaining in [0, 1, 4]) {
        final m = _metrics(size: const Size(400, 660), showDetails: true, remaining: remaining);
        expect(m.short, isTrue);
        expect(m.peek, isFalse);
        expect(m.hideQueueHeading, isFalse);
      }
    });

    test('compact stack enables inlineHeading and compactQueue when showDetails is true', () {
      final m = _metrics(size: const Size(360, 440), showDetails: true, remaining: 4);
      expect(m.mode, SheetLayoutMode.compact);
      expect(m.inlineHeading, isTrue);
      expect(m.hideQueueHeading, isFalse);
      expect(m.compactQueue, isTrue);
    });

    test('tight split landscape enables inlineHeading while keeping compactQueue false', () {
      final roomySplit = _metrics(
        size: const Size(844, 390),
        padding: const EdgeInsets.only(left: 44, right: 44, bottom: 21),
        showDetails: true,
        remaining: 4,
      );
      expect(roomySplit.mode, SheetLayoutMode.split);
      expect(roomySplit.inlineHeading, isFalse);
      expect(roomySplit.hideQueueHeading, isFalse);
      expect(roomySplit.compactQueue, isFalse);

      final tightSplit = _metrics(
        size: const Size(844, 240),
        padding: EdgeInsets.zero,
        showDetails: true,
        remaining: 4,
      );
      expect(tightSplit.mode, SheetLayoutMode.split);
      expect(tightSplit.inlineHeading, isTrue);
      expect(tightSplit.hideQueueHeading, isFalse);
      expect(tightSplit.compactQueue, isFalse);
    });
  });

  group('canShowLyrics clearance invariant', () {
    test('lyricsClearance reserves top + bottom fade padding plus 48 dp clear band', () {
      final portrait = _metrics(size: const Size(400, 890));
      expect(portrait.lyricsTopPadding, 64);
      expect(portrait.lyricsBottomPadding, 56);
      expect(portrait.lyricsClearance, 64 + 56 + 48);
      expect(portrait.canShowLyrics, isTrue);

      final split = _metrics(
        size: const Size(844, 390),
        padding: const EdgeInsets.only(left: 44, right: 44, bottom: 21),
      );
      expect(split.lyricsTopPadding, 56);
      expect(split.lyricsBottomPadding, 44);
      expect(split.lyricsClearance, 56 + 44 + 48);
      expect(split.canShowLyrics, isTrue);
    });

    test('is false on compact stack', () {
      final compact = _metrics(size: const Size(360, 440), showDetails: true);
      expect(compact.mode, SheetLayoutMode.compact);
      expect(compact.canShowLyrics, isFalse);
    });

    test('is false on unusably short landscape split and enforces exact 48 dp band boundary', () {
      // With padding = EdgeInsets.zero, textScale = 1.0, split = true:
      // safe = 6, lyricsClearance = 148, splitTitleY = height - 62.
      // Threshold: height - 62 >= 6 + 148  =>  height >= 216.
      final atThreshold = _metrics(
        size: const Size(844, 216),
        padding: EdgeInsets.zero,
        textScale: 1.0,
      );
      expect(atThreshold.mode, SheetLayoutMode.split);
      expect(atThreshold.splitTitleY, atThreshold.safe + atThreshold.lyricsClearance);
      expect(
        atThreshold.splitTitleY -
            atThreshold.safe -
            atThreshold.lyricsTopPadding -
            atThreshold.lyricsBottomPadding,
        48.0,
      );
      expect(atThreshold.canShowLyrics, isTrue);

      final belowThreshold = _metrics(
        size: const Size(844, 215),
        padding: EdgeInsets.zero,
        textScale: 1.0,
      );
      expect(belowThreshold.mode, SheetLayoutMode.split);
      expect(
        belowThreshold.splitTitleY -
            belowThreshold.safe -
            belowThreshold.lyricsTopPadding -
            belowThreshold.lyricsBottomPadding,
        47.0,
      );
      expect(belowThreshold.canShowLyrics, isFalse);
    });
  });

  group('SheetFrame.evaluate', () {
    test('resting portrait (motion: 1) anchors controls, art, lyrics origin, and queue', () {
      final m = _metrics(size: const Size(400, 890), showDetails: true, remaining: 4);
      final f = SheetFrame.evaluate(
        m,
        motion: 1,
        entrance: 1,
        lyricsBlend: 0,
        dragging: false,
        target: 1,
      );

      expect(f.p, 1.0);
      expect(f.q, 0.0);
      expect(f.words, 0.0);
      expect(f.lyricsFlight, 0.0);
      expect(f.compactQueueLift, 0.0);
      expect(f.queueLift, 0.0);
      expect(f.headerMeta, 0.0);
      expect(f.enabled, isTrue);
      expect(f.top, m.inset);
      expect(f.left, 0.0);
      expect(f.right, m.width);
      expect(f.controlLeft, m.start + 14);
      expect(f.controlY, m.rest);
      expect(f.bottom, m.rest);
      expect(f.actionTop, m.rest + m.actionOffset);
      expect(f.lyricsLeft, f.controlLeft);
      expect(f.lyricsTop, f.actionTop);
      // hideQueueHeading is true on standard portrait with remaining == 4.
      expect(m.hideQueueHeading, isTrue);
      expect(f.headingTop, f.actionTop);
      expect(f.queueTop, f.headingTop + SheetMetrics.restingQueueOffset);
      expect(f.inlineClear, 0.0);
      expect(f.backdropHeight, f.top + f.radius);

      // Dragging disables resting controls.
      final dragging = SheetFrame.evaluate(
        m,
        motion: 1,
        entrance: 1,
        lyricsBlend: 0,
        dragging: true,
        target: 1,
      );
      expect(dragging.enabled, isFalse);

      // With remaining == 1, hideQueueHeading is false so headingTop sits below actionTop.
      final oneItem = _metrics(size: const Size(400, 890), showDetails: true, remaining: 1);
      final fOne = SheetFrame.evaluate(
        oneItem,
        motion: 1,
        entrance: 1,
        lyricsBlend: 0,
        dragging: false,
        target: 1,
      );
      expect(oneItem.hideQueueHeading, isFalse);
      expect(fOne.headingTop, fOne.actionTop + oneItem.headingOffset);
      expect(fOne.queueTop, fOne.headingTop + SheetMetrics.rowOffset);
    });

    test('expanded queue (motion: 2, lyricsBlend: 0) lifts controls on portrait and compact', () {
      // Standard portrait (!compactQueue).
      final portrait = _metrics(size: const Size(400, 890), showDetails: true, remaining: 4);
      expect(portrait.compactQueue, isFalse);
      final fPortrait = SheetFrame.evaluate(
        portrait,
        motion: 2,
        entrance: 1,
        lyricsBlend: 0,
        dragging: false,
        target: 2,
      );
      expect(fPortrait.p, 1.0);
      expect(fPortrait.q, 1.0);
      expect(fPortrait.words, 0.0);
      expect(fPortrait.lyricsFlight, 0.0);
      expect(fPortrait.compactQueueLift, 0.0);
      expect(fPortrait.queueLift, 0.0);
      expect(fPortrait.headerMeta, 0.0);
      expect(fPortrait.top, 0.0);
      expect(fPortrait.radius, 0.0);
      expect(fPortrait.panelTop, portrait.safe);
      expect(fPortrait.controlY, portrait.safe + 202);
      expect(fPortrait.actionTop, fPortrait.controlY + portrait.actionOffset);
      expect(fPortrait.headingTop, fPortrait.actionTop);
      expect(fPortrait.queueTop, fPortrait.headingTop + SheetMetrics.restingQueueOffset);

      // Compact stack (compactQueue == true, inlineHeading == true).
      final compact = _metrics(size: const Size(360, 440), showDetails: true, remaining: 4);
      expect(compact.mode, SheetLayoutMode.compact);
      expect(compact.compactQueue, isTrue);
      final fCompactRest = SheetFrame.evaluate(
        compact,
        motion: 1,
        entrance: 1,
        lyricsBlend: 0,
        dragging: false,
        target: 1,
      );
      expect(fCompactRest.headerMeta, 1.0);
      expect(fCompactRest.inlineClear, 1.0);
      expect(fCompactRest.controlY, compact.rest);

      final fCompactQueue = SheetFrame.evaluate(
        compact,
        motion: 2,
        entrance: 1,
        lyricsBlend: 0,
        dragging: false,
        target: 2,
      );
      expect(fCompactQueue.compactQueueLift, 1.0);
      expect(fCompactQueue.queueLift, 1.0);
      expect(fCompactQueue.headerMeta, 1.0);
      expect(fCompactQueue.controlY, compact.safe + 29);
      expect(fCompactQueue.bottom, compact.safe + 58);
      expect(fCompactQueue.headingTop, compact.safe + 60.0);
      expect(fCompactQueue.queueTop, fCompactQueue.headingTop + 50.0);
      expect(fCompactQueue.inlineClear, 0.0);

      // Split landscape lifts queue heading into trailing pane without moving controlY.
      final split = _metrics(
        size: const Size(844, 390),
        padding: const EdgeInsets.only(left: 44, right: 44, bottom: 21),
        showDetails: true,
        remaining: 4,
      );
      final fSplitQueue = SheetFrame.evaluate(
        split,
        motion: 2,
        entrance: 1,
        lyricsBlend: 0,
        dragging: false,
        target: 2,
      );
      expect(fSplitQueue.queueLift, 1.0);
      expect(fSplitQueue.compactQueueLift, 0.0);
      expect(fSplitQueue.controlY, split.rest);
      expect(fSplitQueue.headingTop, split.rest + 46.0);
      expect(fSplitQueue.art.right, split.divide);
      expect(fSplitQueue.controlLeft, split.divide + 14);
      expect(fSplitQueue.bottom, split.height);
    });

    test('lyrics (motion: 2, lyricsBlend: 1) settles controls and flies action to panelTop', () {
      // Standard portrait.
      final portrait = _metrics(size: const Size(400, 890), showDetails: true, remaining: 4);
      final fPortrait = SheetFrame.evaluate(
        portrait,
        motion: 2,
        entrance: 1,
        lyricsBlend: 1,
        dragging: false,
        target: 2,
      );
      expect(fPortrait.p, 1.0);
      expect(fPortrait.q, 1.0);
      expect(fPortrait.words, 1.0);
      expect(fPortrait.lyricsFlight, 1.0);
      expect(fPortrait.compactQueueLift, 0.0);
      expect(fPortrait.queueLift, 0.0);
      expect(fPortrait.controlY, portrait.lyricsControlY);
      expect(fPortrait.panelTop, portrait.safe);
      expect(fPortrait.lyricsTop, fPortrait.panelTop);
      expect(fPortrait.lyricsLeft, portrait.width - portrait.artPadding - 14 - 120.0);

      // Short portrait uses compact 48 dp lyrics action width.
      final shortPortrait = _metrics(size: const Size(400, 660), showDetails: true, remaining: 4);
      expect(shortPortrait.short, isTrue);
      final fShort = SheetFrame.evaluate(
        shortPortrait,
        motion: 2,
        entrance: 1,
        lyricsBlend: 1,
        dragging: false,
        target: 2,
      );
      expect(fShort.controlY, shortPortrait.lyricsControlY);
      expect(fShort.lyricsTop, fShort.panelTop);
      expect(fShort.lyricsLeft, shortPortrait.width - shortPortrait.artPadding - 14 - 48.0);

      // Split landscape keeps split title and flies lyrics action to trailing pane top.
      final split = _metrics(
        size: const Size(844, 390),
        padding: const EdgeInsets.only(left: 44, right: 44, bottom: 21),
        showDetails: true,
        remaining: 4,
      );
      final fSplit = SheetFrame.evaluate(
        split,
        motion: 2,
        entrance: 1,
        lyricsBlend: 1,
        dragging: false,
        target: 2,
      );
      expect(fSplit.words, 1.0);
      expect(fSplit.lyricsFlight, 1.0);
      expect(fSplit.queueLift, 0.0);
      expect(fSplit.controlY, split.rest);
      expect(fSplit.titleY, split.splitTitleY);
      expect(fSplit.lyricsTop, fSplit.panelTop);
      expect(fSplit.lyricsLeft, split.width - split.artPadding - 14 - 48.0);

      // Compact stack holds resting controlY even if evaluated with lyricsBlend == 1.
      final compact = _metrics(size: const Size(360, 440), showDetails: true, remaining: 4);
      final fCompact = SheetFrame.evaluate(
        compact,
        motion: 2,
        entrance: 1,
        lyricsBlend: 1,
        dragging: false,
        target: 2,
      );
      expect(fCompact.controlY, compact.rest);
      expect(fCompact.headerMeta, 1.0);
      expect(fCompact.lyricsTop, fCompact.panelTop);
    });

    test(
      'peeking preview reserves firstRowHeight.ceilToDouble() + 56 for integer and fractional rows',
      () {
        for (final rowHeight in [72.0, 72.3, 88.6]) {
          final m = _metrics(
            size: const Size(400, 890),
            showDetails: true,
            remaining: 4,
            firstRowHeight: rowHeight,
          );
          expect(m.peek, isTrue);
          final f = SheetFrame.evaluate(
            m,
            motion: 1,
            entrance: 1,
            lyricsBlend: 0,
            dragging: false,
            target: 1,
          );
          expect(m.previewBottom - f.queueTop, rowHeight.ceilToDouble() + 56);
        }
      },
    );
  });
}
