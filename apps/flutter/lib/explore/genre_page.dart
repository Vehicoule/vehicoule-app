import 'package:material_ui/material_ui.dart';

import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/tokens.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'explore_sections.dart';

/// Calm-canvas Explore sub-page for a single dynamic category (mood or genre).
class GenrePage extends StatelessWidget {
  const GenrePage.actions({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.categoryId,
    required this.actions,
    required this.onOpenCategory,
    this.onOpenAlbum,
    this.onOpenArtist,
    this.region,
    this.onRegionChanged,
  });

  final ScrollController scroll;
  final double header;
  final ExploreCatalog catalog;
  final String categoryId;
  final TrackActions actions;
  final ValueChanged<String> onOpenCategory;
  final ValueChanged<String>? onOpenAlbum;
  final ValueChanged<String>? onOpenArtist;
  final ExploreRegion? region;
  final ValueChanged<ExploreRegion>? onRegionChanged;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final view = catalog.forRegion(this.region);
    final region = view.region;

    final category = view.categoriesById[categoryId];
    final title =
        category?.displayTitle(s.categoryLabel) ?? s.tryCategoryLabel(categoryId) ?? s.explore;
    final tracks = category?.tracks ?? const <Track>[];
    final highlights = category?.highlights ?? const <ExploreCurrent>[];
    final albums = category?.albums ?? const <ExploreAlbum>[];
    final artists = category?.artists ?? const <ExploreArtist>[];
    final related = <ExploreCategory>[
      if (category != null)
        for (final id in category.relatedCategoryIds) ?view.categoriesById[id],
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
      slivers: (_) => [
        if (highlights.isNotEmpty)
          exploreHighlights(
            highlights,
            actions,
            s,
            key: ValueKey(('genre-featured-scope', categoryId, region)),
            carouselKey: ValueKey(('genre-featured', categoryId, region)),
            scope: (id) => ('category-highlight', categoryId, region, id),
            onOpenCurrent: onOpenAlbum == null ? null : (item) => onOpenAlbum!(item.albumId),
          ),
        if (tracks.isNotEmpty) ...[
          MediaCollection.heading(
            title: s.essentials,
            top: highlights.isNotEmpty ? AppSpace.sectionGap : 4,
          ),
          exploreTracks(
            tracks,
            actions,
            storageKey: PageStorageKey(('essential', region)),
            listKey: ValueKey(('category-essential', categoryId, region)),
            scope: ('category-essential', categoryId, region),
          ),
        ] else if (albums.isEmpty && artists.isEmpty && highlights.isEmpty)
          MediaCollection.empty(message: s.exploreEmpty),
        if (artists.isNotEmpty) ...[
          MediaCollection.heading(title: s.artists, top: AppSpace.sectionGap),
          exploreArtists(
            artists,
            actions,
            s,
            (id) => ('category-artist', categoryId, region, id),
            onOpenArtist: onOpenArtist,
          ),
        ],
        if (albums.isNotEmpty) ...[
          MediaCollection.heading(title: s.recentReleases, top: AppSpace.sectionGap),
          exploreAlbums(
            albums,
            actions,
            s,
            (id) => ('category-album', categoryId, region, id),
            onOpenAlbum: onOpenAlbum,
          ),
        ],
        if (related.isNotEmpty) ...[
          MediaCollection.heading(
            title: category?.kind == ExploreCategoryKind.mood ? s.moodsAndMoments : s.relatedGenres,
            top: tracks.isNotEmpty ? AppSpace.sectionGap : 8,
          ),
          MediaCollection.tiles(
            items: categoryCards(
              related,
              s,
              region,
              'genre-related',
              onOpenCategory,
              parentId: categoryId,
            ),
          ),
        ],
      ],
    );
  }
}
