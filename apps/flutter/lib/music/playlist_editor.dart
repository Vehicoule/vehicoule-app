import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'media_collection.dart';
import 'playlist_detail_strings.dart';

/// Builds duplicate-safe occurrence keys for an ordered playlist track list.
List<Key> playlistOccurrenceKeys(List<Track> tracks) {
  final seen = <String, int>{};
  return [
    for (final track in tracks)
      () {
        final occurrence = seen[track.id] ?? 0;
        seen[track.id] = occurrence + 1;
        return ValueKey(('playlist-occurrence', track.id, occurrence));
      }(),
  ];
}

enum PlaylistNoticeTone { info, conflict, error }

/// Live-region status, conflict, or error banner rendered inline in the detail
/// or picker feed.
class PlaylistNoticeBanner extends StatelessWidget {
  const PlaylistNoticeBanner({
    super.key,
    required this.message,
    required this.tone,
    this.onReload,
    this.onDismiss,
  });

  final String message;
  final PlaylistNoticeTone tone;
  final VoidCallback? onReload;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final isError = tone == PlaylistNoticeTone.error;
    final isConflict = tone == PlaylistNoticeTone.conflict;
    final accent = isError
        ? colors.error
        : isConflict
        ? colors.primary
        : colors.onSurfaceVariant;
    final icon = isError
        ? Icons.error_outline_rounded
        : isConflict
        ? Icons.sync_problem_rounded
        : Icons.check_circle_outline_rounded;

    return Material(
      color: colors.surface,
      shape: g2Border(
        BorderRadius.circular(AppRadius.chip),
        side: BorderSide(
          color: isError
              ? colors.error.withValues(alpha: 0.45)
              : colors.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
          final stackReload = onReload != null && (bounds.maxWidth < 360 || scale > 1.25);
          final reloadButton = onReload == null
              ? null
              : TextButton(
                  key: const ValueKey('playlist-notice-reload'),
                  onPressed: onReload,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: Text(s.playlistReload),
                );
          final dismissButton = onDismiss == null
              ? null
              : ExpressiveIconButton(
                  key: const ValueKey('playlist-notice-dismiss'),
                  tooltip: s.playlistDismiss,
                  icon: const Icon(Icons.close_rounded),
                  iconSize: 20,
                  size: const Size.square(48),
                  background: Colors.transparent,
                  foreground: colors.onSurfaceVariant,
                  onPressed: onDismiss,
                );
          return Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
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
                    if (!stackReload && reloadButton != null) reloadButton,
                    ?dismissButton,
                  ],
                ),
                if (stackReload && reloadButton != null)
                  Align(alignment: AlignmentDirectional.centerEnd, child: reloadButton),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Inline rename surface for editing a playlist's title without leaving the
/// playlist detail screen.
class PlaylistRenamePanel extends StatefulWidget {
  const PlaylistRenamePanel({
    super.key,
    required this.initialTitle,
    required this.busy,
    required this.onSave,
    required this.onCancel,
  });

  final String initialTitle;
  final bool busy;
  final ValueChanged<String> onSave;
  final VoidCallback onCancel;

  @override
  State<PlaylistRenamePanel> createState() => _PlaylistRenamePanelState();
}

class _PlaylistRenamePanelState extends State<PlaylistRenamePanel> {
  late final TextEditingController _controller = TextEditingController(text: widget.initialTitle);
  bool _emptyError = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.busy) return;
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _emptyError = true);
      return;
    }
    if (_emptyError) setState(() => _emptyError = false);
    widget.onSave(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;

    return Material(
      key: const ValueKey('playlist-rename-panel'),
      color: colors.surface,
      shape: g2Border(
        BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.55)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text(s.playlistRenameHeading, style: text.titleMedium)),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('playlist-rename-input'),
              controller: _controller,
              enabled: !widget.busy,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onChanged: (_) {
                if (_emptyError) setState(() => _emptyError = false);
              },
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                hintText: s.playlistNameHint,
                errorText: _emptyError ? s.playlistNameRequired : null,
                filled: true,
                fillColor: colors.surfaceContainerHigh,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.chip),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  key: const ValueKey('playlist-rename-cancel'),
                  onPressed: widget.busy ? null : widget.onCancel,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: Text(s.playlistCancel),
                ),
                ExpressivePillButton(
                  key: const ValueKey('playlist-rename-save'),
                  onPressed: widget.busy ? null : _submit,
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  background: colors.primary,
                  foreground: colors.onPrimary,
                  child: Text(s.playlistSave),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Inline confirmation card for deleting a playlist.
class PlaylistDeleteConfirmPanel extends StatelessWidget {
  const PlaylistDeleteConfirmPanel({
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
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;

    return Material(
      key: const ValueKey('playlist-delete-confirm-panel'),
      color: colors.surface,
      shape: g2Border(
        BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: colors.error.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(s.playlistDeleteConfirmTitle, style: text.titleMedium),
            ),
            const SizedBox(height: 6),
            Text(s.playlistDeleteConfirmBody(title), style: text.bodyMedium),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  key: const ValueKey('playlist-delete-cancel'),
                  onPressed: busy ? null : onCancel,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: Text(s.playlistCancel),
                ),
                ExpressivePillButton(
                  key: const ValueKey('playlist-delete-confirm'),
                  onPressed: busy ? null : onConfirm,
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  background: colors.error,
                  foreground: colors.onError,
                  child: Text(s.playlistDeleteConfirmAction),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Non-drag edit actions exposed via each edit-mode track row's overflow menu.
enum PlaylistEditRowAction { moveUp, moveDown, remove }

/// Immutable snapshot captured when an edit-row overflow menu opens so
/// selections stay bound to the exact playlist version and track occurrence.
typedef PlaylistEditRowSelection = ({
  PlaylistEditRowAction action,
  String version,
  int index,
  String trackId,
});

/// Grouped M3E edit-mode row with an explicit edit-only drag handle, artwork,
/// metadata, and an accessible trailing overflow menu for Move Up, Move Down,
/// and occurrence-scoped Remove.
///
/// Only the drag handle is wrapped in [ReorderableDragStartListener], keeping
/// ordinary scrolling across the row body independent of reordering.
class PlaylistEditTrackRow extends StatelessWidget {
  const PlaylistEditTrackRow({
    super.key,
    required this.track,
    required this.version,
    required this.index,
    required this.count,
    required this.canMutate,
    required this.identity,
    required this.onAction,
  });

  final Track track;
  final String version;
  final int index;
  final int count;
  final bool canMutate;
  final Object identity;
  final ValueChanged<PlaylistEditRowSelection> onAction;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final first = index == 0;
    final last = index == count - 1;
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final shape = g2Border(
      BorderRadius.only(
        topLeft: first ? outer : inner,
        topRight: first ? outer : inner,
        bottomLeft: last ? outer : inner,
        bottomRight: last ? outer : inner,
      ),
    );
    const tuck = BorderRadius.horizontal(left: outer, right: outer);

    final dragEnabled = canMutate && count > 1;
    final handle = ReorderableDragStartListener(
      index: index,
      enabled: dragEnabled,
      child: Semantics(
        container: true,
        label: s.playlistReorderHandle(track.title, index + 1),
        child: Tooltip(
          message: s.playlistReorderHandle(track.title, index + 1),
          excludeFromSemantics: true,
          child: SizedBox.square(
            key: ValueKey('playlist-drag-handle-$index'),
            dimension: 48,
            child: Center(
              child: Icon(
                Icons.drag_handle_rounded,
                size: 22,
                color: dragEnabled
                    ? colors.onSurfaceVariant
                    : colors.onSurfaceVariant.withValues(alpha: 0.38),
              ),
            ),
          ),
        ),
      ),
    );

    final cover = ClipRSuperellipse(
      borderRadius: BorderRadius.circular(AppRadius.thumbInner),
      child: Cover(asset: track.artworkAsset, size: 46),
    );

    final meta = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ellipsizedText(track.title, text.titleMedium, maxLines: 2),
        if (track.artist.isNotEmpty) ...[
          const SizedBox(height: 2),
          ellipsizedText(track.artist, text.bodyMedium, maxLines: 1),
        ],
      ],
    );

    final overflowMenu = _PlaylistEditRowMenuButton(
      track: track,
      version: version,
      index: index,
      count: count,
      canMutate: canMutate,
      identity: identity,
      onAction: onAction,
    );

    final body = Material(
      key: ValueKey('playlist-edit-row-$index'),
      color: colors.surface,
      shape: shape,
      child: PressGuard(
        identity: identity,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 68),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                handle,
                const SizedBox(width: 2),
                cover,
                const SizedBox(width: 12),
                Expanded(child: meta),
                const SizedBox(width: 2),
                overflowMenu,
              ],
            ),
          ),
        ),
      ),
    );

    if (FeedScope.maybeOf(context) == null) return body;
    return EdgeActions(
      kind: EdgeKind.row,
      first: first,
      last: last,
      borderRadius: tuck,
      child: body,
    );
  }
}

class _PlaylistEditRowMenuButton extends StatefulWidget {
  const _PlaylistEditRowMenuButton({
    required this.track,
    required this.version,
    required this.index,
    required this.count,
    required this.canMutate,
    required this.identity,
    required this.onAction,
  });

  final Track track;
  final String version;
  final int index;
  final int count;
  final bool canMutate;
  final Object identity;
  final ValueChanged<PlaylistEditRowSelection> onAction;

  @override
  State<_PlaylistEditRowMenuButton> createState() => _PlaylistEditRowMenuButtonState();
}

class _PlaylistEditRowMenuButtonState extends State<_PlaylistEditRowMenuButton> {
  bool _expanded = false;

  void _openMenu() {
    if (_expanded || !widget.canMutate || !mounted) return;
    final navigator = Navigator.maybeOf(context);
    final overlayRender = navigator?.overlay?.context.findRenderObject();
    final buttonRender = context.findRenderObject();
    if (overlayRender is! RenderBox ||
        buttonRender is! RenderBox ||
        !overlayRender.attached ||
        !buttonRender.attached) {
      return;
    }

    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;

    // Capture immutable CAS/occurrence metadata at menu-open time so a revision
    // change while the menu is open cannot target a shifted track or version.
    final capturedVersion = widget.version;
    final capturedIndex = widget.index;
    final capturedTrackId = widget.track.id;
    final capturedTitle = widget.track.title;
    final canMoveUp = capturedIndex > 0;
    final canMoveDown = capturedIndex < widget.count - 1;
    final onAction = widget.onAction;

    RelativeRect? lastPosition;
    RelativeRect positionBuilder(BuildContext _, BoxConstraints constraints) {
      if (!buttonRender.attached || !overlayRender.attached) {
        return lastPosition ?? RelativeRect.fromSize(Rect.zero, constraints.biggest);
      }
      final offset = Offset(0, buttonRender.size.height);
      return lastPosition = RelativeRect.fromRect(
        Rect.fromPoints(
          buttonRender.localToGlobal(offset, ancestor: overlayRender),
          buttonRender.localToGlobal(
            buttonRender.size.bottomRight(Offset.zero) + offset,
            ancestor: overlayRender,
          ),
        ),
        Offset.zero & overlayRender.size,
      );
    }

    Widget menuRow({
      required IconData icon,
      required String label,
      required String semanticLabel,
      required Color color,
    }) => Semantics(
      label: semanticLabel,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge?.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );

    final disabledInk = colors.onSurfaceVariant.withValues(alpha: 0.38);
    setState(() => _expanded = true);
    showMenu<PlaylistEditRowAction>(
      context: context,
      positionBuilder: positionBuilder,
      elevation: 4,
      color: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: g2Border(
        BorderRadius.circular(AppRadius.chip),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.5)),
      ),
      clipBehavior: Clip.antiAlias,
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
      constraints: const BoxConstraints(minWidth: 168, maxWidth: 280),
      semanticLabel: s.playlistTrackActions(capturedTitle, capturedIndex + 1),
      requestFocus: true,
      items: [
        PopupMenuItem<PlaylistEditRowAction>(
          key: ValueKey('playlist-move-up-$capturedIndex'),
          value: PlaylistEditRowAction.moveUp,
          enabled: canMoveUp,
          height: 48,
          child: menuRow(
            icon: Icons.keyboard_arrow_up_rounded,
            label: s.playlistMoveUpLabel,
            semanticLabel: s.playlistMoveUp(capturedTitle),
            color: canMoveUp ? colors.onSurface : disabledInk,
          ),
        ),
        PopupMenuItem<PlaylistEditRowAction>(
          key: ValueKey('playlist-move-down-$capturedIndex'),
          value: PlaylistEditRowAction.moveDown,
          enabled: canMoveDown,
          height: 48,
          child: menuRow(
            icon: Icons.keyboard_arrow_down_rounded,
            label: s.playlistMoveDownLabel,
            semanticLabel: s.playlistMoveDown(capturedTitle),
            color: canMoveDown ? colors.onSurface : disabledInk,
          ),
        ),
        const PopupMenuDivider(height: 8),
        PopupMenuItem<PlaylistEditRowAction>(
          key: ValueKey('playlist-remove-$capturedIndex'),
          value: PlaylistEditRowAction.remove,
          enabled: true,
          height: 48,
          child: menuRow(
            icon: Icons.remove_circle_outline_rounded,
            label: s.playlistRemoveTrackLabel,
            semanticLabel: s.playlistRemoveTrack(capturedTitle, capturedIndex + 1),
            color: colors.error,
          ),
        ),
      ],
    ).then((selected) {
      if (mounted) {
        setState(() => _expanded = false);
      }
      if (selected != null) {
        onAction((
          action: selected,
          version: capturedVersion,
          index: capturedIndex,
          trackId: capturedTrackId,
        ));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    return MergeSemantics(
      child: Semantics(
        expanded: _expanded,
        child: ExpressiveIconButton(
          key: ValueKey('playlist-row-actions-${widget.index}'),
          tooltip: s.playlistTrackActions(widget.track.title, widget.index + 1),
          icon: const Icon(Icons.more_vert_rounded),
          actionIdentity: (widget.identity, 'actions', widget.index),
          size: const Size.square(48),
          iconSize: 22,
          background: Colors.transparent,
          disabledBackground: Colors.transparent,
          foreground: colors.onSurfaceVariant,
          disabledForeground: colors.onSurfaceVariant.withValues(alpha: 0.38),
          onPressed: widget.canMutate ? _openMenu : null,
        ),
      ),
    );
  }
}

/// Paged candidate track picker allowing repeated additions of the same saved
/// music track into the active playlist.
class PlaylistTrackPicker extends StatelessWidget {
  const PlaylistTrackPicker({
    super.key,
    required this.playlistTitle,
    required this.scroll,
    required this.header,
    required this.candidates,
    required this.addedCounts,
    required this.busy,
    required this.mutating,
    required this.failed,
    required this.more,
    required this.scope,
    this.notice,
    required this.onAdd,
    required this.onLoadMore,
    required this.onRetry,
  });

  final String playlistTitle;
  final ScrollController scroll;
  final double header;
  final List<Track> candidates;
  final Map<String, int> addedCounts;
  final bool busy;
  final bool mutating;
  final bool failed;
  final bool more;
  final Object? scope;
  final Widget? notice;
  final ValueChanged<Track> onAdd;
  final VoidCallback onLoadMore;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.metrics.axis == Axis.vertical &&
            more &&
            !busy &&
            !failed &&
            notification.metrics.extentAfter < 300) {
          onLoadMore();
        }
        return false;
      },
      child: Feed(
        key: const ValueKey('playlist-picker-feed'),
        scroll: scroll,
        header: header,
        top: header + 4,
        bottom: AppSpace.feedBottom,
        slivers: [
          SliverToBoxAdapter(
            child: SubpageHeaderBar(
              title: s.playlistPickerTitle,
              subtitle: s.playlistPickerSubtitle(playlistTitle),
            ),
          ),
          if (notice != null) FeedInset(bottom: 12, sliver: SliverToBoxAdapter(child: notice)),
          if (candidates.isNotEmpty)
            _CandidateTrackGroup(
              candidates: candidates,
              addedCounts: addedCounts,
              mutating: mutating,
              scope: scope,
              onAdd: onAdd,
            ),
          if (busy)
            FeedInset(
              top: 16,
              sliver: SliverToBoxAdapter(
                child: Center(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(s.playlistPickerLoading, style: theme.textTheme.bodyMedium),
                  ),
                ),
              ),
            )
          else if (failed)
            FeedInset(
              top: 16,
              sliver: SliverToBoxAdapter(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          s.playlistPickerFailed,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        key: const ValueKey('playlist-picker-retry'),
                        onPressed: onRetry,
                        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                        child: Text(s.retry),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (more)
            FeedInset(
              top: 16,
              sliver: SliverToBoxAdapter(
                child: Center(
                  child: TextButton(
                    key: const ValueKey('playlist-picker-load-more'),
                    onPressed: onLoadMore,
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    child: Text(s.moreLikes),
                  ),
                ),
              ),
            )
          else if (candidates.isEmpty)
            MediaCollection.empty(message: s.playlistPickerEmpty),
        ],
      ),
    );
  }
}

class _CandidateTrackGroup extends StatelessWidget {
  const _CandidateTrackGroup({
    required this.candidates,
    required this.addedCounts,
    required this.mutating,
    required this.scope,
    required this.onAdd,
  });

  final List<Track> candidates;
  final Map<String, int> addedCounts;
  final bool mutating;
  final Object? scope;
  final ValueChanged<Track> onAdd;

  @override
  Widget build(BuildContext context) {
    final gutter = FeedScope.of(context).gutter;
    final keys = playlistOccurrenceKeys(candidates);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 0),
      sliver: SliverList.builder(
        itemCount: candidates.length,
        itemBuilder: (_, index) {
          final track = candidates[index];
          return Padding(
            key: keys[index],
            padding: EdgeInsets.only(
              bottom: index == candidates.length - 1 ? 0 : AppSpace.groupGap,
            ),
            child: _CandidateTrackRow(
              track: track,
              index: index,
              first: index == 0,
              last: index == candidates.length - 1,
              addedCount: addedCounts[track.id] ?? 0,
              enabled: !mutating,
              identity: (scope, 'candidate', track.id, index, !mutating),
              onAdd: mutating ? null : () => onAdd(track),
            ),
          );
        },
      ),
    );
  }
}

class _CandidateTrackRow extends StatelessWidget {
  const _CandidateTrackRow({
    required this.track,
    required this.index,
    required this.first,
    required this.last,
    required this.addedCount,
    required this.enabled,
    required this.identity,
    required this.onAdd,
  });

  final Track track;
  final int index;
  final bool first;
  final bool last;
  final int addedCount;
  final bool enabled;
  final Object identity;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    const inset = 9.0;
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final shape = g2Border(
      BorderRadius.only(
        topLeft: first ? outer : inner,
        topRight: first ? outer : inner,
        bottomLeft: last ? outer : inner,
        bottomRight: last ? outer : inner,
      ),
    );
    const tuck = BorderRadius.horizontal(left: outer, right: outer);
    const tight = Radius.circular(AppRadius.thumbInner);
    final wide = Radius.circular(AppRadius.concentric(AppRadius.card, inset));
    final thumbRadius = BorderRadius.only(
      topLeft: first ? wide : tight,
      bottomLeft: last ? wide : tight,
      topRight: tight,
      bottomRight: tight,
    );

    final addButton = ExpressiveIconButton(
      key: ValueKey('playlist-picker-add-${track.id}'),
      tooltip: s.playlistPickerAdd(track.title),
      icon: const Icon(Icons.add_rounded),
      actionIdentity: identity,
      size: const Size.square(48),
      iconSize: 22,
      background: colors.surfaceContainerHigh,
      foreground: colors.onSurface,
      onPressed: onAdd,
    );

    final trailing = addedCount > 0
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                label: s.playlistPickerAddedCountSemantic(addedCount),
                excludeSemantics: true,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: ShapeDecoration(
                    color: colors.secondaryContainer,
                    shape: g2Border(BorderRadius.circular(AppRadius.badge)),
                  ),
                  child: Text(
                    s.playlistPickerAddedCount(addedCount),
                    style: text.labelLarge?.copyWith(color: colors.onSecondaryContainer),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              addButton,
            ],
          )
        : addButton;

    return EdgeActions(
      kind: EdgeKind.row,
      first: first,
      last: last,
      borderRadius: tuck,
      child: Material(
        color: colors.surface,
        shape: shape,
        child: PressGuard(
          identity: identity,
          child: InkWell(
            customBorder: shape,
            onTap: onAdd,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 68),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: inset, vertical: 9),
                child: Row(
                  children: [
                    ClipRSuperellipse(
                      borderRadius: thumbRadius,
                      child: Cover(asset: track.artworkAsset, size: 50),
                    ),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ellipsizedText(track.title, text.titleMedium, maxLines: 2),
                          if (track.artist.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            ellipsizedText(track.artist, text.bodyMedium, maxLines: 1),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    trailing,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Computes the adaptive expanded hero height for a playlist detail header.
double measurePlaylistHeroHeight(
  BuildContext context, {
  required Strings s,
  required TextTheme text,
  required String title,
  required String metaLine,
  required double header,
  required double width,
  required double viewportHeight,
  required double contentWidth,
  required double scale,
  required bool hasEditButton,
}) {
  final stackAction = hasEditButton && (contentWidth < 340 || scale > 1.3);
  final sideReserve = hasEditButton && !stackAction ? 120.0 : 0.0;
  final textWidth = math.max(48.0, contentWidth - 16.0 - sideReserve);
  final eyebrow = s.playlistEyebrow.toUpperCase();
  final titleStyle = contentWidth < 320 || scale > 1.35 ? text.headlineSmall! : text.headlineLarge!;
  final subStyle = text.bodyMedium!;

  final eyebrowH = measureText(context, eyebrow, text.labelSmall!, maxWidth: textWidth).height;
  final titleH = measureText(context, title, titleStyle, maxWidth: textWidth, maxLines: 2).height;
  final metaH = measureText(context, metaLine, subStyle, maxWidth: textWidth, maxLines: 1).height;
  final textBlockH = eyebrowH + 4.0 + titleH + 4.0 + metaH + 4.0;
  final editLabelH = measureText(context, s.playlistEdit, text.labelLarge!, maxLines: 1).height;
  final editBtnH = math.max(48.0, editLabelH + 26.0);
  final actionH = stackAction ? editBtnH + 12.0 : 0.0;
  final contentRowH = stackAction ? textBlockH + actionH : math.max(textBlockH, editBtnH);

  final aestheticFloor = math.min(
    math.min(width * 0.84, 344.0),
    viewportHeight.isFinite && viewportHeight > 0 ? math.max(220.0, viewportHeight * 0.48) : 320.0,
  );
  final needed = header + 24.0 + contentRowH + 24.0;
  return math.max(aestheticFloor, needed).ceilToDouble();
}
