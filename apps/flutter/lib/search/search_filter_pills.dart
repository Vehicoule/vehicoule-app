import 'package:material_ui/material_ui.dart';

import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'search_models.dart';
import 'search_strings.dart';

/// Horizontal row of kind filter pills for the Search page.
///
/// Unified (Explore) mode shows all six pills including Lyrics; local-only
/// (Library) mode omits Lyrics. Every pill keeps a >= 48 dp touch target.
class SearchFilterPills extends StatelessWidget {
  const SearchFilterPills({
    super.key,
    required this.selected,
    required this.unified,
    required this.onSelected,
  });

  final SearchKind selected;
  final bool unified;
  final ValueChanged<SearchKind> onSelected;

  static const _localKinds = [
    SearchKind.all,
    SearchKind.tracks,
    SearchKind.albums,
    SearchKind.artists,
    SearchKind.playlists,
  ];

  static const _unifiedKinds = [..._localKinds, SearchKind.lyrics];

  @override
  Widget build(BuildContext context) {
    final s = SearchStrings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final kinds = unified ? _unifiedKinds : _localKinds;
    final gutter = compactGutter(MediaQuery.sizeOf(context).width);
    return SingleChildScrollView(
      key: const ValueKey('search-filter-pills'),
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Row(
        children: [
          for (var i = 0; i < kinds.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpace.chipGap),
            Builder(
              builder: (context) {
                final kind = kinds[i];
                final isSelected = kind == selected;
                final fg = isSelected ? colors.onPrimary : colors.onSurface;
                final bg = isSelected ? colors.primary : colors.surface;
                return ExpressivePillButton(
                  key: ValueKey('search-pill-${kind.name}'),
                  selected: isSelected,
                  onPressed: () => onSelected(kind),
                  actionIdentity: ('search-pill', kind),
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  background: bg,
                  foreground: fg,
                  textStyle: theme.textTheme.labelLarge,
                  restingRadius: AppRadius.pill,
                  pressedRadius: AppRadius.pressed,
                  child: ellipsizedText(s.kindLabel(kind), null),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}
