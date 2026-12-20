import 'package:material_ui/material_ui.dart';

import '../strings.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'playlist_directory_strings.dart';

/// Result of submitting a new playlist creation request.
enum PlaylistCreateStatus { created, failed, unavailable, cancelled }

/// Structured outcome returned to [showCreatePlaylistSheet] after invoking
/// the library create edit.
@immutable
final class PlaylistCreateOutcome {
  const PlaylistCreateOutcome.created(this.playlistId) : status = PlaylistCreateStatus.created;
  const PlaylistCreateOutcome.failed() : status = PlaylistCreateStatus.failed, playlistId = null;
  const PlaylistCreateOutcome.unavailable()
    : status = PlaylistCreateStatus.unavailable,
      playlistId = null;
  const PlaylistCreateOutcome.cancelled()
    : status = PlaylistCreateStatus.cancelled,
      playlistId = null;

  final PlaylistCreateStatus status;
  final String? playlistId;
}

/// Opens a calm M3E G2 modal bottom sheet to create a new playlist.
///
/// Returns the created playlist ID on success, or `null` when dismissed.
Future<String?> showCreatePlaylistSheet(
  BuildContext context, {
  required Future<PlaylistCreateOutcome> Function(String title) onCreate,
}) {
  final s = Strings.of(context);
  return showModalBottomSheet<String>(
    context: context,
    useSafeArea: true,
    useRootNavigator: true,
    isScrollControlled: true,
    routeSettings: RouteSettings(name: s.libraryCreatePlaylistTitle),
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    shape: g2Border(const BorderRadius.vertical(top: Radius.circular(AppRadius.hero))),
    clipBehavior: Clip.none,
    showDragHandle: false,
    builder: (sheetContext) => _CreatePlaylistSheet(onCreate: onCreate),
  );
}

class _CreatePlaylistSheet extends StatefulWidget {
  const _CreatePlaylistSheet({required this.onCreate});

  final Future<PlaylistCreateOutcome> Function(String title) onCreate;

  @override
  State<_CreatePlaylistSheet> createState() => _CreatePlaylistSheetState();
}

class _CreatePlaylistSheetState extends State<_CreatePlaylistSheet> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final s = Strings.of(context);
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _error = s.libraryPlaylistNameRequired);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final outcome = await widget.onCreate(trimmed);
    if (!mounted) return;
    switch (outcome.status) {
      case PlaylistCreateStatus.created:
        final id = outcome.playlistId;
        if (id != null && id.isNotEmpty) {
          Navigator.of(context).pop(id);
        } else {
          setState(() {
            _submitting = false;
            _error = s.libraryPlaylistCreateFailed;
          });
        }
      case PlaylistCreateStatus.cancelled:
        Navigator.of(context).pop();
      case PlaylistCreateStatus.unavailable:
        setState(() {
          _submitting = false;
          _error = s.libraryPlaylistUnavailable;
        });
      case PlaylistCreateStatus.failed:
        setState(() {
          _submitting = false;
          _error = s.libraryPlaylistCreateFailed;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final size = MediaQuery.sizeOf(context);
    final gutter = compactGutter(size.width);
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadius.chip),
      borderSide: BorderSide(color: colors.outlineVariant),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadius.chip),
      borderSide: BorderSide(color: colors.primary, width: 1.5),
    );

    final cancelButton = ExpressivePillButton(
      key: const ValueKey('playlist-create-cancel'),
      onPressed: _submitting ? null : () => Navigator.of(context).pop(),
      actionIdentity: ('playlist-create-cancel', _submitting),
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      background: colors.surface,
      foreground: colors.onSurface,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(s.libraryCancelAction, textAlign: TextAlign.center),
    );

    final createButton = ExpressivePillButton(
      key: const ValueKey('playlist-create-submit'),
      onPressed: _submitting ? null : _submit,
      actionIdentity: ('playlist-create-submit', _submitting),
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      background: colors.primary,
      foreground: colors.onPrimary,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(
        _submitting ? s.libraryCreatingPlaylist : s.libraryCreateAction,
        textAlign: TextAlign.center,
      ),
    );

    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(gutter + 6, 12, gutter + 6, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: ShapeDecoration(
                    color: colors.outlineVariant,
                    shape: g2Border(BorderRadius.circular(2)),
                  ),
                ),
              ),
              Semantics(
                namesRoute: true,
                header: true,
                label: s.libraryCreatePlaylistTitle,
                child: ExcludeSemantics(
                  child: Text(s.libraryCreatePlaylistTitle, style: text.titleLarge),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('playlist-create-input'),
                controller: _controller,
                focusNode: _focusNode,
                autofocus: true,
                enabled: !_submitting,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: s.libraryPlaylistNameLabel,
                  hintText: s.libraryPlaylistNameHint,
                  filled: true,
                  fillColor: colors.surface,
                  border: fieldBorder,
                  enabledBorder: fieldBorder,
                  focusedBorder: focusedBorder,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Semantics(
                  liveRegion: true,
                  child: Text(_error!, style: text.bodyMedium?.copyWith(color: colors.error)),
                ),
              ],
              const SizedBox(height: 20),
              LayoutBuilder(
                builder: (context, bounds) {
                  final stack = bounds.maxWidth < 300 || scale > 1.4;
                  if (stack) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [createButton, const SizedBox(height: 8), cancelButton],
                    );
                  }
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [cancelButton, const SizedBox(width: 8), createButton],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
