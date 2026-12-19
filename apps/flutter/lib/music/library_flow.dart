import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/top_bar.dart';
import 'audio_import.dart';
import 'media_card.dart';
import 'media_collection.dart';
import 'media_row.dart';
import 'track_actions.dart';

class LibraryFlow extends StatefulWidget {
  const LibraryFlow({
    required this.builder,
    required this.isActive,
    super.key,
    required this.header,
    required this.tracks,
    required this.actions,
  });

  final Widget Function(Widget, TopBarSpec?) builder;
  final bool Function() isActive;
  final double header;
  final List<Track> tracks;
  final TrackActions actions;

  @override
  State<LibraryFlow> createState() => LibraryFlowState();
}

class LibraryFlowState extends State<LibraryFlow> {
  final _scroll = ScrollController();
  final _hub = ScrollController();
  final _pointers = PagePointers();
  bool _visited = false;
  bool _active = false;

  void cancelPointers() => _pointers.cancel();

  void popToRootOrScrollTop() {
    cancelPointers();
    if (pop() || !_hub.hasClients || _hub.offset == 0) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _hub.jumpTo(0);
    } else {
      _hub.animateTo(0, duration: Durations.medium2, curve: Easing.standard);
    }
  }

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
    if (!_detail || !widget.isActive()) return false;
    cancelPointers();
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
    _syncReader();
  }

  @override
  void didUpdateWidget(LibraryFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_active != widget.isActive()) _syncReader();
  }

  void _syncReader() {
    _active = widget.isActive();
    if (!_active) {
      _visit++;
      _removed = null;
      return;
    }
    _visited = true;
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
    if (!mounted || !identical(reader, _reader)) return;
    setState(() {
      _loading = false;
      // Expired pages have no data. The next attachment starts again at zero.
      if (page == null) {
        _failed = true;
        return;
      }
      final count = _total ?? page.overview?.likedTracks;
      if (page.problem != null ||
          count == null ||
          (_tracks.isEmpty && count > 0 && page.tracks.isEmpty)) {
        _failed = true;
        return;
      }
      // A removal can reach SQLite before the new revision reaches the shell.
      _total = page.tracks.isEmpty ? _tracks.length : count;
      _tracks.addAll(page.tracks);
      if (_removed != null && page.tracks.any((item) => item.id == _removed!.id)) {
        _removed = null;
      }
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
      if (!track.liked) {
        if (success) _removed = null;
      } else if (success) {
        // The removal snapshot may arrive before the command reply. A newer
        // page already containing this ID means it was liked again elsewhere.
        final restored = reader != _reader && _tracks.any((item) => item.id == track.id);
        _removed = restored || _reader == null ? null : track;
      }
    });
  }

  @override
  void dispose() {
    _hub.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visited) return widget.builder(const SizedBox.shrink(), null);
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final reader = _reader;
    final scope = MusicLibraryScope.scopeOf(context);
    final total = _total;
    final removed = _removed;
    final status = _failed
        ? Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(s.libraryReadFailed),
              TextButton(onPressed: _load, child: Text(s.retry)),
            ],
          )
        : Semantics(
            liveRegion: true,
            child: Text(s.loadingLibrary, style: theme.textTheme.bodyMedium),
          );
    final entry = total == null
        ? status
        : TileMediaRow(
            first: true,
            last: true,
            tileMinHeight: 64,
            titleMaxLines: 2,
            item: MediaCardItem(
              title: s.likedTracks,
              subtitle: s.trackCount(total),
              semanticLabel: '${s.likedTracks}, ${s.trackCount(total)}',
              icon: Icons.favorite_rounded,
              pressIdentity: ('library-likes', reader),
              onTap: () {
                if (!widget.isActive() || _detail) return;
                cancelPointers();
                setState(() => _detail = true);
              },
            ),
          );
    final page = Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: _detail,
          child: ExcludeFocus(
            excluding: _detail,
            child: TickerMode(
              enabled: !_detail,
              child: AudioImport(
                scroll: _hub,
                header: widget.header,
                tracks: widget.tracks,
                actions: widget.actions,
                likedEntry: total == 0 && widget.tracks.every((t) => t.imported != true)
                    ? null
                    : entry,
              ),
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
                  top: widget.header + 4,
                  key: const PageStorageKey(('music', 'library', 'likes')),
                  slivers: [
                    SliverToBoxAdapter(
                      child: SubpageHeaderBar(
                        title: s.likedTracks,
                        subtitle: total == null ? null : s.trackCount(total),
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

    return _pointers.listen(widget.builder(page, _active && _detail ? _bar(s, scope) : null));
  }

  TopBarSpec _bar(Strings s, MusicLibraryScope? scope) {
    final lead = _tracks.firstOrNull;
    final reader = _reader;
    final actions = widget.actions;
    final excluded = actions.playing ? actions.currentId : null;
    final active = lead != null && lead.id == excluded;
    final visit = _visit;
    bool valid() => mounted && widget.isActive() && _detail && visit == _visit && reader == _reader;
    final total = _total ?? 0;
    final enabled = lead != null && reader != null && scope != null;
    return TopBarSpec.playable(
      s,
      onBack: () {
        if (valid()) pop();
      },
      playbackIdentity: actions.playbackIdentity,
      scope: reader,
      leadId: lead?.id,
      leadActive: active,
      excludedId: excluded,
      leadPlay: !enabled
          ? null
          : () {
              if (valid()) scope.command(reader, .start, lead);
            },
      shuffleAction: !enabled || (active && total == 1)
          ? null
          : () async {
              if (!valid()) return;
              // Draw from all liked tracks, including pages that have not been opened.
              final index = math.Random().nextInt(total);
              final pick = index < _tracks.length
                  ? _tracks[index]
                  : (await reader(index, 1))?.tracks.firstOrNull;
              if (!valid() || pick == null) return;
              final target = pick.id != excluded
                  ? pick
                  : _tracks.where((t) => t.id != excluded).firstOrNull;
              if (target != null) scope.command(reader, .start, target);
            },
    );
  }
}
