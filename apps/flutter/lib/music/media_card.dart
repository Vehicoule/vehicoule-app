import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../strings.dart';

/// Unified media card item used by hero, artwork, grid, and bento cards.
@immutable
final class MediaCardItem {
  const MediaCardItem({
    required this.title,
    this.subtitle,
    required this.artworkAsset,
    required this.pressIdentity,
    required this.onTap,
    this.selected = false,
    this.active = false,
    this.badge,
    this.semanticLabel,
    this.onTapHint,
  });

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
  const MediaCardSemantics({super.key, required this.item, this.onTap, this.onTapHint, this.child});

  final MediaCardItem item;
  final VoidCallback? onTap;
  final String? onTapHint;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final subtitle = item.subtitle;
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;
    final effectiveTap = onTap ?? item.onTap;
    return Semantics(
      button: true,
      enabled: effectiveTap != null,
      selected: item.selected,
      onTapHint: onTapHint ?? item.onTapHint ?? (item.active ? s.pause : s.play),
      label: item.semanticLabel ?? (hasSubtitle ? '${item.title}, $subtitle' : item.title),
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
  if (artworkAsset != null) {
    return Image(
      key: ValueKey(artworkAsset),
      image: Cover.thumbnail(context, artworkAsset, size),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      excludeFromSemantics: true,
    );
  }
  final colors = Theme.of(context).colorScheme;
  return ColoredBox(
    color: colors.surfaceContainerHigh,
    child: Icon(fallbackIcon, color: colors.onSurfaceVariant, size: fallbackIconSize),
  );
}
