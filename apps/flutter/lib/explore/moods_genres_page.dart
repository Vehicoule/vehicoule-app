import 'package:material_ui/material_ui.dart';

import '../music/media_collection.dart';
import '../strings.dart';
import '../ui/tokens.dart';
import 'category_accent.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'explore_sections.dart';

/// Calm-canvas Explore sub-page listing all moods & moments and genres.
class MoodsGenresPage extends StatelessWidget {
  const MoodsGenresPage({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.rankedGenreIds,
    required this.onOpenCategory,
    this.region,
    this.onRegionChanged,
  });

  final ScrollController scroll;
  final double header;
  final ExploreCatalog catalog;
  final List<String> rankedGenreIds;
  final ValueChanged<String> onOpenCategory;
  final ExploreRegion? region;
  final ValueChanged<ExploreRegion>? onRegionChanged;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final view = catalog.forRegion(this.region);
    final region = view.region;
    final moods = [
      for (final mood in view.moods)
        if (mood.hasContent) mood,
    ];
    final orderedGenres = [
      for (final genre in view.orderedGenres(rankedGenreIds))
        if (genre.hasContent) genre,
    ];

    return ExploreFeed(
      scroll: scroll,
      header: header,
      catalog: catalog,
      region: region,
      onRegionChanged: onRegionChanged,
      scope: 'moods-genres',
      title: s.moodsAndGenres,
      slivers: (_) => [
        if (moods.isEmpty && orderedGenres.isEmpty)
          MediaCollection.empty(message: s.exploreEmpty)
        else ...[
          if (moods.isNotEmpty) ...[
            MediaCollection.heading(title: s.moodsAndMoments, top: 6),
            if (exploreHasAnyAccent(moods))
              exploreAccentIconGridSliver(
                categories: moods,
                s: s,
                prefix: 'moods-genres',
                onOpenCategory: onOpenCategory,
                region: region,
              )
            else
              MediaCollection.icons(
                items: categoryCards(
                  moods,
                  s,
                  region,
                  'moods-genres',
                  onOpenCategory,
                  icons: true,
                ),
              ),
          ],
          if (orderedGenres.isNotEmpty) ...[
            MediaCollection.heading(
              title: s.genresHeading,
              top: moods.isNotEmpty ? AppSpace.sectionGap : 6,
            ),
            if (exploreHasAnyAccent(orderedGenres))
              exploreAccentTileGridSliver(
                categories: orderedGenres,
                s: s,
                prefix: 'moods-genres',
                onOpenCategory: onOpenCategory,
                region: region,
              )
            else
              MediaCollection.tiles(
                items: categoryCards(
                  orderedGenres,
                  s,
                  region,
                  'moods-genres',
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
