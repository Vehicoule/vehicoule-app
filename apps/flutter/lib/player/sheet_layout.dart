import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import '../ui/tokens.dart';

/// A manually-driven [Animation<double>] that notifies listeners when its
/// value is mutated, letting [FadeTransition]/[RenderAnimatedOpacity] update
/// `_alpha` and repaint directly without a parent widget rebuild.
///
/// Values are clamped to `[0, 1]` with snapshots at `<= 0 -> 0.0` and
/// `>= .999 -> 1.0`. [notifyListeners] fires on every effective change;
/// [notifyStatusListeners] fires only when the derived [AnimationStatus]
/// changes.
final class FrameOpacity extends Animation<double>
    with AnimationLocalListenersMixin, AnimationLocalStatusListenersMixin {
  FrameOpacity(double value) : _value = _clamp(value) {
    _status = _deriveStatus(_value, _value);
  }

  double _value;
  late AnimationStatus _status;

  static double _clamp(double v) => v <= 0
      ? 0.0
      : v >= .999
      ? 1.0
      : v;

  static AnimationStatus _deriveStatus(double value, double previous) {
    if (value <= 0) return AnimationStatus.dismissed;
    if (value >= 1) return AnimationStatus.completed;
    return value > previous ? AnimationStatus.forward : AnimationStatus.reverse;
  }

  @override
  double get value => _value;

  set value(double next) {
    final clamped = _clamp(next);
    if (clamped == _value) return;
    final previous = _value;
    _value = clamped;
    notifyListeners();
    final nextStatus = _deriveStatus(clamped, previous);
    if (nextStatus != _status) {
      _status = nextStatus;
      notifyStatusListeners(nextStatus);
    }
  }

  @override
  AnimationStatus get status => _status;

  @override
  void didRegisterListener() {}

  @override
  void didUnregisterListener() {}
}

// Shared anchors in logical pixels. The fit checks and the interpolated
// frame must agree at the expanded and detail detents.
const _targetSize = 48.0;
const _queueControlY = 202.0;
const _compactStrip = 58.0;
const _queueSeparation = 6.0;
const _titleLift = (short: 88.0, regular: 106.0);
const _titleNudge = (short: 7.0, regular: 14.0);
const _miniArt = (left: 20.0, side: 56.0);
const _miniPlaySize = 68.0;

const detailScrollPhysics = ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());

Widget sheetGate({
  required double opacity,
  required bool interactive,
  bool absorb = false,
  required Widget child,
}) => FadeTransition(
  opacity: opacity >= .999
      ? kAlwaysCompleteAnimation
      : opacity <= 0
      ? kAlwaysDismissedAnimation
      : AlwaysStoppedAnimation(opacity),
  child: ExcludeSemantics(
    excluding: !interactive,
    child: ExcludeFocus(
      excluding: !interactive,
      child: absorb
          ? AbsorbPointer(absorbing: !interactive, child: child)
          : IgnorePointer(ignoring: !interactive, child: child),
    ),
  ),
);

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
  // Breakpoints use the safe viewport, before reserving playback chrome.
  static const _splitBreakpoint = 520.0;
  static const _splitArtworkShare = .48;
  static const _minimumTransportWidth = 282.0;
  static const _shortHeight = 690.0;
  static const _largeTextScale = 1.45;
  static const _maximumTitleScale = 1.22;
  static const _navigationHeight = 56.0;
  static const _maximumInset = 76.0;
  static const _minimumSheetHeight = 600.0;

  // Distances below the transport center, including space for elapsed time.
  static const _slider = (short: 38.0, regular: 51.0, min: 20.0, max: 32.0);
  static const _actions = (short: 117.0, regular: 128.0, compact: 104.0);
  static const _heading = (split: 50.0, short: 58.0, regular: 56.0);
  static const _stampGap = (regular: 8.0, compact: 4.0);
  static const _compactActionReserve = 54.0;
  static const _bottomMargin = 10.0;
  static const _previewInset = 12.0;
  static const _previewRow = 72.0;
  static const _peekReserve = 56.0;
  static const _stackClearance = 72.0;
  static const _compactClearance = 80.0;
  static const _splitClearance = 40.0;
  static const _minimumQueueHeight = 140.0;
  static const _minimumPullRange = 180.0;

  static const rowOffset = 54.0;
  static const restingQueueOffset = 60.0;

  static double barHeight(MediaQueryData media) =>
      math.max(_miniPlaySize, 12 + 29 * 1.16 * (media.textScaler.scale(16) / 16) + 2);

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
  late final int maxDetent;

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

  double get expandedTitleLift => (short ? _titleLift.short : _titleLift.regular) * factor;
  double get detailTitleNudge => short ? _titleNudge.short : _titleNudge.regular;
  double get splitTitleY => end - 62 * factor;
  double get lyricsControlY => end - (short ? 126 : 144);
  double get lyricsTopPadding => split ? 56 : 64;
  double get lyricsBottomPadding => split ? 44 : 56;

  /// Minimum vertical span required for a usable lyrics pane: top and bottom edge
  /// fade padding plus at least a 48 dp clear reading band.
  double get lyricsClearance => lyricsTopPadding + lyricsBottomPadding + _targetSize;

  /// Whether the lyrics pane has at least a 48 dp clear band above the settled
  /// title. Always `false` on [SheetLayoutMode.compact] or unusably short viewports.
  bool get canShowLyrics {
    final settledTitle = split
        ? splitTitleY
        : lyricsControlY - expandedTitleLift + detailTitleNudge;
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
    factor = math.min(large, _maximumTitleScale);
    bar = barHeight(media);
    safe = topInset + AppSpace.topChromeOffset;
    end = h - bp;
    restingTop = end - _navigationHeight - bar;

    final available = w - s - t;
    // Keep artwork and transport side by side when stacking would obscure the queue.
    split = available >= _splitBreakpoint && h - media.padding.vertical < _splitBreakpoint;
    divide = split
        ? s + math.min(available * _splitArtworkShare, available - _minimumTransportWidth)
        : s;
    artEnd = split ? divide : w;
    artPadding = split ? w - divide : t;
    short = h - media.padding.vertical < _shortHeight || large > _largeTextScale;
    inset = split ? 0.0 : math.min(safe + _maximumInset, math.max(0.0, end - _minimumSheetHeight));

    final stamp = text.bodyMedium!;
    final stampH = (media.textScaler.scale(stamp.fontSize!) * stamp.height!).ceil();
    final baseSlider = short ? _slider.short : _slider.regular;
    // Preserve the gap below the 48 dp Material slider at large text sizes.
    final baseAction = math.max(
      short ? _actions.short : _actions.regular,
      baseSlider + _targetSize + stampH + _stampGap.regular,
    );
    headingOffset = split ? _heading.split : (short ? _heading.short : _heading.regular);
    peek = showDetails && !short && remaining > 1;
    previewBottom = peek ? end : end - _previewInset;

    // Keep the accessible 48 dp "Up next" opener visible when exactly one track remains.
    final canHideQueueHeading = showDetails && !split && !short && remaining != 1;
    // Keep the original preview depth, including the row gap and at least one full tap target.
    final previewHeight = peek ? firstRowHeight.ceilToDouble() + _peekReserve : _previewRow;
    final stackedRest = !showDetails
        ? end - baseAction - _bottomMargin
        : previewBottom -
              baseAction -
              (canHideQueueHeading
                  ? restingQueueOffset + previewHeight
                  : headingOffset + (short ? _targetSize : rowOffset + previewHeight));
    // Compact vertical layout when stacking cannot separate artwork, controls and queue.
    compactStack = !split && stackedRest < safe + _stackClearance + _titleLift.short * factor;
    final compactMin = safe + _compactClearance;
    sliderOffset = compactStack
        ? math.max(
            _slider.min,
            math.min(_slider.max, end - compactMin - _targetSize - stampH - _compactActionReserve),
          )
        : baseSlider;
    actionOffset = compactStack
        ? math.max(_actions.compact, sliderOffset + _targetSize + stampH + _stampGap.compact)
        : baseAction;
    final splitRest = !showDetails
        ? (safe + end - actionOffset) / 2
        : math.max(
            safe + _splitClearance,
            (safe + end - actionOffset - headingOffset - _bottomMargin) / 2,
          );
    // Only the detail layout needs an extra row below the timeline.
    final compactMax = end - actionOffset - (showDetails ? _heading.split : 0);
    rest = split
        ? splitRest
        : compactStack
        ? (compactMax >= compactMin
              ? math.min(compactMax, (compactMin + compactMax) / 2)
              : math.min(compactMax, compactMin))
        : stackedRest;

    inlineHeading =
        showDetails &&
        (compactStack || (split && rest + actionOffset + headingOffset + _targetSize > end));
    hideQueueHeading = canHideQueueHeading && !inlineHeading;
    final normalQueueTop =
        safe +
        _queueControlY +
        actionOffset +
        (hideQueueHeading
            ? restingQueueOffset
            : (short ? headingOffset : 0) + rowOffset + (short ? 0 : _queueSeparation));
    compactQueue =
        !split && showDetails && (compactStack || end - normalQueueTop < _minimumQueueHeight);
    distance = math.max(1.0, restingTop - inset);
    range = math.max(_minimumPullRange, rest - safe - _queueControlY);
    maxDetent = showDetails && (remaining > 0 || canShowLyrics) ? 2 : 1;
  }
}

/// Interpolated per-frame geometry and opacities for the player sheet.
class SheetFrame {
  // Normalized windows on the collapsed → expanded leg. The ring hands off
  // to the timeline before the header actions finish appearing.
  static const _spreadEnd = .27;
  static const _transfer = (.12, .36);
  static const _controls = (.29, .55);
  static const _topActions = (.52, .92);
  static const _artExpansionEnd = .24;
  static const _squareTopStart = .82;
  static const _titleHorizontal = (.08, .38);
  static const _titleVertical = (.19, .52);
  static const _titleGrowth = (.26, .94);
  static const _favoriteTravel = (.085, .35);
  static const _playGrowth = (.25, .94);
  static const _playTravel = (.29, .80);

  // Pixel offsets from the leading/trailing safe edges at each stop.
  static const _entranceSlide = 12.0;
  static const _miniTrailing = 92.0;
  static const _panelInset = 18.0;
  static const _expandedRadius = (top: 38.0, bottom: 36.0);
  static const _titleStart = (mini: 86.0, expanded: 22.0, header: 70.0);
  static const _titleSize = (expanded: 42.0, detail: 30.0, header: 22.0);
  static const _initialTitleLift = 65.0;
  static const _favoriteEnd = (mini: 125.0, expanded: 42.0, compact: 138.0, queue: 102.0);
  static const _favoriteClearance = 32.0;
  static const _playEnd = (mini: 48.0, expanded: 64.0, queue: 43.0);
  static const _playDiameter = (compact: 64.0, short: 84.0, regular: 98.0);
  static const _playShrink = (compact: 6.0, queue: 26.0, lyrics: 14.0);
  static const _lyricsChipWidth = 120.0;
  static const _liftedHeading = (compact: 60.0, regular: 46.0);
  static const _liftedRowOffset = 50.0;
  static const _headingFade = (split: 6.0, short: 12.0, regular: 24.0);
  static const _inlineFadeStart = .45;
  static const _settledTolerance = .5;

  double _window((double, double) bounds) => phase(bounds.$1, bounds.$2);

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
    spread = phase(0, _spreadEnd);
    transfer = _window(_transfer);
    controls = _window(_controls);
    topActions = _window(_topActions);

    final origin = m.restingTop + _entranceSlide * (1 - Curves.easeOutCubic.transform(entrance));
    top = mix(origin, m.inset) - m.inset * q;
    words = q * lyricsBlend;
    lyricsFlight = Curves.easeInOutCubic.transform(words);
    compactQueueLift = m.compactQueue ? Curves.easeInOut.transform(q) * (1 - lyricsBlend) : 0.0;
    queueLift = m.split ? Curves.easeInOut.transform(q) * (1 - lyricsBlend) : compactQueueLift;
    headerMeta = m.compactStack ? 1.0 : compactQueueLift;

    final restingControlY = mix(origin + m.bar / 2, m.rest);
    final queueControlY = m.compactQueue ? m.safe + _compactStrip / 2 : m.safe + _queueControlY;
    final lyricsControlY = m.compactStack ? m.rest : m.lyricsControlY;
    controlY = mix(
      restingControlY,
      m.split ? m.rest : mix(queueControlY, lyricsControlY, lyricsBlend),
      q,
    );
    right = mix(m.width - m.trailing - _miniTrailing, m.artEnd, spread);
    left = mix(m.start + AppSpace.gutterMax, 0, spread);
    controlLeft = mix(m.start, m.divide, spread) + AppSpace.gutterMax;
    bottom =
        (m.split
            ? mix(origin + m.bar / 2, m.height)
            : mix(controlY, m.safe + _compactStrip, compactQueueLift)) +
        m.bar / 2 * (1 - spread);
    panelTop = top + mix(m.inset > 0 ? _panelInset : m.safe, m.safe, q);
    radius =
        mix(AppRadius.card, _expandedRadius.top, spread) *
        (1 - (m.inset > 0 ? q : phase(_squareTopStart, 1)));
    art = Rect.fromLTRB(
      mix(m.start + _miniArt.left, 0, spread),
      top + (m.bar - _miniArt.side) / 2 * (1 - spread),
      mix(m.start + (_miniArt.left + _miniArt.side), right, phase(0, _artExpansionEnd)),
      bottom - (m.bar - _miniArt.side) / 2 * (1 - spread),
    );
    titleX =
        m.start +
        mix(
          _titleStart.mini,
          mix(_titleStart.expanded, _titleStart.header, headerMeta),
          _window(_titleHorizontal),
        );
    titleY = mix(
      (top + bottom) / 2,
      m.split
          ? m.splitTitleY
          : mix(
              controlY -
                  mix(_initialTitleLift, m.expandedTitleLift, _window(_titleGrowth)) +
                  q * m.detailTitleNudge,
              m.safe + _targetSize / 2,
              headerMeta,
            ),
      _window(_titleVertical),
    );

    final compactFav = m.showDetails
        ? mix(
            m.width - m.trailing - _favoriteEnd.compact,
            m.width - m.trailing - _favoriteEnd.queue,
            compactQueueLift,
          )
        : m.width - m.trailing - _favoriteEnd.expanded;
    favoriteX = mix(
      m.width - m.trailing - _favoriteEnd.mini,
      mix(m.width - m.artPadding - _favoriteEnd.expanded, compactFav, headerMeta),
      _window(_favoriteTravel),
    );
    playSize =
        mix(
          _miniPlaySize,
          m.compactStack
              ? _playDiameter.compact
              : (m.short ? _playDiameter.short : _playDiameter.regular),
          _window(_playGrowth),
        ) -
        (m.compactQueue
            ? (m.compactStack ? _playShrink.compact : _playShrink.queue) * compactQueueLift +
                  q * lyricsBlend * (m.compactStack ? _playShrink.compact : _playShrink.lyrics)
            : q * (m.compactStack ? _playShrink.compact : _playShrink.lyrics));
    playX = mix(
      m.width - m.trailing - _playEnd.mini,
      mix(
        m.width - m.trailing - _playEnd.expanded,
        m.width - m.trailing - _playEnd.queue,
        compactQueueLift,
      ),
      _window(_playTravel),
    );
    titleSize = mix(mix(_titleSize.expanded, _titleSize.detail, q), _titleSize.header, headerMeta);
    frame = BorderRadius.vertical(
      top: Radius.circular(radius),
      bottom: Radius.circular(mix(AppRadius.card, _expandedRadius.bottom, spread)),
    );
    enabled = !dragging && (p == 1 || (target == 1 && top - m.inset < _settledTolerance));
    actionTop = controlY + m.actionOffset;
    final lyricsWidth = m.short ? _targetSize : _lyricsChipWidth;
    final lyricsOriginTop =
        mix(restingControlY, m.split ? m.rest : queueControlY, q) + m.actionOffset;
    lyricsLeft = mix(
      controlLeft,
      m.width - m.artPadding - AppSpace.gutterMax - lyricsWidth,
      lyricsFlight,
    );
    lyricsTop = mix(lyricsOriginTop, panelTop, lyricsFlight);

    final lift = m.short ? 0.0 : Curves.easeInOut.transform(q) * (1 - lyricsBlend);
    final restingHeadingTop =
        actionTop + (m.inlineHeading || m.hideQueueHeading ? 0.0 : m.headingOffset * (1 - lift));
    final liftedHeadingTop = m.compactQueue
        ? m.safe + _liftedHeading.compact
        : controlY + _liftedHeading.regular;
    headingTop = mix(restingHeadingTop, liftedHeadingTop, queueLift);
    queueTop = m.hideQueueHeading
        ? headingTop + mix(SheetMetrics.restingQueueOffset, _liftedRowOffset, compactQueueLift)
        : headingTop +
              mix(SheetMetrics.rowOffset, _liftedRowOffset, compactQueueLift) +
              _queueSeparation * lift;
    final headingRamp = m.inlineHeading
        ? math.min(_headingFade.split, math.max(1.0, m.end - m.rest - m.actionOffset - _targetSize))
        : (m.split ? _headingFade.split : (m.short ? _headingFade.short : _headingFade.regular));
    final revealAnchor = m.hideQueueHeading ? queueTop : headingTop + _targetSize;
    headingVisibility = Curves.easeInOut.transform(
      ((m.end - revealAnchor) / headingRamp).clamp(0, 1),
    );
    inlineClear = m.inlineHeading
        ? 1 -
              Curves.easeOut.transform(
                ((queueLift - _inlineFadeStart) / (1 - _inlineFadeStart)).clamp(0, 1),
              )
        : 0.0;
    titleWidth = math.max(1.0, favoriteX - _favoriteClearance - titleX);
    artEdge = ((art.right - titleX) / titleWidth).clamp(0.0, 1.0);
    backdropHeight = p < _spreadEnd ? m.height : top + radius;
  }
}
