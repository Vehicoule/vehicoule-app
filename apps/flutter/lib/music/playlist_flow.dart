import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/top_bar.dart';
import 'playlist_create_sheet.dart';
import 'playlist_detail.dart';
import 'playlist_directory.dart';
import 'playlist_directory_strings.dart';
import 'track_actions.dart';

/// Stateful coordinator for the Library Playlists directory, creation sheet,
/// and nested [PlaylistDetail] routing.
///
/// Keeps playlist paging, revision guards, view preference, scroll anchor, and
/// detail lifecycle separate from [LibraryFlow].
class PlaylistFlow extends StatefulWidget {
  const PlaylistFlow({
    super.key,
    required this.open,
    required this.header,
    required this.actions,
    required this.isTabActive,
    required this.onExit,
    required this.builder,
    this.onCancelPointers,
  });

  /// Whether the Playlists section is currently open inside Library.
  final bool open;
  final double header;

  /// Raw shell [TrackActions] forwarded directly to [PlaylistDetail].
  final TrackActions actions;

  /// Whether the enclosing Library tab is currently active.
  final bool Function() isTabActive;

  /// Called when the user navigates back from the Playlists directory root.
  final VoidCallback onExit;

  /// Optional hook to cancel held page pointers on route/view transitions.
  final VoidCallback? onCancelPointers;

  /// Composes the active playlists layer (or `null` when closed) and its
  /// [TopBarSpec] with the parent Library stack.
  final Widget Function(Widget? page, TopBarSpec? bar) builder;

  @override
  State<PlaylistFlow> createState() => PlaylistFlowState();
}

class PlaylistFlowState extends State<PlaylistFlow> {
  static const _pageSize = 40;
  static const _maxPageLimit = 100;

  final _scroll = ScrollController();
  final _shellKey = GlobalKey();
  GlobalKey<PlaylistDetailState> _detailKey = GlobalKey<PlaylistDetailState>();

  MusicReader? _reader;
  MusicLibrary? _library;
  bool _active = false;
  bool _open = false;
  int _visit = 0;

  PlaylistDirectoryView _view = PlaylistDirectoryView.grid;
  final _items = <MusicPlaylist>[];
  MusicReader? _loadedReader;
  bool _dirty = false;
  bool _loading = false;
  bool _refreshing = false;
  bool _retryReplace = false;
  bool _failed = false;
  bool _more = false;
  int _request = 0;

  bool _creating = false;
  bool _submittingCreate = false;
  String? _openPlaylistId;

  bool get _createBusy => _creating || _submittingCreate;
  void cancelPointers() => _detailKey.currentState?.cancelPointers();

  @override
  void initState() {
    super.initState();
    _open = widget.open;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncReader();
  }

  @override
  void didUpdateWidget(PlaylistFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final openChanged = _open != widget.open;
    final activeChanged = _active != widget.isTabActive();
    if (openChanged) {
      _open = widget.open;
      if (!_open) {
        _openPlaylistId = null;
        _clearDirectory();
        _visit++;
      } else if (_openPlaylistId == null) {
        _clearDirectory();
        _visit++;
        if (widget.isTabActive() && _reader != null && _library != null) {
          _readPlaylists();
        }
      } else {
        // Opened directly into a newly created playlist from the Library hub:
        // defer directory fetching until the detail closes.
        _dirty = true;
      }
    }
    if (activeChanged) {
      _syncReader();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _clearDirectory({bool markDirty = false}) {
    _request++;
    _items.clear();
    _loadedReader = null;
    _dirty = markDirty;
    _loading = false;
    _refreshing = false;
    _retryReplace = false;
    _failed = false;
    _more = false;
  }

  void _refreshDirectoryNow() {
    if (!mounted ||
        !_open ||
        !_active ||
        !widget.isTabActive() ||
        _openPlaylistId != null ||
        _reader == null ||
        _library == null) {
      return;
    }
    _request++;
    _loading = false;
    _refreshing = false;
    _failed = false;
    _retryReplace = false;
    _readPlaylists(replace: _items.isNotEmpty);
  }

  void _syncReader() {
    final wasActive = _active;
    _active = widget.isTabActive();
    final scope = MusicLibraryScope.scopeOf(context);
    _library = scope?.notifier;
    if (!_active) {
      _request++;
      _visit++;
      return;
    }
    final reader = scope?.notifier?.value;
    if (identical(reader, _reader)) {
      if (!wasActive && _open && _openPlaylistId == null && reader != null && _library != null) {
        if (_dirty || !identical(_loadedReader, reader)) {
          _refreshDirectoryNow();
        } else if (_loading) {
          final refreshing = _refreshing;
          _loading = false;
          _refreshing = false;
          _readPlaylists(replace: refreshing);
        }
      }
      return;
    }
    _reader = reader;
    if (reader == null) {
      _visit++;
      _clearDirectory(markDirty: _open);
      return;
    }
    if (!_open) return;
    if (_openPlaylistId != null) {
      _request++;
      _loading = false;
      _refreshing = false;
      _failed = false;
      _retryReplace = false;
      _dirty = true;
      return;
    }
    _refreshDirectoryNow();
  }

  Future<void> _readPlaylists({bool replace = false}) async {
    final reader = _reader;
    final library = _library;
    if (reader == null ||
        library == null ||
        !_open ||
        !_active ||
        _openPlaylistId != null ||
        _loading) {
      return;
    }
    final request = ++_request;

    bool stale() =>
        !mounted ||
        !_active ||
        !_open ||
        _openPlaylistId != null ||
        request != _request ||
        !identical(reader, _reader);

    setState(() {
      _loading = true;
      _refreshing = replace;
      _failed = false;
    });

    if (replace) {
      final desiredCount = math.max(_pageSize, _items.length);
      final staged = <MusicPlaylist>[];
      var more = false;
      while (staged.length < desiredCount) {
        final remaining = desiredCount - staged.length;
        final chunkTarget = math.min(_maxPageLimit - 1, remaining);
        final offset = staged.length;
        final page = await library.playlists(reader, offset, chunkTarget + 1);
        if (stale()) return;
        // Null replies are expired reads; await the upcoming revision without failing.
        if (page == null) return;
        if (page.problem != null) {
          setState(() {
            _loading = false;
            _refreshing = false;
            _failed = true;
            _retryReplace = true;
          });
          return;
        }
        final pageHasMore = page.items.length > chunkTarget;
        staged.addAll(page.items.take(chunkTarget));
        more = pageHasMore;
        if (!pageHasMore) break;
      }
      setState(() {
        _loading = false;
        _refreshing = false;
        _retryReplace = false;
        _failed = false;
        _loadedReader = reader;
        _dirty = false;
        _more = more;
        _items
          ..clear()
          ..addAll(staged);
      });
      return;
    }

    final offset = _items.length;
    final page = await library.playlists(reader, offset, _pageSize + 1);
    if (stale()) return;
    // Null replies are expired reads; await the upcoming revision without failing.
    if (page == null) return;
    if (page.problem != null) {
      setState(() {
        _loading = false;
        _refreshing = false;
        _failed = true;
        _retryReplace = false;
      });
      return;
    }
    setState(() {
      _loading = false;
      _refreshing = false;
      _retryReplace = false;
      _failed = false;
      _loadedReader = reader;
      _dirty = false;
      _more = page.items.length > _pageSize;
      _items.addAll(page.items.take(_pageSize));
    });
  }

  /// Opens the create-playlist modal sheet and routes directly into the newly
  /// created playlist on success.
  ///
  /// When invoked from the Library hub, pass [onEnterSection] so [LibraryFlow]
  /// switches into the Playlists section as the new detail opens.
  Future<void> startCreate({VoidCallback? onEnterSection}) async {
    if (_createBusy || !mounted || !widget.isTabActive()) return;
    final library = _library;
    if (library == null || library.value == null) return;
    final fromHub = onEnterSection != null;
    widget.onCancelPointers?.call();
    setState(() => _creating = true);
    try {
      final createdId = await showCreatePlaylistSheet(context, onCreate: _submitCreate);
      if (!mounted) return;
      if (createdId == null || createdId.isEmpty) return;
      if (!widget.isTabActive()) {
        if (_open) _dirty = true;
        return;
      }
      if (!fromHub && (!_open || _openPlaylistId != null)) {
        if (_open) _dirty = true;
        return;
      }
      setState(() {
        _visit++;
        _openPlaylistId = createdId;
        _detailKey = GlobalKey<PlaylistDetailState>();
        _dirty = true;
        _request++;
        _loading = false;
        _refreshing = false;
        _failed = false;
        _retryReplace = false;
      });
      if (fromHub) {
        onEnterSection();
      }
    } finally {
      if (mounted && _creating) {
        setState(() => _creating = false);
      }
    }
  }

  Future<PlaylistCreateOutcome> _submitCreate(String title) async {
    if (_submittingCreate || !mounted || !widget.isTabActive()) {
      return const PlaylistCreateOutcome.cancelled();
    }
    final library = _library;
    final reader = library?.value;
    if (library == null || reader == null) {
      return const PlaylistCreateOutcome.unavailable();
    }
    setState(() => _submittingCreate = true);
    final PlaylistResult? result;
    try {
      result = await library.editPlaylist(
        reader,
        PlaylistEdit(action: PlaylistAction.create, title: title),
      );
    } finally {
      if (mounted && _submittingCreate) {
        setState(() => _submittingCreate = false);
      }
    }
    final committed =
        result != null &&
        result.problem == null &&
        !result.stale &&
        result.id != null &&
        result.id!.isNotEmpty;
    if (!mounted) return const PlaylistCreateOutcome.cancelled();
    if (committed && _open) {
      _dirty = true;
      if (!_creating && _active && widget.isTabActive() && _openPlaylistId == null) {
        _refreshDirectoryNow();
      }
    }
    if (!widget.isTabActive()) return const PlaylistCreateOutcome.cancelled();
    if (result == null) return const PlaylistCreateOutcome.unavailable();
    if (!committed) {
      return const PlaylistCreateOutcome.failed();
    }
    return PlaylistCreateOutcome.created(result.id!);
  }

  void _setView(PlaylistDirectoryView next) {
    if (!_active || !_open || _openPlaylistId != null || _view == next) return;
    widget.onCancelPointers?.call();
    setState(() => _view = next);
  }

  void _openPlaylist(String playlistId) {
    if (!_open || _openPlaylistId != null) return;
    openPlaylistById(playlistId);
  }

  /// Search can enter a playlist directly, even from outside the directory.
  void openPlaylistById(String playlistId) {
    if (!_active || playlistId.isEmpty || _reader == null || _library == null) {
      return;
    }
    widget.onCancelPointers?.call();
    setState(() {
      _visit++;
      _request++;
      _loading = false;
      _refreshing = false;
      _openPlaylistId = playlistId;
      _detailKey = GlobalKey<PlaylistDetailState>();
    });
  }

  void _closeDetail({required bool requireActive}) {
    if (!mounted || !_open || _openPlaylistId == null) return;
    if (requireActive && !widget.isTabActive()) return;
    widget.onCancelPointers?.call();
    final needsRefresh = _dirty || !identical(_loadedReader, _reader);
    setState(() {
      _visit++;
      _openPlaylistId = null;
    });
    if (needsRefresh) {
      _refreshDirectoryNow();
    }
  }

  void _handleDetailBack() => _closeDetail(requireActive: true);

  void _handleDetailDeleted() {
    if (!mounted || !_open || _openPlaylistId == null) return;
    widget.onCancelPointers?.call();
    final deletedId = _openPlaylistId!;
    setState(() {
      _visit++;
      _openPlaylistId = null;
      _dirty = true;
      _items.removeWhere((playlist) => playlist.id == deletedId);
    });
    _refreshDirectoryNow();
  }

  /// Handles system Back within the Playlists flow.
  ///
  /// Delegates to [PlaylistDetailState.pop] first when a playlist detail is
  /// open, closes detail at its root, and returns `false` at the directory root
  /// so [LibraryFlow] can exit back to the Library hub.
  bool pop() {
    if (!_open || !widget.isTabActive()) return false;
    if (_openPlaylistId != null) {
      if (_detailKey.currentState?.pop() == true) {
        return true;
      }
      _closeDetail(requireActive: true);
      return true;
    }
    return false;
  }

  TopBarSpec _directoryBar(Strings s) {
    final reader = _reader;
    final visit = _visit;
    bool valid() =>
        mounted &&
        widget.isTabActive() &&
        _open &&
        _openPlaylistId == null &&
        visit == _visit &&
        identical(reader, _reader);

    return TopBarSpec(
      onBack: () {
        if (valid()) widget.onExit();
      },
      trailingActions: [
        TopBarIconAction(
          key: const ValueKey('playlist-directory-create'),
          tooltip: s.libraryCreatePlaylist,
          icon: Icons.playlist_add_rounded,
          actionIdentity: ('playlist-directory-create', reader, visit, _createBusy),
          onPressed: _createBusy || reader == null || _library == null
              ? null
              : () {
                  if (valid()) startCreate();
                },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_open) {
      return KeyedSubtree(key: _shellKey, child: widget.builder(null, null));
    }

    final s = Strings.of(context);
    final reader = _reader;
    final visit = _visit;
    final openId = _openPlaylistId;
    final hasDetail = openId != null;

    bool validDirectoryVisit() =>
        mounted &&
        widget.isTabActive() &&
        _open &&
        _openPlaylistId == null &&
        visit == _visit &&
        identical(reader, _reader);

    final directoryBusy = (_loading && (!_refreshing || _items.isEmpty)) || reader == null;

    final directoryLayer = Offstage(
      offstage: hasDetail,
      child: ExcludeFocus(
        excluding: hasDetail,
        child: TickerMode(
          enabled: !hasDetail,
          child: PlaylistDirectoryPage(
            scroll: _scroll,
            header: widget.header,
            playlists: _items,
            view: _view,
            onViewChanged: (next) {
              if (validDirectoryVisit()) _setView(next);
            },
            onOpenPlaylist: (playlist) {
              if (validDirectoryVisit() && reader != null) _openPlaylist(playlist.id);
            },
            onCreate: _createBusy || reader == null || _library == null
                ? null
                : () {
                    if (validDirectoryVisit()) startCreate();
                  },
            scope: (reader, _view, visit),
            busy: directoryBusy,
            failed: _failed,
            more: _more,
            onLoadMore: () {
              if (validDirectoryVisit() && reader != null) {
                _readPlaylists(replace: _failed && _retryReplace);
              }
            },
          ),
        ),
      ),
    );

    if (hasDetail) {
      return PlaylistDetail(
        key: _detailKey,
        playlistId: openId,
        header: widget.header,
        actions: widget.actions,
        isActive: () => widget.isTabActive() && _open,
        onBack: _handleDetailBack,
        onDeleted: _handleDetailDeleted,
        builder: (detailPage, detailBar) {
          final layer = Stack(fit: StackFit.expand, children: [directoryLayer, detailPage]);
          return KeyedSubtree(key: _shellKey, child: widget.builder(layer, detailBar));
        },
      );
    }

    final layer = Stack(fit: StackFit.expand, children: [directoryLayer]);
    return KeyedSubtree(key: _shellKey, child: widget.builder(layer, _directoryBar(s)));
  }
}
