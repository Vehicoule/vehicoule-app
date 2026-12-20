import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'local_files_strings.dart';

enum LocalFilesNoticeTone { info, warning, error }

typedef LocalFilesNotice = ({String message, LocalFilesNoticeTone tone});

/// Keeps Local files banners and confirmation cards visibly separated from
/// Graphite's solid top-bar capsules (`colors.surface`) and tonal pills
/// (`colors.surfaceContainerHigh`) while keeping Zinc cards crisp white.
Color localBannerSurface(ColorScheme colors) =>
    colors.brightness == Brightness.dark ? colors.surfaceContainerLow : colors.surface;

/// Live-region status, warning, or error banner rendered inline in Local files
/// and watched folder feeds.
class LocalFilesNoticeBanner extends StatelessWidget {
  const LocalFilesNoticeBanner({
    super.key,
    required this.message,
    required this.tone,
    this.onDismiss,
  });

  final String message;
  final LocalFilesNoticeTone tone;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final isError = tone == LocalFilesNoticeTone.error;
    final isWarning = tone == LocalFilesNoticeTone.warning;
    final accent = isError
        ? colors.error
        : isWarning
        ? colors.primary
        : colors.onSurfaceVariant;
    final icon = isError
        ? Icons.error_outline_rounded
        : isWarning
        ? Icons.folder_off_rounded
        : Icons.check_circle_outline_rounded;

    return Material(
      key: const ValueKey('local-files-notice'),
      color: localBannerSurface(colors),
      shape: g2Border(
        BorderRadius.circular(AppRadius.chip),
        side: BorderSide(
          color: isError
              ? colors.error.withValues(alpha: 0.55)
              : colors.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(icon, size: 20, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  style: text.bodyMedium?.copyWith(
                    color: isError ? colors.error : colors.onSurface,
                  ),
                ),
              ),
            ),
            if (onDismiss != null)
              ExpressiveIconButton(
                key: const ValueKey('local-files-notice-dismiss'),
                tooltip: s.localDismissNotice,
                icon: const Icon(Icons.close_rounded),
                iconSize: 20,
                size: const Size.square(48),
                background: Colors.transparent,
                foreground: colors.onSurfaceVariant,
                onPressed: onDismiss,
              ),
          ],
        ),
      ),
    );
  }
}

/// Inline confirmation card for stopping folder tracking while explicitly
/// reassuring the user that original files and imported copies are retained.
///
/// Automatically scrolls its enclosing [Feed] on open so both Cancel and Stop
/// confirmation actions are immediately visible above the mini-player and
/// below the floating top bar, including on narrow screens at large text sizes.
class LocalFolderStopConfirmPanel extends StatefulWidget {
  const LocalFolderStopConfirmPanel({
    super.key,
    required this.title,
    required this.busy,
    required this.onConfirm,
    required this.onCancel,
  });

  final String title;
  final bool busy;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  @override
  State<LocalFolderStopConfirmPanel> createState() => _LocalFolderStopConfirmPanelState();
}

class _LocalFolderStopConfirmPanelState extends State<LocalFolderStopConfirmPanel> {
  @override
  void initState() {
    super.initState();
    _scheduleReveal();
  }

  @override
  void didUpdateWidget(LocalFolderStopConfirmPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) {
      _scheduleReveal();
    }
  }

  void _scheduleReveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealPanel());
  }

  void _revealPanel() {
    if (!mounted) return;
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(renderObject);
    final scrollable = Scrollable.maybeOf(context);
    if (viewport == null || scrollable == null) return;
    final position = scrollable.position;
    if (!position.hasPixels || !position.hasViewportDimension) return;

    final header = FeedScope.maybeOf(context)?.header ?? 0.0;
    const topPad = 8.0;
    const bottomPad = 12.0;

    final topReveal = viewport.getOffsetToReveal(renderObject, 0.0).offset;
    final bottomReveal = viewport.getOffsetToReveal(renderObject, 1.0).offset;
    final current = position.pixels;

    final minOffsetForBottom = bottomReveal + bottomPad;
    final maxOffsetForTop = topReveal - (header + topPad);

    var target = current;
    if (minOffsetForBottom > maxOffsetForTop) {
      // If the panel exceeds the clear window at extreme text sizes, keep the
      // bottom action buttons completely visible above the mini-player.
      target = minOffsetForBottom;
    } else if (current < minOffsetForBottom) {
      target = minOffsetForBottom;
    } else if (current > maxOffsetForTop) {
      target = maxOffsetForTop;
    } else {
      return;
    }

    target = target.clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - current).abs() < 0.5) return;

    if (AppMotion.isReduced(context)) {
      position.jumpTo(target);
    } else {
      position.animateTo(target, duration: AppMotion.short, curve: AppMotion.shapeCurve);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;

    return Material(
      key: const ValueKey('local-folder-stop-confirm-panel'),
      color: localBannerSurface(colors),
      shape: g2Border(
        BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: colors.error.withValues(alpha: 0.55)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text(s.localStopConfirmTitle, style: text.titleMedium)),
            const SizedBox(height: 6),
            Text(s.localStopConfirmBody(widget.title), style: text.bodyMedium),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  key: const ValueKey('local-folder-stop-cancel'),
                  onPressed: widget.busy ? null : widget.onCancel,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: Text(s.localCancelAction),
                ),
                ExpressivePillButton(
                  key: const ValueKey('local-folder-stop-confirm'),
                  onPressed: widget.busy ? null : widget.onConfirm,
                  actionIdentity: ('local-folder-stop-confirm', widget.title, widget.busy),
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  background: colors.error,
                  foreground: colors.onError,
                  child: Text(widget.busy ? s.localStoppingFolder : s.localStopConfirmAction),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Grouped M3E watched-folder card with concentric G2 corners, clear
/// revoked/failed health badges, and optional inline recovery actions.
class LocalFolderRow extends StatelessWidget {
  const LocalFolderRow({
    super.key,
    required this.folder,
    required this.first,
    required this.last,
    required this.identity,
    required this.actionsDisabled,
    required this.onOpen,
    this.onRegrant,
    this.onRescan,
    this.onStop,
  });

  final LocalFolder folder;
  final bool first;
  final bool last;
  final Object identity;
  final bool actionsDisabled;
  final VoidCallback? onOpen;
  final VoidCallback? onRegrant;
  final VoidCallback? onRescan;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    const inset = 9.0;
    const tight = Radius.circular(AppRadius.thumbInner);
    final wide = Radius.circular(AppRadius.concentric(AppRadius.card, inset));

    final shape = g2Border(
      BorderRadius.only(
        topLeft: first ? outer : inner,
        topRight: first ? outer : inner,
        bottomLeft: last ? outer : inner,
        bottomRight: last ? outer : inner,
      ),
    );
    const tuck = BorderRadius.horizontal(left: outer, right: outer);
    final hasIssue = folder.revoked || folder.failed;
    final thumbRadius = BorderRadius.only(
      topLeft: first ? wide : tight,
      bottomLeft: last && !hasIssue ? wide : tight,
      topRight: tight,
      bottomRight: tight,
    );

    final badgeLabel = folder.revoked
        ? s.localFolderRevokedBadge
        : folder.failed
        ? s.localFolderFailedBadge
        : null;
    final iconData = folder.revoked
        ? Icons.folder_off_rounded
        : folder.failed
        ? Icons.sync_problem_rounded
        : Icons.folder_rounded;
    final iconBg = hasIssue ? colors.errorContainer : colors.surfaceContainerHigh;
    final iconFg = hasIssue ? colors.onErrorContainer : colors.onSurface;
    final countText = s.trackCount(folder.count);
    final semanticLabel = badgeLabel == null
        ? '${folder.title}, $countText'
        : '${folder.title}, $countText, $badgeLabel';

    return EdgeActions(
      kind: EdgeKind.row,
      first: first,
      last: last,
      borderRadius: tuck,
      child: Material(
        key: ValueKey(('local-folder-row', folder.id)),
        color: colors.surface,
        shape: shape,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PressGuard(
              identity: (identity, folder.id, folder.revoked, folder.failed, onOpen != null),
              child: Semantics(
                button: true,
                enabled: onOpen != null,
                label: semanticLabel,
                hint: s.localOpenFolder,
                onTap: onOpen,
                excludeSemantics: true,
                child: InkWell(
                  customBorder: hasIssue
                      ? g2Border(
                          BorderRadius.only(
                            topLeft: first ? outer : inner,
                            topRight: first ? outer : inner,
                          ),
                        )
                      : shape,
                  onTap: onOpen,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 68),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: inset, vertical: inset),
                      child: Row(
                        children: [
                          ClipRSuperellipse(
                            borderRadius: thumbRadius,
                            child: ColoredBox(
                              color: iconBg,
                              child: SizedBox.square(
                                dimension: 50,
                                child: Center(child: Icon(iconData, size: 22, color: iconFg)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 13),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  folder.title,
                                  style: text.titleMedium,
                                  maxLines: scale > 1.35 ? 3 : 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  countText,
                                  style: text.bodyMedium,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (badgeLabel != null) ...[
                                  const SizedBox(height: 4),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        folder.revoked
                                            ? Icons.lock_outline_rounded
                                            : Icons.error_outline_rounded,
                                        size: 14,
                                        color: colors.error,
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          badgeLabel,
                                          style: text.labelLarge?.copyWith(
                                            color: colors.error,
                                            fontSize: 12,
                                          ),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 22,
                            color: colors.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (hasIssue) ...[
              Divider(
                height: 1,
                thickness: 1,
                indent: inset,
                endIndent: inset,
                color: colors.outlineVariant.withValues(alpha: 0.45),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (folder.revoked && onRegrant != null)
                      ExpressivePillButton(
                        key: ValueKey(('local-folder-row-regrant', folder.id)),
                        onPressed: actionsDisabled ? null : onRegrant,
                        actionIdentity: (identity, 'regrant', folder.id, actionsDisabled),
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        background: colors.secondaryContainer,
                        foreground: colors.onSecondaryContainer,
                        restingRadius: AppRadius.pillCompact,
                        pressedRadius: AppRadius.pressed,
                        child: Text(s.localRegrantFolder),
                      ),
                    if (!folder.revoked && folder.failed && onRescan != null)
                      ExpressivePillButton(
                        key: ValueKey(('local-folder-row-rescan', folder.id)),
                        onPressed: actionsDisabled ? null : onRescan,
                        actionIdentity: (identity, 'rescan', folder.id, actionsDisabled),
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        background: colors.secondaryContainer,
                        foreground: colors.onSecondaryContainer,
                        restingRadius: AppRadius.pillCompact,
                        pressedRadius: AppRadius.pressed,
                        child: Text(s.localRescanFolder),
                      ),
                    if (onStop != null)
                      TextButton(
                        key: ValueKey(('local-folder-row-stop', folder.id)),
                        onPressed: actionsDisabled ? null : onStop,
                        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                        child: Text(s.localStopFolder),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Calm status/error row with retry button used in Local files sections.
class LocalFilesRetryRow extends StatelessWidget {
  const LocalFilesRetryRow({
    super.key,
    required this.message,
    required this.retryKey,
    required this.onRetry,
  });

  final String message;
  final Key retryKey;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Material(
      color: localBannerSurface(colors),
      shape: g2Border(
        BorderRadius.circular(AppRadius.chip),
        side: BorderSide(color: colors.error.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(message, style: text.bodyMedium?.copyWith(color: colors.error)),
            ),
            TextButton(
              key: retryKey,
              onPressed: onRetry,
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              child: Text(s.retry),
            ),
          ],
        ),
      ),
    );
  }
}
