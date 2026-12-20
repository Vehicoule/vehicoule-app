import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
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

/// Presentation mode for the Library artists directory.
enum ArtistDirectoryView { indexed, grid }

/// One alphabetical bucket inside the indexed artist directory.
@immutable
final class ArtistIndexSection {
  const ArtistIndexSection({required this.letter, required this.artists});

  final String letter;
  final List<MusicDestination> artists;
}

/// Maps an artist display name to an uppercase `A`–`Z` index bucket, or `#`.
String artistIndexBucket(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '#';
  final first = String.fromCharCode(trimmed.runes.first).toUpperCase();
  final normalized = switch (first) {
    'À' || 'Á' || 'Â' || 'Ã' || 'Ä' || 'Å' || 'Ā' || 'Ă' || 'Ą' || 'Æ' => 'A',
    'Ç' || 'Ć' || 'Ĉ' || 'Ċ' || 'Č' => 'C',
    'Ď' || 'Đ' => 'D',
    'È' || 'É' || 'Ê' || 'Ë' || 'Ē' || 'Ĕ' || 'Ė' || 'Ę' || 'Ě' => 'E',
    'Ĝ' || 'Ğ' || 'Ġ' || 'Ģ' => 'G',
    'Ĥ' || 'Ħ' => 'H',
    'Ì' || 'Í' || 'Î' || 'Ï' || 'Ĩ' || 'Ī' || 'Ĭ' || 'Į' || 'İ' => 'I',
    'Ĵ' => 'J',
    'Ķ' => 'K',
    'Ĺ' || 'Ļ' || 'Ľ' || 'Ŀ' || 'Ł' => 'L',
    'Ñ' || 'Ń' || 'Ņ' || 'Ň' => 'N',
    'Ò' || 'Ó' || 'Ô' || 'Õ' || 'Ö' || 'Ø' || 'Ō' || 'Ŏ' || 'Ő' || 'Œ' => 'O',
    'Ŕ' || 'Ŗ' || 'Ř' => 'R',
    'Ś' || 'Ŝ' || 'Ş' || 'Š' || 'ẞ' => 'S',
    'Ţ' || 'Ť' || 'Ŧ' => 'T',
    'Ù' || 'Ú' || 'Û' || 'Ü' || 'Ũ' || 'Ū' || 'Ŭ' || 'Ů' || 'Ű' || 'Ų' => 'U',
    'Ŵ' => 'W',
    'Ý' || 'Ŷ' || 'Ÿ' => 'Y',
    'Ź' || 'Ż' || 'Ž' => 'Z',
    _ => first,
  };
  final code = normalized.codeUnitAt(0);
  return code >= 0x41 && code <= 0x5A ? normalized : '#';
}

/// Groups [artists] into alphabetical sections while preserving source ordering.
List<ArtistIndexSection> groupArtistsByIndex(List<MusicDestination> artists) {
  final buckets = <String, List<MusicDestination>>{};
  for (final artist in artists) {
    final letter = artistIndexBucket(artist.title);
    (buckets[letter] ??= <MusicDestination>[]).add(artist);
  }
  return [
    for (final entry in buckets.entries)
      ArtistIndexSection(letter: entry.key, artists: List.unmodifiable(entry.value)),
  ];
}

/// Resolves the responsive portrait grid column count from [contentWidth] and [textScale].
int resolveArtistGridColumns({required double contentWidth, required double textScale}) {
  if (contentWidth <= 0) return 1;
  const gap = AppSpace.shelfArtistGap;
  final clampedScale = textScale.clamp(0.8, 3.0);
  final scaleFactor = clampedScale <= 1.0 ? 1.0 : 1.0 + (clampedScale - 1.0) * 0.6;
  final effectiveWidth = contentWidth / scaleFactor;
  return ((effectiveWidth + gap) / 130.0).floor().clamp(1, 6);
}

/// Indexed artist directory with favorites filter, alphabetical index rail
/// (controlled bucket filter when [artistIndex] and [onBucketChanged] are
/// supplied, or local jump fallback otherwise), and responsive circular
/// portrait grid.
class ArtistDirectoryPage extends StatefulWidget {
  const ArtistDirectoryPage({
    super.key,
    required this.scroll,
    required this.header,
    required this.artists,
    required this.favoritesOnly,
    required this.onFavoritesOnlyChanged,
    required this.view,
    required this.onViewChanged,
    required this.onOpenArtist,
    required this.onToggleFavorite,
    required this.scope,
    required this.busy,
    required this.failed,
    required this.more,
    required this.onLoadMore,
    this.artistIndex,
    this.selectedBucket,
    this.onBucketChanged,
  });

  final ScrollController scroll;
  final double header;
  final List<MusicDestination> artists;
  final bool favoritesOnly;
  final ValueChanged<bool> onFavoritesOnlyChanged;
  final ArtistDirectoryView view;
  final ValueChanged<ArtistDirectoryView> onViewChanged;
  final ValueChanged<MusicDestination> onOpenArtist;
  final void Function(MusicDestination)? onToggleFavorite;
  final Object? scope;
  final bool busy;
  final bool failed;
  final bool more;
  final VoidCallback onLoadMore;
  final List<String>? artistIndex;
  final String? selectedBucket;
  final ValueChanged<String?>? onBucketChanged;

  @override
  State<ArtistDirectoryPage> createState() => _ArtistDirectoryPageState();
}

class _ArtistDirectoryPageState extends State<ArtistDirectoryPage> {
  static const _loadMoreExtentThreshold = 300.0;
  static const _rowMinHeight = 68.0;

  final _listKey = GlobalKey();
  final _sectionKeys = <String, GlobalKey>{};
  Object _indexToken = Object();
  bool _bucketTapDispatched = false;

  static List<String> _normalizeIndex(List<String> raw) {
    if (raw.isEmpty) return const [];
    final seen = <String>{};
    final out = <String>[];
    for (final entry in raw) {
      final bucket = entry.trim();
      if (bucket.isNotEmpty && seen.add(bucket)) {
        out.add(bucket);
      }
    }
    return out;
  }

  bool get _hasControlledIndex => widget.artistIndex != null && widget.onBucketChanged != null;

  @override
  void didUpdateWidget(ArtistDirectoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope != widget.scope ||
        oldWidget.favoritesOnly != widget.favoritesOnly ||
        oldWidget.selectedBucket != widget.selectedBucket ||
        oldWidget.onBucketChanged != widget.onBucketChanged ||
        !listEquals(oldWidget.artistIndex, widget.artistIndex)) {
      _indexToken = Object();
      _bucketTapDispatched = false;
    }
  }

  void _toggleBucket({
    required Object token,
    required Object? expectedScope,
    required bool expectedFavoritesOnly,
    required String bucket,
    required String? expectedSelected,
  }) {
    if (!mounted) return;
    if (!identical(token, _indexToken)) return;
    if (widget.scope != expectedScope || widget.favoritesOnly != expectedFavoritesOnly) return;
    final rawIndex = widget.artistIndex;
    final onBucketChanged = widget.onBucketChanged;
    if (rawIndex == null || onBucketChanged == null) return;
    final buckets = _normalizeIndex(rawIndex);
    if (!buckets.contains(bucket)) return;
    final rawSelected = widget.selectedBucket?.trim();
    final current = rawSelected != null && buckets.contains(rawSelected) ? rawSelected : null;
    if (current != expectedSelected) return;
    if (_bucketTapDispatched) return;
    _bucketTapDispatched = true;
    try {
      onBucketChanged(current == bucket ? null : bucket);
    } finally {
      final binding = WidgetsBinding.instance;
      if (binding.hasScheduledFrame) {
        binding.addPostFrameCallback((_) {
          _bucketTapDispatched = false;
        });
      } else {
        scheduleMicrotask(() {
          _bucketTapDispatched = false;
        });
      }
    }
  }

  GlobalKey _keyFor(String letter) => _sectionKeys.putIfAbsent(letter, GlobalKey.new);

  double _listStartOffset() {
    final render = _listKey.currentContext?.findRenderObject();
    if (render is RenderSliver && render.attached) {
      return render.constraints.precedingScrollExtent;
    }
    return widget.header + 200;
  }

  double? _mountedSectionOffset(String letter) {
    final ctx = _sectionKeys[letter]?.currentContext;
    if (ctx == null || !widget.scroll.hasClients) return null;
    final render = ctx.findRenderObject();
    if (render is! RenderBox || !render.attached) return null;
    final viewport = RenderAbstractViewport.maybeOf(render);
    if (viewport == null) return null;
    final reveal = viewport.getOffsetToReveal(render, 0.0).offset;
    return reveal - widget.header - 8.0;
  }

  void _jumpToSection(
    BuildContext context, {
    required Object? expectedScope,
    required String letter,
    required List<ArtistIndexSection> sections,
    required double headingHeight,
  }) {
    if (!mounted ||
        widget.scope != expectedScope ||
        widget.view != ArtistDirectoryView.indexed ||
        !widget.scroll.hasClients) {
      return;
    }
    final pos = widget.scroll.position;
    final exact = _mountedSectionOffset(letter);
    double target;
    if (exact != null) {
      target = exact;
    } else {
      var offset = _listStartOffset();
      for (var i = 0; i < sections.length; i++) {
        final section = sections[i];
        if (section.letter == letter) break;
        final topPad = i == 0 ? 0.0 : AppSpace.sectionGap;
        offset +=
            topPad +
            headingHeight +
            AppSpace.headingBottom +
            section.artists.length * (_rowMinHeight + AppSpace.groupGap);
      }
      target = offset - widget.header - 8.0;
    }
    final clamped = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (AppMotion.isReduced(context)) {
      widget.scroll.jumpTo(clamped);
    } else {
      widget.scroll.animateTo(clamped, duration: Durations.medium2, curve: Easing.standard);
    }
    if (exact == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            widget.scope != expectedScope ||
            widget.view != ArtistDirectoryView.indexed ||
            !widget.scroll.hasClients) {
          return;
        }
        final refined = _mountedSectionOffset(letter);
        if (refined == null) return;
        final nextPos = widget.scroll.position;
        final refinedClamped = refined.clamp(nextPos.minScrollExtent, nextPos.maxScrollExtent);
        if ((nextPos.pixels - refinedClamped).abs() > 8.0) {
          widget.scroll.jumpTo(refinedClamped);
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
    final sections = widget.view == ArtistDirectoryView.indexed
        ? groupArtistsByIndex(widget.artists)
        : const <ArtistIndexSection>[];
    final controlledIndex = _hasControlledIndex;
    final indexBuckets = controlledIndex ? _normalizeIndex(widget.artistIndex!) : const <String>[];
    final rawSelected = widget.selectedBucket?.trim();
    final activeBucket =
        controlledIndex && rawSelected != null && indexBuckets.contains(rawSelected)
        ? rawSelected
        : null;
    final showIndexRail = controlledIndex
        ? (widget.view == ArtistDirectoryView.indexed && indexBuckets.length >= 2) ||
              activeBucket != null
        : widget.view == ArtistDirectoryView.indexed && sections.length >= 2;
    final indexToken = _indexToken;

    final viewToggle = EdgeActions(
      kind: EdgeKind.card,
      radius: AppRadius.pillCompact,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExpressiveIconButton(
            key: const ValueKey('artist-view-indexed'),
            tooltip: s.libraryArtistViewIndex,
            selected: widget.view == ArtistDirectoryView.indexed,
            actionIdentity: ('artist-view', ArtistDirectoryView.indexed, widget.view),
            size: const Size.square(48),
            background: widget.view == ArtistDirectoryView.indexed
                ? colors.primary
                : colors.surface,
            foreground: widget.view == ArtistDirectoryView.indexed
                ? colors.onPrimary
                : colors.onSurface,
            icon: const Icon(Icons.view_list_rounded),
            onPressed: () {
              if (widget.view != ArtistDirectoryView.indexed) {
                widget.onViewChanged(ArtistDirectoryView.indexed);
              }
            },
          ),
          const SizedBox(width: AppSpace.chipGap),
          ExpressiveIconButton(
            key: const ValueKey('artist-view-grid'),
            tooltip: s.libraryArtistViewGrid,
            selected: widget.view == ArtistDirectoryView.grid,
            actionIdentity: ('artist-view', ArtistDirectoryView.grid, widget.view),
            size: const Size.square(48),
            background: widget.view == ArtistDirectoryView.grid ? colors.primary : colors.surface,
            foreground: widget.view == ArtistDirectoryView.grid
                ? colors.onPrimary
                : colors.onSurface,
            icon: const Icon(Icons.grid_view_rounded),
            onPressed: () {
              if (widget.view != ArtistDirectoryView.grid) {
                widget.onViewChanged(ArtistDirectoryView.grid);
              }
            },
          ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, bounds) {
        final gutter = compactGutter(bounds.maxWidth);
        final contentWidth = math.max(0.0, bounds.maxWidth - 2 * gutter);
        final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final headingHeight = measureText(context, 'A', text.headlineSmall!, maxLines: 1).height;

        final gridColumns = resolveArtistGridColumns(
          contentWidth: contentWidth,
          textScale: textScale,
        );
        const gridGap = AppSpace.shelfArtistGap;
        final gridTileWidth = math.max(
          72.0,
          (contentWidth - (gridColumns - 1) * gridGap) / gridColumns,
        );
        final diameter = math.max(32.0, gridTileWidth - 20.0);
        final titleH = measureText(context, 'Ag', text.titleSmall!, maxLines: 1).height;
        final hasSub = widget.artists.any((a) => a.subtitle?.isNotEmpty ?? false);
        final captionH = hasSub
            ? titleH + 2 + measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height
            : titleH;
        final gridMainAxisExtent = (10.0 + diameter + 10.0 + captionH + 12.0).ceilToDouble();

        final indexEntries = <({String letter, int sectionIndex, int artistIndex})>[
          for (var si = 0; si < sections.length; si++)
            for (var ai = 0; ai < sections[si].artists.length; ai++)
              (letter: sections[si].letter, sectionIndex: si, artistIndex: ai),
        ];

        return NotificationListener<ScrollNotification>(
          onNotification: _onScrollNotification,
          child: DirectoryFocusScope(
            scroll: widget.scroll,
            header: widget.header,
            child: Feed(
              key: const PageStorageKey(('music', 'library', 'artists')),
              scroll: widget.scroll,
              header: widget.header,
              top: widget.header + 4,
              slivers: [
                SliverToBoxAdapter(
                  child: SubpageHeaderBar(title: s.artists, trailing: viewToggle),
                ),
                FeedInset(
                  bottom: 12,
                  sliver: SliverToBoxAdapter(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FavoritesFilterChip(
                        toggleKey: const ValueKey('artist-filter-favorites'),
                        selected: widget.favoritesOnly,
                        actionIdentity: ('artist-filter', widget.scope, widget.favoritesOnly),
                        onChanged: widget.onFavoritesOnlyChanged,
                      ),
                    ),
                  ),
                ),
                if (showIndexRail)
                  SliverPadding(
                    padding: const EdgeInsets.only(bottom: 12),
                    sliver: SliverToBoxAdapter(
                      child: Semantics(
                        container: true,
                        label: s.libraryArtistIndexLabel,
                        child: MediaCollection.chips(
                          listKey: const ValueKey('artist-index-rail'),
                          items: controlledIndex
                              ? [
                                  for (final bucket in indexBuckets)
                                    MediaCardItem(
                                      key: ValueKey(('artist-index', bucket)),
                                      title: bucket,
                                      selected: activeBucket == bucket,
                                      pressIdentity: (
                                        'artist-index',
                                        widget.scope,
                                        widget.favoritesOnly,
                                        bucket,
                                        activeBucket,
                                      ),
                                      onTap: () => _toggleBucket(
                                        token: indexToken,
                                        expectedScope: widget.scope,
                                        expectedFavoritesOnly: widget.favoritesOnly,
                                        bucket: bucket,
                                        expectedSelected: activeBucket,
                                      ),
                                    ),
                                ]
                              : [
                                  for (final section in sections)
                                    MediaCardItem(
                                      key: ValueKey(('artist-index', section.letter)),
                                      title: section.letter,
                                      semanticLabel: s.libraryJumpToSection(section.letter),
                                      pressIdentity: ('artist-index', widget.scope, section.letter),
                                      onTap: () => _jumpToSection(
                                        context,
                                        expectedScope: widget.scope,
                                        letter: section.letter,
                                        sections: sections,
                                        headingHeight: headingHeight,
                                      ),
                                    ),
                                ],
                        ),
                      ),
                    ),
                  ),
                if (widget.artists.isNotEmpty && widget.view == ArtistDirectoryView.indexed)
                  SliverPadding(
                    key: _listKey,
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    sliver: SliverList.builder(
                      itemCount: indexEntries.length,
                      itemBuilder: (context, flatIndex) {
                        final entry = indexEntries[flatIndex];
                        final section = sections[entry.sectionIndex];
                        final artist = section.artists[entry.artistIndex];
                        final first = entry.artistIndex == 0;
                        final last = entry.artistIndex == section.artists.length - 1;
                        final onFav = widget.onToggleFavorite;
                        return Column(
                          key: ValueKey(('artist-entry', artist.id)),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (first)
                              Padding(
                                key: _keyFor(section.letter),
                                padding: EdgeInsets.fromLTRB(
                                  6,
                                  entry.sectionIndex == 0 ? 4 : AppSpace.sectionGap,
                                  6,
                                  AppSpace.headingBottom,
                                ),
                                child: FeedHeadingBox(title: section.letter),
                              ),
                            Padding(
                              padding: const EdgeInsets.only(bottom: AppSpace.groupGap),
                              child: _ArtistDirectoryRow(
                                artist: artist,
                                first: first,
                                last: last,
                                scope: widget.scope,
                                onTap: () => widget.onOpenArtist(artist),
                                onFavorite: onFav == null ? null : () => onFav(artist),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  )
                else if (widget.artists.isNotEmpty && widget.view == ArtistDirectoryView.grid)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    sliver: SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: gridColumns,
                        mainAxisSpacing: AppSpace.shelfArtistGap,
                        crossAxisSpacing: gridGap,
                        mainAxisExtent: gridMainAxisExtent,
                      ),
                      itemCount: widget.artists.length,
                      itemBuilder: (context, index) {
                        final artist = widget.artists[index];
                        final subtitle = artist.subtitle;
                        final semanticParts = [
                          artist.title,
                          if (subtitle != null && subtitle.isNotEmpty) subtitle,
                          if (artist.liked) s.libraryFavoriteBadge,
                        ];
                        final card = MediaCard.artist(
                          item: MediaCardItem(
                            key: ValueKey(('artist-card', artist.id)),
                            title: artist.title,
                            subtitle: subtitle,
                            artworkAsset: artist.artworkAsset,
                            icon: Icons.person_rounded,
                            semanticLabel: semanticParts.join(', '),
                            onTapHint: s.libraryOpenArtist,
                            pressIdentity: ('library-artist-grid', widget.scope, artist.id),
                            onTap: () => widget.onOpenArtist(artist),
                          ),
                          size: gridTileWidth,
                        );
                        if (!artist.liked) return card;
                        return Stack(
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
                                        color: colors.surfaceContainerHigh,
                                        shape: g2Border(BorderRadius.circular(AppRadius.badge)),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.all(5),
                                        child: Icon(
                                          Icons.favorite_rounded,
                                          size: 15,
                                          color: colors.primary,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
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
                                  if (widget.failed) Text(s.libraryArtistsFailed),
                                  TextButton(
                                    onPressed: widget.onLoadMore,
                                    child: Text(widget.failed ? s.retry : s.moreLikes),
                                  ),
                                ],
                              ),
                      ),
                    ),
                  )
                else if (widget.artists.isEmpty)
                  MediaCollection.empty(
                    message: widget.favoritesOnly ? s.libraryNoFavoriteArtists : s.libraryNoArtists,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ArtistDirectoryRow extends StatelessWidget {
  const _ArtistDirectoryRow({
    required this.artist,
    required this.first,
    required this.last,
    required this.scope,
    required this.onTap,
    required this.onFavorite,
  });

  final MusicDestination artist;
  final bool first;
  final bool last;
  final Object? scope;
  final VoidCallback onTap;
  final VoidCallback? onFavorite;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final shape = g2Border(
      BorderRadius.only(
        topLeft: first ? outer : inner,
        topRight: first ? outer : inner,
        bottomLeft: last ? outer : inner,
        bottomRight: last ? outer : inner,
      ),
    );
    const tuck = BorderRadius.horizontal(left: outer, right: outer);

    final portrait = SizedBox.square(
      dimension: 48,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: colors.onSurface.withValues(
              alpha: colors.brightness == Brightness.dark ? .10 : .07,
            ),
            width: .75,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: artworkThumbnail(
            context,
            artworkAsset: artist.artworkAsset,
            size: 48,
            fallbackIcon: Icons.person_rounded,
            fallbackIconSize: 22,
          ),
        ),
      ),
    );

    final subtitle = artist.subtitle;
    return EdgeActions(
      kind: EdgeKind.row,
      first: first,
      last: last,
      borderRadius: tuck,
      child: Material(
        key: ValueKey(('artist-row', artist.id)),
        color: colors.surface,
        shape: shape,
        child: PressGuard(
          identity: ('library-artist-row', scope, artist.id, artist.liked, onFavorite != null),
          child: ListTile(
            shape: shape,
            contentPadding: const EdgeInsets.symmetric(horizontal: 9),
            minTileHeight: 68,
            horizontalTitleGap: 13,
            leading: portrait,
            title: ellipsizedText(artist.title, text.titleMedium),
            subtitle: subtitle != null && subtitle.isNotEmpty
                ? ellipsizedText(subtitle, text.bodyMedium)
                : null,
            onTap: onTap,
            trailing: ExpressiveIconButton(
              key: ValueKey(('artist-row-favorite', artist.id)),
              itemScope: artist.id,
              actionIdentity: ('artist-row-favorite', scope, artist.id, artist.liked),
              tooltip: artist.liked ? s.removeFavorite : s.addFavorite,
              selected: artist.liked,
              onPressed: onFavorite,
              size: const Size.square(48),
              background: Colors.transparent,
              foreground: artist.liked ? colors.primary : colors.onSurfaceVariant,
              icon: const Icon(Icons.favorite_border_rounded),
              selectedIcon: const Icon(Icons.favorite_rounded),
            ),
          ),
        ),
      ),
    );
  }
}
