import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../music/artwork_cards.dart';
import '../music/category_blocks.dart';
import '../music/track_actions.dart';
import '../music/track_rows.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'edge_fade.dart';

class MusicHome extends StatelessWidget {
  const MusicHome({
    super.key,
    required this.scroll,
    required this.header,
    required this.bannerHeight,
    required this.tracks,
    required this.current,
    this.playbackIdentity,
    required this.playing,
    required this.play,
    required this.favorite,
  });

  final ScrollController scroll;
  final double header, bannerHeight;
  final List<Track> tracks;
  final Track? current;
  final Object? playbackIdentity;
  final bool playing;
  final VoidCallback? Function(Track) play, favorite;

  bool get featured => tracks.length >= 5;

  static double bannerOpacity(double remaining) => ((remaining - 24) / 96).clamp(0.0, 1.0);
  static double _bannerBottom(TextScaler scaler) => 56 + math.max(0.0, scaler.scale(16) - 16);

  static List<(String, TextStyle, int)> _bannerLines(Strings s, TextTheme text, Track lead) => [
    (s.discovery.toUpperCase(), text.labelSmall!.copyWith(color: Colors.white), 1),
    (lead.title, text.displayMedium!.copyWith(color: Colors.white), 2),
    (
      lead.artist,
      text.titleMedium!.copyWith(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w500),
      1,
    ),
  ];

  /// Reserves the measured banner text height while keeping a floor for short titles.
  static double bannerHeightFor(
    BuildContext context, {
    required double header,
    required double width,
    required Track lead,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final maxW = width - 2 * compactGutter(width) - 14;
    var needed = header + _bannerBottom(scaler) + 3;
    for (final (value, style, maxLines) in _bannerLines(
      Strings.of(context),
      Theme.of(context).textTheme,
      lead,
    )) {
      needed += measureText(context, value, style, maxWidth: maxW, maxLines: maxLines).height;
    }
    return math.max(math.max(320.0, header + 64 + 8 * scaler.scale(16)), needed.ceilToDouble());
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final actions = TrackActions(
      current: current,
      playbackIdentity: playbackIdentity,
      playing: playing,
      play: play,
      favorite: favorite,
    );

    return LayoutBuilder(
      builder: (context, bounds) {
        final gutter = compactGutter(bounds.maxWidth);
        final repeatEnd = tracks.length >= 8 ? 4 : 3;
        final wideIndex = repeatEnd + 2;
        final hasWide = tracks.length > wideIndex;
        final moreStart = hasWide ? wideIndex + 1 : repeatEnd + 2;

        MediaCardItem playableCard(Track track, {bool artist = false}) => MediaCardItem(
          title: artist ? track.artist : track.title,
          subtitle: artist ? null : track.artist,
          artworkAsset: track.artworkAsset,
          pressIdentity: actions.playIdentity(track),
          onTap: actions.play(track),
          selected: actions.isSelected(track),
          active: actions.isActive(track),
          semanticLabel: artist ? track.artist : null,
        );

        // Lead with tracks distinct from the adjacent For you wide card and Off the radar rows.
        final seenIds = <String>{};
        final picks = tracks.length >= 6
            ? [
                for (var i = moreStart - 2; i >= 0; i--)
                  if (seenIds.add(tracks[i].id)) tracks[i],
                for (var i = tracks.length - 1; i >= moreStart - 1; i--)
                  if (seenIds.add(tracks[i].id)) tracks[i],
              ]
            : const <Track>[];
        final seenArtists = <String>{};
        final artists = tracks.length >= 6
            ? [
                for (final track in tracks)
                  if (seenArtists.add(track.artist)) track,
              ]
            : const <Track>[];
        final forYouTracks = featured
            ? [if (hasWide) tracks[wideIndex], tracks[repeatEnd], tracks[repeatEnd + 1]]
            : const <Track>[];

        return FeedViewport(
          height: bounds.maxHeight,
          scroll: scroll,
          header: header,
          gutter: gutter,
          child: ScrollNotificationObserver(
            child: CustomScrollView(
              controller: scroll,
              slivers: [
                SliverToBoxAdapter(
                  child: featured
                      ? _ScrollBanner(
                          scroll: scroll,
                          header: header,
                          bannerHeight: bannerHeight,
                          width: bounds.maxWidth,
                          gutter: gutter,
                          lead: tracks.first,
                          actionIdentity: actions.playIdentity(tracks.first),
                          active: actions.isActive(tracks.first),
                          onPlay: actions.play(tracks.first),
                        )
                      : SizedBox(height: header),
                ),
                if (featured) ...[
                  SliverFeedHeading(title: s.repeat, top: 0),
                  if (tracks.length >= 8)
                    SliverToBoxAdapter(
                      child: TrackColumnsCarousel.actions(
                        tracks: tracks.sublist(1, 7),
                        actions: actions,
                        maxWidth: bounds.maxWidth,
                      ),
                    )
                  else
                    SliverTrackRowGroup.actions(
                      tracks: tracks.sublist(1, repeatEnd),
                      actions: actions,
                    ),
                  SliverFeedHeading(title: s.forYou),
                  SliverToBoxAdapter(
                    child: WeightedCardCarousel(
                      maxWidth: bounds.maxWidth,
                      items: [for (final track in forYouTracks) playableCard(track)],
                    ),
                  ),
                  if (artists.isNotEmpty) ...[
                    SliverFeedHeading(title: s.artists),
                    SliverToBoxAdapter(
                      child: ArtworkShelf(
                        maxWidth: bounds.maxWidth,
                        artistCards: true,
                        items: [for (final lead in artists) playableCard(lead, artist: true)],
                      ),
                    ),
                  ],
                  if (picks.isNotEmpty) ...[
                    SliverFeedHeading(title: s.quickPicks),
                    SliverToBoxAdapter(
                      child: ArtworkShelf(
                        listKey: const ValueKey('quick-picks-shelf'),
                        maxWidth: bounds.maxWidth,
                        items: [for (final track in picks) playableCard(track)],
                      ),
                    ),
                  ],
                  if (tracks.length > moreStart) ...[
                    SliverFeedHeading(title: s.more),
                    SliverTrackRowGroup.actions(
                      tracks: tracks.sublist(moreStart),
                      actions: actions,
                      bottom: AppSpace.feedBottom,
                    ),
                  ] else
                    const SliverToBoxAdapter(child: SizedBox(height: AppSpace.feedBottom)),
                ] else if (tracks.isNotEmpty)
                  SliverTrackRowGroup.actions(
                    tracks: tracks,
                    actions: actions,
                    bottom: AppSpace.feedBottom,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Hero banner driven by [ValueNotifier] leaves so scrolling performs zero
/// per-pixel `setState()` rebuilds and never unmounts/remounts [CoverBackdrop].
class _ScrollBanner extends StatefulWidget {
  const _ScrollBanner({
    required this.scroll,
    required this.header,
    required this.bannerHeight,
    required this.width,
    required this.gutter,
    required this.lead,
    required this.actionIdentity,
    required this.active,
    required this.onPlay,
  });

  final ScrollController scroll;
  final double header, bannerHeight, width, gutter;
  final Track lead;
  final Object actionIdentity;
  final bool active;
  final VoidCallback? onPlay;

  @override
  State<_ScrollBanner> createState() => _ScrollBannerState();
}

class _ScrollBannerState extends State<_ScrollBanner> {
  final _bannerAlpha = ValueNotifier<double>(1.0);
  final _copyAlpha = ValueNotifier<double>(1.0);
  final _actionAlpha = ValueNotifier<double>(1.0);
  final _actionFocus = FocusNode(canRequestFocus: false, descendantsAreFocusable: true);
  Listenable? _metrics;
  bool _pendingActionVisible = true;
  bool _actionFocusSyncScheduled = false;

  (double, double, double) _computeAlphas() {
    final offset = widget.scroll.positions.length == 1 ? widget.scroll.offset : 0.0;
    final remaining = widget.bannerHeight - widget.header - offset;
    final bannerAlpha = MusicHome.bannerOpacity(remaining);
    if (bannerAlpha == 0) return (0.0, 0.0, 0.0);
    final copyAlpha = (1 - offset / 76).clamp(0.0, 1.0) * bannerAlpha;
    final actionAlpha = ((remaining - 64) / 42).clamp(0.0, 1.0) * bannerAlpha;
    return (bannerAlpha, copyAlpha, actionAlpha);
  }

  void _applyAlphas(double b, double c, double a) {
    if (_bannerAlpha.value != b) _bannerAlpha.value = b;
    if (_copyAlpha.value != c) _copyAlpha.value = c;
    if (_actionAlpha.value != a) _actionAlpha.value = a;
  }

  void _sync() {
    if (!mounted) return;
    final (b, c, a) = _computeAlphas();
    _applyAlphas(b, c, a);
  }

  void _setActionVisible(bool visible) {
    _pendingActionVisible = visible;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      if (_actionFocusSyncScheduled) return;
      _actionFocusSyncScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _actionFocusSyncScheduled = false;
        if (mounted) _actionFocus.descendantsAreFocusable = _pendingActionVisible;
      });
      return;
    }
    if (mounted) _actionFocus.descendantsAreFocusable = visible;
  }

  @override
  void initState() {
    super.initState();
    final (b, c, a) = _computeAlphas();
    _applyAlphas(b, c, a);
    _pendingActionVisible = a > _RenderBannerFadeLeaf.hiddenThreshold;
    _actionFocus.descendantsAreFocusable = _pendingActionVisible;
    widget.scroll.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextMetrics = FeedViewport.bannerMetricsOf(context);
    if (nextMetrics != _metrics) {
      _metrics?.removeListener(_sync);
      _metrics = nextMetrics;
      _metrics?.addListener(_sync);
    }
  }

  @override
  void didUpdateWidget(_ScrollBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scroll != widget.scroll) {
      oldWidget.scroll.removeListener(_sync);
      widget.scroll.addListener(_sync);
    }
    if (oldWidget.scroll != widget.scroll ||
        oldWidget.header != widget.header ||
        oldWidget.bannerHeight != widget.bannerHeight) {
      _sync();
    }
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_sync);
    _metrics?.removeListener(_sync);
    _actionFocus.dispose();
    _bannerAlpha.dispose();
    _copyAlpha.dispose();
    _actionAlpha.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;
    final s = Strings.of(context);
    final lines = MusicHome._bannerLines(s, theme.textTheme, widget.lead);
    final bottom = MusicHome._bannerBottom(MediaQuery.textScalerOf(context));

    return SizedBox(
      height: widget.bannerHeight,
      child: Stack(
        children: [
          Positioned.fill(
            bottom: 28,
            child: ClipRSuperellipse(
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(AppRadius.banner)),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    child: CoverBackdrop(
                      artworkAsset: widget.lead.artworkAsset,
                      banner: true,
                      decodeWidth: widget.width,
                    ),
                  ),
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _BannerScrimPainter(color: canvas, bannerAlpha: _bannerAlpha),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            top: widget.header,
            left: widget.gutter + 8,
            right: widget.gutter + 6,
            bottom: bottom,
            child: _BannerFadeLeaf(
              alpha: _copyAlpha,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  ellipsizedText(lines[0].$1, lines[0].$2),
                  const SizedBox(height: 3),
                  Flexible(child: ellipsizedText(lines[1].$1, lines[1].$2, maxLines: 2)),
                  ellipsizedText(lines[2].$1, lines[2].$2),
                ],
              ),
            ),
          ),
          Positioned(
            right: math.max(0.0, widget.gutter - 4),
            bottom: 0,
            child: Focus.withExternalFocusNode(
              focusNode: _actionFocus,
              includeSemantics: false,
              child: _BannerFadeLeaf(
                alpha: _actionAlpha,
                onVisibility: _setActionVisible,
                child: ExpressivePillButton(
                  onPressed: widget.onPlay,
                  actionIdentity: widget.actionIdentity,
                  minimumSize: const Size(128, 54),
                  padding: const EdgeInsets.symmetric(horizontal: 17),
                  textStyle: theme.textTheme.titleMedium,
                  background: colors.primary,
                  foreground: colors.onPrimary,
                  disabledBackground: colors.primary.withValues(alpha: .38),
                  disabledForeground: colors.onPrimary.withValues(alpha: .38),
                  haloColor: canvas,
                  haloInset: 4,
                  restingRadius: AppRadius.capsule,
                  pressedRadius: 14,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        widget.active ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        size: 24,
                      ),
                      const SizedBox(width: 8),
                      Text(widget.active ? s.pause : s.listen),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BannerScrimPainter extends CustomPainter {
  _BannerScrimPainter({required this.color, required this.bannerAlpha})
    : super(repaint: bannerAlpha);

  final Color color;
  final ValueListenable<double> bannerAlpha;
  final Paint _paint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final scrimAlpha = (1.0 - bannerAlpha.value).clamp(0.0, 1.0);
    if (scrimAlpha <= 0.0) return;
    _paint.color = color.withValues(alpha: scrimAlpha);
    canvas.drawRect(Offset.zero & size, _paint);
  }

  @override
  bool shouldRepaint(_BannerScrimPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.bannerAlpha != bannerAlpha;
}

/// Paint-time opacity, pointer, and semantics gate driven directly by a
/// [ValueListenable<double>] without per-pixel widget rebuilds.
class _BannerFadeLeaf extends SingleChildRenderObjectWidget {
  const _BannerFadeLeaf({required this.alpha, this.onVisibility, required super.child});

  final ValueListenable<double> alpha;
  final ValueChanged<bool>? onVisibility;

  @override
  _RenderBannerFadeLeaf createRenderObject(BuildContext context) =>
      _RenderBannerFadeLeaf(alpha, onVisibility);

  @override
  void updateRenderObject(BuildContext context, _RenderBannerFadeLeaf renderObject) {
    renderObject
      ..alpha = alpha
      ..onVisibility = onVisibility;
  }
}

class _RenderBannerFadeLeaf extends RenderProxyBox {
  _RenderBannerFadeLeaf(this._alpha, this.onVisibility);

  static const double hiddenThreshold = 0.01;

  ValueListenable<double> _alpha;
  ValueChanged<bool>? onVisibility;
  bool _visible = true;
  final _opacityLayer = LayerHandle<OpacityLayer>();

  ValueListenable<double> get alpha => _alpha;
  set alpha(ValueListenable<double> value) {
    if (_alpha == value) return;
    if (attached) _alpha.removeListener(_onAlphaChanged);
    _alpha = value;
    if (attached) {
      _alpha.addListener(_onAlphaChanged);
      _onAlphaChanged();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _alpha.addListener(_onAlphaChanged);
    _visible = _alpha.value > hiddenThreshold;
    onVisibility?.call(_visible);
  }

  @override
  void detach() {
    _alpha.removeListener(_onAlphaChanged);
    super.detach();
  }

  @override
  void dispose() {
    _opacityLayer.layer = null;
    super.dispose();
  }

  @override
  bool get alwaysNeedsCompositing => false;

  void _onAlphaChanged() {
    final nextVisible = _alpha.value > hiddenThreshold;
    if (nextVisible != _visible) {
      _visible = nextVisible;
      markNeedsSemanticsUpdate();
      onVisibility?.call(_visible);
    }
    markNeedsPaint();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _visible && super.hitTest(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_visible) super.visitChildrenForSemantics(visitor);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final value = _alpha.value;
    if (value <= hiddenThreshold) {
      _opacityLayer.layer = null;
      return;
    }
    if (value >= 0.99) {
      _opacityLayer.layer = null;
      super.paint(context, offset);
      return;
    }
    _opacityLayer.layer = context.pushOpacity(
      offset,
      (value * 255).round(),
      super.paint,
      oldLayer: _opacityLayer.layer,
    );
  }
}
