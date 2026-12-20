import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import '../ui/top_bar.dart';
import 'album_directory.dart';
import 'artist_directory.dart';
import 'audio_import.dart';
import 'destination_detail.dart';
import 'library_directory_strings.dart';
import 'listening_feed.dart';
import 'media_card.dart';
import 'media_collection.dart';
import 'media_row.dart';
import 'track_actions.dart';

enum _LibrarySection { likes, listening, albums, artists }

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
  static const _pageSize = 40;
  static const _maxPageLimit = 100;

  final _scroll = ScrollController();
  final _hub = ScrollController();
  final _albumsScroll = ScrollController();
  final _artistsScroll = ScrollController();
  final _detailScroll = ScrollController();
  final _detailTopBarSolid = ValueNotifier<double>(1.0);
  final _pointers = PagePointers();
  bool _visited = false;
  bool _active = false;

  void cancelPointers() => _pointers.cancel();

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
  bool _hasHistory = false;
  bool _hasAlbums = false;
  bool _hasArtists = false;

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
  bool _detailLoading = false;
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
    if (!widget.isActive() || (!_hasDetail && _section == target)) return;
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

  void _openDestination(MusicDestination destination) {
    if (!widget.isActive() || !_isDirectory || _hasDetail) return;
    cancelPointers();
    _detailTopBarSolid.value = !destination.artist && destination.artworkAsset != null ? 0.0 : 1.0;
    setState(() {
      _visit++;
      _favoriteError = false;
      _detailDestination = destination;
      _resetDetail(load: true);
    });
  }

  void _setDirectoryFavoritesOnly(bool favoritesOnly) {
    if (!widget.isActive() ||
        !_isDirectory ||
        _hasDetail ||
        _directoryFavoritesOnly == favoritesOnly) {
      return;
    }
    cancelPointers();
    setState(() {
      _favoriteError = false;
      if (_directoryIsArtists) {
        _artistsFavoritesOnly = favoritesOnly;
      } else {
        _albumsFavoritesOnly = favoritesOnly;
      }
      _resetDirectory(load: true);
    });
    final controller = _activeDirectoryScroll;
    if (controller.hasClients && controller.offset != 0) {
      controller.jumpTo(0);
    }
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

  void _clearDirectory() {
    _directoryRequest++;
    _directoryItems.clear();
    _directoryReader = null;
    _directoryDirty = false;
    _directoryLoading = false;
    _directoryRefreshing = false;
    _directoryRetryReplace = false;
    _directoryFailed = false;
    _directoryMore = false;
  }

  void _resetDirectory({required bool load}) {
    _clearDirectory();
    if (load && _isDirectory && _reader != null && _library != null) {
      _readDirectory();
    }
  }

  void _clearDetail() {
    _detailRequest++;
    _detailDestination = null;
    _detailTopBarSolid.value = 1.0;
    _detailTracks.clear();
    _detailLoading = false;
    _detailFailed = false;
    _detailMore = false;
  }

  void _resetDetail({required bool load}) {
    _detailRequest++;
    _detailTracks.clear();
    _detailLoading = false;
    _detailFailed = false;
    _detailMore = false;
    if (load && _detailDestination != null && _reader != null && _library != null) {
      _readDetail();
    }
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

  Future<void> _readDirectory({bool replace = false}) async {
    final reader = _reader;
    final library = _library;
    if (reader == null || library == null || !_isDirectory || _directoryLoading) return;
    final artists = _directoryIsArtists;
    final favoritesOnly = _directoryFavoritesOnly;
    final request = ++_directoryRequest;
    final offset = replace ? 0 : _directoryItems.length;
    final pageTarget = replace
        ? math.min(_maxPageLimit - 1, math.max(_pageSize, _directoryItems.length))
        : _pageSize;
    final limit = pageTarget + 1;
    setState(() {
      _directoryLoading = true;
      _directoryRefreshing = replace;
      _directoryFailed = false;
    });
    final page = await library.directoryPage(reader, artists, favoritesOnly, offset, limit);
    if (!mounted ||
        !_active ||
        request != _directoryRequest ||
        !identical(reader, _reader) ||
        !_isDirectory ||
        artists != _directoryIsArtists ||
        favoritesOnly != _directoryFavoritesOnly) {
      return;
    }
    setState(() {
      _directoryLoading = false;
      _directoryRefreshing = false;
      if (page == null || page.problem != null) {
        _directoryFailed = true;
        _directoryRetryReplace = replace;
        return;
      }
      _directoryRetryReplace = false;
      _directoryReader = reader;
      _directoryDirty = false;
      _directoryMore = page.items.length > pageTarget;
      if (replace) _directoryItems.clear();
      _directoryItems.addAll(page.items.take(pageTarget));
    });
  }

  Future<void> _readDetail({bool retry = false}) async {
    final reader = _reader;
    final library = _library;
    final destination = _detailDestination;
    if (reader == null || library == null || destination == null || _detailLoading) return;
    if (!retry && _detailFailed) return;
    final request = ++_detailRequest;
    final offset = _detailTracks.length;
    setState(() {
      _detailLoading = true;
      _detailFailed = false;
    });
    final page = await library.detailPage(reader, destination.id, offset, _pageSize + 1);
    if (!mounted ||
        !_active ||
        request != _detailRequest ||
        !identical(reader, _reader) ||
        _detailDestination?.id != destination.id) {
      return;
    }
    setState(() {
      _detailLoading = false;
      if (page == null || page.problem != null) {
        _detailFailed = true;
        return;
      }
      _detailMore = page.tracks.length > _pageSize;
      for (final track in page.tracks.take(_pageSize)) {
        _detailTracks.add(_withParentId(track, destination.id));
      }
    });
  }

  bool pop() {
    if (!_hasSubpage || !widget.isActive()) return false;
    cancelPointers();
    if (_hasDetail) {
      final needsRefresh = _directoryDirty || !identical(_directoryReader, _reader);
      setState(() {
        _visit++;
        _favoriteError = false;
        _clearDetail();
      });
      if (needsRefresh && _isDirectory && _reader != null && _library != null) {
        _readDirectory(replace: true);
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
          _detailLoading = false;
          _readDetail();
        } else if (!_hasDetail && _isDirectory && _directoryLoading) {
          final refreshing = _directoryRefreshing;
          _directoryLoading = false;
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
      _hasHistory = false;
      _hasAlbums = false;
      _hasArtists = false;
      _removed = null;
      _clearDirectory();
      _detailRequest++;
      _detailTracks.clear();
      _detailLoading = false;
      _detailFailed = false;
      _detailMore = false;
    } else {
      _load();
      if (_hasDetail) {
        _directoryDirty = true;
        _resetDetail(load: true);
      } else if (_isDirectory) {
        _readDirectory(replace: _directoryItems.isNotEmpty);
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
      if (page.overview case final overview?) {
        _hasHistory = overview.hasHistory == true;
        _hasAlbums = overview.hasAlbums == true;
        _hasArtists = overview.hasArtists == true;
      }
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
    if (library == null || !identical(reader, _reader)) return;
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
        if (visit == _visit && widget.isActive()) _favoriteError = true;
        return;
      }
      if (_detailDestination?.id == destination.id) {
        _detailDestination = _copyDestination(_detailDestination!, liked: desired);
      }
      final idx = _directoryItems.indexWhere((item) => item.id == destination.id);
      if (idx >= 0) {
        if (_directoryFavoritesOnly && !desired && !fromDetail) {
          _directoryItems.removeAt(idx);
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
        semanticLabel: subtitle == null ? title : '$title, $subtitle',
        icon: icon,
        pressIdentity: identity,
        onTap: onTap,
      ),
    );

    final entry = total == null
        ? status
        : Column(
            children: [
              hubLink(
                s.likedTracks,
                Icons.favorite_rounded,
                () => _open(null),
                first: true,
                last: !_hasHistory,
                identity: ('library', null, reader),
                subtitle: s.trackCount(total),
              ),
              if (_hasHistory) ...[
                const SizedBox(height: AppSpace.groupGap),
                hubLink(
                  s.listeningHistory,
                  Icons.history_rounded,
                  () => _open(ListeningView.history),
                  first: false,
                  last: false,
                  identity: ('library', ListeningView.history, reader),
                ),
                const SizedBox(height: AppSpace.groupGap),
                hubLink(
                  s.myTop,
                  Icons.leaderboard_rounded,
                  () => _open(ListeningView.days30),
                  first: false,
                  last: true,
                  identity: ('library', ListeningView.days30, reader),
                ),
              ],
              if (_hasAlbums || _hasArtists) ...[
                const SizedBox(height: 12),
                Builder(
                  builder: (context) {
                    final feedWidth = FeedScope.maybeOf(context)?.width ?? 360.0;
                    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                    final paired = _hasAlbums && _hasArtists && feedWidth >= 320 && scale <= 1.6;
                    if (paired) {
                      return Row(
                        spacing: AppSpace.groupGap,
                        children: [
                          Expanded(
                            child: hubLink(
                              s.libraryAlbums,
                              Icons.album_rounded,
                              () => _openDirectory(_LibrarySection.albums),
                              key: const ValueKey('library-open-albums'),
                              first: true,
                              last: true,
                              column: 0,
                              identity: ('library', _LibrarySection.albums, reader),
                            ),
                          ),
                          Expanded(
                            child: hubLink(
                              s.artists,
                              Icons.person_rounded,
                              () => _openDirectory(_LibrarySection.artists),
                              key: const ValueKey('library-open-artists'),
                              first: true,
                              last: true,
                              column: 1,
                              identity: ('library', _LibrarySection.artists, reader),
                            ),
                          ),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        if (_hasAlbums)
                          hubLink(
                            s.libraryAlbums,
                            Icons.album_rounded,
                            () => _openDirectory(_LibrarySection.albums),
                            key: const ValueKey('library-open-albums'),
                            first: true,
                            last: !_hasArtists,
                            identity: ('library', _LibrarySection.albums, reader),
                          ),
                        if (_hasAlbums && _hasArtists) const SizedBox(height: AppSpace.groupGap),
                        if (_hasArtists)
                          hubLink(
                            s.artists,
                            Icons.person_rounded,
                            () => _openDirectory(_LibrarySection.artists),
                            key: const ValueKey('library-open-artists'),
                            first: !_hasAlbums,
                            last: true,
                            identity: ('library', _LibrarySection.artists, reader),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ],
          );

    bool validVisit() =>
        mounted && widget.isActive() && visit == _visit && identical(reader, _reader);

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

    Widget? directoryLayer;
    if (_section == _LibrarySection.albums) {
      directoryLayer = AlbumDirectoryPage(
        scroll: _albumsScroll,
        header: widget.header,
        albums: _directoryItems,
        favoritesOnly: _albumsFavoritesOnly,
        onFavoritesOnlyChanged: (next) {
          if (validVisit()) _setDirectoryFavoritesOnly(next);
        },
        density: _albumDensity,
        onDensityChanged: (next) {
          if (validVisit()) _setAlbumDensity(next);
        },
        onOpenAlbum: (album) {
          if (validVisit()) _openDestination(album);
        },
        scope: (reader, _albumsFavoritesOnly, visit),
        busy: _directoryLoading || reader == null,
        failed: _directoryFailed,
        more: _directoryMore,
        onLoadMore: () {
          if (validVisit()) _readDirectory(replace: _directoryFailed && _directoryRetryReplace);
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
                if (validVisit()) _setDirectoryFavoritesOnly(next);
              },
              view: _artistView,
              onViewChanged: (next) {
                if (validVisit()) _setArtistView(next);
              },
              onOpenArtist: (artist) {
                if (validVisit()) _openDestination(artist);
              },
              onToggleFavorite: _saving || reader == null || _library == null
                  ? null
                  : (artist) {
                      if (validVisit()) {
                        _toggleDestinationFavorite(reader, artist, fromDetail: false);
                      }
                    },
              scope: (reader, _artistsFavoritesOnly, _artistView, visit),
              busy: _directoryLoading || reader == null,
              failed: _directoryFailed,
              more: _directoryMore,
              onLoadMore: () {
                if (validVisit()) {
                  _readDirectory(replace: _directoryFailed && _directoryRetryReplace);
                }
              },
            ),
          ),
          if (!_hasDetail && favoriteErrorBanner != null) favoriteErrorBanner,
        ],
      );
    }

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
                likedEntry:
                    total == 0 &&
                        !_hasHistory &&
                        !_hasAlbums &&
                        !_hasArtists &&
                        widget.tracks.every((t) => t.imported != true)
                    ? null
                    : entry,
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
            onChange: _open,
            tracks: _activity,
            actions: actions,
            scope: reader,
            busy: _reading || reader == null,
            failed: _readFailed,
            more: _more,
            load: _readActivity,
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
          )
        else if (directoryLayer != null)
          Offstage(
            offstage: _hasDetail,
            child: ExcludeFocus(
              excluding: _hasDetail,
              child: TickerMode(enabled: !_hasDetail, child: directoryLayer),
            ),
          ),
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
                    header: widget.header,
                    scroll: _detailScroll,
                    topBarSolid: _detailTopBarSolid,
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
                    onLoadMore: _detailMore && !_detailLoading && !_detailFailed && reader != null
                        ? () {
                            if (validVisit()) _readDetail();
                          }
                        : null,
                    loading: _detailLoading || reader == null,
                    failed: _detailFailed,
                    onRetry: () {
                      if (validVisit()) _readDetail(retry: true);
                    },
                  ),
                ),
              ),
              ?favoriteErrorBanner,
            ],
          ),
      ],
    );

    return _pointers.listen(widget.builder(page, _active && _hasSubpage ? _bar(s, scope) : null));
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
          ? (reader, 'detail', detailDestination.id, visit)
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
                  final page = await library.shuffleDetail(reader, detailDestination.id, excluded);
                  final pick = page == null || page.problem != null
                      ? null
                      : page.tracks.firstOrNull;
                  final currentExcluded = widget.actions.playing ? widget.actions.currentId : null;
                  if (valid() &&
                      _detailDestination?.id == detailDestination.id &&
                      pick != null &&
                      pick.id != excluded &&
                      pick.id != currentExcluded &&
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
