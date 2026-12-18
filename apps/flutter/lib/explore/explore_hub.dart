import 'package:material_ui/material_ui.dart';

import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/connected_button_group.dart';
import '../ui/feed.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'explore_sections.dart';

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
    final view = catalog.forRegion(this.region);
    final region = view.region;

    final topGenres = view.orderedGenres(rankedGenres).take(6);

    final discoverItems = view.discover;
    final releaseAlbums = view.albums;
    final trendingTracks = <Track>[for (final entry in view.topTracks.take(9)) entry.track];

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
            exploreHighlights(
              discoverItems,
              actions,
              s,
              carouselKey: const ValueKey('explore-discover-carousel'),
              scope: (id) => ('explore-discover', region, id),
              openCategory: onOpenCategory,
            ),
          ] else if (regionChip != null)
            FeedInset(
              top: 16,
              sliver: SliverToBoxAdapter(
                child: Align(alignment: AlignmentDirectional.centerStart, child: regionChip),
              ),
            ),
          if (view.moods.isNotEmpty) ...[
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
                items: categoryCards(
                  view.moods,
                  s,
                  region,
                  'explore-category',
                  onOpenCategory,
                  icons: true,
                ),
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
            exploreTracks(
              trendingTracks,
              actions,
              storageKey: const PageStorageKey('trending'),
              listKey: const ValueKey('explore-trending-carousel'),
              rowsKey: const ValueKey('explore-trending-carousel'),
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
              items: categoryCards(
                topGenres,
                s,
                region,
                'explore-category',
                onOpenCategory,
                icons: false,
              ),
            ),
          ],
        ],
      ],
    );
  }
}
