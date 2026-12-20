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

/// Level-1 Local files screen separating watched folders from individual
/// private imports without a merged "All" filter.
class LocalFilesPage extends StatelessWidget {
  const LocalFilesPage({
    super.key,
    required this.scroll,
    required this.header,
    required this.folders,
    required this.foldersBusy,
    required this.foldersFailed,
    required this.foldersMore,
    required this.onLoadMoreFolders,
    required this.onRetryFolders,
    required this.onOpenFolder,
    required this.onTrackFolder,
    required this.onRegrantFolder,
    required this.onRescanFolder,
    required this.onRequestStopFolder,
    required this.confirmStopFolderId,
    required this.onConfirmStopFolder,
    required this.onCancelStopFolder,
    required this.individualTracks,
    required this.individualBusy,
    required this.individualFailed,
    required this.individualMore,
    required this.onLoadMoreIndividual,
    required this.onRetryIndividual,
    required this.onImportAudio,
    required this.individualActions,
    required this.actionBusy,
    required this.stoppingBusy,
    required this.scope,
    this.notice,
    this.onDismissNotice,
  });

  static const _loadMoreExtentThreshold = 300.0;

  final ScrollController scroll;
  final double header;

  final List<LocalFolder> folders;
  final bool foldersBusy;
  final bool foldersFailed;
  final bool foldersMore;
  final VoidCallback onLoadMoreFolders;
  final VoidCallback onRetryFolders;
  final ValueChanged<LocalFolder> onOpenFolder;

  final VoidCallback? onTrackFolder;
  final VoidCallback? onRegrantFolder;
  final ValueChanged<LocalFolder>? onRescanFolder;
  final ValueChanged<LocalFolder>? onRequestStopFolder;
  final String? confirmStopFolderId;
  final ValueChanged<LocalFolder>? onConfirmStopFolder;
  final VoidCallback? onCancelStopFolder;

  final List<Track> individualTracks;
  final bool individualBusy;
  final bool individualFailed;
  final bool individualMore;
  final VoidCallback onLoadMoreIndividual;
  final VoidCallback onRetryIndividual;
  final VoidCallback? onImportAudio;
  final TrackActions individualActions;

  final bool actionBusy;
  final bool stoppingBusy;
  final Object? scope;
  final LocalFilesNotice? notice;
  final VoidCallback? onDismissNotice;

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        individualMore &&
        !individualBusy &&
        !individualFailed &&
        notification.metrics.extentAfter < _loadMoreExtentThreshold) {
      onLoadMoreIndividual();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;

    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: Feed(
        key: const PageStorageKey(('music', 'library', 'local-files')),
        scroll: scroll,
        header: header,
        top: header + 4,
        slivers: [
          SliverToBoxAdapter(child: SubpageHeaderBar(title: s.libraryLocalFiles)),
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
          MediaCollection.heading(title: s.localWatchedFolders, top: 4),
          if (folders.isNotEmpty)
            FeedInset(
              sliver: SliverList.builder(
                itemCount: folders.length,
                itemBuilder: (_, index) {
                  final folder = folders[index];
                  final confirming = confirmStopFolderId == folder.id;
                  return Padding(
                    key: ValueKey(('local-folder-slot', folder.id)),
                    padding: EdgeInsets.only(
                      bottom: index == folders.length - 1 ? 0 : AppSpace.groupGap,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        LocalFolderRow(
                          folder: folder,
                          first: index == 0,
                          last: index == folders.length - 1 && !confirming,
                          identity: (scope, 'folder-row'),
                          actionsDisabled: actionBusy,
                          onOpen: () => onOpenFolder(folder),
                          onRegrant: onRegrantFolder,
                          onRescan: onRescanFolder == null ? null : () => onRescanFolder!(folder),
                          onStop: onRequestStopFolder == null
                              ? null
                              : () => onRequestStopFolder!(folder),
                        ),
                        if (confirming) ...[
                          const SizedBox(height: 8),
                          LocalFolderStopConfirmPanel(
                            title: folder.title,
                            busy: stoppingBusy,
                            onConfirm: () => onConfirmStopFolder?.call(folder),
                            onCancel: () => onCancelStopFolder?.call(),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          if (foldersFailed)
            FeedInset(
              top: folders.isEmpty ? 0 : 12,
              sliver: SliverToBoxAdapter(
                child: LocalFilesRetryRow(
                  message: s.localFoldersFailed,
                  retryKey: const ValueKey('local-folders-retry'),
                  onRetry: onRetryFolders,
                ),
              ),
            )
          else if (foldersBusy)
            FeedInset(
              top: folders.isEmpty ? 4 : 12,
              sliver: SliverToBoxAdapter(
                child: Semantics(
                  liveRegion: true,
                  child: Text(s.localFoldersLoading, style: text.bodyMedium),
                ),
              ),
            )
          else if (folders.isEmpty)
            FeedInset(
              sliver: SliverToBoxAdapter(
                child: Material(
                  color: colors.surface,
                  shape: g2Border(BorderRadius.circular(AppRadius.card)),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.localNoWatchedFolders, style: text.bodyMedium),
                        const SizedBox(height: 12),
                        ExpressivePillButton(
                          key: const ValueKey('local-files-empty-track-folder'),
                          onPressed: actionBusy ? null : onTrackFolder,
                          actionIdentity: ('local-files-empty-track-folder', scope, actionBusy),
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                          background: colors.primary,
                          foreground: colors.onPrimary,
                          restingRadius: AppRadius.pillCompact,
                          pressedRadius: AppRadius.pressed,
                          child: Text(s.localTrackFolder),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else if (foldersMore)
            FeedInset(
              top: 12,
              sliver: SliverToBoxAdapter(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('local-folders-more'),
                    onPressed: onLoadMoreFolders,
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    child: Text(s.localMoreFolders),
                  ),
                ),
              ),
            ),
          MediaCollection.heading(title: s.localIndividualImports, top: AppSpace.sectionGap),
          if (individualTracks.isNotEmpty)
            MediaCollection.rows(
              tracks: individualTracks,
              scope: (scope, 'individual'),
              actions: individualActions,
            ),
          if (individualFailed)
            FeedInset(
              top: individualTracks.isEmpty ? 0 : 12,
              sliver: SliverToBoxAdapter(
                child: LocalFilesRetryRow(
                  message: s.localIndividualFailed,
                  retryKey: const ValueKey('local-individual-retry'),
                  onRetry: onRetryIndividual,
                ),
              ),
            )
          else if (individualBusy)
            FeedInset(
              top: individualTracks.isEmpty ? 4 : 12,
              sliver: SliverToBoxAdapter(
                child: Semantics(
                  liveRegion: true,
                  child: Text(s.localIndividualLoading, style: text.bodyMedium),
                ),
              ),
            )
          else if (individualTracks.isEmpty)
            FeedInset(
              sliver: SliverToBoxAdapter(
                child: Material(
                  color: colors.surface,
                  shape: g2Border(BorderRadius.circular(AppRadius.card)),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.localNoIndividualImports, style: text.bodyMedium),
                        const SizedBox(height: 12),
                        ExpressivePillButton(
                          key: const ValueKey('local-files-empty-import-audio'),
                          onPressed: actionBusy ? null : onImportAudio,
                          actionIdentity: ('local-files-empty-import-audio', scope, actionBusy),
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                          background: colors.surfaceContainerHigh,
                          foreground: colors.onSurface,
                          restingRadius: AppRadius.pillCompact,
                          pressedRadius: AppRadius.pressed,
                          child: Text(s.chooseAudio),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else if (individualMore)
            FeedInset(
              top: 12,
              sliver: SliverToBoxAdapter(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('local-individual-more'),
                    onPressed: onLoadMoreIndividual,
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    child: Text(s.localMoreTracks),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
