import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../home/edge_fade.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'media_card.dart';
import 'track_actions.dart';

export 'media_card.dart' show MediaCardItem;

/// M3E weighted hero carousel (fixed `[7, 3]` ratio, zero trailing end-of-list
/// gap) with zero-rebuild paint-time width reveal, tap-peeking-to-focus,
/// continuous lockstep G2 pill+dots indicator, per-card G2 edge tucking, and
/// single-column fallback for narrow/large-text layouts.
class WeightedCardCarousel extends StatefulWidget {
  const WeightedCardCarousel({
    super.key,
    required this.items,
    this.header,
    this.gutter,
    required this.maxWidth,
    this.flexWeights,
    this.carouselKey,
  });

  final List<MediaCardItem> items;
  final double? header, gutter;
  final double maxWidth;
  final List<int>? flexWeights;
  final Key? carouselKey;

  @override
  State<WeightedCardCarousel> createState() => _WeightedCardCarouselState();
}

class _WeightedCardCarouselState extends State<WeightedCardCarousel> {
  static const _gap = 8.0;

  ScrollController? _controller;
  final _page = ValueNotifier<double>(0.0);
  final _focused = ValueNotifier<int>(0);
  bool _usesCarousel = false;
  bool _resettingCarousel = false;
  double _step = 0.0;
  int _itemCount = 0;

  int _clampedFocused(int itemCount) => itemCount <= 0 ? 0 : _focused.value.clamp(0, itemCount - 1);

  void _disposeController(ScrollController? controller) {
    if (controller == null) return;
    controller.removeListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
  }

  ScrollController _acquireController(int initialItem, double step) {
    final existing = _controller;
    if (_usesCarousel && existing != null) return existing;
    _usesCarousel = true;
    final start = _resettingCarousel ? 0 : initialItem;
    _resettingCarousel = false;
    final next = ScrollController(initialScrollOffset: start * step)..addListener(_onScroll);
    _controller = next;
    _disposeController(existing);
    if (_page.value != start.toDouble() || _focused.value != start) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_controller, next)) return;
        _syncFromScroll(fallbackPage: start.toDouble());
      });
    }
    return next;
  }

  void _releaseCarousel() {
    _usesCarousel = false;
  }

  void _onScroll() {
    _syncFromScroll();
  }

  void _syncFromScroll({double? fallbackPage}) {
    final count = _itemCount;
    if (count <= 1) return;
    final maxPage = (count - 1).toDouble();
    final controller = _controller;
    final double page;
    if (controller != null &&
        controller.hasClients &&
        controller.position.hasPixels &&
        _step > 0.0) {
      page = (controller.position.pixels / _step).clamp(0.0, maxPage);
    } else if (fallbackPage != null) {
      page = fallbackPage.clamp(0.0, maxPage);
    } else {
      return;
    }
    if (_page.value != page) _page.value = page;
    final nextFocused = page.round().clamp(0, count - 1);
    if (_focused.value != nextFocused) _focused.value = nextFocused;
  }

  @override
  void didUpdateWidget(WeightedCardCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.carouselKey != oldWidget.carouselKey) {
      _usesCarousel = false;
      _resettingCarousel = true;
      if (_focused.value != 0 || _page.value != 0.0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_page.value != 0.0) _page.value = 0.0;
          if (_focused.value != 0) _focused.value = 0;
        });
      }
      return;
    }
    final maxPage = math.max(0, widget.items.length - 1).toDouble();
    final clamped = _clampedFocused(widget.items.length);
    if (clamped != _focused.value || _page.value > maxPage) {
      // Avoid notifying listeners during build; descendants clamp immediately.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final nextMax = math.max(0, widget.items.length - 1).toDouble();
        final clampedPage = _page.value.clamp(0.0, nextMax);
        if (_page.value != clampedPage) _page.value = clampedPage;
        final next = _clampedFocused(widget.items.length);
        if (next != _focused.value) _focused.value = next;
      });
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onScroll);
    _controller?.dispose();
    _controller = null;
    _page.dispose();
    _focused.dispose();
    super.dispose();
  }

  void _focusItem(int index, double step) {
    final controller = _controller;
    if (controller == null || !controller.hasClients || step <= 0.0) return;
    final pos = controller.position;
    final target = (index * step).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (AppMotion.isReduced(context)) {
      controller.jumpTo(target);
      return;
    }
    controller.animateTo(target, duration: Durations.medium2, curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    _itemCount = items.length;
    if (items.isEmpty) {
      _releaseCarousel();
      return const SizedBox.shrink();
    }

    final text = Theme.of(context).textTheme;
    final effectiveHeader = widget.header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter =
        widget.gutter ?? FeedViewport.gutterOf(context) ?? compactGutter(widget.maxWidth);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final compact = widget.maxWidth < 360 || scale > 1.35;

    final titleStyle = text.titleLarge!.copyWith(color: Colors.white, fontWeight: FontWeight.w600);
    final subtitleStyle = text.bodyMedium!.copyWith(color: Colors.white);
    final hasBadge = items.any((item) => item.badge != null && item.badge!.isNotEmpty);
    final badgeHeight = hasBadge
        ? measureText(context, 'Ag', text.labelSmall!, maxLines: 1).height + 24.0
        : 0.0;
    final contentMinHeight =
        32.0 +
        badgeHeight +
        measureText(context, 'Ag', titleStyle, maxLines: 1).height +
        measureText(context, 'Ag', subtitleStyle, maxLines: 1).height +
        16.0;
    final baseHeight = (widget.maxWidth * 0.48).clamp(184.0, 224.0);
    final effectiveHeight = math.max(baseHeight, contentMinHeight.ceilToDouble());

    if (items.length == 1 || compact) {
      _releaseCarousel();
      final cardWidth = math.max(48.0, widget.maxWidth - 2 * effectiveGutter);
      Widget staticCard(MediaCardItem item) => SizedBox(
        height: effectiveHeight,
        child: EdgeActions(
          header: effectiveHeader,
          kind: EdgeKind.card,
          radius: AppRadius.hero,
          child: _WeightedCard(
            item: item,
            header: effectiveHeader,
            heroWidth: cardWidth,
            useReveal: false,
          ),
        ),
      );
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: effectiveGutter),
        child: items.length == 1
            ? staticCard(items.first)
            : Column(spacing: 10, children: [for (final item in items) staticCard(item)]),
      );
    }

    final effectiveWeights = widget.flexWeights ?? const [7, 3];
    final totalWeight = effectiveWeights.fold<int>(0, (sum, w) => sum + w);
    final maxWeight = effectiveWeights.reduce(math.max);
    final heroShare = totalWeight > 0 ? (maxWeight / totalWeight).clamp(0.5, 0.9) : 0.7;
    final availableCarouselWidth = math.max(160.0, widget.maxWidth - 2 * effectiveGutter);
    final usable = math.max(80.0, availableCarouselWidth - _gap);
    final heroWidth = usable * heroShare;
    final step = heroWidth + _gap;
    _step = step;

    final controller = _acquireController(_clampedFocused(items.length), step);
    final textDirection = Directionality.of(context);
    final axisDirection = textDirection == TextDirection.rtl
        ? AxisDirection.left
        : AxisDirection.right;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: effectiveGutter),
          child: SizedBox(
            height: effectiveHeight,
            child: Scrollable(
              key: widget.carouselKey,
              axisDirection: axisDirection,
              controller: controller,
              physics: StepSnapPhysics(step: step),
              viewportBuilder: (context, offset) => _WeightedCarouselViewport(
                offset: offset,
                heroShare: heroShare,
                gap: _gap,
                step: step,
                textDirection: textDirection,
                children: [
                  for (var i = 0; i < items.length; i++)
                    EdgeActions(
                      header: effectiveHeader,
                      kind: EdgeKind.card,
                      radius: AppRadius.hero,
                      child: _WeightedCard(
                        item: items[i],
                        header: effectiveHeader,
                        heroWidth: heroWidth,
                        focused: _focused,
                        index: i,
                        itemCount: items.length,
                        onFocus: () => _focusItem(i, step),
                        useReveal: true,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        EdgeTuck(
          header: effectiveHeader,
          kind: EdgeKind.label,
          child: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: ExcludeSemantics(
              child: _CarouselIndicator(page: _page, count: items.length),
            ),
          ),
        ),
      ],
    );
  }
}

class _CarouselIndicator extends StatelessWidget {
  const _CarouselIndicator({required this.page, required this.count});

  final ValueListenable<double> page;
  final int count;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ValueListenableBuilder<double>(
      valueListenable: page,
      builder: (_, rawValue, _) {
        final clamped = rawValue.clamp(0.0, (count - 1).toDouble());
        final nearest = clamped.roundToDouble();
        final current = (clamped - nearest).abs() < 0.01 ? nearest : clamped;
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [for (var i = 0; i < count; i++) _dot(i, current, colors)],
        );
      },
    );
  }

  Widget _dot(int i, double current, ColorScheme colors) {
    final t = (1.0 - (current - i).abs()).clamp(0.0, 1.0);
    return SizedBox(
      key: ValueKey('carousel-indicator-$i'),
      width: 6.0 + 14.0 * t,
      height: 6,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: Color.lerp(colors.outline, colors.primary, t)!,
          shape: g2Border(BorderRadius.circular(3)),
        ),
      ),
    );
  }
}

class _WeightedCarouselViewport extends MultiChildRenderObjectWidget {
  const _WeightedCarouselViewport({
    required this.offset,
    required this.heroShare,
    required this.gap,
    required this.step,
    required this.textDirection,
    required super.children,
  });

  final ViewportOffset offset;
  final double heroShare;
  final double gap;
  final double step;
  final TextDirection textDirection;

  @override
  MultiChildRenderObjectElement createElement() => _WeightedCarouselViewportElement(this);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderWeightedCarouselViewport(offset, heroShare, gap, step, textDirection);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderWeightedCarouselViewport renderObject,
  ) {
    renderObject
      ..offset = offset
      ..heroShare = heroShare
      ..gap = gap
      ..step = step
      ..textDirection = textDirection;
  }
}

class _WeightedCarouselViewportElement extends MultiChildRenderObjectElement {
  _WeightedCarouselViewportElement(_WeightedCarouselViewport super.widget);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    final viewport = renderObject as _RenderWeightedCarouselViewport;
    for (final child in children) {
      final childBox = child.renderObject;
      if (childBox is RenderBox && !viewport.paintsChild(childBox)) continue;
      visitor(child);
    }
  }
}

class _WeightedCarouselParentData extends ContainerBoxParentData<RenderBox> {
  bool visible = false;
}

class _RenderWeightedCarouselViewport extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _WeightedCarouselParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _WeightedCarouselParentData> {
  _RenderWeightedCarouselViewport(
    this._offset,
    this._heroShare,
    this._gap,
    this._step,
    this._textDirection,
  );

  ViewportOffset _offset;
  double _heroShare;
  double _gap;
  double _step;
  double _lastStep = 0.0;
  TextDirection _textDirection;

  set offset(ViewportOffset value) {
    if (identical(_offset, value)) return;
    if (attached) _offset.removeListener(_onOffsetChanged);
    _offset = value;
    if (attached) _offset.addListener(_onOffsetChanged);
    markNeedsLayout();
  }

  set heroShare(double value) {
    if (_heroShare == value) return;
    _heroShare = value;
    markNeedsLayout();
  }

  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  set step(double value) {
    if (_step == value) return;
    _step = value;
    markNeedsLayout();
  }

  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  void _onOffsetChanged() => markNeedsLayout();

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _offset.addListener(_onOffsetChanged);
  }

  @override
  void detach() {
    _offset.removeListener(_onOffsetChanged);
    super.detach();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _WeightedCarouselParentData) {
      child.parentData = _WeightedCarouselParentData();
    }
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
    final count = childCount;
    final viewportWidth = size.width;
    final viewportHeight = size.height;
    final maxExtent = count > 1 ? (count - 1) * _step : 0.0;

    _offset.applyViewportDimension(viewportWidth);
    if (_lastStep > 0.0 && _lastStep != _step && _offset.hasPixels && count > 1) {
      final prevPage = (_offset.pixels / _lastStep).clamp(0.0, (count - 1).toDouble());
      final targetPixels = (prevPage * _step).clamp(0.0, maxExtent);
      final delta = targetPixels - _offset.pixels;
      if (delta != 0.0) _offset.correctBy(delta);
    }
    _lastStep = _step;
    _offset.applyContentDimensions(0.0, maxExtent);

    if (count == 0) return;

    final usable = math.max(0.0, viewportWidth - _gap);
    final heroW = usable * _heroShare;
    final peekW = usable - heroW;
    final pixels = _offset.hasPixels ? _offset.pixels : 0.0;
    final page = _step > 0.0 ? (pixels / _step).clamp(0.0, (count - 1).toDouble()) : 0.0;
    final isRtl = _textDirection == TextDirection.rtl;

    var semanticsChanged = false;
    final hiddenConstraints = BoxConstraints.tightFor(width: 0.0, height: viewportHeight);

    if (count == 1) {
      final child = firstChild!;
      final pd = child.parentData! as _WeightedCarouselParentData;
      child.layout(BoxConstraints.tightFor(width: viewportWidth, height: viewportHeight));
      pd.offset = Offset.zero;
      final nextVisible = viewportWidth >= 1.0;
      if (pd.visible != nextVisible) {
        pd.visible = nextVisible;
        semanticsChanged = true;
      }
      if (semanticsChanged) markNeedsSemanticsUpdate();
      return;
    }

    final k = page.floor().clamp(0, count - 2);
    final u = (page - k).clamp(0.0, 1.0);
    final isFinal = k == count - 2;

    double w0, x1, w1;
    var x2 = viewportWidth;
    var w2 = 0.0;
    if (isFinal) {
      w0 = heroW - (heroW - peekW) * u;
      x1 = w0 + _gap;
      w1 = peekW + (heroW - peekW) * u;
    } else {
      w0 = heroW * (1.0 - u);
      x1 = w0 + _gap * (1.0 - u);
      w1 = peekW + (heroW - peekW) * u;
      x2 = x1 + w1 + _gap * u;
      w2 = peekW * u;
    }

    var child = firstChild;
    var index = 0;
    while (child != null) {
      final pd = child.parentData! as _WeightedCarouselParentData;
      double x = 0.0;
      double w = 0.0;
      if (index == k) {
        x = 0.0;
        w = w0;
      } else if (index == k + 1) {
        x = x1;
        w = w1;
      } else if (!isFinal && index == k + 2) {
        x = x2;
        w = w2;
      }

      final visible = w >= 1.0;
      if (visible) {
        child.layout(BoxConstraints.tightFor(width: w, height: viewportHeight));
        pd.offset = Offset(isRtl ? viewportWidth - x - w : x, 0.0);
      } else {
        child.layout(hiddenConstraints);
        pd.offset = Offset.zero;
      }
      if (pd.visible != visible) {
        pd.visible = visible;
        semanticsChanged = true;
      }
      child = pd.nextSibling;
      index++;
    }

    if (semanticsChanged) markNeedsSemanticsUpdate();
  }

  @override
  bool paintsChild(RenderBox child) {
    final pd = child.parentData! as _WeightedCarouselParentData;
    return pd.visible;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    var child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _WeightedCarouselParentData;
      if (pd.visible) {
        context.paintChild(child, offset + pd.offset);
      }
      child = pd.nextSibling;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    var child = lastChild;
    while (child != null) {
      final pd = child.parentData! as _WeightedCarouselParentData;
      if (pd.visible) {
        final isHit = result.addWithPaintOffset(
          offset: pd.offset,
          position: position,
          hitTest: (BoxHitTestResult result, Offset transformed) =>
              child!.hitTest(result, position: transformed),
        );
        if (isHit) return true;
      }
      child = pd.previousSibling;
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    var child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _WeightedCarouselParentData;
      if (pd.visible) visitor(child);
      child = pd.nextSibling;
    }
  }
}

class _WeightedCard extends StatelessWidget {
  const _WeightedCard({
    required this.item,
    required this.header,
    required this.heroWidth,
    required this.useReveal,
    this.focused,
    this.index = 0,
    this.itemCount = 1,
    this.onFocus,
  });

  final MediaCardItem item;
  final double header;
  final double heroWidth;
  final bool useReveal;
  final ValueListenable<int>? focused;
  final int index;
  final int itemCount;
  final VoidCallback? onFocus;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final text = Theme.of(context).textTheme;
    final badge = item.badge;
    final subtitle = item.subtitle;
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;

    final overlay = Stack(
      fit: StackFit.expand,
      children: [
        if (badge != null && badge.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
            child: Align(
              alignment: AlignmentDirectional.topStart,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: Colors.black.withValues(alpha: 0.58),
                  shape: g2Border(BorderRadius.circular(AppRadius.concentric(AppRadius.hero, 14))),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: ellipsizedText(
                    badge,
                    text.labelSmall?.copyWith(color: Colors.white, letterSpacing: 0.5),
                  ),
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Align(
            alignment: AlignmentDirectional.bottomStart,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ellipsizedText(
                  item.title,
                  text.titleLarge!.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
                ),
                if (hasSubtitle)
                  ellipsizedText(subtitle, text.bodyMedium!.copyWith(color: Colors.white)),
              ],
            ),
          ),
        ),
      ],
    );

    Widget buildTapLayer(bool isHero) => PressGuard(
      identity: (item.pressIdentity, isHero),
      child: InkWell(onTap: isHero ? item.onTap : onFocus),
    );

    final focusListenable = focused;
    final card = ClipRSuperellipse(
      borderRadius: BorderRadius.circular(AppRadius.hero),
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CoverBackdrop(artworkAsset: item.artworkAsset, decodeWidth: heroWidth),
          ),
          if (item.active) ActiveEqualizer(card: true, header: header),
          if (useReveal)
            _WidthRevealOpacity(
              heroWidth: heroWidth,
              child: OverflowBox(
                minWidth: heroWidth,
                maxWidth: heroWidth,
                alignment: AlignmentDirectional.topStart,
                child: overlay,
              ),
            )
          else
            overlay,
          if (item.onTap == null) const ColoredBox(color: Colors.black38),
          Material(
            type: MaterialType.transparency,
            child: focusListenable == null
                ? buildTapLayer(true)
                : _HeroFlagBuilder(
                    focused: focusListenable,
                    index: index,
                    itemCount: itemCount,
                    builder: (_, isHero, _) => buildTapLayer(isHero),
                  ),
          ),
        ],
      ),
    );

    Widget buildSemantics(bool isHero, Widget? child) => MediaCardSemantics(
      item: item,
      onTap: isHero ? item.onTap : onFocus,
      onTapHint: isHero ? null : s.focusCard,
      child: child,
    );

    if (focusListenable == null) return buildSemantics(true, card);
    return _HeroFlagBuilder(
      focused: focusListenable,
      index: index,
      itemCount: itemCount,
      child: card,
      builder: (_, isHero, child) => buildSemantics(isHero, child),
    );
  }
}

/// Rebuilds only when `focused.value.clamp(0, itemCount - 1) == index` flips,
/// leaving [child] and unrelated carousel cards untouched on snap.
class _HeroFlagBuilder extends StatefulWidget {
  const _HeroFlagBuilder({
    required this.focused,
    required this.index,
    required this.itemCount,
    required this.builder,
    this.child,
  });

  final ValueListenable<int> focused;
  final int index;
  final int itemCount;
  final Widget Function(BuildContext context, bool isHero, Widget? child) builder;
  final Widget? child;

  @override
  State<_HeroFlagBuilder> createState() => _HeroFlagBuilderState();
}

class _HeroFlagBuilderState extends State<_HeroFlagBuilder> {
  bool _compute() {
    final maxIndex = math.max(0, widget.itemCount - 1);
    final raw = widget.focused.value;
    final clamped = raw < 0 ? 0 : (raw > maxIndex ? maxIndex : raw);
    return clamped == widget.index;
  }

  late bool _isHero = _compute();

  void _sync() {
    final next = _compute();
    if (next != _isHero) setState(() => _isHero = next);
  }

  @override
  void initState() {
    super.initState();
    widget.focused.addListener(_sync);
  }

  @override
  void didUpdateWidget(_HeroFlagBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focused != widget.focused) {
      oldWidget.focused.removeListener(_sync);
      widget.focused.addListener(_sync);
    }
    _isHero = _compute();
  }

  @override
  void dispose() {
    widget.focused.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _isHero, widget.child);
}

/// Paint-time width-driven reveal that avoids per-frame widget rebuilds during
/// horizontal carousel flings and allocates an [OpacityLayer] only across the
/// `(0.01, 0.99)` transition band.
class _WidthRevealOpacity extends SingleChildRenderObjectWidget {
  const _WidthRevealOpacity({required this.heroWidth, required super.child});

  final double heroWidth;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderWidthRevealOpacity(heroWidth);

  @override
  void updateRenderObject(BuildContext context, covariant _RenderWidthRevealOpacity renderObject) {
    renderObject.heroWidth = heroWidth;
  }
}

class _RenderWidthRevealOpacity extends RenderProxyBox {
  _RenderWidthRevealOpacity(this._heroWidth);

  double _heroWidth;
  final _opacityLayer = LayerHandle<OpacityLayer>();

  set heroWidth(double value) {
    if (_heroWidth == value) return;
    _heroWidth = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => false;

  @override
  void dispose() {
    _opacityLayer.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || _heroWidth <= 0) {
      _opacityLayer.layer = null;
      return;
    }
    final t = ((size.width - _heroWidth * 0.62) / (_heroWidth * 0.28)).clamp(0.0, 1.0);
    final reveal = Curves.easeOutCubic.transform(t);
    if (reveal <= 0.01) {
      _opacityLayer.layer = null;
      return;
    }
    if (reveal >= 0.99) {
      _opacityLayer.layer = null;
      super.paint(context, offset);
      return;
    }
    _opacityLayer.layer = context.pushOpacity(
      offset,
      (reveal * 255).round(),
      super.paint,
      oldLayer: _opacityLayer.layer,
    );
  }
}
