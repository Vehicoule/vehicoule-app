import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'search_controller.dart';
import 'search_models.dart';
import 'search_strings.dart';

/// Monochrome provider attribution badge shown on remote hits and lyric
/// matches. Uses only Zinc/Graphite surface tokens — no hardcoded colors.
class ProviderBadge extends StatelessWidget {
  const ProviderBadge({super.key, required this.providerName});

  final String providerName;

  @override
  Widget build(BuildContext context) {
    final s = SearchStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Semantics(
      label: s.providerBadge(providerName),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.surfaceContainerHigh,
          shape: g2Border(BorderRadius.circular(AppRadius.badge)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            providerName,
            style: text.labelSmall?.copyWith(color: colors.onSurfaceVariant),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

/// One search result row: artwork, title, subtitle, optional explicit tag,
/// provider badge, and a >= 48 dp Save/Saved button for remote hits.
///
/// Local track rows are tappable to play; remote track rows save-and-play on
/// tap while remote albums/artists/playlists open detail, alongside the
/// independent Save/Saved action button.
class SearchHitTile extends StatelessWidget {
  const SearchHitTile({
    super.key,
    required this.hit,
    required this.controller,
    this.onPlayLocal,
    this.onPlayRemote,
    this.onOpenRemote,
    this.onHitSaved,
  });

  final SearchHitItem hit;
  final UnifiedSearchController controller;
  final ValueChanged<SearchHitItem>? onPlayLocal;
  final ValueChanged<SearchHitItem>? onPlayRemote;
  final ValueChanged<SearchHitItem>? onOpenRemote;
  final ValueChanged<String>? onHitSaved;

  static String _formatDuration(int ms) {
    final totalSeconds = ms ~/ 1000;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final s = SearchStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final VoidCallback? onTap = switch ((hit.isLocal, hit.kind)) {
      (true, SearchKind.tracks) when onPlayLocal != null => () => onPlayLocal!(hit),
      (false, SearchKind.tracks) when onPlayRemote != null => () => onPlayRemote!(hit),
      (false, SearchKind.albums || SearchKind.artists || SearchKind.playlists)
          when onOpenRemote != null =>
        () => onOpenRemote!(hit),
      _ => null,
    };
    final tappable = onTap != null;

    final subtitleParts = [
      if (hit.artists.isNotEmpty) hit.artists,
      if (hit.album.isNotEmpty) hit.album,
      if (hit.durationMs != null) _formatDuration(hit.durationMs!),
    ];
    final subtitle = subtitleParts.join(' · ');

    final leading = Cover(asset: hit.artworkAsset, size: 48, radius: AppRadius.thumbInner);

    final titleRow = Row(
      children: [
        Flexible(
          child: ellipsizedText(hit.title, text.titleMedium?.copyWith(color: colors.onSurface)),
        ),
        if (hit.explicit) ...[
          const SizedBox(width: 6),
          Semantics(
            label: s.explicitLabel,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: colors.surfaceContainerHigh,
                shape: g2Border(BorderRadius.circular(AppRadius.badge)),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                child: Text('E', style: text.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
              ),
            ),
          ),
        ],
      ],
    );

    final content = Row(
      children: [
        leading,
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              titleRow,
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 2),
                ellipsizedText(
                  subtitle,
                  text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                  maxLines: 2,
                ),
              ],
              if (!hit.isLocal) ...[
                const SizedBox(height: 6),
                ProviderBadge(providerName: hit.providerName),
              ],
            ],
          ),
        ),
        if (!hit.isLocal) ...[
          const SizedBox(width: 8),
          ValueListenableBuilder<int>(
            valueListenable: controller.saveStateVersion,
            builder: (context, _, _) => _SaveButton(
              hit: hit,
              saving: controller.isSaving(hit),
              saved: controller.isSaved(hit),
              onSave: () async {
                await controller.saveHit(hit);
                final id = controller.savedIdFor(hit);
                if (id != null) onHitSaved?.call(id);
              },
            ),
          ),
        ],
      ],
    );

    final tile = Material(
      key: ValueKey('search-hit-${hit.hitKey}'),
      color: colors.surface,
      shape: g2Border(BorderRadius.circular(AppRadius.card)),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.card),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: content,
        ),
      ),
    );

    return RepaintBoundary(
      child: Semantics(
        container: true,
        button: tappable,
        label: hit.isLocal ? '${hit.title}, $subtitle' : null,
        child: tile,
      ),
    );
  }
}

class _SaveButton extends StatelessWidget {
  const _SaveButton({
    required this.hit,
    required this.saving,
    required this.saved,
    required this.onSave,
  });

  final SearchHitItem hit;
  final bool saving;
  final bool saved;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final s = SearchStrings.of(context);
    final colors = Theme.of(context).colorScheme;

    if (saved) {
      return Semantics(
        key: ValueKey('search-save-${hit.hitKey}'),
        label: s.savedSemantics(hit.title),
        child: ExpressiveIconButton(
          tooltip: s.saved,
          icon: Icon(Icons.check_rounded, size: 22, color: colors.onSecondaryContainer),
          onPressed: null,
          actionIdentity: ('search-save', hit.hitKey, true),
          size: const Size.square(48),
          background: colors.secondaryContainer,
          foreground: colors.onSecondaryContainer,
          disabledBackground: colors.secondaryContainer,
          disabledForeground: colors.onSecondaryContainer,
          restingRadius: AppRadius.pill,
          pressedRadius: AppRadius.pressed,
        ),
      );
    }

    return Semantics(
      key: ValueKey('search-save-${hit.hitKey}'),
      label: s.saveSemantics(hit.title),
      button: true,
      enabled: !saving,
      child: ExpressiveIconButton(
        tooltip: s.save,
        icon: saving
            ? SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2.2, color: colors.onPrimary),
              )
            : Icon(Icons.add_rounded, size: 24, color: colors.onPrimary),
        onPressed: saving ? null : onSave,
        actionIdentity: ('search-save', hit.hitKey, false),
        size: const Size.square(48),
        background: colors.primary,
        foreground: colors.onPrimary,
        disabledBackground: colors.primary.withValues(alpha: 0.5),
        disabledForeground: colors.onPrimary.withValues(alpha: 0.6),
        restingRadius: AppRadius.pill,
        pressedRadius: AppRadius.pressed,
      ),
    );
  }
}

/// A lyrics match row with provider attribution badge.
class SearchLyricTile extends StatelessWidget {
  const SearchLyricTile({super.key, required this.match, this.index});

  final SearchLyricMatch match;
  final int? index;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final subtitleParts = [
      if (match.artists.isNotEmpty) match.artists,
      if (match.album.isNotEmpty) match.album,
    ];
    final subtitle = subtitleParts.join(' · ');
    final keySuffix = index != null ? '#$index' : '';
    return RepaintBoundary(
      child: Semantics(
        container: true,
        label: '${match.title}, $subtitle',
        child: Material(
          key: ValueKey('search-lyric-${match.pluginId}/${match.providerId}$keySuffix'),
          color: colors.surface,
          shape: g2Border(BorderRadius.circular(AppRadius.card)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.lyrics_rounded, size: 32, color: colors.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ellipsizedText(
                        match.title,
                        text.titleMedium?.copyWith(color: colors.onSurface),
                      ),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        ellipsizedText(
                          subtitle,
                          text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                          maxLines: 2,
                        ),
                      ],
                      const SizedBox(height: 6),
                      ProviderBadge(providerName: match.providerName),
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
