import 'package:material_ui/material_ui.dart';

import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/connected_button_group.dart';
import '../ui/feed.dart';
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
      slivers: (regionChip) => [
        FeedInset(
          sliver: SliverToBoxAdapter(
            child: ConnectedButtonGroup(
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
          MediaCollection.empty(message: s.exploreEmpty)
        else ...[
          if (discoverItems.isNotEmpty) ...[
            MediaCollection.heading(title: s.discover, top: 20, trailing: regionChip),
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                carouselKey: const ValueKey('explore-discover-carousel'),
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
            FeedInset(
              top: 16,
              sliver: SliverToBoxAdapter(
                child: Align(alignment: AlignmentDirectional.centerStart, child: regionChip),
              ),
            ),
          if (catalog.moods.isNotEmpty) ...[
            MediaCollection.heading(
              title: s.moodsAndMoments,
              actionLabel: s.seeAll,
              onAction: onOpenMoodsGenres,
              actionKey: const ValueKey('explore-open-moods-genres'),
            ),
            SliverToBoxAdapter(
              key: const PageStorageKey('moods'),
              child: MediaCollection.chips(
                listKey: const ValueKey('explore-mood-rail'),
                items: [
                  for (final cat in catalog.moodsFor(region))
                    MediaCardItem(
                      key: ValueKey('explore-category-${cat.id}'),
                      title: cat.displayTitle(s.categoryLabel),
                      icon: cat.moodIcon != null ? moodIconData(cat.moodIcon!) : null,
                      pressIdentity: ('explore-category', region, cat.id),
                      onTap: () => onOpenCategory(cat.id),
                    ),
                ],
              ),
            ),
          ],
          if (releaseAlbums.isNotEmpty) ...[
            MediaCollection.heading(
              title: s.newAlbumsAndSingles,
              actionLabel: s.seeAll,
              onAction: onOpenReleases,
              actionKey: const ValueKey('explore-see-all-releases'),
            ),
            SliverToBoxAdapter(
              key: const PageStorageKey('releases'),
              child: MediaCollection.shelf(
                listKey: const ValueKey('explore-new-releases-shelf'),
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
            MediaCollection.heading(
              title: s.trending,
              actionLabel: s.seeAll,
              onAction: onOpenCharts,
              actionKey: const ValueKey('explore-see-all-charts'),
            ),
            if (trendingTracks.length >= 6)
              SliverToBoxAdapter(
                key: const PageStorageKey('trending'),
                child: MediaCollection.columns(
                  listKey: const ValueKey('explore-trending-carousel'),
                  tracks: trendingTracks,
                  actions: actions,
                  scope: ('explore-trending', region),
                  rowsPerColumn: 3,
                ),
              )
            else
              MediaCollection.rows(
                key: const ValueKey('explore-trending-carousel'),
                tracks: trendingTracks,
                actions: actions,
                scope: ('explore-trending', region),
              ),
          ],
          if (topGenres.isNotEmpty) ...[
            MediaCollection.heading(
              title: s.genresHeading,
              actionLabel: s.seeAll,
              onAction: onOpenMoodsGenres,
              actionKey: const ValueKey('explore-see-all-moods-genres'),
            ),
            MediaCollection.tiles(
              items: [
                for (final cat in topGenres)
                  MediaCardItem(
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
