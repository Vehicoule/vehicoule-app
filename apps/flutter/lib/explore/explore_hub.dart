import 'package:material_ui/material_ui.dart';

import '../music/destination_detail_strings.dart';
import '../music/media_card.dart';
import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/connected_button_group.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'explore_sections.dart';
import 'explore_strings.dart';

/// Subtle monochrome provider attribution badge rendered beside a shelf
/// heading when the shelf content comes from a remote provider plugin.
/// Uses Zinc/Graphite tokens only — zero hardcoded colors, zero BackdropFilter.
class ExploreProviderBadge extends StatelessWidget {
  const ExploreProviderBadge({super.key, required this.providerName});

  final String providerName;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final exploreStrings = ExploreStrings.of(context);
    return Semantics(
      label: exploreStrings.providerAttribution(providerName),
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: colors.surfaceContainerHigh,
            shape: g2Border(BorderRadius.circular(AppRadius.badge)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              providerName,
              style: text.labelSmall?.copyWith(color: colors.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }
}

/// Extracts a consistent provider name from a list of items, or `null` when
/// items are mixed or unattributed.
String? exploreCommonProvider(Iterable<String?> providerNames) {
  String? common;
  for (final name in providerNames) {
    if (name == null || name.isEmpty) return null;
    if (common == null) {
      common = name;
    } else if (common != name) {
      return null;
    }
  }
  return common;
}

/// Section heading with an optional provider attribution caption, matching
/// the layout behavior of [SliverFeedHeading] (stacks trailing content at
/// large text scales or narrow widths). Reads [FeedScope] during build so it
/// must be instantiated inside the [Feed] subtree. When no badge is needed,
/// falls back to [MediaCollection.heading] so existing layouts are unchanged.
///
/// The provider attribution never shares the primary row with the headline:
/// the title keeps the full row breathing room just like M2
/// [MediaCollection.heading], and the quiet [ExploreProviderBadge] renders
/// directly below the title with a 4 dp gap, so the headline never
/// truncates at 1.0x or 2.0x text scale on 360 dp widths.
class ExploreSectionHeading extends StatelessWidget {
  const ExploreSectionHeading({
    super.key,
    required this.title,
    this.top = AppSpace.sectionGap,
    this.actionLabel,
    this.onAction,
    this.actionKey,
    this.trailing,
    this.providerName,
  });

  final String title;
  final double top;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Key? actionKey;
  final Widget? trailing;
  final String? providerName;

  @override
  Widget build(BuildContext context) {
    final hasBadge = providerName != null && providerName!.isNotEmpty;
    if (!hasBadge) {
      return MediaCollection.heading(
        title: title,
        top: top,
        actionLabel: actionLabel,
        onAction: onAction,
        actionKey: actionKey,
        trailing: trailing,
      );
    }
    final colors = Theme.of(context).colorScheme;
    final s = Strings.of(context);
    final gutter = FeedScope.of(context).gutter;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final tooltip = (actionLabel != null && actionLabel!.isNotEmpty) ? actionLabel! : s.seeAll;

    Widget actionButton() => EdgeActions(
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
    );

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter + 6, top, gutter + 6, AppSpace.headingBottom),
      sliver: SliverToBoxAdapter(
        child: LayoutBuilder(
          builder: (context, bounds) {
            final stack = scale > 1.3 || bounds.maxWidth < 320;
            final heading = Semantics(
              header: true,
              child: Text(
                title,
                style: Theme.of(context).textTheme.headlineSmall,
                // Zero truncation: the headline wraps to as many lines as the
                // active text scale requires instead of ellipsizing, so long
                // EN/FR titles stay fully readable at 1.0x and 2.0x on 360 dp.
                maxLines: null,
              ),
            );
            // Quiet provider attribution tucked directly below the title so
            // it never squeezes the headline out of the primary row.
            final badge = Padding(
              padding: const EdgeInsets.only(top: 4),
              child: ExploreProviderBadge(providerName: providerName!),
            );
            final hasActions = trailing != null || onAction != null;
            final actionsRow = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?trailing,
                if (onAction != null) ...[
                  if (trailing != null) const SizedBox(width: 8),
                  actionButton(),
                ],
              ],
            );
            if (stack) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  heading,
                  badge,
                  if (hasActions) ...[const SizedBox(height: 10), actionsRow],
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: heading),
                    if (hasActions) ...[const SizedBox(width: 12), actionsRow],
                  ],
                ),
                badge,
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Offline/no-plugins empty state with EN+FR explanation and a ≥ 48 dp
/// pill button opening Sources & Plugins. Reads [FeedScope] during build so
/// it must be instantiated inside the [Feed] subtree, not in the slivers
/// callback.
class ExploreOfflineEmptyState extends StatelessWidget {
  const ExploreOfflineEmptyState({super.key, required this.onOpenSources});

  final VoidCallback? onOpenSources;

  @override
  Widget build(BuildContext context) {
    final exploreStrings = ExploreStrings.of(context);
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
                exploreStrings.offlineTitle,
                textAlign: TextAlign.center,
                style: text.titleMedium?.copyWith(color: colors.onSurface),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              exploreStrings.offlineExplanation,
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            Semantics(
              button: true,
              label: exploreStrings.openSources,
              child: ExcludeSemantics(
                child: FilledButton.tonal(
                  key: const ValueKey('explore-open-sources'),
                  onPressed: onOpenSources,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    shape: g2Border(BorderRadius.circular(AppRadius.pill)),
                  ),
                  child: Text(exploreStrings.openSources),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Error state with EN+FR explanation and a ≥ 48 dp Retry pill button shown
/// when an active remote catalog plugin fails to load.
class ExploreErrorState extends StatelessWidget {
  const ExploreErrorState({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final exploreStrings = ExploreStrings.of(context);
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
                exploreStrings.loadFailed,
                textAlign: TextAlign.center,
                style: text.titleMedium?.copyWith(color: colors.onSurface),
              ),
            ),
            const SizedBox(height: 20),
            Semantics(
              button: true,
              label: exploreStrings.retry,
              child: ExcludeSemantics(
                child: FilledButton.tonal(
                  key: const ValueKey('explore-retry'),
                  onPressed: onRetry,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    shape: g2Border(BorderRadius.circular(AppRadius.pill)),
                  ),
                  child: Text(exploreStrings.retry),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Calm loading state shown while an active remote catalog plugin fetches
/// initial Explore shelves so the offline empty state never flashes first.
class ExploreLoadingState extends StatelessWidget {
  const ExploreLoadingState({super.key});

  @override
  Widget build(BuildContext context) {
    final exploreStrings = ExploreStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final gutter = FeedScope.of(context).gutter;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter + 6, 48, gutter + 6, 32),
      sliver: SliverToBoxAdapter(
        child: Semantics(
          key: const ValueKey('explore-loading'),
          label: exploreStrings.loading,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              Text(
                exploreStrings.loading,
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

/// Calm, duplication-free M3E Explore hub pairing connected top shortcuts,
/// hero weighted discover carousel, monochrome moods, square releases,
/// trending tracks, and grouped artwork genre tiles.
class ExploreHub extends StatelessWidget {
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
    this.onOpenAlbum,
    this.region,
    this.onRegionChanged,
    this.onOpenSources,
    this.loading = false,
    this.failed = false,
    this.onRetry,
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
  final ValueChanged<String>? onOpenAlbum;
  final ExploreRegion? region;
  final ValueChanged<ExploreRegion>? onRegionChanged;

  /// Optional callback to open the Sources & Plugins settings page. When
  /// provided and the catalog is empty, an offline empty state with a
  /// call-to-action pill is rendered instead of the generic empty message.
  final VoidCallback? onOpenSources;

  /// Whether an active remote catalog plugin is still fetching initial
  /// Explore shelves. Renders [ExploreLoadingState] instead of flashing
  /// [ExploreOfflineEmptyState].
  final bool loading;

  /// Whether the active remote catalog load failed. When `true` and the
  /// catalog is empty, renders [ExploreErrorState] with [onRetry].
  final bool failed;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final view = catalog.forRegion(this.region);
    final region = view.region;

    bool hasContent(ExploreCategory category) =>
        category.tracks.isNotEmpty || category.albums.isNotEmpty || category.artists.isNotEmpty;

    final moods = [
      for (final mood in view.moods)
        if (hasContent(mood)) mood,
    ];
    final topGenres = view.orderedGenres(rankedGenres).where(hasContent).take(6).toList();

    final discoverItems = view.discover;
    final releaseAlbums = view.albums;
    final trendingTracks = <Track>[for (final entry in view.topTracks.take(9)) entry.track];
    final catalogEmpty =
        catalog.tracks.isEmpty &&
        catalog.newAlbums.isEmpty &&
        catalog.discoverCarousel.isEmpty &&
        !catalog.categories.any(hasContent);

    // Provider attribution for section headings (docs/PLAN.md §2: "Catalog
    // shelves keep their provider attribution").
    final discoverProvider = exploreCommonProvider(discoverItems.map((c) => c.providerName));
    final releasesProvider = exploreCommonProvider(releaseAlbums.map((a) => a.providerName));
    final moodsProvider = exploreCommonProvider(moods.map((m) => m.providerName));
    final genresProvider = exploreCommonProvider(topGenres.map((g) => g.providerName));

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
            child: RepaintBoundary(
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
        ),
        if (catalogEmpty)
          loading
              ? const ExploreLoadingState()
              : failed && onRetry != null
              ? ExploreErrorState(onRetry: onRetry!)
              : onOpenSources != null
              ? ExploreOfflineEmptyState(onOpenSources: onOpenSources)
              : MediaCollection.empty(message: s.exploreEmpty)
        else ...[
          if (discoverItems.isNotEmpty) ...[
            ExploreSectionHeading(
              title: s.discover,
              top: 20,
              trailing: regionChip,
              providerName: discoverProvider,
            ),
            exploreHighlights(
              discoverItems,
              actions,
              s,
              carouselKey: const ValueKey('explore-discover-carousel'),
              scope: (id) => ('explore-discover', region, id),
              onOpenCurrent: onOpenAlbum == null ? null : (item) => onOpenAlbum!(item.albumId),
            ),
          ] else if (regionChip != null)
            FeedInset(
              top: 16,
              sliver: SliverToBoxAdapter(
                child: Align(alignment: AlignmentDirectional.centerStart, child: regionChip),
              ),
            ),
          if (moods.isNotEmpty) ...[
            ExploreSectionHeading(
              title: s.moodsAndMoments,
              actionLabel: s.seeAllMoodsGenres,
              onAction: onOpenMoodsGenres,
              actionKey: const ValueKey('explore-open-moods-genres'),
              providerName: moodsProvider,
            ),
            SliverToBoxAdapter(
              key: const PageStorageKey('moods'),
              child: MediaCollection.chips(
                listKey: const ValueKey('explore-mood-rail'),
                items: categoryCards(
                  moods,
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
            ExploreSectionHeading(
              title: s.newAlbumsAndSingles,
              actionLabel: s.seeAllNewReleases,
              onAction: onOpenReleases,
              actionKey: const ValueKey('explore-see-all-releases'),
              providerName: releasesProvider,
            ),
            SliverToBoxAdapter(
              key: const PageStorageKey('releases'),
              child: MediaCollection.shelf(
                listKey: const ValueKey('explore-new-releases-shelf'),
                items: [
                  for (final album in releaseAlbums)
                    onOpenAlbum != null
                        ? MediaCardItem(
                            title: album.title,
                            subtitle: album.artist,
                            artworkAsset: album.artworkAsset,
                            onTapHint: s.exploreOpenAlbum,
                            pressIdentity: ('explore-release', region, album.id),
                            onTap: () => onOpenAlbum!(album.id),
                          )
                        : playableMediaCard(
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
              actionLabel: s.seeAllCharts,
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
            ExploreSectionHeading(
              title: s.genresHeading,
              actionLabel: s.seeAllGenres,
              onAction: onOpenMoodsGenres,
              actionKey: const ValueKey('explore-see-all-moods-genres'),
              providerName: genresProvider,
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
