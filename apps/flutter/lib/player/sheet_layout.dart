import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// High-level viewport layout classification for [SheetMetrics].
enum SheetLayoutMode {
  /// Standard vertical stack: artwork above transport controls, queue/lyrics below.
  portrait,

  /// Tight vertical stack where artwork and metadata collapse into a compact header
  /// because stacking cannot separate artwork, controls, and queue.
  compact,

  /// Landscape side-by-side layout: artwork on the leading side, transport and
  /// detail surfaces on the trailing side.
  split,
}

/// Viewport-derived static layout metrics for the player sheet. Computed once per
/// resize or text-scale change, independent of animation frame ticks.
///
/// Fields are grouped into two concerns:
/// - **Layout geometry**: viewport bounds, typography scaling, layout mode
///   ([mode], [split], [compactStack], [short]), and anchor coordinates.
/// - **Detail-surface capabilities**: whether the queue/lyrics surfaces are enabled
///   ([showDetails]) and how they fit ([peek], [hideQueueHeading], [inlineHeading],
///   [compactQueue], [canShowLyrics]).
class SheetMetrics {
  static const rowOffset = 54.0;
  static const restingQueueOffset = 60.0;

  static double barHeight(MediaQueryData media) =>
      math.max(68.0, 12 + 29 * 1.16 * (media.textScaler.scale(16) / 16) + 2);

  // --- Viewport & typography metrics ---
  late final double width, height, start, trailing, bottomPadding, large, factor, bar, safe, end;

  // --- Layout geometry ---
  /// Whether artwork and transport sit side by side in landscape.
  late final bool split;

  /// Whether the vertical stack collapses artwork and metadata into a compact header.
  late final bool compactStack;

  /// Whether available vertical height is constrained or text scaling exceeds 1.45x.
  late final bool short;

  late final double restingTop, divide, artEnd, artPadding, inset, previewBottom;
  late final double sliderOffset, actionOffset, headingOffset, rest, distance, range;

  // --- Detail-surface capabilities ---
  /// Whether queue and lyrics detail surfaces are enabled for this sheet.
  /// When `false`, [peek], [inlineHeading], [compactQueue], and [hideQueueHeading]
  /// all remain `false`.
  late final bool showDetails;

  /// Whether a resting queue preview peeks from the bottom edge.
  late final bool peek;

  /// Whether the queue heading shares the action row on compact or tight split layouts.
  late final bool inlineHeading;

  /// Whether expanding the queue collapses transport controls into a compact top strip.
  late final bool compactQueue;

  /// Whether the separate "Up next" heading is hidden at rest in standard portrait.
  /// Explicitly requires `remaining != 1` so a 1-item queue retains its accessible
  /// 48 dp "Up next" opener.
  late final bool hideQueueHeading;

  /// High-level layout classification derived from [split] and [compactStack].
  SheetLayoutMode get mode => split
      ? SheetLayoutMode.split
      : compactStack
      ? SheetLayoutMode.compact
      : SheetLayoutMode.portrait;

  double get splitTitleY => end - 62 * factor;
  double get lyricsControlY => end - (short ? 126 : 144);
  double get lyricsTopPadding => split ? 56 : 64;
  double get lyricsBottomPadding => split ? 44 : 56;

  /// Minimum vertical span required for a usable lyrics pane: top and bottom edge
  /// fade padding plus at least a 48 dp clear reading band.
  double get lyricsClearance => lyricsTopPadding + lyricsBottomPadding + 48;

  /// Whether the lyrics pane has at least a 48 dp clear band above the settled
  /// title. Always `false` on [SheetLayoutMode.compact] or unusably short viewports.
  bool get canShowLyrics {
    final settledTitle = split
        ? splitTitleY
        : lyricsControlY - (short ? 88 : 106) * factor + (short ? 7 : 14);
    return !compactStack && settledTitle >= safe + lyricsClearance;
  }

  SheetMetrics.compute({
    required MediaQueryData media,
    required TextTheme text,
    required this.showDetails,
    required int remaining,
    required double firstRowHeight,
  }) {
    final Size(width: w, height: h) = media.size;
    final EdgeInsets(left: s, top: topInset, right: t, bottom: bp) = media.padding;
    width = w;
    height = h;
    start = s;
    trailing = t;
    bottomPadding = bp;
    large = media.textScaler.scale(16) / 16;
    factor = math.min(large, 1.22);
    bar = barHeight(media);
    safe = topInset + 6;
    end = h - bp;
    restingTop = end - 56 - bar;

    final available = w - s - t;
    // Keep artwork and transport side by side when stacking would obscure the queue.
    split = available >= 520 && h - media.padding.vertical < 520;
    divide = split ? s + math.min(available * .48, available - 282) : s;
    artEnd = split ? divide : w;
    artPadding = split ? w - divide : t;
    short = h - media.padding.vertical < 690 || large > 1.45;
    inset = split ? 0.0 : math.min(safe + 76, math.max(0.0, end - 600));

    final stamp = text.bodyMedium!;
    final stampH = (media.textScaler.scale(stamp.fontSize!) * stamp.height!).ceil();
    final baseSlider = short ? 38.0 : 51.0;
    // Preserve the gap below the 48 dp Material slider at large text sizes.
    final baseAction = math.max(short ? 117.0 : 128.0, baseSlider + 48 + stampH + 8);
    headingOffset = split ? 50.0 : (short ? 58.0 : 56.0);
    peek = showDetails && !short && remaining > 1;
    previewBottom = peek ? end : end - 12;

    // Keep the accessible 48 dp "Up next" opener visible when exactly one track remains.
    final canHideQueueHeading = showDetails && !split && !short && remaining != 1;
    // The preview uses the first row's 8 dp resting gap to reach 48 dp
    // without moving the controls. Reserve more only when text grows.
    final previewHeight = peek ? firstRowHeight.ceilToDouble() + 48 : 72.0;
    final stackedRest = !showDetails
        ? end - baseAction - 10
        : previewBottom -
              baseAction -
              (canHideQueueHeading
                  ? restingQueueOffset + previewHeight
                  : headingOffset + (short ? 48 : rowOffset + previewHeight));
    // Compact vertical layout when stacking cannot separate artwork, controls and queue.
    compactStack = !split && stackedRest < safe + 72 + 88 * factor;
    final compactMin = safe + 80.0;
    sliderOffset = compactStack
        ? math.max(20.0, math.min(32.0, end - compactMin - 48 - stampH - 54))
        : baseSlider;
    actionOffset = compactStack ? math.max(104.0, sliderOffset + 48 + stampH + 4) : baseAction;
    final splitRest = !showDetails
        ? (safe + end - actionOffset) / 2
        : math.max(safe + 40, (safe + end - actionOffset - headingOffset - 10) / 2);
    // Only the detail layout needs an extra row below the timeline.
    final compactMax = end - actionOffset - (showDetails ? 50 : 0);
    rest = split
        ? splitRest
        : compactStack
        ? (compactMax >= compactMin
              ? math.min(compactMax, (compactMin + compactMax) / 2)
              : math.min(compactMax, compactMin))
        : stackedRest;

    inlineHeading =
        showDetails && (compactStack || (split && rest + actionOffset + headingOffset + 48 > end));
    hideQueueHeading = canHideQueueHeading && !inlineHeading;
    final normalQueueTop =
        safe +
        202 +
        actionOffset +
        (hideQueueHeading
            ? restingQueueOffset
            : (short ? headingOffset : 0) + rowOffset + (short ? 0 : 6));
    compactQueue = !split && showDetails && (compactStack || end - normalQueueTop < 140);
    distance = math.max(1.0, restingTop - inset);
    range = math.max(180.0, rest - safe - 202);
  }
}

/// Interpolated per-frame geometry and opacities for the player sheet.
class SheetFrame {
  late final double p, q, spread, transfer, controls, topActions, words, lyricsFlight;
  late final double compactQueueLift, queueLift, headerMeta;
  late final double top, bottom, left, right, controlLeft, controlY, panelTop, radius;
  late final double titleX, titleY, titleWidth, titleSize, artEdge, favoriteX, playX, playSize;
  late final double actionTop, lyricsLeft, lyricsTop, headingTop, headingVisibility;
  late final double queueTop, inlineClear, backdropHeight;
  late final Rect art;
  late final BorderRadius frame;
  late final bool enabled;

  double mix(double a, double b, [double? t]) => lerpDouble(a, b, t ?? p)!;

  double phase(double a, double b) => Curves.easeInOut.transform(((p - a) / (b - a)).clamp(0, 1));

  SheetFrame.evaluate(
    SheetMetrics m, {
    required double motion,
    required double entrance,
    required double lyricsBlend,
    required bool dragging,
    required int target,
  }) {
    p = motion.clamp(0.0, 1.0);
    q = (motion - 1).clamp(0.0, 1.0);
    spread = phase(0, .27);
    transfer = phase(.12, .36);
    controls = phase(.29, .55);
    topActions = phase(.52, .92);

    final origin = m.restingTop + 12 * (1 - Curves.easeOutCubic.transform(entrance));
    top = mix(origin, m.inset) - m.inset * q;
    words = q * lyricsBlend;
    lyricsFlight = Curves.easeInOutCubic.transform(words);
    compactQueueLift = m.compactQueue ? Curves.easeInOut.transform(q) * (1 - lyricsBlend) : 0.0;
    queueLift = m.split ? Curves.easeInOut.transform(q) * (1 - lyricsBlend) : compactQueueLift;
    headerMeta = m.compactStack ? 1.0 : compactQueueLift;

    final restingControlY = mix(origin + m.bar / 2, m.rest);
    final queueControlY = m.compactQueue ? m.safe + 29 : m.safe + 202;
    final lyricsControlY = m.compactStack ? m.rest : m.lyricsControlY;
    controlY = mix(
      restingControlY,
      m.split ? m.rest : mix(queueControlY, lyricsControlY, lyricsBlend),
      q,
    );
    right = mix(m.width - m.trailing - 92, m.artEnd, spread);
    left = mix(m.start + 14, 0, spread);
    controlLeft = mix(m.start, m.divide, spread) + 14;
    bottom =
        (m.split
            ? mix(origin + m.bar / 2, m.height)
            : mix(controlY, m.safe + 58, compactQueueLift)) +
        m.bar / 2 * (1 - spread);
    panelTop = top + mix(m.inset > 0 ? 18 : m.safe, m.safe, q);
    radius = mix(24, 38, spread) * (1 - (m.inset > 0 ? q : phase(.82, 1)));
    art = Rect.fromLTRB(
      mix(m.start + 20, 0, spread),
      top + (m.bar - 56) / 2 * (1 - spread),
      mix(m.start + 76, right, phase(0, .24)),
      bottom - (m.bar - 56) / 2 * (1 - spread),
    );
    titleX = m.start + mix(86, mix(22, 70, headerMeta), phase(.08, .38));
    titleY = mix(
      (top + bottom) / 2,
      m.split
          ? m.splitTitleY
          : mix(
              controlY -
                  mix(65, (m.short ? 88 : 106) * m.factor, phase(.26, .94)) +
                  q * (m.short ? 7 : 14),
              m.safe + 24,
              headerMeta,
            ),
      phase(.19, .52),
    );

    final compactFav = m.showDetails
        ? mix(m.width - m.trailing - 138, m.width - m.trailing - 102, compactQueueLift)
        : m.width - m.trailing - 42;
    favoriteX = mix(
      m.width - m.trailing - 125,
      mix(m.width - m.artPadding - 42, compactFav, headerMeta),
      phase(.085, .35),
    );
    playSize =
        mix(68, m.compactStack ? 64 : (m.short ? 84 : 98), phase(.25, .94)) -
        (m.compactQueue
            ? (m.compactStack ? 6 : 26) * compactQueueLift +
                  q * lyricsBlend * (m.compactStack ? 6 : 14)
            : q * (m.compactStack ? 6 : 14));
    playX = mix(
      m.width - m.trailing - 48,
      mix(m.width - m.trailing - 64, m.width - m.trailing - 43, compactQueueLift),
      phase(.29, .80),
    );
    titleSize = mix(mix(42, 30, q), 22, headerMeta);
    frame = BorderRadius.vertical(
      top: Radius.circular(radius),
      bottom: Radius.circular(mix(24, 36, spread)),
    );
    enabled = !dragging && (p == 1 || (target == 1 && top - m.inset < .5));
    actionTop = controlY + m.actionOffset;
    final lyricsWidth = m.short ? 48.0 : 120.0;
    final lyricsOriginTop =
        mix(restingControlY, m.split ? m.rest : queueControlY, q) + m.actionOffset;
    lyricsLeft = mix(controlLeft, m.width - m.artPadding - 14 - lyricsWidth, lyricsFlight);
    lyricsTop = mix(lyricsOriginTop, panelTop, lyricsFlight);

    final lift = m.short ? 0.0 : Curves.easeInOut.transform(q) * (1 - lyricsBlend);
    final restingHeadingTop =
        actionTop + (m.inlineHeading || m.hideQueueHeading ? 0.0 : m.headingOffset * (1 - lift));
    final liftedHeadingTop = m.compactQueue ? m.safe + 60.0 : controlY + 46.0;
    headingTop = mix(restingHeadingTop, liftedHeadingTop, queueLift);
    queueTop = m.hideQueueHeading
        ? headingTop + mix(SheetMetrics.restingQueueOffset, 50.0, compactQueueLift)
        : headingTop + mix(SheetMetrics.rowOffset, 50.0, compactQueueLift) + 6 * lift;
    final headingRamp = m.inlineHeading
        ? math.min(6.0, math.max(1.0, m.end - m.rest - m.actionOffset - 48))
        : (m.split ? 6.0 : (m.short ? 12.0 : 24.0));
    final revealAnchor = m.hideQueueHeading ? queueTop : headingTop + 48;
    headingVisibility = Curves.easeInOut.transform(
      ((m.end - revealAnchor) / headingRamp).clamp(0, 1),
    );
    inlineClear = m.inlineHeading
        ? 1 - Curves.easeOut.transform(((queueLift - .45) / .55).clamp(0, 1))
        : 0.0;
    titleWidth = math.max(1.0, favoriteX - 32 - titleX);
    artEdge = ((art.right - titleX) / titleWidth).clamp(0.0, 1.0);
    backdropHeight = p < .27 ? m.height : top + radius;
  }
}
