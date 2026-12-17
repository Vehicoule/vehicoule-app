import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'button_press.dart';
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
    this.playbackIdentity,
    required this.current,
    required this.playing,
    required this.play,
    required this.favorite,
  });

  final ScrollController scroll;
  final double header, bannerHeight;
  final List<Track> tracks;
  final Object? playbackIdentity;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;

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

  /// Reserve the measured banner text height while keeping the floor for shorter titles.
  static double bannerHeightFor(
    BuildContext context, {
    required double header,
    required double width,
    required Track lead,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final maxW = width - 2 * compactGutter(width) - 14;
    var needed = header + _bannerBottom(scaler) + 3;
    final lines = _bannerLines(Strings.of(context), Theme.of(context).textTheme, lead);
    for (final (value, style, maxLines) in lines) {
      needed += measureText(context, value, style, maxWidth: maxW, maxLines: maxLines).height;
    }
    return math.max(math.max(320.0, header + 64 + 8 * scaler.scale(16)), needed.ceilToDouble());
  }

  static Widget _line(String value, TextStyle? style, {int maxLines = 1}) =>
      Text(value, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: style);

  Widget _window(_FeedPart part, Widget child) => switch (part) {
    _FeedPart.row ||
    _FeedPart.card ||
    _FeedPart.group => _FeedActions(header: header, part: part, child: child),
    _ => _FeedWindow(header: header, part: part, child: child),
  };

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final text = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    Widget heading(String name) => _window(
      _FeedPart.label,
      Padding(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 11),
        child: Text(name, style: text.headlineSmall),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final compact = bounds.maxWidth < 360 || scale > 1.3;
        final gutter = compactGutter(bounds.maxWidth);
        final height = math.max(bounds.maxWidth.clamp(360.0, 460.0) * .4, 150 * scale);
        final feed = SingleChildScrollView(
          controller: scroll,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (featured) _banner(context, gutter) else SizedBox(height: header),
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
        return ScrollNotificationObserver(child: feed);
      },
    );
  }

  Widget _banner(BuildContext context, double gutter) {
    final lead = tracks.first;
    final active = current?.id == lead.id && playing;
    final theme = Theme.of(context);
    final s = Strings.of(context);
    final lines = _bannerLines(s, theme.textTheme, lead);
    final bottom = _bannerBottom(MediaQuery.textScalerOf(context));
    final photo = Positioned.fill(
      bottom: 28,
      child: ClipRSuperellipse(
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(32)),
        child: _photo(lead, banner: true),
      ),
    );
    final copy = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        _line(lines[0].$1, lines[0].$2),
        const SizedBox(height: 3),
        Flexible(child: _line(lines[1].$1, lines[1].$2, maxLines: 2)),
        _line(lines[2].$1, lines[2].$2),
      ],
    );
    final action = Container(
      padding: const EdgeInsets.all(4),
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: theme.scaffoldBackgroundColor,
      ),
      child: PressGuard(
        identity: _playIdentity(lead),
        child: FilledButton.icon(
          onPressed: play(lead),
          icon: Icon(active ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 24),
          label: Text(active ? s.pause : s.listen),
          style: FilledButton.styleFrom(
            minimumSize: const Size(128, 54),
            padding: const EdgeInsets.symmetric(horizontal: 17),
            textStyle: theme.textTheme.titleMedium,
          ),
        ),
      ),
    );
    return ListenableBuilder(
      listenable: scroll,
      builder: (_, _) {
        final offset = scroll.hasClients ? scroll.offset : 0.0;
        final remaining = bannerHeight - header - offset;
        final copyAlpha = (1 - offset / 76).clamp(0.0, 1.0);
        final actionAlpha = ((remaining - 64) / 42).clamp(0.0, 1.0);
        final hidden = actionAlpha == 0;
        final surface = SizedBox(
          height: bannerHeight,
          child: Stack(
            children: [
              photo,
              Positioned(
                top: header,
                left: gutter + 8,
                right: gutter + 6,
                bottom: bottom,
                child: ExcludeSemantics(
                  excluding: copyAlpha == 0,
                  child: Opacity(opacity: copyAlpha, child: copy),
                ),
              ),
              Positioned(
                right: 10,
                bottom: 0,
                child: Opacity(opacity: actionAlpha, child: action),
              ),
            ],
          ),
        );
        return ExcludeFocus(
          excluding: hidden,
          child: ExcludeSemantics(
            excluding: hidden,
            child: IgnorePointer(
              ignoring: hidden,
              child: Opacity(opacity: bannerOpacity(remaining), child: surface),
            ),
          ),
        );
      },
    );
  }

  Widget _rows(BuildContext context, List<Track> group) {
    final theme = Theme.of(context);
    final s = Strings.of(context);
    final activeId = playing && current != null && play(current!) != null ? current!.id : null;
    Widget tile(Track t) {
      final active = activeId == t.id;
      final action = play(t);
      final cover = active
          ? SizedBox.square(
              dimension: 50,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (t.artworkAsset != null)
                    Cover(asset: t.artworkAsset, size: 50)
                  else
                    ColoredBox(color: theme.colorScheme.surfaceContainerHigh),
                  const _Equalizer(),
                ],
              ),
            )
          : Cover(asset: t.artworkAsset, size: 50);
      return _window(
        _FeedPart.row,
        Material(
          color: theme.colorScheme.surface,
          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(9)),
          clipBehavior: Clip.antiAlias,
          child: PressGuard(
            // Cancel both contenders: removing only the heart would let the
            // surrounding ListTile win the old pointer and start playback.
            identity: (_playIdentity(t), t.liked),
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 9),
              selected: t.id == current?.id,
              minTileHeight: 68,
              horizontalTitleGap: 13,
              leading: _window(_FeedPart.artwork, cover),
              title: Semantics(
                value: active ? s.playing : null,
                child: _line(t.title, theme.textTheme.titleMedium),
              ),
              subtitle: _line(t.artist, theme.textTheme.bodyMedium),
              enabled: action != null,
              onTap: action,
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
      );
    }

    return _window(_FeedPart.group, Column(spacing: 2, children: [for (final t in group) tile(t)]));
  }

  Widget _card(BuildContext context, Track track, double height) {
    final text = Theme.of(context).textTheme;
    final action = play(track);
    final selected = track.id == current?.id;
    final active = selected && playing && action != null;
    final s = Strings.of(context);
    final label = Container(
      padding: const EdgeInsets.all(14),
      alignment: Alignment.bottomLeft,
      child: _window(
        _FeedPart.label,
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _line(
              track.title,
              text.titleLarge!.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
            ),
            _line(track.artist, text.bodyMedium!.copyWith(color: Colors.white)),
          ],
        ),
      ),
    );
    return _window(
      _FeedPart.card,
      Semantics(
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
          child: Stack(
            fit: StackFit.expand,
            children: [
              _photo(track),
              if (active) const _Equalizer(card: true),
              label,
              if (action == null) const ColoredBox(color: Colors.black38),
              Material(
                type: MaterialType.transparency,
                child: PressGuard(
                  identity: _playIdentity(track),
                  child: InkWell(onTap: action),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _photo(Track track, {bool banner = false}) => LayoutBuilder(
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
}

class _Equalizer extends StatefulWidget {
  const _Equalizer({this.card = false});
  final bool card;

  @override
  State<_Equalizer> createState() => _EqualizerState();
}

class _EqualizerState extends State<_Equalizer> with SingleTickerProviderStateMixin {
  late final _beat = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));
  ScrollNotificationObserverState? _scroll;
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    _scroll?.removeListener(_sync);
    _scroll = ScrollNotificationObserver.of(context)..addListener(_sync);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sync();
    });
  }

  // A row can fade out before its artwork reaches the viewport edge.
  bool get _visible {
    for (RenderObject? node = context.findRenderObject(); node != null; node = node.parent) {
      if (node is _FeedBox && (!node.hasSize || !node._isVisible)) return false;
      if (node is RenderAbstractViewport) break;
    }
    return true;
  }

  void _sync([ScrollNotification? notification]) {
    if (_reduced || !_visible) {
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
  Widget build(BuildContext context) => Container(
    color: widget.card ? Colors.black26 : Colors.black45,
    alignment: widget.card ? const Alignment(0, -.32) : Alignment.center,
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

enum _FeedPart { label, row, artwork, group, card }

// A clipped row is still laid out. Match its keyboard eligibility to the
// existing paint/hit-test cutoff without rebuilding every row on each scroll.
class _FeedActions extends StatefulWidget {
  const _FeedActions({required this.header, required this.part, required this.child});
  final double header;
  final _FeedPart part;
  final Widget child;

  @override
  State<_FeedActions> createState() => _FeedActionsState();
}

class _FeedActionsState extends State<_FeedActions> {
  final _focus = FocusNode(canRequestFocus: false, descendantsAreFocusable: false);

  void _setVisible(bool visible) {
    if (mounted) _focus.descendantsAreFocusable = visible;
  }

  @override
  Widget build(BuildContext context) => Focus.withExternalFocusNode(
    focusNode: _focus,
    includeSemantics: false,
    child: _FeedWindow(
      header: widget.header,
      part: widget.part,
      onVisibility: _setVisible,
      child: widget.child,
    ),
  );

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }
}

class _FeedWindow extends SingleChildRenderObjectWidget {
  const _FeedWindow({
    required this.header,
    required this.part,
    this.onVisibility,
    required super.child,
  });
  final double header;
  final _FeedPart part;
  final ValueChanged<bool>? onVisibility;

  @override
  RenderObject createRenderObject(BuildContext context) => _FeedBox(header, part, onVisibility);

  @override
  void updateRenderObject(BuildContext context, covariant _FeedBox box) {
    if (box.header == header && box.part == part && box.onVisibility == onVisibility) return;
    box
      ..header = header
      ..part = part
      ..onVisibility = onVisibility
      ..markNeedsPaint();
  }
}

class _FeedBox extends RenderProxyBox {
  _FeedBox(this.header, this.part, this.onVisibility);
  double header;
  _FeedPart part;
  ValueChanged<bool>? onVisibility;
  bool _visible = false;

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

  double get _cutoff => switch (part) {
    _FeedPart.label || _FeedPart.row => size.height * .68,
    _FeedPart.artwork => 15,
    _ => 40,
  };

  bool get _isVisible => _window.intersect(paintBounds).height > _cutoff;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_isVisible) super.visitChildrenForSemantics(visitor);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final rect = _window.intersect(paintBounds);
    return rect.height > _cutoff &&
        rect.contains(position) &&
        super.hitTest(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final window = _window;
    final rect = window.intersect(paintBounds);
    final visible = rect.height > _cutoff;
    if (_visible != visible) {
      _visible = visible;
      markNeedsSemanticsUpdate();
      if (onVisibility != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (attached) onVisibility?.call(_visible);
        });
      }
    }
    if (!visible) return;
    RSuperellipse? clip;
    if (part == _FeedPart.row) {
      Radius corner(double gap) =>
          Radius.circular(9 + 15 * ((size.height + 2 - gap) / (size.height - _cutoff)).clamp(0, 1));
      final top = corner(-window.top);
      final bottom = corner(window.bottom - size.height);
      if (top.x > 9 || bottom.x > 9) {
        clip = RSuperellipse.fromRectAndCorners(
          paintBounds,
          topLeft: top,
          topRight: top,
          bottomLeft: bottom,
          bottomRight: bottom,
        );
      }
    } else if (part != _FeedPart.label) {
      clip = RSuperellipse.fromRectAndRadius(
        rect,
        Radius.circular(part == _FeedPart.artwork ? 15 : 24),
      );
    }
    void draw(PaintingContext ctx, Offset off) => clip == null
        ? super.paint(ctx, off)
        : ctx.pushClipRSuperellipse(needsCompositing, off, clip.outerRect, clip, super.paint);

    final full = switch (part) {
      _FeedPart.artwork || _FeedPart.group => 0.0,
      _FeedPart.card => math.min(size.height, 68.0),
      _ => size.height,
    };
    if (rect.height >= full) return draw(context, offset);
    context.pushOpacity(offset, (((rect.height - _cutoff) / (full - _cutoff)) * 255).round(), draw);
  }
}
