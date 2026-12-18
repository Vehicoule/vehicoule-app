import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../home/edge_fade.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'media_card.dart';
import 'track_actions.dart';

/// Shared unframed square G2 artwork card used by [ArtworkShelf] and [SliverCoverGrid].
///
/// Tucks the square artwork with [EdgeKind.card] (`radius: AppRadius.cover`) and
/// the caption block separately with [EdgeKind.label] (fade only) so captions are
/// never corner-clipped when scrolling past viewport boundaries.
class ArtworkCard extends StatelessWidget {
  const ArtworkCard({
    super.key,
    required this.item,
    required this.size,
    this.header,
    this.hasSubtitle = false,
    this.fallbackIcon = Icons.album_rounded,
    this.showBadge = false,
  });

  final MediaCardItem item;
  final double size;
  final double? header;
  final bool hasSubtitle;
  final IconData fallbackIcon;
  final bool showBadge;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final badge = showBadge ? item.badge : null;
    final subtitle = item.subtitle;
    final hasSub = hasSubtitle && subtitle != null && subtitle.isNotEmpty;

    final cover = SizedBox.square(
      dimension: size,
      child: EdgeTuck(
        header: effectiveHeader,
        kind: EdgeKind.card,
        radius: AppRadius.cover,
        child: clipArtwork(
          size: size,
          radius: AppRadius.cover,
          child: Stack(
            fit: StackFit.expand,
            children: [
              artworkThumbnail(
                context,
                artworkAsset: item.artworkAsset,
                size: size,
                fallbackIcon: fallbackIcon,
              ),
              if (item.active) ActiveEqualizer(card: true, centered: true, header: effectiveHeader),
              if (badge != null && badge.isNotEmpty)
                PositionedDirectional(
                  top: 10,
                  start: 10,
                  end: 10,
                  child: Align(
                    alignment: AlignmentDirectional.topStart,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: Colors.black.withValues(alpha: 0.56),
                        shape: g2Border(BorderRadius.circular(10)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        child: ellipsizedText(
                          badge,
                          text.labelSmall?.copyWith(
                            color: Colors.white,
                            letterSpacing: 0.4,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (item.onTap == null) const ColoredBox(color: Colors.black38),
            ],
          ),
        ),
      ),
    );

    final caption = EdgeTuck(
      header: effectiveHeader,
      kind: EdgeKind.label,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ellipsizedText(item.title, text.titleSmall),
          if (hasSub) ...[const SizedBox(height: 2), ellipsizedText(subtitle, text.bodyMedium)],
        ],
      ),
    );

    return EdgeActions(
      header: effectiveHeader,
      kind: EdgeKind.card,
      paintEffects: false,
      child: MediaCardSemantics(
        item: item,
        child: SizedBox(
          width: size,
          child: Material(
            type: MaterialType.transparency,
            child: PressGuard(
              identity: item.pressIdentity,
              child: InkWell(
                customBorder: g2Border(BorderRadius.circular(AppRadius.cover)),
                onTap: item.onTap,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [cover, const SizedBox(height: 8), caption],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tonal G2 portrait card for artists with concentric circular artwork, subtle
/// inner hairline, and centered label inside a borderless surface container.
class ArtistCard extends StatelessWidget {
  const ArtistCard({
    super.key,
    required this.item,
    required this.width,
    this.header,
    this.hasSubtitle = false,
  });

  final MediaCardItem item;
  final double width;
  final double? header;
  final bool hasSubtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final diameter = math.max(32.0, width - 20.0);
    final subtitle = item.subtitle;
    final hasSub = hasSubtitle && subtitle != null && subtitle.isNotEmpty;

    final portrait = SizedBox.square(
      dimension: diameter,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(diameter / 2),
            child: Stack(
              fit: StackFit.expand,
              children: [
                artworkThumbnail(
                  context,
                  artworkAsset: item.artworkAsset,
                  size: diameter,
                  fallbackIcon: Icons.person_rounded,
                  fallbackIconSize: 32,
                ),
                if (item.active)
                  ActiveEqualizer(card: true, centered: true, header: effectiveHeader),
                if (item.onTap == null) const ColoredBox(color: Colors.black38),
              ],
            ),
          ),
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: colors.onSurface.withValues(alpha: dark ? 0.10 : 0.07),
                  width: 0.75,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    final cardShape = g2Border(BorderRadius.circular(AppRadius.card));

    return EdgeActions(
      header: effectiveHeader,
      kind: EdgeKind.card,
      radius: AppRadius.card,
      child: MediaCardSemantics(
        item: item,
        child: SizedBox(
          width: width,
          child: DecoratedBox(
            decoration: ShapeDecoration(color: colors.surface, shape: cardShape),
            child: Material(
              type: MaterialType.transparency,
              shape: cardShape,
              child: PressGuard(
                identity: item.pressIdentity,
                child: InkWell(
                  customBorder: cardShape,
                  onTap: item.onTap,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        portrait,
                        const SizedBox(height: 10),
                        ellipsizedText(item.title, text.titleSmall, textAlign: TextAlign.center),
                        if (hasSub) ...[
                          const SizedBox(height: 2),
                          ellipsizedText(subtitle, text.bodyMedium, textAlign: TextAlign.center),
                        ],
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
}

/// Horizontal scrolling artwork shelf supporting unframed square G2 [ArtworkCard]s
/// (`artistCards: false`) and tonal G2 [ArtistCard]s (`artistCards: true`).
class ArtworkShelf extends StatelessWidget {
  const ArtworkShelf({
    super.key,
    required this.items,
    this.header,
    this.gutter,
    required this.maxWidth,
    this.artistCards = false,
    this.listKey,
  });

  final List<MediaCardItem> items;
  final double? header, gutter;
  final double maxWidth;
  final bool artistCards;
  final Key? listKey;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? compactGutter(maxWidth);
    final hasSubtitle = items.any((item) => item.subtitle != null && item.subtitle!.isNotEmpty);
    final titleH = measureText(context, 'Ag', text.titleSmall!, maxLines: 1).height;
    final subtitleH = hasSubtitle
        ? 2.0 + measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height
        : 0.0;

    final double itemSize;
    final double shelfHeight;
    final double gap;
    if (artistCards) {
      itemSize = maxWidth < 340 ? 108.0 : 120.0;
      final diameter = itemSize - 20.0;
      shelfHeight = (10.0 + diameter + 10.0 + titleH + subtitleH + 12.0).ceilToDouble();
      gap = AppSpace.shelfArtistGap;
    } else {
      itemSize = maxWidth < 340 ? 116.0 : 132.0;
      shelfHeight = (itemSize + 8.0 + titleH + subtitleH).ceilToDouble();
      gap = AppSpace.shelfCoverGap;
    }

    return SizedBox(
      height: shelfHeight,
      child: ListView.separated(
        key: listKey,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: effectiveGutter),
        itemCount: items.length,
        separatorBuilder: (_, _) => SizedBox(width: gap),
        itemBuilder: (_, i) => artistCards
            ? ArtistCard(
                item: items[i],
                width: itemSize,
                header: effectiveHeader,
                hasSubtitle: hasSubtitle,
              )
            : ArtworkCard(
                item: items[i],
                size: itemSize,
                header: effectiveHeader,
                hasSubtitle: hasSubtitle,
              ),
      ),
    );
  }
}

/// Responsive 2-column 1:1 G2 artwork grid sliver backed by [ArtworkCard]
/// (collapses to 1 column when `maxWidth < 320 || scale > 1.6`).
class SliverCoverGrid extends StatelessWidget {
  const SliverCoverGrid({
    super.key,
    required this.items,
    this.header,
    this.gutter,
    required this.maxWidth,
    this.top = 0,
  });

  final List<MediaCardItem> items;
  final double? header, gutter;
  final double maxWidth, top;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final text = Theme.of(context).textTheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? compactGutter(maxWidth);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final columns = (maxWidth < 320 || scale > 1.6) ? 1 : 2;
    const gap = AppSpace.shelfCoverGap;
    final tileWidth = math.max(
      48.0,
      (maxWidth - 2 * effectiveGutter - (columns - 1) * gap) / columns,
    );
    final hasSubtitle = items.any((i) => i.subtitle != null && i.subtitle!.isNotEmpty);
    final titleH = measureText(context, 'Ag', text.titleSmall!, maxLines: 1).height;
    final subtitleH = hasSubtitle
        ? 2.0 + measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height
        : 0.0;
    final mainAxisExtent = (tileWidth + 8.0 + titleH + subtitleH).ceilToDouble();

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(effectiveGutter, top, effectiveGutter, 0),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 16,
          crossAxisSpacing: gap,
          mainAxisExtent: mainAxisExtent,
        ),
        itemCount: items.length,
        itemBuilder: (_, index) => ArtworkCard(
          item: items[index],
          size: tileWidth,
          header: effectiveHeader,
          hasSubtitle: hasSubtitle,
          showBadge: true,
        ),
      ),
    );
  }
}

/// Charts bento podium (`#1` hero over `#2 | #3` side-by-side) with graceful
/// 0–3 item support and stacked fallback for narrow widths or large text scales.
class BentoPodium extends StatelessWidget {
  const BentoPodium({
    super.key,
    required this.items,
    this.header,
    this.gutter,
    required this.maxWidth,
  });

  final List<MediaCardItem> items;
  final double? header, gutter;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final visible = items.length > 3 ? items.sublist(0, 3) : items;
    final text = Theme.of(context).textTheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? compactGutter(maxWidth);
    final width = math.max(48.0, maxWidth - 2 * effectiveGutter);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final stacked = maxWidth < 340 || scale > 1.35;

    final heroBadgeStyle = text.labelLarge!.copyWith(
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final pairBadgeStyle = text.labelSmall!.copyWith(
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final heroTitleStyle = text.titleLarge!.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w600,
    );
    final pairTitleStyle = text.titleMedium!.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w600,
    );
    final subStyle = text.bodyMedium!.copyWith(color: Colors.white);

    double textBlockHeight({
      required String badge,
      required TextStyle badgeStyle,
      required TextStyle titleStyle,
      required double top,
      required double badgeGap,
      required double bottom,
    }) =>
        (top +
                measureText(context, badge, badgeStyle, maxLines: 1).height +
                badgeGap +
                measureText(context, 'Ag', titleStyle, maxLines: 1).height +
                measureText(context, 'Ag', subStyle, maxLines: 1).height +
                bottom)
            .ceilToDouble();

    final heroTextMinH = textBlockHeight(
      badge: '#1',
      badgeStyle: heroBadgeStyle,
      titleStyle: heroTitleStyle,
      top: 12.0,
      badgeGap: 20.0,
      bottom: 16.0,
    );
    final pairTextMinH = textBlockHeight(
      badge: '#2',
      badgeStyle: pairBadgeStyle,
      titleStyle: pairTitleStyle,
      top: 10.0,
      badgeGap: 18.0,
      bottom: 14.0,
    );

    final heroHeight = math.max((width * 0.48).clamp(176.0, 210.0), heroTextMinH);
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.badge);

    Widget card(
      MediaCardItem item, {
      required bool isHero,
      required double decodeWidth,
      required BorderRadius radius,
    }) => _BentoCard(
      item: item,
      isHero: isHero,
      header: effectiveHeader,
      decodeWidth: decodeWidth,
      radius: radius,
    );

    final single = visible.length == 1;
    final heroCard = SizedBox(
      height: heroHeight,
      child: card(
        visible.first,
        isHero: true,
        decodeWidth: width,
        radius: single
            ? BorderRadius.circular(AppRadius.card)
            : const BorderRadius.vertical(top: outer, bottom: inner),
      ),
    );

    final Widget body;
    if (single) {
      body = heroCard;
    } else {
      final secondary = <Widget>[];
      if (stacked) {
        final secondaryHeight = math.max(156.0, pairTextMinH);
        for (var i = 1; i < visible.length; i++) {
          secondary.add(
            SizedBox(
              height: secondaryHeight,
              child: card(
                visible[i],
                isHero: false,
                decodeWidth: width,
                radius: i == visible.length - 1
                    ? const BorderRadius.vertical(top: inner, bottom: outer)
                    : const BorderRadius.all(inner),
              ),
            ),
          );
        }
      } else {
        final pairWidth = math.max(48.0, (width - AppSpace.bentoGap) / 2);
        final pairHeight = math.max((pairWidth * 0.94).clamp(156.0, 196.0), pairTextMinH);
        secondary.add(
          SizedBox(
            height: pairHeight,
            child: visible.length == 2
                ? card(
                    visible[1],
                    isHero: false,
                    decodeWidth: width,
                    radius: const BorderRadius.vertical(top: inner, bottom: outer),
                  )
                : Row(
                    spacing: AppSpace.bentoGap,
                    children: [
                      Expanded(
                        child: card(
                          visible[1],
                          isHero: false,
                          decodeWidth: pairWidth,
                          radius: const BorderRadius.only(
                            topLeft: inner,
                            topRight: inner,
                            bottomLeft: outer,
                            bottomRight: inner,
                          ),
                        ),
                      ),
                      Expanded(
                        child: card(
                          visible[2],
                          isHero: false,
                          decodeWidth: pairWidth,
                          radius: const BorderRadius.only(
                            topLeft: inner,
                            topRight: inner,
                            bottomLeft: inner,
                            bottomRight: outer,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        );
      }
      body = Column(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpace.bentoGap,
        children: [heroCard, ...secondary],
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: effectiveGutter),
      child: body,
    );
  }
}

class _BentoCard extends StatelessWidget {
  const _BentoCard({
    required this.item,
    required this.isHero,
    required this.header,
    required this.decodeWidth,
    required this.radius,
  });

  final MediaCardItem item;
  final bool isHero;
  final double header;
  final double decodeWidth;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final badge = item.badge;
    final subtitle = item.subtitle;
    final hasSub = subtitle != null && subtitle.isNotEmpty;

    final badgeInset = isHero ? 12.0 : 10.0;
    final badgeRadius = AppRadius.concentric(isHero ? AppRadius.card : AppRadius.badge, badgeInset);
    final badgeBg = isHero ? colors.primary : Colors.black.withValues(alpha: 0.56);
    final badgeFg = isHero ? colors.onPrimary : Colors.white;
    final badgeStyle = (isHero ? text.labelLarge : text.labelSmall)?.copyWith(
      color: badgeFg,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final titleStyle = (isHero ? text.titleLarge! : text.titleMedium!).copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w600,
    );
    final subStyle = text.bodyMedium!.copyWith(color: Colors.white);

    return EdgeActions(
      header: header,
      kind: EdgeKind.card,
      borderRadius: radius,
      child: MediaCardSemantics(
        item: item,
        child: ClipRSuperellipse(
          borderRadius: radius,
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: CoverBackdrop(artworkAsset: item.artworkAsset, decodeWidth: decodeWidth),
              ),
              if (item.active) ActiveEqualizer(card: true, header: header),
              if (badge != null && badge.isNotEmpty)
                PositionedDirectional(
                  top: badgeInset,
                  start: badgeInset,
                  end: badgeInset,
                  child: Align(
                    alignment: AlignmentDirectional.topStart,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: badgeBg,
                        shape: g2Border(BorderRadius.circular(badgeRadius)),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: isHero ? 10 : 8,
                          vertical: isHero ? 4 : 3,
                        ),
                        child: ellipsizedText(badge, badgeStyle),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: EdgeInsets.all(isHero ? 16 : 12),
                child: Align(
                  alignment: AlignmentDirectional.bottomStart,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ellipsizedText(item.title, titleStyle),
                      if (hasSub) ellipsizedText(subtitle, subStyle),
                    ],
                  ),
                ),
              ),
              if (item.onTap == null) const ColoredBox(color: Colors.black38),
              Material(
                type: MaterialType.transparency,
                child: PressGuard(
                  identity: item.pressIdentity,
                  child: InkWell(onTap: item.onTap),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
