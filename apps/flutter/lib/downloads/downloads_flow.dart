import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../music/track_actions.dart';
import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/top_bar.dart';
import 'downloads_page.dart';
import 'downloads_strings.dart';
import 'downloads_widgets.dart';

enum _DownloadsBlockingAction { none, cancel, remove }

typedef _BoundedRefreshResult<T> = ({bool failed, List<T> items, bool more});

/// Stateful coordinator for the shared Downloads destination across Music,
/// Video, and Books.
///
/// Manages bounded transfer and verified-copy paging (`1..100`), origin-stamped
/// playback and favorite commands for playable Music copies, guarded cancel /
/// retry / remove actions, inline removal confirmation with reclaimable bytes,
/// scroll preservation, and revision/inactivity guards.
class DownloadsFlow extends StatefulWidget {
  const DownloadsFlow({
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
  State<DownloadsFlow> createState() => DownloadsFlowState();
}

class DownloadsFlowState extends State<DownloadsFlow> {
  static const _pageSize = 40;
  static const _maxPageLimit = 100;

  final _scroll = ScrollController();
  final _shellKey = GlobalKey();
  final _pointers = PagePointers();

  MusicReader? _reader;
  MusicLibrary? _library;
  bool _active = false;
  bool _open = false;
  int _visit = 0;

  // Collapsible transfers list state.
  final _transfers = <OfflineEntry>[];
  MusicReader? _transfersLoadedReader;
  bool _transfersDirty = false;
  bool _transfersLoading = false;
  bool _transfersRefreshing = false;
  bool _transfersRetryReplace = false;
  bool _transfersFailed = false;
  bool _transfersMore = false;
  bool _transfersExpanded = true;
  int _transfersRequest = 0;

  // Verified offline copies list state.
  final _copies = <OfflineEntry>[];
  MusicReader? _copiesLoadedReader;
  bool _copiesDirty = false;
  bool _copiesLoading = false;
  bool _copiesRefreshing = false;
  bool _copiesRetryReplace = false;
  bool _copiesFailed = false;
  bool _copiesMore = false;
  int _copiesRequest = 0;

  // Action, removal confirmation, favorite, and notice state.
  // Retry may run for the entire transfer on the host, while the bridge
  // explicitly supports concurrent Cancel. Track pending Retry separately from
  // short blocking Cancel/Remove mutations, and gate user-visible outcomes with
  // a monotonic feedback token so late Retry completions never overwrite Cancel.
  _DownloadsBlockingAction _blockingAction = _DownloadsBlockingAction.none;
  String? _blockingEntryId;
  String? _blockingEntryVersion;
  int _blockingActionToken = 0;

  String? _retryingEntryId;
  String? _retryingEntryVersion;
  int _retryToken = 0;

  int _feedbackToken = 0;

  String? _confirmRemoveId;
  String? _confirmRemoveVersion;
  bool _favoriting = false;
  int _favoriteToken = 0;
  DownloadsNotice? _notice;

  bool get _blockingActionBusy => _blockingAction != _DownloadsBlockingAction.none;
  bool get _retryBusy => _retryingEntryId != null;
  bool get _anyActionBusy => _blockingActionBusy || _retryBusy;

  bool get _transfersEntriesFresh =>
      _reader != null &&
      identical(_transfersLoadedReader, _reader) &&
      !_transfersRefreshing &&
      !(_transfersFailed && _transfersRetryReplace);

  bool get _copiesEntriesFresh =>
      _reader != null &&
      identical(_copiesLoadedReader, _reader) &&
      !_copiesRefreshing &&
      !(_copiesFailed && _copiesRetryReplace);

  bool _hasCurrentTransfer(OfflineEntry entry, bool Function(OfflineEntry) predicate) =>
      _transfersEntriesFresh &&
      _transfers.any(
        (item) => item.id == entry.id && item.version == entry.version && predicate(item),
      );

  bool _hasCurrentCopy(OfflineEntry entry, bool Function(OfflineEntry) predicate) =>
      _copiesEntriesFresh &&
      _copies.any(
        (item) => item.id == entry.id && item.version == entry.version && predicate(item),
      );

  void _resetInFlightActions() {
    _blockingActionToken++;
    _retryToken++;
    _feedbackToken++;
    _blockingAction = _DownloadsBlockingAction.none;
    _blockingEntryId = null;
    _blockingEntryVersion = null;
    _retryingEntryId = null;
    _retryingEntryVersion = null;
  }

  void cancelPointers() => _pointers.cancel();

  /// Stamps `downloadId` as the exclusive origin ONLY on playable Music copies.
  Track _trackForEntry(OfflineEntry entry) {
    final track = entry.item;
    if (!isPlayableMusicCopy(entry)) {
      if (track.downloadId == null &&
          track.listening == null &&
          track.parentId == null &&
          track.playlistId == null &&
          track.localOrigin == null) {
        return track;
      }
      return Track(
        id: track.id,
        title: track.title,
        artist: track.artist,
        liked: track.liked,
        artworkAsset: track.artworkAsset,
        imported: track.imported,
        discNumber: track.discNumber,
        trackNumber: track.trackNumber,
      );
    }
    final downloadId = entry.id;
    if (track.downloadId == downloadId &&
        track.listening == null &&
        track.parentId == null &&
        track.playlistId == null &&
        track.localOrigin == null) {
      return track;
    }
    return Track(
      id: track.id,
      title: track.title,
      artist: track.artist,
      liked: track.liked,
      artworkAsset: track.artworkAsset,
      imported: track.imported,
      discNumber: track.discNumber,
      trackNumber: track.trackNumber,
      downloadId: downloadId,
    );
  }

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
  void didUpdateWidget(DownloadsFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final openChanged = _open != widget.open;
    final activeChanged = _active != widget.isTabActive();
    if (openChanged) {
      _open = widget.open;
      _visit++;
      _resetInFlightActions();
      _favoriteToken++;
      _favoriting = false;
      _confirmRemoveId = null;
      _confirmRemoveVersion = null;
      _notice = null;
      _transfersExpanded = true;
      _clearTransfers();
      _clearCopies();
      if (_open && widget.isTabActive() && _reader != null && _library != null) {
        _readTransfers();
        _readCopies();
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

  void _clearTransfers({bool markDirty = false}) {
    _transfersRequest++;
    _transfers.clear();
    _transfersLoadedReader = null;
    _transfersDirty = markDirty;
    _transfersLoading = false;
    _transfersRefreshing = false;
    _transfersRetryReplace = false;
    _transfersFailed = false;
    _transfersMore = false;
  }

  void _clearCopies({bool markDirty = false}) {
    _copiesRequest++;
    _copies.clear();
    _copiesLoadedReader = null;
    _copiesDirty = markDirty;
    _copiesLoading = false;
    _copiesRefreshing = false;
    _copiesRetryReplace = false;
    _copiesFailed = false;
    _copiesMore = false;
  }

  void _clearStaleConfirmationIfMissing() {
    final targetId = _confirmRemoveId;
    final targetVersion = _confirmRemoveVersion;
    if (targetId == null) return;
    bool matches(OfflineEntry entry) =>
        entry.id == targetId && entry.version == targetVersion && entry.canRemove;
    final existsInTransfers = _transfersExpanded && _transfers.any(matches);
    final existsInCopies = _copies.any(matches);
    if (!existsInTransfers && !existsInCopies) {
      _confirmRemoveId = null;
      _confirmRemoveVersion = null;
    }
  }

  void _refreshTransfersNow() {
    if (!mounted ||
        !_open ||
        !_active ||
        !widget.isTabActive() ||
        _reader == null ||
        _library == null) {
      return;
    }
    _transfersRequest++;
    _transfersLoading = false;
    _transfersRefreshing = false;
    _transfersFailed = false;
    _transfersRetryReplace = false;
    _readTransfers(replace: _transfers.isNotEmpty);
  }

  void _refreshCopiesNow() {
    if (!mounted ||
        !_open ||
        !_active ||
        !widget.isTabActive() ||
        _reader == null ||
        _library == null) {
      return;
    }
    _copiesRequest++;
    _copiesLoading = false;
    _copiesRefreshing = false;
    _copiesFailed = false;
    _copiesRetryReplace = false;
    _readCopies(replace: _copies.isNotEmpty);
  }

  void _refreshAllNow() {
    if (!mounted ||
        !_open ||
        !_active ||
        !widget.isTabActive() ||
        _blockingActionBusy ||
        _reader == null ||
        _library == null) {
      return;
    }
    widget.onCancelPointers?.call();
    cancelPointers();
    setState(() {
      _visit++;
      _confirmRemoveId = null;
      _confirmRemoveVersion = null;
    });
    _refreshTransfersNow();
    _refreshCopiesNow();
  }

  void _syncReader() {
    final wasActive = _active;
    _active = widget.isTabActive();
    final scope = MusicLibraryScope.scopeOf(context);
    _library = scope?.notifier;
    if (!_active) {
      if (_open && (_transfersLoading || _anyActionBusy)) {
        _transfersDirty = true;
      }
      if (_open && (_copiesLoading || _anyActionBusy)) {
        _copiesDirty = true;
      }
      _transfersRequest++;
      _copiesRequest++;
      _transfersLoading = false;
      _transfersRefreshing = false;
      _copiesLoading = false;
      _copiesRefreshing = false;
      _visit++;
      _resetInFlightActions();
      _favoriteToken++;
      _favoriting = false;
      _confirmRemoveId = null;
      _confirmRemoveVersion = null;
      return;
    }
    final reader = scope?.notifier?.value;
    if (identical(reader, _reader)) {
      if (!wasActive && _open && reader != null && _library != null) {
        if (_transfersDirty || !identical(_transfersLoadedReader, reader)) {
          _refreshTransfersNow();
        }
        if (_copiesDirty || !identical(_copiesLoadedReader, reader)) {
          _refreshCopiesNow();
        }
      }
      return;
    }
    _reader = reader;
    _visit++;
    _confirmRemoveId = null;
    _confirmRemoveVersion = null;
    if (reader == null) {
      _resetInFlightActions();
      _favoriteToken++;
      _favoriting = false;
      _clearTransfers(markDirty: _open);
      _clearCopies(markDirty: _open);
      return;
    }
    if (!_open) return;
    _refreshTransfersNow();
    _refreshCopiesNow();
  }

  Future<_BoundedRefreshResult<OfflineEntry>?> _fetchBoundedRefresh({
    required int loadedCount,
    required bool Function() stale,
    required Future<OfflinePage?> Function(int offset, int limit) fetchPage,
  }) async {
    final desiredCount = math.max(_pageSize, loadedCount);
    final staged = <OfflineEntry>[];
    var more = false;
    while (staged.length < desiredCount) {
      final remaining = desiredCount - staged.length;
      final chunkTarget = math.min(_maxPageLimit - 1, remaining);
      final offset = staged.length;
      final page = await fetchPage(offset, chunkTarget + 1);
      if (stale()) return null;
      // Null replies are expired reads; await the upcoming revision without failing.
      if (page == null) return null;
      if (page.problem != null) {
        return (failed: true, items: <OfflineEntry>[], more: false);
      }
      final items = page.items;
      final pageHasMore = items.length > chunkTarget;
      staged.addAll(items.take(chunkTarget));
      more = pageHasMore;
      if (!pageHasMore) break;
    }
    return (failed: false, items: staged, more: more);
  }

  Future<void> _readTransfers({bool replace = false}) async {
    final reader = _reader;
    final library = _library;
    if (reader == null || library == null || !_open || !_active || _transfersLoading) return;
    final request = ++_transfersRequest;

    bool stale() =>
        !mounted ||
        !_active ||
        !_open ||
        request != _transfersRequest ||
        !identical(reader, _reader);

    setState(() {
      _transfersLoading = true;
      _transfersRefreshing = replace;
      _transfersFailed = false;
    });

    final List<OfflineEntry> staged;
    final bool more;
    if (replace) {
      final result = await _fetchBoundedRefresh(
        loadedCount: _transfers.length,
        stale: stale,
        fetchPage: (offset, limit) => library.offlinePage(reader, true, offset, limit),
      );
      if (result == null) return;
      if (result.failed) {
        setState(() {
          _transfersLoading = false;
          _transfersRefreshing = false;
          _transfersFailed = true;
          _transfersRetryReplace = true;
        });
        return;
      }
      staged = result.items;
      more = result.more;
    } else {
      final offset = _transfers.length;
      final page = await library.offlinePage(reader, true, offset, _pageSize + 1);
      if (stale()) return;
      if (page == null) return;
      if (page.problem != null) {
        setState(() {
          _transfersLoading = false;
          _transfersRefreshing = false;
          _transfersFailed = true;
          _transfersRetryReplace = false;
        });
        return;
      }
      staged = page.items.take(_pageSize).toList();
      more = page.items.length > _pageSize;
    }

    if (stale()) return;
    setState(() {
      _transfersLoading = false;
      _transfersRefreshing = false;
      _transfersRetryReplace = false;
      _transfersFailed = false;
      _transfersLoadedReader = reader;
      _transfersDirty = false;
      _transfersMore = more;
      if (replace) {
        _transfers
          ..clear()
          ..addAll(staged);
      } else {
        _transfers.addAll(staged);
      }
      _clearStaleConfirmationIfMissing();
    });
  }

  Future<void> _readCopies({bool replace = false}) async {
    final reader = _reader;
    final library = _library;
    if (reader == null || library == null || !_open || !_active || _copiesLoading) return;
    final request = ++_copiesRequest;

    bool stale() =>
        !mounted || !_active || !_open || request != _copiesRequest || !identical(reader, _reader);

    setState(() {
      _copiesLoading = true;
      _copiesRefreshing = replace;
      _copiesFailed = false;
    });

    final List<OfflineEntry> staged;
    final bool more;
    if (replace) {
      final result = await _fetchBoundedRefresh(
        loadedCount: _copies.length,
        stale: stale,
        fetchPage: (offset, limit) => library.offlinePage(reader, false, offset, limit),
      );
      if (result == null) return;
      if (result.failed) {
        setState(() {
          _copiesLoading = false;
          _copiesRefreshing = false;
          _copiesFailed = true;
          _copiesRetryReplace = true;
        });
        return;
      }
      staged = result.items;
      more = result.more;
    } else {
      final offset = _copies.length;
      final page = await library.offlinePage(reader, false, offset, _pageSize + 1);
      if (stale()) return;
      if (page == null) return;
      if (page.problem != null) {
        setState(() {
          _copiesLoading = false;
          _copiesRefreshing = false;
          _copiesFailed = true;
          _copiesRetryReplace = false;
        });
        return;
      }
      staged = page.items.take(_pageSize).toList();
      more = page.items.length > _pageSize;
    }

    if (stale()) return;
    setState(() {
      _copiesLoading = false;
      _copiesRefreshing = false;
      _copiesRetryReplace = false;
      _copiesFailed = false;
      _copiesLoadedReader = reader;
      _copiesDirty = false;
      _copiesMore = more;
      if (replace) {
        _copies
          ..clear()
          ..addAll(staged);
      } else {
        _copies.addAll(staged);
      }
      _clearStaleConfirmationIfMissing();
    });
  }

  /// Handles Back within Downloads.
  ///
  /// Dismisses any open inline removal confirmation first, then exits Downloads
  /// via [DownloadsFlow.onExit]. Returns `false` when closed or inactive.
  bool pop() {
    if (!_open || !widget.isTabActive()) return false;
    cancelPointers();
    if (_confirmRemoveId != null) {
      setState(() {
        _visit++;
        _confirmRemoveId = null;
        _confirmRemoveVersion = null;
      });
      return true;
    }
    widget.onCancelPointers?.call();
    widget.onExit();
    return true;
  }

  void _toggleTransfers() {
    if (!mounted || !_open || !widget.isTabActive()) return;
    setState(() {
      _transfersExpanded = !_transfersExpanded;
      if (!_transfersExpanded && _confirmRemoveId != null) {
        final confirmingTransfer = _transfers.any((entry) => entry.id == _confirmRemoveId);
        if (confirmingTransfer) {
          _visit++;
          _confirmRemoveId = null;
          _confirmRemoveVersion = null;
        }
      }
    });
  }

  void _requestRemove(OfflineEntry entry) {
    if (_anyActionBusy ||
        !entry.canRemove ||
        !mounted ||
        !_open ||
        !widget.isTabActive() ||
        _reader == null) {
      return;
    }
    final isCurrent =
        (_transfersExpanded && _hasCurrentTransfer(entry, (item) => item.canRemove)) ||
        _hasCurrentCopy(entry, (item) => item.canRemove);
    if (!isCurrent) return;
    widget.onCancelPointers?.call();
    cancelPointers();
    setState(() {
      _visit++;
      _confirmRemoveId = entry.id;
      _confirmRemoveVersion = entry.version;
    });
  }

  void _cancelRemove() {
    if (_anyActionBusy || !mounted || _confirmRemoveId == null) return;
    setState(() {
      _visit++;
      _confirmRemoveId = null;
      _confirmRemoveVersion = null;
    });
  }

  Future<void> _manageDownload(OfflineEntry entry, OfflineAction action) async {
    final reader = _reader;
    final library = _library;
    if (!mounted || !_open || !widget.isTabActive() || reader == null || library == null) {
      return;
    }

    // Retry can block on the host for the entire transfer while the bridge
    // explicitly allows concurrent Cancel. Only Cancel may run while Retry is
    // pending; Cancel and Remove remain mutually exclusive with all mutations.
    final busy = switch (action) {
      OfflineAction.cancel => _blockingActionBusy,
      OfflineAction.retry || OfflineAction.remove => _anyActionBusy,
    };
    if (busy) return;

    final allowed = switch (action) {
      OfflineAction.cancel =>
        entry.canCancel && _hasCurrentTransfer(entry, (item) => item.canCancel),
      OfflineAction.retry => entry.canRetry && _hasCurrentTransfer(entry, (item) => item.canRetry),
      OfflineAction.remove =>
        entry.canRemove &&
            _confirmRemoveId == entry.id &&
            _confirmRemoveVersion == entry.version &&
            ((_transfersExpanded && _hasCurrentTransfer(entry, (item) => item.canRemove)) ||
                _hasCurrentCopy(entry, (item) => item.canRemove)),
    };
    if (!allowed) return;

    final isRetry = action == OfflineAction.retry;
    final retryToken = isRetry ? ++_retryToken : 0;
    final blockingToken = isRetry ? 0 : ++_blockingActionToken;
    final feedbackToken = ++_feedbackToken;

    widget.onCancelPointers?.call();
    cancelPointers();
    setState(() {
      if (isRetry) {
        _retryingEntryId = entry.id;
        _retryingEntryVersion = entry.version;
      } else {
        _blockingAction = action == OfflineAction.cancel
            ? _DownloadsBlockingAction.cancel
            : _DownloadsBlockingAction.remove;
        _blockingEntryId = entry.id;
        _blockingEntryVersion = entry.version;
      }
      if (action != OfflineAction.remove && _confirmRemoveId != null) {
        _visit++;
        _confirmRemoveId = null;
        _confirmRemoveVersion = null;
      }
      _notice = null;
    });

    PlaybackProblem? problem;
    try {
      problem = await library.manageDownload(reader, entry.id, entry.version, action);
    } catch (_) {
      problem = PlaybackProblem.failed;
    } finally {
      if (mounted) {
        if (isRetry && retryToken == _retryToken) {
          setState(() {
            _retryingEntryId = null;
            _retryingEntryVersion = null;
          });
        } else if (!isRetry && blockingToken == _blockingActionToken) {
          setState(() {
            _blockingAction = _DownloadsBlockingAction.none;
            _blockingEntryId = null;
            _blockingEntryVersion = null;
          });
        }
      }
    }

    // Discard late outcomes after close, deactivation, disconnect, or newer action.
    final sameAction = isRetry ? retryToken == _retryToken : blockingToken == _blockingActionToken;
    if (!mounted ||
        !_open ||
        !widget.isTabActive() ||
        !sameAction ||
        feedbackToken != _feedbackToken ||
        _reader == null) {
      return;
    }

    final sameReader = identical(reader, _reader);
    final s = Strings.of(context);

    if (problem == null) {
      final DownloadsNotice nextNotice = switch (action) {
        OfflineAction.cancel => (
          message: s.downloadsCancelledNotice(entry.item.title),
          tone: DownloadsNoticeTone.info,
        ),
        OfflineAction.retry => (
          message: s.downloadsRetriedNotice(entry.item.title),
          tone: DownloadsNoticeTone.info,
        ),
        OfflineAction.remove => (
          message: s.downloadsRemovedNotice(entry.item.title, entry.reclaimableBytes),
          tone: DownloadsNoticeTone.info,
        ),
      };
      setState(() {
        if (action == OfflineAction.remove) {
          _visit++;
          _confirmRemoveId = null;
          _confirmRemoveVersion = null;
          _transfers.removeWhere((item) => item.id == entry.id && item.version == entry.version);
          _copies.removeWhere((item) => item.id == entry.id && item.version == entry.version);
        }
        _notice = nextNotice;
      });
      // Avoid restarting reads if a newer Library revision already triggered a refresh.
      if (sameReader) {
        _refreshTransfersNow();
        _refreshCopiesNow();
      }
      return;
    }

    // Ignore stale failures once a newer Library revision or refreshed entry version
    // has already superseded this state.
    if (!sameReader) return;
    if (isRetry &&
        !_transfers.any((item) => item.id == entry.id && item.version == entry.version)) {
      return;
    }

    setState(() {
      if (action == OfflineAction.remove) {
        _visit++;
        _confirmRemoveId = null;
        _confirmRemoveVersion = null;
      }
      _notice = (
        message: s.downloadsActionFailed(action, problem!),
        tone: DownloadsNoticeTone.error,
      );
    });
  }

  Future<void> _favorite(MusicReader reader, OfflineEntry entry) async {
    if (_favoriting || !isPlayableMusicCopy(entry) || !mounted || !_open || !widget.isTabActive()) {
      return;
    }
    final scope = MusicLibraryScope.scopeOf(context);
    if (scope == null || !identical(reader, _reader)) return;
    final token = ++_favoriteToken;
    setState(() => _favoriting = true);
    var ok = false;
    try {
      ok = await scope.command(reader, PlaybackAction.favorite, _trackForEntry(entry));
    } finally {
      if (mounted && token == _favoriteToken) {
        setState(() => _favoriting = false);
      }
    }
    if (!ok &&
        mounted &&
        _open &&
        widget.isTabActive() &&
        token == _favoriteToken &&
        identical(reader, _reader)) {
      final s = Strings.of(context);
      setState(() {
        _notice = (message: s.favoriteFailed, tone: DownloadsNoticeTone.error);
      });
    }
  }

  TopBarSpec _topBar(Strings s) {
    final reader = _reader;
    final visit = _visit;
    final refreshDisabled = reader == null || _blockingActionBusy;
    bool valid() =>
        mounted && widget.isTabActive() && _open && visit == _visit && identical(reader, _reader);

    return TopBarSpec(
      onBack: () {
        if (valid()) pop();
      },
      trailingActions: [
        TopBarIconAction(
          key: const ValueKey('downloads-top-refresh'),
          tooltip: s.downloadsRefresh,
          icon: Icons.refresh_rounded,
          actionIdentity: ('downloads-top-refresh', reader, visit, refreshDisabled),
          onPressed: refreshDisabled
              ? null
              : () {
                  if (valid()) _refreshAllNow();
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

    bool validVisit() =>
        mounted && widget.isTabActive() && _open && visit == _visit && identical(reader, _reader);

    final transfersBusy =
        (_transfersLoading && (!_transfersRefreshing || _transfers.isEmpty)) || reader == null;
    final copiesBusy =
        (_copiesLoading && (!_copiesRefreshing || _copies.isEmpty)) || reader == null;
    final transfersFresh = _transfersEntriesFresh;
    final copiesFresh = _copiesEntriesFresh;

    final layer = _pointers.listen(
      DownloadsPage(
        scroll: _scroll,
        header: widget.header,
        transfers: _transfers,
        transfersBusy: transfersBusy,
        transfersFailed: _transfersFailed,
        transfersMore: _transfersMore,
        transfersExpanded: _transfersExpanded,
        onToggleTransfers: () {
          if (validVisit()) _toggleTransfers();
        },
        onLoadMoreTransfers: () {
          if (validVisit() && reader != null) {
            _readTransfers(replace: false);
          }
        },
        onRetryTransfers: () {
          if (validVisit() && reader != null) {
            _readTransfers(replace: _transfersFailed && _transfersRetryReplace);
          }
        },
        onCancelTransfer: reader == null
            ? null
            : (entry) {
                if (validVisit()) _manageDownload(entry, OfflineAction.cancel);
              },
        onRetryTransfer: reader == null
            ? null
            : (entry) {
                if (validVisit()) _manageDownload(entry, OfflineAction.retry);
              },
        copies: _copies,
        copiesBusy: copiesBusy,
        copiesFailed: _copiesFailed,
        copiesMore: _copiesMore,
        onLoadMoreCopies: () {
          if (validVisit() && reader != null) {
            _readCopies(replace: false);
          }
        },
        onRetryCopies: () {
          if (validVisit() && reader != null) {
            _readCopies(replace: _copiesFailed && _copiesRetryReplace);
          }
        },
        actions: widget.actions,
        stampedTrackFor: _trackForEntry,
        onPlayCopy: (entry) {
          if (!isPlayableMusicCopy(entry) || reader == null || scope == null) return null;
          final stamped = _trackForEntry(entry);
          return () {
            if (validVisit()) scope.command(reader, PlaybackAction.start, stamped);
          };
        },
        onFavoriteCopy: (entry) {
          if (!isPlayableMusicCopy(entry) || _favoriting || reader == null || scope == null) {
            return null;
          }
          return () {
            if (validVisit()) _favorite(reader, entry);
          };
        },
        onRequestRemove: reader == null
            ? null
            : (entry) {
                if (validVisit()) _requestRemove(entry);
              },
        confirmRemoveId: _confirmRemoveId,
        confirmRemoveVersion: _confirmRemoveVersion,
        onConfirmRemove: reader == null
            ? null
            : (entry) {
                if (validVisit()) _manageDownload(entry, OfflineAction.remove);
              },
        onCancelRemove: () {
          if (validVisit()) _cancelRemove();
        },
        cancelDisabled: _blockingActionBusy || !transfersFresh,
        retryDisabled: _anyActionBusy || !transfersFresh,
        transferRemoveDisabled: _anyActionBusy || !transfersFresh,
        copyRemoveDisabled: _anyActionBusy || !copiesFresh,
        cancellingEntryId: _blockingAction == _DownloadsBlockingAction.cancel
            ? _blockingEntryId
            : null,
        cancellingEntryVersion: _blockingAction == _DownloadsBlockingAction.cancel
            ? _blockingEntryVersion
            : null,
        retryingEntryId: _retryingEntryId,
        retryingEntryVersion: _retryingEntryVersion,
        removingEntryId: _blockingAction == _DownloadsBlockingAction.remove
            ? _blockingEntryId
            : null,
        removingEntryVersion: _blockingAction == _DownloadsBlockingAction.remove
            ? _blockingEntryVersion
            : null,
        scope: (reader, visit),
        notice: _notice,
        onDismissNotice: () {
          if (validVisit()) setState(() => _notice = null);
        },
      ),
    );

    final bar = _topBar(s);
    return KeyedSubtree(key: _shellKey, child: widget.builder(layer, bar));
  }
}
