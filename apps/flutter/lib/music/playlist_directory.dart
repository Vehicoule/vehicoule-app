import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'directory_focus.dart';
import 'media_card.dart';
import 'media_collection.dart';
import 'media_row.dart';
import 'playlist_directory_strings.dart';

/// Presentation mode for the Library playlists directory.
enum PlaylistDirectoryView { grid, list }

/// Resolves the responsive playlist grid column count from [contentWidth] and [textScale].
int resolvePlaylistGridColumns({required double contentWidth, required double textScale}) {
  if (contentWidth <= 0) return 1;
  const gap = AppSpace.shelfCoverGap;
  final clampedScale = textScale.clamp(0.8, 3.0);
  final scaleFactor = clampedScale <= 1.0 ? 1.0 : 1.0 + (clampedScale - 1.0) * 0.6;
  final effectiveWidth = contentWidth / scaleFactor;
  final minTile = clampedScale > 1.5 ? 110.0 : 92.0;
  final maxCols = math.max(1, ((contentWidth + gap) / (minTile + gap)).floor()).clamp(1, 6).toInt();
  return ((effectiveWidth + gap) / 160.0).floor().clamp(1, maxCols).toInt();
}

/// Resolves the square artwork dimension for playlist grid cards.
///
/// Multi-column grids fill each column slot ([tileWidth]). Single-column grids
/// constrain the cover to the vertical space remaining inside [viewportHeight]
/// below [contentStartOffset] so the first playlist's title and track count
/// remain visible above the persistent mini-player without scrolling.
double resolvePlaylistGridCoverSize({
  required int gridColumns,
  required double tileWidth,
  required double viewportHeight,
  required double contentStartOffset,
  required double captionHeight,
  double cardCaptionGap = 8.0,
  double bottomMargin = 12.0,
  double minCoverSize = 96.0,
}) {
  if (gridColumns != 1 || !viewportHeight.isFinite || viewportHeight <= 0) {
    return tileWidth;
  }
  final maxForViewport =
      viewportHeight - contentStartOffset - bottomMargin - cardCaptionGap - captionHeight;
  if (maxForViewport >= tileWidth) return tileWidth;
  final floor = math.min(tileWidth, minCoverSize);
  return maxForViewport.clamp(floor, tileWidth).toDouble();
}

/// Computes the vertical scroll offset that keeps the top-anchored playlist
/// visible when toggling between [PlaylistDirectoryView.grid] and
/// [PlaylistDirectoryView.list].
double computePlaylistViewAnchorOffset({
  required int itemCount,
  required double scrollOffset,
  required double contentStartOffset,
  required double focalViewportY,
  required PlaylistDirectoryView fromView,
  required PlaylistDirectoryView toView,
  required int gridColumns,
  required double gridRowStride,
  required double listRowStride,
}) {
  if (itemCount <= 0 || fromView == toView || scrollOffset <= 0) {
    return math.max(0.0, scrollOffset);
  }
  final rawFocal = scrollOffset + focalViewportY - contentStartOffset;
  if (rawFocal <= 0) return 0.0;

  final int anchorIndex;
  final double rowFraction;
  if (fromView == PlaylistDirectoryView.grid) {
    if (gridColumns <= 0 || gridRowStride <= 0) return math.max(0.0, scrollOffset);
    final maxRow = (itemCount - 1) ~/ gridColumns;
    final row = (rawFocal / gridRowStride).floor().clamp(0, maxRow);
    rowFraction = ((rawFocal - row * gridRowStride) / gridRowStride).clamp(0.0, 1.0);
    anchorIndex = (row * gridColumns).clamp(0, itemCount - 1);
  } else {
    if (listRowStride <= 0) return math.max(0.0, scrollOffset);
    final index = (rawFocal / listRowStride).floor().clamp(0, itemCount - 1);
    rowFraction = ((rawFocal - index * listRowStride) / listRowStride).clamp(0.0, 1.0);
    anchorIndex = index;
  }

  if (toView == PlaylistDirectoryView.list) {
    final target =
        contentStartOffset +
        anchorIndex * listRowStride +
        rowFraction * listRowStride -
        focalViewportY;
    return math.max(0.0, target);
  }
  final targetRow = anchorIndex ~/ math.max(1, gridColumns);
  final target =
      contentStartOffset + targetRow * gridRowStride + rowFraction * gridRowStride - focalViewportY;
  return math.max(0.0, target);
}

class _PlaylistLayoutMetrics {
  const _PlaylistLayoutMetrics({
    required this.gridColumns,
    required this.gridRowStride,
    required this.listRowStride,
  });

  final int gridColumns;
  final double gridRowStride;
  final double listRowStride;
}

/// Library playlists directory with responsive grid/list presentation toggle,
/// bounded lazy pagination, standard playlist fallback artwork, and empty-state
/// creation action.
class PlaylistDirectoryPage extends StatefulWidget {
  const PlaylistDirectoryPage({
    super.key,
    required this.scroll,
    required this.header,
    required this.playlists,
    required this.view,
    required this.onViewChanged,
    required this.onOpenPlaylist,
    required this.onCreate,
    required this.scope,
    required this.busy,
    required this.failed,
    required this.more,
    required this.onLoadMore,
  });

  final ScrollController scroll;
  final double header;
  final List<MusicPlaylist> playlists;
  final PlaylistDirectoryView view;
  final ValueChanged<PlaylistDirectoryView> onViewChanged;
  final ValueChanged<MusicPlaylist> onOpenPlaylist;
  final VoidCallback? onCreate;
  final Object? scope;
  final bool busy;
  final bool failed;
  final bool more;
  final VoidCallback onLoadMore;

  @override
  State<PlaylistDirectoryPage> createState() => _PlaylistDirectoryPageState();
}

class _PlaylistDirectoryPageState extends State<PlaylistDirectoryPage> {
  static const _gridMainAxisSpacing = 16.0;
  static const _gridCrossAxisSpacing = AppSpace.shelfCoverGap;
  static const _cardCaptionGap = 8.0;
  static const _firstCardBottomMargin = 12.0;
  static const _loadMoreExtentThreshold = 300.0;

  final _contentKey = GlobalKey();
  _PlaylistLayoutMetrics? _lastMetrics;

  double _estimateSubpageHeaderHeight(
    BuildContext context, {
    required String title,
    required TextStyle titleStyle,
    required double maxWidth,
    required double gutter,
    required double textScale,
    required bool hasTrailing,
  }) {
    final headingMaxWidth = math.max(48.0, maxWidth - 2 * (gutter + 6));
    final stackTrailing = textScale > 1.3 || maxWidth < 340;
    final effectiveTitleWidth = hasTrailing && !stackTrailing
        ? math.max(48.0, headingMaxWidth - 12.0 - 104.0)
        : headingMaxWidth;
    final double headingHeight;
    if (title.contains(RegExp(r'\s'))) {
      headingHeight = measureText(
        context,
        title,
        titleStyle,
        maxWidth: effectiveTitleWidth,
        maxLines: 2,
      ).height;
    } else {
      final raw = measureText(context, title, titleStyle, maxLines: 1);
      final fitScale = raw.width > effectiveTitleWidth ? effectiveTitleWidth / raw.width : 1.0;
      headingHeight = raw.height * fitScale;
    }
    final bodyHeight = !hasTrailing
        ? headingHeight
        : stackTrailing
        ? headingHeight + 12.0 + 48.0
        : math.max(headingHeight, 48.0);
    return (4.0 + 16.0 + bodyHeight).ceilToDouble();
  }

  double _contentStartOffset() {
    final render = _contentKey.currentContext?.findRenderObject();
    if (render is RenderSliver && render.attached) {
      return render.constraints.precedingScrollExtent;
    }
    return widget.header + 96.0;
  }

  void _switchView(PlaylistDirectoryView next) {
    if (next == widget.view) return;
    final metrics = _lastMetrics;
    double? targetOffset;
    if (metrics != null && widget.scroll.hasClients && widget.playlists.isNotEmpty) {
      targetOffset = computePlaylistViewAnchorOffset(
        itemCount: widget.playlists.length,
        scrollOffset: widget.scroll.offset,
        contentStartOffset: _contentStartOffset(),
        focalViewportY: widget.header + 24.0,
        fromView: widget.view,
        toView: next,
        gridColumns: metrics.gridColumns,
        gridRowStride: metrics.gridRowStride,
        listRowStride: metrics.listRowStride,
      );
    }

    widget.onViewChanged(next);

    if (targetOffset != null) {
      final desired = targetOffset;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.scroll.hasClients) return;
        final pos = widget.scroll.position;
        final clamped = desired.clamp(pos.minScrollExtent, pos.maxScrollExtent);
        if ((pos.pixels - clamped).abs() > 0.5) {
          widget.scroll.jumpTo(clamped);
        }
      });
    }
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        widget.more &&
        !widget.busy &&
        !widget.failed &&
        notification.metrics.extentAfter < _loadMoreExtentThreshold) {
      widget.onLoadMore();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final hasPlaylists = widget.playlists.isNotEmpty;

    final viewToggle = !hasPlaylists
        ? null
        : EdgeActions(
            kind: EdgeKind.card,
            radius: AppRadius.pillCompact,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ExpressiveIconButton(
                  key: const ValueKey('playlist-view-grid'),
                  tooltip: s.libraryPlaylistViewGrid,
                  selected: widget.view == PlaylistDirectoryView.grid,
                  actionIdentity: ('playlist-view', PlaylistDirectoryView.grid, widget.view),
                  size: const Size.square(48),
                  background: widget.view == PlaylistDirectoryView.grid
                      ? colors.primary
                      : colors.surface,
                  foreground: widget.view == PlaylistDirectoryView.grid
                      ? colors.onPrimary
                      : colors.onSurface,
                  icon: const Icon(Icons.grid_view_rounded),
                  onPressed: () => _switchView(PlaylistDirectoryView.grid),
                ),
                const SizedBox(width: AppSpace.chipGap),
                ExpressiveIconButton(
                  key: const ValueKey('playlist-view-list'),
                  tooltip: s.libraryPlaylistViewList,
                  selected: widget.view == PlaylistDirectoryView.list,
                  actionIdentity: ('playlist-view', PlaylistDirectoryView.list, widget.view),
                  size: const Size.square(48),
                  background: widget.view == PlaylistDirectoryView.list
                      ? colors.primary
                      : colors.surface,
                  foreground: widget.view == PlaylistDirectoryView.list
                      ? colors.onPrimary
                      : colors.onSurface,
                  icon: const Icon(Icons.view_list_rounded),
                  onPressed: () => _switchView(PlaylistDirectoryView.list),
                ),
              ],
            ),
          );

    return LayoutBuilder(
      builder: (context, bounds) {
        final gutter = compactGutter(bounds.maxWidth);
        final contentWidth = math.max(0.0, bounds.maxWidth - 2 * gutter);
        final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final gridColumns = resolvePlaylistGridColumns(
          contentWidth: contentWidth,
          textScale: textScale,
        );
        final tileWidth = math.max(
          48.0,
          (contentWidth - (gridColumns - 1) * _gridCrossAxisSpacing) / gridColumns,
        );
        final titleH = measureText(context, 'Ag', text.titleSmall!, maxLines: 1).height;
        final subH = measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height;
        final captionHeight = titleH + 2 + subH;
        final estimatedContentStart =
            widget.header +
            4.0 +
            _estimateSubpageHeaderHeight(
              context,
              title: s.libraryPlaylists,
              titleStyle: text.headlineLarge!,
              maxWidth: bounds.maxWidth,
              gutter: gutter,
              textScale: textScale,
              hasTrailing: hasPlaylists,
            );
        final coverSize = resolvePlaylistGridCoverSize(
          gridColumns: gridColumns,
          tileWidth: tileWidth,
          viewportHeight: bounds.maxHeight,
          contentStartOffset: estimatedContentStart,
          captionHeight: captionHeight,
          cardCaptionGap: _cardCaptionGap,
          bottomMargin: _firstCardBottomMargin,
        );
        final gridMainAxisExtent = (coverSize + _cardCaptionGap + captionHeight).ceilToDouble();

        final listTitleMaxLines = textScale > 1.35 ? 2 : 1;
        final listRowHeight = math.max(
          68.0,
          (16.0 + titleH * listTitleMaxLines + 2 + subH).ceilToDouble(),
        );

        _lastMetrics = _PlaylistLayoutMetrics(
          gridColumns: gridColumns,
          gridRowStride: gridMainAxisExtent + _gridMainAxisSpacing,
          listRowStride: listRowHeight + AppSpace.groupGap,
        );

        return NotificationListener<ScrollNotification>(
          onNotification: _onScrollNotification,
          child: DirectoryFocusScope(
            scroll: widget.scroll,
            header: widget.header,
            child: Feed(
              key: const PageStorageKey(('music', 'library', 'playlists')),
              scroll: widget.scroll,
              header: widget.header,
              top: widget.header + 4,
              slivers: [
                SliverToBoxAdapter(
                  child: SubpageHeaderBar(title: s.libraryPlaylists, trailing: viewToggle),
                ),
                if (hasPlaylists && widget.view == PlaylistDirectoryView.grid)
                  SliverPadding(
                    key: _contentKey,
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    sliver: SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: gridColumns,
                        mainAxisSpacing: _gridMainAxisSpacing,
                        crossAxisSpacing: _gridCrossAxisSpacing,
                        mainAxisExtent: gridMainAxisExtent,
                      ),
                      itemCount: widget.playlists.length,
                      itemBuilder: (context, index) {
                        final playlist = widget.playlists[index];
                        final subtitle = s.trackCount(playlist.count);
                        final card = MediaCard.cover(
                          item: MediaCardItem(
                            key: ValueKey(('playlist-card', playlist.id)),
                            title: playlist.title,
                            subtitle: subtitle,
                            artworkAsset: playlist.artworkAsset,
                            icon: Icons.queue_music_rounded,
                            semanticLabel: '${playlist.title}, $subtitle',
                            onTapHint: s.libraryOpenPlaylist,
                            pressIdentity: (
                              'library-playlist-grid',
                              widget.scope,
                              playlist.id,
                              playlist.version,
                              gridColumns,
                            ),
                            onTap: () => widget.onOpenPlaylist(playlist),
                          ),
                          size: coverSize,
                        );
                        if (gridColumns == 1 && coverSize < tileWidth) {
                          return Align(alignment: Alignment.topCenter, child: card);
                        }
                        return card;
                      },
                    ),
                  )
                else if (hasPlaylists && widget.view == PlaylistDirectoryView.list)
                  SliverPadding(
                    key: _contentKey,
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    sliver: SliverList.builder(
                      itemCount: widget.playlists.length,
                      itemBuilder: (context, index) {
                        final playlist = widget.playlists[index];
                        final subtitle = s.trackCount(playlist.count);
                        final isFirst = index == 0;
                        final isLast = index == widget.playlists.length - 1;
                        return Padding(
                          key: ValueKey(('playlist-list-entry', playlist.id)),
                          padding: EdgeInsets.only(bottom: isLast ? 0 : AppSpace.groupGap),
                          child: TileMediaRow(
                            first: isFirst,
                            last: isLast,
                            tileMinHeight: listRowHeight,
                            titleMaxLines: listTitleMaxLines,
                            item: MediaCardItem(
                              key: ValueKey(('playlist-row', playlist.id)),
                              title: playlist.title,
                              subtitle: subtitle,
                              artworkAsset: playlist.artworkAsset,
                              icon: Icons.queue_music_rounded,
                              semanticLabel: '${playlist.title}, $subtitle',
                              onTapHint: s.libraryOpenPlaylist,
                              pressIdentity: (
                                'library-playlist-list',
                                widget.scope,
                                playlist.id,
                                playlist.version,
                              ),
                              onTap: () => widget.onOpenPlaylist(playlist),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                if (widget.failed || widget.busy || widget.more)
                  FeedInset(
                    top: 16,
                    sliver: SliverToBoxAdapter(
                      child: Center(
                        child: widget.busy
                            ? Semantics(liveRegion: true, child: Text(s.loadingLibrary))
                            : Column(
                                children: [
                                  if (widget.failed)
                                    Semantics(
                                      liveRegion: true,
                                      child: Text(s.libraryPlaylistsFailed),
                                    ),
                                  TextButton(
                                    key: ValueKey(
                                      widget.failed
                                          ? 'playlist-directory-retry'
                                          : 'playlist-directory-more',
                                    ),
                                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                                    onPressed: widget.onLoadMore,
                                    child: Text(widget.failed ? s.retry : s.moreLikes),
                                  ),
                                ],
                              ),
                      ),
                    ),
                  )
                else if (widget.playlists.isEmpty)
                  FeedInset(
                    top: 24,
                    bottom: 24,
                    sliver: SliverToBoxAdapter(
                      child: EdgeTuck(
                        kind: EdgeKind.label,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                s.libraryNoPlaylists,
                                textAlign: TextAlign.center,
                                style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                              ),
                              if (widget.onCreate != null) ...[
                                const SizedBox(height: 16),
                                ExpressivePillButton(
                                  key: const ValueKey('playlist-empty-create'),
                                  onPressed: widget.onCreate,
                                  actionIdentity: ('playlist-empty-create', widget.scope),
                                  minimumSize: const Size(48, 48),
                                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                  background: colors.primary,
                                  foreground: colors.onPrimary,
                                  textStyle: text.labelLarge,
                                  child: Text(s.libraryCreatePlaylist, textAlign: TextAlign.center),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
