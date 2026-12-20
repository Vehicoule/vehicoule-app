import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'downloads_strings.dart';

enum DownloadsNoticeTone { info, warning, error }

typedef DownloadsNotice = ({String message, DownloadsNoticeTone tone});

/// Defense-in-depth playability check: only completed Music entries explicitly
/// verified as playable by Rust can be played or favorited from Downloads.
bool isPlayableMusicCopy(OfflineEntry entry) =>
    entry.universe == OfflineUniverse.music &&
    entry.status == OfflineStatus.completed &&
    entry.playable;

/// Keeps Downloads banners and confirmation cards visibly separated from
/// Graphite's solid top-bar capsules (`colors.surface`) and tonal pills
/// (`colors.surfaceContainerHigh`) while keeping Zinc cards crisp white.
Color downloadsBannerSurface(ColorScheme colors) =>
    colors.brightness == Brightness.dark ? colors.surfaceContainerLow : colors.surface;

IconData _universeIcon(OfflineUniverse universe) => switch (universe) {
  OfflineUniverse.music => Icons.music_note_rounded,
  OfflineUniverse.video => Icons.movie_rounded,
  OfflineUniverse.books => Icons.menu_book_rounded,
};

/// Compact monochrome pill labeling an item's universe (Music, Video, Books).
class _UniversePill extends StatelessWidget {
  const _UniversePill({required this.universe});

  final OfflineUniverse universe;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.surfaceContainerHigh,
        shape: g2Border(BorderRadius.circular(AppRadius.badge)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_universeIcon(universe), size: 13, color: colors.onSurfaceVariant),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                s.downloadsUniverse(universe),
                style: text.labelLarge?.copyWith(fontSize: 12, color: colors.onSurface),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 50x50 cover thumbnail with universe-appropriate fallback and optional
/// viewport-aware playing equalizer overlay (playable Music only).
class _DownloadCover extends StatelessWidget {
  const _DownloadCover({required this.entry, required this.borderRadius, this.active = false});

  final OfflineEntry entry;
  final BorderRadius borderRadius;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final artwork = entry.item.artworkAsset;
    final Widget base = artwork != null
        ? Cover(asset: artwork, size: 50)
        : ColoredBox(
            color: colors.surfaceContainerHigh,
            child: SizedBox.square(
              dimension: 50,
              child: Center(
                child: Icon(
                  _universeIcon(entry.universe),
                  size: 22,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          );

    final Widget content = active
        ? SizedBox.square(
            dimension: 50,
            child: Stack(fit: StackFit.expand, children: [base, const ActiveEqualizer()]),
          )
        : base;

    return ClipRSuperellipse(borderRadius: borderRadius, child: content);
  }
}

/// Live-region status, warning, or error banner rendered inline in Downloads.
class DownloadsNoticeBanner extends StatelessWidget {
  const DownloadsNoticeBanner({
    super.key,
    required this.message,
    required this.tone,
    this.onDismiss,
  });

  final String message;
  final DownloadsNoticeTone tone;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final isError = tone == DownloadsNoticeTone.error;
    final isWarning = tone == DownloadsNoticeTone.warning;
    final accent = isError
        ? colors.error
        : isWarning
        ? colors.primary
        : colors.onSurfaceVariant;
    final icon = isError
        ? Icons.error_outline_rounded
        : isWarning
        ? Icons.info_outline_rounded
        : Icons.check_circle_outline_rounded;

    return Material(
      key: const ValueKey('downloads-notice'),
      color: downloadsBannerSurface(colors),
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
                key: const ValueKey('downloads-notice-dismiss'),
                tooltip: s.downloadsDismissNotice,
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

/// Calm status/error row with retry button used in Downloads sections.
class DownloadsRetryRow extends StatelessWidget {
  const DownloadsRetryRow({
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
      color: downloadsBannerSurface(colors),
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

/// Collapsible header for the Transfers section placed above Offline copies.
class DownloadsTransfersHeader extends StatelessWidget {
  const DownloadsTransfersHeader({
    super.key,
    required this.count,
    required this.hasMore,
    required this.expanded,
    required this.onToggle,
    required this.identity,
  });

  final int count;
  final bool hasMore;
  final bool expanded;
  final VoidCallback onToggle;
  final Object identity;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final summary = count > 0 ? s.downloadsTransfersSummary(count, hasMore: hasMore) : null;
    final badge = count > 0 ? s.downloadsTransfersBadge(count, hasMore: hasMore) : null;
    final actionHint = expanded ? s.downloadsHideTransfers : s.downloadsShowTransfers;
    final semanticLabel = summary == null
        ? s.downloadsTransfers
        : '${s.downloadsTransfers}, $summary';

    return EdgeActions(
      kind: EdgeKind.label,
      child: PressGuard(
        identity: (identity, 'transfers-toggle', expanded),
        child: Semantics(
          button: true,
          expanded: expanded,
          label: semanticLabel,
          hint: actionHint,
          onTap: onToggle,
          excludeSemantics: true,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey('downloads-transfers-toggle'),
              customBorder: g2Border(BorderRadius.circular(AppRadius.chip)),
              onTap: onToggle,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              s.downloadsTransfers,
                              style: text.titleLarge,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (badge != null)
                              ConstrainedBox(
                                constraints: const BoxConstraints(minWidth: 24),
                                child: DecoratedBox(
                                  key: const ValueKey('downloads-transfers-badge'),
                                  decoration: ShapeDecoration(
                                    color: colors.surfaceContainerHigh,
                                    shape: g2Border(BorderRadius.circular(AppRadius.badge)),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    child: Text(
                                      badge,
                                      textAlign: TextAlign.center,
                                      style: text.labelLarge?.copyWith(
                                        fontSize: 12,
                                        color: colors.onSurfaceVariant,
                                        fontFeatures: const [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                        size: 24,
                        color: colors.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Inline confirmation card for removing an offline copy or inactive transfer
/// record, showing actual reclaimable bytes and reassuring that the saved
/// media item remains in the library.
class DownloadsRemoveConfirmPanel extends StatefulWidget {
  const DownloadsRemoveConfirmPanel({
    super.key,
    required this.entry,
    required this.busy,
    required this.scope,
    required this.onConfirm,
    required this.onCancel,
  });

  final OfflineEntry entry;
  final bool busy;
  final Object? scope;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  @override
  State<DownloadsRemoveConfirmPanel> createState() => _DownloadsRemoveConfirmPanelState();
}

class _DownloadsRemoveConfirmPanelState extends State<DownloadsRemoveConfirmPanel> {
  @override
  void initState() {
    super.initState();
    _scheduleReveal();
  }

  @override
  void didUpdateWidget(DownloadsRemoveConfirmPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id || oldWidget.entry.version != widget.entry.version) {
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
    final isCopy = widget.entry.status == OfflineStatus.completed;

    return Material(
      key: const ValueKey('downloads-remove-confirm-panel'),
      color: downloadsBannerSurface(colors),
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
            Semantics(
              header: true,
              child: Text(s.downloadsRemoveConfirmTitle(isCopy: isCopy), style: text.titleMedium),
            ),
            const SizedBox(height: 6),
            Text(
              s.downloadsRemoveConfirmBody(
                widget.entry.item.title,
                widget.entry.reclaimableBytes,
                isCopy: isCopy,
              ),
              style: text.bodyMedium,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                PressGuard(
                  identity: (
                    'downloads-remove-cancel',
                    widget.scope,
                    widget.entry.id,
                    widget.entry.version,
                    widget.busy,
                  ),
                  child: TextButton(
                    key: const ValueKey('downloads-remove-cancel'),
                    onPressed: widget.busy ? null : widget.onCancel,
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    child: Text(s.downloadsKeep),
                  ),
                ),
                ExpressivePillButton(
                  key: const ValueKey('downloads-remove-confirm'),
                  onPressed: widget.busy ? null : widget.onConfirm,
                  actionIdentity: (
                    'downloads-remove-confirm',
                    widget.scope,
                    widget.entry.id,
                    widget.entry.version,
                    widget.entry.reclaimableBytes,
                    widget.busy,
                  ),
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  background: colors.error,
                  foreground: colors.onError,
                  child: Text(widget.busy ? s.downloadsRemoving : s.downloadsRemove),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Zero-ticker determinate progress bar for active transfers with known total bytes.
class _StaticProgressBar extends StatelessWidget {
  const _StaticProgressBar({required this.fraction});

  final double fraction;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final clamped = fraction.clamp(0.0, 1.0);
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        height: 4,
        child: ColoredBox(
          color: colors.surfaceContainerHigh,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FractionallySizedBox(
              widthFactor: clamped,
              heightFactor: 1,
              child: ColoredBox(color: colors.primary),
            ),
          ),
        ),
      ),
    );
  }
}

/// Grouped M3E transfer card showing status, universe label, determinate
/// progress (when total bytes are known), and strictly permitted actions
/// (Cancel, Retry, Remove). Never exposes Play or Like.
class DownloadsTransferRow extends StatelessWidget {
  const DownloadsTransferRow({
    super.key,
    required this.entry,
    required this.first,
    required this.last,
    required this.identity,
    required this.cancelDisabled,
    required this.retryDisabled,
    required this.removeDisabled,
    required this.cancelling,
    required this.retrying,
    this.onCancel,
    this.onRetry,
    this.onRemove,
  });

  final OfflineEntry entry;
  final bool first;
  final bool last;
  final Object identity;
  final bool cancelDisabled;
  final bool retryDisabled;
  final bool removeDisabled;
  final bool cancelling;
  final bool retrying;
  final VoidCallback? onCancel;
  final VoidCallback? onRetry;
  final VoidCallback? onRemove;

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

    final hasActions =
        (entry.canCancel && onCancel != null) ||
        (entry.canRetry && onRetry != null) ||
        (entry.canRemove && onRemove != null);

    final shape = g2Border(
      BorderRadius.only(
        topLeft: first ? outer : inner,
        topRight: first ? outer : inner,
        bottomLeft: last ? outer : inner,
        bottomRight: last ? outer : inner,
      ),
    );
    const tuck = BorderRadius.horizontal(left: outer, right: outer);
    final thumbRadius = BorderRadius.only(
      topLeft: first ? wide : tight,
      bottomLeft: tight,
      topRight: tight,
      bottomRight: tight,
    );

    final isCompletedUnavailable = entry.status == OfflineStatus.completed;
    final isFailed = entry.status == OfflineStatus.failed;
    final isErrorStatus = isFailed || isCompletedUnavailable;
    final statusLabel = isCompletedUnavailable
        ? s.downloadsTransferUnavailable
        : s.downloadsStatus(entry.status);
    final progressLabel = isCompletedUnavailable
        ? null
        : s.downloadsProgressLabel(entry.downloadedBytes, entry.totalBytes);
    final total = entry.totalBytes;
    final showDeterminateBar =
        (entry.status == OfflineStatus.downloading || entry.status == OfflineStatus.queued) &&
        total != null &&
        total > 0;
    final fraction = showDeterminateBar ? entry.downloadedBytes / total : 0.0;

    return EdgeActions(
      kind: EdgeKind.row,
      first: first,
      last: last,
      borderRadius: tuck,
      child: Material(
        key: ValueKey(('downloads-transfer-row', entry.id)),
        color: colors.surface,
        shape: shape,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(inset),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _DownloadCover(entry: entry, borderRadius: thumbRadius),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.item.title,
                          style: text.titleMedium,
                          maxLines: scale > 1.35 ? 3 : 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (entry.item.artist.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            entry.item.artist,
                            style: text.bodyMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _UniversePill(universe: entry.universe),
                            Text(
                              statusLabel,
                              style: text.labelLarge?.copyWith(
                                fontSize: 12,
                                color: isErrorStatus ? colors.error : colors.onSurfaceVariant,
                              ),
                            ),
                            if (progressLabel != null)
                              Text(
                                progressLabel,
                                style: text.bodyMedium?.copyWith(
                                  fontSize: 12,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                          ],
                        ),
                        if (isCompletedUnavailable) ...[
                          const SizedBox(height: 4),
                          Text(
                            s.downloadsUnavailableCopyHint,
                            style: text.bodyMedium?.copyWith(fontSize: 12, color: colors.error),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        if (showDeterminateBar) ...[
                          const SizedBox(height: 8),
                          _StaticProgressBar(fraction: fraction),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (hasActions) ...[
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
                    if (entry.canCancel && onCancel != null)
                      ExpressivePillButton(
                        key: ValueKey(('downloads-cancel', entry.id)),
                        onPressed: cancelDisabled ? null : onCancel,
                        actionIdentity: (
                          identity,
                          'cancel',
                          entry.id,
                          entry.version,
                          entry.canCancel,
                          cancelDisabled,
                        ),
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        background: colors.secondaryContainer,
                        foreground: colors.onSecondaryContainer,
                        restingRadius: AppRadius.pillCompact,
                        pressedRadius: AppRadius.pressed,
                        child: Text(cancelling ? s.downloadsCancelling : s.downloadsCancel),
                      ),
                    if (entry.canRetry && onRetry != null)
                      ExpressivePillButton(
                        key: ValueKey(('downloads-retry', entry.id)),
                        onPressed: retryDisabled ? null : onRetry,
                        actionIdentity: (
                          identity,
                          'retry',
                          entry.id,
                          entry.version,
                          entry.canRetry,
                          retryDisabled,
                        ),
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        background: colors.primary,
                        foreground: colors.onPrimary,
                        restingRadius: AppRadius.pillCompact,
                        pressedRadius: AppRadius.pressed,
                        child: Text(retrying ? s.downloadsRetrying : s.downloadsRetry),
                      ),
                    if (entry.canRemove && onRemove != null)
                      PressGuard(
                        identity: (
                          identity,
                          'remove',
                          entry.id,
                          entry.version,
                          entry.canRemove,
                          removeDisabled,
                        ),
                        child: TextButton(
                          key: ValueKey(('downloads-remove', entry.id)),
                          onPressed: removeDisabled ? null : onRemove,
                          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                          child: Text(s.downloadsRemove),
                        ),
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

/// Grouped M3E verified offline copy card across all universes.
///
/// Only completed Music entries with `playable == true` expose tap-to-play,
/// active equalizer, and favorite controls. Video, Books, and unverified/missing
/// entries never render as playable.
class DownloadsCopyRow extends StatelessWidget {
  const DownloadsCopyRow({
    super.key,
    required this.entry,
    required this.stampedTrack,
    required this.first,
    required this.last,
    required this.selected,
    required this.active,
    required this.identity,
    required this.playIdentity,
    required this.actionsDisabled,
    this.onPlay,
    this.onFavorite,
    this.onRemove,
  });

  final OfflineEntry entry;
  final Track stampedTrack;
  final bool first;
  final bool last;
  final bool selected;
  final bool active;
  final Object identity;
  final Object playIdentity;
  final bool actionsDisabled;
  final VoidCallback? onPlay;
  final VoidCallback? onFavorite;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final contentWidth = FeedScope.maybeOf(context)?.contentWidth ?? 400.0;

    final playableMusic = isPlayableMusicCopy(entry);
    final effectivePlay = playableMusic ? onPlay : null;
    final effectiveFavorite = playableMusic ? onFavorite : null;
    final showRemove = entry.canRemove && onRemove != null;
    final stackActions = scale > 1.35 || contentWidth < 340;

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
    final hasFooterActions = stackActions && (playableMusic || showRemove);
    final thumbRadius = BorderRadius.only(
      topLeft: first ? wide : tight,
      bottomLeft: tight,
      topRight: tight,
      bottomRight: tight,
    );

    final sizeLabel = entry.reclaimableBytes > 0
        ? s.downloadsFormatBytes(entry.reclaimableBytes)
        : null;
    final isUnavailableCopy =
        !playableMusic && (entry.universe == OfflineUniverse.music || entry.reclaimableBytes <= 0);
    final nonPlayableHint = playableMusic
        ? null
        : isUnavailableCopy
        ? s.downloadsUnavailableCopyHint
        : s.downloadsNonMusicHint(entry.universe);

    final Widget? favoriteWidget = playableMusic
        ? FavoriteButton(
            key: ValueKey(('downloads-favorite', entry.id)),
            track: stampedTrack,
            onPressed: effectiveFavorite,
            actionIdentity: (
              identity,
              'favorite',
              entry.id,
              entry.version,
              stampedTrack.liked,
              effectiveFavorite != null,
            ),
          )
        : null;

    final Widget? removeWidget = showRemove
        ? ExpressiveIconButton(
            key: ValueKey(('downloads-remove', entry.id)),
            tooltip: s.downloadsRemove,
            icon: const Icon(Icons.delete_outline_rounded),
            iconSize: 22,
            size: const Size.square(48),
            background: Colors.transparent,
            foreground: colors.onSurfaceVariant,
            actionIdentity: (
              identity,
              'remove',
              entry.id,
              entry.version,
              entry.canRemove,
              actionsDisabled,
            ),
            onPressed: actionsDisabled ? null : onRemove,
          )
        : null;

    final metadataColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          value: playableMusic && active ? s.playing : null,
          child: Text(
            entry.item.title,
            style: text.titleMedium?.copyWith(
              color: selected && playableMusic ? colors.primary : colors.onSurface,
            ),
            maxLines: scale > 1.35 ? 3 : 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (entry.item.artist.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            entry.item.artist,
            style: text.bodyMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const SizedBox(height: 5),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _UniversePill(universe: entry.universe),
            if (sizeLabel != null)
              Text(
                sizeLabel,
                style: text.bodyMedium?.copyWith(
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        if (nonPlayableHint != null && nonPlayableHint.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            nonPlayableHint,
            style: text.bodyMedium?.copyWith(
              fontSize: 12,
              color: isUnavailableCopy ? colors.error : colors.onSurfaceVariant,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ],
    );

    final mainContent = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 68),
      child: Padding(
        padding: const EdgeInsets.all(inset),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _DownloadCover(
              entry: entry,
              borderRadius: thumbRadius,
              active: playableMusic && active,
            ),
            const SizedBox(width: 13),
            Expanded(child: metadataColumn),
          ],
        ),
      ),
    );

    final Widget interactiveBody = playableMusic
        ? PressGuard(
            identity: (playIdentity, entry.id, entry.version, playableMusic, effectivePlay != null),
            child: Semantics(
              button: true,
              enabled: effectivePlay != null,
              label: [
                entry.item.title,
                if (entry.item.artist.isNotEmpty) entry.item.artist,
                s.downloadsUniverse(entry.universe),
                ?sizeLabel,
                if (active) s.playing,
              ].join(', '),
              hint: s.play,
              onTap: effectivePlay,
              excludeSemantics: true,
              child: InkWell(
                key: ValueKey(('downloads-copy-play', entry.id)),
                customBorder: hasFooterActions
                    ? g2Border(
                        BorderRadius.only(
                          topLeft: first ? outer : inner,
                          topRight: first ? outer : inner,
                        ),
                      )
                    : shape,
                onTap: effectivePlay,
                child: mainContent,
              ),
            ),
          )
        : Semantics(container: true, child: mainContent);

    return EdgeActions(
      kind: EdgeKind.row,
      first: first,
      last: last,
      borderRadius: tuck,
      child: Material(
        key: ValueKey(('downloads-copy-row', entry.id)),
        color: colors.surface,
        shape: shape,
        child: hasFooterActions
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  interactiveBody,
                  Divider(
                    height: 1,
                    thickness: 1,
                    indent: inset,
                    endIndent: inset,
                    color: colors.outlineVariant.withValues(alpha: 0.45),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [?favoriteWidget, ?removeWidget],
                    ),
                  ),
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: interactiveBody),
                  if (favoriteWidget != null || removeWidget != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [?favoriteWidget, ?removeWidget],
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
