import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'feed.dart';
import 'tokens.dart';

export 'feed.dart';

/// Visual and cutoff profile for a feed item crossing the viewport edge.
enum EdgeKind { label, row, card }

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

  @override
  RenderEdgeTuck createRenderObject(BuildContext context) =>
      RenderEdgeTuck()..configure(context, this);

  @override
  void updateRenderObject(BuildContext context, RenderEdgeTuck renderObject) =>
      renderObject.configure(context, this);
}

/// Paint configuration without a reference to the widget subtree.
typedef EdgeProfile = ({
  EdgeKind kind,
  bool first,
  bool last,
  bool paintEffects,
  double radius,
  BorderRadius? borderRadius,
});

/// All distances are local to the item. Positive gaps are inside the viewport.
class EdgeGeometry {
  const EdgeGeometry(this.visible, this.opacity, this.clip, this.corners, this.nearCutoff);

  final bool visible, nearCutoff;
  final int opacity;
  final Rect clip;
  final BorderRadius? corners;
  bool get interior => opacity == 255 && corners == null;

  bool paintsLike(EdgeGeometry other) =>
      (interior && other.interior) ||
      (visible == other.visible &&
          opacity == other.opacity &&
          clip == other.clip &&
          corners == other.corners);

  factory EdgeGeometry.resolve(EdgeProfile item, Size size, double topGap, double bottomGap) {
    final h = size.height;
    final clip = Rect.fromLTRB(0, math.max(0, -topGap), size.width, h + math.min(0, bottomGap));
    final cutoff = edgeCutoff(item.kind, h);
    final remaining = clip.height - cutoff;
    final near = remaining.abs() <= 2;
    if (remaining <= 0) return EdgeGeometry(false, 0, clip, null, near);
    if (!item.paintEffects) return EdgeGeometry(true, 255, clip, null, near);

    final full = edgeFadeEnd(item.kind, h);
    final span = math.max(1.0, full - cutoff);
    final alpha = clip.height >= full ? 255 : (255 * remaining / span).round();
    final row = item.kind == EdgeKind.row;
    final morph =
        row && ((!item.first && topGap < full + 2) || (!item.last && bottomGap < full + 2));
    if (item.kind == EdgeKind.label || (!morph && topGap >= 0 && bottomGap >= 0)) {
      return EdgeGeometry(true, alpha, clip, null, near);
    }

    Radius corner(double gap, bool outer, Radius? radius) {
      if (!row && gap >= 0) return Radius.zero;
      final r = radius?.x ?? item.radius;
      if (!row || outer || gap <= 0) return Radius.circular(r);
      final inner = math.min(AppRadius.groupInner, r);
      final t = ((full + 2 - gap) / span).clamp(0.0, 1.0);
      return Radius.circular(inner + (r - inner) * t);
    }

    final br = item.borderRadius;
    return EdgeGeometry(
      true,
      alpha,
      clip,
      BorderRadius.only(
        topLeft: corner(topGap, item.first, br?.topLeft),
        topRight: corner(topGap, item.first, br?.topRight),
        bottomLeft: corner(bottomGap, item.last, br?.bottomLeft),
        bottomRight: corner(bottomGap, item.last, br?.bottomRight),
      ),
      near,
    );
  }
}

class RenderEdgeTuck extends RenderProxyBox {
  late EdgeProfile _profile;
  ValueChanged<bool>? _onVisibility;
  late FeedMetrics _metrics;
  late double header, _layoutHeight;
  ScrollController? get scroll => _metrics.scroll;
  ScrollPosition? get position => _metrics.position;
  EdgeKind get kind => _profile.kind;
  double get radius => _profile.radius;
  bool get first => _profile.first;
  bool get last => _profile.last;
  bool get paintEffects => _profile.paintEffects;

  final _opacity = LayerHandle<OpacityLayer>();
  final _clip = LayerHandle<ClipRSuperellipseLayer>();
  final _childLayer = LayerHandle<OffsetLayer>();
  RenderAbstractViewport? _viewport;
  EdgeGeometry? _painted;
  EdgeGeometry? _pendingGeometry;
  double _origin = 0, _height = 0;
  bool _hasOrigin = false, _semantic = false, _focusAllowed = false, _pending = false;
  bool _compositing = false, _childDirty = true;

  @override
  bool get alwaysNeedsCompositing => _compositing;

  bool _wantsChildLayer(EdgeGeometry? g) =>
      g != null &&
      paintEffects &&
      kind != EdgeKind.label &&
      g.visible &&
      g.opacity > 0 &&
      (g.corners != null || g.opacity < 254) &&
      child != null &&
      !child!.isRepaintBoundary;

  void _setCompositing(bool value) {
    if (_compositing == value) return;
    _compositing = value;
    _childDirty = true;
    markNeedsCompositingBitsUpdate();
  }

  @override
  void markNeedsPaint() {
    _childDirty = true;
    super.markNeedsPaint();
  }

  @override
  void markNeedsCompositingBitsUpdate() {
    _childDirty = true;
    super.markNeedsCompositingBitsUpdate();
  }

  void _markNeedsEdgePaint() => super.markNeedsPaint();

  void configure(BuildContext context, EdgeTuck next) {
    final scope = FeedScope.of(context);
    scope.metrics.bind(context);
    final inset = next.header ?? scope.header;
    final profile = (
      kind: next.kind,
      first: next.first,
      last: next.last,
      radius: next.radius,
      borderRadius: next.borderRadius,
      paintEffects: next.paintEffects,
    );
    final rebind = attached && _metrics != scope.metrics;
    if (attached &&
        !rebind &&
        _profile == profile &&
        header == inset &&
        _layoutHeight == scope.viewport.height &&
        _onVisibility == next.onVisibility) {
      return;
    }
    if (rebind) _unsubscribe();
    _profile = profile;
    if (_onVisibility != next.onVisibility) _focusAllowed = false;
    _onVisibility = next.onVisibility;
    header = inset;
    _layoutHeight = scope.viewport.height;
    _metrics = scope.metrics;
    if (rebind) _subscribe();
    if (attached) _invalidate();
  }

  void _subscribe() {
    _metrics.addListener(_scroll);
    _metrics.layout.addListener(_layoutChanged);
  }

  void _unsubscribe() {
    _metrics.removeListener(_scroll);
    _metrics.layout.removeListener(_layoutChanged);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    var viewport = RenderAbstractViewport.maybeOf(this);
    while (viewport is RenderViewportBase && viewport.axis == Axis.horizontal) {
      final parent = viewport.parent;
      viewport = parent == null ? null : RenderAbstractViewport.maybeOf(parent);
    }
    _viewport = viewport;
    _subscribe();
    _invalidate();
  }

  @override
  void detach() {
    _unsubscribe();
    _viewport = null;
    _hasOrigin = false;
    _painted = null;
    _pendingGeometry = null;
    _compositing = false;
    _clearLayers();
    super.detach();
  }

  @override
  void dispose() {
    _clearLayers();
    super.dispose();
  }

  @override
  void performLayout() {
    final oldSize = hasSize ? size : null;
    final oldPainted = _painted;
    super.performLayout();
    // Horizontal-only width resizes (e.g. WeightedCardCarousel flings) keep the
    // item's vertical origin unchanged; preserve _hasOrigin and skip the
    // post-frame localToGlobal walk when stably interior.
    if (oldSize != null &&
        oldSize.width != size.width &&
        oldSize.height == size.height &&
        _hasOrigin &&
        oldPainted != null &&
        oldPainted.interior &&
        _semantic &&
        _focusAllowed &&
        !_compositing) {
      _childDirty = true;
      _pendingGeometry = null;
      _painted = _resolve(_origin - _metrics.scrollPixels, _height);
      return;
    }
    _painted = null;
    _pendingGeometry = null;
    _hasOrigin = false;
    _childDirty = true;
    _syncAfterLayout();
  }

  EdgeGeometry _resolve(double y, double height) =>
      EdgeGeometry.resolve(_profile, size, y - header, height - y - size.height);

  EdgeGeometry? _measure({bool cacheOrigin = false}) {
    final viewport = _viewport;
    if (viewport == null || !viewport.attached || !hasSize) return null;
    if (viewport case final RenderBox box when !box.hasSize) return null;
    final y = localToGlobal(Offset.zero, ancestor: viewport).dy;
    if (!y.isFinite) return null;
    final height = viewport.paintBounds.height;
    if (cacheOrigin) {
      _origin = y + _metrics.pixels;
      _height = height;
      _hasOrigin = true;
    }
    return _resolve(y, height);
  }

  /// Measures using the cached scroll origin when valid, avoiding the
  /// `localToGlobal` ancestor walk on the scroll hot path. Falls back to a
  /// full measure when the origin is stale (after layout, detach, or a
  /// viewport height change).
  EdgeGeometry? _measureCached() {
    final viewport = _viewport;
    if (_hasOrigin && viewport != null && viewport.attached && hasSize) {
      if (viewport case final RenderBox box when !box.hasSize) return null;
      if (viewport.paintBounds.height == _height) {
        final y = _origin - _metrics.scrollPixels;
        if (y.isFinite) return _resolve(y, _height);
      }
    }
    return _measure(cacheOrigin: true);
  }

  void _layoutChanged() {
    // Extent estimates change as slivers materialize. A retained interior
    // needs a new origin for prediction, but its pixels are still valid.
    _pendingGeometry = null;
    final previous = _painted;
    final current = _measure(cacheOrigin: true);
    if (current != null &&
        _semantic == current.visible &&
        _focusAllowed == current.visible &&
        (previous == null ? !current.nearCutoff : current.paintsLike(previous))) {
      if (previous != null) {
        _painted = current;
        _setCompositing(_wantsChildLayer(current));
      }
      return;
    }
    _invalidate();
  }

  void _invalidate() {
    _painted = null;
    _pendingGeometry = null;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
    _syncAfterLayout();
  }

  void _scroll() {
    if (!_hasOrigin || _viewport?.paintBounds.height != _height) {
      _invalidate();
      return;
    }
    final y = _origin - _metrics.scrollPixels;
    final old = _painted;
    if (old == null) {
      final cutoff = edgeCutoff(kind, size.height);
      if (!_semantic &&
          !_compositing &&
          (y + size.height < header + cutoff - 2 || y > _height - cutoff + 2)) {
        return;
      }
      final next = _resolve(y, _height);
      _setCompositing(_wantsChildLayer(next));
      if (next.nearCutoff || next.visible != _semantic) {
        _setSemantic(next.visible, force: next.nearCutoff);
        _syncAfterLayout();
      }
      return;
    }
    // Skip geometry allocations on the hot path, including the row corner
    // transition just outside the fade band.
    final rowMargin = kind == EdgeKind.row ? edgeFadeEnd(kind, size.height) + 2 : 0.0;
    final topMargin = first ? 0.0 : rowMargin;
    final bottomMargin = last ? 0.0 : rowMargin;
    if (old.interior &&
        _semantic &&
        !_compositing &&
        y >= header + topMargin &&
        y + size.height <= _height - bottomMargin) {
      return;
    }
    final next = _resolve(y, _height);
    _setCompositing(_wantsChildLayer(next));
    if (next.nearCutoff || next.visible != _semantic) {
      _setSemantic(next.visible, force: next.nearCutoff);
      _syncAfterLayout();
    }
    if (old.visible != next.visible || (next.visible && !old.paintsLike(next))) {
      _pendingGeometry = next;
      _markNeedsEdgePaint();
    }
  }

  void _setSemantic(bool visible, {bool force = false}) {
    if (!force && visible == _semantic) return;
    _semantic = visible;
    markNeedsSemanticsUpdate();
  }

  // A jumping sliver may skip paint altogether. Read its final transform
  // before changing focus, including for retained offscreen children.
  void _syncAfterLayout() {
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!attached) return;
      final g = _measureCached();
      final visible = g?.visible ?? false;
      final wants = _painted != null && _wantsChildLayer(g);
      _setCompositing(wants);
      if (!wants) {
        _childLayer.layer = null;
        _childDirty = true;
      }
      _setSemantic(visible);
      if (_focusAllowed != visible) {
        _focusAllowed = visible;
        _onVisibility?.call(visible);
      }
    });
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_semantic) super.visitChildrenForSemantics(visitor);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final g = _measure();
    return g != null &&
        g.visible &&
        g.clip.contains(position) &&
        super.hitTest(result, position: position);
  }

  void _clearLayers() {
    _opacity.layer = null;
    _clip.layer = null;
    _childLayer.layer = null;
    _childDirty = true;
  }

  void _paintContent(PaintingContext context, Offset offset) {
    final g = _painted!;
    if (_compositing && needsCompositing && _wantsChildLayer(g)) {
      var layer = _childLayer.layer;
      if (_childDirty || layer == null) {
        layer ??= OffsetLayer();
        layer.offset = offset;
        context.pushLayer(layer, super.paint, Offset.zero, childPaintBounds: paintBounds);
        _childLayer.layer = layer;
        _childDirty = false;
      } else {
        layer.offset = offset;
        context.addLayer(layer);
      }
    } else {
      _childLayer.layer = null;
      _childDirty = true;
      super.paint(context, offset);
    }
  }

  void _paintChild(PaintingContext context, Offset offset) {
    final g = _painted!;
    final corners = g.corners;
    if (corners == null) {
      _clip.layer = null;
      _paintContent(context, offset);
    } else {
      _clip.layer = context.pushClipRSuperellipse(
        needsCompositing,
        offset,
        g.clip,
        corners.toRSuperellipse(g.clip),
        _paintContent,
        oldLayer: _clip.layer,
      );
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final g = _painted = _pendingGeometry ?? _measureCached();
    _pendingGeometry = null;
    final visible = g?.visible ?? false;
    _setSemantic(visible);
    if (visible != _focusAllowed || _wantsChildLayer(g) != _compositing) {
      _syncAfterLayout();
    }
    if (g == null || g.opacity == 0) {
      _clearLayers();
    } else if (g.opacity >= 254) {
      _opacity.layer = null;
      _paintChild(context, offset);
    } else {
      _opacity.layer = context.pushOpacity(
        offset,
        g.opacity,
        _paintChild,
        oldLayer: _opacity.layer,
      );
    }
  }
}
