import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'media_card.dart';
import 'media_row.dart';
import 'track_actions.dart';

/// Box collections (shelf, columns, chips, podium) fit a SliverToBoxAdapter.
/// Rows, grids, headings and empty states are slivers themselves.
sealed class MediaCollection extends StatelessWidget {
  const MediaCollection({super.key});
  const factory MediaCollection.rows({
    Key? key,
    required List<Track> tracks,
    required TrackActions actions,
    Object? scope,
    int? startRank,
    List<int>? rankDeltas,
    double top,
    double bottom,
  }) = MediaRows;
  const factory MediaCollection.columns({
    Key? key,
    required List<Track> tracks,
    required TrackActions actions,
    Object? scope,
    int rowsPerColumn,
    Key? listKey,
  }) = MediaColumns;
  const factory MediaCollection.grid({Key? key, required List<MediaCardItem> items, double top}) =
      MediaGrid;
  const factory MediaCollection.shelf({
    Key? key,
    required List<MediaCardItem> items,
    bool artistCards,
    Key? listKey,
  }) = MediaShelf;
  const factory MediaCollection.podium({Key? key, required List<MediaCardItem> items}) =
      MediaPodium;
  const factory MediaCollection.tiles({Key? key, required List<MediaCardItem> items, double top}) =
      MediaTiles;
  const factory MediaCollection.icons({Key? key, required List<MediaCardItem> items, double top}) =
      MediaIconGrid;
  const factory MediaCollection.chips({
    Key? key,
    required List<MediaCardItem> items,
    Key? listKey,
  }) = MediaChipRail;
  const factory MediaCollection.heading({
    Key? key,
    required String title,
    double top,
    double bottom,
    String? actionLabel,
    VoidCallback? onAction,
    Key? actionKey,
    Widget? trailing,
  }) = SliverFeedHeading;
  const factory MediaCollection.empty({Key? key, required String message}) = SliverEmptyState;
}

abstract class _TrackCollection extends MediaCollection {
  const _TrackCollection({super.key, required this.actions, this.scope, required this.tracks});
  final TrackActions actions;
  final Object? scope;
  final List<Track> tracks;
  Widget _row({
    required Track track,
    required int index,
    required int count,
    int? rank,
    int? rankDelta,
  }) => TrackMediaRow(
    track: track,
    first: index == 0,
    last: index == count - 1,
    selected: actions.isSelected(track),
    active: actions.isActive(track),
    playIdentity: actions.playIdentity(track, scope),
    onPlay: actions.play(track),
    onFavorite: actions.favorite(track),
    rank: rank,
    rankDelta: rankDelta,
  );
}

/// Vertical sliver group of [TrackMediaRow] rows separated by [AppSpace.groupGap].
class MediaRows extends _TrackCollection {
  const MediaRows({
    super.key,
    required super.tracks,
    required super.actions,
    super.scope,
    this.startRank,
    this.rankDeltas,
    this.top = 0,
    this.bottom = 0,
  });

  final int? startRank;
  final List<int>? rankDeltas;
  final double top, bottom;

  @override
  Widget build(BuildContext context) {
    final gutter = FeedScope.of(context).gutter;
    final text = Theme.of(context).textTheme;
    final titleHeight = measureText(context, 'Ag', text.titleMedium!, maxLines: 1).height;
    final subtitleHeight = measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height;
    final rowHeight = math.max(68.0, (titleHeight + subtitleHeight + 24.0).ceilToDouble());
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, top, gutter, math.max(0.0, bottom - AppSpace.groupGap)),
      sliver: SliverFixedExtentList.builder(
        itemExtent: rowHeight + AppSpace.groupGap,
        addAutomaticKeepAlives: false,
        itemCount: tracks.length,
        itemBuilder: (_, i) {
          final track = tracks[i];
          return Padding(
            key: ValueKey(track.id),
            padding: const EdgeInsets.only(bottom: AppSpace.groupGap),
            child: _row(
              track: track,
              index: i,
              count: tracks.length,
              rank: startRank != null ? startRank! + i : null,
              rankDelta: rankDeltas != null && i < rankDeltas!.length ? rankDeltas![i] : null,
            ),
          );
        },
      ),
    );
  }
}

/// Horizontal snapping carousel of grouped [TrackMediaRow] columns with per-row
/// [EdgeActions] and zero duplicate repaint boundaries.
class MediaColumns extends _TrackCollection {
  const MediaColumns({
    super.key,
    required super.tracks,
    required super.actions,
    super.scope,
    this.rowsPerColumn = 3,
    this.listKey,
  });

  final int rowsPerColumn;
  final Key? listKey;

  @override
  Widget build(BuildContext context) {
    if (tracks.isEmpty) return const SizedBox.shrink();
    final feed = FeedScope.of(context);
    final gutter = feed.gutter;
    final stepSize = math.max(1, rowsPerColumn);

    final columnCount = (tracks.length + stepSize - 1) ~/ stepSize;
    Widget column(int index) {
      final start = index * stepSize;
      final count = math.min(stepSize, tracks.length - start);
      return Column(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpace.groupGap,
        children: [
          for (var i = 0; i < count; i++)
            RepaintBoundary(
              key: ValueKey(tracks[start + i].id),
              child: _row(track: tracks[start + i], index: i, count: count),
            ),
        ],
      );
    }

    if (columnCount == 1) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: gutter),
        child: column(0),
      );
    }
    final text = Theme.of(context).textTheme;
    final titleHeight = measureText(context, 'Ag', text.titleMedium!, maxLines: 1).height;
    final subtitleHeight = measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height;
    final rowHeight = math.max(68.0, (titleHeight + subtitleHeight + 24.0).ceilToDouble());
    final maxRows = stepSize;
    final carouselHeight = maxRows * rowHeight + (maxRows - 1) * AppSpace.groupGap;

    final available = math.max(0.0, feed.contentWidth);
    final columnWidth = math.min(available, math.max(200.0, available * 0.88));
    const gap = 10.0;

    return SizedBox(
      height: carouselHeight,
      child: ListView.builder(
        key: listKey,
        scrollDirection: Axis.horizontal,
        physics: StepSnapPhysics(step: columnWidth + gap),
        padding: EdgeInsets.symmetric(horizontal: gutter),
        addAutomaticKeepAlives: false,
        addRepaintBoundaries: false,
        itemCount: columnCount,
        itemExtentBuilder: (index, _) {
          if (index >= columnCount) return null;
          return index + 1 == columnCount ? columnWidth : columnWidth + gap;
        },
        itemBuilder: (_, index) => Padding(
          padding: EdgeInsetsDirectional.only(end: index + 1 == columnCount ? 0 : gap),
          child: SizedBox(
            width: columnWidth,
            child: Align(alignment: Alignment.topCenter, child: column(index)),
          ),
        ),
      ),
    );
  }
}

double _captionHeight(BuildContext context, List<MediaCardItem> items, {int titleLines = 1}) {
  final text = Theme.of(context).textTheme;
  final title = measureText(context, 'Ag', text.titleSmall!, maxLines: 1).height * titleLines;
  if (!items.any((item) => item.subtitle?.isNotEmpty ?? false)) return title;
  return title + 2 + measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height;
}

class MediaShelf extends MediaCollection {
  const MediaShelf({super.key, required this.items, this.artistCards = false, this.listKey});

  final List<MediaCardItem> items;
  final bool artistCards;
  final Key? listKey;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();

    final feed = FeedScope.of(context);
    final maxWidth = feed.width;
    final gutter = feed.gutter;
    final captionHeight = _captionHeight(context, items);
    final double itemSize;
    final double shelfHeight;
    final double gap;
    if (artistCards) {
      itemSize = maxWidth < 340 ? 108.0 : 120.0;
      final diameter = itemSize - 20.0;
      shelfHeight = (10.0 + diameter + 10.0 + captionHeight + 12.0).ceilToDouble();
      gap = AppSpace.shelfArtistGap;
    } else {
      itemSize = maxWidth < 340 ? 116.0 : 132.0;
      shelfHeight = (itemSize + 8.0 + captionHeight).ceilToDouble();
      gap = AppSpace.shelfCoverGap;
    }

    return SizedBox(
      height: shelfHeight,
      child: ListView.builder(
        key: listKey,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: gutter),
        addAutomaticKeepAlives: false,
        itemCount: items.length,
        itemExtentBuilder: (index, _) {
          if (index >= items.length) return null;
          return index + 1 == items.length ? itemSize : itemSize + gap;
        },
        itemBuilder: (_, i) => Padding(
          padding: EdgeInsetsDirectional.only(end: i + 1 == items.length ? 0 : gap),
          child: artistCards
              ? MediaCard.artist(item: items[i], size: itemSize)
              : MediaCard.cover(item: items[i], size: itemSize),
        ),
      ),
    );
  }
}

/// Responsive 2-column 1:1 G2 artwork grid sliver backed by [MediaCard.cover]
/// (collapses to 1 column when `maxWidth < 320 || scale > 1.6`).
class MediaGrid extends MediaCollection {
  const MediaGrid({super.key, required this.items, this.top = 0});

  final List<MediaCardItem> items;
  final double top;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());

    final feed = FeedScope.of(context);
    final maxWidth = feed.width;
    final gutter = feed.gutter;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final columns = (maxWidth < 320 || scale > 1.6) ? 1 : 2;
    const gap = AppSpace.shelfCoverGap;
    final tileWidth = math.max(48.0, (feed.contentWidth - (columns - 1) * gap) / columns);
    final captionHeight = _captionHeight(context, items);
    final mainAxisExtent = (tileWidth + 8.0 + captionHeight).ceilToDouble();

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, top, gutter, 0),
      sliver: SliverGrid.builder(
        addAutomaticKeepAlives: false,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 16,
          crossAxisSpacing: gap,
          mainAxisExtent: mainAxisExtent,
        ),
        itemCount: items.length,
        itemBuilder: (_, index) =>
            MediaCard.cover(item: items[index], size: tileWidth, showBadge: true),
      ),
    );
  }
}

/// Charts bento podium (`#1` hero over `#2 | #3` side-by-side) with graceful
/// 0–3 item support and stacked fallback for narrow widths or large text scales.
class MediaPodium extends MediaCollection {
  const MediaPodium({super.key, required this.items});

  final List<MediaCardItem> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final visible = items.length > 3 ? items.sublist(0, 3) : items;
    final text = Theme.of(context).textTheme;
    final feed = FeedScope.of(context);
    final maxWidth = feed.width;
    final gutter = feed.gutter;
    final width = math.max(48.0, feed.contentWidth);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final stacked = maxWidth < 340 || scale > 1.35;

    double textBlockHeight(bool hero) {
      final badge = (hero ? text.labelLarge! : text.labelSmall!).copyWith(
        fontWeight: FontWeight.w700,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      final title = (hero ? text.titleLarge! : text.titleMedium!).copyWith(
        fontWeight: FontWeight.w600,
      );
      // Reserve the badge inset, caption gap and bottom inset.
      final padding = hero ? 12 + 20 + 16 : 10 + 18 + 14;
      return (padding +
              measureText(context, hero ? '#1' : '#2', badge, maxLines: 1).height +
              measureText(context, 'Ag', title, maxLines: 1).height +
              measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height)
          .ceilToDouble();
    }

    final heroHeight = math.max((width * .48).clamp(176.0, 210.0), textBlockHeight(true));
    final paired = !stacked && visible.length == 3;
    final pairWidth = math.max(48.0, (width - AppSpace.bentoGap) / 2);
    final secondaryHeight = math.max(
      stacked ? 156.0 : (pairWidth * .94).clamp(156.0, 196.0),
      textBlockHeight(false),
    );
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.badge);
    Widget card(int i) {
      final hero = i == 0;
      final half = paired && !hero;
      final last = i == visible.length - 1;
      return SizedBox(
        height: hero ? heroHeight : secondaryHeight,
        child: MediaCard.feature(
          item: visible[i],
          isHero: hero,
          decodeWidth: half ? pairWidth : width,
          radius: BorderRadius.only(
            topLeft: hero ? outer : inner,
            topRight: hero ? outer : inner,
            bottomLeft: (half ? i == 1 : last) ? outer : inner,
            bottomRight: last ? outer : inner,
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpace.bentoGap,
        children: [
          RepaintBoundary(child: card(0)),
          if (paired)
            RepaintBoundary(
              child: Row(
                spacing: AppSpace.bentoGap,
                children: [
                  Expanded(child: card(1)),
                  Expanded(child: card(2)),
                ],
              ),
            )
          else
            for (var i = 1; i < visible.length; i++) RepaintBoundary(child: card(i)),
        ],
      ),
    );
  }
}

/// Single-row horizontal rail of borderless G2 squircle chips supporting both
/// action chips (leading icon) and selectable filter chips (`selected: true`).
class MediaChipRail extends MediaCollection {
  const MediaChipRail({super.key, required this.items, this.listKey});

  final List<MediaCardItem> items;
  final Key? listKey;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final gutter = FeedScope.of(context).gutter;
    final labelStyle = text.labelLarge!;
    final labelH = measureText(context, 'Ag', labelStyle, maxLines: 1).height;
    final railHeight = math.max(48.0, (labelH + 24.0).ceilToDouble());

    return SizedBox(
      height: railHeight,
      child: ListView.builder(
        key: listKey,
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: gutter),
        addAutomaticKeepAlives: false,
        itemCount: items.length,
        itemBuilder: (_, index) {
          final item = items[index];
          final fg = item.selected ? colors.onPrimary : colors.onSurface;
          final bg = item.selected ? colors.primary : colors.surface;
          final iconColor = item.selected ? colors.onPrimary : colors.onSurfaceVariant;
          return Padding(
            padding: EdgeInsetsDirectional.only(
              end: index + 1 == items.length ? 0 : AppSpace.chipGap,
            ),
            child: Center(
              child: EdgeActions(
                kind: EdgeKind.card,
                radius: AppRadius.chip,
                child: MergeSemantics(
                  child: Semantics(
                    label: item.semanticLabel,
                    child: ExpressivePillButton(
                      key: item.key,
                      selected: item.selected,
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
                                  ellipsizedText(item.title, null),
                                ],
                              )
                            : ellipsizedText(item.title, null),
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

/// Lazy 2-column sliver grid of borderless tonal mood tiles with concentric
/// 40 × 40 icon badges (collapses to 1 column when `maxWidth < 320 || scale > 1.5`).
class MediaIconGrid extends MediaCollection {
  const MediaIconGrid({super.key, required this.items, this.top = 0});

  final List<MediaCardItem> items;
  final double top;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final feed = FeedScope.of(context);
    final maxWidth = feed.width;
    final gutter = feed.gutter;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final columns = (maxWidth < 320 || scale > 1.5) ? 1 : 2;
    const spacing = AppSpace.chipGap;
    final tileWidth = math.max(48.0, (feed.contentWidth - (columns - 1) * spacing) / columns);
    final textWidth = math.max(24.0, tileWidth - 8.0 - 40.0 - 12.0 - 8.0);
    final titleStyle = text.titleSmall!;
    var maxTextH = measureText(context, 'Ag', titleStyle, maxLines: 1).height;
    for (final item in items) {
      final h = measureText(
        context,
        item.title,
        titleStyle,
        maxWidth: textWidth,
        maxLines: 2,
      ).height;
      if (h > maxTextH) maxTextH = h;
    }
    final mainAxisExtent = math.max(56.0, (maxTextH + 16.0).ceilToDouble());

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, top, gutter, 0),
      sliver: SliverGrid.builder(
        addAutomaticKeepAlives: false,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: spacing,
          crossAxisSpacing: spacing,
          mainAxisExtent: mainAxisExtent,
        ),
        itemCount: items.length,
        itemBuilder: (_, index) => MediaCard.icon(item: items[index]),
      ),
    );
  }
}

/// Lazy 2-column grouped G2 tile grid sliver (`AppRadius.card` outer corners,
/// `AppRadius.groupInner` shared inner corners, `AppSpace.groupGap` gap,
/// concentric 46 × 46 real artwork thumbnails). Collapses to 1 column when
/// `maxWidth < 320 || scale > 1.6`.
class MediaTiles extends MediaCollection {
  const MediaTiles({super.key, required this.items, this.top = 0});

  final List<MediaCardItem> items;
  final double top;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());

    final feed = FeedScope.of(context);
    final maxWidth = feed.width;
    final gutter = feed.gutter;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final columns = (maxWidth < 320 || scale > 1.6) ? 1 : 2;
    final titleMaxLines = scale > 1.35 ? 2 : 1;
    final captionHeight = _captionHeight(context, items, titleLines: titleMaxLines);
    final tileMinHeight = math.max(62.0, (16.0 + captionHeight).ceilToDouble());

    final rowCount = columns == 1 ? items.length : (items.length / 2).ceil();

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, top, gutter, 0),
      sliver: SliverVariedExtentList.builder(
        addAutomaticKeepAlives: false,
        itemCount: rowCount,
        itemExtentBuilder: (index, _) {
          if (index >= rowCount) return null;
          return index == rowCount - 1 ? tileMinHeight : tileMinHeight + AppSpace.groupGap;
        },
        itemBuilder: (_, rowIndex) {
          final start = rowIndex * columns;
          final isFirst = rowIndex == 0;
          final isLast = rowIndex == rowCount - 1;
          final bottomGap = isLast ? 0.0 : AppSpace.groupGap;
          final paired = columns == 2 && start + 1 < items.length;

          Widget tile(int col) => TileMediaRow(
            item: items[start + col],
            first: isFirst,
            last: isLast,
            column: paired ? col : null,
            tileMinHeight: tileMinHeight,
            titleMaxLines: titleMaxLines,
          );
          return Padding(
            padding: EdgeInsets.only(bottom: bottomGap),
            child: paired
                ? Row(
                    spacing: AppSpace.groupGap,
                    children: [
                      Expanded(child: tile(0)),
                      Expanded(child: tile(1)),
                    ],
                  )
                : tile(0),
          );
        },
      ),
    );
  }
}

/// Section heading box wrapped in [EdgeTuck] for smooth header fade.
class FeedHeadingBox extends StatelessWidget {
  const FeedHeadingBox({super.key, required this.title, this.maxLines});

  final String title;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return EdgeTuck(
      kind: EdgeKind.label,
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: text.headlineSmall,
          maxLines: maxLines,
          overflow: maxLines == null ? null : TextOverflow.ellipsis,
        ),
      ),
    );
  }
}

/// Sliver wrapper around [FeedHeadingBox] with consistent feed horizontal inset
/// (`AppSpace.sectionGap` default top, `AppSpace.headingBottom` bottom) and a
/// quiet trailing `→` [ExpressiveIconButton] when [onAction] is provided.
class SliverFeedHeading extends MediaCollection {
  const SliverFeedHeading({
    super.key,
    required this.title,
    this.top = AppSpace.sectionGap,
    this.bottom = AppSpace.headingBottom,
    this.actionLabel,
    this.onAction,
    this.actionKey,
    this.trailing,
  });

  final String title;
  final double top, bottom;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Key? actionKey;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final gutter = FeedScope.of(context).gutter;
    final EdgeInsets padding;
    final Widget child;
    if (trailing != null) {
      final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
      padding = EdgeInsets.fromLTRB(
        gutter + 6,
        math.max(0.0, top - 8),
        gutter,
        math.max(0.0, bottom - 4),
      );
      child = LayoutBuilder(
        builder: (context, bounds) {
          final stackTrailing = scale > 1.3 || bounds.maxWidth < 320;
          final heading = FeedHeadingBox(title: title, maxLines: 2);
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
      padding = EdgeInsets.fromLTRB(gutter + 6, top, gutter + 6, bottom);
      child = FeedHeadingBox(title: title);
    } else {
      final s = Strings.of(context);
      final colors = Theme.of(context).colorScheme;
      final tooltip = (actionLabel != null && actionLabel!.isNotEmpty) ? actionLabel! : s.seeAll;
      padding = EdgeInsets.fromLTRB(
        gutter + 6,
        math.max(0.0, top - 10),
        math.max(0.0, gutter - 6),
        math.max(0.0, bottom - 10),
      );
      child = Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: FeedHeadingBox(title: title, maxLines: 2)),
          const SizedBox(width: 4),
          EdgeActions(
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
class SliverEmptyState extends MediaCollection {
  const SliverEmptyState({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final gutter = FeedScope.of(context).gutter;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter + 6, 24, gutter + 6, 24),
      sliver: SliverToBoxAdapter(
        child: EdgeTuck(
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
  const SubpageHeaderBar({super.key, required this.title, this.subtitle, this.trailing});

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final hasSubtitle = subtitle != null && subtitle!.isNotEmpty;

    return LayoutBuilder(
      builder: (context, bounds) {
        final gutter = FeedScope.of(context).gutter;
        final stackTrailing = scale > 1.3 || bounds.maxWidth < 340;
        final heading = EdgeTuck(
          kind: EdgeKind.label,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: title.contains(RegExp(r'\s'))
                    ? Text(
                        title,
                        style: text.headlineLarge,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      )
                    : FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(title, style: text.headlineLarge, maxLines: 1),
                      ),
              ),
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
