import 'package:material_ui/material_ui.dart';

import '../music/media_card.dart';
import '../music/media_collection.dart';
import '../strings.dart';
import '../ui/tokens.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'mood_icons.dart';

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
    final region = catalog.resolveRegion(this.region);
    final seen = <String>{};
    final orderedGenres = <ExploreCategory>[
      for (final id in rankedGenreIds)
        if (catalog.categoryFor(id, region: region) case final cat?
            when cat.kind == ExploreCategoryKind.genre && seen.add(cat.id))
          cat,
      for (final cat in catalog.genres)
        if (seen.add(cat.id)) catalog.categoryFor(cat.id, region: region) ?? cat,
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
        if (catalog.moods.isEmpty && orderedGenres.isEmpty)
          MediaCollection.empty(message: s.exploreEmpty)
        else ...[
          if (catalog.moods.isNotEmpty) ...[
            MediaCollection.heading(title: s.moodsAndMoments, top: 6),
            MediaCollection.icons(
              items: [
                for (final cat in catalog.moodsFor(region))
                  MediaCardItem(
                    key: ValueKey('moods-genres-${cat.id}'),
                    title: cat.displayTitle(s.categoryLabel),
                    icon: cat.moodIcon != null ? moodIconData(cat.moodIcon!) : null,
                    pressIdentity: ('moods-genres', region, cat.id),
                    onTap: () => onOpenCategory(cat.id),
                  ),
              ],
            ),
          ],
          if (orderedGenres.isNotEmpty) ...[
            MediaCollection.heading(
              title: s.genresHeading,
              top: catalog.moods.isNotEmpty ? AppSpace.sectionGap : 6,
            ),
            MediaCollection.tiles(
              items: [
                for (final cat in orderedGenres)
                  MediaCardItem(
                    key: ValueKey('moods-genres-${cat.id}'),
                    title: cat.displayTitle(s.categoryLabel),
                    artworkAsset: cat.artworkAsset,
                    pressIdentity: ('moods-genres', region, cat.id),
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
