import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'home_models.dart';
import 'home_strings.dart';

/// One remote catalog shelf on Home, attributed to its provider
/// (PLAN.md §2: "Catalog shelves keep their provider attribution").
///
/// Cards are a horizontal lazy [ListView.builder] with G2 continuous corners,
/// opaque [Cover] artwork (never raw URLs) and ≥ 48 dp tap targets. The section
/// is a plain box widget: wrap it in a [SliverToBoxAdapter] inside a feed.
/// Safe at 2.0× text scale: captions reserve measured lines and ellipsize.
class AttributedShelfSection extends StatelessWidget {
  const AttributedShelfSection({
    super.key,
    required this.shelf,
    this.onItemTap,
    this.onManageSources,
  });

  final AttributedHomeShelf shelf;
  final ValueChanged<HomeShelfItem>? onItemTap;
  final VoidCallback? onManageSources;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final feed = FeedScope.maybeOf(context);
    final width = feed?.width ?? MediaQuery.sizeOf(context).width;
    final gutter = feed?.gutter ?? compactGutter(width);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final stackBadge = scale > 1.3 || width < 320;
    final items = shelf.items;
    final subtitle = shelf.subtitle;
    final itemSize = width < 340 ? 116.0 : 132.0;
    final listHeight = (itemSize + 8 + _captionHeight(context, items)).ceilToDouble();

    final titleWidget = Semantics(
      header: true,
      child: ellipsizedText(shelf.title, text.headlineSmall, maxLines: 2),
    );
    final badgeWidget = ProviderBadge(provider: shelf.providerName);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter + 6, 0, gutter, 0),
          child: stackBadge
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [titleWidget, const SizedBox(height: 6), badgeWidget],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: titleWidget),
                    const SizedBox(width: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: math.max(96.0, width * 0.38)),
                      child: badgeWidget,
                    ),
                  ],
                ),
        ),
        if (subtitle != null && subtitle.isNotEmpty) ...[
          const SizedBox(height: 2),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter + 6),
            child: ellipsizedText(subtitle, text.bodyMedium, maxLines: 2),
          ),
        ],
        const SizedBox(height: AppSpace.headingBottom),
        if (items.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: _EmptyShelf(onManageSources: onManageSources),
          )
        else
          SizedBox(
            height: listHeight,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: gutter),
              addAutomaticKeepAlives: false,
              itemCount: items.length,
              itemBuilder: (_, index) => Padding(
                padding: EdgeInsetsDirectional.only(
                  end: index + 1 == items.length ? 0 : AppSpace.shelfCoverGap,
                ),
                child: ShelfCard(
                  key: ValueKey('shelf-card-${shelf.id}-$index'),
                  item: items[index],
                  size: itemSize,
                  onTap: onItemTap == null ? null : () => onItemTap!(items[index]),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Reserves the caption height for [ShelfCard]: two title lines plus one
/// subtitle line when any item carries a subtitle, measured at the active
/// text scale.
double _captionHeight(BuildContext context, List<HomeShelfItem> items) {
  final text = Theme.of(context).textTheme;
  final title = measureText(context, 'Ag', text.titleSmall!, maxLines: 1).height * 2;
  if (!items.any((item) => item.subtitle?.isNotEmpty ?? false)) return title;
  return title + 2 + measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height;
}

/// Horizontal shelf card: G2-clipped [Cover], two-line title, optional
/// subtitle and explicit marker, all inside one ≥ 48 dp tap target.
class ShelfCard extends StatelessWidget {
  const ShelfCard({super.key, required this.item, required this.size, required this.onTap});

  final HomeShelfItem item;
  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final hs = HomeStrings.of(context);
    final subtitle = item.subtitle;
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;
    final shape = g2Border(BorderRadius.circular(AppRadius.cover));
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: hasSubtitle ? '${item.title}, $subtitle' : item.title,
      onTapHint: item.kind == HomeItemKind.track
          ? hs.playTrack(item.title)
          : hs.openShelf(item.title),
      onTap: onTap,
      excludeSemantics: true,
      child: SizedBox(
        width: size,
        child: Material(
          type: MaterialType.transparency,
          shape: shape,
          child: PressGuard(
            identity: (item.pluginId, item.providerId),
            child: InkWell(
              customBorder: shape,
              onTap: onTap,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Cover(asset: item.artworkAsset, size: size, radius: AppRadius.cover),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: ellipsizedText(item.title, text.titleSmall, maxLines: 2)),
                      if (item.explicit) ...[
                        const SizedBox(width: 4),
                        ExplicitBadge(label: hs.explicit),
                      ],
                    ],
                  ),
                  if (hasSubtitle) ...[
                    const SizedBox(height: 2),
                    ellipsizedText(subtitle, text.bodyMedium, maxLines: 1),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Monochrome capsule naming the shelf provider, with a localized
/// accessibility label ("Provided by …" / "Fourni par …").
class ProviderBadge extends StatelessWidget {
  const ProviderBadge({super.key, required this.provider});

  final String provider;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hs = HomeStrings.of(context);
    return Semantics(
      label: hs.providerAttribution(provider),
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.surfaceContainerHigh,
          shape: g2Border(BorderRadius.circular(AppRadius.badge)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          child: ellipsizedText(
            provider,
            theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant),
            maxLines: 1,
          ),
        ),
      ),
    );
  }
}

/// Small monochrome "E" marker for explicit tracks, with a localized
/// accessibility label.
class ExplicitBadge extends StatelessWidget {
  const ExplicitBadge({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.surfaceContainerHigh,
          shape: g2Border(BorderRadius.circular(4)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          child: Text('E', style: theme.textTheme.labelSmall),
        ),
      ),
    );
  }
}

/// Monochrome pill action with a ≥ 48 dp touch target and G2 continuous shape.
class HomeActionPill extends StatelessWidget {
  const HomeActionPill({super.key, required this.label, required this.onTap, this.icon});

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final shape = g2Border(BorderRadius.circular(AppRadius.capsule));
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: enabled ? colors.primary : colors.primary.withValues(alpha: .38),
        shape: shape,
        child: PressGuard(
          identity: label,
          child: InkWell(
            customBorder: shape,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 20, color: colors.onPrimary),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: ellipsizedText(
                        label,
                        theme.textTheme.labelLarge?.copyWith(color: colors.onPrimary),
                        maxLines: 2,
                      ),
                    ),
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

/// Offline-empty state for a remote shelf with no items: hint copy plus the
/// "Manage sources" shortcut when the host provides it.
class _EmptyShelf extends StatelessWidget {
  const _EmptyShelf({required this.onManageSources});

  final VoidCallback? onManageSources;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final hs = HomeStrings.of(context);
    final onManage = onManageSources;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ellipsizedText(hs.offlineEmptyHint, text.bodyMedium, maxLines: 4),
        const SizedBox(height: 4),
        ellipsizedText(hs.pullToRefresh, text.bodyMedium, maxLines: 2),
        if (onManage != null) ...[
          const SizedBox(height: 12),
          HomeActionPill(
            key: const ValueKey('manage-sources'),
            label: hs.manageSources,
            onTap: onManage,
          ),
        ],
      ],
    );
  }
}
