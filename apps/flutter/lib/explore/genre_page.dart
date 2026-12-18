import 'package:material_ui/material_ui.dart';

import '../music/artwork_cards.dart';
import '../music/category_blocks.dart';
import '../music/track_actions.dart';
import '../music/track_rows.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/tokens.dart';
import 'explore_feed.dart';
import 'explore_model.dart';

/// Calm-canvas Explore sub-page for a single dynamic category (mood or genre).
class GenrePage extends StatelessWidget {
  GenrePage({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.categoryId,
    required Track? current,
    Object? playbackIdentity,
    required bool playing,
    required VoidCallback? Function(Track) play,
    required VoidCallback? Function(Track) favorite,
    required this.onOpenCategory,
    this.region,
    this.onRegionChanged,
  }) : actions = TrackActions(
         current: current,
         playbackIdentity: playbackIdentity,
         playing: playing,
         play: play,
         favorite: favorite,
       );

  const GenrePage.actions({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.categoryId,
    required this.actions,
    required this.onOpenCategory,
    this.region,
    this.onRegionChanged,
  });

  final ScrollController scroll;
  final double header;
  final ExploreCatalog catalog;
  final String categoryId;
  final TrackActions actions;
  final ValueChanged<String> onOpenCategory;
  final ExploreRegion? region;
  final ValueChanged<ExploreRegion>? onRegionChanged;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final region = catalog.resolveRegion(this.region);

    final category = catalog.categoryFor(categoryId, region: region);
    final title =
        category?.displayTitle(s.categoryLabel) ?? s.tryCategoryLabel(categoryId) ?? s.explore;
    final tracks = category?.tracks ?? const <Track>[];
    final highlights = category?.highlights ?? const <ExploreCurrent>[];
    final albums = category?.albums ?? const <ExploreAlbum>[];
    final artists = category?.artists ?? const <ExploreArtist>[];
    final related = <ExploreCategory>[
      if (category != null)
        for (final id in category.relatedCategoryIds) ?catalog.categoryFor(id, region: region),
    ];

    return ExploreFeed(
      scroll: scroll,
      header: header,
      catalog: catalog,
      region: region,
      onRegionChanged: onRegionChanged,
      scope: 'genre',
      categoryId: categoryId,
      title: title,
      subtitle: tracks.isNotEmpty ? s.trackCount(tracks.length) : null,
      slivers: (width, _, _) => [
        if (highlights.isNotEmpty)
          SliverToBoxAdapter(
            child: WeightedCardCarousel(
              key: ValueKey(('genre-featured-scope', categoryId, region)),
              carouselKey: ValueKey(('genre-featured', categoryId, region)),
              maxWidth: width,
              items: [
                for (final item in highlights)
                  playableMediaCard(
                    actions,
                    item.leadTrack,
                    scope: ('category-highlight', categoryId, region, item.id),
                    title: item.title,
                    subtitle: item.subtitle,
                    artworkAsset: item.artworkAsset,
                    badge: s.currentBadgeLabel(item.badge.name),
                  ),
              ],
            ),
          ),
        if (tracks.isNotEmpty) ...[
          SliverFeedHeading(
            title: s.essentials,
            top: highlights.isNotEmpty ? AppSpace.sectionGap : 4,
          ),
          if (tracks.length >= 6)
            SliverToBoxAdapter(
              child: TrackColumnsCarousel.actions(
                listKey: ValueKey(('category-essential', categoryId, region)),
                tracks: tracks,
                actions: actions,
                scope: ('category-essential', categoryId, region),
                maxWidth: width,
                rowsPerColumn: 3,
              ),
            )
          else
            SliverTrackRowGroup.actions(
              tracks: tracks,
              actions: actions,
              scope: ('category-essential', categoryId, region),
            ),
        ] else
          SliverEmptyState(message: s.exploreEmpty),
        if (artists.isNotEmpty) ...[
          SliverFeedHeading(title: s.artists, top: AppSpace.sectionGap),
          SliverToBoxAdapter(
            child: ArtworkShelf(
              maxWidth: width,
              artistCards: true,
              items: [
                for (final artist in artists)
                  playableMediaCard(
                    actions,
                    artist.leadTrack,
                    scope: ('category-artist', categoryId, region, artist.id),
                    title: artist.name,
                    artworkAsset: artist.artworkAsset,

                    semanticLabel: artist.name,
                  ),
              ],
            ),
          ),
        ],
        if (albums.isNotEmpty) ...[
          SliverFeedHeading(title: s.recentReleases, top: AppSpace.sectionGap),
          SliverCoverGrid(
            maxWidth: width,
            items: [
              for (final album in albums)
                playableMediaCard(
                  actions,
                  album.leadTrack,
                  scope: ('category-album', categoryId, region, album.id),
                  title: album.title,
                  subtitle: s.artistMeta(album.artist, s.albumKindLabel(album.kind.name)),
                  artworkAsset: album.artworkAsset,
                ),
            ],
          ),
        ],
        if (related.isNotEmpty) ...[
          SliverFeedHeading(
            title: category?.kind == ExploreCategoryKind.mood ? s.moodsAndMoments : s.relatedGenres,
            top: tracks.isNotEmpty ? AppSpace.sectionGap : 8,
          ),
          SliverGroupedTileGrid(
            maxWidth: width,
            items: [
              for (final rel in related)
                GroupedTileItem(
                  key: ValueKey('genre-related-${rel.id}'),
                  title: rel.displayTitle(s.categoryLabel),
                  artworkAsset: rel.artworkAsset,
                  pressIdentity: ('genre-related', categoryId, region, rel.id),
                  onTap: () => onOpenCategory(rel.id),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
