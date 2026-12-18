import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../home/edge_fade.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'media_card.dart';

/// Data model for a mood/filter chip in [MoodChipRail] or tile in [MoodIconGrid].
@immutable
final class MoodChipItem {
  const MoodChipItem({
    required this.label,
    required this.pressIdentity,
    required this.onTap,
    this.icon,
    this.selected = false,
    this.key,
    this.semanticLabel,
  });

  final String label;
  final IconData? icon;
  final bool selected;
  final Object pressIdentity;
  final VoidCallback? onTap;
  final Key? key;
  final String? semanticLabel;
}

/// Single-row horizontal rail of borderless G2 squircle chips supporting both
/// action chips (leading icon) and selectable filter chips (`selected: true`).
class MoodChipRail extends StatelessWidget {
  const MoodChipRail({super.key, required this.items, this.header, this.gutter, this.listKey});

  final List<MoodChipItem> items;
  final double? header, gutter;
  final Key? listKey;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? AppSpace.gutterMax;
    final labelStyle = text.labelLarge!;
    final labelH = measureText(context, 'Ag', labelStyle, maxLines: 1).height;
    final railHeight = math.max(48.0, (labelH + 24.0).ceilToDouble());

    return SizedBox(
      height: railHeight,
      child: ListView.separated(
        key: listKey,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: effectiveGutter),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpace.chipGap),
        itemBuilder: (_, index) {
          final item = items[index];
          final fg = item.selected ? colors.onPrimary : colors.onSurface;
          final bg = item.selected ? colors.primary : colors.surface;
          final iconColor = item.selected ? colors.onPrimary : colors.onSurfaceVariant;
          return Center(
            child: EdgeActions(
              header: effectiveHeader,
              kind: EdgeKind.card,
              radius: AppRadius.chip,
              child: MergeSemantics(
                child: Semantics(
                  selected: item.selected,
                  label: item.semanticLabel,
                  child: ExpressivePillButton(
                    key: item.key,
                    onPressed: item.onTap,
                    actionIdentity: item.pressIdentity,
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    background: bg,
                    foreground: fg,
                    disabledBackground: bg.withValues(alpha: 0.5),
                    disabledForeground: fg.withValues(alpha: 0.38),
                    textStyle: labelStyle,
                    restingRadius: AppRadius.chip,
                    pressedRadius: AppRadius.pressedTight,
                    child: ExcludeSemantics(
                      excluding: item.semanticLabel != null,
                      child: item.icon != null
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(item.icon, size: 18, color: iconColor),
                                const SizedBox(width: 8),
                                ellipsizedText(item.label, null),
                              ],
                            )
                          : ellipsizedText(item.label, null),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Lazy 2-column sliver grid of borderless tonal mood tiles with concentric
/// 40 × 40 icon badges (collapses to 1 column when `maxWidth < 320 || scale > 1.5`).
class MoodIconGrid extends StatelessWidget {
  const MoodIconGrid({
    super.key,
    required this.items,
    this.header,
    this.gutter,
    required this.maxWidth,
    this.top = 0,
  });

  final List<MoodChipItem> items;
  final double? header, gutter;
  final double maxWidth, top;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? compactGutter(maxWidth);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final columns = (maxWidth < 320 || scale > 1.5) ? 1 : 2;
    const spacing = AppSpace.chipGap;
    final tileWidth = math.max(
      48.0,
      (maxWidth - 2 * effectiveGutter - (columns - 1) * spacing) / columns,
    );
    final textWidth = math.max(24.0, tileWidth - 8.0 - 40.0 - 12.0 - 8.0);
    final titleStyle = text.titleSmall!;
    var maxTextH = measureText(context, 'Ag', titleStyle, maxLines: 1).height;
    for (final item in items) {
      final h = measureText(
        context,
        item.label,
        titleStyle,
        maxWidth: textWidth,
        maxLines: 2,
      ).height;
      if (h > maxTextH) maxTextH = h;
    }
    final mainAxisExtent = math.max(56.0, (maxTextH + 16.0).ceilToDouble());

    final cardShape = g2Border(BorderRadius.circular(18));
    final cardDecoration = ShapeDecoration(color: colors.surface, shape: cardShape);
    final badgeDecoration = ShapeDecoration(
      color: colors.surfaceContainerHigh,
      shape: g2Border(BorderRadius.circular(10)),
    );

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(effectiveGutter, top, effectiveGutter, 0),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: spacing,
          crossAxisSpacing: spacing,
          mainAxisExtent: mainAxisExtent,
        ),
        itemCount: items.length,
        itemBuilder: (_, index) {
          final item = items[index];
          return EdgeActions(
            header: effectiveHeader,
            kind: EdgeKind.card,
            radius: 18,
            child: Semantics(
              button: true,
              enabled: item.onTap != null,
              label: item.semanticLabel ?? item.label,
              onTap: item.onTap,
              excludeSemantics: true,
              child: DecoratedBox(
                decoration: cardDecoration,
                child: Material(
                  key: item.key,
                  type: MaterialType.transparency,
                  shape: cardShape,
                  child: PressGuard(
                    identity: item.pressIdentity,
                    child: InkWell(
                      customBorder: cardShape,
                      onTap: item.onTap,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Row(
                          children: [
                            SizedBox.square(
                              dimension: 40,
                              child: DecoratedBox(
                                decoration: badgeDecoration,
                                child: Icon(
                                  item.icon ?? Icons.mood_rounded,
                                  size: 20,
                                  color: colors.onSurface,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(child: ellipsizedText(item.label, titleStyle, maxLines: 2)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Data model for a compact artwork tile inside [SliverGroupedTileGrid].
@immutable
final class GroupedTileItem {
  const GroupedTileItem({
    required this.title,
    this.subtitle,
    required this.artworkAsset,
    required this.pressIdentity,
    required this.onTap,
    this.leadingIcon,
    this.key,
    this.semanticLabel,
  });

  final String title;
  final String? subtitle;
  final String? artworkAsset;
  final Object pressIdentity;
  final VoidCallback? onTap;
  final IconData? leadingIcon;
  final Key? key;
  final String? semanticLabel;
}

/// Lazy 2-column grouped G2 tile grid sliver (`AppRadius.card` outer corners,
/// `AppRadius.groupInner` shared inner corners, `AppSpace.groupGap` gap,
/// concentric 46 × 46 real artwork thumbnails). Collapses to 1 column when
/// `maxWidth < 320 || scale > 1.6`.
class SliverGroupedTileGrid extends StatelessWidget {
  const SliverGroupedTileGrid({
    super.key,
    required this.items,
    this.header,
    this.gutter,
    required this.maxWidth,
    this.top = 0,
  });

  final List<GroupedTileItem> items;
  final double? header, gutter;
  final double maxWidth, top;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? compactGutter(maxWidth);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final columns = (maxWidth < 320 || scale > 1.6) ? 1 : 2;
    final titleMaxLines = scale > 1.35 ? 2 : 1;
    final hasSubtitle = items.any((i) => i.subtitle != null && i.subtitle!.isNotEmpty);
    final titleStyle = text.titleSmall!;
    final subtitleStyle = text.bodyMedium!;
    final titleH = measureText(context, 'Ag', titleStyle, maxLines: 1).height * titleMaxLines;
    final subtitleH = hasSubtitle
        ? 2.0 + measureText(context, 'Ag', subtitleStyle, maxLines: 1).height
        : 0.0;
    final tileMinHeight = math.max(62.0, (16.0 + titleH + subtitleH).ceilToDouble());

    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    const thumbOuter = Radius.circular(AppRadius.chip);
    const thumbInner = Radius.circular(AppRadius.thumbInner);
    const fullTuck = BorderRadius.all(outer);
    const leftTuck = BorderRadius.horizontal(left: outer, right: inner);
    const rightTuck = BorderRadius.horizontal(left: inner, right: outer);

    Widget buildTile(
      GroupedTileItem item, {
      required bool isFirst,
      required bool isLast,
      required bool paired,
      required int col,
    }) {
      final outerTopLeft = col == 0 && isFirst;
      final outerBottomLeft = col == 0 && isLast;

      final Widget thumbContent = SizedBox.square(
        dimension: 46,
        child: artworkThumbnail(
          context,
          artworkAsset: item.artworkAsset,
          size: 46,
          fallbackIcon: item.leadingIcon ?? Icons.music_note_rounded,
          fallbackIconSize: 20,
        ),
      );
      final Widget thumb = outerTopLeft || outerBottomLeft
          ? ClipRSuperellipse(
              borderRadius: BorderRadius.only(
                topLeft: outerTopLeft ? thumbOuter : thumbInner,
                topRight: thumbInner,
                bottomLeft: outerBottomLeft ? thumbOuter : thumbInner,
                bottomRight: thumbInner,
              ),
              child: thumbContent,
            )
          : clipArtwork(size: 46, radius: AppRadius.thumbInner, child: thumbContent);

      final BorderRadius cardRadius = paired
          ? BorderRadius.only(
              topLeft: col == 0 && isFirst ? outer : inner,
              topRight: col == 1 && isFirst ? outer : inner,
              bottomLeft: col == 0 && isLast ? outer : inner,
              bottomRight: col == 1 && isLast ? outer : inner,
            )
          : BorderRadius.vertical(top: isFirst ? outer : inner, bottom: isLast ? outer : inner);
      final tuckRadius = paired ? (col == 0 ? leftTuck : rightTuck) : fullTuck;
      final cardShape = g2Border(cardRadius);

      return EdgeActions(
        header: effectiveHeader,
        kind: EdgeKind.row,
        first: isFirst,
        last: isLast,
        borderRadius: tuckRadius,
        child: DecoratedBox(
          decoration: ShapeDecoration(color: colors.surface, shape: cardShape),
          child: Material(
            key: item.key,
            type: MaterialType.transparency,
            shape: cardShape,
            child: PressGuard(
              identity: item.pressIdentity,
              child: Semantics(
                button: true,
                enabled: item.onTap != null,
                label: item.semanticLabel ?? item.title,
                onTap: item.onTap,
                excludeSemantics: true,
                child: InkWell(
                  customBorder: cardShape,
                  onTap: item.onTap,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: tileMinHeight),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        children: [
                          thumb,
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ellipsizedText(item.title, titleStyle, maxLines: titleMaxLines),
                                if (item.subtitle != null && item.subtitle!.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  ellipsizedText(item.subtitle!, subtitleStyle),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final rowCount = columns == 1 ? items.length : (items.length / 2).ceil();

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(effectiveGutter, top, effectiveGutter, 0),
      sliver: SliverList.builder(
        itemCount: rowCount,
        itemBuilder: (_, rowIndex) {
          final start = rowIndex * columns;
          final isFirst = rowIndex == 0;
          final isLast = rowIndex == rowCount - 1;
          final bottomGap = isLast ? 0.0 : AppSpace.groupGap;
          final paired = columns == 2 && start + 1 < items.length;

          final Widget tile;
          if (paired) {
            tile = Row(
              spacing: AppSpace.groupGap,
              children: [
                Expanded(
                  child: buildTile(
                    items[start],
                    isFirst: isFirst,
                    isLast: isLast,
                    paired: true,
                    col: 0,
                  ),
                ),
                Expanded(
                  child: buildTile(
                    items[start + 1],
                    isFirst: isFirst,
                    isLast: isLast,
                    paired: true,
                    col: 1,
                  ),
                ),
              ],
            );
          } else {
            tile = buildTile(items[start], isFirst: isFirst, isLast: isLast, paired: false, col: 0);
          }

          return Padding(
            padding: EdgeInsets.only(bottom: bottomGap),
            child: tile,
          );
        },
      ),
    );
  }
}

/// Section heading box wrapped in [EdgeTuck] for smooth header fade.
class FeedHeadingBox extends StatelessWidget {
  const FeedHeadingBox({super.key, required this.title, this.header, this.maxLines});

  final String title;
  final double? header;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    return EdgeTuck(
      header: effectiveHeader,
      kind: EdgeKind.label,
      child: Text(
        title,
        style: text.headlineSmall,
        maxLines: maxLines,
        overflow: maxLines == null ? null : TextOverflow.ellipsis,
      ),
    );
  }
}

/// Sliver wrapper around [FeedHeadingBox] with consistent feed horizontal inset
/// (`AppSpace.sectionGap` default top, `AppSpace.headingBottom` bottom) and a
/// quiet trailing `→` [ExpressiveIconButton] when [onAction] is provided.
class SliverFeedHeading extends StatelessWidget {
  const SliverFeedHeading({
    super.key,
    required this.title,
    this.header,
    this.gutter,
    this.top = AppSpace.sectionGap,
    this.bottom = AppSpace.headingBottom,
    this.actionLabel,
    this.onAction,
    this.actionKey,
    this.trailing,
  });

  final String title;
  final double? header, gutter;
  final double top, bottom;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Key? actionKey;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? AppSpace.gutterMax;
    final EdgeInsets padding;
    final Widget child;
    if (trailing != null) {
      final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
      padding = EdgeInsets.fromLTRB(
        effectiveGutter + 6,
        math.max(0.0, top - 8),
        effectiveGutter,
        math.max(0.0, bottom - 4),
      );
      child = LayoutBuilder(
        builder: (context, bounds) {
          final stackTrailing = scale > 1.3 || bounds.maxWidth < 320;
          final heading = FeedHeadingBox(title: title, header: effectiveHeader, maxLines: 2);
          if (stackTrailing) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [heading, const SizedBox(height: 10), trailing!],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: heading),
              const SizedBox(width: 12),
              trailing!,
            ],
          );
        },
      );
    } else if (onAction == null) {
      padding = EdgeInsets.fromLTRB(effectiveGutter + 6, top, effectiveGutter + 6, bottom);
      child = FeedHeadingBox(title: title, header: effectiveHeader);
    } else {
      final s = Strings.of(context);
      final colors = Theme.of(context).colorScheme;
      final tooltip = (actionLabel != null && actionLabel!.isNotEmpty) ? actionLabel! : s.seeAll;
      padding = EdgeInsets.fromLTRB(
        effectiveGutter + 6,
        math.max(0.0, top - 10),
        math.max(0.0, effectiveGutter - 6),
        math.max(0.0, bottom - 10),
      );
      child = Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: FeedHeadingBox(title: title, header: effectiveHeader, maxLines: 2),
          ),
          const SizedBox(width: 4),
          EdgeActions(
            header: effectiveHeader,
            kind: EdgeKind.label,
            child: ExpressiveIconButton(
              key: actionKey,
              tooltip: tooltip,
              icon: const Icon(Icons.arrow_forward_rounded),
              iconSize: 22,
              size: const Size.square(48),
              background: Colors.transparent,
              foreground: colors.onSurfaceVariant,
              onPressed: onAction,
            ),
          ),
        ],
      );
    }
    return SliverPadding(
      padding: padding,
      sliver: SliverToBoxAdapter(child: child),
    );
  }
}

/// Calm centered empty-state sliver wrapped in [EdgeTuck].
class SliverEmptyState extends StatelessWidget {
  const SliverEmptyState({super.key, required this.message, this.header, this.gutter});

  final String message;
  final double? header, gutter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? AppSpace.gutterMax;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(effectiveGutter + 6, 24, effectiveGutter + 6, 24),
      sliver: SliverToBoxAdapter(
        child: EdgeTuck(
          header: effectiveHeader,
          kind: EdgeKind.label,
          child: Center(
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Calm-canvas scrolling heading and optional trailing control for Explore sub-pages.
class SubpageHeaderBar extends StatelessWidget {
  const SubpageHeaderBar({
    super.key,
    required this.title,
    required this.header,
    required this.gutter,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final double header, gutter;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final hasSubtitle = subtitle != null && subtitle!.isNotEmpty;

    return LayoutBuilder(
      builder: (context, bounds) {
        final stackTrailing = scale > 1.3 || bounds.maxWidth < 340;
        final heading = EdgeTuck(
          header: header,
          kind: EdgeKind.label,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: text.headlineLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (hasSubtitle) ...[
                const SizedBox(height: 4),
                ellipsizedText(subtitle!, text.bodyMedium),
              ],
            ],
          ),
        );

        return Padding(
          padding: EdgeInsets.fromLTRB(gutter + 6, 4, gutter + 6, 16),
          child: trailing == null
              ? heading
              : stackTrailing
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [heading, const SizedBox(height: 12), trailing!],
                )
              : Row(
                  crossAxisAlignment: hasSubtitle
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.center,
                  children: [
                    Expanded(child: heading),
                    const SizedBox(width: 12),
                    trailing!,
                  ],
                ),
        );
      },
    );
  }
}
