import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import '../ui/top_bar.dart';
import 'media_card.dart';
import 'media_collection.dart';
import 'media_row.dart';
import 'playlist_detail_strings.dart';
import 'playlist_editor.dart';
import 'track_actions.dart';

typedef _BoundedRefreshResult<P, T> = ({
  PlaybackProblem? problem,
  List<T> items,
  bool more,
  P? firstPage,
});
typedef _PlaylistNotice = ({String message, PlaylistNoticeTone tone});

/// Stateful playlist detail and inline editor view.
///
/// Consumes [MusicLibraryScope] for reads, edits, candidate track pagination,
/// full-playlist shuffle, and guarded playback/favorite commands. Exposes
/// [PlaylistDetailState.pop] for system back integration from parent flows.
class PlaylistDetail extends StatefulWidget {
  const PlaylistDetail({
    super.key,
    required this.playlistId,
    required this.header,
    required this.actions,
    required this.isActive,
    required this.builder,
    required this.onBack,
    required this.onDeleted,
  });

  final String playlistId;
  final double header;
  final TrackActions actions;
  final bool Function() isActive;
  final Widget Function(Widget, TopBarSpec?) builder;
  final VoidCallback onBack;
  final VoidCallback onDeleted;

  @override
  State<PlaylistDetail> createState() => PlaylistDetailState();
}

class PlaylistDetailState extends State<PlaylistDetail> {
  static const _pageSize = 40;
  static const _maxPageLimit = 100;

  final _scroll = _RestorableScrollController();
  final _editScroll = ScrollController(keepScrollOffset: false);
  final _pickerScroll = ScrollController(keepScrollOffset: false);
  final _dragProxyKey = GlobalKey();
  final _reorderListKey = GlobalKey<SliverReorderableListState>(
    debugLabel: 'playlist-reorder-list',
  );
  final _topBarSolid = ValueNotifier<double>(1.0);
  final _pointers = PagePointers();
  double? _savedDetailOffset;

  bool _active = false;
  MusicReader? _reader;
  MusicLibrary? _library;
  int _visit = 0;

  // Playlist page state.
  MusicPlaylist? _playlist;
  final _tracks = <Track>[];
  bool _loading = false;
  bool _refreshing = false;
  bool _retryReplace = false;
  bool _failed = false;
  bool _notFound = false;
  bool _more = false;
  int _request = 0;

  // Inner editor and mode state.
  bool _editing = false;
  bool _renaming = false;
  String? _renameBaseVersion;
  bool _confirmingDelete = false;
  String? _deleteBaseVersion;
  bool _picking = false;

  // Mutation, drag, and playback guards.
  bool _mutating = false;
  bool _syncingEdit = false;
  bool _favoriting = false;
  bool _favoriteError = false;
  bool _shuffling = false;
  bool _dragging = false;
  bool _dropPending = false;
  int? _dragStartIndex;
  String? _dragVersion;
  String? _dragTrackId;
  int? _dragVisit;
  String? _dragPlaylistId;
  int _dragGeneration = 0;
  bool _pendingExternalRefresh = false;

  _PlaylistNotice? _notice;

  // Candidate track picker state.
  final _pickerTracks = <Track>[];
  final _pickerAddedCounts = <String, int>{};
  bool _pickerLoading = false;
  bool _pickerRefreshing = false;
  bool _pickerRetryReplace = false;
  bool _pickerFailed = false;
  bool _pickerMore = false;
  int _pickerRequest = 0;
  _PlaylistNotice? _pickerNotice;

  // Hero collapse tracking for top-bar solidity.
  bool? _overPhoto;
  double? _heroRange;
  bool? _reduced;
  bool _solidSyncScheduled = false;

  bool get _canMutate =>
      !_mutating && !_syncingEdit && _playlist != null && _reader != null && _library != null;

  void cancelPointers() => _pointers.cancel();

  /// Handles inner editor modes (delete confirm -> rename -> picker -> edit)
  /// and returns `false` at the root detail view.
  bool pop() {
    if (!mounted || !widget.isActive()) return false;
    if (_confirmingDelete) {
      _clearDragState(cancelListDrag: true);
      cancelPointers();
      setState(() {
        _visit++;
        _confirmingDelete = false;
        _deleteBaseVersion = null;
      });
      _flushPendingExternalRefresh();
      return true;
    }
    if (_renaming) {
      _clearDragState(cancelListDrag: true);
      cancelPointers();
      setState(() {
        _visit++;
        _renaming = false;
        _renameBaseVersion = null;
      });
      _flushPendingExternalRefresh();
      return true;
    }
    if (_picking) {
      cancelPointers();
      setState(() {
        _visit++;
        _closePickerState();
      });
      _scheduleTopBarSolidSync();
      return true;
    }
    if (_editing) {
      _exitEditMode();
      return true;
    }
    cancelPointers();
    return false;
  }

  void _scheduleCancelReorder() {
    final generation = _dragGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _dragGeneration) return;
      _reorderListKey.currentState?.cancelReorder();
    });
  }

  void _clearDragState({bool cancelListDrag = false}) {
    final wasDragging = _dragging || _dropPending;
    _dragGeneration++;
    _dragging = false;
    _dropPending = false;
    _dragStartIndex = null;
    _dragVersion = null;
    _dragTrackId = null;
    _dragVisit = null;
    _dragPlaylistId = null;
    if (cancelListDrag && wasDragging) {
      _scheduleCancelReorder();
    }
  }

  void _flushPendingExternalRefresh() {
    if (!_pendingExternalRefresh) return;
    if (!mounted || !_active || !widget.isActive() || _reader == null || _library == null) {
      return;
    }
    _pendingExternalRefresh = false;
    _readPlaylist(replace: _tracks.isNotEmpty || _playlist != null, force: true);
  }

  void _closePickerState() {
    _picking = false;
    _pickerRequest++;
    _pickerTracks.clear();
    _pickerAddedCounts.clear();
    _pickerLoading = false;
    _pickerRefreshing = false;
    _pickerRetryReplace = false;
    _pickerFailed = false;
    _pickerMore = false;
    _pickerNotice = null;
  }

  Track _withPlaylistId(Track track) => track.playlistId == widget.playlistId
      ? track
      : Track(
          id: track.id,
          title: track.title,
          artist: track.artist,
          liked: track.liked,
          artworkAsset: track.artworkAsset,
          imported: track.imported,
          listening: track.listening,
          discNumber: track.discNumber,
          trackNumber: track.trackNumber,
          parentId: track.parentId,
          playlistId: widget.playlistId,
        );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncReader();
  }

  @override
  void didUpdateWidget(PlaylistDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playlistId != widget.playlistId) {
      _resetAllForPlaylistChange();
      cancelPointers();
      _syncReader(forceLoad: true);
      return;
    }
    if (_active != widget.isActive()) {
      _syncReader();
    }
  }

  void _resetAllForPlaylistChange() {
    _visit++;
    _request++;
    _playlist = null;
    _tracks.clear();
    _loading = false;
    _refreshing = false;
    _retryReplace = false;
    _failed = false;
    _notFound = false;
    _more = false;
    _editing = false;
    _renaming = false;
    _renameBaseVersion = null;
    _confirmingDelete = false;
    _deleteBaseVersion = null;
    _mutating = false;
    _syncingEdit = false;
    _favoriting = false;
    _favoriteError = false;
    _shuffling = false;
    _clearDragState(cancelListDrag: true);
    _pendingExternalRefresh = false;
    _notice = null;
    _closePickerState();
    _overPhoto = null;
    _heroRange = null;
    _resetScrollState();
    _topBarSolid.value = 1.0;
  }

  void _syncReader({bool forceLoad = false}) {
    final wasActive = _active;
    _active = widget.isActive();
    final scope = MusicLibraryScope.scopeOf(context);
    _library = scope?.notifier;
    if (!_active) {
      _clearDragState(cancelListDrag: true);
      cancelPointers();
      _request++;
      _pickerRequest++;
      _visit++;
      _favoriting = false;
      _favoriteError = false;
      _shuffling = false;
      _syncingEdit = false;
      return;
    }

    final reader = scope?.notifier?.value;
    if (!forceLoad && identical(reader, _reader)) {
      if (!wasActive) {
        if (_pendingExternalRefresh && reader != null) {
          _flushPendingExternalRefresh();
        } else if (_loading) {
          final refreshing = _refreshing;
          _loading = false;
          _refreshing = false;
          _readPlaylist(replace: refreshing);
        }
        if (_picking && _pickerLoading) {
          final refreshing = _pickerRefreshing;
          _pickerLoading = false;
          _pickerRefreshing = false;
          _readCandidates(replace: refreshing);
        }
      }
      return;
    }

    _reader = reader;
    _favoriteError = false;
    _shuffling = false;

    if (reader == null) {
      _visit++;
      _request++;
      _pickerRequest++;
      _playlist = null;
      _tracks.clear();
      _loading = false;
      _refreshing = false;
      _retryReplace = false;
      _failed = false;
      _notFound = false;
      _more = false;
      _mutating = false;
      _syncingEdit = false;
      _clearDragState(cancelListDrag: true);
      _pendingExternalRefresh = false;
      _pickerTracks.clear();
      _pickerLoading = false;
      _pickerRefreshing = false;
      _pickerRetryReplace = false;
      _pickerFailed = false;
      _pickerMore = false;
      _savedDetailOffset = null;
      _scroll.resetInitialOffset();
      _topBarSolid.value = 1.0;
      return;
    }

    if (_dragging) {
      // Hold displayed version and list steady until the active drag finishes
      // so mid-drag external edits trigger CAS conflict detection cleanly.
      _pendingExternalRefresh = true;
      return;
    }

    final replace = _tracks.isNotEmpty || _playlist != null;
    _pendingExternalRefresh = false;
    _request++;
    _loading = false;
    _refreshing = false;
    _failed = false;
    _retryReplace = false;
    _readPlaylist(replace: replace);

    if (_picking) {
      final replacePicker = _pickerTracks.isNotEmpty;
      _pickerRequest++;
      _pickerLoading = false;
      _pickerRefreshing = false;
      _pickerFailed = false;
      _pickerRetryReplace = false;
      _readCandidates(replace: replacePicker);
    }
  }

  Future<_BoundedRefreshResult<P, T>?> _fetchBoundedRefresh<P, T>({
    required int desiredCount,
    required bool Function() stale,
    required Future<P?> Function(int offset, int limit) fetchPage,
    required PlaybackProblem? Function(P page) problemOf,
    required List<T> Function(P page) itemsOf,
  }) async {
    final targetCount = math.max(_pageSize, desiredCount);
    final staged = <T>[];
    P? firstPage;
    var more = false;
    while (staged.length < targetCount) {
      final remaining = targetCount - staged.length;
      final chunkTarget = math.min(_maxPageLimit - 1, remaining);
      final offset = staged.length;
      final page = await fetchPage(offset, chunkTarget + 1);
      if (stale()) return null;
      // Null replies are expired reads; await the upcoming revision without failing.
      if (page == null) return null;
      final problem = problemOf(page);
      if (problem != null) {
        return (problem: problem, items: <T>[], more: false, firstPage: null);
      }
      if (offset == 0) firstPage = page;
      final items = itemsOf(page);
      final pageHasMore = items.length > chunkTarget;
      staged.addAll(items.take(chunkTarget));
      more = pageHasMore;
      if (!pageHasMore) break;
    }
    return (problem: null, items: staged, more: more, firstPage: firstPage);
  }

  Future<void> _readPlaylist({
    bool replace = false,
    bool retry = false,
    bool force = false,
    int extraCount = 0,
  }) async {
    final reader = _reader;
    final library = _library;
    final playlistId = widget.playlistId;
    if (reader == null || library == null) return;
    if (!force && _loading) return;
    if (!retry && !replace && !force && _failed) return;
    final request = ++_request;
    if (replace) _pendingExternalRefresh = false;

    bool stale() =>
        !mounted ||
        !_active ||
        !widget.isActive() ||
        request != _request ||
        !identical(reader, _reader) ||
        widget.playlistId != playlistId;

    setState(() {
      _loading = true;
      _refreshing = replace;
      _failed = false;
      if (!replace) _notFound = false;
    });

    final List<Track> staged;
    final bool more;
    MusicPlaylist? nextPlaylist;

    if (replace) {
      final result = await _fetchBoundedRefresh<PlaylistPage, Track>(
        desiredCount: _tracks.length + extraCount,
        stale: stale,
        fetchPage: (offset, limit) => library.playlistPage(reader, playlistId, offset, limit),
        problemOf: (page) => page.problem,
        itemsOf: (page) => page.tracks,
      );
      if (result == null) return;
      if (_dragging) {
        _loading = false;
        _refreshing = false;
        _syncingEdit = false;
        _pendingExternalRefresh = true;
        return;
      }
      if (result.problem != null && result.problem != PlaybackProblem.unavailable) {
        setState(() {
          _loading = false;
          _refreshing = false;
          _syncingEdit = false;
          _failed = true;
          _retryReplace = true;
        });
        return;
      }
      nextPlaylist = result.firstPage?.playlist;
      staged = [for (final track in result.items) _withPlaylistId(track)];
      more = result.more;
    } else {
      final offset = _tracks.length;
      final page = await library.playlistPage(reader, playlistId, offset, _pageSize + 1);
      if (stale()) return;
      // Null replies are expired reads; await the upcoming revision without failing.
      if (page == null) return;
      if (_dragging) {
        _loading = false;
        _refreshing = false;
        _syncingEdit = false;
        _pendingExternalRefresh = true;
        return;
      }
      if (page.problem != null && page.problem != PlaybackProblem.unavailable) {
        setState(() {
          _loading = false;
          _refreshing = false;
          _syncingEdit = false;
          _failed = true;
          _retryReplace = false;
        });
        return;
      }
      nextPlaylist = page.playlist;
      staged = [for (final track in page.tracks.take(_pageSize)) _withPlaylistId(track)];
      more = page.tracks.length > _pageSize;
    }

    if (nextPlaylist == null) {
      _savedDetailOffset = null;
      _scroll.resetInitialOffset();
      setState(() {
        _loading = false;
        _refreshing = false;
        _retryReplace = false;
        _syncingEdit = false;
        _failed = false;
        _notFound = true;
        _playlist = null;
        _tracks.clear();
        _more = false;
        _editing = false;
        _renaming = false;
        _renameBaseVersion = null;
        _confirmingDelete = false;
        _deleteBaseVersion = null;
        _closePickerState();
      });
      _topBarSolid.value = 1.0;
      return;
    }

    setState(() {
      _loading = false;
      _refreshing = false;
      _retryReplace = false;
      _syncingEdit = false;
      _failed = false;
      _notFound = false;
      _playlist = nextPlaylist;
      _more = more;
      if (replace) {
        _tracks
          ..clear()
          ..addAll(staged);
      } else {
        _tracks.addAll(staged);
      }
    });
    _scheduleTopBarSolidSync();
  }

  Future<void> _readCandidates({bool replace = false, bool retry = false}) async {
    final reader = _reader;
    final library = _library;
    if (reader == null || library == null || !_picking || _pickerLoading) return;
    if (!retry && !replace && _pickerFailed) return;
    final request = ++_pickerRequest;

    bool stale() =>
        !mounted ||
        !_active ||
        !_picking ||
        request != _pickerRequest ||
        !identical(reader, _reader);

    setState(() {
      _pickerLoading = true;
      _pickerRefreshing = replace;
      _pickerFailed = false;
    });

    final List<Track> staged;
    final bool more;

    if (replace) {
      final result = await _fetchBoundedRefresh<MusicPage, Track>(
        desiredCount: _pickerTracks.length,
        stale: stale,
        fetchPage: (offset, limit) => library.playlistCandidates(reader, offset, limit),
        problemOf: (page) => page.problem,
        itemsOf: (page) => page.tracks,
      );
      if (result == null) return;
      if (result.problem != null) {
        setState(() {
          _pickerLoading = false;
          _pickerRefreshing = false;
          _pickerFailed = true;
          _pickerRetryReplace = true;
        });
        return;
      }
      staged = result.items;
      more = result.more;
    } else {
      final offset = _pickerTracks.length;
      final page = await library.playlistCandidates(reader, offset, _pageSize + 1);
      if (stale()) return;
      if (page == null) return;
      if (page.problem != null) {
        setState(() {
          _pickerLoading = false;
          _pickerRefreshing = false;
          _pickerFailed = true;
          _pickerRetryReplace = false;
        });
        return;
      }
      staged = page.tracks.take(_pageSize).toList();
      more = page.tracks.length > _pageSize;
    }

    setState(() {
      _pickerLoading = false;
      _pickerRefreshing = false;
      _pickerRetryReplace = false;
      _pickerFailed = false;
      _pickerMore = more;
      if (replace) {
        _pickerTracks
          ..clear()
          ..addAll(staged);
      } else {
        _pickerTracks.addAll(staged);
      }
    });
  }

  void _enterEditMode() {
    if (!widget.isActive() || _playlist == null || _editing) return;
    cancelPointers();
    _savedDetailOffset = _currentScrollOffset();
    setState(() {
      _visit++;
      _editing = true;
      _notice = null;
    });
    _topBarSolid.value = 1.0;
  }

  void _exitEditMode() {
    if (!mounted || !_active || !widget.isActive() || !_editing) return;
    _clearDragState(cancelListDrag: true);
    cancelPointers();
    final restoreOffset = _savedDetailOffset ?? 0.0;
    _savedDetailOffset = null;
    _scroll.setNextInitialOffset(restoreOffset);
    setState(() {
      _visit++;
      _editing = false;
      _renaming = false;
      _renameBaseVersion = null;
      _confirmingDelete = false;
      _deleteBaseVersion = null;
    });
    _publishTopBarSolid(restoreOffset);
    _scheduleTopBarSolidSync();
    _flushPendingExternalRefresh();
  }

  void _openRename() {
    final playlist = _playlist;
    if (!widget.isActive() || playlist == null || _mutating || _syncingEdit) return;
    _clearDragState(cancelListDrag: true);
    cancelPointers();
    setState(() {
      _visit++;
      _confirmingDelete = false;
      _deleteBaseVersion = null;
      _renaming = true;
      _renameBaseVersion = playlist.version;
      _notice = null;
    });
    _flushPendingExternalRefresh();
  }

  void _openDeleteConfirm() {
    final playlist = _playlist;
    if (!widget.isActive() || playlist == null || _mutating || _syncingEdit) return;
    _clearDragState(cancelListDrag: true);
    cancelPointers();
    setState(() {
      _visit++;
      _renaming = false;
      _renameBaseVersion = null;
      _confirmingDelete = true;
      _deleteBaseVersion = playlist.version;
      _notice = null;
    });
    _flushPendingExternalRefresh();
  }

  void _openPicker() {
    if (!widget.isActive() ||
        _playlist == null ||
        _reader == null ||
        _library == null ||
        _picking) {
      return;
    }
    _clearDragState(cancelListDrag: true);
    cancelPointers();
    setState(() {
      _visit++;
      _renaming = false;
      _renameBaseVersion = null;
      _confirmingDelete = false;
      _deleteBaseVersion = null;
      _picking = true;
      _pickerTracks.clear();
      _pickerAddedCounts.clear();
      _pickerNotice = null;
      _pickerFailed = false;
      _pickerMore = false;
      _pickerLoading = false;
      _pickerRefreshing = false;
      _pickerRetryReplace = false;
      _pickerRequest++;
    });
    _topBarSolid.value = 1.0;
    _flushPendingExternalRefresh();
    _readCandidates();
  }

  bool _submitEdit(
    PlaylistEdit edit, {
    String? addedTrackId,
    String? addedTrackTitle,
    ({int fromIndex, int toIndex})? optimisticMove,
    bool ensureExtraLoaded = false,
  }) {
    final reader = _reader;
    final library = _library;
    if (!mounted || !_active || !widget.isActive() || reader == null || library == null) {
      return false;
    }
    if (_mutating || _syncingEdit) return false;

    List<Track>? rollbackTracks;
    if (optimisticMove != null) {
      final (:fromIndex, :toIndex) = optimisticMove;
      if (fromIndex < 0 ||
          fromIndex >= _tracks.length ||
          toIndex < 0 ||
          toIndex >= _tracks.length ||
          fromIndex == toIndex) {
        return false;
      }
      rollbackTracks = List<Track>.of(_tracks);
    }

    final hadPendingRefresh = _pendingExternalRefresh;
    _pendingExternalRefresh = false;

    final s = Strings.of(context);
    setState(() {
      _mutating = true;
      _notice = null;
      if (_picking) _pickerNotice = null;
      _favoriteError = false;
      if (optimisticMove != null) {
        final moved = _tracks.removeAt(optimisticMove.fromIndex);
        _tracks.insert(optimisticMove.toIndex, moved);
      }
    });

    unawaited(
      _completeEdit(
        startReader: reader,
        library: library,
        edit: edit,
        strings: s,
        addedTrackId: addedTrackId,
        addedTrackTitle: addedTrackTitle,
        rollbackTracks: rollbackTracks,
        ensureExtraLoaded: ensureExtraLoaded,
        hadPendingRefresh: hadPendingRefresh,
      ),
    );
    return true;
  }

  Future<void> _completeEdit({
    required MusicReader startReader,
    required MusicLibrary library,
    required PlaylistEdit edit,
    required Strings strings,
    String? addedTrackId,
    String? addedTrackTitle,
    List<Track>? rollbackTracks,
    bool ensureExtraLoaded = false,
    bool hadPendingRefresh = false,
  }) async {
    final sentVersion = edit.version;
    final result = await library.editPlaylist(startReader, edit);
    if (!mounted || widget.playlistId != edit.id) return;

    final isActive = _active && widget.isActive();

    if (result == null) {
      setState(() {
        _mutating = false;
        if (rollbackTracks != null && identical(_reader, startReader)) {
          _tracks
            ..clear()
            ..addAll(rollbackTracks);
        }
      });
      if (_reader != null && isActive) {
        _readPlaylist(replace: _tracks.isNotEmpty || _playlist != null, force: true);
      } else if (_reader != null) {
        _pendingExternalRefresh = true;
      }
      return;
    }

    if (result.problem != null) {
      final notice = (message: strings.playlistEditFailed, tone: PlaylistNoticeTone.error);
      setState(() {
        _mutating = false;
        if (rollbackTracks != null && identical(_reader, startReader)) {
          _tracks
            ..clear()
            ..addAll(rollbackTracks);
        }
        _notice = notice;
        if (_picking) _pickerNotice = notice;
      });
      if (hadPendingRefresh && _reader != null) {
        _pendingExternalRefresh = true;
      }
      return;
    }

    if (result.stale) {
      final notice = (message: strings.playlistConflict, tone: PlaylistNoticeTone.conflict);
      setState(() {
        _mutating = false;
        _renaming = false;
        _renameBaseVersion = null;
        _confirmingDelete = false;
        _deleteBaseVersion = null;
        if (rollbackTracks != null && identical(_reader, startReader)) {
          _tracks
            ..clear()
            ..addAll(rollbackTracks);
        }
        _notice = notice;
        if (_picking) _pickerNotice = notice;
      });
      if (_reader != null && isActive) {
        _readPlaylist(replace: true, force: true);
      } else if (_reader != null) {
        _pendingExternalRefresh = true;
      }
      return;
    }

    if (edit.action == PlaylistAction.delete) {
      _savedDetailOffset = null;
      _scroll.resetInitialOffset();
      setState(() {
        _mutating = false;
        _confirmingDelete = false;
        _deleteBaseVersion = null;
      });
      widget.onDeleted();
      return;
    }

    final revisionAlreadyAdvanced = !identical(_reader, startReader);
    final alreadyLoadedNextVersion =
        revisionAlreadyAdvanced && !_loading && _playlist?.version != sentVersion;
    final refreshAlreadyInFlight = revisionAlreadyAdvanced && _loading && _refreshing;

    setState(() {
      _mutating = false;
      if (edit.action == PlaylistAction.rename) {
        _renaming = false;
        _renameBaseVersion = null;
      }
      if (edit.action == PlaylistAction.append && addedTrackId != null) {
        _pickerAddedCounts[addedTrackId] = (_pickerAddedCounts[addedTrackId] ?? 0) + 1;
        if (addedTrackTitle != null) {
          _pickerNotice = (
            message: strings.playlistPickerAdded(addedTrackTitle),
            tone: PlaylistNoticeTone.info,
          );
        }
      }
      _syncingEdit = !alreadyLoadedNextVersion && _reader != null && isActive;
    });

    if (!alreadyLoadedNextVersion && !refreshAlreadyInFlight && _reader != null) {
      if (isActive) {
        _readPlaylist(replace: true, force: true, extraCount: ensureExtraLoaded && !_more ? 1 : 0);
      } else {
        _pendingExternalRefresh = true;
      }
    }
  }

  void _renamePlaylist(String title) {
    final version = _renameBaseVersion ?? _playlist?.version;
    if (version == null) return;
    _submitEdit(
      PlaylistEdit(
        action: PlaylistAction.rename,
        id: widget.playlistId,
        version: version,
        title: title,
      ),
    );
  }

  void _deletePlaylist() {
    final version = _deleteBaseVersion ?? _playlist?.version;
    if (version == null) return;
    _submitEdit(
      PlaylistEdit(action: PlaylistAction.delete, id: widget.playlistId, version: version),
    );
  }

  void _appendTrack(Track track) {
    final version = _playlist?.version;
    if (version == null) return;
    _submitEdit(
      PlaylistEdit(
        action: PlaylistAction.append,
        id: widget.playlistId,
        version: version,
        trackId: track.id,
      ),
      addedTrackId: track.id,
      addedTrackTitle: track.title,
      ensureExtraLoaded: true,
    );
  }

  void _removeAt(int position, {String? versionOverride}) {
    final version = versionOverride ?? _playlist?.version;
    if (version == null || position < 0) return;
    final sameVersion = version == _playlist?.version;
    if (sameVersion && position >= _tracks.length) return;
    _submitEdit(
      PlaylistEdit(
        action: PlaylistAction.remove,
        id: widget.playlistId,
        version: version,
        position: position,
      ),
    );
  }

  bool _moveOccurrence(int fromIndex, int toIndex, {String? versionOverride}) {
    final version = versionOverride ?? _playlist?.version;
    if (version == null || fromIndex < 0 || toIndex < 0 || fromIndex == toIndex) {
      return false;
    }
    final sameVersion = version == _playlist?.version;
    if (sameVersion && (fromIndex >= _tracks.length || toIndex >= _tracks.length)) {
      return false;
    }
    return _submitEdit(
      PlaylistEdit(
        action: PlaylistAction.move,
        id: widget.playlistId,
        version: version,
        position: fromIndex,
        target: toIndex,
      ),
      optimisticMove: sameVersion ? (fromIndex: fromIndex, toIndex: toIndex) : null,
    );
  }

  void _handleEditRowAction(
    PlaylistEditRowSelection selection, {
    required int openedVisit,
    required String openedPlaylistId,
  }) {
    final playlist = _playlist;
    if (!mounted ||
        !_active ||
        !widget.isActive() ||
        !_editing ||
        _picking ||
        openedVisit != _visit ||
        openedPlaylistId != widget.playlistId ||
        playlist == null ||
        !_canMutate) {
      return;
    }

    final (:action, :version, :index, :trackId) = selection;
    final sameVersion = version == playlist.version;
    if (sameVersion) {
      // Occurrence-exact guard: refuse to mutate if the displayed slot no
      // longer holds the track captured when the menu opened.
      if (index < 0 || index >= _tracks.length || _tracks[index].id != trackId) {
        final s = Strings.of(context);
        setState(() {
          _notice = (message: s.playlistConflict, tone: PlaylistNoticeTone.conflict);
        });
        _readPlaylist(replace: true, force: true);
        return;
      }
    }

    switch (action) {
      case PlaylistEditRowAction.moveUp:
        if (index <= 0) return;
        _moveOccurrence(index, index - 1, versionOverride: version);
      case PlaylistEditRowAction.moveDown:
        if (sameVersion && index >= _tracks.length - 1) return;
        _moveOccurrence(index, index + 1, versionOverride: version);
      case PlaylistEditRowAction.remove:
        _removeAt(index, versionOverride: version);
    }
  }

  void _onReorderStart(int index) {
    final version = _playlist?.version;
    if (!mounted ||
        !_active ||
        !widget.isActive() ||
        !_editing ||
        _picking ||
        !_canMutate ||
        version == null ||
        index < 0 ||
        index >= _tracks.length) {
      _clearDragState();
      _scheduleCancelReorder();
      return;
    }
    _dragGeneration++;
    _dragging = true;
    _dropPending = false;
    _dragStartIndex = index;
    _dragVersion = version;
    _dragTrackId = _tracks[index].id;
    _dragVisit = _visit;
    _dragPlaylistId = widget.playlistId;
  }

  void _onReorderEnd(int _) {
    if (!_dragging || !_active || !widget.isActive() || !_editing || _picking) {
      _clearDragState(cancelListDrag: true);
      _flushPendingExternalRefresh();
      return;
    }
    // Edge scrolling can still change the destination during the drop animation.
    // Flutter removes the proxy without calling onReorderItem for a final no-op.
    _dropPending = true;
    final generation = _dragGeneration;
    void finishDrop(Duration _) {
      if (!mounted || generation != _dragGeneration || !_dropPending) return;
      if (_dragProxyKey.currentContext != null) {
        WidgetsBinding.instance.addPostFrameCallback(finishDrop);
        return;
      }
      _clearDragState();
      _flushPendingExternalRefresh();
    }

    WidgetsBinding.instance.addPostFrameCallback(finishDrop);
  }

  void _onPointerCancel() {
    if (!_dragging || _dropPending) return;
    _clearDragState();
    _flushPendingExternalRefresh();
  }

  void _onReorderItem(int oldIndex, int targetIndex) {
    final capturedVersion = _dragVersion;
    final capturedTrackId = _dragTrackId;
    final dragValid =
        _dragging &&
        capturedVersion != null &&
        capturedTrackId != null &&
        _dragStartIndex == oldIndex &&
        _dragVisit == _visit &&
        _dragPlaylistId == widget.playlistId;
    _clearDragState();

    if (!dragValid ||
        !mounted ||
        !_active ||
        !widget.isActive() ||
        !_editing ||
        _picking ||
        capturedVersion != _playlist?.version ||
        oldIndex == targetIndex ||
        oldIndex < 0 ||
        oldIndex >= _tracks.length ||
        targetIndex < 0 ||
        targetIndex >= _tracks.length ||
        _tracks[oldIndex].id != capturedTrackId) {
      _flushPendingExternalRefresh();
      return;
    }

    final submitted = _moveOccurrence(oldIndex, targetIndex, versionOverride: capturedVersion);
    if (!submitted) {
      _flushPendingExternalRefresh();
    }
  }

  Future<void> _favoriteTrack(MusicReader reader, Track track) async {
    if (_favoriting || !widget.isActive()) return;
    final scope = MusicLibraryScope.scopeOf(context);
    if (scope == null || !identical(reader, _reader)) return;
    final visit = _visit;
    setState(() {
      _favoriting = true;
      _favoriteError = false;
    });
    final ok = await scope.command(reader, PlaybackAction.favorite, _withPlaylistId(track));
    if (!mounted) return;
    setState(() {
      _favoriting = false;
      if (!ok && visit == _visit && widget.isActive() && identical(reader, _reader)) {
        _favoriteError = true;
      }
    });
  }

  double _currentScrollOffset() {
    final position = _scroll.positions.firstOrNull;
    if (position == null || !position.hasPixels) return 0.0;
    if (position.hasContentDimensions) {
      return position.pixels.clamp(position.minScrollExtent, position.maxScrollExtent).toDouble();
    }
    return math.max(0.0, position.pixels);
  }

  void _resetScrollState() {
    _savedDetailOffset = null;
    _scroll.resetInitialOffset();
    _jumpControllerToTop(_scroll);
    _jumpControllerToTop(_editScroll);
  }

  void _jumpControllerToTop(ScrollController controller) {
    if (!controller.hasClients) return;
    for (final position in List<ScrollPosition>.of(controller.positions)) {
      if (position.hasPixels && position.pixels != 0.0) {
        position.jumpTo(0.0);
      }
    }
  }

  void _scheduleTopBarSolidSync() {
    if (_solidSyncScheduled) return;
    _solidSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _solidSyncScheduled = false;
      if (!mounted) return;
      _publishTopBarSolid(_currentScrollOffset());
    });
  }

  void _publishTopBarSolid(double offset) {
    if (_editing || _picking || _playlist == null) {
      if (_topBarSolid.value != 1.0) _topBarSolid.value = 1.0;
      return;
    }
    final overPhoto = _overPhoto;
    final heroRange = _heroRange;
    final reduced = _reduced;
    if (overPhoto == null || heroRange == null || reduced == null) return;
    final next = _PlaylistHeroDelegate.topBarSolidFor(
      overPhoto: overPhoto,
      shrinkOffset: offset,
      range: heroRange,
      reduced: reduced,
    );
    if (_topBarSolid.value != next) {
      _topBarSolid.value = next;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _editScroll.dispose();
    _pickerScroll.dispose();
    _topBarSolid.dispose();
    super.dispose();
  }

  TopBarSpec _buildTopBar(Strings s, MusicLibraryScope? scope) {
    final reader = _reader;
    final visit = _visit;
    final playlistId = widget.playlistId;

    bool valid() =>
        mounted &&
        widget.isActive() &&
        visit == _visit &&
        widget.playlistId == playlistId &&
        identical(reader, _reader);

    void onBack() {
      if (!mounted || !widget.isActive()) return;
      if (pop()) return;
      widget.onBack();
    }

    if (_picking) {
      return TopBarSpec(onBack: onBack, solid: _topBarSolid);
    }

    if (_editing) {
      return TopBarSpec(
        onBack: onBack,
        solid: _topBarSolid,
        trailingActions: [
          TopBarIconAction(
            key: const ValueKey('top-bar-playlist-add'),
            tooltip: s.playlistAddTracks,
            icon: Icons.add_rounded,
            actionIdentity: ('playlist-edit-add', playlistId, visit, _canMutate),
            onPressed: _canMutate
                ? () {
                    if (valid()) _openPicker();
                  }
                : null,
          ),
          TopBarIconAction(
            key: const ValueKey('top-bar-playlist-done'),
            tooltip: s.playlistDone,
            icon: Icons.check_rounded,
            actionIdentity: ('playlist-edit-done', playlistId, visit),
            onPressed: () {
              if (valid()) _exitEditMode();
            },
          ),
        ],
      );
    }

    final playlist = _playlist;
    final lead = _tracks.firstOrNull;
    final actions = widget.actions;
    final excluded = actions.playing ? actions.currentId : null;
    final leadActive = lead != null && lead.id == excluded;
    final enabled = playlist != null && lead != null && reader != null && scope != null;
    final allTracksExcluded =
        excluded != null &&
        !_more &&
        (playlist?.count ?? _tracks.length) == _tracks.length &&
        _tracks.every((t) => t.id == excluded);

    return TopBarSpec.playable(
      s,
      onBack: onBack,
      solid: _topBarSolid,
      playbackIdentity: actions.playbackIdentity,
      scope: (reader, 'playlist', playlistId, playlist?.version, visit),
      leadId: lead?.id,
      leadActive: leadActive,
      excludedId: excluded,
      leadPlay: !enabled
          ? null
          : () {
              if (valid()) {
                scope.command(reader, PlaybackAction.start, _withPlaylistId(lead));
              }
            },
      shuffleAction: !enabled || allTracksExcluded || _shuffling
          ? null
          : () async {
              if (!valid() || _shuffling) return;
              final library = scope.notifier;
              if (library == null) return;
              setState(() => _shuffling = true);
              final page = await library.shufflePlaylist(reader, playlistId, excluded);
              if (!mounted) return;
              setState(() => _shuffling = false);
              final pick = page == null || page.problem != null ? null : page.tracks.firstOrNull;
              final currentExcluded = widget.actions.playing ? widget.actions.currentId : null;
              if (valid() &&
                  !_editing &&
                  !_picking &&
                  pick != null &&
                  pick.id != excluded &&
                  pick.id != currentExcluded &&
                  (pick.playlistId == null || pick.playlistId == playlistId)) {
                scope.command(reader, PlaybackAction.start, _withPlaylistId(pick));
              }
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reader = _reader;
    final scope = MusicLibraryScope.scopeOf(context);
    final visit = _visit;
    final playlist = _playlist;

    bool validVisit() =>
        mounted && widget.isActive() && visit == _visit && identical(reader, _reader);

    VoidCallback? play(Track item, [int? contextIndex]) {
      final currentReader = reader;
      final currentScope = scope;
      if (currentReader == null || currentScope == null) return null;
      final queueIds = contextIndex == null ? null : queueContextSuffix(_tracks, contextIndex);
      return () {
        if (!validVisit()) return;
        final target = _withPlaylistId(item);
        if (queueIds == null) {
          currentScope.command(currentReader, PlaybackAction.start, target);
        } else {
          currentScope.commandInContext(currentReader, PlaybackAction.start, target, queueIds);
        }
      };
    }

    final trackActions = TrackActions(
      current: widget.actions.current,
      playing: widget.actions.playing,
      playbackIdentity: widget.actions.playbackIdentity,
      play: (item) => play(item),
      favorite: (item) => _favoriting || reader == null || scope == null
          ? null
          : () {
              if (validVisit()) _favoriteTrack(reader, item);
            },
    );

    final busy =
        (_loading && (!_refreshing || (_tracks.isEmpty && playlist == null))) || reader == null;
    final pickerBusy =
        (_pickerLoading && (!_pickerRefreshing || _pickerTracks.isEmpty)) || reader == null;

    final detailLayer = NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.metrics.axis == Axis.vertical &&
            _more &&
            !_loading &&
            !_failed &&
            !_dragging &&
            reader != null &&
            notification.metrics.extentAfter < 300) {
          _readPlaylist();
        }
        return false;
      },
      child: _buildDetailBody(
        context,
        s: s,
        theme: theme,
        colors: colors,
        playlist: playlist,
        trackActions: trackActions,
        playAt: (track, index) => play(track, index),
        busy: busy,
        validVisit: validVisit,
      ),
    );

    final page = Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: _picking,
          child: ExcludeFocus(
            excluding: _picking,
            child: TickerMode(enabled: !_picking, child: detailLayer),
          ),
        ),
        if (_picking && playlist != null)
          PlaylistTrackPicker(
            playlistTitle: playlist.title,
            scroll: _pickerScroll,
            header: widget.header,
            candidates: _pickerTracks,
            addedCounts: _pickerAddedCounts,
            busy: pickerBusy,
            mutating: _mutating || _syncingEdit,
            failed: _pickerFailed,
            more: _pickerMore,
            scope: (reader, widget.playlistId, playlist.version, visit),
            notice: _pickerNotice == null
                ? null
                : PlaylistNoticeBanner(
                    key: const ValueKey('playlist-picker-notice'),
                    message: _pickerNotice!.message,
                    tone: _pickerNotice!.tone,
                    onDismiss: () {
                      if (validVisit()) setState(() => _pickerNotice = null);
                    },
                  ),
            onAdd: (track) {
              if (validVisit()) _appendTrack(track);
            },
            onLoadMore: () {
              if (validVisit() && reader != null) _readCandidates();
            },
            onRetry: () {
              if (validVisit() && reader != null) {
                _readCandidates(replace: _pickerFailed && _pickerRetryReplace, retry: true);
              }
            },
          ),
      ],
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerCancel: (_) => _onPointerCancel(),
      child: _pointers.listen(widget.builder(page, _active ? _buildTopBar(s, scope) : null)),
    );
  }

  Widget _buildDetailBody(
    BuildContext context, {
    required Strings s,
    required ThemeData theme,
    required ColorScheme colors,
    required MusicPlaylist? playlist,
    required TrackActions trackActions,
    required VoidCallback? Function(Track, int) playAt,
    required bool busy,
    required bool Function() validVisit,
  }) {
    final visit = _visit;
    if (playlist == null) {
      return Feed(
        key: const ValueKey('playlist-detail-feed'),
        scroll: _scroll,
        header: widget.header,
        top: widget.header + 4,
        bottom: AppSpace.feedBottom,
        slivers: [
          if (busy)
            FeedInset(
              top: 24,
              sliver: SliverToBoxAdapter(
                child: Center(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(s.playlistLoading, style: theme.textTheme.bodyMedium),
                  ),
                ),
              ),
            )
          else if (_notFound)
            MediaCollection.empty(message: s.playlistNotFound)
          else if (_failed)
            FeedInset(
              top: 24,
              sliver: SliverToBoxAdapter(
                child: _PlaylistErrorFooter(
                  message: s.playlistLoadFailed,
                  onRetry: () {
                    if (validVisit() && _reader != null) {
                      _readPlaylist(replace: _retryReplace, retry: true);
                    }
                  },
                ),
              ),
            ),
        ],
      );
    }

    final occurrenceKeys = playlistOccurrenceKeys(_tracks);
    final noticeWidget = _notice != null
        ? PlaylistNoticeBanner(
            key: const ValueKey('playlist-detail-notice'),
            message: _notice!.message,
            tone: _notice!.tone,
            onReload:
                _notice!.tone == PlaylistNoticeTone.conflict ||
                    _notice!.tone == PlaylistNoticeTone.error
                ? () {
                    if (validVisit() && _reader != null) {
                      setState(() => _notice = null);
                      _readPlaylist(replace: true, force: true);
                    }
                  }
                : null,
            onDismiss: () {
              if (validVisit()) setState(() => _notice = null);
            },
          )
        : _favoriteError
        ? PlaylistNoticeBanner(
            key: const ValueKey('playlist-favorite-error'),
            message: s.favoriteFailed,
            tone: PlaylistNoticeTone.error,
            onDismiss: () {
              if (validVisit()) setState(() => _favoriteError = false);
            },
          )
        : null;

    return LayoutBuilder(
      builder: (context, bounds) {
        if (_editing) {
          return Feed(
            key: const ValueKey('playlist-detail-feed'),
            scroll: _editScroll,
            header: widget.header,
            top: widget.header + 4,
            bottom: AppSpace.feedBottom,
            slivers: [
              SliverToBoxAdapter(
                child: SubpageHeaderBar(
                  title: playlist.title,
                  subtitle: s.trackCount(playlist.count),
                ),
              ),
              FeedInset(
                bottom: 10,
                sliver: SliverToBoxAdapter(
                  child: Wrap(
                    spacing: AppSpace.chipGap,
                    runSpacing: AppSpace.chipGap,
                    children: [
                      ExpressivePillButton(
                        key: const ValueKey('playlist-rename-button'),
                        actionIdentity: (
                          'playlist-rename',
                          widget.playlistId,
                          visit,
                          _renaming,
                          _canMutate,
                        ),
                        selected: _renaming,
                        onPressed: _canMutate
                            ? () {
                                if (validVisit()) _openRename();
                              }
                            : null,
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        restingRadius: AppRadius.chip,
                        pressedRadius: AppRadius.pressedTight,
                        background: _renaming ? colors.surfaceContainerHigh : colors.surface,
                        foreground: _renaming ? colors.onSurface : colors.onSurfaceVariant,
                        disabledBackground: colors.surface,
                        disabledForeground: colors.onSurfaceVariant.withValues(alpha: 0.38),
                        textStyle: theme.textTheme.labelLarge,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.drive_file_rename_outline_rounded, size: 18),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                s.playlistRename,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      ExpressivePillButton(
                        key: const ValueKey('playlist-delete-button'),
                        actionIdentity: (
                          'playlist-delete',
                          widget.playlistId,
                          visit,
                          _confirmingDelete,
                          _canMutate,
                        ),
                        selected: _confirmingDelete,
                        onPressed: _canMutate
                            ? () {
                                if (validVisit()) _openDeleteConfirm();
                              }
                            : null,
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        restingRadius: AppRadius.chip,
                        pressedRadius: AppRadius.pressedTight,
                        background: _confirmingDelete ? colors.errorContainer : colors.surface,
                        foreground: _confirmingDelete ? colors.onErrorContainer : colors.error,
                        disabledBackground: colors.surface,
                        disabledForeground: colors.error.withValues(alpha: 0.38),
                        textStyle: theme.textTheme.labelLarge,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.delete_outline_rounded, size: 18),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                s.playlistDelete,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_renaming)
                FeedInset(
                  bottom: 12,
                  sliver: SliverToBoxAdapter(
                    child: PlaylistRenamePanel(
                      initialTitle: playlist.title,
                      busy: _mutating || _syncingEdit,
                      onSave: (nextTitle) {
                        if (validVisit()) _renamePlaylist(nextTitle);
                      },
                      onCancel: () {
                        if (validVisit()) {
                          setState(() {
                            _renaming = false;
                            _renameBaseVersion = null;
                          });
                        }
                      },
                    ),
                  ),
                ),
              if (_confirmingDelete)
                FeedInset(
                  bottom: 12,
                  sliver: SliverToBoxAdapter(
                    child: PlaylistDeleteConfirmPanel(
                      title: playlist.title,
                      busy: _mutating || _syncingEdit,
                      onConfirm: () {
                        if (validVisit()) _deletePlaylist();
                      },
                      onCancel: () {
                        if (validVisit()) {
                          setState(() {
                            _confirmingDelete = false;
                            _deleteBaseVersion = null;
                          });
                        }
                      },
                    ),
                  ),
                ),
              if (noticeWidget != null)
                FeedInset(bottom: 12, sliver: SliverToBoxAdapter(child: noticeWidget)),
              if (_tracks.isNotEmpty)
                FeedInset(
                  key: const ValueKey('playlist-reorder-list'),
                  sliver: SliverReorderableList(
                    key: _reorderListKey,
                    itemCount: _tracks.length,
                    onReorderStart: _onReorderStart,
                    onReorderEnd: _onReorderEnd,
                    onReorderItem: _onReorderItem,
                    proxyDecorator: (child, index, animation) => AnimatedBuilder(
                      key: _dragProxyKey,
                      animation: animation,
                      builder: (context, content) {
                        final t = Curves.easeInOut.transform(animation.value);
                        return Material(
                          elevation: 6.0 * t,
                          color: Colors.transparent,
                          surfaceTintColor: Colors.transparent,
                          shape: g2Border(BorderRadius.circular(AppRadius.card)),
                          child: content,
                        );
                      },
                      child: child,
                    ),
                    itemBuilder: (context, index) {
                      final track = _tracks[index];
                      return Padding(
                        key: occurrenceKeys[index],
                        padding: EdgeInsets.only(
                          bottom: index == _tracks.length - 1 ? 0 : AppSpace.groupGap,
                        ),
                        child: PlaylistEditTrackRow(
                          track: track,
                          version: playlist.version,
                          index: index,
                          count: _tracks.length,
                          canMutate: _canMutate,
                          identity: (
                            'playlist-edit-row',
                            widget.playlistId,
                            playlist.version,
                            index,
                            _canMutate,
                          ),
                          onAction: (selection) => _handleEditRowAction(
                            selection,
                            openedVisit: visit,
                            openedPlaylistId: widget.playlistId,
                          ),
                        ),
                      );
                    },
                  ),
                )
              else if (!busy && !_failed && !_more)
                MediaCollection.empty(message: s.playlistEmpty),
              ..._footerSlivers(s, theme, busy: busy, validVisit: validVisit),
            ],
          );
        }

        final width = bounds.maxWidth;
        final viewportHeight = bounds.maxHeight;
        final gutter = compactGutter(width);
        final contentWidth = math.max(48.0, width - 2 * gutter);
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final reduced = AppMotion.isReduced(context);
        final text = theme.textTheme;
        final metaLine = s.trackCount(playlist.count);

        final compactTitleH = measureText(context, 'Ag', text.titleMedium!, maxLines: 1).height;
        final compactSubH = measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height + 2;
        final compactHeight = math.max(56.0, (compactTitleH + compactSubH + 16.0).ceilToDouble());
        final minExtent = widget.header + compactHeight;
        final heroHeight = measurePlaylistHeroHeight(
          context,
          s: s,
          text: text,
          title: playlist.title,
          metaLine: metaLine,
          header: widget.header,
          width: width,
          viewportHeight: viewportHeight,
          contentWidth: contentWidth,
          scale: scale,
          hasEditButton: true,
        );
        final maxExtent = math.max(minExtent, heroHeight);
        final overPhoto = playlist.artworkAsset != null;
        final heroRange = math.max(0.0, maxExtent - minExtent);
        if (_overPhoto != overPhoto || _heroRange != heroRange || _reduced != reduced) {
          _overPhoto = overPhoto;
          _heroRange = heroRange;
          _reduced = reduced;
          _scheduleTopBarSolidSync();
        }

        final detailFeed = Feed(
          key: const ValueKey('playlist-detail-feed'),
          scroll: _scroll,
          header: minExtent,
          top: 0,
          bottom: AppSpace.feedBottom,
          onOffset: _publishTopBarSolid,
          slivers: [
            SliverPersistentHeader(
              pinned: true,
              delegate: _PlaylistHeroDelegate(
                playlist: playlist,
                metaLine: metaLine,
                header: widget.header,
                compactHeight: compactHeight,
                minExtentValue: minExtent,
                maxExtentValue: maxExtent,
                width: width,
                gutter: gutter,
                contentWidth: contentWidth,
                scale: scale,
                reduced: reduced,
                brightness: theme.brightness,
                onEdit: _reader == null
                    ? null
                    : () {
                        if (validVisit()) _enterEditMode();
                      },
              ),
            ),
            if (noticeWidget != null)
              FeedInset(top: 14, sliver: SliverToBoxAdapter(child: noticeWidget)),
            if (_tracks.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 0),
                sliver: SliverList.builder(
                  itemCount: _tracks.length,
                  itemBuilder: (_, index) {
                    final track = _tracks[index];
                    return Padding(
                      key: occurrenceKeys[index],
                      padding: EdgeInsets.only(
                        bottom: index == _tracks.length - 1 ? 0 : AppSpace.groupGap,
                      ),
                      child: TrackMediaRow(
                        track: track,
                        first: index == 0,
                        last: index == _tracks.length - 1,
                        selected: trackActions.isSelected(track),
                        active: trackActions.isActive(track),
                        playIdentity: trackActions.playIdentity(track, (
                          'playlist',
                          widget.playlistId,
                          playlist.version,
                          index,
                        )),
                        onPlay: playAt(track, index),
                        onFavorite: trackActions.favorite(track),
                      ),
                    );
                  },
                ),
              )
            else if (!busy && !_failed && !_more) ...[
              MediaCollection.empty(message: s.playlistEmpty),
              FeedInset(
                sliver: SliverToBoxAdapter(
                  child: Center(
                    child: ExpressivePillButton(
                      key: const ValueKey('playlist-add-tracks-empty'),
                      onPressed: _canMutate
                          ? () {
                              if (validVisit()) _openPicker();
                            }
                          : null,
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                      background: colors.primary,
                      foreground: colors.onPrimary,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.add_rounded, size: 20),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              s.playlistAddTracks,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
            ..._footerSlivers(s, theme, busy: busy, validVisit: validVisit),
          ],
        );
        return KeyedSubtree(key: const ValueKey('playlist-detail-view'), child: detailFeed);
      },
    );
  }

  List<Widget> _footerSlivers(
    Strings s,
    ThemeData theme, {
    required bool busy,
    required bool Function() validVisit,
  }) {
    if (busy) {
      return [
        FeedInset(
          top: 16,
          sliver: SliverToBoxAdapter(
            child: Center(
              child: Semantics(
                liveRegion: true,
                child: Text(s.playlistLoading, style: theme.textTheme.bodyMedium),
              ),
            ),
          ),
        ),
      ];
    }
    if (_failed) {
      return [
        FeedInset(
          top: 16,
          sliver: SliverToBoxAdapter(
            child: _PlaylistErrorFooter(
              message: s.playlistLoadFailed,
              onRetry: () {
                if (validVisit() && _reader != null) {
                  _readPlaylist(replace: _retryReplace, retry: true);
                }
              },
            ),
          ),
        ),
      ];
    }
    if (_more && _reader != null) {
      return [
        FeedInset(
          top: 16,
          sliver: SliverToBoxAdapter(
            child: Center(
              child: TextButton(
                key: const ValueKey('playlist-load-more'),
                onPressed: () {
                  if (validVisit()) _readPlaylist();
                },
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                child: Text(s.moreLikes),
              ),
            ),
          ),
        ),
      ];
    }
    return const [];
  }
}

class _PlaylistErrorFooter extends StatelessWidget {
  const _PlaylistErrorFooter({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const ValueKey('playlist-retry'),
            onPressed: onRetry,
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: Text(s.retry),
          ),
        ],
      ),
    );
  }
}

class _PlaylistHeroDelegate extends SliverPersistentHeaderDelegate {
  const _PlaylistHeroDelegate({
    required this.playlist,
    required this.metaLine,
    required this.header,
    required this.compactHeight,
    required this.minExtentValue,
    required this.maxExtentValue,
    required this.width,
    required this.gutter,
    required this.contentWidth,
    required this.scale,
    required this.reduced,
    required this.brightness,
    required this.onEdit,
  });

  final MusicPlaylist playlist;
  final String metaLine;
  final double header;
  final double compactHeight;
  final double minExtentValue;
  final double maxExtentValue;
  final double width;
  final double gutter;
  final double contentWidth;
  final double scale;
  final bool reduced;
  final Brightness brightness;
  final VoidCallback? onEdit;

  @override
  double get minExtent => minExtentValue;

  @override
  double get maxExtent => maxExtentValue;

  @override
  bool shouldRebuild(covariant _PlaylistHeroDelegate old) =>
      playlist != old.playlist ||
      metaLine != old.metaLine ||
      header != old.header ||
      compactHeight != old.compactHeight ||
      minExtentValue != old.minExtentValue ||
      maxExtentValue != old.maxExtentValue ||
      width != old.width ||
      gutter != old.gutter ||
      contentWidth != old.contentWidth ||
      scale != old.scale ||
      reduced != old.reduced ||
      brightness != old.brightness ||
      onEdit != old.onEdit;

  static double collapseProgress({
    required double shrinkOffset,
    required double range,
    required bool reduced,
  }) {
    final raw = range <= 0 ? 1.0 : (shrinkOffset / range).clamp(0.0, 1.0);
    return reduced ? (raw >= 0.5 ? 1.0 : 0.0) : raw;
  }

  static double topBarSolidFor({
    required bool overPhoto,
    required double shrinkOffset,
    required double range,
    required bool reduced,
  }) {
    if (!overPhoto) return 1.0;
    final t = collapseProgress(shrinkOffset: shrinkOffset, range: range, reduced: reduced);
    return ((t - 0.20) / 0.52).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final range = math.max(0.0, maxExtent - minExtent);
    final t = collapseProgress(shrinkOffset: shrinkOffset, range: range, reduced: reduced);
    final expandedActive = t < 0.55;
    final compactAlpha = ((t - 0.50) / 0.45).clamp(0.0, 1.0);
    final expandedAlpha = (1.0 - t / 0.72).clamp(0.0, 1.0);
    final canvas = Theme.of(context).scaffoldBackgroundColor;

    final showExpanded = expandedAlpha > 0.01;
    final showCompact = compactAlpha > 0.01;

    return ColoredBox(
      color: canvas,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (showExpanded)
            ExcludeFocus(
              excluding: !expandedActive,
              child: ExcludeSemantics(
                excluding: !expandedActive,
                child: IgnorePointer(
                  ignoring: !expandedActive,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.bottomCenter,
                      minHeight: maxExtent,
                      maxHeight: maxExtent,
                      child: _maybeFade(
                        expandedAlpha,
                        _PlaylistExpandedHero(
                          playlist: playlist,
                          metaLine: metaLine,
                          header: header,
                          width: width,
                          height: maxExtent,
                          gutter: gutter,
                          contentWidth: contentWidth,
                          scale: scale,
                          onEdit: onEdit,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (showCompact)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: minExtent,
              child: ExcludeFocus(
                excluding: expandedActive,
                child: ExcludeSemantics(
                  excluding: expandedActive,
                  child: IgnorePointer(
                    ignoring: expandedActive,
                    child: _maybeFade(
                      compactAlpha,
                      _PlaylistCompactHeading(
                        playlist: playlist,
                        metaLine: metaLine,
                        header: header,
                        compactHeight: compactHeight,
                        gutter: gutter,
                        overlapsContent: overlapsContent || t >= 0.99,
                        onEdit: onEdit,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _maybeFade(double alpha, Widget child) {
    if (alpha >= 0.99) return child;
    if (alpha <= 0.01) return const SizedBox.shrink();
    return Opacity(opacity: alpha, child: child);
  }
}

class _PlaylistExpandedHero extends StatelessWidget {
  const _PlaylistExpandedHero({
    required this.playlist,
    required this.metaLine,
    required this.header,
    required this.width,
    required this.height,
    required this.gutter,
    required this.contentWidth,
    required this.scale,
    required this.onEdit,
  });

  final MusicPlaylist playlist;
  final String metaLine;
  final double header;
  final double width;
  final double height;
  final double gutter;
  final double contentWidth;
  final double scale;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final hasArtwork = playlist.artworkAsset != null;
    final stackAction = contentWidth < 340 || scale > 1.3;
    final heroFill = colors.brightness == Brightness.dark
        ? colors.surfaceContainerLow
        : colors.surface;
    final primaryInk = hasArtwork ? Colors.white : colors.onSurface;
    final secondaryInk = hasArtwork
        ? Colors.white.withValues(alpha: 0.86)
        : colors.onSurfaceVariant;
    final titleStyle =
        (contentWidth < 320 || scale > 1.35 ? text.headlineSmall! : text.headlineLarge!).copyWith(
          color: primaryInk,
        );
    final subStyle = text.bodyMedium!.copyWith(color: secondaryInk);

    final titleWidget = Semantics(
      header: true,
      child: playlist.title.contains(RegExp(r'\s'))
          ? Text(playlist.title, style: titleStyle, maxLines: 2, overflow: TextOverflow.ellipsis)
          : FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(playlist.title, style: titleStyle, maxLines: 1),
            ),
    );

    final textBlock = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ellipsizedText(
          s.playlistEyebrow.toUpperCase(),
          text.labelSmall?.copyWith(color: secondaryInk),
        ),
        const SizedBox(height: 4),
        titleWidget,
        const SizedBox(height: 4),
        ellipsizedText(metaLine, subStyle, maxLines: 1),
      ],
    );

    final editButton = ExpressivePillButton(
      key: const ValueKey('playlist-edit-button'),
      onPressed: onEdit,
      actionIdentity: ('playlist-edit', playlist.id, playlist.version),
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      background: hasArtwork ? Colors.white.withValues(alpha: 0.22) : colors.surfaceContainerHigh,
      foreground: hasArtwork ? Colors.white : colors.onSurface,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.edit_rounded, size: 18),
          const SizedBox(width: 6),
          Flexible(child: Text(s.playlistEdit, maxLines: 1, overflow: TextOverflow.ellipsis)),
        ],
      ),
    );

    return ClipRSuperellipse(
      key: const ValueKey('playlist-hero'),
      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(AppRadius.banner)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasArtwork)
            RepaintBoundary(
              child: CoverBackdrop(
                artworkAsset: playlist.artworkAsset,
                banner: true,
                decodeWidth: width,
                decodeHeight: height,
              ),
            )
          else
            ColoredBox(
              color: heroFill,
              child: Align(
                alignment: AlignmentDirectional.topEnd,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(top: header, end: gutter + 8),
                  child: Icon(
                    Icons.queue_music_rounded,
                    size: 136,
                    color: colors.onSurface.withValues(alpha: 0.08),
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(gutter + 8, header + 24, gutter + 8, 24),
            child: Align(
              alignment: AlignmentDirectional.bottomStart,
              child: stackAction
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [textBlock, const SizedBox(height: 10), editButton],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(child: textBlock),
                        const SizedBox(width: 12),
                        editButton,
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaylistCompactHeading extends StatelessWidget {
  const _PlaylistCompactHeading({
    required this.playlist,
    required this.metaLine,
    required this.header,
    required this.compactHeight,
    required this.gutter,
    required this.overlapsContent,
    required this.onEdit,
  });

  final MusicPlaylist playlist;
  final String metaLine;
  final double header;
  final double compactHeight;
  final double gutter;
  final bool overlapsContent;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final canvas = theme.scaffoldBackgroundColor;
    const thumbSize = 36.0;

    return DecoratedBox(
      key: const ValueKey('playlist-compact-heading'),
      decoration: BoxDecoration(
        color: canvas,
        border: overlapsContent
            ? Border(bottom: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.45)))
            : null,
      ),
      child: Padding(
        padding: EdgeInsets.only(top: header, left: gutter, right: gutter),
        child: SizedBox(
          height: compactHeight,
          child: Row(
            children: [
              SizedBox.square(
                dimension: thumbSize,
                child: ClipRSuperellipse(
                  borderRadius: BorderRadius.circular(AppRadius.thumbInner),
                  child: artworkThumbnail(
                    context,
                    artworkAsset: playlist.artworkAsset,
                    size: thumbSize,
                    fallbackIcon: Icons.queue_music_rounded,
                    fallbackIconSize: 20,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: ellipsizedText(playlist.title, text.titleMedium),
                    ),
                    const SizedBox(height: 2),
                    ellipsizedText(metaLine, text.bodyMedium),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              ExpressiveIconButton(
                key: const ValueKey('playlist-compact-edit'),
                tooltip: s.playlistEdit,
                icon: const Icon(Icons.edit_rounded),
                size: const Size.square(48),
                iconSize: 20,
                background: Colors.transparent,
                foreground: colors.onSurfaceVariant,
                onPressed: onEdit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RestorableScrollController extends ScrollController {
  _RestorableScrollController() : super(keepScrollOffset: false);

  double _nextInitialOffset = 0.0;

  void setNextInitialOffset(double offset) {
    _nextInitialOffset = math.max(0.0, offset);
  }

  void resetInitialOffset() {
    _nextInitialOffset = 0.0;
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    final initial = oldPosition == null ? _nextInitialOffset : 0.0;
    if (oldPosition == null) {
      _nextInitialOffset = 0.0;
    }
    return _ClampingScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initial,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

class _ClampingScrollPosition extends ScrollPositionWithSingleContext {
  _ClampingScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  int _initialClamps = 0;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (_initialClamps < 3 &&
        !hasContentDimensions &&
        hasPixels &&
        (pixels < minScrollExtent || pixels > maxScrollExtent)) {
      _initialClamps++;
      correctPixels(pixels.clamp(minScrollExtent, maxScrollExtent).toDouble());
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
