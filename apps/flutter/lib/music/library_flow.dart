import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../downloads/downloads_flow.dart';
import '../music_library.dart';
import '../playback.g.dart';
import '../search/search_models.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import '../ui/top_bar.dart';
import 'album_directory.dart';
import 'artist_directory.dart';
import 'audio_import.dart';
import 'destination_detail.dart';
import 'library_directory_strings.dart';
import 'listening_feed.dart';
import 'local_files_flow.dart';
import 'local_files_strings.dart';
import 'media_card.dart';
import 'media_collection.dart';
import 'media_row.dart';
import 'playlist_directory_strings.dart';
import 'playlist_flow.dart';
import 'track_actions.dart';

enum _LibrarySection { likes, listening, albums, artists, playlists, localFiles, downloads }

typedef _BoundedRefreshResult<P, T> = ({bool failed, List<T> items, bool more, P? firstPage});

class LibraryFlow extends StatefulWidget {
  const LibraryFlow({
    required this.builder,
    required this.isActive,
    super.key,
    required this.header,
    required this.tracks,
    required this.actions,
    this.onOpenDownloads,
  });

  final Widget Function(Widget, TopBarSpec?) builder;
  final bool Function() isActive;
  final double header;
  final List<Track> tracks;
  final TrackActions actions;
  final VoidCallback? onOpenDownloads;

  @override
  State<LibraryFlow> createState() => LibraryFlowState();
}

class LibraryFlowState extends State<LibraryFlow> {
  static const _pageSize = 40;
  static const _maxPageLimit = 100;

  final _scroll = ScrollController();
  final _hub = ScrollController();
  final _albumsScroll = ScrollController();
  final _artistsScroll = ScrollController();
  final _detailScroll = ScrollController();
  final _detailTopBarSolid = ValueNotifier<double>(1.0);
  final _playlistFlow = GlobalKey<PlaylistFlowState>();
  final _localFilesFlow = GlobalKey<LocalFilesFlowState>();
  final _downloadsFlow = GlobalKey<DownloadsFlowState>();
  final _pointers = PagePointers();
  bool _visited = false;
  bool _active = false;

  void cancelPointers() {
    _pointers.cancel();
    _playlistFlow.currentState?.cancelPointers();
    _localFilesFlow.currentState?.cancelPointers();
    _downloadsFlow.currentState?.cancelPointers();
  }

  void popToRootOrScrollTop() {
    cancelPointers();
    if (_hasSubpage) {
      if (!widget.isActive()) return;
      setState(() {
        _visit++;
        _favoriteError = false;
        _section = null;
        _view = null;
        _removed = null;
        _resetActivity();
        _clearDirectory();
        _clearDetail();
      });
      return;
    }
    if (!_hub.hasClients || _hub.offset == 0) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _hub.jumpTo(0);
    } else {
      _hub.animateTo(0, duration: Durations.medium2, curve: Easing.standard);
    }
  }

  MusicReader? _reader;
  MusicLibrary? _library;
  final _tracks = <Track>[];
  int? _total;

  _LibrarySection? _section;
  ListeningView? _view;
  final _activity = <Track>[];
  bool _reading = false;
  bool _readFailed = false;
  bool _more = false;
  int _request = 0;

  // Directory state (Albums / Artists) preserved across nested detail visits.
  bool _albumsFavoritesOnly = false;
  bool _artistsFavoritesOnly = false;
  AlbumGridDensity _albumDensity = AlbumGridDensity.standard;
  ArtistDirectoryView _artistView = ArtistDirectoryView.indexed;
  final _directoryItems = <MusicDestination>[];
  List<String>? _artistIndex;
  MusicReader? _artistIndexReader;
  String? _selectedArtistBucket;
  MusicReader? _directoryReader;
  bool _directoryDirty = false;
  bool _directoryLoading = false;
  bool _directoryRefreshing = false;
  bool _directoryRetryReplace = false;
  bool _directoryFailed = false;
  bool _directoryMore = false;
  int _directoryRequest = 0;

  // Nested Level 2 DestinationDetail state.
  MusicDestination? _detailDestination;
  final _detailTracks = <Track>[];
  List<int>? _detailDiscs;
  MusicReader? _detailDiscsReader;
  int? _selectedDetailDisc;
  bool _detailLoading = false;
  bool _detailRefreshing = false;
  bool _detailRetryReplace = false;
  bool _detailFailed = false;
  bool _detailMore = false;
  int _detailRequest = 0;

  int _visit = 0;
  bool _loading = false;
  bool _failed = false;
  bool _saving = false;
  bool _favoriteError = false;
  Track? _removed;

  bool get _hasSubpage => _section != null;
  bool get _hasDetail => _detailDestination != null;
  bool get _isDirectory =>
      _section == _LibrarySection.albums || _section == _LibrarySection.artists;
  bool get _directoryIsArtists => _section == _LibrarySection.artists;
  bool get _directoryFavoritesOnly =>
      _directoryIsArtists ? _artistsFavoritesOnly : _albumsFavoritesOnly;

  ScrollController get _activeDirectoryScroll =>
      _directoryIsArtists ? _artistsScroll : _albumsScroll;

  MusicDestination _copyDestination(MusicDestination d, {required bool liked}) => MusicDestination(
    id: d.id,
    title: d.title,
    artist: d.artist,
    liked: liked,
    subtitle: d.subtitle,
    artworkAsset: d.artworkAsset,
  );

  Track _withParentId(Track track, String parentId) => track.parentId == parentId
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
          parentId: track.parentId ?? parentId,
        );

  void _open(ListeningView? view) {
    final target = view == null ? _LibrarySection.likes : _LibrarySection.listening;
    if (!widget.isActive() ||
        _reader == null ||
        (!_hasDetail && _section == target && (target == _LibrarySection.likes || view == _view))) {
      return;
    }
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _section = target;
      _view = view;
      _clearDetail();
      _clearDirectory();
      _resetActivity();
    });
  }

  void _openDirectory(_LibrarySection target) {
    assert(target == _LibrarySection.albums || target == _LibrarySection.artists);
    if (!widget.isActive() || _reader == null || (!_hasDetail && _section == target)) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _removed = null;
      _section = target;
      _view = null;
      _clearDetail();
      _resetActivity();
      _resetDirectory(load: true);
    });
  }

  void _openPlaylists() {
    if (!widget.isActive() || _reader == null || _section == _LibrarySection.playlists) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _removed = null;
      _section = _LibrarySection.playlists;
      _view = null;
      _clearDetail();
      _clearDirectory();
      _resetActivity();
    });
  }

  void _createPlaylistFromHub() {
    if (!widget.isActive() || _reader == null || _library == null) return;
    _playlistFlow.currentState?.startCreate(
      onEnterSection: () {
        if (!mounted || !widget.isActive()) return;
        cancelPointers();
        setState(() {
          _visit++;
          _favoriteError = false;
          _removed = null;
          _section = _LibrarySection.playlists;
          _view = null;
          _clearDetail();
          _clearDirectory();
          _resetActivity();
        });
      },
    );
  }

  void _exitPlaylists() {
    if (!mounted || !widget.isActive() || _section != _LibrarySection.playlists) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _removed = null;
      _section = null;
      _view = null;
      _clearDetail();
      _clearDirectory();
      _resetActivity();
    });
  }

  void _openLocalFiles() {
    if (!widget.isActive() || _reader == null || _section == _LibrarySection.localFiles) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _removed = null;
      _section = _LibrarySection.localFiles;
      _view = null;
      _clearDetail();
      _clearDirectory();
      _resetActivity();
    });
  }

  void _exitLocalFiles() {
    if (!mounted || !widget.isActive() || _section != _LibrarySection.localFiles) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _removed = null;
      _section = null;
      _view = null;
      _clearDetail();
      _clearDirectory();
      _resetActivity();
    });
  }

  void _openDownloads() {
    if (!widget.isActive() || _reader == null) return;
    if (widget.onOpenDownloads case final openDownloads?) {
      cancelPointers();
      openDownloads();
      return;
    }
    if (_section == _LibrarySection.downloads) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _removed = null;
      _section = _LibrarySection.downloads;
      _view = null;
      _clearDetail();
      _clearDirectory();
      _resetActivity();
    });
  }

  void _exitDownloads() {
    if (!mounted || !widget.isActive() || _section != _LibrarySection.downloads) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _removed = null;
      _section = null;
      _view = null;
      _clearDetail();
      _clearDirectory();
      _resetActivity();
    });
  }

  void _openDestination(MusicDestination destination) {
    if (!widget.isActive() || !_isDirectory || _hasDetail || _reader == null || _library == null) {
      return;
    }
    cancelPointers();
    _detailTopBarSolid.value = !destination.artist && destination.artworkAsset != null ? 0.0 : 1.0;
    setState(() {
      _visit++;
      _favoriteError = false;
      _detailDestination = destination;
      _detailDiscs = null;
      _detailDiscsReader = null;
      _selectedDetailDisc = null;
      _resetDetailItems(load: true);
    });
  }

  /// Opens the library detail page for a local search hit from any state.
  ///
  /// Albums and artists enter their directory section and push the
  /// destination detail in a single transition. Playlists open by library ID.
  ///
  /// Returns `true` when the hit kind is handled and the flow is active.
  bool openLocalSearchHit(SearchHitItem hit) {
    if (!hit.isLocal || !widget.isActive() || _reader == null || _library == null) return false;
    switch (hit.kind) {
      case SearchKind.albums:
      case SearchKind.artists:
        final target = hit.kind == SearchKind.albums
            ? _LibrarySection.albums
            : _LibrarySection.artists;
        final destination = MusicDestination(
          id: hit.id,
          title: hit.title,
          artist: hit.kind == SearchKind.artists,
          liked: false,
          subtitle: hit.artists.isNotEmpty
              ? hit.artists
              : (hit.album.isNotEmpty ? hit.album : null),
          artworkAsset: hit.artworkAsset,
        );
        cancelPointers();
        _detailTopBarSolid.value = !destination.artist && destination.artworkAsset != null
            ? 0.0
            : 1.0;
        setState(() {
          _visit++;
          _favoriteError = false;
          _removed = null;
          _section = target;
          _view = null;
          _clearDirectory();
          _resetActivity();
          _detailDestination = destination;
          _detailDiscs = null;
          _detailDiscsReader = null;
          _selectedDetailDisc = null;
          _resetDetailItems(load: true);
        });
        return true;
      case SearchKind.playlists:
        final flow = _playlistFlow.currentState;
        if (flow == null || hit.id.isEmpty) return false;
        _openPlaylists();
        flow.openPlaylistById(hit.id);
        return true;
      default:
        return false;
    }
  }

  void _setDirectoryFavoritesOnly(bool favoritesOnly) {
    if (!widget.isActive() ||
        !_isDirectory ||
        _hasDetail ||
        _reader == null ||
        _library == null ||
        _directoryFavoritesOnly == favoritesOnly) {
      return;
    }
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      if (_directoryIsArtists) {
        _artistsFavoritesOnly = favoritesOnly;
        _artistIndex = null;
        _artistIndexReader = null;
        _selectedArtistBucket = null;
      } else {
        _albumsFavoritesOnly = favoritesOnly;
      }
      _resetDirectoryItems(load: true);
    });
    final controller = _activeDirectoryScroll;
    if (controller.hasClients && controller.offset != 0) {
      controller.jumpTo(0);
    }
  }

  void _setArtistBucket(String? bucket) {
    if (!widget.isActive() ||
        _section != _LibrarySection.artists ||
        _hasDetail ||
        _reader == null ||
        _library == null) {
      return;
    }
    if (bucket != null && (_artistIndex == null || !_artistIndex!.contains(bucket))) return;
    if (_selectedArtistBucket == bucket) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _selectedArtistBucket = bucket;
      _resetDirectoryItems(load: true);
    });
    if (_artistsScroll.hasClients && _artistsScroll.offset != 0) {
      _artistsScroll.jumpTo(0);
    }
  }

  void _setDetailDisc(int? disc) {
    final destination = _detailDestination;
    if (!widget.isActive() ||
        destination == null ||
        destination.artist ||
        _reader == null ||
        _library == null) {
      return;
    }
    if (disc != null && (_detailDiscs == null || !_detailDiscs!.contains(disc))) return;
    if (_selectedDetailDisc == disc) return;
    cancelPointers();
    setState(() {
      _visit++;
      _favoriteError = false;
      _selectedDetailDisc = disc;
      _resetDetailItems(load: true);
    });
  }

  void _setAlbumDensity(AlbumGridDensity density) {
    if (!widget.isActive() || _section != _LibrarySection.albums || _hasDetail) return;
    if (_albumDensity != density) setState(() => _albumDensity = density);
  }

  void _setArtistView(ArtistDirectoryView view) {
    if (!widget.isActive() || _section != _LibrarySection.artists || _hasDetail) return;
    cancelPointers();
    if (_artistView != view) setState(() => _artistView = view);
  }

  void _resetActivity() {
    _request++;
    _activity.clear();
    _more = _reading = _readFailed = false;
    if (_view != null && _reader != null) _readActivity();
  }

  void _clearDirectoryItems({bool markDirty = false}) {
    _directoryRequest++;
    _directoryItems.clear();
    _directoryReader = null;
    _directoryDirty = markDirty;
    _directoryLoading = false;
    _directoryRefreshing = false;
    _directoryRetryReplace = false;
    _directoryFailed = false;
    _directoryMore = false;
  }

  void _clearDirectory() {
    _clearDirectoryItems();
    _artistIndex = null;
    _artistIndexReader = null;
    _selectedArtistBucket = null;
  }

  void _resetDirectoryItems({required bool load}) {
    _clearDirectoryItems();
    if (load && _isDirectory && _reader != null && _library != null) {
      _readDirectory();
    }
  }

  void _resetDirectory({required bool load}) {
    _clearDirectory();
    if (load && _isDirectory && _reader != null && _library != null) {
      _readDirectory();
    }
  }

  void _clearDetailItems() {
    _detailRequest++;
    _detailTracks.clear();
    _detailLoading = false;
    _detailRefreshing = false;
    _detailRetryReplace = false;
    _detailFailed = false;
    _detailMore = false;
  }

  void _clearDetail() {
    _clearDetailItems();
    _detailDestination = null;
    _detailDiscs = null;
    _detailDiscsReader = null;
    _selectedDetailDisc = null;
    _detailTopBarSolid.value = 1.0;
  }

  void _resetDetailItems({required bool load}) {
    _clearDetailItems();
    if (load && _detailDestination != null && _reader != null && _library != null) {
      _readDetail();
    }
  }

  static bool _hasMultiDiscSelection(List<int> discs, int selectedDisc) {
    if (!discs.contains(selectedDisc)) return false;
    final positive = <int>{};
    for (final disc in discs) {
      if (disc > 0) positive.add(disc);
    }
    return positive.length >= 2;
  }

  Future<_BoundedRefreshResult<P, T>?> _fetchBoundedRefresh<P, T>({
    required int loadedCount,
    required bool Function() stale,
    required Future<P?> Function(int offset, int limit) fetchPage,
    required PlaybackProblem? Function(P page) problemOf,
    required List<T> Function(P page) itemsOf,
  }) async {
    final desiredCount = math.max(_pageSize, loadedCount);
    final staged = <T>[];
    P? firstPage;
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
        return (failed: true, items: <T>[], more: false, firstPage: null);
      }
      if (offset == 0) firstPage = page;
      final items = itemsOf(page);
      final pageHasMore = items.length > chunkTarget;
      staged.addAll(items.take(chunkTarget));
      more = pageHasMore;
      if (!pageHasMore) break;
    }
    return (failed: false, items: staged, more: more, firstPage: firstPage);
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
    if (!mounted || request != _request || !identical(reader, _reader)) return;
    // Null replies are expired reads; await the upcoming revision without failing.
    if (page == null) return;
    setState(() {
      _reading = false;
      if (page.problem != null) {
        _readFailed = true;
        return;
      }
      _more = history && page.tracks.length > 40;
      _activity.addAll(page.tracks.take(history ? 40 : 50));
    });
  }

  Future<void> _readDirectory({bool replace = false}) async {
    final reader = _reader;
    final library = _library;
    if (reader == null || library == null || !_isDirectory || _directoryLoading) return;
    final artists = _directoryIsArtists;
    final favoritesOnly = _directoryFavoritesOnly;
    final bucket = artists ? _selectedArtistBucket : null;
    final request = ++_directoryRequest;

    bool stale() =>
        !mounted ||
        !_active ||
        request != _directoryRequest ||
        !identical(reader, _reader) ||
        !_isDirectory ||
        artists != _directoryIsArtists ||
        favoritesOnly != _directoryFavoritesOnly ||
        (artists ? _selectedArtistBucket : null) != bucket;

    Future<DirectoryPage?> fetchPage(int offset, int limit) => bucket != null
        ? library.artistPage(reader, bucket, favoritesOnly, offset, limit)
        : library.directoryPage(reader, artists, favoritesOnly, offset, limit);

    setState(() {
      _directoryLoading = true;
      _directoryRefreshing = replace;
      _directoryFailed = false;
    });

    final List<MusicDestination> staged;
    final bool more;
    final bool isFirstPage;
    List<String>? capturedIndex;

    if (replace) {
      final result = await _fetchBoundedRefresh<DirectoryPage, MusicDestination>(
        loadedCount: _directoryItems.length,
        stale: stale,
        fetchPage: fetchPage,
        problemOf: (page) => page.problem,
        itemsOf: (page) => page.items,
      );
      if (result == null) return;
      if (result.failed) {
        setState(() {
          _directoryLoading = false;
          _directoryRefreshing = false;
          _directoryFailed = true;
          _directoryRetryReplace = true;
        });
        return;
      }
      staged = result.items;
      more = result.more;
      isFirstPage = true;
      if (artists) capturedIndex = result.firstPage?.artistIndex;
    } else {
      final offset = _directoryItems.length;
      final page = await fetchPage(offset, _pageSize + 1);
      if (stale()) return;
      // Null replies are expired reads; await the upcoming revision without failing.
      if (page == null) return;
      if (page.problem != null) {
        setState(() {
          _directoryLoading = false;
          _directoryRefreshing = false;
          _directoryFailed = true;
          _directoryRetryReplace = false;
        });
        return;
      }
      staged = page.items.take(_pageSize).toList();
      more = page.items.length > _pageSize;
      isFirstPage = offset == 0;
      if (artists && isFirstPage) capturedIndex = page.artistIndex;
    }

    if (isFirstPage && staged.isEmpty && bucket != null) {
      setState(() {
        _directoryLoading = false;
        _directoryRefreshing = false;
        _directoryRetryReplace = false;
        _directoryFailed = false;
        _selectedArtistBucket = null;
        _artistIndex = null;
        _artistIndexReader = null;
        _directoryItems.clear();
        _directoryMore = false;
      });
      _readDirectory();
      return;
    }

    final needsIndexRefresh =
        artists &&
        bucket != null &&
        capturedIndex == null &&
        (replace || (isFirstPage && !identical(_artistIndexReader, reader)));
    if (needsIndexRefresh) {
      final metaPage = await library.directoryPage(reader, true, favoritesOnly, 0, 1);
      if (stale()) return;
      // Null replies are expired reads; await the upcoming revision without failing.
      if (metaPage == null) return;
      if (metaPage.problem != null) {
        setState(() {
          _directoryLoading = false;
          _directoryRefreshing = false;
          _directoryFailed = true;
          _directoryRetryReplace = replace;
        });
        return;
      }
      capturedIndex = metaPage.artistIndex;
    }

    if (bucket != null && capturedIndex != null && !capturedIndex.contains(bucket)) {
      setState(() {
        _directoryLoading = false;
        _directoryRefreshing = false;
        _directoryRetryReplace = false;
        _directoryFailed = false;
        _selectedArtistBucket = null;
        _artistIndex = null;
        _artistIndexReader = null;
        _directoryItems.clear();
        _directoryMore = false;
      });
      _readDirectory();
      return;
    }

    setState(() {
      _directoryLoading = false;
      _directoryRefreshing = false;
      _directoryRetryReplace = false;
      _directoryFailed = false;
      _directoryReader = reader;
      _directoryDirty = false;
      _directoryMore = more;
      if (artists && (isFirstPage || needsIndexRefresh)) {
        if (capturedIndex != null) {
          _artistIndex = List.unmodifiable(capturedIndex);
        }
        if (bucket == null || needsIndexRefresh || capturedIndex != null) {
          _artistIndexReader = reader;
        }
      }
      if (replace) {
        _directoryItems
          ..clear()
          ..addAll(staged);
      } else {
        _directoryItems.addAll(staged);
      }
    });
  }

  Future<void> _readDetail({bool replace = false, bool retry = false}) async {
    final reader = _reader;
    final library = _library;
    final destination = _detailDestination;
    if (reader == null || library == null || destination == null || _detailLoading) return;
    if (!retry && !replace && _detailFailed) return;
    final selectedDisc = destination.artist ? null : _selectedDetailDisc;
    final request = ++_detailRequest;

    bool stale() =>
        !mounted ||
        !_active ||
        request != _detailRequest ||
        !identical(reader, _reader) ||
        _detailDestination?.id != destination.id ||
        (destination.artist ? null : _selectedDetailDisc) != selectedDisc;

    Future<MusicPage?> fetchPage(int offset, int limit) => selectedDisc != null
        ? library.discPage(reader, destination.id, selectedDisc, offset, limit)
        : library.detailPage(reader, destination.id, offset, limit);

    setState(() {
      _detailLoading = true;
      _detailRefreshing = replace;
      _detailFailed = false;
    });

    final List<Track> staged;
    final bool more;
    final bool isFirstPage;
    List<int>? capturedDiscs;

    if (replace) {
      final result = await _fetchBoundedRefresh<MusicPage, Track>(
        loadedCount: _detailTracks.length,
        stale: stale,
        fetchPage: fetchPage,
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
      staged = [for (final track in result.items) _withParentId(track, destination.id)];
      more = result.more;
      isFirstPage = true;
      if (!destination.artist) capturedDiscs = result.firstPage?.discs;
    } else {
      final offset = _detailTracks.length;
      final page = await fetchPage(offset, _pageSize + 1);
      if (stale()) return;
      // Null replies are expired reads; await the upcoming revision without failing.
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
      staged = [
        for (final track in page.tracks.take(_pageSize)) _withParentId(track, destination.id),
      ];
      more = page.tracks.length > _pageSize;
      isFirstPage = offset == 0;
      if (!destination.artist && isFirstPage) capturedDiscs = page.discs;
    }

    if (isFirstPage && staged.isEmpty && selectedDisc != null) {
      setState(() {
        _detailLoading = false;
        _detailRefreshing = false;
        _detailRetryReplace = false;
        _detailFailed = false;
        _selectedDetailDisc = null;
        _detailDiscs = null;
        _detailDiscsReader = null;
        _detailTracks.clear();
        _detailMore = false;
      });
      _readDetail();
      return;
    }

    final needsDiscsRefresh =
        !destination.artist &&
        selectedDisc != null &&
        capturedDiscs == null &&
        (replace || (isFirstPage && !identical(_detailDiscsReader, reader)));
    if (needsDiscsRefresh) {
      final metaPage = await library.detailPage(reader, destination.id, 0, 1);
      if (stale()) return;
      // Null replies are expired reads; await the upcoming revision without failing.
      if (metaPage == null) return;
      if (metaPage.problem != null) {
        setState(() {
          _detailLoading = false;
          _detailRefreshing = false;
          _detailFailed = true;
          _detailRetryReplace = replace;
        });
        return;
      }
      capturedDiscs = metaPage.discs;
    }

    if (selectedDisc != null &&
        capturedDiscs != null &&
        !_hasMultiDiscSelection(capturedDiscs, selectedDisc)) {
      setState(() {
        _detailLoading = false;
        _detailRefreshing = false;
        _detailRetryReplace = false;
        _detailFailed = false;
        _selectedDetailDisc = null;
        _detailDiscs = null;
        _detailDiscsReader = null;
        _detailTracks.clear();
        _detailMore = false;
      });
      _readDetail();
      return;
    }

    setState(() {
      _detailLoading = false;
      _detailRefreshing = false;
      _detailRetryReplace = false;
      _detailFailed = false;
      _detailMore = more;
      if (!destination.artist && (isFirstPage || needsDiscsRefresh)) {
        if (capturedDiscs != null) {
          _detailDiscs = List.unmodifiable(capturedDiscs);
        }
        if (selectedDisc == null || needsDiscsRefresh || capturedDiscs != null) {
          _detailDiscsReader = reader;
        }
      }
      if (replace) {
        _detailTracks
          ..clear()
          ..addAll(staged);
      } else {
        _detailTracks.addAll(staged);
      }
    });
  }

  bool pop() {
    if (!_hasSubpage || !widget.isActive()) return false;
    cancelPointers();
    if (_section == _LibrarySection.playlists) {
      if (_playlistFlow.currentState?.pop() == true) return true;
      setState(() {
        _section = null;
        _view = null;
        _resetActivity();
        _clearDirectory();
        _clearDetail();
        _visit++;
        _favoriteError = false;
        _removed = null;
      });
      return true;
    }
    if (_section == _LibrarySection.localFiles) {
      if (_localFilesFlow.currentState?.pop() == true) return true;
      setState(() {
        _section = null;
        _view = null;
        _resetActivity();
        _clearDirectory();
        _clearDetail();
        _visit++;
        _favoriteError = false;
        _removed = null;
      });
      return true;
    }
    if (_section == _LibrarySection.downloads) {
      if (_downloadsFlow.currentState?.pop() == true) return true;
      setState(() {
        _section = null;
        _view = null;
        _resetActivity();
        _clearDirectory();
        _clearDetail();
        _visit++;
        _favoriteError = false;
        _removed = null;
      });
      return true;
    }
    if (_hasDetail) {
      final needsRefresh = _directoryDirty || !identical(_directoryReader, _reader);
      setState(() {
        _visit++;
        _favoriteError = false;
        _clearDetail();
      });
      if (needsRefresh && _isDirectory && _reader != null && _library != null) {
        _directoryRequest++;
        _directoryLoading = false;
        _directoryRefreshing = false;
        _directoryFailed = false;
        _directoryRetryReplace = false;
        _readDirectory(replace: _directoryItems.isNotEmpty);
      }
      return true;
    }
    setState(() {
      _section = null;
      _view = null;
      _resetActivity();
      _clearDirectory();
      _clearDetail();
      _visit++;
      _favoriteError = false;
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
    if (widget.onOpenDownloads != null && _section == _LibrarySection.downloads) {
      _section = null;
      _visit++;
    }
    if (_active != widget.isActive()) _syncReader();
  }

  void _syncReader() {
    final wasActive = _active;
    _active = widget.isActive();
    final scope = MusicLibraryScope.scopeOf(context);
    _library = scope?.notifier;
    if (!_active) {
      _request++;
      _directoryRequest++;
      _detailRequest++;
      _visit++;
      _removed = null;
      _favoriteError = false;
      return;
    }
    _visited = true;
    final reader = scope?.notifier?.value;
    if (identical(reader, _reader)) {
      // Resume interrupted reads at their original offset, preserving completed pages.
      if (!wasActive) {
        if (_reading) {
          _reading = false;
          _readActivity();
        }
        if (_hasDetail && _detailLoading) {
          final refreshing = _detailRefreshing;
          _detailLoading = false;
          _detailRefreshing = false;
          _readDetail(replace: refreshing);
        } else if (!_hasDetail && _isDirectory && _directoryLoading) {
          final refreshing = _directoryRefreshing;
          _directoryLoading = false;
          _directoryRefreshing = false;
          _readDirectory(replace: refreshing);
        }
      }
      return;
    }
    _reader = reader;
    _resetActivity();
    _tracks.clear();
    _total = null;
    _failed = false;
    _loading = false;
    _favoriteError = false;
    if (reader == null) {
      // Preserve route and active filters/disc selection for reattachment while
      // clearing cached items and invalidating stale closures/in-flight reads.
      _visit++;
      _removed = null;
      _artistIndexReader = null;
      _detailDiscsReader = null;
      _clearDirectoryItems(markDirty: _isDirectory);
      _clearDetailItems();
    } else {
      _load();
      if (_hasDetail) {
        _directoryRequest++;
        _directoryLoading = false;
        _directoryRefreshing = false;
        _directoryFailed = false;
        _directoryRetryReplace = false;
        _directoryDirty = true;
        final replace = _detailTracks.isNotEmpty;
        _detailRequest++;
        _detailLoading = false;
        _detailRefreshing = false;
        _detailFailed = false;
        _detailRetryReplace = false;
        _readDetail(replace: replace);
      } else if (_isDirectory) {
        final replace = _directoryItems.isNotEmpty;
        _directoryRequest++;
        _directoryLoading = false;
        _directoryRefreshing = false;
        _directoryFailed = false;
        _directoryRetryReplace = false;
        _readDirectory(replace: replace);
      }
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
    // Expired pages have no data; await the next attachment instead of failing.
    if (page == null) return;
    setState(() {
      _loading = false;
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
    if (_saving || !widget.isActive()) return;
    final scope = MusicLibraryScope.scopeOf(context);
    if (scope == null || !identical(reader, _reader)) return;
    final visit = _visit;
    setState(() => _saving = true);
    final success = await scope.command(reader, .favorite, track);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (visit != _visit ||
          _section != _LibrarySection.likes ||
          _hasDetail ||
          track.listening != null ||
          track.parentId != null) {
        return;
      }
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

  Future<void> _toggleDestinationFavorite(
    MusicReader reader,
    MusicDestination destination, {
    required bool fromDetail,
  }) async {
    if (_saving || !widget.isActive()) return;
    final library = _library;
    if (library == null || !identical(reader, _reader) || !identical(reader, library.value)) return;
    final visit = _visit;
    final desired = !destination.liked;
    setState(() {
      _saving = true;
      _favoriteError = false;
    });
    final ok = await library.favoriteDestination(reader, destination.id, desired);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!ok) {
        if (visit == _visit && widget.isActive() && identical(reader, library.value)) {
          _favoriteError = true;
        }
        return;
      }
      if (_detailDestination?.id == destination.id) {
        _detailDestination = _copyDestination(_detailDestination!, liked: desired);
      }
      final idx = _directoryItems.indexWhere((item) => item.id == destination.id);
      if (idx >= 0) {
        if (_directoryFavoritesOnly && !desired && !fromDetail) {
          _directoryItems.removeAt(idx);
          if (destination.artist && identical(reader, _artistIndexReader)) {
            _artistIndexReader = null;
            // Only a complete page can prove this was the last artist under this initial.
            if (!_directoryMore && _selectedArtistBucket == null && _artistIndex != null) {
              final letter = artistIndexBucket(destination.title);
              if (!_directoryItems.any((item) => artistIndexBucket(item.title) == letter)) {
                _artistIndex = _artistIndex!.where((item) => item != letter).toList();
              }
            }
          }
        } else {
          _directoryItems[idx] = _copyDestination(_directoryItems[idx], liked: desired);
        }
      }
      if (fromDetail) _directoryDirty = true;
    });
  }

  @override
  void dispose() {
    _hub.dispose();
    _scroll.dispose();
    _albumsScroll.dispose();
    _artistsScroll.dispose();
    _detailScroll.dispose();
    _detailTopBarSolid.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visited) return widget.builder(const SizedBox.shrink(), null);
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reader = _reader;
    final scope = MusicLibraryScope.scopeOf(context);
    final total = _total;
    final removed = _removed;
    final visit = _visit;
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
    final detailDestination = _detailDestination;

    Widget hubLink(
      String title,
      IconData icon,
      VoidCallback onTap, {
      Key? key,
      required bool first,
      required bool last,
      int? column,
      required Object identity,
      String? subtitle,
      String? artworkAsset,
    }) => TileMediaRow(
      first: first,
      last: last,
      column: column,
      tileMinHeight: 64,
      titleMaxLines: 2,
      item: MediaCardItem(
        key: key,
        title: title,
        subtitle: subtitle,
        artworkAsset: artworkAsset,
        semanticLabel: subtitle == null ? title : '$title, $subtitle',
        icon: icon,
        pressIdentity: identity,
        onTap: onTap,
      ),
    );

    bool validVisit() =>
        mounted && widget.isActive() && visit == _visit && identical(reader, _reader);

    final likedArtwork = (total ?? 0) > 0
        ? _tracks
                  .where((t) => t.artworkAsset != null && t.artworkAsset!.isNotEmpty)
                  .firstOrNull
                  ?.artworkAsset ??
              widget.tracks
                  .where((t) => t.liked && t.artworkAsset != null && t.artworkAsset!.isNotEmpty)
                  .firstOrNull
                  ?.artworkAsset
        : null;

    final distinctArtwork = <String>[];
    void addArtwork(String? asset) {
      if (asset != null && asset.isNotEmpty && !distinctArtwork.contains(asset)) {
        distinctArtwork.add(asset);
      }
    }

    for (final track in _tracks) {
      addArtwork(track.artworkAsset);
    }
    for (final track in widget.tracks) {
      addArtwork(track.artworkAsset);
    }

    final importedArtwork = <String>[];
    for (final track in [...widget.tracks, ..._tracks]) {
      final asset = track.artworkAsset;
      if (track.imported == true &&
          asset != null &&
          asset.isNotEmpty &&
          !importedArtwork.contains(asset)) {
        importedArtwork.add(asset);
      }
    }

    final collectionPool = <String>[
      for (final asset in distinctArtwork)
        if (asset != likedArtwork) asset,
      if (likedArtwork != null && distinctArtwork.contains(likedArtwork)) likedArtwork,
    ];
    final String? playlistsArtwork = collectionPool.length >= 2 ? collectionPool[0] : null;
    final String? albumsArtwork = collectionPool.length >= 2
        ? collectionPool[1]
        : collectionPool.firstOrNull;
    final String? artistsArtwork = collectionPool.length >= 3 ? collectionPool[2] : null;
    final usedCollection = <String>{?playlistsArtwork, ?albumsArtwork, ?artistsArtwork};
    final String? localFilesArtwork =
        importedArtwork.where((a) => !usedCollection.contains(a)).firstOrNull ??
        importedArtwork.firstOrNull;

    Widget buildCollectionsSection() {
      final items =
          <
            ({
              Key key,
              String title,
              IconData icon,
              String? artworkAsset,
              _LibrarySection section,
              VoidCallback onTap,
            })
          >[
            (
              key: const ValueKey('library-open-playlists'),
              title: s.libraryPlaylists,
              icon: Icons.queue_music_rounded,
              artworkAsset: playlistsArtwork,
              section: _LibrarySection.playlists,
              onTap: () {
                if (validVisit()) _openPlaylists();
              },
            ),
            (
              key: const ValueKey('library-open-albums'),
              title: s.libraryAlbums,
              icon: Icons.album_rounded,
              artworkAsset: albumsArtwork,
              section: _LibrarySection.albums,
              onTap: () {
                if (validVisit()) _openDirectory(_LibrarySection.albums);
              },
            ),
            (
              key: const ValueKey('library-open-artists'),
              title: s.artists,
              icon: Icons.person_rounded,
              artworkAsset: artistsArtwork,
              section: _LibrarySection.artists,
              onTap: () {
                if (validVisit()) _openDirectory(_LibrarySection.artists);
              },
            ),
            (
              key: const ValueKey('library-open-local-files'),
              title: s.libraryLocalFiles,
              icon: Icons.folder_rounded,
              artworkAsset: localFilesArtwork,
              section: _LibrarySection.localFiles,
              onTap: () {
                if (validVisit()) _openLocalFiles();
              },
            ),
          ];

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 0, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: FeedHeadingBox(title: s.libraryCollections, maxLines: 2)),
                const SizedBox(width: 8),
                EdgeActions(
                  kind: EdgeKind.card,
                  radius: AppRadius.pillCompact,
                  child: ExpressiveIconButton(
                    key: const ValueKey('library-create-playlist'),
                    tooltip: s.libraryCreatePlaylist,
                    actionIdentity: ('library-create-playlist', reader, visit),
                    size: const Size.square(48),
                    background: colors.surface,
                    foreground: colors.onSurface,
                    icon: const Icon(Icons.playlist_add_rounded),
                    onPressed: reader == null || _library == null
                        ? null
                        : () {
                            if (validVisit()) _createPlaylistFromHub();
                          },
                  ),
                ),
              ],
            ),
          ),
          Builder(
            builder: (context) {
              final feedWidth = FeedScope.maybeOf(context)?.width ?? 360.0;
              final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
              final paired = items.length >= 2 && feedWidth >= 320 && scale <= 1.35;
              if (!paired) {
                return Column(
                  children: [
                    for (var i = 0; i < items.length; i++) ...[
                      if (i > 0) const SizedBox(height: AppSpace.groupGap),
                      hubLink(
                        items[i].title,
                        items[i].icon,
                        items[i].onTap,
                        key: items[i].key,
                        first: i == 0,
                        last: i == items.length - 1,
                        artworkAsset: items[i].artworkAsset,
                        identity: ('library', items[i].section, reader),
                      ),
                    ],
                  ],
                );
              }
              final rowCount = (items.length + 1) ~/ 2;
              return Column(
                children: [
                  for (var r = 0; r < rowCount; r++) ...[
                    if (r > 0) const SizedBox(height: AppSpace.groupGap),
                    if (r * 2 + 1 < items.length)
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: AppSpace.groupGap,
                          children: [
                            Expanded(
                              child: hubLink(
                                items[r * 2].title,
                                items[r * 2].icon,
                                items[r * 2].onTap,
                                key: items[r * 2].key,
                                first: r == 0,
                                last: r == rowCount - 1,
                                column: 0,
                                artworkAsset: items[r * 2].artworkAsset,
                                identity: ('library', items[r * 2].section, reader),
                              ),
                            ),
                            Expanded(
                              child: hubLink(
                                items[r * 2 + 1].title,
                                items[r * 2 + 1].icon,
                                items[r * 2 + 1].onTap,
                                key: items[r * 2 + 1].key,
                                first: r == 0,
                                last: r == rowCount - 1,
                                column: 1,
                                artworkAsset: items[r * 2 + 1].artworkAsset,
                                identity: ('library', items[r * 2 + 1].section, reader),
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      hubLink(
                        items[r * 2].title,
                        items[r * 2].icon,
                        items[r * 2].onTap,
                        key: items[r * 2].key,
                        first: r == 0,
                        last: r == rowCount - 1,
                        artworkAsset: items[r * 2].artworkAsset,
                        identity: ('library', items[r * 2].section, reader),
                      ),
                  ],
                ],
              );
            },
          ),
        ],
      );
    }

    Widget buildLikedHeroCard(
      BuildContext context, {
      required int likedTotal,
      required bool paired,
      required double decodeWidth,
    }) {
      final cardRadius = BorderRadius.circular(AppRadius.card);
      final shape = g2Border(cardRadius);
      void onTap() {
        if (validVisit()) _open(null);
      }

      final likedImage = likedArtwork == null
          ? null
          : Cover.resolveImage(context, likedArtwork, decodeWidth, height: paired ? 200 : 120);
      final hasArtwork = likedImage != null;
      final badgeShape = g2Border(BorderRadius.circular(AppRadius.concentric(AppRadius.card, 14)));
      final Widget heartBadge = hasArtwork
          ? DecoratedBox(
              decoration: ShapeDecoration(
                color: Colors.black.withValues(alpha: 0.48),
                shape: badgeShape,
              ),
              child: const SizedBox.square(
                dimension: 38,
                child: Icon(Icons.favorite_rounded, size: 20, color: Colors.white),
              ),
            )
          : DecoratedBox(
              decoration: ShapeDecoration(color: colors.surfaceContainerHigh, shape: badgeShape),
              child: SizedBox.square(
                dimension: 44,
                child: Icon(Icons.favorite_rounded, size: 22, color: colors.onSurface),
              ),
            );
      final titleStyle = hasArtwork
          ? theme.textTheme.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w700)
          : theme.textTheme.titleMedium?.copyWith(color: colors.onSurface);
      final countStyle = hasArtwork
          ? theme.textTheme.bodySmall?.copyWith(color: Colors.white.withValues(alpha: 0.85))
          : theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant);
      final labels = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(s.likedTracks, style: titleStyle, maxLines: 2, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          Text(
            s.trackCount(likedTotal),
            style: countStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      );

      return EdgeActions(
        kind: EdgeKind.card,
        radius: AppRadius.card,
        borderRadius: cardRadius,
        child: Semantics(
          button: true,
          enabled: true,
          label: '${s.likedTracks}, ${s.trackCount(likedTotal)}',
          onTap: onTap,
          excludeSemantics: true,
          child: Material(
            key: const ValueKey('library-open-liked'),
            color: colors.surface,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                if (hasArtwork) ...[
                  Positioned.fill(
                    child: Image(
                      key: ValueKey(likedArtwork),
                      image: likedImage,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.medium,
                      gaplessPlayback: true,
                      excludeFromSemantics: true,
                      errorBuilder: (context, error, stackTrace) =>
                          const ColoredBox(color: Colors.black87),
                    ),
                  ),
                  const Positioned.fill(
                    child: DecoratedBox(decoration: BoxDecoration(gradient: cardPhotoScrim)),
                  ),
                ],
                Material(
                  type: MaterialType.transparency,
                  child: PressGuard(
                    identity: ('library', null, reader),
                    child: InkWell(
                      customBorder: shape,
                      onTap: onTap,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: paired ? 0 : 84),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            mainAxisSize: paired ? MainAxisSize.max : MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: heartBadge,
                              ),
                              labels,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget buildTopHubBlock(int likedTotal) {
      final groupedRows = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          hubLink(
            s.downloads,
            Icons.download_rounded,
            () {
              if (validVisit()) _openDownloads();
            },
            key: const ValueKey('library-open-downloads'),
            first: true,
            last: false,
            identity: ('library', _LibrarySection.downloads, reader),
          ),
          const SizedBox(height: AppSpace.groupGap),
          hubLink(
            s.listeningHistory,
            Icons.history_rounded,
            () {
              if (validVisit()) _open(ListeningView.history);
            },
            key: const ValueKey('library-open-history'),
            first: false,
            last: false,
            identity: ('library', ListeningView.history, reader),
          ),
          const SizedBox(height: AppSpace.groupGap),
          hubLink(
            s.myTop,
            Icons.leaderboard_rounded,
            () {
              if (validVisit()) _open(ListeningView.days30);
            },
            key: const ValueKey('library-open-top'),
            first: false,
            last: true,
            identity: ('library', ListeningView.days30, reader),
          ),
        ],
      );

      return Builder(
        builder: (context) {
          final feed = FeedScope.maybeOf(context);
          final feedWidth = feed?.width ?? 360.0;
          final contentWidth = feed?.contentWidth ?? feedWidth;
          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
          final paired = feedWidth >= 320 && scale <= 1.35;
          if (!paired) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                buildLikedHeroCard(
                  context,
                  likedTotal: likedTotal,
                  paired: false,
                  decodeWidth: contentWidth,
                ),
                const SizedBox(height: AppSpace.chipGap),
                groupedRows,
              ],
            );
          }
          final heroDecodeWidth = math.max(120.0, (contentWidth - AppSpace.chipGap) * (5 / 11));
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: AppSpace.chipGap,
              children: [
                Expanded(
                  flex: 5,
                  child: buildLikedHeroCard(
                    context,
                    likedTotal: likedTotal,
                    paired: true,
                    decodeWidth: heroDecodeWidth,
                  ),
                ),
                Expanded(flex: 6, child: groupedRows),
              ],
            ),
          );
        },
      );
    }

    final entry = total == null
        ? status
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              buildTopHubBlock(total),
              const SizedBox(height: 16),
              buildCollectionsSection(),
            ],
          );

    final actions = TrackActions(
      current: widget.actions.current,
      playing: widget.actions.playing,
      playbackIdentity: widget.actions.playbackIdentity,
      play: (item) => reader == null || scope == null
          ? null
          : () {
              if (validVisit()) scope.command(reader, .start, item);
            },
      favorite: (item) => _saving || reader == null || scope == null
          ? null
          : () {
              if (validVisit()) _favorite(reader, item);
            },
    );

    final favoriteErrorBanner = _favoriteError
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(s.favoriteFailed, style: TextStyle(color: colors.error)),
            ),
          )
        : null;

    final directoryBusy =
        (_directoryLoading && (!_directoryRefreshing || _directoryItems.isEmpty)) || reader == null;
    final detailBusy =
        (_detailLoading && (!_detailRefreshing || _detailTracks.isEmpty)) || reader == null;

    Widget? directoryLayer;
    if (_section == _LibrarySection.albums) {
      directoryLayer = AlbumDirectoryPage(
        scroll: _albumsScroll,
        header: widget.header,
        albums: _directoryItems,
        favoritesOnly: _albumsFavoritesOnly,
        onFavoritesOnlyChanged: (next) {
          if (validVisit() && reader != null) _setDirectoryFavoritesOnly(next);
        },
        density: _albumDensity,
        onDensityChanged: (next) {
          if (validVisit()) _setAlbumDensity(next);
        },
        onOpenAlbum: (album) {
          if (validVisit() && reader != null) _openDestination(album);
        },
        scope: (reader, _albumsFavoritesOnly, visit),
        busy: directoryBusy,
        failed: _directoryFailed,
        more: _directoryMore,
        onLoadMore: () {
          if (validVisit() && reader != null) {
            _readDirectory(replace: _directoryFailed && _directoryRetryReplace);
          }
        },
      );
    } else if (_section == _LibrarySection.artists) {
      directoryLayer = Column(
        children: [
          Expanded(
            child: ArtistDirectoryPage(
              scroll: _artistsScroll,
              header: widget.header,
              artists: _directoryItems,
              favoritesOnly: _artistsFavoritesOnly,
              onFavoritesOnlyChanged: (next) {
                if (validVisit() && reader != null) _setDirectoryFavoritesOnly(next);
              },
              view: _artistView,
              onViewChanged: (next) {
                if (validVisit()) _setArtistView(next);
              },
              artistIndex: _artistIndex,
              selectedBucket: _selectedArtistBucket,
              onBucketChanged: _artistIndex == null
                  ? null
                  : (next) {
                      if (validVisit() && reader != null) _setArtistBucket(next);
                    },
              onOpenArtist: (artist) {
                if (validVisit() && reader != null) _openDestination(artist);
              },
              onToggleFavorite: _saving || reader == null || _library == null
                  ? null
                  : (artist) {
                      if (validVisit()) {
                        _toggleDestinationFavorite(reader, artist, fromDetail: false);
                      }
                    },
              scope: (reader, _artistsFavoritesOnly, _selectedArtistBucket, _artistView, visit),
              busy: directoryBusy,
              failed: _directoryFailed,
              more: _directoryMore,
              onLoadMore: () {
                if (validVisit() && reader != null) {
                  _readDirectory(replace: _directoryFailed && _directoryRetryReplace);
                }
              },
            ),
          ),
          if (!_hasDetail && favoriteErrorBanner != null) favoriteErrorBanner,
        ],
      );
    }

    return PlaylistFlow(
      key: _playlistFlow,
      open: _section == _LibrarySection.playlists,
      header: widget.header,
      actions: widget.actions,
      isTabActive: widget.isActive,
      onExit: _exitPlaylists,
      onCancelPointers: cancelPointers,
      builder: (playlistLayer, playlistBar) {
        return LocalFilesFlow(
          key: _localFilesFlow,
          open: _section == _LibrarySection.localFiles,
          header: widget.header,
          actions: widget.actions,
          isTabActive: widget.isActive,
          onExit: _exitLocalFiles,
          onCancelPointers: cancelPointers,
          builder: (localFilesLayer, localFilesBar) {
            Widget buildShell(Widget? downloadsLayer, TopBarSpec? downloadsBar) {
              final page = Stack(
                fit: StackFit.expand,
                children: [
                  Offstage(
                    offstage: _hasSubpage,
                    child: ExcludeFocus(
                      excluding: _hasSubpage,
                      child: TickerMode(
                        enabled: !_hasSubpage,
                        child: AudioImport(
                          scroll: _hub,
                          header: widget.header,
                          tracks: widget.tracks,
                          actions: widget.actions,
                          likedEntry: entry,
                          isActive: widget.isActive,
                        ),
                      ),
                    ),
                  ),
                  if (_section == _LibrarySection.listening && view != null)
                    ListeningFeed(
                      key: PageStorageKey(('music', 'library', view)),
                      scroll: _scroll,
                      header: widget.header,
                      view: view,
                      onChange: (next) {
                        if (validVisit() && reader != null) _open(next);
                      },
                      tracks: _activity,
                      actions: actions,
                      scope: reader,
                      busy: _reading || reader == null,
                      failed: _readFailed,
                      more: _more,
                      load: () {
                        if (validVisit() && reader != null) _readActivity();
                      },
                    )
                  else if (_section == _LibrarySection.likes)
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
                                  actions: actions,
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
                    )
                  else if (directoryLayer != null)
                    Offstage(
                      offstage: _hasDetail,
                      child: ExcludeFocus(
                        excluding: _hasDetail,
                        child: TickerMode(enabled: !_hasDetail, child: directoryLayer),
                      ),
                    )
                  else if (_section == _LibrarySection.downloads)
                    ?downloadsLayer
                  else if (_section == _LibrarySection.localFiles)
                    ?localFilesLayer
                  else
                    ?playlistLayer,
                  if (detailDestination != null)
                    Column(
                      children: [
                        Expanded(
                          child: NotificationListener<ScrollNotification>(
                            onNotification: (notification) {
                              if (notification.depth == 0 &&
                                  notification.metrics.axis == Axis.vertical &&
                                  _detailMore &&
                                  !_detailLoading &&
                                  !_detailFailed &&
                                  reader != null &&
                                  notification.metrics.extentAfter < 300) {
                                _readDetail();
                              }
                              return false;
                            },
                            child: DestinationDetail(
                              key: ValueKey(('library-detail', detailDestination.id)),
                              destination: detailDestination,
                              tracks: _detailTracks,
                              actions: actions,
                              onPlayWithContext: reader == null || scope == null
                                  ? null
                                  : (item, queueIds) {
                                      if (validVisit()) {
                                        scope.commandInContext(reader, .start, item, queueIds);
                                      }
                                    },
                              header: widget.header,
                              scroll: _detailScroll,
                              topBarSolid: _detailTopBarSolid,
                              discs: !detailDestination.artist ? _detailDiscs : null,
                              selectedDisc: !detailDestination.artist ? _selectedDetailDisc : null,
                              onDiscChanged: !detailDestination.artist && _detailDiscs != null
                                  ? (next) {
                                      if (validVisit() && reader != null) _setDetailDisc(next);
                                    }
                                  : null,
                              onFavorite: _saving || reader == null || _library == null
                                  ? null
                                  : () {
                                      if (validVisit()) {
                                        _toggleDestinationFavorite(
                                          reader,
                                          detailDestination,
                                          fromDetail: true,
                                        );
                                      }
                                    },
                              onLoadMore:
                                  _detailMore &&
                                      (!_detailLoading || _detailRefreshing) &&
                                      !_detailFailed &&
                                      reader != null
                                  ? () {
                                      if (validVisit()) _readDetail();
                                    }
                                  : null,
                              loading: detailBusy,
                              failed: _detailFailed,
                              onRetry: () {
                                if (validVisit() && reader != null) {
                                  _readDetail(
                                    replace: _detailFailed && _detailRetryReplace,
                                    retry: true,
                                  );
                                }
                              },
                            ),
                          ),
                        ),
                        ?favoriteErrorBanner,
                      ],
                    ),
                ],
              );

              final bar = !_active || !_hasSubpage
                  ? null
                  : _section == _LibrarySection.playlists
                  ? playlistBar
                  : _section == _LibrarySection.localFiles
                  ? localFilesBar
                  : _section == _LibrarySection.downloads
                  ? downloadsBar
                  : _bar(s, scope);

              return _pointers.listen(widget.builder(page, bar));
            }

            if (widget.onOpenDownloads != null) {
              return buildShell(null, null);
            }
            return DownloadsFlow(
              key: _downloadsFlow,
              open: _section == _LibrarySection.downloads,
              header: widget.header,
              actions: widget.actions,
              isTabActive: widget.isActive,
              onExit: _exitDownloads,
              onCancelPointers: cancelPointers,
              builder: buildShell,
            );
          },
        );
      },
    );
  }

  TopBarSpec _bar(Strings s, MusicLibraryScope? scope) {
    final reader = _reader;
    final visit = _visit;
    bool valid() =>
        mounted &&
        widget.isActive() &&
        _hasSubpage &&
        visit == _visit &&
        identical(reader, _reader);

    if (!_hasDetail && _isDirectory) {
      return TopBarSpec(
        onBack: () {
          if (valid()) pop();
        },
      );
    }

    final detailDestination = _detailDestination;
    final selectedDisc = detailDestination != null && !detailDestination.artist
        ? _selectedDetailDisc
        : null;
    final tracks = detailDestination != null
        ? _detailTracks
        : _section == _LibrarySection.likes
        ? _tracks
        : _activity;
    final lead = tracks.firstOrNull;
    final actions = widget.actions;
    final excluded = actions.playing ? actions.currentId : null;
    final active = lead != null && lead.id == excluded;
    final history = detailDestination == null && _view == ListeningView.history;
    final hasMore = detailDestination != null ? _detailMore : _more;
    final total = detailDestination == null && _section == _LibrarySection.likes
        ? _total ?? 0
        : tracks.length;
    final enabled = lead != null && reader != null && scope != null;

    return TopBarSpec.playable(
      s,
      onBack: () {
        if (valid()) pop();
      },
      solid:
          detailDestination != null &&
              !detailDestination.artist &&
              detailDestination.artworkAsset != null
          ? _detailTopBarSolid
          : null,
      playbackIdentity: actions.playbackIdentity,
      scope: detailDestination != null
          ? (reader, 'detail', detailDestination.id, selectedDisc, visit)
          : (reader, _section, _view, visit),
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
              (active &&
                  !hasMore &&
                  total == tracks.length &&
                  tracks.every((t) => t.id == excluded))
          ? null
          : () async {
              if (!valid()) return;
              if (history) {
                final pick = (await reader(0, 1, .shuffleHistory, excluded))?.tracks.firstOrNull;
                if (valid() && pick != null) scope.command(reader, .start, pick);
                return;
              }
              if (detailDestination != null) {
                if (_detailMore) {
                  final library = scope.notifier;
                  if (library == null) return;
                  final page = selectedDisc != null
                      ? await library.shuffleDisc(
                          reader,
                          detailDestination.id,
                          selectedDisc,
                          excluded,
                        )
                      : await library.shuffleDetail(reader, detailDestination.id, excluded);
                  final pick = page == null || page.problem != null
                      ? null
                      : page.tracks.firstOrNull;
                  final currentExcluded = widget.actions.playing ? widget.actions.currentId : null;
                  final discMatches =
                      selectedDisc == null ||
                      (selectedDisc == 0
                          ? (pick?.discNumber == null || pick!.discNumber! <= 0)
                          : (pick?.discNumber == null || pick!.discNumber == selectedDisc));
                  if (valid() &&
                      _detailDestination?.id == detailDestination.id &&
                      (detailDestination.artist ? null : _selectedDetailDisc) == selectedDisc &&
                      pick != null &&
                      pick.id != excluded &&
                      pick.id != currentExcluded &&
                      discMatches &&
                      (pick.parentId == null || pick.parentId == detailDestination.id)) {
                    scope.command(reader, .start, _withParentId(pick, detailDestination.id));
                  }
                  return;
                }
                final eligible = [
                  for (final track in tracks)
                    if (track.id != excluded) track,
                ];
                if (eligible.isEmpty) return;
                final target = eligible[math.Random().nextInt(eligible.length)];
                if (valid()) scope.command(reader, .start, target);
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
