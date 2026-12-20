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
import 'favorites_filter_chip.dart';
import 'library_directory_strings.dart';
import 'media_card.dart';
import 'media_collection.dart';

/// User-selected album grid density preference.
enum AlbumGridDensity { comfortable, standard, compact }

/// Resolves the album grid column count from available [contentWidth],
/// [textScale], and preferred [density].
int resolveAlbumGridColumns({
  required double contentWidth,
  required double textScale,
  required AlbumGridDensity density,
}) {
  if (contentWidth <= 0) return 1;
  const gap = AppSpace.shelfCoverGap;
  final clampedScale = textScale.clamp(0.8, 3.0);
  final scaleFactor = clampedScale <= 1.0 ? 1.0 : 1.0 + (clampedScale - 1.0) * 0.6;
  final effectiveWidth = contentWidth / scaleFactor;
  final minTile = clampedScale > 1.5 ? 110.0 : 92.0;
  final maxCols = math.max(1, ((contentWidth + gap) / (minTile + gap)).floor()).clamp(1, 7).toInt();
  final base = ((effectiveWidth + gap) / 160.0).floor().clamp(1, math.min(6, maxCols)).toInt();
  final raw = switch (density) {
    AlbumGridDensity.comfortable => base - 1,
    AlbumGridDensity.standard => base,
    AlbumGridDensity.compact => base + 1,
  };
  return raw.clamp(1, maxCols).toInt();
}

/// Finds the next [AlbumGridDensity] that actually changes the column count in
/// the requested direction (`deltaColumns > 0` for more columns, `< 0` for fewer).
AlbumGridDensity? stepAlbumGridDensity({
  required double contentWidth,
  required double textScale,
  required AlbumGridDensity current,
  required int deltaColumns,
}) {
  if (deltaColumns == 0) return null;
  final currentCols = resolveAlbumGridColumns(
    contentWidth: contentWidth,
    textScale: textScale,
    density: current,
  );
  final order = AlbumGridDensity.values;
  if (deltaColumns > 0) {
    for (var i = current.index + 1; i < order.length; i++) {
      final candidate = order[i];
      if (resolveAlbumGridColumns(
            contentWidth: contentWidth,
            textScale: textScale,
            density: candidate,
          ) >
          currentCols) {
        return candidate;
      }
    }
    return null;
  }
  for (var i = current.index - 1; i >= 0; i--) {
    final candidate = order[i];
    if (resolveAlbumGridColumns(
          contentWidth: contentWidth,
          textScale: textScale,
          density: candidate,
        ) <
        currentCols) {
      return candidate;
    }
  }
  return null;
}

/// Computes the scroll offset that keeps the album in focus anchored when the
/// grid changes from [oldColumns] to [newColumns].
double computeDensityFocusOffset({
  required int itemCount,
  required double scrollOffset,
  required double gridStartOffset,
  required double focalViewportY,
  required double focalViewportX,
  required double gutter,
  required double gap,
  required double mainAxisSpacing,
  required int oldColumns,
  required double oldTileWidth,
  required double oldMainAxisExtent,
  required int newColumns,
  required double newMainAxisExtent,
  int? focusedIndex,
  bool isPinch = false,
}) {
  if (itemCount <= 0 || oldColumns <= 0 || newColumns <= 0) return math.max(0.0, scrollOffset);
  final oldRowStride = oldMainAxisExtent + mainAxisSpacing;
  final newRowStride = newMainAxisExtent + mainAxisSpacing;
  if (oldRowStride <= 0 || newRowStride <= 0) return math.max(0.0, scrollOffset);

  if (focusedIndex != null && focusedIndex >= 0 && focusedIndex < itemCount) {
    final oldRow = focusedIndex ~/ oldColumns;
    final itemTopInViewport = gridStartOffset + oldRow * oldRowStride - scrollOffset;
    final newRow = focusedIndex ~/ newColumns;
    final target = gridStartOffset + newRow * newRowStride - itemTopInViewport;
    return math.max(0.0, target);
  }

  final rawFocalInGrid = scrollOffset + focalViewportY - gridStartOffset;
  if ((!isPinch && scrollOffset <= 0) || (scrollOffset <= 0 && rawFocalInGrid <= 0)) return 0.0;
  final maxOldRow = (itemCount - 1) ~/ oldColumns;
  final focalInGrid = math.max(0.0, rawFocalInGrid);
  final oldRow = (focalInGrid / oldRowStride).floor().clamp(0, maxOldRow);
  final rowFraction = ((focalInGrid - oldRow * oldRowStride) / oldRowStride).clamp(0.0, 1.0);
  final colStride = oldTileWidth + gap;
  final oldCol = colStride > 0
      ? ((focalViewportX - gutter) / colStride).floor().clamp(0, oldColumns - 1)
      : 0;
  final anchorIndex = (oldRow * oldColumns + oldCol).clamp(0, itemCount - 1);
  final newRow = anchorIndex ~/ newColumns;
  final target =
      gridStartOffset + newRow * newRowStride + rowFraction * newRowStride - focalViewportY;
  return math.max(0.0, target);
}

class _AlbumGridMetrics {
  const _AlbumGridMetrics({
    required this.contentWidth,
    required this.gutter,
    required this.textScale,
    required this.columns,
    required this.tileWidth,
    required this.mainAxisExtent,
    required this.captionHeight,
  });

  final double contentWidth;
  final double gutter;
  final double textScale;
  final int columns;
  final double tileWidth;
  final double mainAxisExtent;
  final double captionHeight;
}

/// Adaptive album directory with favorites filter, explicit density controls,
/// and two-finger pinch density adjustment preserving the focused album.
class AlbumDirectoryPage extends StatefulWidget {
  const AlbumDirectoryPage({
    super.key,
    required this.scroll,
    required this.header,
    required this.albums,
    required this.favoritesOnly,
    required this.onFavoritesOnlyChanged,
    required this.density,
    required this.onDensityChanged,
    required this.onOpenAlbum,
    required this.scope,
    required this.busy,
    required this.failed,
    required this.more,
    required this.onLoadMore,
  });

  final ScrollController scroll;
  final double header;
  final List<MusicDestination> albums;
  final bool favoritesOnly;
  final ValueChanged<bool> onFavoritesOnlyChanged;
  final AlbumGridDensity density;
  final ValueChanged<AlbumGridDensity> onDensityChanged;
  final ValueChanged<MusicDestination> onOpenAlbum;
  final Object? scope;
  final bool busy;
  final bool failed;
  final bool more;
  final VoidCallback onLoadMore;

  @override
  State<AlbumDirectoryPage> createState() => _AlbumDirectoryPageState();
}

class _AlbumDirectoryPageState extends State<AlbumDirectoryPage> {
  static const _mainAxisSpacing = 16.0;
  static const _gap = AppSpace.shelfCoverGap;
  static const _pinchZoomInThreshold = 1.28;
  static const _pinchZoomOutThreshold = 0.78;
  static const _loadMoreExtentThreshold = 300.0;

  final _gridKey = GlobalKey();
  final _pointers = <int, Offset>{};
  double? _pinchBaseline;
  bool _pinchActive = false;
  bool _suppressTapUntilRelease = false;
  int? _focusedIndex;
  _AlbumGridMetrics? _lastMetrics;

  double _gridStartOffset() {
    final render = _gridKey.currentContext?.findRenderObject();
    if (render is RenderSliver && render.attached) {
      return render.constraints.precedingScrollExtent;
    }
    return widget.header + 160;
  }

  _AlbumGridMetrics _metricsFor(
    BuildContext context, {
    required double maxWidth,
    required AlbumGridDensity density,
  }) {
    final gutter = compactGutter(maxWidth);
    final contentWidth = math.max(0.0, maxWidth - 2 * gutter);
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final columns = resolveAlbumGridColumns(
      contentWidth: contentWidth,
      textScale: textScale,
      density: density,
    );
    final tileWidth = math.max(48.0, (contentWidth - (columns - 1) * _gap) / columns);
    final text = Theme.of(context).textTheme;
    final titleH = measureText(context, 'Ag', text.titleSmall!, maxLines: 1).height;
    final hasSub = widget.albums.any((a) => a.subtitle?.isNotEmpty ?? false);
    final captionHeight = hasSub
        ? titleH + 2 + measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height
        : titleH;
    final mainAxisExtent = (tileWidth + 8.0 + captionHeight).ceilToDouble();
    return _AlbumGridMetrics(
      contentWidth: contentWidth,
      gutter: gutter,
      textScale: textScale,
      columns: columns,
      tileWidth: tileWidth,
      mainAxisExtent: mainAxisExtent,
      captionHeight: captionHeight,
    );
  }

  void _applyDensityChange(
    AlbumGridDensity next, {
    Offset? pinchFocalLocal,
    bool preferKeyboardFocus = false,
  }) {
    if (next == widget.density) return;
    final metrics = _lastMetrics;
    double? targetOffset;
    if (metrics != null && widget.scroll.hasClients && widget.albums.isNotEmpty) {
      final newColumns = resolveAlbumGridColumns(
        contentWidth: metrics.contentWidth,
        textScale: metrics.textScale,
        density: next,
      );
      if (newColumns != metrics.columns) {
        final newTileWidth = math.max(
          48.0,
          (metrics.contentWidth - (newColumns - 1) * _gap) / newColumns,
        );
        final newMainAxisExtent = (newTileWidth + 8.0 + metrics.captionHeight).ceilToDouble();
        final gridStart = _gridStartOffset();
        final scrollOffset = widget.scroll.offset;
        int? visibleFocused;
        if (preferKeyboardFocus && _focusedIndex != null && _focusedIndex! < widget.albums.length) {
          final row = _focusedIndex! ~/ metrics.columns;
          final stride = metrics.mainAxisExtent + _mainAxisSpacing;
          final top = gridStart + row * stride - scrollOffset;
          final bottom = top + metrics.mainAxisExtent;
          final vpHeight = widget.scroll.position.viewportDimension;
          if (bottom > widget.header && top < vpHeight) {
            visibleFocused = _focusedIndex;
          }
        }
        targetOffset = computeDensityFocusOffset(
          itemCount: widget.albums.length,
          scrollOffset: scrollOffset,
          gridStartOffset: gridStart,
          focalViewportY: pinchFocalLocal?.dy ?? (widget.header + 48.0),
          focalViewportX: pinchFocalLocal?.dx ?? (metrics.gutter + 1.0),
          gutter: metrics.gutter,
          gap: _gap,
          mainAxisSpacing: _mainAxisSpacing,
          oldColumns: metrics.columns,
          oldTileWidth: metrics.tileWidth,
          oldMainAxisExtent: metrics.mainAxisExtent,
          newColumns: newColumns,
          newMainAxisExtent: newMainAxisExtent,
          focusedIndex: visibleFocused,
          isPinch: pinchFocalLocal != null,
        );
      }
    }

    widget.onDensityChanged(next);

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

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      final pts = _pointers.values.toList(growable: false);
      _pinchBaseline = (pts[0] - pts[1]).distance;
      if (!_pinchActive) setState(() => _pinchActive = true);
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length != 2) return;
    final pts = _pointers.values.toList(growable: false);
    final distance = (pts[0] - pts[1]).distance;
    final baseline = _pinchBaseline;
    if (baseline == null || baseline < 12.0) {
      _pinchBaseline = distance;
      return;
    }
    final metrics = _lastMetrics;
    if (metrics == null) return;
    final ratio = distance / baseline;
    final focal = (pts[0] + pts[1]) / 2;
    if (ratio >= _pinchZoomInThreshold) {
      final next = stepAlbumGridDensity(
        contentWidth: metrics.contentWidth,
        textScale: metrics.textScale,
        current: widget.density,
        deltaColumns: -1,
      );
      _pinchBaseline = distance;
      _suppressTapUntilRelease = true;
      if (next != null) _applyDensityChange(next, pinchFocalLocal: focal);
    } else if (ratio <= _pinchZoomOutThreshold) {
      final next = stepAlbumGridDensity(
        contentWidth: metrics.contentWidth,
        textScale: metrics.textScale,
        current: widget.density,
        deltaColumns: 1,
      );
      _pinchBaseline = distance;
      _suppressTapUntilRelease = true;
      if (next != null) _applyDensityChange(next, pinchFocalLocal: focal);
    }
  }

  void _onPointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.length < 2) {
      _pinchBaseline = null;
      if (_pinchActive) setState(() => _pinchActive = false);
    }
    if (_pointers.isEmpty) {
      _suppressTapUntilRelease = false;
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

    return LayoutBuilder(
      builder: (context, bounds) {
        final metrics = _metricsFor(context, maxWidth: bounds.maxWidth, density: widget.density);
        _lastMetrics = metrics;

        final zoomInTarget = stepAlbumGridDensity(
          contentWidth: metrics.contentWidth,
          textScale: metrics.textScale,
          current: widget.density,
          deltaColumns: -1,
        );
        final zoomOutTarget = stepAlbumGridDensity(
          contentWidth: metrics.contentWidth,
          textScale: metrics.textScale,
          current: widget.density,
          deltaColumns: 1,
        );

        final densityControls = EdgeActions(
          kind: EdgeKind.card,
          radius: AppRadius.pillCompact,
          child: Semantics(
            container: true,
            value: s.libraryColumnsLabel(metrics.columns),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ExpressiveIconButton(
                  key: const ValueKey('album-density-zoom-in'),
                  tooltip: s.libraryZoomInGrid,
                  actionIdentity: ('album-zoom-in', widget.density, metrics.columns),
                  size: const Size.square(48),
                  background: colors.surface,
                  foreground: colors.onSurface,
                  icon: const Icon(Icons.zoom_in_rounded),
                  onPressed: zoomInTarget == null
                      ? null
                      : () => _applyDensityChange(zoomInTarget, preferKeyboardFocus: true),
                ),
                const SizedBox(width: AppSpace.chipGap),
                ExpressiveIconButton(
                  key: const ValueKey('album-density-zoom-out'),
                  tooltip: s.libraryZoomOutGrid,
                  actionIdentity: ('album-zoom-out', widget.density, metrics.columns),
                  size: const Size.square(48),
                  background: colors.surface,
                  foreground: colors.onSurface,
                  icon: const Icon(Icons.zoom_out_rounded),
                  onPressed: zoomOutTarget == null
                      ? null
                      : () => _applyDensityChange(zoomOutTarget, preferKeyboardFocus: true),
                ),
              ],
            ),
          ),
        );

        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerEnd,
          onPointerCancel: _onPointerEnd,
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScrollNotification,
            child: FeedViewport(
              height: bounds.maxHeight,
              width: bounds.maxWidth,
              gutter: metrics.gutter,
              header: widget.header,
              scroll: widget.scroll,
              child: DirectoryFocusScope(
                scroll: widget.scroll,
                header: widget.header,
                child: ScrollNotificationObserver(
                  child: CustomScrollView(
                    key: const PageStorageKey(('music', 'library', 'albums')),
                    controller: widget.scroll,
                    physics: _pinchActive ? const NeverScrollableScrollPhysics() : null,
                    slivers: [
                      SliverToBoxAdapter(child: SizedBox(height: widget.header + 4)),
                      SliverToBoxAdapter(
                        child: SubpageHeaderBar(title: s.libraryAlbums, trailing: densityControls),
                      ),
                      FeedInset(
                        bottom: 16,
                        sliver: SliverToBoxAdapter(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FavoritesFilterChip(
                              toggleKey: const ValueKey('album-filter-favorites'),
                              selected: widget.favoritesOnly,
                              actionIdentity: ('album-filter', widget.scope, widget.favoritesOnly),
                              onChanged: widget.onFavoritesOnlyChanged,
                            ),
                          ),
                        ),
                      ),
                      if (widget.albums.isNotEmpty)
                        SliverPadding(
                          key: _gridKey,
                          padding: EdgeInsets.fromLTRB(metrics.gutter, 0, metrics.gutter, 0),
                          sliver: SliverGrid.builder(
                            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: metrics.columns,
                              mainAxisSpacing: _mainAxisSpacing,
                              crossAxisSpacing: _gap,
                              mainAxisExtent: metrics.mainAxisExtent,
                            ),
                            itemCount: widget.albums.length,
                            itemBuilder: (context, index) {
                              final album = widget.albums[index];
                              final subtitle = album.subtitle;
                              final semanticParts = [
                                album.title,
                                if (subtitle != null && subtitle.isNotEmpty) subtitle,
                                if (album.liked) s.libraryFavoriteBadge,
                              ];
                              final card = MediaCard.cover(
                                item: MediaCardItem(
                                  key: ValueKey(('album-card', album.id)),
                                  title: album.title,
                                  subtitle: subtitle,
                                  artworkAsset: album.artworkAsset,
                                  icon: Icons.album_rounded,
                                  semanticLabel: semanticParts.join(', '),
                                  onTapHint: s.libraryOpenAlbum,
                                  pressIdentity: (
                                    'library-album',
                                    widget.scope,
                                    album.id,
                                    widget.density,
                                    metrics.columns,
                                  ),
                                  onTap: () {
                                    if (_suppressTapUntilRelease || _pinchActive) return;
                                    widget.onOpenAlbum(album);
                                  },
                                ),
                                size: metrics.tileWidth,
                              );
                              return Focus(
                                canRequestFocus: false,
                                onFocusChange: (focused) {
                                  if (focused) {
                                    _focusedIndex = index;
                                  } else if (_focusedIndex == index) {
                                    _focusedIndex = null;
                                  }
                                },
                                child: album.liked
                                    ? Stack(
                                        children: [
                                          card,
                                          PositionedDirectional(
                                            top: 8,
                                            end: 8,
                                            child: IgnorePointer(
                                              child: ExcludeSemantics(
                                                child: EdgeTuck(
                                                  kind: EdgeKind.label,
                                                  child: DecoratedBox(
                                                    decoration: ShapeDecoration(
                                                      color: colors.surface.withValues(alpha: 0.90),
                                                      shape: g2Border(
                                                        BorderRadius.circular(AppRadius.badge),
                                                      ),
                                                    ),
                                                    child: Padding(
                                                      padding: const EdgeInsets.all(5),
                                                      child: Icon(
                                                        Icons.favorite_rounded,
                                                        size: 16,
                                                        color: colors.primary,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      )
                                    : card,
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
                                        if (widget.failed) Text(s.libraryAlbumsFailed),
                                        TextButton(
                                          onPressed: widget.onLoadMore,
                                          child: Text(widget.failed ? s.retry : s.moreLikes),
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        )
                      else if (widget.albums.isEmpty)
                        MediaCollection.empty(
                          message: widget.favoritesOnly
                              ? s.libraryNoFavoriteAlbums
                              : s.libraryNoAlbums,
                        ),
                      const SliverToBoxAdapter(child: SizedBox(height: AppSpace.feedBottom)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
