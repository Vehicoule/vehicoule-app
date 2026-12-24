import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../blood/local_audio_import.dart';
import '../blood/local_folder_import.dart';
import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/top_bar.dart';
import 'local_files_detail.dart';
import 'local_files_page.dart';
import 'local_files_strings.dart';
import 'local_files_widgets.dart';
import 'track_actions.dart';

enum _LocalBusyAction { none, pickFolder, pickAudio, rescan, regrant, stop }

typedef _BoundedRefreshResult<T> = ({bool failed, List<T> items, bool more});

/// Stateful coordinator for the Library Local files screen and nested watched
/// folder details.
///
/// Manages bounded folder/track paging (`1..100`), origin-stamped track
/// commands, SAF folder/audio actions, stop-tracking confirmation, scroll
/// preservation, and revision/inactivity guards independently of [LibraryFlow].
class LocalFilesFlow extends StatefulWidget {
  const LocalFilesFlow({
    super.key,
    required this.open,
    required this.header,
    required this.actions,
    required this.isTabActive,
    required this.onExit,
    required this.builder,
    this.onCancelPointers,
  });

  final bool open;
  final double header;
  final TrackActions actions;
  final bool Function() isTabActive;
  final VoidCallback onExit;
  final VoidCallback? onCancelPointers;
  final Widget Function(Widget? page, TopBarSpec? bar) builder;

  @override
  State<LocalFilesFlow> createState() => LocalFilesFlowState();
}

class LocalFilesFlowState extends State<LocalFilesFlow> {
  static const _pageSize = 40;
  static const _maxPageLimit = 100;

  final _rootScroll = ScrollController();
  final _detailScroll = ScrollController();
  final _shellKey = GlobalKey();
  final _pointers = PagePointers();

  MusicReader? _reader;
  MusicLibrary? _library;
  bool _active = false;
  bool _open = false;
  int _visit = 0;

  // Watched folders list state.
  final _folders = <LocalFolder>[];
  MusicReader? _foldersLoadedReader;
  bool _foldersDirty = false;
  bool _foldersLoading = false;
  bool _foldersRefreshing = false;
  bool _foldersRetryReplace = false;
  bool _foldersFailed = false;
  bool _foldersMore = false;
  int _foldersRequest = 0;

  // Individual private imports list state.
  final _individualTracks = <Track>[];
  MusicReader? _individualLoadedReader;
  bool _individualDirty = false;
  bool _individualLoading = false;
  bool _individualRefreshing = false;
  bool _individualRetryReplace = false;
  bool _individualFailed = false;
  bool _individualMore = false;
  int _individualRequest = 0;

  // Nested watched folder detail state.
  LocalFolder? _openFolder;
  final _detailTracks = <Track>[];
  bool _detailLoading = false;
  bool _detailRefreshing = false;
  bool _detailRetryReplace = false;
  bool _detailFailed = false;
  bool _detailMore = false;
  bool _detailNotFound = false;
  int _detailRequest = 0;

  // Action, stop confirmation, and feedback state.
  _LocalBusyAction _busyAction = _LocalBusyAction.none;
  String? _confirmStopFolderId;
  bool _favoriting = false;
  LocalFilesNotice? _notice;
  LocalFilesNotice? _detailNotice;

  bool get _actionBusy => _busyAction != _LocalBusyAction.none;

  void cancelPointers() => _pointers.cancel();

  Track _withLocalOrigin(Track track, String localOrigin) =>
      track.localOrigin == localOrigin &&
          track.listening == null &&
          track.parentId == null &&
          track.playlistId == null
      ? track
      : Track(
          id: track.id,
          title: track.title,
          artist: track.artist,
          liked: track.liked,
          artworkAsset: track.artworkAsset,
          imported: track.imported,
          discNumber: track.discNumber,
          trackNumber: track.trackNumber,
          localOrigin: localOrigin,
        );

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
  void didUpdateWidget(LocalFilesFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final openChanged = _open != widget.open;
    final activeChanged = _active != widget.isTabActive();
    if (openChanged) {
      _open = widget.open;
      _visit++;
      _confirmStopFolderId = null;
      _notice = null;
      _detailNotice = null;
      _clearDetail(clearFolder: true);
      _clearFolders();
      _clearIndividual();
      if (_open && widget.isTabActive() && _reader != null && _library != null) {
        _readFolders();
        _readIndividual();
      }
    }
    if (activeChanged) {
      _syncReader();
    }
  }

  @override
  void dispose() {
    _rootScroll.dispose();
    _detailScroll.dispose();
    super.dispose();
  }

  void _clearFolders({bool markDirty = false}) {
    _foldersRequest++;
    _folders.clear();
    _foldersLoadedReader = null;
    _foldersDirty = markDirty;
    _foldersLoading = false;
    _foldersRefreshing = false;
    _foldersRetryReplace = false;
    _foldersFailed = false;
    _foldersMore = false;
  }

  void _clearIndividual({bool markDirty = false}) {
    _individualRequest++;
    _individualTracks.clear();
    _individualLoadedReader = null;
    _individualDirty = markDirty;
    _individualLoading = false;
    _individualRefreshing = false;
    _individualRetryReplace = false;
    _individualFailed = false;
    _individualMore = false;
  }

  void _clearDetail({bool clearFolder = false}) {
    _detailRequest++;
    _detailTracks.clear();
    _detailLoading = false;
    _detailRefreshing = false;
    _detailRetryReplace = false;
    _detailFailed = false;
    _detailMore = false;
    _detailNotFound = false;
    _detailNotice = null;
    if (clearFolder) {
      _openFolder = null;
    }
  }

  void _refreshFoldersNow() {
    if (!mounted ||
        !_open ||
        !_active ||
        !widget.isTabActive() ||
        _reader == null ||
        _library == null) {
      return;
    }
    _foldersRequest++;
    _foldersLoading = false;
    _foldersRefreshing = false;
    _foldersFailed = false;
    _foldersRetryReplace = false;
    _readFolders(replace: _folders.isNotEmpty);
  }

  void _refreshIndividualNow() {
    if (!mounted ||
        !_open ||
        !_active ||
        !widget.isTabActive() ||
        _openFolder != null ||
        _reader == null ||
        _library == null) {
      return;
    }
    _individualRequest++;
    _individualLoading = false;
    _individualRefreshing = false;
    _individualFailed = false;
    _individualRetryReplace = false;
    _readIndividual(replace: _individualTracks.isNotEmpty);
  }

  void _refreshDetailNow() {
    if (!mounted ||
        !_open ||
        !_active ||
        !widget.isTabActive() ||
        _openFolder == null ||
        _reader == null ||
        _library == null) {
      return;
    }
    _detailRequest++;
    _detailLoading = false;
    _detailRefreshing = false;
    _detailFailed = false;
    _detailRetryReplace = false;
    _readDetail(replace: _detailTracks.isNotEmpty);
  }

  void _syncReader() {
    final wasActive = _active;
    _active = widget.isTabActive();
    final scope = MusicLibraryScope.scopeOf(context);
    _library = scope?.notifier;
    if (!_active) {
      _foldersRequest++;
      _individualRequest++;
      _detailRequest++;
      _visit++;
      _confirmStopFolderId = null;
      return;
    }
    final reader = scope?.notifier?.value;
    if (identical(reader, _reader)) {
      if (!wasActive && _open && reader != null && _library != null) {
        if (_foldersDirty || !identical(_foldersLoadedReader, reader)) {
          _refreshFoldersNow();
        } else if (_foldersLoading) {
          final refreshing = _foldersRefreshing;
          _foldersLoading = false;
          _foldersRefreshing = false;
          _readFolders(replace: refreshing);
        }
        if (_openFolder != null) {
          if (_detailLoading) {
            final refreshing = _detailRefreshing;
            _detailLoading = false;
            _detailRefreshing = false;
            _readDetail(replace: refreshing);
          }
        } else {
          if (_individualDirty || !identical(_individualLoadedReader, reader)) {
            _refreshIndividualNow();
          } else if (_individualLoading) {
            final refreshing = _individualRefreshing;
            _individualLoading = false;
            _individualRefreshing = false;
            _readIndividual(replace: refreshing);
          }
        }
      }
      return;
    }
    _reader = reader;
    if (reader == null) {
      _visit++;
      _confirmStopFolderId = null;
      _clearFolders(markDirty: _open);
      _clearIndividual(markDirty: _open);
      _clearDetail(clearFolder: false);
      return;
    }
    if (!_open) return;
    _refreshFoldersNow();
    if (_openFolder != null) {
      _individualRequest++;
      _individualLoading = false;
      _individualRefreshing = false;
      _individualFailed = false;
      _individualRetryReplace = false;
      _individualDirty = true;
      _refreshDetailNow();
    } else {
      _refreshIndividualNow();
    }
  }

  Future<_BoundedRefreshResult<T>?> _fetchBoundedRefresh<P, T>({
    required int loadedCount,
    required bool Function() stale,
    required Future<P?> Function(int offset, int limit) fetchPage,
    required PlaybackProblem? Function(P page) problemOf,
    required List<T> Function(P page) itemsOf,
  }) async {
    final desiredCount = math.max(_pageSize, loadedCount);
    final staged = <T>[];
    var more = false;
    while (staged.length < desiredCount) {
      final remaining = desiredCount - staged.length;
      final chunkTarget = math.min(_maxPageLimit - 1, remaining);
      final offset = staged.length;
      final page = await fetchPage(offset, chunkTarget + 1);
      if (stale()) return null;
      // Null replies are expired reads; await the upcoming revision without failing.
      if (page == null) return null;
      if (problemOf(page) != null) {
        return (failed: true, items: <T>[], more: false);
      }
      final items = itemsOf(page);
      final pageHasMore = items.length > chunkTarget;
      staged.addAll(items.take(chunkTarget));
      more = pageHasMore;
      if (!pageHasMore) break;
    }
    return (failed: false, items: staged, more: more);
  }

  Future<void> _readFolders({bool replace = false}) async {
    final reader = _reader;
    final library = _library;
    if (reader == null || library == null || !_open || !_active || _foldersLoading) return;
    final request = ++_foldersRequest;

    bool stale() =>
        !mounted || !_active || !_open || request != _foldersRequest || !identical(reader, _reader);

    setState(() {
      _foldersLoading = true;
      _foldersRefreshing = replace;
      _foldersFailed = false;
    });

    final List<LocalFolder> staged;
    final bool more;
    if (replace) {
      final result = await _fetchBoundedRefresh<FolderPage, LocalFolder>(
        loadedCount: _folders.length,
        stale: stale,
        fetchPage: (offset, limit) => library.localFolders(reader, offset, limit),
        problemOf: (page) => page.problem,
        itemsOf: (page) => page.items,
      );
      if (result == null) return;
      if (result.failed) {
        setState(() {
          _foldersLoading = false;
          _foldersRefreshing = false;
          _foldersFailed = true;
          _foldersRetryReplace = true;
        });
        return;
      }
      staged = result.items;
      more = result.more;
    } else {
      final offset = _folders.length;
      final page = await library.localFolders(reader, offset, _pageSize + 1);
      if (stale()) return;
      if (page == null) return;
      if (page.problem != null) {
        setState(() {
          _foldersLoading = false;
          _foldersRefreshing = false;
          _foldersFailed = true;
          _foldersRetryReplace = false;
        });
        return;
      }
      staged = page.items.take(_pageSize).toList();
      more = page.items.length > _pageSize;
    }

    // If a watched folder detail is open, keep its metadata (revoked/failed/count)
    // synchronized across revisions, including bounded lookup beyond loaded pages.
    LocalFolder? matchedOpenFolder;
    var openFolderMissing = false;
    final targetOpenId = _openFolder?.id;
    if (targetOpenId != null) {
      final allLoaded = replace ? staged : [..._folders, ...staged];
      for (final folder in allLoaded) {
        if (folder.id == targetOpenId) {
          matchedOpenFolder = folder;
          break;
        }
      }
      var lookupFailed = false;
      if (matchedOpenFolder == null && more) {
        var lookupOffset = allLoaded.length;
        while (true) {
          final page = await library.localFolders(reader, lookupOffset, _pageSize + 1);
          if (stale()) return;
          if (page == null) return;
          if (page.problem != null) {
            lookupFailed = true;
            break;
          }
          for (final folder in page.items.take(_pageSize)) {
            if (folder.id == targetOpenId) {
              matchedOpenFolder = folder;
              break;
            }
          }
          if (matchedOpenFolder != null || page.items.length <= _pageSize) break;
          lookupOffset += _pageSize;
        }
      }
      if (matchedOpenFolder == null && replace && !lookupFailed) {
        openFolderMissing = true;
      }
    }

    if (stale()) return;
    setState(() {
      _foldersLoading = false;
      _foldersRefreshing = false;
      _foldersRetryReplace = false;
      _foldersFailed = false;
      _foldersLoadedReader = reader;
      _foldersDirty = false;
      _foldersMore = more;
      if (replace) {
        _folders
          ..clear()
          ..addAll(staged);
      } else {
        _folders.addAll(staged);
      }
      if (_confirmStopFolderId != null &&
          !_folders.any((f) => f.id == _confirmStopFolderId) &&
          _openFolder?.id != _confirmStopFolderId) {
        _confirmStopFolderId = null;
      }
      if (_openFolder != null && _openFolder!.id == targetOpenId) {
        if (matchedOpenFolder != null) {
          _openFolder = matchedOpenFolder;
          _detailNotFound = false;
        } else if (openFolderMissing) {
          _detailNotFound = true;
          _detailTracks.clear();
          _detailMore = false;
          _detailLoading = false;
          _detailRefreshing = false;
          _detailFailed = false;
          if (_confirmStopFolderId == targetOpenId) {
            _confirmStopFolderId = null;
          }
        }
      }
    });
  }

  Future<void> _readIndividual({bool replace = false}) async {
    final reader = _reader;
    final library = _library;
    if (reader == null ||
        library == null ||
        !_open ||
        !_active ||
        _openFolder != null ||
        _individualLoading) {
      return;
    }
    final request = ++_individualRequest;

    bool stale() =>
        !mounted ||
        !_active ||
        !_open ||
        _openFolder != null ||
        request != _individualRequest ||
        !identical(reader, _reader);

    setState(() {
      _individualLoading = true;
      _individualRefreshing = replace;
      _individualFailed = false;
    });

    if (replace) {
      final result = await _fetchBoundedRefresh<MusicPage, Track>(
        loadedCount: _individualTracks.length,
        stale: stale,
        fetchPage: (offset, limit) => library.localTracks(reader, null, offset, limit),
        problemOf: (page) => page.problem,
        itemsOf: (page) => page.tracks,
      );
      if (result == null) return;
      if (result.failed) {
        setState(() {
          _individualLoading = false;
          _individualRefreshing = false;
          _individualFailed = true;
          _individualRetryReplace = true;
        });
        return;
      }
      final staged = [for (final track in result.items) _withLocalOrigin(track, '')];
      setState(() {
        _individualLoading = false;
        _individualRefreshing = false;
        _individualRetryReplace = false;
        _individualFailed = false;
        _individualLoadedReader = reader;
        _individualDirty = false;
        _individualMore = result.more;
        _individualTracks
          ..clear()
          ..addAll(staged);
      });
      return;
    }

    final offset = _individualTracks.length;
    final page = await library.localTracks(reader, null, offset, _pageSize + 1);
    if (stale()) return;
    if (page == null) return;
    if (page.problem != null) {
      setState(() {
        _individualLoading = false;
        _individualRefreshing = false;
        _individualFailed = true;
        _individualRetryReplace = false;
      });
      return;
    }
    final staged = [for (final track in page.tracks.take(_pageSize)) _withLocalOrigin(track, '')];
    setState(() {
      _individualLoading = false;
      _individualRefreshing = false;
      _individualRetryReplace = false;
      _individualFailed = false;
      _individualLoadedReader = reader;
      _individualDirty = false;
      _individualMore = page.tracks.length > _pageSize;
      _individualTracks.addAll(staged);
    });
  }

  Future<void> _readDetail({bool replace = false}) async {
    final reader = _reader;
    final library = _library;
    final folder = _openFolder;
    if (reader == null ||
        library == null ||
        !_open ||
        !_active ||
        folder == null ||
        _detailLoading) {
      return;
    }
    final folderId = folder.id;
    final request = ++_detailRequest;

    bool stale() =>
        !mounted ||
        !_active ||
        !_open ||
        _openFolder?.id != folderId ||
        request != _detailRequest ||
        !identical(reader, _reader);

    setState(() {
      _detailLoading = true;
      _detailRefreshing = replace;
      _detailFailed = false;
    });

    if (replace) {
      final result = await _fetchBoundedRefresh<MusicPage, Track>(
        loadedCount: _detailTracks.length,
        stale: stale,
        fetchPage: (offset, limit) => library.localTracks(reader, folderId, offset, limit),
        problemOf: (page) => page.problem,
        itemsOf: (page) => page.tracks,
      );
      if (result == null) return;
      if (result.failed) {
        setState(() {
          _detailLoading = false;
          _detailRefreshing = false;
          _detailFailed = true;
          _detailRetryReplace = true;
        });
        return;
      }
      final staged = [for (final track in result.items) _withLocalOrigin(track, folderId)];
      setState(() {
        _detailLoading = false;
        _detailRefreshing = false;
        _detailRetryReplace = false;
        _detailFailed = false;
        _detailMore = result.more;
        _detailTracks
          ..clear()
          ..addAll(staged);
      });
      return;
    }

    final offset = _detailTracks.length;
    final page = await library.localTracks(reader, folderId, offset, _pageSize + 1);
    if (stale()) return;
    if (page == null) return;
    if (page.problem != null) {
      setState(() {
        _detailLoading = false;
        _detailRefreshing = false;
        _detailFailed = true;
        _detailRetryReplace = false;
      });
      return;
    }
    final staged = [
      for (final track in page.tracks.take(_pageSize)) _withLocalOrigin(track, folderId),
    ];
    setState(() {
      _detailLoading = false;
      _detailRefreshing = false;
      _detailRetryReplace = false;
      _detailFailed = false;
      _detailMore = page.tracks.length > _pageSize;
      _detailTracks.addAll(staged);
    });
  }

  void _openFolderDetail(LocalFolder folder) {
    if (!_active || !_open || _openFolder != null || _reader == null || _library == null) {
      return;
    }
    widget.onCancelPointers?.call();
    cancelPointers();
    if (_detailScroll.hasClients && _detailScroll.offset != 0) {
      _detailScroll.jumpTo(0);
    }
    setState(() {
      _visit++;
      _confirmStopFolderId = null;
      _individualRequest++;
      _individualLoading = false;
      _individualRefreshing = false;
      _openFolder = folder;
      _clearDetail(clearFolder: false);
    });
    _readDetail();
  }

  void _closeDetail({required bool requireActive}) {
    if (!mounted || !_open || _openFolder == null) return;
    if (requireActive && !widget.isTabActive()) return;
    widget.onCancelPointers?.call();
    cancelPointers();
    final needsFolders = _foldersDirty || !identical(_foldersLoadedReader, _reader);
    final needsIndividual = _individualDirty || !identical(_individualLoadedReader, _reader);
    setState(() {
      _visit++;
      _confirmStopFolderId = null;
      _clearDetail(clearFolder: true);
    });
    if (needsFolders) {
      _refreshFoldersNow();
    }
    if (needsIndividual) {
      _refreshIndividualNow();
    }
  }

  /// Handles system Back within Local files.
  ///
  /// Dismisses inline stop confirmation first, then closes watched folder
  /// detail back to Local files root, and returns `false` at root so
  /// [LibraryFlow] can exit to the Library hub.
  bool pop() {
    if (!_open || !widget.isTabActive()) return false;
    cancelPointers();
    if (_confirmStopFolderId != null) {
      setState(() {
        _visit++;
        _confirmStopFolderId = null;
      });
      return true;
    }
    if (_openFolder != null) {
      _closeDetail(requireActive: true);
      return true;
    }
    return false;
  }

  Future<void> _pickFolder({required bool regrant}) async {
    if (_actionBusy || !mounted || !_open || !widget.isTabActive() || _reader == null) return;
    final reader = _reader;
    final folderScope = LocalFolderImportScope.maybeOf(context);
    final startedFolderId = _openFolder?.id;
    widget.onCancelPointers?.call();
    cancelPointers();
    setState(() {
      _busyAction = regrant ? _LocalBusyAction.regrant : _LocalBusyAction.pickFolder;
      if (startedFolderId != null) {
        _detailNotice = null;
      } else {
        _notice = null;
      }
    });
    FolderResult result;
    try {
      result = folderScope != null
          ? await folderScope.pickFolder()
          : await AudioImportApi().pickFolder();
    } on PlatformException {
      result = FolderResult.failed;
    } catch (_) {
      result = FolderResult.failed;
    } finally {
      if (mounted) {
        setState(() => _busyAction = _LocalBusyAction.none);
      }
    }
    if (!mounted || !_open) return;
    if (result != FolderResult.cancelled) {
      _foldersDirty = true;
    }
    if (!widget.isTabActive()) return;
    final s = Strings.of(context);
    final LocalFilesNotice? nextNotice = switch (result) {
      FolderResult.completed => (
        message: regrant ? s.localFolderSelectionUpdatedNotice : s.localFolderAddedNotice,
        tone: LocalFilesNoticeTone.info,
      ),
      FolderResult.revoked => (
        message: s.localFolderAccessRevoked,
        tone: LocalFilesNoticeTone.warning,
      ),
      FolderResult.failed => (message: s.localFolderTrackFailed, tone: LocalFilesNoticeTone.error),
      FolderResult.cancelled => null,
    };
    if (nextNotice != null) {
      setState(() {
        if (_openFolder != null && _openFolder!.id == startedFolderId) {
          _detailNotice = nextNotice;
        } else if (_openFolder == null) {
          _notice = nextNotice;
        }
      });
    }
    if (result != FolderResult.cancelled && identical(reader, _reader)) {
      _refreshFoldersNow();
      if (_openFolder != null) {
        _refreshDetailNow();
      }
    }
  }

  Future<void> _pickAudio() async {
    if (_actionBusy || !mounted || !_open || !widget.isTabActive() || _reader == null) return;
    final reader = _reader;
    final injectedPick = LocalAudioImportScope.maybeOf(context);
    widget.onCancelPointers?.call();
    cancelPointers();
    setState(() {
      _busyAction = _LocalBusyAction.pickAudio;
      _notice = null;
    });
    AudioImportResult result;
    try {
      result = injectedPick != null ? await injectedPick() : await AudioImportApi().pickAudio();
    } on PlatformException {
      result = AudioImportResult.failed;
    } catch (_) {
      result = AudioImportResult.failed;
    } finally {
      if (mounted) {
        setState(() => _busyAction = _LocalBusyAction.none);
      }
    }
    if (!mounted || !_open) return;
    if (result == AudioImportResult.imported) {
      _individualDirty = true;
    }
    if (!widget.isTabActive()) return;
    final s = Strings.of(context);
    final LocalFilesNotice? nextNotice = switch (result) {
      AudioImportResult.imported => (
        message: s.localAudioImportedNotice,
        tone: LocalFilesNoticeTone.info,
      ),
      AudioImportResult.invalidAudio => (message: s.invalidAudio, tone: LocalFilesNoticeTone.error),
      AudioImportResult.failed => (message: s.importFailed, tone: LocalFilesNoticeTone.error),
      AudioImportResult.cancelled => null,
    };
    if (nextNotice != null) {
      setState(() => _notice = nextNotice);
    }
    if (result == AudioImportResult.imported && identical(reader, _reader)) {
      _refreshIndividualNow();
    }
  }

  Future<void> _rescanFolder(LocalFolder folder) async {
    if (_actionBusy || !mounted || !_open || !widget.isTabActive() || _reader == null) return;
    final reader = _reader;
    final folderScope = LocalFolderImportScope.maybeOf(context);
    final inDetail = _openFolder?.id == folder.id;
    widget.onCancelPointers?.call();
    cancelPointers();
    setState(() {
      _busyAction = _LocalBusyAction.rescan;
      if (inDetail) {
        _detailNotice = null;
      } else {
        _notice = null;
      }
    });
    FolderResult result;
    try {
      result = folderScope != null
          ? await folderScope.rescanFolder(folder.id)
          : await AudioImportApi().rescanFolder(folder.id);
    } on PlatformException {
      result = FolderResult.failed;
    } catch (_) {
      result = FolderResult.failed;
    } finally {
      if (mounted) {
        setState(() => _busyAction = _LocalBusyAction.none);
      }
    }
    if (!mounted || !_open) return;
    if (result != FolderResult.cancelled) {
      _foldersDirty = true;
    }
    if (!widget.isTabActive()) return;
    final s = Strings.of(context);
    final LocalFilesNotice? nextNotice = switch (result) {
      FolderResult.completed => (
        message: s.localFolderRescanCompleted,
        tone: LocalFilesNoticeTone.info,
      ),
      FolderResult.revoked => (
        message: s.localFolderAccessRevoked,
        tone: LocalFilesNoticeTone.warning,
      ),
      FolderResult.failed => (message: s.localFolderRescanFailed, tone: LocalFilesNoticeTone.error),
      FolderResult.cancelled => null,
    };
    if (nextNotice != null) {
      setState(() {
        if (_openFolder?.id == folder.id) {
          _detailNotice = nextNotice;
        } else {
          _notice = nextNotice;
        }
      });
    }
    if (result != FolderResult.cancelled && identical(reader, _reader)) {
      _refreshFoldersNow();
      if (_openFolder?.id == folder.id) {
        _refreshDetailNow();
      }
    }
  }

  void _requestStopFolder(LocalFolder folder) {
    if (_actionBusy || !mounted || !_open || !widget.isTabActive() || _reader == null) return;
    widget.onCancelPointers?.call();
    cancelPointers();
    setState(() {
      _visit++;
      _confirmStopFolderId = folder.id;
    });
  }

  void _cancelStopFolder() {
    if (_actionBusy || !mounted || _confirmStopFolderId == null) return;
    setState(() {
      _visit++;
      _confirmStopFolderId = null;
    });
  }

  Future<void> _confirmStopFolder(LocalFolder folder) async {
    if (_actionBusy || !mounted || !_open || !widget.isTabActive() || _reader == null) return;
    final reader = _reader;
    final folderScope = LocalFolderImportScope.maybeOf(context);
    widget.onCancelPointers?.call();
    cancelPointers();
    setState(() {
      _busyAction = _LocalBusyAction.stop;
    });
    FolderResult result;
    try {
      result = folderScope != null
          ? await folderScope.stopFolder(folder.id)
          : await AudioImportApi().stopFolder(folder.id);
    } on PlatformException {
      result = FolderResult.failed;
    } catch (_) {
      result = FolderResult.failed;
    } finally {
      if (mounted) {
        setState(() => _busyAction = _LocalBusyAction.none);
      }
    }
    if (!mounted || !_open) return;
    if (result == FolderResult.completed) {
      _foldersDirty = true;
      _individualDirty = true;
    }
    if (!widget.isTabActive()) return;
    final s = Strings.of(context);
    if (result == FolderResult.completed) {
      setState(() {
        _visit++;
        _confirmStopFolderId = null;
        _folders.removeWhere((item) => item.id == folder.id);
        if (_openFolder?.id == folder.id) {
          _clearDetail(clearFolder: true);
        }
        _notice = (
          message: s.localFolderStoppedNotice(folder.title),
          tone: LocalFilesNoticeTone.info,
        );
      });
      if (identical(reader, _reader)) {
        _refreshFoldersNow();
        _refreshIndividualNow();
      }
      return;
    }
    if (result == FolderResult.cancelled) {
      setState(() => _confirmStopFolderId = null);
      return;
    }
    final errorNotice = (message: s.localFolderStopFailed, tone: LocalFilesNoticeTone.error);
    setState(() {
      if (_openFolder?.id == folder.id) {
        _detailNotice = errorNotice;
      } else {
        _notice = errorNotice;
      }
    });
  }

  Future<void> _favorite(MusicReader reader, Track track) async {
    if (_favoriting || !mounted || !_open || !widget.isTabActive()) return;
    final scope = MusicLibraryScope.scopeOf(context);
    if (scope == null || !identical(reader, _reader)) return;
    setState(() => _favoriting = true);
    await scope.command(reader, PlaybackAction.favorite, track);
    if (!mounted) return;
    setState(() => _favoriting = false);
  }

  TopBarSpec _rootBar(Strings s) {
    final reader = _reader;
    final visit = _visit;
    bool valid() =>
        mounted &&
        widget.isTabActive() &&
        _open &&
        _openFolder == null &&
        visit == _visit &&
        identical(reader, _reader);

    return TopBarSpec(
      onBack: () {
        if (!valid()) return;
        if (_confirmStopFolderId != null) {
          _cancelStopFolder();
          return;
        }
        widget.onExit();
      },
      trailingActions: [
        TopBarIconAction(
          key: const ValueKey('local-files-top-track-folder'),
          tooltip: s.localTrackFolder,
          icon: Icons.create_new_folder_rounded,
          actionIdentity: ('local-files-top-track-folder', reader, visit, _actionBusy),
          onPressed: _actionBusy || reader == null
              ? null
              : () {
                  if (valid()) _pickFolder(regrant: false);
                },
        ),
        TopBarIconAction(
          key: const ValueKey('local-files-top-import-audio'),
          tooltip: s.chooseAudio,
          icon: Icons.audio_file_rounded,
          actionIdentity: ('local-files-top-import-audio', reader, visit, _actionBusy),
          onPressed: _actionBusy || reader == null
              ? null
              : () {
                  if (valid()) _pickAudio();
                },
        ),
      ],
    );
  }

  TopBarSpec _detailBar(Strings s, MusicLibraryScope? scope, LocalFolder folder) {
    final reader = _reader;
    final visit = _visit;
    bool valid() =>
        mounted &&
        widget.isTabActive() &&
        _open &&
        _openFolder?.id == folder.id &&
        visit == _visit &&
        identical(reader, _reader);

    final lead = _detailNotFound ? null : _detailTracks.firstOrNull;
    final actions = widget.actions;
    final active = lead != null && actions.playing && actions.currentId == lead.id;
    final playEnabled = lead != null && reader != null && scope != null && !_detailNotFound;
    final showTopRescan = !_detailNotFound && !folder.revoked && !folder.failed;
    final rescanning = _busyAction == _LocalBusyAction.rescan;

    return TopBarSpec(
      onBack: () {
        if (valid()) pop();
      },
      trailingActions: [
        TopBarIconAction(
          key: const ValueKey('top-bar-play'),
          tooltip: active ? s.pause : s.listen,
          icon: active ? Icons.pause_rounded : Icons.play_arrow_rounded,
          actionIdentity: lead != null
              ? (
                  actions.playbackIdentity,
                  'local-folder-play',
                  folder.id,
                  reader,
                  visit,
                  lead.id,
                  active,
                )
              : (actions.playbackIdentity, 'local-folder-play', folder.id, reader, visit),
          onPressed: !playEnabled
              ? null
              : () {
                  if (valid()) scope.command(reader, PlaybackAction.start, lead);
                },
        ),
        if (showTopRescan)
          TopBarIconAction(
            key: const ValueKey('local-folder-top-rescan'),
            tooltip: rescanning ? s.localRescanningFolder : s.localRescanFolder,
            icon: rescanning ? Icons.hourglass_top_rounded : Icons.refresh_rounded,
            actionIdentity: ('local-folder-top-rescan', folder.id, reader, visit, _busyAction),
            onPressed: _actionBusy || reader == null
                ? null
                : () {
                    if (valid()) _rescanFolder(folder);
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
    final scope = MusicLibraryScope.scopeOf(context);
    final reader = _reader;
    final visit = _visit;
    final openFolder = _openFolder;
    final hasDetail = openFolder != null;

    bool validRootVisit() =>
        mounted &&
        widget.isTabActive() &&
        _open &&
        _openFolder == null &&
        visit == _visit &&
        identical(reader, _reader);

    bool validDetailVisit(String folderId) =>
        mounted &&
        widget.isTabActive() &&
        _open &&
        _openFolder?.id == folderId &&
        visit == _visit &&
        identical(reader, _reader);

    TrackActions buildActions(bool Function() valid) => TrackActions(
      current: widget.actions.current,
      playing: widget.actions.playing,
      playbackIdentity: widget.actions.playbackIdentity,
      play: (item) => reader == null || scope == null
          ? null
          : () {
              if (valid()) scope.command(reader, PlaybackAction.start, item);
            },
      favorite: (item) => _favoriting || reader == null || scope == null
          ? null
          : () {
              if (valid()) _favorite(reader, item);
            },
    );

    final foldersBusy =
        (_foldersLoading && (!_foldersRefreshing || _folders.isEmpty)) || reader == null;
    final individualBusy =
        (_individualLoading && (!_individualRefreshing || _individualTracks.isEmpty)) ||
        reader == null;
    final detailBusy =
        (_detailLoading && (!_detailRefreshing || _detailTracks.isEmpty)) || reader == null;

    final rootLayer = Offstage(
      offstage: hasDetail,
      child: ExcludeFocus(
        excluding: hasDetail,
        child: TickerMode(
          enabled: !hasDetail,
          child: LocalFilesPage(
            scroll: _rootScroll,
            header: widget.header,
            folders: _folders,
            foldersBusy: foldersBusy,
            foldersFailed: _foldersFailed,
            foldersMore: _foldersMore,
            onLoadMoreFolders: () {
              if (validRootVisit() && reader != null) {
                _readFolders(replace: false);
              }
            },
            onRetryFolders: () {
              if (validRootVisit() && reader != null) {
                _readFolders(replace: _foldersFailed && _foldersRetryReplace);
              }
            },
            onOpenFolder: (folder) {
              if (validRootVisit() && reader != null) _openFolderDetail(folder);
            },
            onTrackFolder: reader == null
                ? null
                : () {
                    if (validRootVisit()) _pickFolder(regrant: false);
                  },
            onRegrantFolder: reader == null
                ? null
                : () {
                    if (validRootVisit()) _pickFolder(regrant: true);
                  },
            onRescanFolder: reader == null
                ? null
                : (folder) {
                    if (validRootVisit()) _rescanFolder(folder);
                  },
            onRequestStopFolder: reader == null
                ? null
                : (folder) {
                    if (validRootVisit()) _requestStopFolder(folder);
                  },
            confirmStopFolderId: _confirmStopFolderId,
            onConfirmStopFolder: reader == null
                ? null
                : (folder) {
                    if (validRootVisit()) _confirmStopFolder(folder);
                  },
            onCancelStopFolder: () {
              if (validRootVisit()) _cancelStopFolder();
            },
            individualTracks: _individualTracks,
            individualBusy: individualBusy,
            individualFailed: _individualFailed,
            individualMore: _individualMore,
            onLoadMoreIndividual: () {
              if (validRootVisit() && reader != null) {
                _readIndividual(replace: false);
              }
            },
            onRetryIndividual: () {
              if (validRootVisit() && reader != null) {
                _readIndividual(replace: _individualFailed && _individualRetryReplace);
              }
            },
            onImportAudio: reader == null
                ? null
                : () {
                    if (validRootVisit()) _pickAudio();
                  },
            individualActions: buildActions(validRootVisit),
            actionBusy: _actionBusy,
            stoppingBusy: _busyAction == _LocalBusyAction.stop,
            scope: (reader, visit),
            notice: _notice,
            onDismissNotice: () {
              if (validRootVisit()) setState(() => _notice = null);
            },
          ),
        ),
      ),
    );

    final Widget? detailLayer = !hasDetail
        ? null
        : LocalFolderDetailPage(
            key: ValueKey(('local-folder-detail', openFolder.id)),
            folder: openFolder,
            scroll: _detailScroll,
            header: widget.header,
            tracks: _detailTracks,
            actions: buildActions(() => validDetailVisit(openFolder.id)),
            scope: (reader, openFolder.id, visit),
            busy: detailBusy,
            failed: _detailFailed,
            more: _detailMore,
            notFound: _detailNotFound,
            actionBusy: _actionBusy,
            rescanning: _busyAction == _LocalBusyAction.rescan,
            stopping: _busyAction == _LocalBusyAction.stop,
            confirmingStop: _confirmStopFolderId == openFolder.id,
            onLoadMore: () {
              if (validDetailVisit(openFolder.id) && reader != null) {
                _readDetail(replace: false);
              }
            },
            onRetry: () {
              if (validDetailVisit(openFolder.id) && reader != null) {
                _readDetail(replace: _detailFailed && _detailRetryReplace);
              }
            },
            onRescan: reader == null || _detailNotFound
                ? null
                : () {
                    if (validDetailVisit(openFolder.id)) _rescanFolder(openFolder);
                  },
            onRegrant: reader == null || _detailNotFound
                ? null
                : () {
                    if (validDetailVisit(openFolder.id)) _pickFolder(regrant: true);
                  },
            onRequestStop: reader == null || _detailNotFound
                ? null
                : () {
                    if (validDetailVisit(openFolder.id)) _requestStopFolder(openFolder);
                  },
            onConfirmStop: () {
              if (validDetailVisit(openFolder.id)) _confirmStopFolder(openFolder);
            },
            onCancelStop: () {
              if (validDetailVisit(openFolder.id)) _cancelStopFolder();
            },
            notice: _detailNotice,
            onDismissNotice: () {
              if (validDetailVisit(openFolder.id)) setState(() => _detailNotice = null);
            },
          );

    final layer = _pointers.listen(
      Stack(fit: StackFit.expand, children: [rootLayer, ?detailLayer]),
    );
    final bar = hasDetail ? _detailBar(s, scope, openFolder) : _rootBar(s);
    return KeyedSubtree(key: _shellKey, child: widget.builder(layer, bar));
  }
}
