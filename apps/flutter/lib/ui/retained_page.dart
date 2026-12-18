import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Retains a mounted tab or nested route while gating visibility, tickers,
/// semantics, keyboard focus, and pointer hit-testing without triggering
/// [Offstage] re-layout storms on reveal.
class RetainedPage extends StatelessWidget {
  const RetainedPage({
    super.key,
    required this.visible,
    required this.interactive,
    required this.child,
  });

  /// Whether the page is painted (state and layout stay retained when hidden).
  final bool visible;

  /// Whether the page participates in pointer hit-testing, keyboard focus, and semantics.
  final bool interactive;

  final Widget child;

  @override
  Widget build(BuildContext context) => _PageGate(
    visible: visible,
    interactive: interactive,
    child: TickerMode(
      enabled: visible && interactive,
      child: ExcludeFocus(excluding: !visible || !interactive, child: child),
    ),
  );
}

/// Zero-relayout visibility, pointer, and semantics gate that preserves cached
/// child layout while skipping all painting, hit-testing, semantics, and
/// onstage widget-tree traversal when hidden.
class _PageGate extends SingleChildRenderObjectWidget {
  const _PageGate({required this.visible, required this.interactive, required super.child});

  final bool visible;
  final bool interactive;

  @override
  _RenderPageGate createRenderObject(BuildContext context) => _RenderPageGate(visible, interactive);

  @override
  void updateRenderObject(BuildContext context, _RenderPageGate renderObject) {
    renderObject.updateGate(visible, interactive);
  }

  @override
  SingleChildRenderObjectElement createElement() => _PageGateElement(this);
}

class _PageGateElement extends SingleChildRenderObjectElement {
  _PageGateElement(_PageGate super.widget);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    if ((widget as _PageGate).visible) {
      super.debugVisitOnstageChildren(visitor);
    }
  }
}

class _RenderPageGate extends RenderProxyBox {
  _RenderPageGate(this._visible, this._interactive);

  bool _visible;
  bool _interactive;

  /// Applies both gate flags atomically: paint invalidation only when
  /// visibility changed, and semantics invalidation computed once against the
  /// previous combined state rather than intermediate per-setter states.
  void updateGate(bool visible, bool interactive) {
    if (_visible == visible && _interactive == interactive) return;
    final wasSemantics = _visible && _interactive;
    final repaint = _visible != visible;
    _visible = visible;
    _interactive = interactive;
    if (repaint) markNeedsPaint();
    if ((_visible && _interactive) != wasSemantics) {
      markNeedsSemanticsUpdate();
    }
  }

  @override
  bool get alwaysNeedsCompositing => false;

  @override
  bool paintsChild(RenderBox child) {
    assert(child.parent == this);
    return _visible;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_visible) return;
    super.paint(context, offset);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _visible && _interactive && super.hitTest(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_visible && _interactive) super.visitChildrenForSemantics(visitor);
  }
}
