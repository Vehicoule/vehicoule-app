import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'track_actions.dart';

/// Unified media card item used by hero, artwork, grid, and bento cards.
@immutable
final class MediaCardItem {
  const MediaCardItem({
    required this.title,
    this.subtitle,
    this.artworkAsset,
    this.key,
    this.icon,
    required this.pressIdentity,
    required this.onTap,
    this.selected = false,
    this.active = false,
    this.badge,
    this.semanticLabel,
    this.onTapHint,
  });

  final Key? key;
  final IconData? icon;
  final String title;
  final String? subtitle;
  final String? artworkAsset;
  final Object pressIdentity;
  final VoidCallback? onTap;
  final bool selected;
  final bool active;
  final String? badge;
  final String? semanticLabel;
  final String? onTapHint;
}

/// Shared semantics for [MediaCardItem] cards: play/pause hint, combined
/// title/subtitle label, selected state, and active "playing" value.
class MediaCardSemantics extends StatelessWidget {
  const MediaCardSemantics({
    super.key,
    required this.item,
    this.onTap,
    this.onTapHint,
    this.playable = true,
    this.child,
  });

  final MediaCardItem item;
  final VoidCallback? onTap;
  final String? onTapHint;
  final bool playable;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final subtitle = item.subtitle;
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;
    final label = item.semanticLabel ?? (hasSubtitle ? '${item.title}, $subtitle' : item.title);
    final badge = item.badge;
    final effectiveTap = onTap ?? item.onTap;
    return Semantics(
      button: true,
      enabled: effectiveTap != null,
      selected: playable || item.selected ? item.selected : null,
      onTapHint:
          onTapHint ?? item.onTapHint ?? (playable ? (item.active ? s.pause : s.play) : null),
      label: badge == null || badge.isEmpty ? label : '$label, $badge',
      value: item.active ? s.playing : null,
      onTap: effectiveTap,
      excludeSemantics: true,
      child: child,
    );
  }
}

/// Asset-keyed artwork thumbnail with a tonal [fallbackIcon] placeholder.
Widget artworkThumbnail(
  BuildContext context, {
  required String? artworkAsset,
  required double size,
  required IconData fallbackIcon,
  double fallbackIconSize = 34,
}) {
  final colors = Theme.of(context).colorScheme;
  final placeholder = ColoredBox(
    color: colors.surfaceContainerHigh,
    child: Icon(fallbackIcon, color: colors.onSurfaceVariant, size: fallbackIconSize),
  );
  final image = artworkAsset == null ? null : Cover.resolveImage(context, artworkAsset, size);
  if (image != null) {
    return Image(
      key: ValueKey(artworkAsset),
      image: image,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (context, error, stackTrace) => placeholder,
    );
  }
  return placeholder;
}

enum MediaCardVariant { cover, artist, feature, icon }

class MediaCard extends StatelessWidget {
  const MediaCard.cover({super.key, required this.item, required this.size, this.showBadge = false})
    : variant = MediaCardVariant.cover,
      isHero = false,
      radius = const BorderRadius.all(Radius.circular(AppRadius.cover));
  const MediaCard.artist({super.key, required this.item, required this.size})
    : variant = MediaCardVariant.artist,
      isHero = false,
      showBadge = false,
      radius = const BorderRadius.all(Radius.circular(AppRadius.card));
  const MediaCard.feature({
    super.key,
    required this.item,
    required this.isHero,
    required double decodeWidth,
    required this.radius,
  }) : variant = MediaCardVariant.feature,
       showBadge = true,
       size = decodeWidth;
  const MediaCard.icon({super.key, required this.item})
    : variant = MediaCardVariant.icon,
      isHero = false,
      showBadge = false,
      size = 40,
      radius = const BorderRadius.all(Radius.circular(18));

  final MediaCardVariant variant;
  final MediaCardItem item;
  final double size;
  final bool isHero, showBadge;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    final shape = g2Border(radius);
    final icon = variant == MediaCardVariant.icon;
    final framed = icon || variant == MediaCardVariant.artist;
    final body = switch (variant) {
      MediaCardVariant.feature => _feature(context),
      MediaCardVariant.icon => _icon(context),
      _ => _portrait(context),
    };
    final feature = variant == MediaCardVariant.feature;
    final interactive = Material(
      key: item.key,
      type: MaterialType.transparency,
      shape: shape,
      child: PressGuard(
        identity: item.pressIdentity,
        child: InkWell(customBorder: shape, onTap: item.onTap, child: feature ? null : body),
      ),
    );
    return EdgeActions(
      kind: EdgeKind.card,
      paintEffects: variant != MediaCardVariant.cover,
      borderRadius: radius,
      radius: radius.topLeft.x,
      child: MediaCardSemantics(
        item: item,
        playable: !icon,
        child: SizedBox(
          width: icon || feature ? null : size,
          // Keep ink above the opaque backdrop of a full-bleed feature.
          child: feature
              ? Stack(fit: StackFit.expand, children: [body, interactive])
              : framed
              ? DecoratedBox(
                  decoration: ShapeDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    shape: shape,
                  ),
                  child: interactive,
                )
              : interactive,
        ),
      ),
    );
  }

  Widget _icon(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final titleStyle = theme.textTheme.titleSmall;
    final badgeDecoration = ShapeDecoration(
      color: colors.surfaceContainerHigh,
      shape: g2Border(BorderRadius.circular(10)),
    );
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        children: [
          SizedBox.square(
            dimension: size,
            child: DecoratedBox(
              decoration: badgeDecoration,
              child: Icon(item.icon ?? Icons.mood_rounded, size: 20, color: colors.onSurface),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: ellipsizedText(item.title, titleStyle, maxLines: 2)),
        ],
      ),
    );
  }

  Widget _portrait(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final artist = variant == MediaCardVariant.artist;
    final diameter = artist ? math.max(32.0, size - 20) : size;
    final subtitle = item.subtitle;
    final badge = showBadge ? item.badge : null;
    final image = Stack(
      fit: StackFit.expand,
      children: [
        artworkThumbnail(
          context,
          artworkAsset: item.artworkAsset,
          size: diameter,
          fallbackIcon: item.icon ?? (artist ? Icons.person_rounded : Icons.album_rounded),
          fallbackIconSize: artist ? 32 : 34,
        ),
        if (item.active) ActiveEqualizer(card: true, centered: true),
        if (badge != null && badge.isNotEmpty) _badge(context, badge),
        if (item.onTap == null) const ColoredBox(color: Colors.black38),
      ],
    );
    final artwork = SizedBox.square(
      dimension: diameter,
      child: artist
          ? DecoratedBox(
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
              child: ClipRRect(borderRadius: BorderRadius.circular(diameter / 2), child: image),
            )
          : EdgeTuck(
              kind: EdgeKind.card,
              radius: AppRadius.cover,
              child: ClipRSuperellipse(borderRadius: radius, child: image),
            ),
    );
    final align = artist ? TextAlign.center : TextAlign.start;
    final axis = artist ? CrossAxisAlignment.center : CrossAxisAlignment.start;
    final caption = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: axis,
      children: [
        ellipsizedText(item.title, text.titleSmall, textAlign: align),
        if (subtitle != null && subtitle.isNotEmpty) ...[
          const SizedBox(height: 2),
          ellipsizedText(subtitle, text.bodyMedium, textAlign: align),
        ],
      ],
    );
    return Padding(
      padding: artist ? const EdgeInsets.fromLTRB(10, 10, 10, 12) : EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: axis,
        children: [
          artwork,
          SizedBox(height: artist ? 10 : 8),
          artist ? caption : EdgeTuck(kind: EdgeKind.label, child: caption),
        ],
      ),
    );
  }

  Widget _badge(BuildContext context, String badge) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final badgeInset = isHero ? 12.0 : 10.0;
    final badgeRadius = variant == MediaCardVariant.cover
        ? 10.0
        : AppRadius.concentric(isHero ? AppRadius.card : AppRadius.badge, badgeInset);
    final badgeBg = isHero ? colors.primary : Colors.black.withValues(alpha: 0.56);
    final badgeFg = isHero ? colors.onPrimary : Colors.white;
    final badgeStyle = (isHero ? text.labelLarge : text.labelSmall)?.copyWith(
      color: badgeFg,
      fontWeight: variant == MediaCardVariant.cover ? text.labelSmall?.fontWeight : FontWeight.w700,
      letterSpacing: variant == MediaCardVariant.cover ? .4 : null,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return PositionedDirectional(
      top: badgeInset,
      start: badgeInset,
      end: badgeInset,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: badgeBg,
            shape: g2Border(BorderRadius.circular(badgeRadius)),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: isHero ? 10 : 8, vertical: isHero ? 4 : 3),
            child: ellipsizedText(badge, badgeStyle),
          ),
        ),
      ),
    );
  }

  Widget _feature(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final badge = item.badge;
    final subtitle = item.subtitle;
    final hasSub = subtitle != null && subtitle.isNotEmpty;

    final colors = Theme.of(context).colorScheme;
    final fallback = item.artworkAsset == null;
    final titleStyle = (isHero ? text.titleLarge! : text.titleMedium!).copyWith(
      color: fallback ? colors.onSurface : Colors.white,
      fontWeight: FontWeight.w600,
    );
    final subStyle = text.bodyMedium!.copyWith(
      color: fallback ? colors.onSurfaceVariant : Colors.white,
    );

    return ClipRSuperellipse(
      borderRadius: radius,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (fallback)
            ColoredBox(
              color: colors.surface,
              child: Align(
                alignment: AlignmentDirectional.topEnd,
                child: Icon(
                  Icons.album_rounded,
                  size: isHero ? 144 : 100,
                  color: colors.onSurface.withValues(alpha: .08),
                ),
              ),
            )
          else
            CoverBackdrop(artworkAsset: item.artworkAsset, decodeWidth: size),
          if (item.active) ActiveEqualizer(card: true),
          if (badge != null && badge.isNotEmpty) _badge(context, badge),
          Padding(
            padding: EdgeInsets.all(isHero ? 16 : 12),
            child: Align(
              alignment: AlignmentDirectional.bottomStart,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ellipsizedText(item.title, titleStyle),
                  if (hasSub) ellipsizedText(subtitle, subStyle),
                ],
              ),
            ),
          ),
          if (item.onTap == null) const ColoredBox(color: Colors.black38),
        ],
      ),
    );
  }
}

MediaCardItem playableMediaCard(
  TrackActions actions,
  Track? track, {
  required Object scope,
  required String title,
  required String? artworkAsset,
  String? subtitle,
  String? badge,
  String? semanticLabel,
}) => MediaCardItem(
  title: title,
  subtitle: subtitle,
  artworkAsset: artworkAsset,
  badge: badge,
  semanticLabel: semanticLabel,
  pressIdentity: track == null
      ? (actions.playbackIdentity, scope)
      : actions.playIdentity(track, scope),
  onTap: track == null ? null : actions.play(track),
  selected: track != null && actions.isSelected(track),
  active: track != null && actions.isActive(track),
);
