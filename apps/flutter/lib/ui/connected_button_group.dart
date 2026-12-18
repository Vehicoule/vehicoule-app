import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../home/edge_fade.dart';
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

/// Reusable M3E monochrome connected button group serving both:
/// - **Action mode** (`selectedIndex == null`): borderless `colors.surface`
///   segments with `colors.onSurface` ink and spring-morphed inner seams.
/// - **Toggle mode** (`selectedIndex != null`): selected segment switches to
///   `colors.primary` / `colors.onPrimary` with full [AppRadius.pill] corners,
///   while unselected segments keep `colors.surface` / `colors.onSurface` and
///   [AppRadius.groupInner] inner seams.
///
/// Automatically falls back to a clean vertical stack when `maxWidth < 320` or
/// `textScale > 1.5`, preserving >= 48 dp touch targets and multi-line wrapping.
class ConnectedButtonGroup extends StatelessWidget {
  const ConnectedButtonGroup({
    super.key,
    required this.segments,
    this.selectedIndex,
    this.header,
    this.height = 52.0,
    this.maxWidth,
  }) : assert(segments.length >= 2),
       assert(selectedIndex == null || (selectedIndex >= 0 && selectedIndex < segments.length));

  final List<ConnectedButtonSegment> segments;
  final int? selectedIndex;

  /// Optional top viewport header inset for [EdgeActions]. Falls back to
  /// [FeedViewport.headerOf] when omitted; if no [FeedViewport] ancestor is
  /// present, renders without an enclosing [EdgeActions].
  final double? header;

  /// Minimum segment height (clamped to >= 52 dp).
  final double height;

  /// Optional available width override; otherwise measured via [LayoutBuilder].
  final double? maxWidth;

  static const _flexBias = 5.0;

  @override
  Widget build(BuildContext context) {
    final feed = FeedViewport.maybeOf(context);
    final edgeHeader = feed != null ? (header ?? feed.header ?? 0.0) : null;
    final fixedWidth = maxWidth;
    if (fixedWidth != null) {
      return _buildForWidth(context, fixedWidth, edgeHeader: edgeHeader);
    }
    return LayoutBuilder(
      builder: (context, bounds) =>
          _buildForWidth(context, bounds.maxWidth, edgeHeader: edgeHeader),
    );
  }

  Widget _buildForWidth(
    BuildContext context,
    double availableWidth, {
    required double? edgeHeader,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labelStyle = theme.textTheme.labelLarge!;
    final textDirection = Directionality.of(context);
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final stacked = availableWidth < 320 || textScale > 1.5;
    final minHeight = math.max(52.0, height);
    final count = segments.length;

    final weights = [
      for (var i = 0; i < count; i++)
        segments[i].onPressed == null
            ? 0.0
            : (i == 0
                  ? 1.0
                  : i == count - 1
                  ? -1.0
                  : 0.5),
    ];
    final identities = [
      for (var i = 0; i < count; i++) segments[i].actionIdentity ?? (i, selectedIndex == i),
    ];

    double pressMagnitude(int i, double bias, PressSpringState scope) {
      if (count == 2) {
        return (i == 0 ? math.max(0.0, bias) : math.max(0.0, -bias)).clamp(0.0, 1.25);
      }
      if (!scope.statesFor(i).value.contains(WidgetState.pressed)) return 0.0;
      return bias.abs().clamp(0.0, 1.25);
    }

    BorderRadiusGeometry segmentRadius(int i, double pressMag) {
      final isSelected = selectedIndex == i;
      if (isSelected) return BorderRadius.circular(AppRadius.pill);
      final inner =
          (AppRadius.groupInner - (AppRadius.groupInner - AppRadius.seamPressed) * pressMag).clamp(
            4.0,
            AppRadius.groupInner + 2.0,
          );
      if (stacked) {
        return BorderRadius.vertical(
          top: Radius.circular(i == 0 ? AppRadius.pill : inner),
          bottom: Radius.circular(i == count - 1 ? AppRadius.pill : inner),
        );
      }
      return BorderRadiusDirectional.horizontal(
        start: Radius.circular(i == 0 ? AppRadius.pill : inner),
        end: Radius.circular(i == count - 1 ? AppRadius.pill : inner),
      );
    }

    Widget buildButton(
      int i,
      PressSpringState scope,
      BorderRadiusGeometry radius, {
      double? width,
      double? fixedHeight,
    }) {
      final seg = segments[i];
      final isSelected = selectedIndex == i;
      final bg = isSelected ? colors.primary : colors.surface;
      final fg = isSelected ? colors.onPrimary : colors.onSurface;
      final button = MergeSemantics(
        child: Semantics(
          selected: selectedIndex != null ? isSelected : null,
          child: scope.trackPointer(
            i,
            enabled: seg.onPressed != null,
            child: FilledButton(
              key: seg.key,
              statesController: scope.statesFor(i),
              onPressed: seg.onPressed,
              style: FilledButton.styleFrom(
                minimumSize: Size(48, minHeight),
                fixedSize: width != null && fixedHeight != null ? Size(width, fixedHeight) : null,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                elevation: 0,
                shadowColor: Colors.transparent,
                backgroundColor: bg,
                foregroundColor: fg,
                textStyle: labelStyle,
                side: BorderSide.none,
                animationDuration: Duration.zero,
                shape: g2Border(radius),
              ),
              child: Row(
                mainAxisSize: stacked ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (seg.icon != null) ...[Icon(seg.icon, size: 18), const SizedBox(width: 8)],
                  Flexible(
                    child: ellipsizedText(
                      seg.label,
                      null,
                      maxLines: stacked ? 2 : 1,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final Widget sized = stacked ? SizedBox(width: double.infinity, child: button) : button;
      if (edgeHeader == null) return sized;
      return EdgeActions(
        header: edgeHeader,
        kind: EdgeKind.card,
        borderRadius: radius.resolve(textDirection),
        child: sized,
      );
    }

    final totalGap = AppSpace.segmentGap * (count - 1);
    final usable = math.max(48.0 * count, availableWidth - totalGap);
    final baseWidth = usable / count;
    final maxDelta = math.min(_flexBias, math.max(0.0, baseWidth - 48.0));
    final rowHeight = stacked
        ? minHeight
        : math.max(
            minHeight,
            (measureText(context, 'Ag', labelStyle).height + 24.0).ceilToDouble(),
          );

    return PressSpring(
      key: ValueKey((stacked, count)),
      weights: weights,
      identities: identities,
      builder: (context, bias, scope, _) {
        // Single pressed segment, computed once per frame with scalar state
        // instead of allocating a list per segment inside widthFor.
        var activeIndex = -1;
        var pressedCount = 0;
        for (var j = 0; j < count; j++) {
          if (scope.statesFor(j).value.contains(WidgetState.pressed)) {
            activeIndex = j;
            pressedCount++;
          }
        }

        double? widthFor(int i) {
          if (stacked) return null;
          if (count == 2) {
            final delta = (bias * maxDelta).clamp(-maxDelta * 1.4, maxDelta * 1.4);
            return (baseWidth + (i == 0 ? delta : -delta)).clamp(48.0, usable - 48.0);
          }
          if (pressedCount != 1) return baseWidth;
          final mag = bias.abs().clamp(0.0, 1.25) * maxDelta;
          return activeIndex == i ? baseWidth + mag : baseWidth - mag / (count - 1);
        }

        Widget segment(int i) => buildButton(
          i,
          scope,
          segmentRadius(i, pressMagnitude(i, bias, scope)),
          width: widthFor(i),
          fixedHeight: stacked ? null : rowHeight,
        );

        final children = [for (var i = 0; i < count; i++) segment(i)];
        return stacked
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: AppSpace.segmentGap,
                children: children,
              )
            : Row(mainAxisSize: MainAxisSize.min, spacing: AppSpace.segmentGap, children: children);
      },
    );
  }
}
