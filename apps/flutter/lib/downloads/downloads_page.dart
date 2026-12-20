import 'package:material_ui/material_ui.dart';

import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'downloads_strings.dart';
import 'downloads_widgets.dart';

/// Shared Downloads screen across Music, Video, and Books.
///
/// Displays collapsible transfers above verified offline copies with localized
/// universe labels, explicit reclaimable-byte removal confirmation, bounded
/// paging, and distinct loading, failed, and empty states.
class DownloadsPage extends StatelessWidget {
  const DownloadsPage({
    super.key,
    required this.scroll,
    required this.header,
    required this.transfers,
    required this.transfersBusy,
    required this.transfersFailed,
    required this.transfersMore,
    required this.transfersExpanded,
    required this.onToggleTransfers,
    required this.onLoadMoreTransfers,
    required this.onRetryTransfers,
    required this.onCancelTransfer,
    required this.onRetryTransfer,
    required this.copies,
    required this.copiesBusy,
    required this.copiesFailed,
    required this.copiesMore,
    required this.onLoadMoreCopies,
    required this.onRetryCopies,
    required this.actions,
    required this.stampedTrackFor,
    required this.onPlayCopy,
    required this.onFavoriteCopy,
    required this.onRequestRemove,
    required this.confirmRemoveId,
    required this.confirmRemoveVersion,
    required this.onConfirmRemove,
    required this.onCancelRemove,
    required this.cancelDisabled,
    required this.retryDisabled,
    required this.transferRemoveDisabled,
    required this.copyRemoveDisabled,
    required this.cancellingEntryId,
    required this.cancellingEntryVersion,
    required this.retryingEntryId,
    required this.retryingEntryVersion,
    required this.removingEntryId,
    required this.removingEntryVersion,
    required this.scope,
    this.notice,
    this.onDismissNotice,
  });

  static const _loadMoreExtentThreshold = 300.0;

  final ScrollController scroll;
  final double header;

  final List<OfflineEntry> transfers;
  final bool transfersBusy;
  final bool transfersFailed;
  final bool transfersMore;
  final bool transfersExpanded;
  final VoidCallback onToggleTransfers;
  final VoidCallback onLoadMoreTransfers;
  final VoidCallback onRetryTransfers;
  final ValueChanged<OfflineEntry>? onCancelTransfer;
  final ValueChanged<OfflineEntry>? onRetryTransfer;

  final List<OfflineEntry> copies;
  final bool copiesBusy;
  final bool copiesFailed;
  final bool copiesMore;
  final VoidCallback onLoadMoreCopies;
  final VoidCallback onRetryCopies;

  final TrackActions actions;
  final Track Function(OfflineEntry) stampedTrackFor;
  final VoidCallback? Function(OfflineEntry) onPlayCopy;
  final VoidCallback? Function(OfflineEntry) onFavoriteCopy;

  final ValueChanged<OfflineEntry>? onRequestRemove;
  final String? confirmRemoveId;
  final String? confirmRemoveVersion;
  final ValueChanged<OfflineEntry>? onConfirmRemove;
  final VoidCallback onCancelRemove;

  final bool cancelDisabled;
  final bool retryDisabled;
  final bool transferRemoveDisabled;
  final bool copyRemoveDisabled;
  final String? cancellingEntryId;
  final String? cancellingEntryVersion;
  final String? retryingEntryId;
  final String? retryingEntryVersion;
  final String? removingEntryId;
  final String? removingEntryVersion;
  final Object? scope;
  final DownloadsNotice? notice;
  final VoidCallback? onDismissNotice;

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        copiesMore &&
        !copiesBusy &&
        !copiesFailed &&
        notification.metrics.extentAfter < _loadMoreExtentThreshold) {
      onLoadMoreCopies();
    }
    return false;
  }

  bool _isConfirming(OfflineEntry entry) =>
      confirmRemoveId != null &&
      confirmRemoveId == entry.id &&
      confirmRemoveVersion == entry.version &&
      entry.canRemove;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final text = Theme.of(context).textTheme;

    final bothInitialLoading =
        transfers.isEmpty &&
        copies.isEmpty &&
        transfersBusy &&
        copiesBusy &&
        !transfersFailed &&
        !copiesFailed;
    final bothEmpty =
        transfers.isEmpty &&
        copies.isEmpty &&
        !transfersBusy &&
        !copiesBusy &&
        !transfersFailed &&
        !copiesFailed;
    final showTransfersSection =
        !bothInitialLoading &&
        !bothEmpty &&
        (transfers.isNotEmpty || transfersFailed || transfersBusy);

    return LayoutBuilder(
      builder: (context, bounds) {
        final gutter = compactGutter(bounds.maxWidth);
        return Column(
          children: [
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScrollNotification,
                child: Feed(
                  key: const PageStorageKey(('shared', 'downloads')),
                  scroll: scroll,
                  header: header,
                  top: header + 4,
                  slivers: [
                    SliverToBoxAdapter(child: SubpageHeaderBar(title: s.downloadsTitle)),
                    if (bothInitialLoading)
                      FeedInset(
                        top: 4,
                        sliver: SliverToBoxAdapter(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(s.downloadsLoading, style: text.bodyMedium),
                          ),
                        ),
                      )
                    else if (bothEmpty)
                      MediaCollection.empty(message: s.downloadsEmpty)
                    else ...[
                      if (showTransfersSection) ...[
                        FeedInset(
                          top: 4,
                          bottom: AppSpace.headingBottom,
                          sliver: SliverToBoxAdapter(
                            child: DownloadsTransfersHeader(
                              count: transfers.length,
                              hasMore: transfersMore,
                              expanded: transfersExpanded,
                              onToggle: onToggleTransfers,
                              identity: (scope, 'transfers-header'),
                            ),
                          ),
                        ),
                        if (transfersExpanded) ...[
                          if (transfers.isNotEmpty)
                            FeedInset(
                              sliver: SliverList.builder(
                                itemCount: transfers.length,
                                itemBuilder: (_, index) {
                                  final entry = transfers[index];
                                  final confirming = _isConfirming(entry);
                                  final prevConfirming =
                                      index > 0 && _isConfirming(transfers[index - 1]);
                                  final isCancelling =
                                      cancellingEntryId == entry.id &&
                                      cancellingEntryVersion == entry.version;
                                  final isRetrying =
                                      retryingEntryId == entry.id &&
                                      retryingEntryVersion == entry.version;
                                  final isRemoving =
                                      removingEntryId == entry.id &&
                                      removingEntryVersion == entry.version;
                                  return Padding(
                                    key: ValueKey(('downloads-transfer-slot', entry.id)),
                                    padding: EdgeInsets.only(
                                      bottom: index == transfers.length - 1
                                          ? 0
                                          : confirming
                                          ? 8
                                          : AppSpace.groupGap,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        DownloadsTransferRow(
                                          entry: entry,
                                          first: index == 0 || prevConfirming,
                                          last: index == transfers.length - 1 || confirming,
                                          identity: (scope, 'transfer-row'),
                                          cancelDisabled: cancelDisabled,
                                          retryDisabled: retryDisabled,
                                          removeDisabled: transferRemoveDisabled,
                                          cancelling: isCancelling,
                                          retrying: isRetrying,
                                          onCancel: onCancelTransfer == null
                                              ? null
                                              : () => onCancelTransfer!(entry),
                                          onRetry: onRetryTransfer == null
                                              ? null
                                              : () => onRetryTransfer!(entry),
                                          onRemove: onRequestRemove == null
                                              ? null
                                              : () => onRequestRemove!(entry),
                                        ),
                                        if (confirming) ...[
                                          const SizedBox(height: 8),
                                          DownloadsRemoveConfirmPanel(
                                            entry: entry,
                                            busy: isRemoving,
                                            scope: scope,
                                            onConfirm: () => onConfirmRemove?.call(entry),
                                            onCancel: onCancelRemove,
                                          ),
                                        ],
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
                          if (transfersFailed)
                            FeedInset(
                              top: transfers.isEmpty ? 0 : 12,
                              sliver: SliverToBoxAdapter(
                                child: DownloadsRetryRow(
                                  message: s.downloadsTransfersFailed,
                                  retryKey: const ValueKey('downloads-transfers-retry'),
                                  onRetry: onRetryTransfers,
                                ),
                              ),
                            )
                          else if (transfersBusy)
                            FeedInset(
                              top: transfers.isEmpty ? 4 : 12,
                              sliver: SliverToBoxAdapter(
                                child: Semantics(
                                  liveRegion: true,
                                  child: Text(s.downloadsTransfersLoading, style: text.bodyMedium),
                                ),
                              ),
                            )
                          else if (transfersMore)
                            FeedInset(
                              top: 12,
                              sliver: SliverToBoxAdapter(
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: TextButton(
                                    key: const ValueKey('downloads-transfers-more'),
                                    onPressed: onLoadMoreTransfers,
                                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                                    child: Text(s.downloadsShowMoreTransfers),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ],
                      MediaCollection.heading(
                        title: s.downloadsCopies,
                        top: showTransfersSection ? AppSpace.sectionGap : 4,
                      ),
                      if (copies.isNotEmpty)
                        FeedInset(
                          sliver: SliverList.builder(
                            itemCount: copies.length,
                            itemBuilder: (_, index) {
                              final entry = copies[index];
                              final confirming = _isConfirming(entry);
                              final prevConfirming = index > 0 && _isConfirming(copies[index - 1]);
                              final isRemoving =
                                  removingEntryId == entry.id &&
                                  removingEntryVersion == entry.version;
                              final playableMusic = isPlayableMusicCopy(entry);
                              final stamped = stampedTrackFor(entry);
                              final playCallback = playableMusic ? onPlayCopy(entry) : null;
                              final favoriteCallback = playableMusic ? onFavoriteCopy(entry) : null;
                              final selected = playableMusic && actions.isSelected(stamped);
                              final active =
                                  playableMusic &&
                                  playCallback != null &&
                                  actions.playing &&
                                  actions.currentId == stamped.id;

                              return Padding(
                                key: ValueKey(('downloads-copy-slot', entry.id)),
                                padding: EdgeInsets.only(
                                  bottom: index == copies.length - 1
                                      ? 0
                                      : confirming
                                      ? 8
                                      : AppSpace.groupGap,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    DownloadsCopyRow(
                                      entry: entry,
                                      stampedTrack: stamped,
                                      first: index == 0 || prevConfirming,
                                      last: index == copies.length - 1 || confirming,
                                      selected: selected,
                                      active: active,
                                      identity: (scope, 'copy-row'),
                                      playIdentity: actions.playIdentity(stamped, (
                                        scope,
                                        'copy-play',
                                      )),
                                      actionsDisabled: copyRemoveDisabled,
                                      onPlay: playCallback,
                                      onFavorite: favoriteCallback,
                                      onRemove: onRequestRemove == null
                                          ? null
                                          : () => onRequestRemove!(entry),
                                    ),
                                    if (confirming) ...[
                                      const SizedBox(height: 8),
                                      DownloadsRemoveConfirmPanel(
                                        entry: entry,
                                        busy: isRemoving,
                                        scope: scope,
                                        onConfirm: () => onConfirmRemove?.call(entry),
                                        onCancel: onCancelRemove,
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      if (copiesFailed)
                        FeedInset(
                          top: copies.isEmpty ? 0 : 12,
                          sliver: SliverToBoxAdapter(
                            child: DownloadsRetryRow(
                              message: s.downloadsCopiesFailed,
                              retryKey: const ValueKey('downloads-copies-retry'),
                              onRetry: onRetryCopies,
                            ),
                          ),
                        )
                      else if (copiesBusy)
                        FeedInset(
                          top: copies.isEmpty ? 4 : 12,
                          sliver: SliverToBoxAdapter(
                            child: Semantics(
                              liveRegion: true,
                              child: Text(s.downloadsCopiesLoading, style: text.bodyMedium),
                            ),
                          ),
                        )
                      else if (copies.isEmpty)
                        MediaCollection.empty(message: s.downloadsEmptyCopies)
                      else if (copiesMore)
                        FeedInset(
                          top: 12,
                          sliver: SliverToBoxAdapter(
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: TextButton(
                                key: const ValueKey('downloads-copies-more'),
                                onPressed: onLoadMoreCopies,
                                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                                child: Text(s.downloadsShowMoreCopies),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            if (notice case final currentNotice?)
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 8),
                child: DownloadsNoticeBanner(
                  message: currentNotice.message,
                  tone: currentNotice.tone,
                  onDismiss: onDismissNotice,
                ),
              ),
          ],
        );
      },
    );
  }
}
