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
      _localFilter = widget.catalog.forRegion(_region).resolveFilter(_localFilter);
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
    final view = widget.catalog.forRegion(region);
    final actions = widget.actions;

    final filter = view.resolveFilter(widget.filter ?? _localFilter);
    final singles = view.filteredSingles(filter);
    final albums = view.filteredAlbums(filter);

    final featured = switch (filter.kind) {
      ReleaseFilterKind.all => view.discover,
      ReleaseFilterKind.subscriptions => [
        for (final album in albums.take(5)) ExploreCurrent.fromAlbum(album),
      ],
      ReleaseFilterKind.category => view.categoriesById[filter.categoryId!]!.highlights,
    };
    final showFeatured = featured.isNotEmpty && !_sameLeadTracks(featured, singles);
    final followedArtists = view.followedArtists;
    final hasFilteredContent = showFeatured || singles.isNotEmpty || albums.isNotEmpty;

    final visibleGenreIds = {...widget.rankedGenres.take(6), ?filter.categoryId};

    MediaCardItem chip(String id, String label, ReleaseFilter value) => MediaCardItem(
      key: ValueKey('releases-filter-$id'),
      title: label,
      selected: filter == value,
      pressIdentity: ('releases-filter', value),
      onTap: () => _selectFilter(value),
    );
    final chipItems = [
      chip('all', s.all, const ReleaseFilter.all()),
      chip('subscriptions', s.following, const ReleaseFilter.subscriptions()),
      for (final id in visibleGenreIds)
        if (view.categoriesById[id] case final cat?)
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
          child: MediaCollection.chips(
            listKey: const ValueKey('releases-filter-rail'),
            items: chipItems,
          ),
        ),
        if (showFeatured) ...[
          const SliverToBoxAdapter(child: SizedBox(height: 14)),
          exploreHighlights(
            featured,
            actions,
            s,
            key: ValueKey(('releases-featured-scope', region, filter)),
            carouselKey: ValueKey(('releases-featured', region, filter)),
            scope: (id) => ('releases-featured', region, filter, id),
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
          exploreAlbums(albums, actions, s, (id) => ('releases-album', region, filter, id)),
        ],
        if (!hasFilteredContent) MediaCollection.empty(message: s.exploreEmpty),
        if (followedArtists.isNotEmpty) ...[
          MediaCollection.heading(
            title: s.followedArtists,
            top: hasFilteredContent ? AppSpace.sectionGap : 8,
          ),
          exploreArtists(followedArtists, actions, (id) => ('releases-artist', id)),
        ],
      ],
    );
  }
}
