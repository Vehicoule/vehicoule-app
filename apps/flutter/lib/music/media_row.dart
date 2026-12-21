import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'media_card.dart';
import 'track_actions.dart';

/// Track and navigation rows share group geometry, edge tucking and pointer lifetime.
sealed class MediaRow extends StatelessWidget {
  const MediaRow({super.key, required this.first, required this.last, this.column});
  final bool first, last;
  // Null spans the full row. Paired tiles only round the outside corners.
  final int? column;
  double get inset;
  Object get identity;
  Key? get materialKey => null;
  Widget content(BuildContext context, RoundedSuperellipseBorder shape, BorderRadius thumbnail);

  // Only 12 (first, last, column) combinations exist across both subclasses.
  // Cache the resolved geometry so fling materialization does not re-allocate
  // BorderRadius + RoundedSuperellipseBorder per row build.
  static final _shapeCache = <(bool, bool, int?), RoundedSuperellipseBorder>{};
  static final _tuckCache = <int?, BorderRadius>{};
  static final _thumbCache = <(bool, bool, int?, double), BorderRadius>{};

  @override
  Widget build(BuildContext context) {
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final left = column != 1;
    final right = column != 0;
    final shape = _shapeCache.putIfAbsent(
      (first, last, column),
      () => g2Border(
        BorderRadius.only(
          topLeft: first && left ? outer : inner,
          topRight: first && right ? outer : inner,
          bottomLeft: last && left ? outer : inner,
          bottomRight: last && right ? outer : inner,
        ),
      ),
    );
    final tuck = _tuckCache.putIfAbsent(
      column,
      () => BorderRadius.horizontal(left: left ? outer : inner, right: right ? outer : inner),
    );
    final thumb = _thumbCache.putIfAbsent((first, last, column, inset), () {
      const tight = Radius.circular(AppRadius.thumbInner);
      final wide = Radius.circular(AppRadius.concentric(AppRadius.card, inset));
      return BorderRadius.only(
        topLeft: first && left ? wide : tight,
        bottomLeft: last && left ? wide : tight,
        topRight: tight,
        bottomRight: tight,
      );
    });
    return EdgeActions(
      kind: EdgeKind.row,
      first: first,
      last: last,
      borderRadius: tuck,
      child: Material(
        key: materialKey,
        color: Theme.of(context).colorScheme.surface,
        shape: shape,
        child: PressGuard(identity: identity, child: content(context, shape, thumb)),
      ),
    );
  }
}

/// Grouped M3E track row with concentric G2 corners, fixed 32 dp stacked chart
/// rank/delta column, viewport-aware equalizer, [PressGuard], and [FavoriteButton].
class TrackMediaRow extends MediaRow {
  const TrackMediaRow({
    super.key,
    required this.track,
    required super.first,
    required super.last,
    required this.selected,
    required this.active,
    required this.playIdentity,
    required this.onPlay,
    required this.onFavorite,
    this.rank,
    this.rankDelta,
    this.deltaSemanticLabel,
    this.subtitle,
  });

  final Track track;
  final bool selected, active;
  final Object playIdentity;
  final VoidCallback? onPlay, onFavorite;
  final int? rank;
  final int? rankDelta;
  final String? deltaSemanticLabel;
  final String? subtitle;

  // Cancel both recognizers together so a canceled heart cannot trigger playback.
  @override
  Object get identity => (playIdentity, track.liked, onPlay != null, onFavorite != null);

  @override
  double get inset => 9;

  @override
  Widget content(
    BuildContext context,
    RoundedSuperellipseBorder cardShape,
    BorderRadius thumbnail,
  ) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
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
                ActiveEqualizer(),
              ],
            ),
          )
        : Cover(asset: track.artworkAsset, size: 50);

    final cover = ClipRSuperellipse(
      borderRadius: rank == null ? thumbnail : BorderRadius.circular(AppRadius.thumbInner),
      child: coverContent,
    );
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
                      if (rankDelta case final delta?) ...[
                        const SizedBox(height: 2),
                        Semantics(
                          label: deltaSemanticLabel ?? (delta > 0 ? '+$delta' : '$delta'),
                          child: delta > 0
                              ? Icon(Icons.arrow_drop_up_rounded, size: 16, color: colors.primary)
                              : delta < 0
                              ? Icon(Icons.arrow_drop_down_rounded, size: 16, color: colors.outline)
                              : SizedBox.square(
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
    return ListTile(
      shape: cardShape,
      contentPadding: EdgeInsets.symmetric(horizontal: inset),
      selected: selected,
      minTileHeight: 68,
      horizontalTitleGap: 13,
      leading: leading,
      title: Semantics(
        value: active ? s.playing : null,
        child: ellipsizedText(track.title, text.titleMedium),
      ),
      subtitle: ellipsizedText(subtitle ?? track.artist, text.bodyMedium),
      enabled: onPlay != null,
      onTap: onPlay,
      trailing: FavoriteButton(track: track, onPressed: onFavorite),
    );
  }
}

class TileMediaRow extends MediaRow {
  const TileMediaRow({
    super.key,
    required this.item,
    required super.first,
    required super.last,
    super.column,
    required this.tileMinHeight,
    required this.titleMaxLines,
  });
  final MediaCardItem item;
  final double tileMinHeight;
  final int titleMaxLines;
  @override
  Object get identity => item.pressIdentity;
  @override
  Key? get materialKey => item.key;

  @override
  double get inset => 8;

  @override
  Widget content(
    BuildContext context,
    RoundedSuperellipseBorder cardShape,
    BorderRadius thumbnail,
  ) {
    final text = Theme.of(context).textTheme;
    final titleStyle = text.titleSmall;
    final subtitleStyle = text.bodyMedium;
    final Widget thumbContent = SizedBox.square(
      dimension: 46,
      child: artworkThumbnail(
        context,
        artworkAsset: item.artworkAsset,
        size: 46,
        fallbackIcon: item.icon ?? Icons.music_note_rounded,
        fallbackIconSize: 20,
      ),
    );

    final thumb = ClipRSuperellipse(borderRadius: thumbnail, child: thumbContent);
    return Semantics(
      button: true,
      enabled: item.onTap != null,
      label: item.semanticLabel ?? item.title,
      onTap: item.onTap,
      excludeSemantics: true,
      child: InkWell(
        customBorder: cardShape,
        onTap: item.onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: tileMinHeight),
          child: Padding(
            padding: EdgeInsets.all(inset),
            child: Row(
              children: [
                thumb,
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ellipsizedText(item.title, titleStyle, maxLines: titleMaxLines),
                      if (item.subtitle != null && item.subtitle!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        ellipsizedText(item.subtitle!, subtitleStyle),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
