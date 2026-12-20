import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import '../ui/top_bar.dart';
import 'audio_import.dart';
import 'listening_feed.dart';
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
  bool _hasHistory = false;
  ListeningView? _view;
  final _activity = <Track>[];
  bool _reading = false;
  bool _readFailed = false;
  bool _more = false;
  int _request = 0;

  void _open(ListeningView? view) {
    if (!widget.isActive() || (_detail && (_view == null || view == _view))) return;
    cancelPointers();
    setState(() {
      _visit++;
      _detail = true;
      _view = view;
      _resetActivity();
    });
  }

  void _resetActivity() {
    _request++;
    _activity.clear();
    _more = _reading = _readFailed = false;
    if (_view != null && _reader != null) _readActivity();
  }

  Future<void> _readActivity() async {
    final reader = _reader;
    final view = _view;
    if (reader == null || view == null || _reading) return;
    final request = ++_request;
    setState(() {
      _reading = true;
      _readFailed = false;
    });
    final history = view == ListeningView.history;
    final page = await reader(_activity.length, history ? 41 : 50, view);
    if (!mounted || request != _request || reader != _reader) return;
    setState(() {
      _reading = false;
      if (page == null || page.problem != null) {
        _readFailed = true;
        return;
      }
      _more = history && page.tracks.length > 40;
      _activity.addAll(page.tracks.take(history ? 40 : 50));
    });
  }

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
      _view = null;
      _resetActivity();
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
    final wasActive = _active;
    _active = widget.isActive();
    if (!_active) {
      _request++;
      _visit++;
      _removed = null;
      return;
    }
    _visited = true;
    final reader = MusicLibraryScope.of(context);
    if (identical(reader, _reader)) {
      // Resume an interrupted page at its original offset, preserving completed pages.
      if (!wasActive && _reading) {
        _reading = false;
        _readActivity();
      }
      return;
    }
    _reader = reader;
    _resetActivity();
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
      if (page.overview != null) _hasHistory = page.overview!.hasHistory == true;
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
      if (visit != _visit || track.listening != null) return;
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
    final view = _view;
    Widget link(String title, IconData icon, ListeningView? target, {String? subtitle}) =>
        TileMediaRow(
          first: target == null,
          last: !_hasHistory || target == ListeningView.days30,
          tileMinHeight: 64,
          titleMaxLines: 2,
          item: MediaCardItem(
            title: title,
            subtitle: subtitle,
            semanticLabel: subtitle == null ? title : '$title, $subtitle',
            icon: icon,
            pressIdentity: ('library', target, reader),
            onTap: () => _open(target),
          ),
        );
    final entry = total == null
        ? status
        : Column(
            children: [
              link(s.likedTracks, Icons.favorite_rounded, null, subtitle: s.trackCount(total)),
              if (_hasHistory) ...[
                const SizedBox(height: AppSpace.groupGap),
                link(s.listeningHistory, Icons.history_rounded, ListeningView.history),
                const SizedBox(height: AppSpace.groupGap),
                link(s.myTop, Icons.leaderboard_rounded, ListeningView.days30),
              ],
            ],
          );
    final actions = TrackActions(
      current: widget.actions.current,
      playing: widget.actions.playing,
      playbackIdentity: widget.actions.playbackIdentity,
      play: (item) =>
          reader == null || scope == null ? null : () => scope.command(reader, .start, item),
      favorite: (item) => _saving || reader == null ? null : () => _favorite(reader, item),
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
                likedEntry:
                    total == 0 && !_hasHistory && widget.tracks.every((t) => t.imported != true)
                    ? null
                    : entry,
              ),
            ),
          ),
        ),
        if (view != null)
          ListeningFeed(
            key: PageStorageKey(('music', 'library', view)),
            scroll: _scroll,
            header: widget.header,
            view: view,
            onChange: _open,
            tracks: _activity,
            actions: actions,
            scope: reader,
            busy: _reading || reader == null,
            failed: _readFailed,
            more: _more,
            load: _readActivity,
          )
        else if (_detail)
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
                      MediaCollection.rows(tracks: _tracks, scope: reader, actions: actions),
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
    final tracks = _view == null ? _tracks : _activity;
    final lead = tracks.firstOrNull;
    final reader = _reader;
    final actions = widget.actions;
    final excluded = actions.playing ? actions.currentId : null;
    final active = lead != null && lead.id == excluded;
    final visit = _visit;
    bool valid() => mounted && widget.isActive() && _detail && visit == _visit && reader == _reader;
    final total = _view == null ? _total ?? 0 : tracks.length;
    final history = _view == ListeningView.history;
    final enabled = lead != null && reader != null && scope != null;
    return TopBarSpec.playable(
      s,
      onBack: () {
        if (valid()) pop();
      },
      playbackIdentity: actions.playbackIdentity,
      scope: (reader, _view, visit),
      leadId: lead?.id,
      leadActive: active,
      excludedId: excluded,
      leadPlay: !enabled
          ? null
          : () {
              if (valid()) scope.command(reader, .start, lead);
            },
      shuffleAction:
          !enabled ||
              (active && !_more && total == tracks.length && tracks.every((t) => t.id == excluded))
          ? null
          : () async {
              if (!valid()) return;
              if (history) {
                final pick = (await reader(0, 1, .shuffleHistory, excluded))?.tracks.firstOrNull;
                if (valid() && pick != null) scope.command(reader, .start, pick);
                return;
              }
              // Liked tracks may include pages that have not been opened.
              final index = math.Random().nextInt(total);
              final pick = index < tracks.length
                  ? tracks[index]
                  : (await reader(index, 1))?.tracks.firstOrNull;
              if (!valid() || pick == null) return;
              final target = pick.id != excluded
                  ? pick
                  : tracks.where((t) => t.id != excluded).firstOrNull;
              if (target != null) scope.command(reader, .start, target);
            },
    );
  }
}
