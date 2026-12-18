import 'package:material_ui/material_ui.dart';

import '../music/artwork_cards.dart';
import '../music/category_blocks.dart';
import '../music/track_actions.dart';
import '../music/track_rows.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/connected_button_group.dart';
import '../ui/tokens.dart';
import 'explore_feed.dart';
import 'explore_model.dart';

class ChartsPage extends StatelessWidget {
  ChartsPage({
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
    this.region,
    this.kind,
    this.onRegionChanged,
    this.onKindChanged,
  }) : actions = TrackActions(
         current: current,
         playbackIdentity: playbackIdentity,
         playing: playing,
         play: play,
         favorite: favorite,
       );

  const ChartsPage.actions({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.rankedGenres,
    required this.actions,
    required this.onOpenCategory,
    this.region,
    this.kind,
    this.onRegionChanged,
    this.onKindChanged,
  });

  final ScrollController scroll;
  final double header;
  final ExploreCatalog catalog;
  final List<String> rankedGenres;
  final TrackActions actions;
  final ValueChanged<String> onOpenCategory;
  final ExploreRegion? region;
  final ChartKind? kind;
  final ValueChanged<ExploreRegion>? onRegionChanged;
  final ValueChanged<ChartKind>? onKindChanged;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final region = catalog.resolveRegion(this.region);
    final kind = this.kind ?? ChartKind.tracks;

    final trackEntries = catalog.topTracksFor(region);
    final albumEntries = catalog.topAlbumsFor(region);
    final isEmpty = catalog.tracks.isEmpty;

    MediaCardItem rankedAlbum(ExploreAlbum album, int rank, {bool podium = false}) =>
        playableMediaCard(
          actions,
          album.leadTrack,
          scope: podium
              ? ('charts-podium', kind, region, rank)
              : ('charts-tail-album', region, rank),
          title: album.title,
          subtitle: album.artist,
          artworkAsset: album.artworkAsset,
          fallbackId: album.id,
          badge: s.rankLabel(rank),
          semanticLabel: '${s.rankLabel(rank)}, ${album.title}, ${album.artist}',
        );
    final podiumItems = [
      if (kind == ChartKind.tracks)
        for (final entry in trackEntries.take(3))
          playableMediaCard(
            actions,
            entry.track,
            scope: ('charts-podium', kind, region, entry.rank),
            title: entry.track.title,
            subtitle: entry.track.artist,
            artworkAsset: entry.track.artworkAsset,
            badge: s.rankLabel(entry.rank),
            semanticLabel:
                '${s.rankLabel(entry.rank)}, ${entry.track.title}, ${entry.track.artist}',
          )
      else
        for (final (i, album) in albumEntries.take(3).indexed)
          rankedAlbum(album, i + 1, podium: true),
    ];
    final tailTracks = trackEntries.skip(3);
    final tailAlbums = albumEntries.skip(3);
    final genreItems = [
      for (final id in rankedGenres.take(6))
        if (catalog.categoryFor(id, region: region) case final cat?)
          GroupedTileItem(
            key: ValueKey('charts-category-${cat.id}'),
            title: cat.displayTitle(s.categoryLabel),
            artworkAsset: cat.artworkAsset,
            pressIdentity: ('charts-category', region, cat.id),
            onTap: () => onOpenCategory(cat.id),
          ),
    ];

    return ExploreFeed(
      scroll: scroll,
      header: header,
      catalog: catalog,
      region: region,
      onRegionChanged: onRegionChanged,
      scope: 'charts',
      title: s.charts,
      subtitle: s.regionChartsSubtitle(region.code, label: region.label),
      bottomSpace: !isEmpty,
      slivers: (width, gutter, _) => [
        if (isEmpty)
          SliverEmptyState(message: s.exploreEmpty)
        else ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 16),
            sliver: SliverToBoxAdapter(
              child: ConnectedButtonGroup(
                selectedIndex: kind == ChartKind.tracks ? 0 : 1,
                segments: [
                  ConnectedButtonSegment(
                    key: const ValueKey('charts-kind-tracks'),
                    label: s.topTracks,
                    actionIdentity: ('charts-kind', ChartKind.tracks, kind),
                    onPressed: () => onKindChanged?.call(ChartKind.tracks),
                  ),
                  ConnectedButtonSegment(
                    key: const ValueKey('charts-kind-albums'),
                    label: s.topAlbums,
                    actionIdentity: ('charts-kind', ChartKind.albums, kind),
                    onPressed: () => onKindChanged?.call(ChartKind.albums),
                  ),
                ],
              ),
            ),
          ),
          if (podiumItems.isNotEmpty)
            SliverToBoxAdapter(
              child: BentoPodium(
                key: ValueKey(('charts-podium', region, kind)),
                items: podiumItems,
                maxWidth: width,
              ),
            ),
          if (kind == ChartKind.tracks && tailTracks.isNotEmpty)
            SliverTrackRowGroup.actions(
              tracks: [for (final entry in tailTracks) entry.track],
              actions: actions,
              scope: ('charts-tail-track', region),
              startRank: 4,
              rankDeltas: [for (final entry in tailTracks) entry.delta],
              top: 12,
            )
          else if (kind == ChartKind.albums && tailAlbums.isNotEmpty)
            SliverCoverGrid(
              items: [for (final (i, album) in tailAlbums.indexed) rankedAlbum(album, i + 4)],
              maxWidth: width,
              top: 12,
            ),
          if (genreItems.isNotEmpty) ...[
            SliverFeedHeading(title: s.byGenre, top: AppSpace.sectionGap),
            SliverGroupedTileGrid(items: genreItems, maxWidth: width),
          ],
        ],
      ],
    );
  }
}
