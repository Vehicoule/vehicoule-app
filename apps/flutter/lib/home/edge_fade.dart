import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../ui/tokens.dart';

class _FeedMetricsNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// Publishes the enclosing feed viewport height, optional vertical scroll
/// controller, optional shared header/gutter geometry, and vertical scroll
/// metrics invalidation notifications to [EdgeTuck] descendants.
///
/// A viewport or sibling sliver can resize around a cached [RepaintBoundary]
/// without scrolling or laying out its children again (e.g. mini-player entry,
/// filter switch, or `correctPixels()`). Listening to vertical
/// [ScrollMetricsNotification] lets [RenderEdgeTuck] invalidate stale cached
/// paint positions without rebuilding descendant widgets.
class FeedViewport extends StatefulWidget {
  const FeedViewport({
    super.key,
    required this.height,
    this.scroll,
    this.header,
    this.gutter,
    required this.child,
  });

  final double height;
  final ScrollController? scroll;

  /// Optional top chrome / header inset shared with feed descendants.
  final double? header;

  /// Optional horizontal page gutter shared with feed descendants.
  final double? gutter;

  final Widget child;

  static double of(BuildContext context) => _FeedViewportScope.of(context).data.height;

  static FeedViewport? maybeOf(BuildContext context) => _FeedViewportScope.maybeOf(context)?.data;

  static double? headerOf(BuildContext context) => maybeOf(context)?.header;

  static double? gutterOf(BuildContext context) => maybeOf(context)?.gutter;

  /// Fires on EVERY vertical [ScrollMetricsNotification] (even unchanged
  /// dimensions, e.g. `correctPixels()` snaps), unlike the filtered edge-tuck
  /// notifier; banner restoration depends on this.
  static Listenable? bannerMetricsOf(BuildContext context) =>
      _FeedViewportScope.maybeOf(context)?.bannerMetrics;

  @override
  State<FeedViewport> createState() => _FeedViewportState();
}

class _FeedViewportState extends State<FeedViewport> {
  final _metrics = _FeedMetricsNotifier();
  final _bannerMetrics = _FeedMetricsNotifier();
  double? _lastViewport;
  double? _lastMinExtent;
  double? _lastMaxExtent;
  bool? _lastHasDimensions;

  @override
  void dispose() {
    _metrics.dispose();
    _bannerMetrics.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollMetricsNotification>(
    onNotification: (notification) {
      final m = notification.metrics;
      if (m.axis == Axis.vertical) {
        _bannerMetrics.notify();
        final hasDims = m.hasContentDimensions;
        final viewport = m.viewportDimension;
        final minExtent = hasDims ? m.minScrollExtent : null;
        final maxExtent = hasDims ? m.maxScrollExtent : null;
        if (hasDims != _lastHasDimensions ||
            viewport != _lastViewport ||
            minExtent != _lastMinExtent ||
            maxExtent != _lastMaxExtent) {
          _lastHasDimensions = hasDims;
          _lastViewport = viewport;
          _lastMinExtent = minExtent;
          _lastMaxExtent = maxExtent;
          _metrics.notify();
        }
      }
      return false;
    },
    child: _FeedViewportScope(
      data: widget,
      metrics: _metrics,
      bannerMetrics: _bannerMetrics,
      child: widget.child,
    ),
  );
}

class _FeedViewportScope extends InheritedWidget {
  const _FeedViewportScope({
    required this.data,
    required this.metrics,
    required this.bannerMetrics,
    required super.child,
  });

  final FeedViewport data;
  final ChangeNotifier metrics;
  final ChangeNotifier bannerMetrics;

  static _FeedViewportScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_FeedViewportScope>()!;

  static _FeedViewportScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_FeedViewportScope>();

  @override
  bool updateShouldNotify(_FeedViewportScope oldWidget) =>
      data.height != oldWidget.data.height ||
      data.scroll != oldWidget.data.scroll ||
      data.header != oldWidget.data.header ||
      data.gutter != oldWidget.data.gutter ||
      metrics != oldWidget.metrics ||
      bannerMetrics != oldWidget.bannerMetrics;
}

/// Visual and cutoff profile for a feed item crossing the viewport edge.
enum EdgeKind { label, row, card }

enum _EdgeState { unknown, interior, tucking, hidden }

/// Minimum visible height before an item of [kind] and [height] is treated as hidden.
double edgeCutoff(EdgeKind kind, double height) => switch (kind) {
  EdgeKind.card => math.min(18.0, height * .26),
  EdgeKind.row => math.min(16.0, height * .26),
  EdgeKind.label => math.min(12.0, height * .4),
};

/// Visible height at which an item of [kind] and [height] finishes its edge fade.
double edgeFadeEnd(EdgeKind kind, double height) => switch (kind) {
  EdgeKind.card => math.min(height, 44.0),
  EdgeKind.row => math.min(height, 44.0),
  EdgeKind.label => height,
};

/// Wraps an interactive feed item with [EdgeTuck] and mirrors its cutoff to focus traversal.
///
/// Slivers keep clipped actions mounted. Mirror the actual tuck cutoff rather
/// than treating every cached action as available to the keyboard.
class EdgeActions extends StatefulWidget {
  const EdgeActions({
    super.key,
    this.header,
    required this.kind,
    this.first = false,
    this.last = false,
    this.radius = 24.0,
    this.borderRadius,
    this.paintEffects = true,
    required this.child,
  });

  final double? header;
  final double radius;
  final BorderRadius? borderRadius;
  final EdgeKind kind;
  final bool first, last;
  final bool paintEffects;
  final Widget child;

  @override
  State<EdgeActions> createState() => _EdgeActionsState();
}

class _EdgeActionsState extends State<EdgeActions> {
  final _focus = FocusNode(canRequestFocus: false, descendantsAreFocusable: false);

  void _setVisible(bool visible) {
    if (mounted) _focus.descendantsAreFocusable = visible;
  }

  @override
  Widget build(BuildContext context) => Focus.withExternalFocusNode(
    focusNode: _focus,
    includeSemantics: false,
    child: EdgeTuck(
      header: widget.header,
      kind: widget.kind,
      first: widget.first,
      last: widget.last,
      radius: widget.radius,
      borderRadius: widget.borderRadius,
      paintEffects: widget.paintEffects,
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

/// Lazy viewport-edge tucking for scrolled feed items: zero clips, layers, or
/// repaints while stably inside the viewport, and continuous G2 superellipse
/// clipping + exit fade only on the 1-2 items crossing the scroll boundary.
class EdgeTuck extends SingleChildRenderObjectWidget {
  const EdgeTuck({
    super.key,
    this.header,
    required this.kind,
    this.first = false,
    this.last = false,
    this.radius = 24.0,
    this.borderRadius,
    this.paintEffects = true,
    this.onVisibility,
    required super.child,
  });

  final double? header;
  final EdgeKind kind;
  final bool first, last;
  final double radius;
  final BorderRadius? borderRadius;
  final bool paintEffects;
  final ValueChanged<bool>? onVisibility;

  static ScrollPosition? _verticalScrollPosition(BuildContext context, ScrollController? scroll) {
    if (scroll != null && scroll.positions.length == 1) {
      return scroll.position;
    }
    return Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
  }

  @override
  RenderEdgeTuck createRenderObject(BuildContext context) {
    final scope = _FeedViewportScope.of(context);
    final feed = scope.data;
    final effectiveHeader = header ?? feed.header ?? 0.0;
    return RenderEdgeTuck(
      feed.height,
      effectiveHeader,
      kind,
      first,
      last,
      radius,
      onVisibility,
      _verticalScrollPosition(context, feed.scroll),
      borderRadius: borderRadius,
      paintEffects: paintEffects,
      scrollController: feed.scroll,
      metricsNotifier: scope.metrics,
    );
  }

  @override
  void updateRenderObject(BuildContext context, covariant RenderEdgeTuck renderObject) {
    final scope = _FeedViewportScope.of(context);
    final feed = scope.data;
    final height = feed.height;
    final effectiveHeader = header ?? feed.header ?? 0.0;
    final pos = _verticalScrollPosition(context, feed.scroll);
    final scrollChanged = renderObject.scroll != feed.scroll;
    final positionChanged = renderObject.position != pos;
    final metricsChanged = renderObject.metricsNotifier != scope.metrics;
    if (scrollChanged) renderObject.scroll = feed.scroll;
    if (positionChanged) renderObject.position = pos;
    if (metricsChanged) renderObject.metricsNotifier = scope.metrics;

    final propsChanged =
        renderObject.height != height ||
        renderObject.header != effectiveHeader ||
        renderObject.kind != kind ||
        renderObject.first != first ||
        renderObject.last != last ||
        renderObject.paintEffects != paintEffects ||
        renderObject.onVisibility != onVisibility ||
        renderObject.radius != radius ||
        renderObject.borderRadius != borderRadius;
    if (!propsChanged && !positionChanged && !scrollChanged && !metricsChanged) {
      return;
    }
    renderObject
      ..height = height
      ..header = effectiveHeader
      ..kind = kind
      ..first = first
      ..last = last
      ..radius = radius
      ..borderRadius = borderRadius
      ..paintEffects = paintEffects
      ..onVisibility = onVisibility
      .._edgeState = _EdgeState.unknown
      .._syncVisibility()
      ..markNeedsSemanticsUpdate()
      ..markNeedsPaint();
  }
}

/// Render object backing [EdgeTuck].
class RenderEdgeTuck extends RenderProxyBox {
  RenderEdgeTuck(
    this.height,
    this.header,
    this.kind,
    this.first,
    this.last,
    this.radius,
    this.onVisibility,
    ScrollPosition? pos, {
    this.borderRadius,
    this.paintEffects = true,
    ScrollController? scrollController,
    ChangeNotifier? metricsNotifier,
  }) : _scroll = scrollController,
       _position = pos,
       _metrics = metricsNotifier;

  double height, header;
  EdgeKind kind;
  bool first, last;
  double radius;
  BorderRadius? borderRadius;
  bool paintEffects;
  ScrollController? _scroll;
  ScrollPosition? _position;
  ChangeNotifier? _metrics;
  ScrollPosition? _lastObservedPosition;
  RenderAbstractViewport? _cachedViewport;
  ValueChanged<bool>? onVisibility;
  bool _syncPending = false;
  bool _visible = false;
  bool? _lastInView;
  bool _semanticsInView = false;

  _EdgeState _edgeState = _EdgeState.unknown;
  double _lastPaintY = 0;
  double _lastPaintPixels = 0;
  double _lastViewportHeight = 0;

  // Cached superellipse clip geometry to avoid per-frame allocations/closures.
  double _clipTop = double.nan;
  double _clipBottom = double.nan;
  double _clipWidth = double.nan;
  double _clipTopLeft = double.nan;
  double _clipTopRight = double.nan;
  double _clipBottomLeft = double.nan;
  double _clipBottomRight = double.nan;
  Rect _cachedClipRect = Rect.zero;
  RSuperellipse? _cachedClipShape;

  final _opacityLayer = LayerHandle<OpacityLayer>();
  final _clipLayer = LayerHandle<ClipRSuperellipseLayer>();

  ScrollController? get scroll => _scroll;
  set scroll(ScrollController? value) {
    if (_scroll == value) return;
    if (attached) _detachScrollListener();
    _scroll = value;
    if (attached) _attachScrollListener();
    _edgeState = _EdgeState.unknown;
  }

  ScrollPosition? get position {
    final controller = _scroll;
    if (controller != null && controller.positions.length == 1) {
      return controller.position;
    }
    return _position;
  }

  set position(ScrollPosition? value) {
    if (_position == value) return;
    if (attached && _scroll == null) _position?.removeListener(_onScroll);
    _position = value;
    if (attached && _scroll == null) _position?.addListener(_onScroll);
    _edgeState = _EdgeState.unknown;
  }

  ChangeNotifier? get metricsNotifier => _metrics;
  set metricsNotifier(ChangeNotifier? value) {
    if (_metrics == value) return;
    if (attached) _metrics?.removeListener(_onMetricsChanged);
    _metrics = value;
    if (attached) _metrics?.addListener(_onMetricsChanged);
    _edgeState = _EdgeState.unknown;
  }

  void _attachScrollListener() {
    if (_scroll != null) {
      _scroll!.addListener(_onScroll);
    } else {
      _position?.addListener(_onScroll);
    }
  }

  void _detachScrollListener() {
    _scroll?.removeListener(_onScroll);
    _position?.removeListener(_onScroll);
  }

  bool _setSemanticsInView(bool inView) {
    if (_lastInView == inView && _semanticsInView == inView) return false;
    _lastInView = inView;
    _semanticsInView = inView;
    markNeedsSemanticsUpdate();
    return true;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _cachedViewport = _findVerticalViewport();
    _attachScrollListener();
    _metrics?.addListener(_onMetricsChanged);
    _syncVisibility();
  }

  @override
  void detach() {
    _detachScrollListener();
    _metrics?.removeListener(_onMetricsChanged);
    _cachedViewport = null;
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    _syncVisibility();
    _edgeState = _EdgeState.unknown;
  }

  @override
  bool get alwaysNeedsCompositing => false;

  @override
  void dispose() {
    _detachScrollListener();
    _metrics?.removeListener(_onMetricsChanged);
    _cachedViewport = null;
    _cachedClipShape = null;
    _opacityLayer.layer = null;
    _clipLayer.layer = null;
    super.dispose();
  }

  double get _cutoff => edgeCutoff(kind, size.height);

  double _visibleHeight(double windowTop, double windowBottom) {
    final top = windowTop > 0.0 ? windowTop : 0.0;
    final bottom = windowBottom < size.height ? windowBottom : size.height;
    return bottom > top ? bottom - top : 0.0;
  }

  _EdgeState _classify(double windowTop, double windowBottom) {
    final visibleH = _visibleHeight(windowTop, windowBottom);
    final cutoff = _cutoff;
    if (visibleH <= cutoff - 2.0) return _EdgeState.hidden;
    if (!paintEffects) {
      return visibleH >= cutoff + 2.0 ? _EdgeState.interior : _EdgeState.tucking;
    }
    final stableInside = windowTop <= -2.0 && windowBottom >= size.height + 2.0;
    if (!stableInside) return _EdgeState.tucking;
    if (kind == EdgeKind.row) {
      final full = edgeFadeEnd(kind, size.height);
      if ((!first && -windowTop < full + 4.0) ||
          (!last && windowBottom - size.height < full + 4.0)) {
        return _EdgeState.tucking;
      }
    }
    return _EdgeState.interior;
  }

  RenderAbstractViewport? _findVerticalViewport() {
    var viewport = RenderAbstractViewport.maybeOf(this);
    while (viewport is RenderViewportBase && viewport.axis == Axis.horizontal) {
      final parent = viewport.parent;
      viewport = parent != null ? RenderAbstractViewport.maybeOf(parent) : null;
    }
    return viewport;
  }

  RenderAbstractViewport? _verticalViewport() {
    final cached = _cachedViewport;
    if (cached != null && cached.attached) return cached;
    if (!attached) return null;
    return _cachedViewport = _findVerticalViewport();
  }

  double? _measureY(RenderAbstractViewport viewport) {
    if (viewport case final RenderBox box when !box.hasSize) return null;
    final y = localToGlobal(Offset.zero, ancestor: viewport).dy;
    // Slivers can retain a focused child after a jump but give it a zero paint
    // transform. Treat an unprojectable child as outside the viewport.
    return y.isFinite ? y : null;
  }

  void _onMetricsChanged() {
    if (!attached || !hasSize) return;
    final viewport = _verticalViewport();
    final y = viewport != null ? _measureY(viewport) : null;
    final vh = viewport?.paintBounds.height ?? 0.0;
    final pos = position;
    if (y != null &&
        _edgeState != _EdgeState.unknown &&
        y == _lastPaintY &&
        vh == _lastViewportHeight &&
        pos == _lastObservedPosition &&
        (pos == null || !pos.hasPixels || pos.pixels == _lastPaintPixels)) {
      return;
    }
    _edgeState = _EdgeState.unknown;
    final inView = y != null && _visibleHeight(header - y, vh - y) > _cutoff;
    final changed = _setSemanticsInView(inView);
    if (changed || (onVisibility != null && _visible != inView)) {
      _syncVisibility();
    }
    markNeedsPaint();
  }

  void _onScroll() {
    if (!attached || !hasSize) return;
    final pos = position;
    if (pos == null || !pos.hasPixels) return;
    final viewport = _verticalViewport();
    final positionSwapped = !identical(pos, _lastObservedPosition);
    final viewportChanged = viewport == null || viewport.paintBounds.height != _lastViewportHeight;
    if (_edgeState == _EdgeState.unknown || positionSwapped || viewportChanged) {
      _edgeState = _EdgeState.unknown;
      _lastObservedPosition = pos;
      final inView = _inView;
      final changed = _setSemanticsInView(inView);
      if (viewportChanged || positionSwapped) {
        if (!changed) markNeedsSemanticsUpdate();
      }
      if (viewportChanged ||
          positionSwapped ||
          changed ||
          (onVisibility != null && _visible != inView)) {
        _syncVisibility();
      }
      markNeedsPaint();
      return;
    }
    final predictedY = _lastPaintY - (pos.pixels - _lastPaintPixels);
    final predictedTop = header - predictedY;
    final predictedBottom = _lastViewportHeight - predictedY;
    final next = _classify(predictedTop, predictedBottom);
    final predictedVisibleH = _visibleHeight(predictedTop, predictedBottom);
    final cutoff = _cutoff;
    final bool? predictedInView = switch (next) {
      _EdgeState.interior => true,
      _EdgeState.hidden => false,
      _EdgeState.tucking =>
        (predictedVisibleH - cutoff).abs() <= 2.0 ? null : predictedVisibleH > cutoff,
      _EdgeState.unknown => null,
    };
    final semanticsChanged = predictedInView == null || predictedInView != _lastInView;
    final focusChanged =
        predictedInView == null || (onVisibility != null && predictedInView != _visible);
    if (semanticsChanged) {
      if (predictedInView != null) {
        _setSemanticsInView(predictedInView);
      } else {
        markNeedsSemanticsUpdate();
      }
    }
    if (semanticsChanged || focusChanged) {
      _syncVisibility();
    }
    if (next == _EdgeState.tucking || next != _edgeState) {
      markNeedsPaint();
    }
  }

  bool get _inView {
    if (!attached || !hasSize) return false;
    final viewport = _verticalViewport();
    if (viewport == null || !viewport.attached) return false;
    final y = _measureY(viewport);
    if (y == null) return false;
    return _visibleHeight(header - y, viewport.paintBounds.height - y) > _cutoff;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_semanticsInView) super.visitChildrenForSemantics(visitor);
  }

  // A fast jump can skip a sliver's paint entirely. Sync after layout even
  // then, and avoid using hit tests or semantics reads to seed paint caches.
  void _syncVisibility() {
    if (_syncPending) return;
    _syncPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncPending = false;
      if (!attached || !hasSize) return;
      final visible = _inView;
      _setSemanticsInView(visible);
      if (onVisibility != null && _visible != visible) {
        _visible = visible;
        onVisibility?.call(visible);
      }
    });
  }

  void _clearLayers() {
    _opacityLayer.layer = null;
    _clipLayer.layer = null;
  }

  void _prepareClip(
    double visTop,
    double visBottom,
    double topLeft,
    double topRight,
    double bottomLeft,
    double bottomRight,
  ) {
    final w = size.width;
    if (_cachedClipShape != null &&
        _clipTop == visTop &&
        _clipBottom == visBottom &&
        _clipWidth == w &&
        _clipTopLeft == topLeft &&
        _clipTopRight == topRight &&
        _clipBottomLeft == bottomLeft &&
        _clipBottomRight == bottomRight) {
      return;
    }
    _clipTop = visTop;
    _clipBottom = visBottom;
    _clipWidth = w;
    _clipTopLeft = topLeft;
    _clipTopRight = topRight;
    _clipBottomLeft = bottomLeft;
    _clipBottomRight = bottomRight;
    _cachedClipRect = Rect.fromLTRB(0.0, visTop, w, visBottom);
    _cachedClipShape = RSuperellipse.fromRectAndCorners(
      _cachedClipRect,
      topLeft: topLeft > 0.0 ? Radius.circular(topLeft) : Radius.zero,
      topRight: topRight > 0.0 ? Radius.circular(topRight) : Radius.zero,
      bottomLeft: bottomLeft > 0.0 ? Radius.circular(bottomLeft) : Radius.zero,
      bottomRight: bottomRight > 0.0 ? Radius.circular(bottomRight) : Radius.zero,
    );
  }

  void _paintCachedClip(PaintingContext context, Offset offset) {
    _clipLayer.layer = context.pushClipRSuperellipse(
      needsCompositing,
      offset,
      _cachedClipRect,
      _cachedClipShape!,
      super.paint,
      oldLayer: _clipLayer.layer,
    );
  }

  void _paintFaded(
    PaintingContext context,
    Offset offset,
    int alpha,
    PaintingContextCallback painter,
  ) {
    if (alpha <= 0) {
      _clearLayers();
      return;
    }
    if (alpha >= 254) {
      _opacityLayer.layer = null;
      painter(context, offset);
      return;
    }
    _opacityLayer.layer = context.pushOpacity(
      offset,
      alpha,
      painter,
      oldLayer: _opacityLayer.layer,
    );
  }

  /// Shared [paint] early-exit reset when the item is not projectable.
  void _resetInvisiblePaint() {
    _edgeState = _EdgeState.unknown;
    _clearLayers();
    _setSemanticsInView(false);
    if (onVisibility != null && _visible) _syncVisibility();
  }

  /// Exit-fade alpha in the `[cutoff, cutoff + span]` band; zero-allocation.
  static int _fadeAlpha(double visHeight, double cutoff, double span) =>
      (((visHeight - cutoff) / span).clamp(0.0, 1.0) * 255).round();

  /// Cached-clip paint plus exit-fade opacity inside the band; card + row paths.
  void _paintClipped(
    PaintingContext context,
    Offset offset,
    double visHeight,
    double cutoff,
    double full,
  ) {
    if (visHeight >= full) {
      _opacityLayer.layer = null;
      _paintCachedClip(context, offset);
      return;
    }
    final span = math.max(1.0, full - cutoff);
    _paintFaded(context, offset, _fadeAlpha(visHeight, cutoff, span), _paintCachedClip);
  }

  static double _rowCorner(
    double gap,
    bool outer,
    double outerRadius,
    double innerRadius,
    double full,
    double span,
  ) {
    if (outer) return outerRadius;
    final t = ((full + 2.0 - gap) / span).clamp(0.0, 1.0);
    return innerRadius + (outerRadius - innerRadius) * t;
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!attached || !hasSize) return false;
    final viewport = _verticalViewport();
    if (viewport == null || !viewport.attached) return false;
    final y = _measureY(viewport);
    if (y == null) return false;
    final vh = viewport.paintBounds.height;
    final visTop = math.max(0.0, header - y);
    final visBottom = math.min(size.height, vh - y);
    return visBottom - visTop > _cutoff &&
        position.dx >= 0.0 &&
        position.dx < size.width &&
        position.dy >= visTop &&
        position.dy < visBottom &&
        super.hitTest(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!attached || !hasSize) {
      _resetInvisiblePaint();
      return;
    }
    final viewport = _verticalViewport();
    if (viewport == null || !viewport.attached) {
      _resetInvisiblePaint();
      return;
    }
    if (viewport case final RenderBox box when !box.hasSize) {
      _resetInvisiblePaint();
      return;
    }

    final vh = viewport.paintBounds.height;
    final pos = position;
    final y = _measureY(viewport);
    if (y == null) {
      _resetInvisiblePaint();
      return;
    }

    _lastPaintY = y;
    _lastViewportHeight = vh;
    _lastObservedPosition = pos;
    if (pos != null && pos.hasPixels) _lastPaintPixels = pos.pixels;

    final h = size.height;
    final windowTop = header - y;
    final windowBottom = vh - y;
    final visTop = windowTop > 0.0 ? windowTop : 0.0;
    final visBottom = windowBottom < h ? windowBottom : h;
    final visHeight = visBottom > visTop ? visBottom - visTop : 0.0;
    final cutoff = _cutoff;
    final inView = visHeight > cutoff;
    _setSemanticsInView(inView);
    if (onVisibility != null && _visible != inView) {
      _syncVisibility();
    }
    if (!inView) {
      _edgeState = _EdgeState.hidden;
      _clearLayers();
      return;
    }

    if (!paintEffects) {
      _edgeState = visHeight >= cutoff + 2.0 ? _EdgeState.interior : _EdgeState.tucking;
      _clearLayers();
      super.paint(context, offset);
      return;
    }

    final full = edgeFadeEnd(kind, h);
    final fullyInside = windowTop <= 0.0 && windowBottom >= h;
    if (kind == EdgeKind.label) {
      _clipLayer.layer = null;
      if (fullyInside || visHeight >= full) {
        _edgeState = _EdgeState.interior;
        _opacityLayer.layer = null;
        super.paint(context, offset);
        return;
      }
      _edgeState = _EdgeState.tucking;
      final span = math.max(1.0, full - cutoff);
      _paintFaded(context, offset, _fadeAlpha(visHeight, cutoff, span), super.paint);
      return;
    }

    if (kind == EdgeKind.card) {
      if (fullyInside) {
        _edgeState = _EdgeState.interior;
        _clearLayers();
        super.paint(context, offset);
        return;
      }
      _edgeState = _EdgeState.tucking;
      final br = borderRadius;
      final topLeft = windowTop > 0.0 ? (br?.topLeft.x ?? radius) : 0.0;
      final topRight = windowTop > 0.0 ? (br?.topRight.x ?? radius) : 0.0;
      final bottomLeft = windowBottom < h ? (br?.bottomLeft.x ?? radius) : 0.0;
      final bottomRight = windowBottom < h ? (br?.bottomRight.x ?? radius) : 0.0;
      _prepareClip(visTop, visBottom, topLeft, topRight, bottomLeft, bottomRight);
      _paintClipped(context, offset, visHeight, cutoff, full);
      return;
    }

    // EdgeKind.row: fast-path when away from both edges; otherwise morph inner
    // corners groupInner -> outer per corner as neighbors fade out and clip/fade
    // cleanly over the final tuck band.
    final br = borderRadius;
    final outerTL = br?.topLeft.x ?? radius;
    final outerTR = br?.topRight.x ?? radius;
    final outerBL = br?.bottomLeft.x ?? radius;
    final outerBR = br?.bottomRight.x ?? radius;
    final innerTL = math.min(AppRadius.groupInner, outerTL);
    final innerTR = math.min(AppRadius.groupInner, outerTR);
    final innerBL = math.min(AppRadius.groupInner, outerBL);
    final innerBR = math.min(AppRadius.groupInner, outerBR);
    final span = math.max(1.0, full - cutoff);
    final topGap = -windowTop;
    final botGap = windowBottom - h;
    final topLeft = _rowCorner(topGap, first, outerTL, innerTL, full, span);
    final topRight = _rowCorner(topGap, first, outerTR, innerTR, full, span);
    final bottomLeft = _rowCorner(botGap, last, outerBL, innerBL, full, span);
    final bottomRight = _rowCorner(botGap, last, outerBR, innerBR, full, span);
    if (fullyInside &&
        topLeft <= (first ? outerTL : innerTL) &&
        topRight <= (first ? outerTR : innerTR) &&
        bottomLeft <= (last ? outerBL : innerBL) &&
        bottomRight <= (last ? outerBR : innerBR)) {
      _edgeState = _EdgeState.interior;
      _clearLayers();
      super.paint(context, offset);
      return;
    }

    _edgeState = _EdgeState.tucking;
    _prepareClip(
      visTop,
      visBottom,
      windowTop > 0.0 ? outerTL : topLeft,
      windowTop > 0.0 ? outerTR : topRight,
      windowBottom < h ? outerBL : bottomLeft,
      windowBottom < h ? outerBR : bottomRight,
    );
    _paintClipped(context, offset, visHeight, cutoff, full);
  }
}
