import 'package:material_ui/material_ui.dart';

import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'audio_import.dart';
import 'media_collection.dart';
import 'track_actions.dart';

class LibraryFlow extends StatefulWidget {
  const LibraryFlow({super.key, required this.header, required this.tracks, required this.actions});

  final double header;
  final List<Track> tracks;
  final TrackActions actions;

  @override
  State<LibraryFlow> createState() => LibraryFlowState();
}

class LibraryFlowState extends State<LibraryFlow> {
  final _scroll = ScrollController();
  MusicReader? _reader;
  final _tracks = <Track>[];
  int? _total;
  bool _detail = false;
  int _visit = 0;
  bool _loading = false;
  bool _failed = false;
  bool _saving = false;
  Track? _removed;

  bool pop() {
    if (!_detail) return false;
    setState(() {
      _detail = false;
      _visit++;
      _removed = null;
    });
    return true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reader = MusicLibraryScope.of(context);
    if (identical(reader, _reader)) return;
    _reader = reader;
    _tracks.clear();
    _total = null;
    _failed = false;
    _loading = false;
    if (reader == null) {
      _removed = null;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    final reader = _reader;
    if (reader == null || _loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    final page = await reader(_tracks.length, 40);
    if (!mounted || !identical(reader, _reader) || page == null) return;
    setState(() {
      _loading = false;
      final count = _total ?? page.overview?.likedTracks;
      if (page.problem != null || count == null) {
        _failed = true;
        return;
      }
      // A removal can reach SQLite before the new revision reaches the shell.
      _total = page.tracks.isEmpty ? _tracks.length : count;
      _tracks.addAll(page.tracks);
    });
  }

  Future<void> _favorite(MusicReader reader, Track track) async {
    if (_saving) return;
    final scope = MusicLibraryScope.scopeOf(context);
    if (scope == null || !identical(reader, _reader)) return;
    final visit = _visit;
    setState(() => _saving = true);
    final success = await scope.command(reader, .favorite, track);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (visit != _visit) return;
      if (!track.liked || success) _removed = success && track.liked ? track : null;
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
    final reader = _reader;
    final scope = MusicLibraryScope.scopeOf(context);
    final total = _total;
    final removed = _removed;
    final status = _failed
        ? Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(s.storage),
              TextButton(onPressed: _load, child: Text(s.retry)),
            ],
          )
        : Semantics(
            liveRegion: true,
            child: Text(s.loadingLibrary, style: theme.textTheme.bodyMedium),
          );
    final entry = total == null
        ? status
        : ExpressivePillButton(
            onPressed: () => setState(() => _detail = true),
            background: colors.surfaceContainer,
            foreground: colors.onSurface,
            padding: const EdgeInsets.all(14),
            restingRadius: AppRadius.hero,
            child: Row(
              children: [
                Container(
                  height: 60,
                  width: 60,
                  decoration: BoxDecoration(
                    color: colors.onSurface,
                    borderRadius: BorderRadius.circular(AppRadius.cover),
                  ),
                  child: Icon(Icons.favorite_rounded, color: colors.surface, size: 32),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.likedTracks, style: theme.textTheme.titleLarge),
                      Text(
                        s.trackCount(total),
                        style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded),
              ],
            ),
          );
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: _detail,
          child: TickerMode(
            enabled: !_detail,
            child: AudioImport(
              header: widget.header,
              tracks: widget.tracks,
              actions: widget.actions,
              likedEntry: total == 0 && widget.tracks.every((t) => t.imported != true)
                  ? null
                  : entry,
            ),
          ),
        ),
        if (_detail)
          Column(
            children: [
              Expanded(
                child: Feed(
                  scroll: _scroll,
                  header: widget.header,
                  slivers: [
                    FeedInset(
                      top: 16,
                      bottom: 20,
                      sliver: SliverToBoxAdapter(
                        child: Row(
                          children: [
                            IconButton(
                              tooltip: s.back,
                              onPressed: pop,
                              icon: const Icon(Icons.arrow_back_rounded),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(s.likedTracks, style: theme.textTheme.headlineLarge),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (total == 0) MediaCollection.empty(message: s.noLikes),
                    if (reader != null && scope != null && _tracks.isNotEmpty)
                      MediaCollection.rows(
                        tracks: _tracks,
                        scope: reader,
                        actions: TrackActions(
                          current: widget.actions.current,
                          playing: widget.actions.playing,
                          playbackIdentity: widget.actions.playbackIdentity,
                          play: (item) =>
                              () => scope.command(reader, .start, item),
                          favorite: (item) => _saving ? null : () => _favorite(reader, item),
                        ),
                      ),
                    if (_failed || _loading || total == null)
                      FeedInset(top: 16, sliver: SliverToBoxAdapter(child: status))
                    else if (_tracks.length < total)
                      FeedInset(
                        top: 16,
                        sliver: SliverToBoxAdapter(
                          child: TextButton(onPressed: _load, child: Text(s.moreLikes)),
                        ),
                      ),
                  ],
                ),
              ),
              if (removed != null && reader != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            s.removedLike(removed.title),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _saving
                            ? null
                            : () => _favorite(
                                reader,
                                Track(
                                  id: removed.id,
                                  title: removed.title,
                                  artist: removed.artist,
                                  liked: false,
                                ),
                              ),
                        child: Text(s.undo),
                      ),
                    ],
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
