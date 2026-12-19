import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'explore_model.dart';

/// Opens a calm M3E G2 modal bottom sheet listing global and per-country
/// Explore regions with zero [ClipPathLayer] usage.
Future<ExploreRegion?> showRegionPickerSheet(
  BuildContext context, {
  required ExploreRegion currentRegion,
  required List<ExploreRegion> regions,
}) {
  if (regions.isEmpty) return Future<ExploreRegion?>.value(null);
  final s = Strings.of(context);
  return showModalBottomSheet<ExploreRegion>(
    context: context,
    useSafeArea: true,
    useRootNavigator: true,
    isScrollControlled: true,
    routeSettings: RouteSettings(name: s.region),
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    shape: g2Border(const BorderRadius.vertical(top: Radius.circular(AppRadius.hero))),
    clipBehavior: Clip.none,
    showDragHandle: false,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      final colors = theme.colorScheme;
      final text = theme.textTheme;
      final size = MediaQuery.sizeOf(sheetContext);
      final gutter = compactGutter(size.width);
      final maxSheetHeight = math.min(size.height * 0.72, 560.0);

      final globalOptions = regions.where((r) => r.isGlobal).toList();
      final countryOptions = regions.where((r) => !r.isGlobal).toList();
      List<Widget> group(List<ExploreRegion> options) => [
        for (final (i, option) in options.indexed) ...[
          if (i > 0) const SizedBox(height: AppSpace.groupGap),
          _RegionOptionRow(
            option: option,
            selected: option == currentRegion,
            isFirst: i == 0,
            isLast: i == options.length - 1,
          ),
        ],
      ];

      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxSheetHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 16),
                        decoration: ShapeDecoration(
                          color: colors.outlineVariant,
                          shape: g2Border(BorderRadius.circular(2)),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
                      child: Semantics(
                        namesRoute: true,
                        header: true,
                        label: s.region,
                        child: ExcludeSemantics(child: Text(s.region, style: text.titleLarge)),
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  key: const ValueKey('region-sheet-scroll'),
                  padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ...group(globalOptions),
                      if (globalOptions.isNotEmpty && countryOptions.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(6, 16, 6, 8),
                          child: Text(
                            s.byCountry,
                            style: text.labelLarge?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ),
                      ...group(countryOptions),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _RegionOptionRow extends StatelessWidget {
  const _RegionOptionRow({
    required this.option,
    required this.selected,
    required this.isFirst,
    required this.isLast,
  });

  final ExploreRegion option;
  final bool selected;
  final bool isFirst;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final s = Strings.of(context);
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final label = option.displayName(s.regionLabel);
    final fg = selected ? colors.onPrimary : colors.onSurface;
    final rowRadius = BorderRadius.vertical(
      top: isFirst ? outer : inner,
      bottom: isLast ? outer : inner,
    );

    return Semantics(
      selected: selected,
      button: true,
      child: ClipRSuperellipse(
        borderRadius: rowRadius,
        child: Material(
          key: ValueKey('region-option-${option.key}'),
          color: selected ? colors.primary : colors.surface,
          child: InkWell(
            onTap: () => Navigator.of(context).pop(option),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                child: Row(
                  children: [
                    Icon(
                      option.isGlobal ? Icons.public_rounded : Icons.location_on_rounded,
                      size: 22,
                      color: selected ? colors.onPrimary : colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleMedium?.copyWith(color: fg),
                      ),
                    ),
                    if (selected) ...[
                      const SizedBox(width: 8),
                      Icon(Icons.check_rounded, size: 22, color: colors.onPrimary),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Interactive M3E surface pill (`🌍 France ▾`) that opens [showRegionPickerSheet].
class RegionPickerChip extends StatelessWidget {
  const RegionPickerChip({
    super.key,
    required this.toggleKey,
    required this.region,
    required this.regions,
    required this.onSelected,
    required this.actionScope,
  });

  final Key toggleKey;
  final ExploreRegion region;
  final List<ExploreRegion> regions;
  final ValueChanged<ExploreRegion> onSelected;
  final Object actionScope;

  Future<void> _open(BuildContext context) async {
    final picked = await showRegionPickerSheet(context, currentRegion: region, regions: regions);
    if (!context.mounted || picked == null || picked == region) return;
    onSelected(picked);
  }

  @override
  Widget build(BuildContext context) {
    if (regions.length <= 1) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final s = Strings.of(context);
    final regionLabel = region.displayName(s.regionLabel);

    return EdgeActions(
      kind: EdgeKind.card,
      radius: AppRadius.chip,
      child: MergeSemantics(
        child: ExpressivePillButton(
          key: toggleKey,
          onPressed: () => _open(context),
          actionIdentity: (actionScope, region),
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          background: colors.surface,
          foreground: colors.onSurface,
          textStyle: text.labelLarge,
          restingRadius: AppRadius.chip,
          pressedRadius: AppRadius.pressed,
          child: Semantics(
            label: '${s.selectRegion}: $regionLabel',
            excludeSemantics: true,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.public_rounded, size: 18),
                const SizedBox(width: 6),
                Flexible(child: ellipsizedText(regionLabel, null)),
                const SizedBox(width: 2),
                const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
