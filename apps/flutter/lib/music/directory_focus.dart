import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/tokens.dart';

/// Computes the vertical scroll offset that keeps a focused directory control
/// clear of the floating top bar [header] and within [viewportDimension].
///
/// Returns `null` when the item is already visible inside
/// `[header, viewportDimension]` or when no scroll adjustment is needed.
double? computeHeaderClearedScrollOffset({
  required double pixels,
  required double minScrollExtent,
  required double maxScrollExtent,
  required double viewportDimension,
  required double header,
  required double revealTop,
  required double revealBottom,
  double clearance = 8.0,
}) {
  if (!pixels.isFinite || !revealTop.isFinite || !revealBottom.isFinite || viewportDimension <= 0) {
    return null;
  }
  final currentTop = revealTop - pixels;
  final currentBottom = viewportDimension + (revealBottom - pixels);
  if (currentTop >= header && currentBottom <= viewportDimension) {
    return null;
  }

  final itemHeight = math.max(0.0, currentBottom - currentTop);
  final maxClearance = math.max(0.0, viewportDimension - header - itemHeight);
  final topInset = header + math.min(clearance, maxClearance);
  final topTarget = (revealTop - topInset).clamp(minScrollExtent, maxScrollExtent).toDouble();
  final bottomTarget = revealBottom.clamp(minScrollExtent, maxScrollExtent).toDouble();

  final target = currentTop < header ? topTarget : math.min(bottomTarget, topTarget);
  return (target - pixels).abs() > 0.5 ? target : null;
}

/// Keeps keyboard focus traversal inside a scrolling Library directory clear of
/// the floating top bar (`header`) while honoring reduced motion and nested
/// horizontal scrollables (such as the artist alphabetical index rail).
class DirectoryFocusScope extends StatefulWidget {
  const DirectoryFocusScope({
    super.key,
    required this.scroll,
    required this.header,
    required this.child,
  });

  final ScrollController scroll;
  final double header;
  final Widget child;

  @override
  State<DirectoryFocusScope> createState() => _DirectoryFocusScopeState();
}

class _DirectoryFocusScopeState extends State<DirectoryFocusScope> {
  late final ReadingOrderTraversalPolicy _policy = ReadingOrderTraversalPolicy(
    requestFocusCallback: _requestFocus,
  );
  FocusNode? _handledByTraversal;

  void _requestFocus(
    FocusNode node, {
    ScrollPositionAlignmentPolicy? alignmentPolicy,
    double? alignment,
    Duration? duration,
    Curve? curve,
  }) {
    node.requestFocus();
    final nodeContext = node.context;
    if (nodeContext == null || !nodeContext.mounted) return;

    final vertical = Scrollable.maybeOf(nodeContext, axis: Axis.vertical);
    if (vertical == null || !widget.scroll.positions.contains(vertical.position)) {
      Scrollable.ensureVisible(
        nodeContext,
        alignment: alignment ?? 1,
        alignmentPolicy: alignmentPolicy ?? ScrollPositionAlignmentPolicy.explicit,
        duration: duration ?? Duration.zero,
        curve: curve ?? Curves.ease,
      );
      return;
    }

    _handledByTraversal = node;
    scheduleMicrotask(() {
      if (identical(_handledByTraversal, node)) _handledByTraversal = null;
    });
    _revealNode(
      nodeContext,
      verticalPosition: vertical.position,
      revealHorizontal: true,
      alignmentPolicy: alignmentPolicy,
      alignment: alignment,
      duration: duration,
      curve: curve,
    );
  }

  void _onFocusChange(bool hasFocus) {
    if (!hasFocus || !mounted) return;
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null || identical(primary, _handledByTraversal)) return;
    final nodeContext = primary.context;
    if (nodeContext == null || !nodeContext.mounted) return;
    final vertical = Scrollable.maybeOf(nodeContext, axis: Axis.vertical);
    if (vertical == null || !widget.scroll.positions.contains(vertical.position)) return;
    _revealNode(nodeContext, verticalPosition: vertical.position, revealHorizontal: false);
  }

  void _revealNode(
    BuildContext nodeContext, {
    required ScrollPosition verticalPosition,
    required bool revealHorizontal,
    ScrollPositionAlignmentPolicy? alignmentPolicy,
    double? alignment,
    Duration? duration,
    Curve? curve,
  }) {
    final render = nodeContext.findRenderObject();
    if (render == null || !render.attached) return;

    final reduced = AppMotion.isReduced(nodeContext);
    final motionDuration = reduced ? Duration.zero : (duration ?? Durations.short4);
    final motionCurve = curve ?? Easing.standard;

    if (revealHorizontal) {
      final horizontal = Scrollable.maybeOf(nodeContext, axis: Axis.horizontal);
      if (horizontal != null && horizontal.position.hasPixels) {
        unawaited(
          horizontal.position.ensureVisible(
            render,
            alignment: alignment ?? 1,
            alignmentPolicy: alignmentPolicy ?? ScrollPositionAlignmentPolicy.explicit,
            duration: motionDuration,
            curve: motionCurve,
          ),
        );
      }
    }

    if (!verticalPosition.hasPixels || !verticalPosition.hasViewportDimension) return;
    var viewport = RenderAbstractViewport.maybeOf(render);
    while (viewport is RenderViewportBase && viewport.axis == Axis.horizontal) {
      final parent = viewport.parent;
      viewport = parent == null ? null : RenderAbstractViewport.maybeOf(parent);
    }
    if (viewport == null || !viewport.attached) return;

    final revealTop = viewport.getOffsetToReveal(render, 0.0).offset;
    final revealBottom = viewport.getOffsetToReveal(render, 1.0).offset;
    final target = computeHeaderClearedScrollOffset(
      pixels: verticalPosition.pixels,
      minScrollExtent: verticalPosition.minScrollExtent,
      maxScrollExtent: verticalPosition.maxScrollExtent,
      viewportDimension: verticalPosition.viewportDimension,
      header: widget.header,
      revealTop: revealTop,
      revealBottom: revealBottom,
    );
    if (target == null) return;

    if (motionDuration == Duration.zero) {
      verticalPosition.jumpTo(target);
    } else {
      unawaited(verticalPosition.animateTo(target, duration: motionDuration, curve: motionCurve));
    }
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onFocusChange: _onFocusChange,
    child: FocusTraversalGroup(policy: _policy, child: widget.child),
  );
}
