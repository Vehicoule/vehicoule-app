import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'playback.g.dart';

/// Each reader belongs to one attachment and ordering. Start a new reader at offset zero.
/// A null reply means the read expired, never that the collection is empty.
typedef MusicReader = Future<MusicPage?> Function(
  int offset,
  int limit, [
  ListeningView? view,
  String? excluded,
]);

typedef MusicContextCommand = Future<bool> Function(
  MusicReader reader,
  PlaybackAction action,
  Track track,
  List<String> queueIds,
);

const _queueContextFollowLimit = 50;

/// Returns the tapped occurrence and at most 50 following occurrences in display order.
List<String> queueContextSuffix(List<Track> tracks, int tappedIndex) {
  if (tappedIndex < 0 || tappedIndex >= tracks.length) {
    throw ArgumentError.value(tappedIndex, 'tappedIndex', 'must identify an occurrence in tracks');
  }
  final remaining = tracks.length - tappedIndex;
  final count = remaining < _queueContextFollowLimit + 1 ? remaining : _queueContextFollowLimit + 1;
  return [for (var i = 0; i < count; i++) tracks[tappedIndex + i].id];
}

class MusicLibrary extends ValueNotifier<MusicReader?> {
  MusicLibrary(this._api) : super(null);

  final PlaybackApi _api;
  int? _revision;
  int _epoch = 0;

  @override
  set value(MusicReader? next) {
    _revision = null;
    _epoch++;
    super.value = next;
  }

  int? _revisionFor(MusicReader reader) => identical(value, reader) ? _revision : null;

  bool _isCurrent(MusicReader reader, int revision, int epoch) =>
      identical(value, reader) && _revision == revision && _epoch == epoch;

  void attach(int revision) {
    final epoch = _epoch;
    Future<MusicPage?> read(int offset, int limit, [ListeningView? view, String? excluded]) async {
      if (!_isCurrent(read, revision, epoch)) return null;
      MusicPage? page;
      try {
        page = view == null
            ? await _api.musicPage(revision, offset, limit)
            : await _api.listeningPage(revision, offset, limit, view, excluded);
      } on PlatformException catch (error) {
        page = MusicPage(
          tracks: [],
          problem: error.code == 'channel-error' ? .disconnected : .failed,
        );
      }
      return _isCurrent(read, revision, epoch) ? page : null;
    }

    _revision = revision;
    super.value = read;
  }

  Future<DirectoryPage?> _readDirectory(
    MusicReader reader,
    Future<DirectoryPage?> Function(int revision) call,
  ) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    final epoch = _epoch;
    DirectoryPage? page;
    try {
      page = await call(revision);
    } on PlatformException catch (error) {
      page = DirectoryPage(
        items: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return _isCurrent(reader, revision, epoch) ? page : null;
  }

  Future<MusicPage?> _readMusic(
    MusicReader reader,
    Future<MusicPage?> Function(int revision) call,
  ) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    final epoch = _epoch;
    MusicPage? page;
    try {
      page = await call(revision);
    } on PlatformException catch (error) {
      page = MusicPage(
        tracks: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return _isCurrent(reader, revision, epoch) ? page : null;
  }

  Future<DirectoryPage?> directoryPage(
    MusicReader reader,
    bool artists,
    bool favoritesOnly,
    int offset,
    int limit,
  ) => _readDirectory(
    reader,
    (revision) => _api.directoryPage(revision, artists, favoritesOnly, offset, limit),
  );

  Future<DirectoryPage?> artistPage(
    MusicReader reader,
    String bucket,
    bool favoritesOnly,
    int offset,
    int limit,
  ) => _readDirectory(
    reader,
    (revision) => _api.artistPage(revision, bucket, favoritesOnly, offset, limit),
  );

  Future<MusicPage?> detailPage(MusicReader reader, String parentId, int offset, int limit) =>
      _readMusic(reader, (revision) => _api.detailPage(revision, parentId, offset, limit));

  Future<MusicPage?> discPage(
    MusicReader reader,
    String parentId,
    int disc,
    int offset,
    int limit,
  ) => _readMusic(reader, (revision) => _api.discPage(revision, parentId, disc, offset, limit));

  Future<MusicPage?> shuffleDetail(MusicReader reader, String parentId, [String? excluded]) =>
      _readMusic(reader, (revision) => _api.shuffleDetail(revision, parentId, excluded));

  Future<MusicPage?> shuffleDisc(
    MusicReader reader,
    String parentId,
    int disc, [
    String? excluded,
  ]) => _readMusic(reader, (revision) => _api.shuffleDisc(revision, parentId, disc, excluded));

  Future<bool> favoriteDestination(MusicReader reader, String id, bool liked) async {
    final revision = _revisionFor(reader);
    if (revision == null) return false;
    final epoch = _epoch;
    try {
      return await _api.favoriteDestination(revision, id, liked) == null &&
          value != null &&
          epoch == _epoch;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<PlaylistDirectory?> playlists(MusicReader reader, int offset, int limit) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    final epoch = _epoch;
    PlaylistDirectory? page;
    try {
      page = await _api.playlists(revision, offset, limit);
    } on PlatformException catch (error) {
      page = PlaylistDirectory(
        items: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return _isCurrent(reader, revision, epoch) ? page : null;
  }

  Future<PlaylistPage?> playlistPage(MusicReader reader, String id, int offset, int limit) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    final epoch = _epoch;
    PlaylistPage? page;
    try {
      page = await _api.playlistPage(revision, id, offset, limit);
    } on PlatformException catch (error) {
      page = PlaylistPage(
        tracks: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return _isCurrent(reader, revision, epoch) ? page : null;
  }

  Future<MusicPage?> playlistCandidates(MusicReader reader, int offset, int limit) =>
      _readMusic(reader, (revision) => _api.playlistCandidates(revision, offset, limit));

  Future<MusicPage?> shufflePlaylist(MusicReader reader, String id, String? excluded) =>
      _readMusic(reader, (revision) => _api.shufflePlaylist(revision, id, excluded));

  Future<PlaylistResult?> editPlaylist(MusicReader reader, PlaylistEdit edit) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    final epoch = _epoch;
    PlaylistResult? result;
    try {
      result = await _api.editPlaylist(revision, edit);
    } on PlatformException catch (error) {
      result = PlaylistResult(
        stale: false,
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    } catch (_) {
      result = PlaylistResult(stale: false, problem: .failed);
    }
    return value != null && epoch == _epoch ? result : null;
  }

  Future<FolderPage?> localFolders(MusicReader reader, int offset, int limit) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    final epoch = _epoch;
    FolderPage? page;
    try {
      page = await _api.localFolders(revision, offset, limit);
    } on PlatformException catch (error) {
      page = FolderPage(
        items: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return _isCurrent(reader, revision, epoch) ? page : null;
  }

  Future<MusicPage?> localTracks(MusicReader reader, String? folderId, int offset, int limit) =>
      _readMusic(reader, (revision) => _api.localTracks(revision, folderId, offset, limit));

  Future<OfflinePage?> offlinePage(
    MusicReader reader,
    bool transfers,
    int offset,
    int limit,
  ) async {
    final revision = _revisionFor(reader);
    if (revision == null) return null;
    final epoch = _epoch;
    OfflinePage? page;
    try {
      page = await _api.offlinePage(revision, transfers, offset, limit);
    } on PlatformException catch (error) {
      page = OfflinePage(
        items: [],
        problem: error.code == 'channel-error' ? .disconnected : .failed,
      );
    }
    return _isCurrent(reader, revision, epoch) ? page : null;
  }

  Future<PlaybackProblem?> manageDownload(
    MusicReader reader,
    String id,
    String version,
    OfflineAction action,
  ) async {
    final revision = _revisionFor(reader);
    if (revision == null) return value == null ? .disconnected : .unavailable;
    final epoch = _epoch;
    PlaybackProblem? problem;
    try {
      problem = await _api.manageDownload(revision, id, version, action);
    } on PlatformException catch (error) {
      problem = error.code == 'channel-error' ? .disconnected : .failed;
    } catch (_) {
      problem = .failed;
    }
    return value != null && epoch == _epoch ? problem : .disconnected;
  }

  @override
  void dispose() {
    value = null;
    super.dispose();
  }
}

class MusicLibraryScope extends InheritedNotifier<MusicLibrary> {
  const MusicLibraryScope({
    super.key,
    required this.command,
    this.commandWithContext,
    this.playCatalogTrack,
    required super.notifier,
    required super.child,
  });

  final Future<bool> Function(MusicReader, PlaybackAction, Track) command;

  /// Optional command variant carrying the ordered suffix from the tapped occurrence.
  final MusicContextCommand? commandWithContext;

  Future<bool> commandInContext(
    MusicReader reader,
    PlaybackAction action,
    Track track,
    List<String> queueIds,
  ) {
    final contextual = commandWithContext;
    return contextual == null
        ? command(reader, action, track)
        : contextual(reader, action, track, queueIds);
  }

  /// Starts playback of any persisted music track in SQLite (liked or unliked,
  /// local or saved from search/catalog) via `fromCatalog: true`, returning a
  /// localized error message on failure or `null` on success.
  final Future<String?> Function(Track, {List<String>? queueContext})? playCatalogTrack;

  static MusicLibraryScope? scopeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MusicLibraryScope>();

  static MusicReader? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MusicLibraryScope>()?.notifier?.value;
}
