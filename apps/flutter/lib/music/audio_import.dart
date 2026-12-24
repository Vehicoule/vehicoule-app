import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../blood/local_audio_import.dart';
import '../blood/local_folder_import.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'local_files_strings.dart';
import 'media_collection.dart';
import 'track_actions.dart';

enum _ImportBusy { none, audio, folder }

class AudioImport extends StatefulWidget {
  const AudioImport({
    required this.scroll,
    super.key,
    this.likedEntry,
    required this.header,
    required this.tracks,
    required this.actions,
    this.isActive,
  });

  final ScrollController scroll;
  final Widget? likedEntry;
  final double header;
  final List<Track> tracks;
  final TrackActions actions;
  final bool Function()? isActive;

  @override
  State<AudioImport> createState() => _AudioImportState();
}

class _AudioImportState extends State<AudioImport> {
  _ImportBusy _busy = _ImportBusy.none;
  AudioImportResult? _audioResult;
  FolderResult? _folderResult;

  bool get _isBusy => _busy != _ImportBusy.none;

  Future<void> _pickAudio() async {
    if (_isBusy || !(widget.isActive?.call() ?? true)) return;
    final injectedPick = LocalAudioImportScope.maybeOf(context);
    setState(() {
      _busy = _ImportBusy.audio;
      _audioResult = null;
      _folderResult = null;
    });
    AudioImportResult result;
    try {
      result = injectedPick != null ? await injectedPick() : await AudioImportApi().pickAudio();
    } on PlatformException {
      result = AudioImportResult.failed;
    } catch (_) {
      result = AudioImportResult.failed;
    }
    if (!mounted) return;
    final active = widget.isActive?.call() ?? true;
    setState(() {
      _busy = _ImportBusy.none;
      _audioResult = active ? result : null;
    });
  }

  Future<void> _pickFolder() async {
    if (_isBusy || !(widget.isActive?.call() ?? true)) return;
    final injectedScope = LocalFolderImportScope.maybeOf(context);
    setState(() {
      _busy = _ImportBusy.folder;
      _audioResult = null;
      _folderResult = null;
    });
    FolderResult result;
    try {
      result = injectedScope != null
          ? await injectedScope.pickFolder()
          : await AudioImportApi().pickFolder();
    } on PlatformException {
      result = FolderResult.failed;
    } catch (_) {
      result = FolderResult.failed;
    }
    if (!mounted) return;
    final active = widget.isActive?.call() ?? true;
    setState(() {
      _busy = _ImportBusy.none;
      _folderResult = active ? result : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final tracks = widget.tracks.where((track) => track.imported == true).toList();
    final error = switch (_audioResult) {
      AudioImportResult.invalidAudio => s.invalidAudio,
      AudioImportResult.failed => s.importFailed,
      _ => switch (_folderResult) {
        FolderResult.revoked => s.localFolderAccessRevoked,
        FolderResult.failed => s.localFolderTrackFailed,
        _ => null,
      },
    };
    return Feed(
      key: const PageStorageKey(('music', 'library', 'hub')),
      scroll: widget.scroll,
      header: widget.header,
      top: widget.header + 4,
      slivers: [
        if (widget.likedEntry case final entry?)
          FeedInset(
            bottom: tracks.isEmpty ? 12 : 0,
            sliver: SliverToBoxAdapter(child: entry),
          ),
        if (tracks.isEmpty)
          FeedInset(
            sliver: SliverToBoxAdapter(
              child: Material(
                color: colors.surface,
                shape: g2Border(BorderRadius.circular(AppRadius.card)),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Icon(Icons.library_music_rounded, size: 28, color: colors.onSurface),
                      ),
                      const SizedBox(height: 12),
                      Text(s.localAudio, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 4),
                      Text(
                        s.localFirstUseCopy,
                        style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                      ),
                      const SizedBox(height: 12),
                      LayoutBuilder(
                        builder: (context, bounds) {
                          final trackFolderButton = ExpressivePillButton(
                            key: const ValueKey('audio-import-track-folder'),
                            onPressed: _isBusy ? null : _pickFolder,
                            actionIdentity: ('audio-import-track-folder', _busy),
                            minimumSize: const Size(48, 48),
                            background: colors.primary,
                            foreground: colors.onPrimary,
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                            child: Text(
                              _busy == _ImportBusy.folder
                                  ? s.localTrackingFolder
                                  : s.localTrackFolder,
                              textAlign: TextAlign.center,
                            ),
                          );
                          final chooseAudioButton = ExpressivePillButton(
                            key: const ValueKey('audio-import-choose-audio'),
                            onPressed: _isBusy ? null : _pickAudio,
                            actionIdentity: ('audio-import-choose-audio', _busy),
                            minimumSize: const Size(48, 48),
                            background: colors.surfaceContainerHigh,
                            foreground: colors.onSurface,
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                            child: Text(
                              _busy == _ImportBusy.audio ? s.importing : s.chooseAudio,
                              textAlign: TextAlign.center,
                            ),
                          );
                          if (bounds.maxWidth < 320 || scale > 1.35) {
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                trackFolderButton,
                                const SizedBox(height: 10),
                                chooseAudioButton,
                              ],
                            );
                          }
                          return Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [trackFolderButton, chooseAudioButton],
                          );
                        },
                      ),
                      if (error != null) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          liveRegion: true,
                          child: Text(error, style: TextStyle(color: colors.error)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (tracks.isNotEmpty) ...[
          MediaCollection.heading(
            title: s.recentImports,
            top: 20,
            trailing: ExpressiveIconButton(
              tooltip: _busy == _ImportBusy.audio ? s.importing : s.chooseAudio,
              background: colors.surfaceContainer,
              foreground: colors.onSurface,
              icon: Icon(
                _busy == _ImportBusy.audio ? Icons.hourglass_top_rounded : Icons.add_rounded,
              ),
              onPressed: _isBusy ? null : _pickAudio,
            ),
          ),
          if (error != null)
            FeedInset(
              top: 12,
              bottom: 12,
              sliver: SliverToBoxAdapter(
                child: Semantics(
                  liveRegion: true,
                  child: Text(error, style: TextStyle(color: colors.error)),
                ),
              ),
            ),
        ],
        if (tracks.isNotEmpty) MediaCollection.rows(tracks: tracks, actions: widget.actions),
      ],
    );
  }
}
