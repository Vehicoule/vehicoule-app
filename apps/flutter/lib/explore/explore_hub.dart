import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../music/artwork_cards.dart';
import '../music/category_blocks.dart';
import '../music/track_actions.dart';
import '../music/track_rows.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/connected_button_group.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'mood_icons.dart';

/// Calm, duplication-free M3E Explore hub pairing connected top shortcuts,
/// hero weighted discover carousel, monochrome moods, square releases,
/// trending tracks, and grouped artwork genre tiles.
class ExploreHub extends StatelessWidget {
  ExploreHub({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.rankedGenres,
    required Track? current,
    Object? playbackIdentity,
    required bool playing,
    required VoidCallback? Function(Track) play,
    required VoidCallback? Function(Track) favorite,
    required this.onOpenCategory,
    required this.onOpenMoodsGenres,
    required this.onOpenReleases,
    required this.onOpenCharts,
    this.region,
    this.onRegionChanged,
  }) : actions = TrackActions(
         current: current,
         playbackIdentity: playbackIdentity,
         playing: playing,
         play: play,
         favorite: favorite,
       );

  const ExploreHub.actions({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.rankedGenres,
    required this.actions,
    required this.onOpenCategory,
    required this.onOpenMoodsGenres,
    required this.onOpenReleases,
    required this.onOpenCharts,
    this.region,
    this.onRegionChanged,
  });

  final ScrollController scroll;
  final double header;
  final ExploreCatalog catalog;
  final List<String> rankedGenres;
  final TrackActions actions;
  final ValueChanged<String> onOpenCategory;
  final VoidCallback onOpenMoodsGenres;
  final VoidCallback onOpenReleases;
  final VoidCallback onOpenCharts;
  final ExploreRegion? region;
  final ValueChanged<ExploreRegion>? onRegionChanged;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final region = catalog.resolveRegion(this.region);

    final seenGenres = <String>{};
    final topGenres = <ExploreCategory>[
      for (final id in rankedGenres)
        if (catalog.categoryFor(id, region: region) case final cat?
            when cat.kind == ExploreCategoryKind.genre && seenGenres.add(cat.id))
          cat,
      for (final cat in catalog.genres)
        if (seenGenres.add(cat.id)) catalog.categoryFor(cat.id, region: region) ?? cat,
    ].take(6).toList(growable: false);

    final discoverItems = catalog.discoverCarouselFor(region);
    final releaseAlbums = catalog.newAlbumsFor(region);
    final trendingTracks = <Track>[
      for (final entry in catalog.topTracksFor(region).take(9)) entry.track,
    ];

    return ExploreFeed(
      scroll: scroll,
      header: header,
      catalog: catalog,
      region: region,
      onRegionChanged: onRegionChanged,
      scope: 'explore',
      slivers: (width, gutter, regionChip) => [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: ConnectedButtonGroup(
              maxWidth: math.max(0.0, width - 2 * gutter),
              segments: [
                ConnectedButtonSegment(
                  key: const ValueKey('explore-open-releases'),
                  label: s.newReleases,
                  icon: Icons.new_releases_rounded,
                  actionIdentity: const ('explore-shortcut', 'releases'),
                  onPressed: onOpenReleases,
                ),
                ConnectedButtonSegment(
                  key: const ValueKey('explore-open-charts'),
                  label: s.charts,
                  icon: Icons.trending_up_rounded,
                  actionIdentity: const ('explore-shortcut', 'charts'),
                  onPressed: onOpenCharts,
                ),
              ],
            ),
          ),
        ),
        if (catalog.tracks.isEmpty)
          SliverEmptyState(message: s.exploreEmpty)
        else ...[
          if (discoverItems.isNotEmpty) ...[
            SliverFeedHeading(title: s.discover, top: 20, trailing: regionChip),
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                carouselKey: const ValueKey('explore-discover-carousel'),
                maxWidth: width,
                items: [
                  for (final item in discoverItems)
                    playableMediaCard(
                      actions,
                      item.leadTrack,
                      scope: ('explore-discover', region, item.id),
                      title: item.title,
                      subtitle: item.subtitle,
                      artworkAsset: item.artworkAsset,
                      badge: s.currentBadgeLabel(item.badge.name),
                      fallbackId: item.categoryId,
                      openCategory: () => onOpenCategory(item.categoryId),
                      onTapHint: s.explore,
                    ),
                ],
              ),
            ),
          ] else if (regionChip != null)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 0),
              sliver: SliverToBoxAdapter(
                child: Align(alignment: AlignmentDirectional.centerStart, child: regionChip),
              ),
            ),
          if (catalog.moods.isNotEmpty) ...[
            SliverFeedHeading(
              title: s.moodsAndMoments,
              actionLabel: s.seeAll,
              onAction: onOpenMoodsGenres,
              actionKey: const ValueKey('explore-open-moods-genres'),
            ),
            SliverToBoxAdapter(
              child: MoodChipRail(
                listKey: const ValueKey('explore-mood-rail'),
                items: [
                  for (final cat in catalog.moodsFor(region))
                    MoodChipItem(
                      key: ValueKey('explore-category-${cat.id}'),
                      label: cat.displayTitle(s.categoryLabel),
                      icon: cat.moodIcon != null ? moodIconData(cat.moodIcon!) : null,
                      pressIdentity: ('explore-category', region, cat.id),
                      onTap: () => onOpenCategory(cat.id),
                    ),
                ],
              ),
            ),
          ],
          if (releaseAlbums.isNotEmpty) ...[
            SliverFeedHeading(
              title: s.newAlbumsAndSingles,
              actionLabel: s.seeAll,
              onAction: onOpenReleases,
              actionKey: const ValueKey('explore-see-all-releases'),
            ),
            SliverToBoxAdapter(
              child: ArtworkShelf(
                listKey: const ValueKey('explore-new-releases-shelf'),
                maxWidth: width,
                items: [
                  for (final album in releaseAlbums)
                    playableMediaCard(
                      actions,
                      album.leadTrack,
                      scope: ('explore-release', region, album.id),
                      title: album.title,
                      subtitle: album.artist,
                      artworkAsset: album.artworkAsset,
                    ),
                ],
              ),
            ),
          ],
          if (trendingTracks.isNotEmpty) ...[
            SliverFeedHeading(
              title: s.trending,
              actionLabel: s.seeAll,
              onAction: onOpenCharts,
              actionKey: const ValueKey('explore-see-all-charts'),
            ),
            if (trendingTracks.length >= 6)
              SliverToBoxAdapter(
                child: TrackColumnsCarousel.actions(
                  listKey: const ValueKey('explore-trending-carousel'),
                  tracks: trendingTracks,
                  actions: actions,
                  scope: ('explore-trending', region),
                  maxWidth: width,
                  rowsPerColumn: 3,
                ),
              )
            else
              SliverTrackRowGroup.actions(
                key: const ValueKey('explore-trending-carousel'),
                tracks: trendingTracks,
                actions: actions,
                scope: ('explore-trending', region),
              ),
          ],
          if (topGenres.isNotEmpty) ...[
            SliverFeedHeading(
              title: s.genresHeading,
              actionLabel: s.seeAll,
              onAction: onOpenMoodsGenres,
              actionKey: const ValueKey('explore-see-all-moods-genres'),
            ),
            SliverGroupedTileGrid(
              maxWidth: width,
              items: [
                for (final cat in topGenres)
                  GroupedTileItem(
                    key: ValueKey('explore-category-${cat.id}'),
                    title: cat.displayTitle(s.categoryLabel),
                    artworkAsset: cat.artworkAsset,
                    pressIdentity: ('explore-category', region, cat.id),
                    onTap: () => onOpenCategory(cat.id),
                  ),
              ],
            ),
          ],
        ],
      ],
    );
  }
}
