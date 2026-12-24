import 'package:material_ui/material_ui.dart';

import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'category_accent.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'explore_sections.dart';
import 'explore_strings.dart';
import 'host_catalog_source.dart';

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
    this.drillDownCategory,
    this.drillDownLoading = false,
    this.drillDownErrorKind,
    this.onRetryDrillDown,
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

  /// Wire-1.2 drill-down category loaded via `catalogCategory`, replacing
  /// the empty navigation-button category with real shelves/tracks.
  final ExploreCategory? drillDownCategory;

  /// Whether a drill-down load is in progress for this category.
  final bool drillDownLoading;

  /// Classified domain error from a failed drill-down load, or `null`.
  final ExploreCategoryErrorKind? drillDownErrorKind;

  /// Callback to retry a failed drill-down load.
  final VoidCallback? onRetryDrillDown;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final exploreStrings = ExploreStrings.of(context);
    final view = catalog.forRegion(this.region);
    final region = view.region;

    final baseCategory = view.categoriesById[categoryId];
    final category = drillDownCategory ?? baseCategory;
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

    // Drill-down states: when the base category is a wire-1.2 navigation
    // button with no local content, show loading / error / retry instead of
    // an empty page until the catalogCategory page arrives.
    final isEmpty = tracks.isEmpty && albums.isEmpty && artists.isEmpty && highlights.isEmpty;
    final showDrillDownLoading = drillDownLoading && isEmpty;
    final showDrillDownError =
        !showDrillDownLoading && drillDownErrorKind != null && isEmpty;

    String drillDownErrorDetail() => switch (drillDownErrorKind) {
      ExploreCategoryErrorKind.rateLimited => exploreStrings.categoryRateLimited,
      ExploreCategoryErrorKind.browseTooLarge => exploreStrings.categoryBrowseTooLarge,
      _ => exploreStrings.categoryLoadFailed,
    };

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
        if (showDrillDownLoading)
          _DrillDownLoadingState(message: exploreStrings.loadingCategory)
        else if (showDrillDownError)
          _DrillDownErrorState(
            message: exploreStrings.categoryLoadFailed,
            detail: drillDownErrorDetail(),
            onRetry: onRetryDrillDown,
            retryLabel: exploreStrings.retry,
          )
        else ...[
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
              title: category?.kind == ExploreCategoryKind.mood
                  ? s.moodsAndMoments
                  : s.relatedGenres,
              top: tracks.isNotEmpty ? AppSpace.sectionGap : 8,
            ),
            if (exploreHasAnyAccent(related))
              exploreAccentTileGridSliver(
                categories: related,
                s: s,
                prefix: 'genre-related',
                onOpenCategory: onOpenCategory,
                parentId: categoryId,
                region: region,
              )
            else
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
      ],
    );
  }
}

/// Calm loading state shown while a wire-1.2 category drill-down page loads.
class _DrillDownLoadingState extends StatelessWidget {
  const _DrillDownLoadingState({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final gutter = FeedScope.of(context).gutter;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter + 6, 48, gutter + 6, 32),
      sliver: SliverToBoxAdapter(
        child: Semantics(
          key: const ValueKey('category-drill-down-loading'),
          label: message,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                message,
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Error state with EN+FR explanation and a Retry pill shown when a wire-1.2
/// category drill-down load fails. Preserves `rate_limited` /
/// `BROWSE_TOO_LARGE` clarity through [detail].
class _DrillDownErrorState extends StatelessWidget {
  const _DrillDownErrorState({
    required this.message,
    required this.detail,
    required this.onRetry,
    required this.retryLabel,
  });

  final String message;
  final String detail;
  final VoidCallback? onRetry;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final gutter = FeedScope.of(context).gutter;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter + 6, 32, gutter + 6, 32),
      sliver: SliverToBoxAdapter(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Semantics(
              header: true,
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: text.titleMedium?.copyWith(color: colors.onSurface),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 20),
              Semantics(
                button: true,
                label: retryLabel,
                child: ExcludeSemantics(
                  child: FilledButton.tonal(
                    key: const ValueKey('category-drill-down-retry'),
                    onPressed: onRetry,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                      shape: g2Border(BorderRadius.circular(AppRadius.pill)),
                    ),
                    child: Text(retryLabel),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
