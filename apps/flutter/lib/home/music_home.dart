import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import 'edge_fade.dart';

/// Horizontal inset that keeps the two header groups apart on narrow screens.
double compactGutter(double width) => math.min(14.0, math.max(0.0, (width - 264.0) / 2));

/// Measures a text string using the same accessibility overrides as [Text].
Size measureText(
  BuildContext context,
  String value,
  TextStyle style, {
  double maxWidth = double.infinity,
  int maxLines = 1,
}) {
  final m = MediaQuery.of(context);
  final painter = TextPainter(
    text: TextSpan(
      text: value,
      style: style.copyWith(
        fontWeight: m.boldText ? FontWeight.bold : null,
        height: m.lineHeightScaleFactorOverride,
        letterSpacing: m.letterSpacingOverride,
        wordSpacing: m.wordSpacingOverride,
      ),
    ),
    textDirection: Directionality.of(context),
    textScaler: m.textScaler,
    locale: Localizations.maybeLocaleOf(context),
    maxLines: maxLines,
    ellipsis: maxWidth.isFinite ? '…' : null,
  )..layout(maxWidth: maxWidth);
  final size = painter.size;
  painter.dispose();
  return size;
}

const _cardShade = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Colors.transparent, Color(0x22000000), Colors.black87],
);
const _bannerShade = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  stops: [0, .43, 1],
  colors: [Color(0x9e000000), Colors.transparent, Color(0xb0000000)],
);
const _bannerGlow = LinearGradient(
  begin: Alignment.bottomLeft,
  end: Alignment.topRight,
  colors: [Color(0xc0000000), Colors.transparent],
  stops: [.05, .64],
);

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

  Object _playIdentity(Track t) =>
      (playbackIdentity, current?.id, t.id, current?.id == t.id && playing);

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
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final activeId = playing && current != null && play(current!) != null ? current!.id : null;

    Widget trackRow(Track track, {required bool first, required bool last}) {
      final active = activeId == track.id;
      final onPlay = play(track);
      final cover = ClipRSuperellipse(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(first ? 15 : 10),
          bottom: Radius.circular(last ? 15 : 10),
        ),
        child: active
            ? SizedBox.square(
                dimension: 50,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (track.artworkAsset != null)
                      Cover(asset: track.artworkAsset, size: 50)
                    else
                      ColoredBox(color: colors.surfaceContainerHigh),
                    _Equalizer(header: header),
                  ],
                ),
              )
            : Cover(asset: track.artworkAsset, size: 50),
      );
      return EdgeActions(
        header: header,
        kind: EdgeKind.row,
        first: first,
        last: last,
        child: Material(
          color: colors.surface,
          shape: g2Border(
            BorderRadius.vertical(
              top: Radius.circular(first ? 24 : 9),
              bottom: Radius.circular(last ? 24 : 9),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: PressGuard(
            // Cancel both recognizers together: a canceled heart must not
            // leave its parent as the sole winner of the tap.
            identity: (_playIdentity(track), track.liked),
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 9),
              selected: track.id == current?.id,
              minTileHeight: 68,
              horizontalTitleGap: 13,
              leading: cover,
              title: Semantics(
                value: active ? s.playing : null,
                child: _singleLine(track.title, text.titleMedium),
              ),
              subtitle: _singleLine(track.artist, text.bodyMedium),
              enabled: onPlay != null,
              onTap: onPlay,
              trailing: ExpressiveIconButton(
                tooltip: track.liked ? s.removeFavorite : s.addFavorite,
                selected: track.liked,
                onPressed: favorite(track),
                background: Colors.transparent,
                foreground: track.liked ? colors.primary : colors.onSurfaceVariant,
                icon: const Icon(Icons.favorite_border_rounded),
                selectedIcon: const Icon(Icons.favorite_rounded),
              ),
            ),
          ),
        ),
      );
    }

    Widget card(Track track, double height) {
      final active = activeId == track.id;
      final onPlay = play(track);
      return SizedBox(
        height: height,
        child: RepaintBoundary(
          child: EdgeActions(
            header: header,
            kind: EdgeKind.card,
            child: Semantics(
              button: true,
              enabled: onPlay != null,
              selected: track.id == current?.id,
              onTapHint: active ? s.pause : s.play,
              label: '${track.title}, ${track.artist}',
              value: active ? s.playing : null,
              onTap: onPlay,
              excludeSemantics: true,
              child: ClipRSuperellipse(
                borderRadius: BorderRadius.circular(24),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _photo(track),
                    if (active) _Equalizer(card: true, header: header),
                    Container(
                      padding: const EdgeInsets.all(14),
                      alignment: Alignment.bottomLeft,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _singleLine(
                            track.title,
                            text.titleLarge!.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          _singleLine(track.artist, text.bodyMedium!.copyWith(color: Colors.white)),
                        ],
                      ),
                    ),
                    if (onPlay == null) const ColoredBox(color: Colors.black38),
                    Material(
                      type: MaterialType.transparency,
                      child: PressGuard(
                        identity: _playIdentity(track),
                        child: InkWell(onTap: onPlay),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget quickPick(Track track, double coverSize, TextStyle titleStyle, TextStyle artistStyle) {
      final active = activeId == track.id;
      final onPlay = play(track);
      return Semantics(
        button: true,
        enabled: onPlay != null,
        selected: track.id == current?.id,
        onTapHint: active ? s.pause : s.play,
        label: '${track.title}, ${track.artist}',
        value: active ? s.playing : null,
        onTap: onPlay,
        excludeSemantics: true,
        child: SizedBox(
          width: coverSize,
          child: Material(
            type: MaterialType.transparency,
            child: PressGuard(
              identity: _playIdentity(track),
              child: InkWell(
                customBorder: g2Border(BorderRadius.circular(22)),
                onTap: onPlay,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox.square(
                      dimension: coverSize,
                      child: ClipRSuperellipse(
                        borderRadius: BorderRadius.circular(22),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (track.artworkAsset != null)
                              Image(
                                image: Cover.thumbnail(context, track.artworkAsset!, coverSize),
                                fit: BoxFit.cover,
                                excludeFromSemantics: true,
                              )
                            else
                              ColoredBox(color: colors.surfaceContainerHigh),
                            if (active) _Equalizer(card: true, centered: true, header: header),
                            if (onPlay == null) const ColoredBox(color: Colors.black38),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _singleLine(track.title, titleStyle),
                    const SizedBox(height: 2),
                    _singleLine(track.artist, artistStyle),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, bounds) {
        final compact = bounds.maxWidth < 360 || scale > 1.3;
        final gutter = compactGutter(bounds.maxWidth);
        final cardHeight = math.max(bounds.maxWidth.clamp(360.0, 460.0) * .4, 150 * scale);
        final horizontal = EdgeInsets.symmetric(horizontal: gutter);
        final repeatEnd = tracks.length >= 8 ? 4 : 3;
        final wideIndex = repeatEnd + 2;
        final hasWide = tracks.length > wideIndex;
        final moreStart = hasWide ? wideIndex + 1 : repeatEnd + 2;

        List<Track> quickPicks() {
          final seen = <String>{};
          final picks = <Track>[];
          void add(int index) {
            final track = tracks[index];
            if (seen.add(track.id)) picks.add(track);
          }

          // Lead with tracks distinct from the adjacent For you wide card and Off the radar rows.
          for (var i = moreStart - 2; i >= 0; i--) {
            add(i);
          }
          for (var i = tracks.length - 1; i >= moreStart - 1; i--) {
            add(i);
          }
          return picks;
        }

        final pickCover = bounds.maxWidth < 340 ? 116.0 : 132.0;
        final pickTitleStyle = text.titleMedium!.copyWith(fontSize: 14);
        final pickArtistStyle = text.bodyMedium!;
        final pickTitleHeight = measureText(context, 'Ag', pickTitleStyle, maxLines: 1).height;
        final pickArtistHeight = measureText(context, 'Ag', pickArtistStyle, maxLines: 1).height;
        final pickShelfHeight = (pickCover + 8 + pickTitleHeight + 2 + pickArtistHeight)
            .ceilToDouble();

        Widget heading(String name, {double top = 0}) => SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter + 6, top, gutter + 6, 11),
          sliver: SliverToBoxAdapter(
            child: RepaintBoundary(
              child: EdgeTuck(
                header: header,
                kind: EdgeKind.label,
                child: Text(name, style: text.headlineSmall),
              ),
            ),
          ),
        );

        Widget rowGroup(List<Track> group, {double bottom = 0}) => SliverPadding(
          padding: horizontal.copyWith(bottom: math.max(0, bottom - 2)),
          sliver: SliverList.builder(
            itemCount: group.length,
            itemBuilder: (_, i) => Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: trackRow(group[i], first: i == 0, last: i == group.length - 1),
            ),
          ),
        );

        final picks = tracks.length >= 6 ? quickPicks() : const <Track>[];

        return FeedViewport(
          height: bounds.maxHeight,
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
                          gutter: gutter,
                          lead: tracks.first,
                          actionIdentity: _playIdentity(tracks.first),
                          active: activeId == tracks.first.id,
                          onPlay: play(tracks.first),
                        )
                      : SizedBox(height: header),
                ),
                if (featured) ...[
                  heading(s.repeat),
                  rowGroup(tracks.sublist(1, repeatEnd)),
                  heading(s.forYou, top: 19),
                  SliverPadding(
                    padding: horizontal,
                    sliver: SliverToBoxAdapter(
                      child: compact
                          ? Column(
                              spacing: 12,
                              children: [
                                card(tracks[repeatEnd], cardHeight),
                                card(tracks[repeatEnd + 1], cardHeight),
                              ],
                            )
                          : Row(
                              spacing: 10,
                              children: [
                                Expanded(flex: 6, child: card(tracks[repeatEnd], cardHeight)),
                                Expanded(flex: 4, child: card(tracks[repeatEnd + 1], cardHeight)),
                              ],
                            ),
                    ),
                  ),
                  if (hasWide)
                    SliverPadding(
                      padding: horizontal.copyWith(top: 22),
                      sliver: SliverToBoxAdapter(child: card(tracks[wideIndex], cardHeight + 48)),
                    ),
                  if (picks.isNotEmpty) ...[
                    heading(s.quickPicks, top: 21),
                    SliverToBoxAdapter(
                      child: RepaintBoundary(
                        child: EdgeActions(
                          header: header,
                          kind: EdgeKind.card,
                          radius: 22,
                          child: SizedBox(
                            height: pickShelfHeight,
                            child: ListView.separated(
                              key: const ValueKey('quick-picks-shelf'),
                              scrollDirection: Axis.horizontal,
                              padding: horizontal,
                              itemCount: picks.length,
                              separatorBuilder: (_, _) => const SizedBox(width: 12),
                              itemBuilder: (_, i) =>
                                  quickPick(picks[i], pickCover, pickTitleStyle, pickArtistStyle),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (tracks.length > moreStart) ...[
                    heading(s.more, top: 21),
                    rowGroup(tracks.sublist(moreStart), bottom: 12),
                  ] else
                    const SliverToBoxAdapter(child: SizedBox(height: 12)),
                ] else if (tracks.isNotEmpty)
                  rowGroup(tracks, bottom: 12),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Hero banner that skips widget rebuilds completely once scrolled off-screen
/// and pairs its Listen action with a concentric G2 canvas halo.
class _ScrollBanner extends StatefulWidget {
  const _ScrollBanner({
    required this.scroll,
    required this.header,
    required this.bannerHeight,
    required this.gutter,
    required this.lead,
    required this.actionIdentity,
    required this.active,
    required this.onPlay,
  });

  final ScrollController scroll;
  final double header, bannerHeight, gutter;
  final Track lead;
  final Object actionIdentity;
  final bool active;
  final VoidCallback? onPlay;

  @override
  State<_ScrollBanner> createState() => _ScrollBannerState();
}

class _ScrollBannerState extends State<_ScrollBanner> {
  double _bannerAlpha = 1;
  double _copyAlpha = 1;
  double _actionAlpha = 1;

  (double, double, double) _computeAlphas() {
    final offset = widget.scroll.hasClients ? widget.scroll.offset : 0.0;
    final remaining = widget.bannerHeight - widget.header - offset;
    final bannerAlpha = MusicHome.bannerOpacity(remaining);
    if (bannerAlpha == 0) return (0.0, 0.0, 0.0);
    final copyAlpha = (1 - offset / 76).clamp(0.0, 1.0) * bannerAlpha;
    final actionAlpha = ((remaining - 64) / 42).clamp(0.0, 1.0) * bannerAlpha;
    return (bannerAlpha, copyAlpha, actionAlpha);
  }

  void _sync() {
    final (b, c, a) = _computeAlphas();
    if (b == _bannerAlpha && c == _copyAlpha && a == _actionAlpha) return;
    setState(() {
      _bannerAlpha = b;
      _copyAlpha = c;
      _actionAlpha = a;
    });
  }

  @override
  void initState() {
    super.initState();
    final (b, c, a) = _computeAlphas();
    _bannerAlpha = b;
    _copyAlpha = c;
    _actionAlpha = a;
    widget.scroll.addListener(_sync);
  }

  @override
  void didUpdateWidget(_ScrollBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scroll != widget.scroll) {
      oldWidget.scroll.removeListener(_sync);
      widget.scroll.addListener(_sync);
    }
    if (oldWidget.header != widget.header || oldWidget.bannerHeight != widget.bannerHeight) {
      final (b, c, a) = _computeAlphas();
      _bannerAlpha = b;
      _copyAlpha = c;
      _actionAlpha = a;
    }
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_bannerAlpha == 0) {
      return ExcludeFocus(
        excluding: true,
        child: ExcludeSemantics(excluding: true, child: SizedBox(height: widget.bannerHeight)),
      );
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;
    final s = Strings.of(context);
    final lines = MusicHome._bannerLines(s, theme.textTheme, widget.lead);
    final bottom = MusicHome._bannerBottom(MediaQuery.textScalerOf(context));

    return ExcludeFocus(
      excluding: _actionAlpha == 0,
      child: SizedBox(
        height: widget.bannerHeight,
        child: Stack(
          children: [
            Positioned.fill(
              bottom: 28,
              child: ClipRSuperellipse(
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(32)),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(child: _photo(widget.lead, banner: true)),
                    if (_bannerAlpha < 1)
                      ColoredBox(color: canvas.withValues(alpha: 1 - _bannerAlpha)),
                  ],
                ),
              ),
            ),
            if (_copyAlpha > 0)
              Positioned(
                top: widget.header,
                left: widget.gutter + 8,
                right: widget.gutter + 6,
                bottom: bottom,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    _singleLine(
                      lines[0].$1,
                      lines[0].$2.copyWith(color: Colors.white.withValues(alpha: _copyAlpha)),
                    ),
                    const SizedBox(height: 3),
                    Flexible(
                      child: _singleLine(
                        lines[1].$1,
                        lines[1].$2.copyWith(color: Colors.white.withValues(alpha: _copyAlpha)),
                        maxLines: 2,
                      ),
                    ),
                    _singleLine(
                      lines[2].$1,
                      lines[2].$2.copyWith(color: Colors.white.withValues(alpha: _copyAlpha)),
                    ),
                  ],
                ),
              ),
            if (_actionAlpha > 0)
              Positioned(
                right: 10,
                bottom: 0,
                child: Opacity(
                  opacity: _actionAlpha,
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
                    restingRadius: 27,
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
          ],
        ),
      ),
    );
  }
}

Widget _photo(Track track, {bool banner = false}) => LayoutBuilder(
  builder: (context, size) => Stack(
    fit: StackFit.expand,
    children: [
      track.artworkAsset == null
          ? const ColoredBox(color: Colors.black87)
          : Image(
              image: Cover.thumbnail(context, track.artworkAsset!, size.maxWidth),
              fit: BoxFit.cover,
              excludeFromSemantics: true,
            ),
      DecoratedBox(decoration: BoxDecoration(gradient: banner ? _bannerShade : _cardShade)),
      if (banner) const DecoratedBox(decoration: BoxDecoration(gradient: _bannerGlow)),
    ],
  ),
);

class _Equalizer extends StatefulWidget {
  const _Equalizer({this.card = false, bool? centered, required this.header})
    : centered = centered ?? !card;

  final bool card;
  final bool centered;
  final double header;

  @override
  State<_Equalizer> createState() => _EqualizerState();
}

class _EqualizerState extends State<_Equalizer> with SingleTickerProviderStateMixin {
  late final _beat = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));
  ScrollNotificationObserverState? _scroll;
  bool _reduced = false, _syncScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.sizeOf(context);
    _reduced = MediaQuery.disableAnimationsOf(context);
    _scroll?.removeListener(_onScroll);
    _scroll = ScrollNotificationObserver.of(context)..addListener(_onScroll);
    _scheduleSync();
  }

  @override
  void didUpdateWidget(_Equalizer old) {
    super.didUpdateWidget(old);
    if (old.header != widget.header) _scheduleSync();
  }

  void _onScroll(ScrollNotification _) => _scheduleSync();

  void _scheduleSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (mounted) _sync();
    });
  }

  bool get _visible {
    final render = context.findRenderObject();
    if (render is! RenderBox || !render.hasSize) return false;
    var viewport = RenderAbstractViewport.maybeOf(render);
    if (viewport == null) return true;
    if (viewport is RenderViewportBase && viewport.axis == Axis.horizontal) {
      final left = render.localToGlobal(Offset.zero, ancestor: viewport).dx;
      if (left + render.size.width <= 0 || left >= viewport.paintBounds.width) return false;
      final parent = viewport.parent;
      viewport = parent != null ? RenderAbstractViewport.maybeOf(parent) : null;
      if (viewport == null) return true;
    }
    final top = render.localToGlobal(Offset.zero, ancestor: viewport).dy;
    final bottom = top + render.size.height;
    final inset = widget.card ? 0.0 : 9.0;
    final visibleTop = math.max(top - inset, widget.header);
    final visibleBottom = math.min(bottom + inset, viewport.paintBounds.height);
    final kind = widget.card ? EdgeKind.card : EdgeKind.row;
    final minVisible = edgeCutoff(kind, bottom - top + 2 * inset);
    return visibleBottom - visibleTop > minVisible;
  }

  void _sync() {
    if (_reduced || !_visible) {
      _beat.stop();
    } else if (!_beat.isAnimating) {
      _beat.repeat();
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_onScroll);
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    color: widget.card ? Colors.black26 : Colors.black45,
    alignment: widget.centered ? Alignment.center : const Alignment(0, -.32),
    child: RepaintBoundary(
      child: CustomPaint(
        key: const ValueKey('playing-bars'),
        size: const Size.square(22),
        painter: _Bars(_beat),
      ),
    ),
  );
}

class _Bars extends CustomPainter {
  _Bars(this.beat) : super(repaint: beat);
  final Animation<double> beat;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = Colors.white
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 3;
    final angle = beat.value * 2 * math.pi;
    var x = 2.0;
    for (final (cycles, phase) in const [(3, -1.0), (5, 1.5), (4, .1), (6, -2.4)]) {
      final amp = 5 + 4 * math.sin(angle * cycles + phase);
      canvas.drawLine(Offset(x, 11 - amp), Offset(x, 11 + amp), pen);
      x += 6;
    }
  }

  @override
  bool shouldRepaint(_Bars old) => old.beat != beat;
}

Widget _singleLine(String value, TextStyle? style, {int maxLines = 1}) =>
    Text(value, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: style);
