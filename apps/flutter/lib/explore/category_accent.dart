import 'package:material_ui/material_ui.dart';

import '../music/media_card.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'explore_model.dart';
import 'mood_icons.dart';

/// Converts a wire-1.2 ARGB int (from YTM `solid.leftStripeColor`) to a
/// [Color], or `null` when the provider supplied no accent color.
Color? exploreAccentColor(int? colorArgb) =>
    colorArgb == null ? null : Color(colorArgb);

/// Whether any category in [categories] carries a real YTM `colorArgb`
/// accent. When `false`, callers should use the existing theme-palette
/// [MediaCollection] rendering path so shared widget types are preserved.
bool exploreHasAnyAccent(Iterable<ExploreCategory> categories) =>
    categories.any((c) => c.colorArgb != null);

/// Picks a readable foreground (near-black or white) for an accent background
/// using WCAG relative luminance, so label text stays legible on any YTM
/// stripe color.
Color exploreAccentForeground(Color background) =>
    background.computeLuminance() > 0.4
        ? const Color(0xFF1A1A1A)
        : const Color(0xFFFFFFFF);

/// Vertical layout variant for [ExploreAccentCategoryTile].
enum ExploreAccentTileVariant {
  /// Horizontal pill chip (Explore hub mood rail).
  chip,

  /// Leading-thumbnail list tile (genre grids, related categories).
  tile,

  /// Icon badge + label tile (Moods & Genres mood grid).
  icon,
}

/// A single mood/genre category tile rendered with the real YTM `colorArgb`
/// accent color when present, falling back to the existing theme palette
/// when `colorArgb == null`.
///
/// Unlike [MediaCardItem] (which carries no color field and is rendered by
/// shared [MediaCollection] widgets outside `lib/explore/`), this widget is
/// self-contained so the accent color can be applied without touching
/// shared music UI components.
class ExploreAccentCategoryTile extends StatelessWidget {
  const ExploreAccentCategoryTile({
    super.key,
    required this.category,
    required this.title,
    required this.onTap,
    required this.pressIdentity,
    this.variant = ExploreAccentTileVariant.tile,
    this.semanticLabel,
  });

  final ExploreCategory category;
  final String title;
  final VoidCallback onTap;
  final Object pressIdentity;
  final ExploreAccentTileVariant variant;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final accent = exploreAccentColor(category.colorArgb);
    final background = accent ?? colors.surfaceContainerHigh;
    final foreground = accent != null
        ? exploreAccentForeground(accent)
        : colors.onSurface;
    final iconForeground = accent != null
        ? foreground
        : colors.onSurfaceVariant;

    final shape = g2Border(
      BorderRadius.circular(
        variant == ExploreAccentTileVariant.chip ? AppRadius.chip : AppRadius.card,
      ),
    );

    final Widget content = switch (variant) {
      ExploreAccentTileVariant.chip => _buildChip(context, text, foreground, iconForeground),
      ExploreAccentTileVariant.tile => _buildTile(context, text, foreground, iconForeground),
      ExploreAccentTileVariant.icon => _buildIcon(context, text, foreground, iconForeground),
    };

    return Semantics(
      button: true,
      enabled: true,
      label: semanticLabel ?? title,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: background,
        shape: shape,
        child: PressGuard(
          identity: pressIdentity,
          child: InkWell(
            customBorder: shape,
            onTap: onTap,
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _buildChip(
    BuildContext context,
    TextTheme text,
    Color foreground,
    Color iconForeground,
  ) {
    final icon = category.moodIcon != null ? moodIconData(category.moodIcon!) : null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: iconForeground),
            const SizedBox(width: 8),
          ],
          Text(
            title,
            style: text.labelLarge?.copyWith(color: foreground),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildTile(
    BuildContext context,
    TextTheme text,
    Color foreground,
    Color iconForeground,
  ) {
    final artworkAsset = category.artworkAsset;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 62),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 46,
              child: ClipRSuperellipse(
                borderRadius: BorderRadius.circular(AppRadius.thumbInner),
                child: artworkAsset != null
                    ? artworkThumbnail(
                        context,
                        artworkAsset: artworkAsset,
                        size: 46,
                        fallbackIcon: Icons.music_note_rounded,
                        fallbackIconSize: 20,
                      )
                    : DecoratedBox(
                        decoration: BoxDecoration(
                          color: iconForeground.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(AppRadius.thumbInner),
                        ),
                        child: Icon(
                          Icons.music_note_rounded,
                          size: 20,
                          color: iconForeground,
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: text.titleSmall?.copyWith(color: foreground),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIcon(
    BuildContext context,
    TextTheme text,
    Color foreground,
    Color iconForeground,
  ) {
    final icon = category.moodIcon != null
        ? moodIconData(category.moodIcon!)
        : Icons.mood_rounded;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        children: [
          SizedBox.square(
            dimension: 40,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: iconForeground.withValues(alpha: 0.12),
                shape: g2Border(BorderRadius.circular(10)),
              ),
              child: Icon(icon, size: 20, color: iconForeground),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              style: text.titleSmall?.copyWith(color: foreground),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Builds a horizontal rail of accent-aware category chips (Explore hub
/// mood rail). Categories without `colorArgb` fall back to the theme
/// surface palette automatically inside [ExploreAccentCategoryTile].
Widget exploreAccentChipRail({
  required List<ExploreCategory> categories,
  required Strings s,
  required String prefix,
  required ValueChanged<String> onOpenCategory,
  Key? listKey,
}) {
  return Builder(
    builder: (context) {
      final gutter = FeedScope.of(context).gutter;
      return SizedBox(
        height: 48,
        child: ListView.builder(
          key: listKey,
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: gutter),
          itemCount: categories.length,
          itemBuilder: (context, index) {
            final category = categories[index];
            return Padding(
              padding: EdgeInsetsDirectional.only(
                end: index + 1 == categories.length ? 0 : AppSpace.chipGap,
              ),
              child: Center(
                child: ExploreAccentCategoryTile(
                  key: ValueKey('$prefix-${category.id}'),
                  category: category,
                  title: category.displayTitle(s.categoryLabel),
                  onTap: () => onOpenCategory(category.id),
                  pressIdentity: (prefix, category.id),
                  variant: ExploreAccentTileVariant.chip,
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

/// Builds a 2-column grid of accent-aware category tiles (genre grids,
/// related categories). Collapses to 1 column on narrow widths or large
/// text scales, matching [MediaTiles] behavior.
Widget exploreAccentTileGrid({
  required List<ExploreCategory> categories,
  required Strings s,
  required String prefix,
  required ValueChanged<String> onOpenCategory,
  String? parentId,
  ExploreRegion? region,
}) {
  return LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
      final columns = (constraints.maxWidth < 320 || scale > 1.6) ? 1 : 2;
      final rows = <Widget>[];
      for (var i = 0; i < categories.length; i += columns) {
        final end = (i + columns).clamp(0, categories.length);
        final rowCategories = categories.sublist(i, end);
        rows.add(
          Padding(
            padding: EdgeInsets.only(
              bottom: end < categories.length ? AppSpace.groupGap : 0,
            ),
            child: Row(
              spacing: AppSpace.groupGap,
              children: [
                for (final category in rowCategories)
                  Expanded(
                    child: ExploreAccentCategoryTile(
                      key: ValueKey('$prefix-${category.id}'),
                      category: category,
                      title: category.displayTitle(s.categoryLabel),
                      onTap: () => onOpenCategory(category.id),
                      pressIdentity: parentId == null
                          ? (prefix, region, category.id)
                          : (prefix, parentId, region, category.id),
                      variant: ExploreAccentTileVariant.tile,
                    ),
                  ),
              ],
            ),
          ),
        );
      }
      return Column(mainAxisSize: MainAxisSize.min, children: rows);
    },
  );
}

/// Builds a 2-column grid of accent-aware icon tiles (Moods & Genres mood
/// grid). Collapses to 1 column on narrow widths or large text scales,
/// matching [MediaIconGrid] behavior.
Widget exploreAccentIconGrid({
  required List<ExploreCategory> categories,
  required Strings s,
  required String prefix,
  required ValueChanged<String> onOpenCategory,
  ExploreRegion? region,
}) {
  return LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
      final columns = (constraints.maxWidth < 320 || scale > 1.5) ? 1 : 2;
      final rows = <Widget>[];
      for (var i = 0; i < categories.length; i += columns) {
        final end = (i + columns).clamp(0, categories.length);
        final rowCategories = categories.sublist(i, end);
        rows.add(
          Padding(
            padding: EdgeInsets.only(
              bottom: end < categories.length ? AppSpace.chipGap : 0,
            ),
            child: Row(
              spacing: AppSpace.chipGap,
              children: [
                for (final category in rowCategories)
                  Expanded(
                    child: ExploreAccentCategoryTile(
                      key: ValueKey('$prefix-${category.id}'),
                      category: category,
                      title: category.displayTitle(s.categoryLabel),
                      onTap: () => onOpenCategory(category.id),
                      pressIdentity: (prefix, region, category.id),
                      variant: ExploreAccentTileVariant.icon,
                    ),
                  ),
              ],
            ),
          ),
        );
      }
      return Column(mainAxisSize: MainAxisSize.min, children: rows);
    },
  );
}

/// Sliver wrapper for [exploreAccentChipRail] reading [FeedScope] internally,
/// matching the sliver structure of `MediaCollection.chips` wrapped in
/// `SliverToBoxAdapter`.
Widget exploreAccentChipRailSliver({
  required List<ExploreCategory> categories,
  required Strings s,
  required String prefix,
  required ValueChanged<String> onOpenCategory,
  Key? listKey,
}) {
  return SliverToBoxAdapter(
    child: Builder(
      builder: (context) => exploreAccentChipRail(
        categories: categories,
        s: s,
        prefix: prefix,
        onOpenCategory: onOpenCategory,
        listKey: listKey,
      ),
    ),
  );
}

/// Sliver wrapper for [exploreAccentTileGrid] reading [FeedScope] internally,
/// matching the sliver structure of `MediaCollection.tiles`.
Widget exploreAccentTileGridSliver({
  required List<ExploreCategory> categories,
  required Strings s,
  required String prefix,
  required ValueChanged<String> onOpenCategory,
  String? parentId,
  ExploreRegion? region,
  double top = 0,
}) {
  return Builder(
    builder: (context) {
      final gutter = FeedScope.of(context).gutter;
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(gutter, top, gutter, 0),
        sliver: SliverToBoxAdapter(
          child: exploreAccentTileGrid(
            categories: categories,
            s: s,
            prefix: prefix,
            onOpenCategory: onOpenCategory,
            parentId: parentId,
            region: region,
          ),
        ),
      );
    },
  );
}

/// Sliver wrapper for [exploreAccentIconGrid] reading [FeedScope] internally,
/// matching the sliver structure of `MediaCollection.icons`.
Widget exploreAccentIconGridSliver({
  required List<ExploreCategory> categories,
  required Strings s,
  required String prefix,
  required ValueChanged<String> onOpenCategory,
  ExploreRegion? region,
  double top = 0,
}) {
  return Builder(
    builder: (context) {
      final gutter = FeedScope.of(context).gutter;
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(gutter, top, gutter, 0),
        sliver: SliverToBoxAdapter(
          child: exploreAccentIconGrid(
            categories: categories,
            s: s,
            prefix: prefix,
            onOpenCategory: onOpenCategory,
            region: region,
          ),
        ),
      );
    },
  );
}
