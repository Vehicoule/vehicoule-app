import 'package:material_ui/material_ui.dart';

import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'library_directory_strings.dart';

/// Compact single-toggle chip for filtering Library directories to favorites.
class FavoritesFilterChip extends StatelessWidget {
  const FavoritesFilterChip({
    super.key,
    required this.toggleKey,
    required this.selected,
    required this.actionIdentity,
    required this.onChanged,
  });

  final Key toggleKey;
  final bool selected;
  final Object actionIdentity;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fg = selected ? colors.onPrimary : colors.onSurface;
    final bg = selected ? colors.primary : colors.surface;
    final iconColor = selected ? colors.onPrimary : colors.onSurfaceVariant;
    final onChanged = this.onChanged;

    final toggle = MergeSemantics(
      child: ExpressivePillButton(
        key: toggleKey,
        selected: selected,
        onPressed: onChanged == null ? null : () => onChanged(!selected),
        actionIdentity: actionIdentity,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        background: bg,
        foreground: fg,
        disabledBackground: bg.withValues(alpha: 0.5),
        disabledForeground: fg.withValues(alpha: 0.38),
        textStyle: theme.textTheme.labelLarge,
        restingRadius: AppRadius.chip,
        pressedRadius: AppRadius.pressedTight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              size: 18,
              color: iconColor,
            ),
            const SizedBox(width: 8),
            Flexible(child: ellipsizedText(s.libraryFavoritesFilter, null)),
          ],
        ),
      ),
    );

    if (FeedScope.maybeOf(context) == null) return toggle;
    return EdgeActions(kind: EdgeKind.card, radius: AppRadius.chip, child: toggle);
  }
}
