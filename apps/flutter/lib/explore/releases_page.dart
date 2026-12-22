import 'package:material_ui/material_ui.dart';

import '../music/media_card.dart';
import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/tokens.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'explore_sections.dart';

/// Calm-canvas Explore sub-page for browsing new releases with live filters.
class ReleasesPage extends StatelessWidget {
  const ReleasesPage.actions({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.rankedGenres,
    required this.actions,
    this.onOpenAlbum,
    this.onOpenArtist,
    this.filter,
    this.onFilterChanged,
    this.region,
    this.onRegionChanged,
  });

  final ScrollController scroll;
  final double header;
  final ExploreCatalog catalog;
  final List<String> rankedGenres;
  final TrackActions actions;
  final ValueChanged<String>? onOpenAlbum;
  final ValueChanged<String>? onOpenArtist;
  final ReleaseFilter? filter;
  final ValueChanged<ReleaseFilter>? onFilterChanged;
  final ExploreRegion? region;
  final ValueChanged<ExploreRegion>? onRegionChanged;

  /// Removes featured cards whose lead track is already presented in the
  /// singles or albums grids, so one track is never repeated three times.
  static List<ExploreCurrent> _uniqueFeatured(
    List<ExploreCurrent> featured,
    List<Track> singles,
    List<ExploreAlbum> albums,
  ) {
    final shownLeads = <String>{
      for (final track in singles) track.id,
      for (final album in albums)
        if (album.leadTrack case final lead?) lead.id,
    };
    return [
      for (final item in featured)
        if (item.leadTrack == null || !shownLeads.contains(item.leadTrack!.id)) item,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final region = catalog.resolveRegion(this.region);
    final view = catalog.forRegion(region);

    final filter = view.resolveFilter(this.filter ?? const ReleaseFilter.all());
    final singles = view.filteredSingles(filter);
    final albums = view.filteredAlbums(filter);

    final featured = switch (filter.kind) {
      ReleaseFilterKind.all => view.discover,
      ReleaseFilterKind.subscriptions => [
        for (final album in albums.take(5)) ExploreCurrent.fromAlbum(album),
      ],
      ReleaseFilterKind.category => view.categoriesById[filter.categoryId!]?.highlights ?? const [],
    };
    final featuredItems = _uniqueFeatured(featured, singles, albums);
    final followedArtists = view.followedArtists;
    final hasFilteredContent = featuredItems.isNotEmpty || singles.isNotEmpty || albums.isNotEmpty;

    final visibleGenreIds = {...rankedGenres.take(6), ?filter.categoryId};

    MediaCardItem chip(String id, String label, ReleaseFilter value) => MediaCardItem(
      key: ValueKey('releases-filter-$id'),
      title: label,
      selected: filter == value,
      pressIdentity: ('releases-filter', value),
      onTap: onFilterChanged == null ? null : () => onFilterChanged!(value),
    );
    final chipItems = [
      chip('all', s.all, const ReleaseFilter.all()),
      chip('subscriptions', s.following, const ReleaseFilter.subscriptions()),
      for (final id in visibleGenreIds)
        if (view.categoriesById[id] case final cat?)
          chip(cat.id, cat.displayTitle(s.categoryLabel), ReleaseFilter.category(cat.id)),
    ];
    return ExploreFeed(
      scroll: scroll,
      header: header,
      catalog: catalog,
      region: region,
      onRegionChanged: onRegionChanged,
      scope: 'releases',
      title: s.newReleases,
      subtitle: catalog.regions.length > 1
          ? s.regionReleasesSubtitle(region.code, label: region.label)
          : null,
      slivers: (_) => [
        SliverToBoxAdapter(
          key: const PageStorageKey('filters'),
          child: MediaCollection.chips(
            listKey: const ValueKey('releases-filter-rail'),
            items: chipItems,
          ),
        ),
        if (featuredItems.isNotEmpty) ...[
          const SliverToBoxAdapter(child: SizedBox(height: 14)),
          exploreHighlights(
            featuredItems,
            actions,
            s,
            key: ValueKey(('releases-featured-scope', region, filter)),
            carouselKey: ValueKey(('releases-featured', region, filter)),
            scope: (id) => ('releases-featured', region, filter, id),
            onOpenCurrent: onOpenAlbum == null ? null : (item) => onOpenAlbum!(item.albumId),
          ),
        ],
        if (singles.isNotEmpty) ...[
          MediaCollection.heading(title: s.newSingles, top: AppSpace.sectionGap),
          exploreTracks(
            singles,
            actions,
            storageKey: PageStorageKey(('singles', region, filter)),
            listKey: ValueKey(('releases-singles', region, filter)),
            scope: ('releases-single', region, filter),
          ),
        ],
        if (albums.isNotEmpty) ...[
          MediaCollection.heading(title: s.albumsAndEps, top: AppSpace.sectionGap),
          exploreAlbums(
            albums,
            actions,
            s,
            (id) => ('releases-album', region, filter, id),
            onOpenAlbum: onOpenAlbum,
          ),
        ],
        if (!hasFilteredContent) MediaCollection.empty(message: s.exploreEmpty),
        if (followedArtists.isNotEmpty) ...[
          MediaCollection.heading(
            title: s.followedArtists,
            top: hasFilteredContent ? AppSpace.sectionGap : 8,
          ),
          exploreArtists(
            followedArtists,
            actions,
            s,
            (id) => ('releases-artist', id),
            onOpenArtist: onOpenArtist,
          ),
        ],
      ],
    );
  }
}
