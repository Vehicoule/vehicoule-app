import 'package:material_ui/material_ui.dart';

import '../music/destination_detail_strings.dart';
import '../music/media_card.dart';
import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../strings.dart';
import 'explore_model.dart';
import 'mood_icons.dart';

Widget exploreTracks(
  List<Track> tracks,
  TrackActions actions, {
  required Object scope,
  required Key storageKey,
  required Key listKey,
  Key? rowsKey,
}) {
  if (tracks.length < 6) {
    return MediaCollection.rows(key: rowsKey, tracks: tracks, actions: actions, scope: scope);
  }
  return SliverToBoxAdapter(
    key: storageKey,
    child: MediaCollection.columns(
      listKey: listKey,
      tracks: tracks,
      actions: actions,
      scope: scope,
      rowsPerColumn: 3,
    ),
  );
}

Widget exploreArtists(
  List<ExploreArtist> artists,
  TrackActions actions,
  Strings s,
  Object Function(String) scope, {
  ValueChanged<String>? onOpenArtist,
}) => SliverToBoxAdapter(
  key: const PageStorageKey('artists'),
  child: MediaCollection.shelf(
    artistCards: true,
    items: [
      for (final artist in artists)
        onOpenArtist != null
            ? MediaCardItem(
                title: artist.name,
                artworkAsset: artist.artworkAsset,
                semanticLabel: artist.name,
                onTapHint: s.exploreOpenArtist,
                pressIdentity: scope(artist.id),
                onTap: () => onOpenArtist(artist.id),
              )
            : playableMediaCard(
                actions,
                artist.leadTrack,
                scope: scope(artist.id),
                title: artist.name,
                artworkAsset: artist.artworkAsset,
                semanticLabel: artist.name,
              ),
    ],
  ),
);

Widget exploreAlbums(
  List<ExploreAlbum> albums,
  TrackActions actions,
  Strings s,
  Object Function(String) scope, {
  ValueChanged<String>? onOpenAlbum,
}) => MediaCollection.grid(
  items: [
    for (final album in albums)
      onOpenAlbum != null
          ? MediaCardItem(
              title: album.title,
              subtitle: s.artistMeta(album.artist, s.albumKindLabel(album.kind.name)),
              artworkAsset: album.artworkAsset,
              onTapHint: s.exploreOpenAlbum,
              pressIdentity: scope(album.id),
              onTap: () => onOpenAlbum(album.id),
            )
          : playableMediaCard(
              actions,
              album.leadTrack,
              scope: scope(album.id),
              title: album.title,
              subtitle: s.artistMeta(album.artist, s.albumKindLabel(album.kind.name)),
              artworkAsset: album.artworkAsset,
            ),
  ],
);

Widget exploreHighlights(
  List<ExploreCurrent> items,
  TrackActions actions,
  Strings s, {
  Key? key,
  required Key carouselKey,
  required Object Function(String) scope,
  ValueChanged<ExploreCurrent>? onOpenCurrent,
}) => SliverToBoxAdapter(
  child: WeightedCardCarousel(
    key: key,
    carouselKey: carouselKey,
    items: [
      for (final item in items)
        if (item.leadTrack == null && onOpenCurrent != null)
          MediaCardItem(
            title: item.title,
            subtitle: item.subtitle,
            artworkAsset: item.artworkAsset,
            badge: s.currentBadgeLabel(item.badge.name),
            onTapHint: s.exploreOpenAlbum,
            pressIdentity: scope(item.id),
            onTap: () => onOpenCurrent(item),
          )
        else
          playableMediaCard(
            actions,
            item.leadTrack,
            scope: scope(item.id),
            title: item.title,
            subtitle: item.subtitle,
            artworkAsset: item.artworkAsset,
            badge: s.currentBadgeLabel(item.badge.name),
          ),
    ],
  ),
);

List<MediaCardItem> categoryCards(
  Iterable<ExploreCategory> categories,
  Strings s,
  ExploreRegion region,
  String prefix,
  ValueChanged<String> open, {
  bool icons = false,
  String? parentId,
}) => [
  for (final category in categories)
    MediaCardItem(
      key: ValueKey('$prefix-${category.id}'),
      title: category.displayTitle(s.categoryLabel),
      artworkAsset: icons ? null : category.artworkAsset,
      icon: icons && category.moodIcon != null ? moodIconData(category.moodIcon!) : null,
      pressIdentity: parentId == null
          ? (prefix, region, category.id)
          : (prefix, parentId, region, category.id),
      onTap: () => open(category.id),
    ),
];
