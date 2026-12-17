import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Publishes the enclosing feed viewport height to [EdgeTuck] descendants.
///
/// A viewport can resize around a cached sliver without scrolling or laying
/// out its children again (e.g. the mini-player entering or leaving).
class FeedViewport extends InheritedWidget {
  const FeedViewport({super.key, required this.height, required super.child});

  final double height;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FeedViewport>()!.height;

  @override
  bool updateShouldNotify(FeedViewport oldWidget) => height != oldWidget.height;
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
    required this.header,
    required this.kind,
    this.first = false,
    this.last = false,
    this.radius = 24.0,
    required this.child,
  });

  final double header, radius;
  final EdgeKind kind;
  final bool first, last;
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
    required this.header,
    required this.kind,
    this.first = false,
    this.last = false,
    this.radius = 24.0,
    this.onVisibility,
    required super.child,
  });

  final double header;
  final EdgeKind kind;
  final bool first, last;
  final double radius;
  final ValueChanged<bool>? onVisibility;

  @override
  RenderEdgeTuck createRenderObject(BuildContext context) => RenderEdgeTuck(
    FeedViewport.of(context),
    header,
    kind,
    first,
    last,
    radius,
    onVisibility,
    Scrollable.maybeOf(context)?.position,
  );

  @override
  void updateRenderObject(BuildContext context, covariant RenderEdgeTuck renderObject) {
    final height = FeedViewport.of(context);
    final pos = Scrollable.maybeOf(context)?.position;
    if (renderObject.position != pos) renderObject.position = pos;
    if (renderObject.height == height &&
        renderObject.header == header &&
        renderObject.kind == kind &&
        renderObject.first == first &&
        renderObject.last == last &&
        renderObject.onVisibility == onVisibility &&
        renderObject.radius == radius) {
      return;
    }
    renderObject
      ..height = height
      ..header = header
      ..kind = kind
      ..first = first
      ..last = last
      ..radius = radius
      ..onVisibility = onVisibility
      .._syncVisibility()
      ..markNeedsSemanticsUpdate()
      .._edgeState = _EdgeState.unknown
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
    ScrollPosition? pos,
  ) : _position = pos;

  double height, header;
  EdgeKind kind;
  bool first, last;
  double radius;
  ScrollPosition? _position;
  ValueChanged<bool>? onVisibility;
  bool _syncPending = false;
  bool _visible = false;
  bool? _lastInView;

  _EdgeState _edgeState = _EdgeState.unknown;
  double _lastPaintY = 0;
  double _lastPaintPixels = 0;
  double _lastViewportHeight = 0;

  final _opacityLayer = LayerHandle<OpacityLayer>();
  final _clipLayer = LayerHandle<ClipRSuperellipseLayer>();

  ScrollPosition? get position => _position;
  set position(ScrollPosition? value) {
    if (_position == value) return;
    if (attached) _position?.removeListener(_onScroll);
    _position = value;
    if (attached) _position?.addListener(_onScroll);
    _edgeState = _EdgeState.unknown;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _syncVisibility();
    _position?.addListener(_onScroll);
  }

  @override
  void detach() {
    _position?.removeListener(_onScroll);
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
    _position?.removeListener(_onScroll);
    _opacityLayer.layer = null;
    _clipLayer.layer = null;
    super.dispose();
  }

  double get _cutoff => edgeCutoff(kind, size.height);

  double _visibleHeight(double windowTop, double windowBottom) =>
      math.max(0.0, math.min(size.height, windowBottom) - math.max(0.0, windowTop));

  _EdgeState _classify(double windowTop, double windowBottom) {
    final visibleH = _visibleHeight(windowTop, windowBottom);
    final cutoff = _cutoff;
    if (visibleH <= cutoff - 2.0) return _EdgeState.hidden;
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

  void _onScroll() {
    if (!attached || !hasSize) return;
    final pos = _position;
    if (pos == null || !pos.hasPixels) return;
    final viewport = RenderAbstractViewport.maybeOf(this);
    if (_edgeState == _EdgeState.unknown ||
        viewport == null ||
        viewport.paintBounds.height != _lastViewportHeight) {
      _syncVisibility();
      markNeedsSemanticsUpdate();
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
    final visibilityChanged =
        predictedInView == null ||
        predictedInView != _lastInView ||
        (onVisibility != null && predictedInView != _visible);
    if (visibilityChanged) {
      _syncVisibility();
      markNeedsSemanticsUpdate();
    }
    if (next == _EdgeState.tucking || next != _edgeState) {
      markNeedsPaint();
    }
  }

  ({Rect window, double y, double viewportHeight})? get _windowGeometry {
    final viewport = RenderAbstractViewport.maybeOf(this);
    if (viewport == null) return null;
    final y = localToGlobal(Offset.zero, ancestor: viewport).dy;
    // Slivers can retain a focused child after a jump but give it a zero paint
    // transform. Treat an unprojectable child as outside the viewport.
    if (!y.isFinite) return null;
    final viewportHeight = viewport.paintBounds.height;
    return (
      window: Rect.fromLTRB(0, header - y, size.width, viewportHeight - y),
      y: y,
      viewportHeight: viewportHeight,
    );
  }

  Rect? get _window => _windowGeometry?.window;

  bool get _inView {
    final window = _window;
    return window != null && window.intersect(paintBounds).height > _cutoff;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    final inView = _inView;
    _lastInView = inView;
    if (inView) super.visitChildrenForSemantics(visitor);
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
      if (_lastInView != visible) {
        _lastInView = visible;
        markNeedsSemanticsUpdate();
      }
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

  void _paintClipped(PaintingContext context, Offset offset, Rect rect, RSuperellipse shape) {
    _clipLayer.layer = context.pushClipRSuperellipse(
      needsCompositing,
      offset,
      rect,
      shape,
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

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final window = _window;
    if (window == null) return false;
    final rect = window.intersect(paintBounds);
    return rect.height > _cutoff &&
        rect.contains(position) &&
        super.hitTest(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final geom = _windowGeometry;
    if (geom == null) {
      _edgeState = _EdgeState.unknown;
      _clearLayers();
      if (_lastInView != false) {
        final changed = _lastInView != null;
        _lastInView = false;
        if (changed) markNeedsSemanticsUpdate();
        if (onVisibility != null && _visible) _syncVisibility();
      }
      return;
    }
    final window = geom.window;
    _lastPaintY = geom.y;
    _lastViewportHeight = geom.viewportHeight;
    final pos = _position;
    if (pos != null && pos.hasPixels) _lastPaintPixels = pos.pixels;
    final rect = window.intersect(paintBounds);
    final cutoff = _cutoff;
    final inView = rect.height > cutoff;
    if (_lastInView != inView) {
      final changed = _lastInView != null;
      _lastInView = inView;
      if (changed) markNeedsSemanticsUpdate();
      if (onVisibility != null && _visible != inView) _syncVisibility();
    }
    if (!inView) {
      _edgeState = _EdgeState.hidden;
      _clearLayers();
      return;
    }

    final full = edgeFadeEnd(kind, size.height);
    final fullyInside = window.top <= 0 && window.bottom >= size.height;
    if (kind == EdgeKind.label) {
      _clipLayer.layer = null;
      if (fullyInside || rect.height >= full) {
        _edgeState = _EdgeState.interior;
        _opacityLayer.layer = null;
        super.paint(context, offset);
        return;
      }
      _edgeState = _EdgeState.tucking;
      final span = math.max(1.0, full - cutoff);
      final alpha = (((rect.height - cutoff) / span).clamp(0.0, 1.0) * 255).round();
      _paintFaded(context, offset, alpha, super.paint);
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
      final shape = RSuperellipse.fromRectAndRadius(rect, Radius.circular(radius));
      void drawClipped(PaintingContext ctx, Offset off) => _paintClipped(ctx, off, rect, shape);
      if (rect.height >= full) {
        _opacityLayer.layer = null;
        drawClipped(context, offset);
      } else {
        final span = math.max(1.0, full - cutoff);
        final alpha = (((rect.height - cutoff) / span).clamp(0.0, 1.0) * 255).round();
        _paintFaded(context, offset, alpha, drawClipped);
      }
      return;
    }

    // EdgeKind.row: fast-path when away from both edges; otherwise morph inner
    // corners 9 -> 24 dp as neighbors fade out and clip/fade cleanly over the
    // final tuck band.
    final span = math.max(1.0, full - cutoff);
    double corner(double gap, bool outer) {
      if (outer) return 24.0;
      final t = ((full + 2 - gap) / span).clamp(0.0, 1.0);
      return 9.0 + 15.0 * t;
    }

    final topR = corner(-window.top, first);
    final botR = corner(window.bottom - size.height, last);
    if (fullyInside && topR <= (first ? 24.0 : 9.0) && botR <= (last ? 24.0 : 9.0)) {
      _edgeState = _EdgeState.interior;
      _clearLayers();
      super.paint(context, offset);
      return;
    }

    _edgeState = _EdgeState.tucking;
    final shape = RSuperellipse.fromRectAndCorners(
      rect,
      topLeft: Radius.circular(window.top > 0 ? 24.0 : topR),
      topRight: Radius.circular(window.top > 0 ? 24.0 : topR),
      bottomLeft: Radius.circular(window.bottom < size.height ? 24.0 : botR),
      bottomRight: Radius.circular(window.bottom < size.height ? 24.0 : botR),
    );
    void drawClipped(PaintingContext ctx, Offset off) => _paintClipped(ctx, off, rect, shape);
    if (fullyInside || rect.height >= full) {
      _opacityLayer.layer = null;
      drawClipped(context, offset);
    } else {
      final alpha = (((rect.height - cutoff) / span).clamp(0.0, 1.0) * 255).round();
      _paintFaded(context, offset, alpha, drawClipped);
    }
  }
}
