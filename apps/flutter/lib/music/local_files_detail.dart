import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'local_files_strings.dart';
import 'local_files_widgets.dart';
import 'media_collection.dart';
import 'track_actions.dart';

/// Level-2 detail screen for one watched folder, displaying bounded folder
/// tracks, revoked/failed recovery controls, rescan, and stop-tracking
/// confirmation.
class LocalFolderDetailPage extends StatelessWidget {
  const LocalFolderDetailPage({
    super.key,
    required this.folder,
    required this.scroll,
    required this.header,
    required this.tracks,
    required this.actions,
    required this.scope,
    required this.busy,
    required this.failed,
    required this.more,
    required this.notFound,
    required this.actionBusy,
    required this.rescanning,
    required this.stopping,
    required this.confirmingStop,
    required this.onLoadMore,
    required this.onRetry,
    required this.onRescan,
    required this.onRegrant,
    required this.onRequestStop,
    required this.onConfirmStop,
    required this.onCancelStop,
    this.notice,
    this.onDismissNotice,
  });

  static const _loadMoreExtentThreshold = 300.0;

  final LocalFolder folder;
  final ScrollController scroll;
  final double header;
  final List<Track> tracks;
  final TrackActions actions;
  final Object? scope;

  final bool busy;
  final bool failed;
  final bool more;
  final bool notFound;
  final bool actionBusy;
  final bool rescanning;
  final bool stopping;
  final bool confirmingStop;

  final VoidCallback onLoadMore;
  final VoidCallback onRetry;
  final VoidCallback? onRescan;
  final VoidCallback? onRegrant;
  final VoidCallback? onRequestStop;
  final VoidCallback onConfirmStop;
  final VoidCallback onCancelStop;

  final LocalFilesNotice? notice;
  final VoidCallback? onDismissNotice;

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        more &&
        !busy &&
        !failed &&
        !notFound &&
        notification.metrics.extentAfter < _loadMoreExtentThreshold) {
      onLoadMore();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;

    final countLabel = s.trackCount(folder.count);
    final subtitle = notFound
        ? s.localFolderNotFound
        : folder.revoked
        ? '$countLabel · ${s.localFolderRevokedBadge}'
        : folder.failed
        ? '$countLabel · ${s.localFolderFailedBadge}'
        : countLabel;

    final hasIssue = !notFound && (folder.revoked || folder.failed);

    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: Feed(
        key: PageStorageKey(('music', 'library', 'local-folder', folder.id)),
        scroll: scroll,
        header: header,
        top: header + 4,
        slivers: [
          SliverToBoxAdapter(
            child: SubpageHeaderBar(title: folder.title, subtitle: subtitle),
          ),
          if (hasIssue)
            FeedInset(
              bottom: 12,
              sliver: SliverToBoxAdapter(
                child: Material(
                  key: ValueKey(
                    folder.revoked ? 'local-folder-revoked-banner' : 'local-folder-failed-banner',
                  ),
                  color: localBannerSurface(colors),
                  shape: g2Border(
                    BorderRadius.circular(AppRadius.card),
                    side: BorderSide(color: colors.error.withValues(alpha: 0.55)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Icon(
                              folder.revoked
                                  ? Icons.folder_off_rounded
                                  : Icons.sync_problem_rounded,
                              size: 22,
                              color: colors.error,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Semantics(
                                header: true,
                                child: Text(
                                  folder.revoked
                                      ? s.localFolderRevokedTitle
                                      : s.localFolderFailedTitle,
                                  style: text.titleMedium?.copyWith(color: colors.error),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          folder.revoked ? s.localFolderRevokedBody : s.localFolderFailedBody,
                          style: text.bodyMedium,
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (folder.revoked)
                              ExpressivePillButton(
                                key: const ValueKey('local-folder-regrant'),
                                onPressed: actionBusy ? null : onRegrant,
                                actionIdentity: ('local-folder-regrant', scope, actionBusy),
                                minimumSize: const Size(48, 48),
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                background: colors.primary,
                                foreground: colors.onPrimary,
                                restingRadius: AppRadius.pillCompact,
                                pressedRadius: AppRadius.pressed,
                                child: Text(s.localRegrantFolder),
                              )
                            else
                              ExpressivePillButton(
                                key: const ValueKey('local-folder-rescan'),
                                onPressed: actionBusy ? null : onRescan,
                                actionIdentity: ('local-folder-rescan', scope, actionBusy),
                                minimumSize: const Size(48, 48),
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                background: colors.primary,
                                foreground: colors.onPrimary,
                                restingRadius: AppRadius.pillCompact,
                                pressedRadius: AppRadius.pressed,
                                child: Text(
                                  rescanning ? s.localRescanningFolder : s.localRescanFolder,
                                ),
                              ),
                            TextButton(
                              key: const ValueKey('local-folder-stop'),
                              onPressed: actionBusy ? null : onRequestStop,
                              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                              child: Text(s.localStopFolder),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else if (!notFound)
            FeedInset(
              bottom: 12,
              sliver: SliverToBoxAdapter(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ExpressivePillButton(
                    key: const ValueKey('local-folder-stop'),
                    onPressed: actionBusy ? null : onRequestStop,
                    actionIdentity: ('local-folder-stop', scope, actionBusy),
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    background: localBannerSurface(colors),
                    foreground: colors.onSurface,
                    restingRadius: AppRadius.pillCompact,
                    pressedRadius: AppRadius.pressed,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.folder_off_outlined, size: 18),
                        const SizedBox(width: 8),
                        Flexible(child: Text(s.localStopFolder)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (confirmingStop && !notFound)
            FeedInset(
              bottom: 12,
              sliver: SliverToBoxAdapter(
                child: LocalFolderStopConfirmPanel(
                  title: folder.title,
                  busy: stopping,
                  onConfirm: onConfirmStop,
                  onCancel: onCancelStop,
                ),
              ),
            ),
          if (notice case final currentNotice?)
            FeedInset(
              bottom: 12,
              sliver: SliverToBoxAdapter(
                child: LocalFilesNoticeBanner(
                  message: currentNotice.message,
                  tone: currentNotice.tone,
                  onDismiss: onDismissNotice,
                ),
              ),
            ),
          if (notFound)
            MediaCollection.empty(message: s.localFolderNotFound)
          else ...[
            if (tracks.isNotEmpty)
              MediaCollection.rows(tracks: tracks, scope: scope, actions: actions),
            if (failed)
              FeedInset(
                top: tracks.isEmpty ? 4 : 12,
                sliver: SliverToBoxAdapter(
                  child: LocalFilesRetryRow(
                    message: s.localFolderTracksFailed,
                    retryKey: const ValueKey('local-folder-tracks-retry'),
                    onRetry: onRetry,
                  ),
                ),
              )
            else if (busy)
              FeedInset(
                top: tracks.isEmpty ? 4 : 12,
                sliver: SliverToBoxAdapter(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(s.localFolderTracksLoading, style: text.bodyMedium),
                  ),
                ),
              )
            else if (tracks.isEmpty)
              MediaCollection.empty(message: s.localFolderEmpty)
            else if (more)
              FeedInset(
                top: 12,
                sliver: SliverToBoxAdapter(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      key: const ValueKey('local-folder-tracks-more'),
                      onPressed: onLoadMore,
                      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                      child: Text(s.localMoreTracks),
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
