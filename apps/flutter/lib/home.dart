import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'cover.dart';
import 'playback.g.dart';
import 'strings.dart';

/// Horizontal inset that keeps the two header groups apart on narrow screens.
double compactGutter(double width) => math.min(14.0, math.max(0.0, (width - 264.0) / 2));

// Measure the same styled span that Text builds with accessibility overrides.
Size measureText(
  BuildContext context,
  String value,
  TextStyle style, {
  double maxWidth = double.infinity,
  int maxLines = 1,
}) {
  final painter = TextPainter(
    text: TextSpan(
      text: value,
      style: style.copyWith(
        fontWeight: MediaQuery.boldTextOf(context) ? FontWeight.bold : null,
        height: MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
        letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
        wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
      ),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    maxLines: maxLines,
    ellipsis: maxWidth.isFinite ? '…' : null,
  )..layout(maxWidth: maxWidth);
  final size = painter.size;
  painter.dispose();
  return size;
}

class MusicHome extends StatelessWidget {
  const MusicHome({
    super.key,
    required this.scroll,
    required this.header,
    required this.bannerHeight,
    required this.tracks,
    required this.current,
    required this.playing,
    required this.play,
    required this.favorite,
  });
  final ScrollController scroll;
  final double header, bannerHeight;
  static double bannerOpacity(double remaining) => ((remaining - 24) / 96).clamp(0.0, 1.0);

  static TextStyle _bannerLabelStyle(TextTheme text) =>
      text.labelSmall!.copyWith(color: Colors.white);
  static TextStyle _bannerTitleStyle(TextTheme text) =>
      text.displayMedium!.copyWith(color: Colors.white);
  static TextStyle _bannerArtistStyle(TextTheme text) =>
      text.titleMedium!.copyWith(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w500);
  static double _bannerBottom(TextScaler scaler) => 56 + math.max(0.0, scaler.scale(16) - 16);

  /// Reserve the measured banner text height, keeping the existing floor for
  /// shorter titles. The bottom inset leaves the floating action overlapping
  /// the text column by the same 6 dp as before.
  static double bannerHeightFor(
    BuildContext context, {
    required double header,
    required double width,
    required Track lead,
  }) {
    final s = Strings.of(context);
    final text = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    final measureWidth = width - 2 * compactGutter(width) - 14;
    double measure(String value, TextStyle style, int lines) =>
        measureText(context, value, style, maxWidth: measureWidth, maxLines: lines).height;

    final label = measure(s.discovery.toUpperCase(), _bannerLabelStyle(text), 1);
    final title = measure(lead.title, _bannerTitleStyle(text), 2);
    final artist = measure(lead.artist, _bannerArtistStyle(text), 1);
    final bottom = _bannerBottom(scaler);
    final required = header + bottom + label + 3 + title + artist;
    final baseline = math.max(320.0, header + 64 + 8 * scaler.scale(16));
    return math.max(baseline, required.ceilToDouble());
  }

  bool get featured => tracks.length >= 5;
  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final text = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    Widget heading(String name) => _FeedWindow(
      header: header,
      part: _FeedPart.label,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 11),
        child: Text(name, style: text.headlineSmall),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final compact = bounds.maxWidth < 360 || scale > 1.3;
        final gutter = compactGutter(bounds.maxWidth);
        final height = math.max(bounds.maxWidth.clamp(360.0, 460.0) * .4, 150 * scale);
        return SingleChildScrollView(
          controller: scroll,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (featured)
                ListenableBuilder(
                  listenable: scroll,
                  child: _banner(context, bannerHeight, gutter),
                  builder: (_, child) {
                    final remaining = bannerHeight - header - scroll.offset;
                    final alpha = bannerOpacity(remaining);
                    final hidden = remaining < 80;
                    return ExcludeFocus(
                      excluding: hidden,
                      child: ExcludeSemantics(
                        excluding: hidden,
                        child: IgnorePointer(
                          ignoring: hidden,
                          child: Opacity(opacity: alpha, child: child),
                        ),
                      ),
                    );
                  },
                )
              else
                SizedBox(height: header),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: gutter),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (featured) ...[
                      heading(s.repeat),
                      _rows(context, tracks.sublist(1, 3)),
                      const SizedBox(height: 21),
                      heading(s.forYou),
                      if (compact) ...[
                        _card(context, tracks[3], height),
                        const SizedBox(height: 12),
                        _card(context, tracks[4], height),
                      ] else
                        Row(
                          spacing: 10,
                          children: [
                            Expanded(flex: 6, child: _card(context, tracks[3], height)),
                            Expanded(flex: 4, child: _card(context, tracks[4], height)),
                          ],
                        ),
                      if (tracks.length > 5) ...[
                        const SizedBox(height: 22),
                        _card(context, tracks[5], height + 48),
                      ],
                      if (tracks.length > 6) ...[
                        const SizedBox(height: 21),
                        heading(s.more),
                        _rows(context, tracks.sublist(6)),
                      ],
                    ] else if (tracks.isNotEmpty)
                      _rows(context, tracks),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _banner(BuildContext context, double height, double gutter) {
    final lead = tracks.first;
    final active = current?.id == lead.id && playing;
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final s = Strings.of(context);
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned.fill(
            bottom: 28,
            child: ClipRSuperellipse(
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(32)),
              child: _Photo(lead, banner: true),
            ),
          ),
          Positioned(
            top: header,
            left: gutter + 8,
            right: gutter + 6,
            bottom: _bannerBottom(MediaQuery.textScalerOf(context)),
            child: ListenableBuilder(
              listenable: scroll,
              builder: (_, child) =>
                  Opacity(opacity: (1 - scroll.offset / 76).clamp(0, 1), child: child),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    s.discovery.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _bannerLabelStyle(text),
                  ),
                  const SizedBox(height: 3),
                  Flexible(
                    child: Text(
                      lead.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: _bannerTitleStyle(text),
                    ),
                  ),
                  Text(
                    lead.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _bannerArtistStyle(text),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            right: 10,
            bottom: 0,
            child: ListenableBuilder(
              listenable: scroll,
              builder: (_, child) {
                final opacity = ((height - header - scroll.offset - 64) / 42).clamp(0.0, 1.0);
                return Opacity(opacity: opacity, child: child);
              },
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  color: theme.scaffoldBackgroundColor,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: FilledButton.icon(
                    onPressed: play(lead),
                    icon: Icon(active ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 24),
                    label: Text(active ? s.pause : s.listen),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(128, 54),
                      padding: const EdgeInsets.symmetric(horizontal: 17),
                      textStyle: text.titleMedium,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _rows(BuildContext context, List<Track> group) {
    final theme = Theme.of(context);
    final s = Strings.of(context);
    final track = current;
    final activeId = playing && track != null && play(track) != null ? track.id : null;
    return _FeedWindow(
      header: header,
      part: _FeedPart.group,
      child: Column(
        spacing: 2,
        children: [
          for (final t in group)
            _FeedWindow(
              header: header,
              part: _FeedPart.row,
              child: Material(
                color: theme.colorScheme.surface,
                shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(9)),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 9),
                  selected: t.id == current?.id,
                  minTileHeight: 68,
                  horizontalTitleGap: 13,
                  leading: _FeedWindow(
                    header: header,
                    part: _FeedPart.artwork,
                    child: SizedBox.square(
                      dimension: 50,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (t.artworkAsset != null || activeId != t.id)
                            Cover(asset: t.artworkAsset, size: 50)
                          else
                            ColoredBox(color: theme.colorScheme.surfaceContainerHigh),
                          if (activeId == t.id) const _Equalizer(),
                        ],
                      ),
                    ),
                  ),
                  title: Semantics(
                    value: activeId == t.id ? s.playing : null,
                    child: Text(
                      t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  subtitle: Text(
                    t.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                  enabled: play(t) != null,
                  onTap: play(t),
                  trailing: IconButton(
                    tooltip: t.liked ? s.removeFavorite : s.addFavorite,
                    isSelected: t.liked,
                    onPressed: favorite(t),
                    selectedIcon: const Icon(Icons.favorite_rounded),
                    icon: const Icon(Icons.favorite_border_rounded),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, Track track, double height) {
    final text = Theme.of(context).textTheme;
    final action = play(track);
    final selected = track.id == current?.id;
    final active = selected && playing && action != null;
    final s = Strings.of(context);
    return Semantics(
      button: true,
      enabled: action != null,
      selected: selected,
      onTapHint: selected && playing ? s.pause : s.play,
      label: '${track.title}, ${track.artist}',
      value: active ? s.playing : null,
      onTap: action,
      excludeSemantics: true,
      child: SizedBox(
        height: height,
        child: _FeedWindow(
          header: header,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _Photo(track),
              if (active) const _Equalizer(card: true),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: _FeedWindow(
                    header: header,
                    part: _FeedPart.label,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleLarge!.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyMedium!.copyWith(color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (action == null) const ColoredBox(color: Colors.black38),
              Material(
                type: MaterialType.transparency,
                child: InkWell(onTap: action),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Equalizer extends StatefulWidget {
  const _Equalizer({this.card = false});
  final bool card;

  @override
  State<_Equalizer> createState() => _EqualizerState();
}

class _EqualizerState extends State<_Equalizer> with SingleTickerProviderStateMixin {
  late final _beat = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));

  ScrollPosition? _scroll;
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.of(context).disableAnimations;
    _scroll?.removeListener(_sync);
    _scroll = Scrollable.of(context).position..addListener(_sync);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sync();
    });
  }

  void _sync() {
    // The compact feed keeps off-screen covers mounted. Use the same clip as painting.
    final window = context.findAncestorRenderObjectOfType<_FeedBox>();
    if (_reduced || window == null || !window.hasSize || !window._isVisible) {
      _beat.stop();
    } else if (!_beat.isAnimating) {
      _beat.repeat();
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_sync);
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: widget.card ? Colors.black26 : Colors.black45,
    child: Align(
      alignment: widget.card ? const Alignment(0, -.32) : Alignment.center,
      child: RepaintBoundary(
        child: CustomPaint(
          key: const ValueKey('playing-bars'),
          size: const Size.square(22),
          painter: _Bars(_beat),
        ),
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
      final amplitude = 5 + 4 * math.sin(angle * cycles + phase);
      canvas.drawLine(Offset(x, 11 - amplitude), Offset(x, 11 + amplitude), pen);
      x += 6;
    }
  }

  @override
  bool shouldRepaint(_Bars old) => old.beat != beat;
}

class _Photo extends StatelessWidget {
  const _Photo(this.track, {this.banner = false});
  final Track track;
  final bool banner;

  @override
  Widget build(BuildContext context) {
    final asset = track.artworkAsset;
    return LayoutBuilder(
      builder: (context, size) => Stack(
        fit: StackFit.expand,
        children: [
          if (asset == null)
            const ColoredBox(color: Colors.black87)
          else
            Image.asset(
              asset,
              fit: BoxFit.cover,
              excludeFromSemantics: true,
              cacheWidth: math.max(
                1,
                (size.maxWidth * MediaQuery.devicePixelRatioOf(context)).ceil(),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: banner ? const [0, .43, 1] : null,
                colors: banner
                    ? const [Color(0x9e000000), Colors.transparent, Color(0xb0000000)]
                    : const [Colors.transparent, Color(0x22000000), Colors.black87],
              ),
            ),
          ),
          if (banner)
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomLeft,
                  end: Alignment.topRight,
                  colors: [Color(0xc0000000), Colors.transparent],
                  stops: [.05, .64],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

enum _FeedPart { label, row, artwork, group, card }

// Scroll moves the row relative to the viewport without laying it out again.
// Round group surfaces and fade their contents before the viewport cuts through them.
class _FeedWindow extends SingleChildRenderObjectWidget {
  const _FeedWindow({required this.header, this.part = _FeedPart.card, required super.child});
  final double header;
  final _FeedPart part;
  @override
  RenderObject createRenderObject(BuildContext context) => _FeedBox(header, part);
  @override
  void updateRenderObject(BuildContext context, covariant _FeedBox box) {
    if (box.header != header || box.part != part) {
      box.header = header;
      box.part = part;
      box.markNeedsPaint();
    }
  }
}

class _FeedBox extends RenderProxyBox {
  _FeedBox(this.header, this.part);
  _FeedPart part;
  double header;

  // Fading a child pushes an opacity layer. Ancestor clips must contain that layer.
  @override
  bool get alwaysNeedsCompositing => true;

  Rect get _window {
    final inset = part == _FeedPart.artwork ? 9.0 : 0.0;
    final viewport = RenderAbstractViewport.of(this);
    final y = localToGlobal(Offset.zero, ancestor: viewport).dy;
    return Rect.fromLTRB(
      0,
      header + inset - y,
      size.width,
      viewport.paintBounds.height - inset - y,
    );
  }

  // Keep the text, artwork and controls of a row together as they reach an edge.
  double get _cutoff => switch (part) {
    _FeedPart.label || _FeedPart.row => size.height * .68,
    _FeedPart.artwork => 15,
    _ => 40,
  };
  Rect get _visibleRect => _window.intersect(paintBounds);
  bool get _isVisible => _visibleRect.height > _cutoff;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final rect = _visibleRect;
    return rect.height > _cutoff &&
        rect.contains(position) &&
        super.hitTest(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final window = _window;
    final rect = window.intersect(paintBounds);
    if (rect.height <= _cutoff) return;
    void clip(PaintingContext context, Offset offset) {
      if (part == _FeedPart.label) return super.paint(context, offset);
      final row = part == _FeedPart.row;
      final bounds = row ? paintBounds : rect;
      final RSuperellipse shape;
      if (row) {
        // A row inherits the outside corners as its neighbour fades out.
        Radius corner(double gap) {
          final fade = ((size.height + 2 - gap) / (size.height - _cutoff)).clamp(0, 1);
          return Radius.circular(9.0 + 15 * fade);
        }

        final top = corner(-window.top);
        final bottom = corner(window.bottom - size.height);
        if (top.x <= 9 && bottom.x <= 9) return super.paint(context, offset);
        shape = RSuperellipse.fromRectAndCorners(
          bounds,
          topLeft: top,
          topRight: top,
          bottomLeft: bottom,
          bottomRight: bottom,
        );
      } else {
        shape = RSuperellipse.fromRectAndRadius(
          bounds,
          Radius.circular(part == _FeedPart.artwork ? 15 : 24),
        );
      }
      context.pushClipRSuperellipse(needsCompositing, offset, bounds, shape, super.paint);
    }

    // Artwork and groups only clip. Rows, labels and cards fade as they exit.
    if (part == _FeedPart.artwork || part == _FeedPart.group) return clip(context, offset);
    final full = part == _FeedPart.card ? math.min(size.height, 68.0) : size.height;
    if (rect.height >= full) return clip(context, offset);
    final opacity = (rect.height - _cutoff) / (full - _cutoff);
    context.pushOpacity(offset, (opacity * 255).round(), clip);
  }
}
