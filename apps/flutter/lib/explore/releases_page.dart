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

/// Calm-canvas Explore sub-page for browsing new releases with live filters.
class ReleasesPage extends StatefulWidget {
  ReleasesPage({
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
    this.filter,
    this.onFilterChanged,
    this.region,
    this.onRegionChanged,
  }) : actions = TrackActions(
         current: current,
         playbackIdentity: playbackIdentity,
         playing: playing,
         play: play,
         favorite: favorite,
       );

  const ReleasesPage.actions({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.rankedGenres,
    required this.actions,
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
  final ReleaseFilter? filter;
  final ValueChanged<ReleaseFilter>? onFilterChanged;
  final ExploreRegion? region;
  final ValueChanged<ExploreRegion>? onRegionChanged;

  @override
  State<ReleasesPage> createState() => _ReleasesPageState();
}

class _ReleasesPageState extends State<ReleasesPage> {
  ReleaseFilter _localFilter = const ReleaseFilter.all();
  ExploreRegion? _localRegion;

  ExploreRegion get _region => widget.catalog.resolveRegion(widget.region ?? _localRegion);

  void _setRegion(ExploreRegion next) {
    if (next == _region) return;
    if (widget.onRegionChanged != null) {
      widget.onRegionChanged!(next);
    } else {
      setState(() => _localRegion = next);
    }
  }

  void _selectFilter(ReleaseFilter next) {
    if (widget.onFilterChanged != null) {
      widget.onFilterChanged!(next);
    } else if (_localFilter != next) {
      setState(() => _localFilter = next);
    }
  }

  @override
  void didUpdateWidget(ReleasesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.filter == null) {
      _localFilter = widget.catalog.resolveFilter(_localFilter, _region);
    }
  }

  static bool _sameLeadTracks(List<ExploreCurrent> featured, List<Track> singles) {
    if (featured.length != singles.length) return false;
    for (var i = 0; i < singles.length; i++) {
      if (featured[i].leadTrack?.id != singles[i].id) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final region = _region;
    final actions = widget.actions;

    final filter = widget.catalog.resolveFilter(widget.filter ?? _localFilter, region);
    final singles = widget.catalog.filteredSingles(filter, region: region);
    final albums = widget.catalog.filteredAlbums(filter, region: region);

    final featured = switch (filter.kind) {
      ReleaseFilterKind.all => widget.catalog.discoverCarouselFor(region),
      ReleaseFilterKind.subscriptions => [
        for (final album in albums.take(5)) ExploreCurrent.fromAlbum(album),
      ],
      ReleaseFilterKind.category =>
        widget.catalog.categoryFor(filter.categoryId!, region: region)!.highlights,
    };
    final showFeatured = featured.isNotEmpty && !_sameLeadTracks(featured, singles);
    final followedArtists = widget.catalog.followedArtistsFor(region);
    final hasFilteredContent = showFeatured || singles.isNotEmpty || albums.isNotEmpty;

    final visibleGenreIds = <String>[
      for (final id in widget.rankedGenres.take(6))
        if (widget.catalog.categoryFor(id, region: region) != null) id,
    ];
    if (filter.kind == ReleaseFilterKind.category &&
        !visibleGenreIds.contains(filter.categoryId!)) {
      visibleGenreIds.add(filter.categoryId!);
    }

    MoodChipItem chip(String id, String label, ReleaseFilter value) => MoodChipItem(
      key: ValueKey('releases-filter-$id'),
      label: label,
      selected: filter == value,
      pressIdentity: ('releases-filter', value),
      onTap: () => _selectFilter(value),
    );
    final chipItems = [
      chip('all', s.all, const ReleaseFilter.all()),
      chip('subscriptions', s.following, const ReleaseFilter.subscriptions()),
      for (final id in visibleGenreIds)
        if (widget.catalog.categoryFor(id, region: region) case final cat?)
          chip(cat.id, cat.displayTitle(s.categoryLabel), ReleaseFilter.category(cat.id)),
    ];
    return ExploreFeed(
      scroll: widget.scroll,
      header: widget.header,
      catalog: widget.catalog,
      region: region,
      onRegionChanged: _setRegion,
      scope: 'releases',
      title: s.newReleases,
      subtitle: widget.catalog.regions.length > 1
          ? s.regionReleasesSubtitle(region.code, label: region.label)
          : null,
      slivers: (_) => [
        SliverToBoxAdapter(
          key: const PageStorageKey('filters'),
          child: MoodChipRail(listKey: const ValueKey('releases-filter-rail'), items: chipItems),
        ),
        if (showFeatured) ...[
          const SliverToBoxAdapter(child: SizedBox(height: 14)),
          SliverToBoxAdapter(
            child: WeightedCardCarousel(
              key: ValueKey(('releases-featured-scope', region, filter)),
              carouselKey: ValueKey(('releases-featured', region, filter)),
              items: [
                for (final item in featured)
                  playableMediaCard(
                    actions,
                    item.leadTrack,
                    scope: ('releases-featured', region, filter, item.id),
                    title: item.title,
                    subtitle: item.subtitle,
                    artworkAsset: item.artworkAsset,
                    badge: s.currentBadgeLabel(item.badge.name),
                  ),
              ],
            ),
          ),
        ],
        if (singles.isNotEmpty) ...[
          SliverFeedHeading(title: s.newSingles, top: AppSpace.sectionGap),
          if (singles.length >= 6)
            SliverToBoxAdapter(
              key: PageStorageKey(('singles', region, filter)),
              child: TrackColumnsCarousel.actions(
                listKey: ValueKey(('releases-singles', region, filter)),
                tracks: singles,
                actions: actions,
                scope: ('releases-single', region, filter),
                rowsPerColumn: 3,
              ),
            )
          else
            SliverTrackRowGroup.actions(
              tracks: singles,
              actions: actions,
              scope: ('releases-single', region, filter),
            ),
        ],
        if (albums.isNotEmpty) ...[
          SliverFeedHeading(title: s.albumsAndEps, top: AppSpace.sectionGap),
          SliverCoverGrid(
            items: [
              for (final album in albums)
                playableMediaCard(
                  actions,
                  album.leadTrack,
                  scope: ('releases-album', region, filter, album.id),
                  title: album.title,
                  subtitle: s.artistMeta(album.artist, s.albumKindLabel(album.kind.name)),
                  artworkAsset: album.artworkAsset,
                ),
            ],
          ),
        ],
        if (!hasFilteredContent) SliverEmptyState(message: s.exploreEmpty),
        if (followedArtists.isNotEmpty) ...[
          SliverFeedHeading(
            title: s.followedArtists,
            top: hasFilteredContent ? AppSpace.sectionGap : 8,
          ),
          SliverToBoxAdapter(
            key: const PageStorageKey('artists'),
            child: ArtworkShelf(
              artistCards: true,
              items: [
                for (final artist in followedArtists)
                  playableMediaCard(
                    actions,
                    artist.leadTrack,
                    scope: ('releases-artist', artist.id),
                    title: artist.name,
                    artworkAsset: artist.artworkAsset,

                    semanticLabel: artist.name,
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
