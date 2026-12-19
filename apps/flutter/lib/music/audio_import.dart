import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'media_collection.dart';
import 'track_actions.dart';

class AudioImport extends StatefulWidget {
  const AudioImport({
    super.key,
    this.likedEntry,
    required this.header,
    required this.tracks,
    required this.actions,
  });

  final Widget? likedEntry;
  final double header;
  final List<Track> tracks;
  final TrackActions actions;

  @override
  State<AudioImport> createState() => _AudioImportState();
}

class _AudioImportState extends State<AudioImport> {
  final _scroll = ScrollController();
  bool _busy = false;
  AudioImportResult? _result;

  Future<void> _pick() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _result = null;
    });
    AudioImportResult result;
    try {
      result = await AudioImportApi().pickAudio();
    } on Exception {
      result = .failed;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tracks = widget.tracks.where((track) => track.imported == true).toList();
    final error = switch (_result) {
      AudioImportResult.invalidAudio => s.invalidAudio,
      AudioImportResult.failed => s.importFailed,
      _ => null,
    };
    return Feed(
      scroll: _scroll,
      header: widget.header,
      slivers: [
        FeedInset(
          top: 16,
          bottom: 20,
          sliver: SliverToBoxAdapter(child: Text(s.library, style: theme.textTheme.headlineLarge)),
        ),
        if (widget.likedEntry case final entry?)
          FeedInset(bottom: 12, sliver: SliverToBoxAdapter(child: entry)),
        if (tracks.isEmpty)
          FeedInset(
            sliver: SliverToBoxAdapter(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainer,
                  borderRadius: BorderRadius.circular(AppRadius.hero),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.library_music_rounded, size: 36, color: colors.onSurface),
                      const SizedBox(height: 20),
                      Text(s.localAudio, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 6),
                      Text(
                        s.audioCopy,
                        style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                      ),
                      const SizedBox(height: 18),
                      ExpressivePillButton(
                        onPressed: _busy ? null : _pick,
                        background: colors.onSurface,
                        foreground: colors.surface,
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        child: Text(
                          _busy ? s.importing : s.chooseAudio,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (tracks.isNotEmpty) ...[
          MediaCollection.heading(
            title: s.recentImports,
            top: 16,
            trailing: ExpressiveIconButton(
              tooltip: _busy ? s.importing : s.chooseAudio,
              background: colors.surfaceContainer,
              foreground: colors.onSurface,
              icon: Icon(_busy ? Icons.hourglass_top_rounded : Icons.add_rounded),
              onPressed: _busy ? null : _pick,
            ),
          ),
        ],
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
        if (tracks.isNotEmpty) MediaCollection.rows(tracks: tracks, actions: widget.actions),
      ],
    );
  }
}
