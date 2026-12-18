import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../home/edge_fade.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'track_actions.dart';

/// Grouped M3E track row with concentric G2 corners, fixed 32 dp stacked chart
/// rank/delta column, viewport-aware equalizer, [PressGuard], and [FavoriteButton].
class TrackRowCard extends StatelessWidget {
  const TrackRowCard({
    super.key,
    required this.track,
    this.header,
    required this.first,
    required this.last,
    required this.selected,
    required this.active,
    required this.playIdentity,
    required this.onPlay,
    required this.onFavorite,
    this.rank,
    this.rankDelta,
  });

  final Track track;
  final double? header;
  final bool first, last;
  final bool selected, active;
  final Object playIdentity;
  final VoidCallback? onPlay, onFavorite;
  final int? rank;
  final int? rankDelta;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;

    final outerThumb = rank == null && (first || last);
    final outerCorner = Radius.circular(AppRadius.concentric(AppRadius.card, 9));
    const innerCorner = Radius.circular(AppRadius.thumbInner);
    final Widget coverContent = active
        ? SizedBox.square(
            dimension: 50,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (track.artworkAsset != null)
                  Cover(asset: track.artworkAsset, size: 50)
                else
                  ColoredBox(color: colors.surfaceContainerHigh),
                ActiveEqualizer(header: effectiveHeader),
              ],
            ),
          )
        : Cover(asset: track.artworkAsset, size: 50);

    final Widget cover = outerThumb
        ? ClipRSuperellipse(
            borderRadius: BorderRadius.only(
              topLeft: first ? outerCorner : innerCorner,
              bottomLeft: last ? outerCorner : innerCorner,
              topRight: innerCorner,
              bottomRight: innerCorner,
            ),
            child: coverContent,
          )
        : (active
              ? clipArtwork(size: 50, radius: AppRadius.thumbInner, child: coverContent)
              : Cover(asset: track.artworkAsset, size: 50, radius: AppRadius.thumbInner));

    final Widget leading = rank == null
        ? cover
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 32),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '$rank',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        style: text.titleMedium?.copyWith(
                          fontSize: 15,
                          height: 1.15,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (rankDelta != null) ...[
                        const SizedBox(height: 2),
                        if (rankDelta! > 0)
                          Icon(Icons.arrow_drop_up_rounded, size: 16, color: colors.primary)
                        else if (rankDelta! < 0)
                          Icon(Icons.arrow_drop_down_rounded, size: 16, color: colors.outline)
                        else
                          SizedBox.square(
                            dimension: 16,
                            child: Center(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.outline,
                                  shape: BoxShape.circle,
                                ),
                                child: const SizedBox.square(dimension: 4),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              cover,
            ],
          );

    final cardShape = g2Border(
      BorderRadius.vertical(
        top: Radius.circular(first ? AppRadius.card : AppRadius.groupInner),
        bottom: Radius.circular(last ? AppRadius.card : AppRadius.groupInner),
      ),
    );
    final card = Material(
      color: colors.surface,
      shape: cardShape,
      child: PressGuard(
        // Cancel both recognizers together: a canceled heart must not
        // leave its parent as the sole winner of the tap.
        identity: (playIdentity, track.liked),
        child: ListTile(
          shape: cardShape,
          contentPadding: const EdgeInsets.symmetric(horizontal: 9),
          selected: selected,
          minTileHeight: 68,
          horizontalTitleGap: 13,
          leading: leading,
          title: Semantics(
            value: active ? s.playing : null,
            child: ellipsizedText(track.title, text.titleMedium),
          ),
          subtitle: ellipsizedText(track.artist, text.bodyMedium),
          enabled: onPlay != null,
          onTap: onPlay,
          trailing: FavoriteButton(track: track, onPressed: onFavorite),
        ),
      ),
    );

    return EdgeActions(
      header: effectiveHeader,
      kind: EdgeKind.row,
      first: first,
      last: last,
      radius: AppRadius.card,
      child: card,
    );
  }
}

/// Shared playback/favorite fields, [TrackActions] binding, and row builder
/// for [SliverTrackRowGroup] and [TrackColumnsCarousel].
abstract class _TrackPlaybackWidget extends StatelessWidget {
  const _TrackPlaybackWidget({
    super.key,
    this.header,
    this.gutter,
    required this.currentId,
    required this.activeId,
    required this.playIdentity,
    required this.play,
    required this.favorite,
  });

  _TrackPlaybackWidget.actions({
    super.key,
    required TrackActions actions,
    Object? scope,
    this.header,
    this.gutter,
  }) : currentId = actions.currentId,
       activeId = actions.activeId,
       playIdentity = ((Track t) => actions.playIdentity(t, scope)),
       play = actions.play,
       favorite = actions.favorite;

  final double? header, gutter;
  final String? currentId, activeId;
  final Object Function(Track) playIdentity;
  final VoidCallback? Function(Track) play, favorite;

  Widget _row({
    required Track track,
    required double header,
    required int index,
    required int count,
    int? rank,
    int? rankDelta,
  }) => TrackRowCard(
    track: track,
    header: header,
    first: index == 0,
    last: index == count - 1,
    selected: track.id == currentId,
    active: activeId == track.id,
    playIdentity: playIdentity(track),
    onPlay: play(track),
    onFavorite: favorite(track),
    rank: rank,
    rankDelta: rankDelta,
  );
}

/// Vertical sliver group of [TrackRowCard] rows separated by [AppSpace.groupGap].
class SliverTrackRowGroup extends _TrackPlaybackWidget {
  const SliverTrackRowGroup({
    super.key,
    required this.tracks,
    super.header,
    super.gutter,
    required super.currentId,
    required super.activeId,
    required super.playIdentity,
    required super.play,
    required super.favorite,
    this.startRank,
    this.rankDeltas,
    this.top = 0,
    this.bottom = 0,
  });

  /// Convenience constructor binding playback/favorite callbacks from [TrackActions].
  SliverTrackRowGroup.actions({
    super.key,
    required this.tracks,
    required super.actions,
    super.scope,
    super.header,
    super.gutter,
    this.startRank,
    this.rankDeltas,
    this.top = 0,
    this.bottom = 0,
  }) : super.actions();

  final List<Track> tracks;
  final int? startRank;
  final List<int>? rankDeltas;
  final double top, bottom;

  @override
  Widget build(BuildContext context) {
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? AppSpace.gutterMax;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        effectiveGutter,
        top,
        effectiveGutter,
        math.max(0.0, bottom - AppSpace.groupGap),
      ),
      sliver: SliverList.builder(
        itemCount: tracks.length,
        itemBuilder: (_, i) {
          final track = tracks[i];
          return Padding(
            key: ValueKey(track.id),
            padding: const EdgeInsets.only(bottom: AppSpace.groupGap),
            child: _row(
              track: track,
              header: effectiveHeader,
              index: i,
              count: tracks.length,
              rank: startRank != null ? startRank! + i : null,
              rankDelta: rankDeltas != null && i < rankDeltas!.length ? rankDeltas![i] : null,
            ),
          );
        },
      ),
    );
  }
}

/// Horizontal snapping carousel of grouped [TrackRowCard] columns with per-row
/// [EdgeActions] and zero duplicate repaint boundaries.
class TrackColumnsCarousel extends _TrackPlaybackWidget {
  const TrackColumnsCarousel({
    super.key,
    required this.tracks,
    super.header,
    super.gutter,
    required this.maxWidth,
    required super.currentId,
    required super.activeId,
    required super.playIdentity,
    required super.play,
    required super.favorite,
    this.rowsPerColumn = 3,
    this.listKey,
  });

  /// Convenience constructor binding playback/favorite callbacks from [TrackActions].
  TrackColumnsCarousel.actions({
    super.key,
    required this.tracks,
    required super.actions,
    super.scope,
    super.header,
    super.gutter,
    required this.maxWidth,
    this.rowsPerColumn = 3,
    this.listKey,
  }) : super.actions();

  final List<Track> tracks;
  final double maxWidth;
  final int rowsPerColumn;
  final Key? listKey;

  @override
  Widget build(BuildContext context) {
    if (tracks.isEmpty) return const SizedBox.shrink();
    final effectiveHeader = header ?? FeedViewport.headerOf(context) ?? 0.0;
    final effectiveGutter = gutter ?? FeedViewport.gutterOf(context) ?? compactGutter(maxWidth);
    final stepSize = math.max(1, rowsPerColumn);
    final columns = <List<Track>>[
      for (var i = 0; i < tracks.length; i += stepSize)
        tracks.sublist(i, math.min(i + stepSize, tracks.length)),
    ];

    Widget row(List<Track> column, int i) => Padding(
      key: ValueKey(column[i].id),
      padding: EdgeInsets.only(bottom: i == column.length - 1 ? 0 : AppSpace.groupGap),
      child: _row(track: column[i], header: effectiveHeader, index: i, count: column.length),
    );

    if (columns.length == 1) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: effectiveGutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [for (var i = 0; i < columns.first.length; i++) row(columns.first, i)],
        ),
      );
    }

    final text = Theme.of(context).textTheme;
    final titleHeight = measureText(context, 'Ag', text.titleMedium!, maxLines: 1).height;
    final subtitleHeight = measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height;
    final rowHeight = math.max(68.0, (titleHeight + subtitleHeight + 24.0).ceilToDouble());
    final maxRows = columns.first.length;
    final carouselHeight = maxRows * rowHeight + (maxRows - 1) * AppSpace.groupGap;

    final available = math.max(0.0, maxWidth - 2 * effectiveGutter);
    final columnWidth = math.min(available, math.max(200.0, available * 0.88));
    const gap = 10.0;

    return SizedBox(
      height: carouselHeight,
      child: ListView.separated(
        key: listKey,
        scrollDirection: Axis.horizontal,
        physics: StepSnapPhysics(step: columnWidth + gap),
        padding: EdgeInsets.symmetric(horizontal: effectiveGutter),
        itemCount: columns.length,
        separatorBuilder: (_, _) => const SizedBox(width: gap),
        itemBuilder: (_, colIndex) {
          final column = columns[colIndex];
          return SizedBox(
            width: columnWidth,
            child: Align(
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [for (var i = 0; i < column.length; i++) row(column, i)],
              ),
            ),
          );
        },
      ),
    );
  }
}
