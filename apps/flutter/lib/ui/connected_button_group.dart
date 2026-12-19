import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'edge_tuck.dart';
import 'press.dart';
import 'text.dart';
import 'tokens.dart';

/// Descriptor for one segment inside a [ConnectedButtonGroup].
class ConnectedButtonSegment {
  const ConnectedButtonSegment({
    this.key,
    required this.label,
    this.icon,
    this.actionIdentity,
    this.onPressed,
  });

  final Key? key;
  final String label;
  final IconData? icon;
  final Object? actionIdentity;
  final VoidCallback? onPressed;
}

/// Connected actions or single-selection toggles with a stacked compact layout.
class ConnectedButtonGroup extends StatelessWidget {
  const ConnectedButtonGroup({
    super.key,
    required this.segments,
    this.selectedIndex,
    this.height = 52.0,
  }) : assert(segments.length >= 2),
       assert(selectedIndex == null || (selectedIndex >= 0 && selectedIndex < segments.length));

  final List<ConnectedButtonSegment> segments;
  final int? selectedIndex;

  /// Minimum segment height (clamped to >= 52 dp).
  final double height;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final gap = AppSpace.segmentGap * (segments.length - 1);
      final width = (bounds.maxWidth - gap) / segments.length;
      final stacked =
          bounds.maxWidth < 320 || width < 48 || MediaQuery.textScalerOf(context).scale(16) > 24;
      final expand = !stacked && bounds.hasBoundedWidth;
      return Flex(
        direction: stacked ? Axis.vertical : Axis.horizontal,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: stacked && bounds.hasBoundedWidth
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.center,
        spacing: AppSpace.segmentGap,
        children: [
          for (var i = 0; i < segments.length; i++) _segment(i, stacked, expand ? width : null),
        ],
      );
    },
  );

  Widget _segment(int i, bool stacked, double? width) {
    final segment = segments[i];
    final enabled = segment.onPressed != null;
    return PressSpring(
      weights: [enabled ? 1 : 0],
      identities: [
        (
          segment.actionIdentity ?? segment.key ?? segment.label,
          selectedIndex == i,
          stacked,
          segments.length,
        ),
      ],
      builder: (context, value, scope, _) {
        final press = value.clamp(0.0, 1.25);
        final button = _button(context, i, stacked, press, scope);
        if (width == null) return button;
        // Flex redistributes the extra weight across all siblings. Limit the
        // change to about 5 dp and leave every neighbor a 48 dp target.
        final growth = math.min(5.0 * press, width - 48);
        final share = (segments.length - 1) * width;
        return Expanded(flex: (10000 * share / (share - growth)).round(), child: button);
      },
    );
  }

  Widget _button(BuildContext context, int i, bool stacked, double press, PressSpringState scope) {
    final segment = segments[i];
    final selected = selectedIndex == i;
    const outer = Radius.circular(AppRadius.pill);
    final inner = Radius.circular(
      AppRadius.groupInner + (AppRadius.seamPressed - AppRadius.groupInner) * press,
    );
    final start = i == 0 ? outer : inner;
    final end = i == segments.length - 1 ? outer : inner;
    final radius = selected
        ? const BorderRadius.all(outer)
        : stacked
        ? BorderRadius.vertical(top: start, bottom: end)
        : BorderRadiusDirectional.horizontal(start: start, end: end);
    final colors = Theme.of(context).colorScheme;
    final button = scope.trackPointer(
      0,
      enabled: segment.onPressed != null,
      child: FilledButton(
        statesController: scope.statesFor(0),
        key: segment.key,
        onPressed: segment.onPressed,
        isSelected: selectedIndex == null ? null : selected,
        style: FilledButton.styleFrom(
          sizeVariant: ButtonSizeVariant.medium,
          shapeVariant: ButtonShapeVariant.round,
          minimumSize: Size(48, math.max(52, height)),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          backgroundColor: selected ? colors.primary : colors.surface,
          foregroundColor: selected ? colors.onPrimary : colors.onSurface,
          textStyle: Theme.of(context).textTheme.labelLarge,
          shape: g2Border(radius),
          animationDuration: Duration.zero,
          elevation: 0,
          shadowColor: Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (segment.icon != null) ...[Icon(segment.icon, size: 18), const SizedBox(width: 8)],
            Flexible(
              child: ellipsizedText(
                segment.label,
                null,
                maxLines: stacked ? 2 : 1,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
    if (FeedScope.maybeOf(context) == null) return button;
    return EdgeActions(
      kind: EdgeKind.card,
      borderRadius: radius.resolve(Directionality.of(context)),
      child: button,
    );
  }
}
