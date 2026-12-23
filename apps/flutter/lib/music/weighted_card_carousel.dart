import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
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
  const WeightedCardCarousel({super.key, required this.items, this.flexWeights, this.carouselKey});

  final List<MediaCardItem> items;
  final List<int>? flexWeights;
  final Key? carouselKey;

  @override
  State<WeightedCardCarousel> createState() => _WeightedCardCarouselState();
}

class _WeightedCardCarouselState extends State<WeightedCardCarousel> {
  static const _gap = 8.0;

  _CarouselController? _controller;
  int _focused = 0;
  List<ValueNotifier<bool>> _heroes = [];

  void _onScroll() {
    final position = _controller!.position as _CarouselPosition;
    final next = (position.pixels / position.step).round().clamp(0, _heroes.length - 1);
    if (next == _focused) return;
    _heroes[_focused].value = false;
    _heroes[next].value = true;
    _focused = next;
  }

  @override
  void didUpdateWidget(WeightedCardCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.carouselKey != oldWidget.carouselKey) {
      _releaseCarousel();
      _focused = 0;
    }
    _focused = _focused.clamp(0, math.max(0, widget.items.length - 1));
  }

  void _releaseCarousel() {
    final controller = _controller;
    if (controller == null) return;
    controller.removeListener(_onScroll);
    _controller = null;
    // The old keyed Scrollable detaches during tree finalization.
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    _disposeHeroes();
  }

  void _disposeHeroes() {
    for (final hero in _heroes) {
      hero.dispose();
    }
    _heroes = [];
  }

  @override
  void dispose() {
    _controller?.dispose();
    _disposeHeroes();
    super.dispose();
  }

  void _focusItem(int index) {
    final controller = _controller;
    if (controller == null || !controller.hasClients) return;
    final position = controller.position as _CarouselPosition;
    final target = index * position.step;
    if (AppMotion.isReduced(context)) {
      controller.jumpTo(target);
    } else {
      controller.animateTo(target, duration: Durations.medium2, curve: Curves.easeOutCubic);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) {
      _releaseCarousel();
      return const SizedBox.shrink();
    }

    final text = Theme.of(context).textTheme;
    final feed = FeedScope.of(context);
    final maxWidth = feed.width;
    final gutter = feed.gutter;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final compact = maxWidth < 360 || scale > 1.35;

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
    final baseHeight = (maxWidth * 0.48).clamp(184.0, 224.0);
    final effectiveHeight = math.max(baseHeight, contentMinHeight.ceilToDouble());

    if (items.length == 1 || compact) {
      _releaseCarousel();
      final cardWidth = math.max(48.0, feed.contentWidth);
      Widget staticCard(MediaCardItem item) => SizedBox(
        height: effectiveHeight,
        child: EdgeActions(
          kind: EdgeKind.card,
          radius: AppRadius.hero,
          child: _WeightedCard(
            item: item,
            heroWidth: cardWidth,
            heroHeight: effectiveHeight,
            useReveal: false,
          ),
        ),
      );
      return RepaintBoundary(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: items.length == 1
              ? staticCard(items.first)
              : Column(spacing: 10, children: [for (final item in items) staticCard(item)]),
        ),
      );
    }

    final effectiveWeights = switch (widget.flexWeights) {
      final weights? when weights.isNotEmpty => weights,
      _ => const [7, 3],
    };
    final totalWeight = effectiveWeights.fold<int>(0, (sum, w) => sum + w);
    final maxWeight = effectiveWeights.reduce(math.max);
    final heroShare = totalWeight > 0 ? (maxWeight / totalWeight).clamp(0.5, 0.9) : 0.7;
    final availableCarouselWidth = math.max(160.0, feed.contentWidth);
    final usable = math.max(80.0, availableCarouselWidth - _gap);
    final heroWidth = usable * heroShare;
    final step = heroWidth + _gap;
    final controller = _controller ??= _CarouselController(_focused * step, step)
      ..addListener(_onScroll);
    if (_heroes.length != items.length) {
      _disposeHeroes();
      _heroes = List.generate(items.length, (i) => ValueNotifier(i == _focused));
    }
    final textDirection = Directionality.of(context);
    final axisDirection = textDirection == TextDirection.rtl
        ? AxisDirection.left
        : AxisDirection.right;

    return RepaintBoundary(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: SizedBox(
              height: effectiveHeight,
              child: Scrollable(
                key: widget.carouselKey,
                axisDirection: axisDirection,
                controller: controller,
                physics: StepSnapPhysics(step: step),
                viewportBuilder: (context, offset) => CustomMultiChildLayout(
                  delegate: _WeightedCarouselLayout(
                    position: offset as _CarouselPosition,
                    heroShare: heroShare,
                    gap: _gap,
                    step: step,
                    textDirection: textDirection,
                    count: items.length,
                  ),
                  children: [
                    for (var i = 0; i < items.length; i++)
                      LayoutId(
                        id: i,
                        child: _CarouselSlot(
                          child: EdgeActions(
                            kind: EdgeKind.card,
                            radius: AppRadius.hero,
                            child: _WeightedCard(
                              item: items[i],
                              heroWidth: heroWidth,
                              heroHeight: effectiveHeight,
                              hero: _heroes[i],
                              onFocus: () => _focusItem(i),
                              useReveal: true,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          EdgeTuck(
            kind: EdgeKind.label,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: ExcludeSemantics(
                child: _CarouselIndicator(controller: controller, count: items.length, step: step),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CarouselController extends ScrollController {
  _CarouselController(double initialOffset, this.initialStep)
    : super(initialScrollOffset: initialOffset, keepScrollOffset: false);

  final double initialStep;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _CarouselPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    oldPosition: oldPosition as _CarouselPosition?,
    initialStep: initialStep,
  );
}

class _CarouselPosition extends ScrollPositionWithSingleContext {
  _CarouselPosition({
    required super.physics,
    required super.context,
    required super.initialPixels,
    required _CarouselPosition? oldPosition,
    required double initialStep,
  }) : step = oldPosition?.step ?? initialStep,
       _targetPage = oldPosition?._targetPage,
       super(oldPosition: oldPosition, keepScrollOffset: false);

  double step;
  double? _targetPage;

  @override
  Future<void> animateTo(double to, {required Duration duration, required Curve curve}) {
    _targetPage = to / step;
    return super.animateTo(to, duration: duration, curve: curve);
  }

  void applyGeometry(double width, double newStep, int count) {
    final maxExtent = (count - 1) * newStep;
    if (hasViewportDimension &&
        hasContentDimensions &&
        viewportDimension == width &&
        step == newStep &&
        minScrollExtent == 0.0 &&
        maxScrollExtent == maxExtent) {
      return;
    }
    final resized = step != newStep;
    final shrunk = hasContentDimensions && maxExtent < maxScrollExtent;
    applyViewportDimension(width);
    if (resized || shrunk) {
      final corrected = (pixels / step * newStep).clamp(0.0, maxExtent);
      step = newStep;
      if (corrected != pixels) correctBy(corrected - pixels);
    }
    // A correction can require another pass before activities see the new metrics.
    for (var pass = 0; pass < 3; pass++) {
      if (applyContentDimensions(0, maxExtent)) break;
    }

    // DrivenScrollActivity keeps its original pixel target across resizes.
    if ((resized || shrunk) && activity is DrivenScrollActivity && _targetPage != null) {
      final target = (_targetPage! * step).clamp(0.0, maxExtent);
      if ((target - pixels).abs() <= physics.toleranceFor(this).distance) {
        goBallistic(0);
      } else {
        animateTo(target, duration: Durations.medium2, curve: Curves.easeOutCubic);
      }
    }
  }
}

class _WeightedCarouselLayout extends MultiChildLayoutDelegate {
  _WeightedCarouselLayout({
    required this.position,
    required this.heroShare,
    required this.gap,
    required this.step,
    required this.textDirection,
    required this.count,
  }) : super(relayout: position);

  final _CarouselPosition position;
  final double heroShare;
  final double gap;
  final double step;
  final TextDirection textDirection;
  final int count;

  @override
  void performLayout(Size size) {
    final viewportWidth = size.width;
    final viewportHeight = size.height;
    position.applyGeometry(viewportWidth, step, count);

    final usable = math.max(0.0, viewportWidth - gap);
    final heroW = usable * heroShare;
    final peekW = usable - heroW;
    final page = (position.pixels / step).clamp(0.0, (count - 1).toDouble());
    final isRtl = textDirection == TextDirection.rtl;

    final k = page.floor().clamp(0, count - 2);
    final u = (page - k).clamp(0.0, 1.0);
    final isFinal = k == count - 2;

    final w1 = peekW + (heroW - peekW) * u;
    double w0, x1;
    var x2 = viewportWidth;
    var w2 = 0.0;
    if (isFinal) {
      w0 = heroW - (heroW - peekW) * u;
      x1 = w0 + gap;
    } else {
      w0 = heroW * (1.0 - u);
      x1 = w0 + gap * (1.0 - u);
      x2 = x1 + w1 + gap * u;
      w2 = peekW * u;
    }

    for (var index = 0; index < count; index++) {
      double x = 0.0;
      double w = 0.0;
      if (index == k) {
        w = w0;
      } else if (index == k + 1) {
        x = x1;
        w = w1;
      } else if (!isFinal && index == k + 2) {
        x = x2;
        w = w2;
      }
      if (w >= 1.0) {
        layoutChild(index, BoxConstraints.tightFor(width: w, height: viewportHeight));
        positionChild(index, Offset(isRtl ? viewportWidth - x - w : x, 0.0));
      } else {
        layoutChild(index, BoxConstraints.tightFor(width: 0.0, height: viewportHeight));
        positionChild(index, Offset.zero);
      }
    }
  }

  @override
  bool shouldRelayout(_WeightedCarouselLayout oldDelegate) =>
      position != oldDelegate.position ||
      heroShare != oldDelegate.heroShare ||
      gap != oldDelegate.gap ||
      step != oldDelegate.step ||
      textDirection != oldDelegate.textDirection ||
      count != oldDelegate.count;
}

double _indicatorPage(ScrollController controller, double step, int count) {
  if (!controller.hasClients) return 0.0;
  final position = controller.position;
  if (!position.hasPixels) return 0.0;
  final raw = (position.pixels / step).clamp(0.0, (count - 1).toDouble());
  final nearest = raw.roundToDouble();
  return (raw - nearest).abs() < 0.01 ? nearest : raw;
}

/// Drives the indicator dot layout only when the snapped page changes, not on
/// every scroll pixel. The visual dots are painted by a single [CustomPaint]
/// listening directly to the controller for smooth per-frame animation.
class _IndicatorPageNotifier extends ValueNotifier<int> {
  _IndicatorPageNotifier(this.controller, this.step, this.count)
    : super(_computePage(controller, step, count)) {
    controller.addListener(_tick);
  }

  final ScrollController controller;
  final double step;
  final int count;

  static int _computePage(ScrollController controller, double step, int count) {
    if (!controller.hasClients || step <= 0 || count <= 1) return 0;
    final position = controller.position;
    if (!position.hasPixels) return 0;
    return (position.pixels / step).round().clamp(0, count - 1);
  }

  void _tick() {
    final next = _computePage(controller, step, count);
    if (next != value) value = next;
  }

  @override
  void dispose() {
    controller.removeListener(_tick);
    super.dispose();
  }
}

class _CarouselIndicator extends StatefulWidget {
  const _CarouselIndicator({required this.controller, required this.count, required this.step});

  final ScrollController controller;
  final int count;
  final double step;

  @override
  State<_CarouselIndicator> createState() => _CarouselIndicatorState();
}

class _CarouselIndicatorState extends State<_CarouselIndicator> {
  late _IndicatorPageNotifier _page;

  @override
  void initState() {
    super.initState();
    _page = _IndicatorPageNotifier(widget.controller, widget.step, widget.count);
  }

  @override
  void didUpdateWidget(_CarouselIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.step != widget.step ||
        oldWidget.count != widget.count) {
      _page.dispose();
      _page = _IndicatorPageNotifier(widget.controller, widget.step, widget.count);
    }
  }

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: 6,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: _CarouselDotsPainter(
              controller: widget.controller,
              count: widget.count,
              step: widget.step,
              outline: colors.outline,
              primary: colors.primary,
            ),
          ),
          // Keyed zero-paint slots sized at rest for test and semantics contracts.
          CustomMultiChildLayout(
            delegate: _IndicatorLayoutDelegate(page: _page, count: widget.count),
            children: [
              for (var i = 0; i < widget.count; i++)
                LayoutId(
                  id: i,
                  child: SizedBox(key: ValueKey('carousel-indicator-$i')),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _IndicatorLayoutDelegate extends MultiChildLayoutDelegate {
  _IndicatorLayoutDelegate({required this.page, required this.count}) : super(relayout: page);

  static const _dotHeight = 6.0;
  static const _dotGap = 6.0;
  static const _dotMinWidth = 6.0;
  static const _dotActiveExtra = 14.0;

  final _IndicatorPageNotifier page;
  final int count;

  static const _inactive = BoxConstraints.tightFor(width: _dotMinWidth, height: _dotHeight);
  static const _active = BoxConstraints.tightFor(
    width: _dotMinWidth + _dotActiveExtra,
    height: _dotHeight,
  );

  @override
  void performLayout(Size size) {
    final activePage = page.value;
    // The active extra is shared between adjacent dots, so total width is constant.
    final total = count * _dotMinWidth + (count - 1) * _dotGap + _dotActiveExtra;
    var x = (size.width - total) / 2.0;
    for (var i = 0; i < count; i++) {
      final width = layoutChild(i, i == activePage ? _active : _inactive).width;
      positionChild(i, Offset(x, 0.0));
      x += width + _dotGap;
    }
  }

  @override
  bool shouldRelayout(_IndicatorLayoutDelegate oldDelegate) =>
      page != oldDelegate.page || count != oldDelegate.count;
}

/// Paints all indicator dots and the active pill in a single pass, driven
/// directly by the scroll controller for continuous per-frame animation
/// without any layout.
class _CarouselDotsPainter extends CustomPainter {
  _CarouselDotsPainter({
    required this.controller,
    required this.count,
    required this.step,
    required this.outline,
    required this.primary,
  }) : super(repaint: controller);

  final ScrollController controller;
  final int count;
  final double step;
  final Color outline;
  final Color primary;

  static final _shape = g2Border(BorderRadius.circular(3));
  final _paint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final page = _indicatorPage(controller, step, count);
    const dotMinWidth = _IndicatorLayoutDelegate._dotMinWidth;
    const dotGap = _IndicatorLayoutDelegate._dotGap;
    const dotActiveExtra = _IndicatorLayoutDelegate._dotActiveExtra;
    const dotHeight = _IndicatorLayoutDelegate._dotHeight;
    final total = count * dotMinWidth + (count - 1) * dotGap + dotActiveExtra;
    var x = (size.width - total) / 2.0;
    for (var i = 0; i < count; i++) {
      final t = (1.0 - (page - i).abs()).clamp(0.0, 1.0);
      final w = dotMinWidth + dotActiveExtra * t;
      _paint.color = Color.lerp(outline, primary, t)!;
      _shape.paintInterior(canvas, Rect.fromLTWH(x, 0, w, dotHeight), _paint);
      x += w + dotGap;
    }
  }

  @override
  bool shouldRepaint(_CarouselDotsPainter oldDelegate) =>
      controller != oldDelegate.controller ||
      count != oldDelegate.count ||
      step != oldDelegate.step ||
      outline != oldDelegate.outline ||
      primary != oldDelegate.primary;
}

/// Gates a carousel card's paint, hit test, semantics and focus traversal on
/// whether the layout delegate currently gives it a visible column.
class _CarouselSlot extends StatefulWidget {
  const _CarouselSlot({required this.child});

  final Widget child;

  @override
  State<_CarouselSlot> createState() => _CarouselSlotState();
}

class _CarouselSlotState extends State<_CarouselSlot> {
  final _focus = FocusNode(canRequestFocus: false, descendantsAreFocusable: false);
  bool _visible = false;
  bool _pending = false;

  void _onVisibilityChanged(bool visible) {
    if (visible == _visible) return;
    _visible = visible;
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!mounted || _focus.descendantsAreFocusable == _visible) return;
      setState(() => _focus.descendantsAreFocusable = _visible);
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus.withExternalFocusNode(
    focusNode: _focus,
    includeSemantics: false,
    child: _CarouselSlotVisibility(
      onVisibilityChanged: _onVisibilityChanged,
      child: TickerMode(enabled: _visible, child: widget.child),
    ),
  );
}

class _CarouselSlotVisibility extends SingleChildRenderObjectWidget {
  const _CarouselSlotVisibility({required this.onVisibilityChanged, required super.child});

  final ValueChanged<bool> onVisibilityChanged;

  @override
  _CarouselSlotElement createElement() => _CarouselSlotElement(this);

  @override
  _RenderCarouselSlot createRenderObject(BuildContext context) =>
      _RenderCarouselSlot(onVisibilityChanged);

  @override
  void updateRenderObject(BuildContext context, _RenderCarouselSlot renderObject) {
    renderObject.onVisibilityChanged = onVisibilityChanged;
  }
}

class _CarouselSlotElement extends SingleChildRenderObjectElement {
  _CarouselSlotElement(_CarouselSlotVisibility super.widget);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    if ((renderObject as _RenderCarouselSlot).visible) super.debugVisitOnstageChildren(visitor);
  }
}

class _RenderCarouselSlot extends RenderProxyBox {
  _RenderCarouselSlot(this.onVisibilityChanged);

  ValueChanged<bool> onVisibilityChanged;
  bool _visible = false;

  bool get visible => _visible;

  @override
  void performLayout() {
    final next = constraints.maxWidth >= 1.0;
    if (next) {
      super.performLayout();
    } else {
      size = constraints.biggest;
    }
    if (next == _visible) return;
    _visible = next;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
    onVisibilityChanged(next);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_visible) super.paint(context, offset);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _visible && super.hitTest(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_visible) super.visitChildrenForSemantics(visitor);
  }
}

class _WeightedCard extends StatelessWidget {
  const _WeightedCard({
    required this.item,
    required this.heroWidth,
    required this.heroHeight,
    required this.useReveal,
    this.hero,
    this.onFocus,
  });

  static const _heroRadius = BorderRadius.all(Radius.circular(AppRadius.hero));
  static final _badgeDecoration = ShapeDecoration(
    color: Colors.black.withValues(alpha: 0.58),
    shape: g2Border(BorderRadius.circular(AppRadius.concentric(AppRadius.hero, 14))),
  );

  final MediaCardItem item;
  final double heroWidth;
  final double heroHeight;
  final bool useReveal;
  final ValueListenable<bool>? hero;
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
                decoration: _badgeDecoration,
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

    final visuals = Stack(
      fit: StackFit.expand,
      children: [
        CoverBackdrop(
          artworkAsset: item.artworkAsset,
          decodeWidth: heroWidth,
          decodeHeight: heroHeight,
        ),
        if (item.active) ActiveEqualizer(card: true),
        if (useReveal)
          _WidthRevealOpacity(
            heroWidth: heroWidth,
            child: OverflowBox(
              minWidth: heroWidth,
              maxWidth: heroWidth,
              alignment: AlignmentDirectional.topStart,
              child: RepaintBoundary(child: overlay),
            ),
          )
        else
          overlay,
        if (item.onTap == null) const ColoredBox(color: Colors.black38),
      ],
    );

    Widget buildCard(bool isHero, Widget? child) {
      return MediaCardSemantics(
        item: item,
        onTap: isHero ? item.onTap : onFocus,
        onTapHint: isHero ? null : s.focusCard,
        child: ClipRSuperellipse(
          borderRadius: _heroRadius,
          child: Stack(
            fit: StackFit.expand,
            children: [
              child!,
              Material(
                type: MaterialType.transparency,
                child: PressGuard(
                  identity: (item.pressIdentity, isHero),
                  child: InkWell(onTap: isHero ? item.onTap : onFocus),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final listenable = hero;
    if (listenable == null) return buildCard(true, visuals);
    return ValueListenableBuilder<bool>(
      valueListenable: listenable,
      child: visuals,
      builder: (_, isHero, child) => buildCard(isHero, child),
    );
  }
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
  bool get alwaysNeedsCompositing => child != null;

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
