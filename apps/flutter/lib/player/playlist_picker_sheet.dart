import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../downloads/downloads_strings.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'player_actions.dart';
import 'player_actions_strings.dart';

/// Shows a modal bottom sheet listing playlists so the user can append the
/// current track. Uses [g2Border] shapes, the scaffold background color, zero
/// [BackdropFilter], and ≥48 dp rows. Reports the confirmation via
/// [onAdded] after a successful append.
Future<bool?> showPlayerPlaylistPicker({
  required BuildContext context,
  required PlayerActionsController controller,
  required String trackTitle,
  ValueChanged<String>? onAdded,
}) {
  final s = Strings.of(context);
  final theme = Theme.of(context);
  final colors = theme.colorScheme;

  // Kick off the load before the sheet builds so notifyListeners doesn't
  // fire during the build phase.
  unawaited(controller.loadPlaylists());

  return showModalBottomSheet<bool>(
    context: context,
    backgroundColor: theme.scaffoldBackgroundColor,
    elevation: 0,
    isScrollControlled: true,
    shape: g2Border(const BorderRadius.vertical(top: Radius.circular(AppRadius.card))),
    clipBehavior: Clip.antiAlias,
    builder: (sheetContext) => _PlaylistPickerSheet(
      controller: controller,
      trackTitle: trackTitle,
      onAdded: onAdded,
      strings: s,
      colors: colors,
    ),
  );
}

class _PlaylistPickerSheet extends StatefulWidget {
  const _PlaylistPickerSheet({
    required this.controller,
    required this.trackTitle,
    required this.onAdded,
    required this.strings,
    required this.colors,
  });

  final PlayerActionsController controller;
  final String trackTitle;
  final ValueChanged<String>? onAdded;
  final Strings strings;
  final ColorScheme colors;

  @override
  State<_PlaylistPickerSheet> createState() => _PlaylistPickerSheetState();
}

class _PlaylistPickerSheetState extends State<_PlaylistPickerSheet> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _onPlaylistTap(PlayerPlaylistSummary playlist) async {
    final controller = widget.controller;
    if (controller.busyPlaylist) return;
    final ok = await controller.addTrackToPlaylist(playlist);
    if (!mounted) return;
    if (ok) {
      widget.onAdded?.call(playlist.name);
      Navigator.of(context).pop(true);
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final colors = widget.colors;
    final text = Theme.of(context).textTheme;
    final controller = widget.controller;
    final playlists = controller.playlists;
    final loading = controller.playlistsLoading;
    final failed = controller.playlistsFailed;
    final busy = controller.busyPlaylist;

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Grab handle.
          Center(
            child: Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 4),
              child: Container(
                width: 36,
                height: 4,
                decoration: ShapeDecoration(
                  color: colors.outlineVariant,
                  shape: g2Border(BorderRadius.circular(2)),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
            child: Semantics(
              header: true,
              child: Text(s.playerAddToPlaylist, style: text.titleLarge),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Text(
              widget.trackTitle,
              style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: _buildBody(s, colors, text, playlists, loading, failed, busy),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    Strings s,
    ColorScheme colors,
    TextTheme text,
    List<PlayerPlaylistSummary> playlists,
    bool loading,
    bool failed,
    bool busy,
  ) {
    if (loading && playlists.isEmpty) {
      return Center(
        key: const ValueKey('playlist-picker-loading'),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Semantics(liveRegion: true, child: Text(s.loadingLibrary, style: text.bodyMedium)),
        ),
      );
    }
    if (failed && playlists.isEmpty) {
      return Center(
        key: const ValueKey('playlist-picker-error'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  s.playerPlaylistsFailed,
                  textAlign: TextAlign.center,
                  style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                key: const ValueKey('playlist-picker-retry'),
                onPressed: () => widget.controller.loadPlaylists(),
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                child: Text(s.retry),
              ),
            ],
          ),
        ),
      );
    }
    if (playlists.isEmpty) {
      return Center(
        key: const ValueKey('playlist-picker-empty'),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            s.playerNoPlaylists,
            textAlign: TextAlign.center,
            style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
          ),
        ),
      );
    }
    final estimatedHeight = math.min(420.0, math.max(120.0, playlists.length * 76.0 + 24.0));
    return SizedBox(
      height: estimatedHeight,
      child: ListView.separated(
        key: const ValueKey('playlist-picker-list'),
        addAutomaticKeepAlives: false,
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
        itemCount: playlists.length,
        separatorBuilder: (_, _) => const SizedBox(height: AppSpace.groupGap),
        itemBuilder: (context, index) {
          final playlist = playlists[index];
          final first = index == 0;
          final last = index == playlists.length - 1;
          final shape = g2Border(
            BorderRadius.vertical(
              top: Radius.circular(first ? AppRadius.card : AppRadius.groupInner),
              bottom: Radius.circular(last ? AppRadius.card : AppRadius.groupInner),
            ),
          );
          return Semantics(
            key: ValueKey('playlist-picker-row-${playlist.id}'),
            button: true,
            enabled: !busy,
            child: Material(
              color: colors.surface,
              shape: shape,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: busy ? null : () => _onPlaylistTap(playlist),
                customBorder: shape,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        ClipRSuperellipse(
                          borderRadius: BorderRadius.circular(AppRadius.thumbInner),
                          child: Cover(asset: playlist.artworkAsset, size: 44),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ellipsizedText(playlist.name, text.titleMedium, maxLines: 1),
                              const SizedBox(height: 2),
                              ellipsizedText(
                                s.playerTrackCount(playlist.trackCount),
                                text.bodyMedium,
                                maxLines: 1,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          Icons.add_rounded,
                          size: 22,
                          color: busy
                              ? colors.onSurfaceVariant.withValues(alpha: 0.38)
                              : colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Shows the L8 removal confirmation dialog for an offline copy. Displays the
/// reclaimable bytes and explicitly states the saved item stays in the library.
/// Returns `true` when the user confirms removal.
Future<bool> showRemoveOfflineCopyDialog({
  required BuildContext context,
  required String trackTitle,
  required int reclaimableBytes,
}) {
  final s = Strings.of(context);
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final formatted = s.downloadsFormatBytes(reclaimableBytes);

  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: theme.scaffoldBackgroundColor,
      shape: g2Border(BorderRadius.circular(AppRadius.card)),
      title: Text(s.playerRemoveOfflineCopyTitle),
      content: Text(s.playerRemoveOfflineCopyBody(trackTitle, formatted)),
      actions: [
        TextButton(
          key: const ValueKey('remove-offline-cancel'),
          onPressed: () => Navigator.of(dialogContext).pop(false),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          child: Text(s.playerCancel),
        ),
        ExpressivePillButton(
          key: const ValueKey('remove-offline-confirm'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          background: colors.error,
          foreground: colors.onError,
          child: Text(s.playerRemove),
        ),
      ],
    ),
  ).then((value) => value ?? false);
}
