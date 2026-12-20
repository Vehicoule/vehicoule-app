import 'package:material_ui/material_ui.dart';

import '../music/destination_detail_strings.dart';
import '../music/media_card.dart';
import '../music/media_collection.dart';
import '../music/media_row.dart';
import '../music/track_actions.dart';
import '../strings.dart';
import '../ui/connected_button_group.dart';
import '../ui/feed.dart';
import '../ui/tokens.dart';
import 'explore_feed.dart';
import 'explore_model.dart';
import 'explore_sections.dart';

class ChartsPage extends StatelessWidget {
  const ChartsPage.actions({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.rankedGenres,
    required this.actions,
    required this.onOpenCategory,
    this.onOpenAlbum,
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
  final ValueChanged<String>? onOpenAlbum;
  final ExploreRegion? region;
  final ChartKind? kind;
  final ValueChanged<ExploreRegion>? onRegionChanged;
  final ValueChanged<ChartKind>? onKindChanged;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final view = catalog.forRegion(this.region);
    final region = view.region;
    final kind = this.kind ?? ChartKind.tracks;

    final trackEntries = view.topTracks;
    final albumEntries = view.topAlbums;
    final isEmpty = trackEntries.isEmpty && albumEntries.isEmpty;

    MediaCardItem rankedAlbum(ExploreAlbum album, int rank, {bool podium = false}) {
      final scope = podium
          ? ('charts-podium', kind, region, rank)
          : ('charts-tail-album', region, rank);
      final badge = s.rankLabel(rank);
      final semanticLabel = '${s.rankLabel(rank)}, ${album.title}, ${album.artist}';
      if (onOpenAlbum != null) {
        return MediaCardItem(
          title: album.title,
          subtitle: album.artist,
          artworkAsset: album.artworkAsset,
          badge: badge,
          semanticLabel: semanticLabel,
          onTapHint: s.exploreOpenAlbum,
          pressIdentity: scope,
          onTap: () => onOpenAlbum!(album.id),
        );
      }
      return playableMediaCard(
        actions,
        album.leadTrack,
        scope: scope,
        title: album.title,
        subtitle: album.artist,
        artworkAsset: album.artworkAsset,
        badge: badge,
        semanticLabel: semanticLabel,
      );
    }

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
    final tailTracks = trackEntries.skip(3).toList(growable: false);
    final tailAlbums = albumEntries.skip(3).toList(growable: false);
    final genreCategories = [
      for (final id in rankedGenres)
        if (view.categoriesById[id] case final category? when category.tracks.isNotEmpty) category,
    ].take(6);
    final genreItems = categoryCards(genreCategories, s, region, 'charts-category', onOpenCategory);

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
      slivers: (_) => [
        if (isEmpty)
          MediaCollection.empty(message: s.exploreEmpty)
        else ...[
          FeedInset(
            bottom: 16,
            sliver: SliverToBoxAdapter(
              child: ConnectedButtonGroup(
                selectedIndex: kind.index,
                segments: [
                  for (final option in ChartKind.values)
                    ConnectedButtonSegment(
                      key: ValueKey('charts-kind-${option.name}'),
                      label: option == ChartKind.tracks ? s.topTracks : s.topAlbums,
                      actionIdentity: ('charts-kind', option, kind),
                      onPressed: () => onKindChanged?.call(option),
                    ),
                ],
              ),
            ),
          ),
          if (podiumItems.isNotEmpty)
            SliverToBoxAdapter(
              child: MediaCollection.podium(
                key: ValueKey(('charts-podium', region, kind)),
                items: podiumItems,
              ),
            ),
          if (kind == ChartKind.tracks && tailTracks.isNotEmpty)
            _RankedTrackRows(entries: tailTracks, actions: actions, region: region)
          else if (kind == ChartKind.albums && tailAlbums.isNotEmpty)
            MediaCollection.grid(
              items: [for (final (i, album) in tailAlbums.indexed) rankedAlbum(album, i + 4)],
              top: 12,
            ),
          if (genreItems.isNotEmpty) ...[
            MediaCollection.heading(title: s.byGenre, top: AppSpace.sectionGap),
            MediaCollection.tiles(items: genreItems),
          ],
        ],
      ],
    );
  }
}

class _RankedTrackRows extends StatelessWidget {
  const _RankedTrackRows({required this.entries, required this.actions, required this.region});

  final List<ExploreChartEntry> entries;
  final TrackActions actions;
  final ExploreRegion region;

  @override
  Widget build(BuildContext context) {
    final gutter = FeedScope.of(context).gutter;
    final s = Strings.of(context);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 0),
      sliver: SliverList.builder(
        itemCount: entries.length,
        itemBuilder: (_, i) {
          final entry = entries[i];
          final track = entry.track;
          return Padding(
            key: ValueKey(track.id),
            padding: const EdgeInsets.only(bottom: AppSpace.groupGap),
            child: TrackMediaRow(
              track: track,
              first: i == 0,
              last: i == entries.length - 1,
              selected: actions.isSelected(track),
              active: actions.isActive(track),
              playIdentity: actions.playIdentity(track, ('charts-tail-track', region)),
              onPlay: actions.play(track),
              onFavorite: actions.favorite(track),
              rank: entry.rank,
              rankDelta: entry.delta,
              deltaSemanticLabel: s.rankDeltaLabel(entry.delta),
            ),
          );
        },
      ),
    );
  }
}
