import 'dart:collection';

import '../playback.g.dart';
import 'player_actions.dart';

/// Pigeon-backed [PlayerActionsGateway] connecting the player's add-to-playlist
/// picker and offline-download controls to [PlaybackApi] and [CatalogApi].
///
/// Tracks exact opaque Rust version strings internally while exposing monotonic
/// integer version tokens to [PlayerActionsController], and performs one
/// reload-and-retry when [appendToPlaylist] encounters a stale playlist edit.
final class PigeonPlayerActionsGateway implements PlayerActionsGateway {
  PigeonPlayerActionsGateway({
    required this.playbackApi,
    required this.catalogApi,
    required this.libraryRevision,
    this.currentMediaId,
  });

  static const _maxCachedDownloads = 128;

  final PlaybackApi playbackApi;
  final CatalogApi catalogApi;
  final int? Function() libraryRevision;
  final String? Function()? currentMediaId;

  Map<String, String> _playlistRawVersions = {};
  Map<String, int> _playlistIntVersions = {};
  final LinkedHashMap<String, ({String mediaId, String rawVersion, int intVersion})>
  _downloadCache = LinkedHashMap();
  int _nextVersionSeq = 1;

  int _rememberDownloadVersion(String downloadId, String mediaId, String? rawVersion) {
    final clean = rawVersion ?? '';
    final existing = _downloadCache.remove(downloadId);
    final intVersion = existing != null && existing.rawVersion == clean
        ? existing.intVersion
        : _nextVersionSeq++;
    _downloadCache[downloadId] = (mediaId: mediaId, rawVersion: clean, intVersion: intVersion);
    while (_downloadCache.length > _maxCachedDownloads) {
      _downloadCache.remove(_downloadCache.keys.first);
    }
    return intVersion;
  }

  void _evictDownloadsForMedia(String mediaId) {
    if (mediaId.isEmpty) return;
    _downloadCache.removeWhere((_, entry) => entry.mediaId == mediaId);
  }

  Future<({String mediaId, String rawVersion})> _resolveDownloadTarget(
    String downloadId,
    int version,
  ) async {
    var cached = _downloadCache[downloadId];
    if (cached == null || cached.intVersion != version) {
      final fallbackMediaId = currentMediaId?.call();
      if (fallbackMediaId != null && fallbackMediaId.isNotEmpty) {
        final refreshed = await catalogApi.trackDownloadState(fallbackMediaId);
        if (refreshed.problem == null) {
          _mapDownloadState(fallbackMediaId, refreshed);
          cached = _downloadCache[downloadId];
          if (cached == null && refreshed.downloadId != null) {
            cached = _downloadCache[refreshed.downloadId!];
          }
        }
      }
    }
    return (
      mediaId: cached?.mediaId ?? currentMediaId?.call() ?? '',
      rawVersion: cached?.rawVersion ?? '',
    );
  }

  @override
  Future<List<PlayerPlaylistSummary>> listPlaylists() async {
    final rev = libraryRevision();
    if (rev == null) return const [];
    final page = await playbackApi.playlists(rev, 0, 100);
    if (page == null || page.problem != null) {
      throw StateError('playlist list failed: ${page?.problem}');
    }
    final nextRaw = <String, String>{};
    final nextInt = <String, int>{};
    final summaries = <PlayerPlaylistSummary>[];
    for (final playlist in page.items) {
      final prevRaw = _playlistRawVersions[playlist.id];
      final intVersion =
          prevRaw == playlist.version && _playlistIntVersions.containsKey(playlist.id)
          ? _playlistIntVersions[playlist.id]!
          : _nextVersionSeq++;
      nextRaw[playlist.id] = playlist.version;
      nextInt[playlist.id] = intVersion;
      summaries.add(
        PlayerPlaylistSummary(
          id: playlist.id,
          name: playlist.title,
          trackCount: playlist.count,
          version: intVersion,
          artworkAsset: playlist.artworkAsset,
        ),
      );
    }
    _playlistRawVersions = nextRaw;
    _playlistIntVersions = nextInt;
    return List<PlayerPlaylistSummary>.unmodifiable(summaries);
  }

  @override
  Future<bool> appendToPlaylist({
    required String playlistId,
    required int version,
    required String trackId,
  }) async {
    Future<PlaylistResult?> attempt() async {
      final rev = libraryRevision();
      if (rev == null) return null;
      var rawVersion = _playlistRawVersions[playlistId];
      if (rawVersion == null) {
        await listPlaylists();
        rawVersion = _playlistRawVersions[playlistId];
      }
      if (rawVersion == null) return null;
      return playbackApi.editPlaylist(
        rev,
        PlaylistEdit(
          action: PlaylistAction.append,
          id: playlistId,
          version: rawVersion,
          trackId: trackId,
        ),
      );
    }

    var result = await attempt();
    if (result == null || result.stale) {
      // Stale-revision retry: reload playlist versions once and retry cleanly.
      try {
        await listPlaylists();
      } catch (_) {
        return false;
      }
      result = await attempt();
    }
    return result != null && !result.stale && result.problem == null;
  }

  @override
  Future<PlayerDownloadState> readDownloadState(String mediaId) async {
    final state = await catalogApi.trackDownloadState(mediaId);
    if (state.problem != null) {
      throw StateError('download state read failed: ${state.problem}');
    }
    return _mapDownloadState(mediaId, state);
  }

  @override
  Future<PlayerDownloadState> startDownload(String mediaId) async {
    final state = await catalogApi.startTrackDownload(mediaId);
    if (state.problem != null && state.phase == HostDownloadPhase.failed) {
      return _mapDownloadState(mediaId, state);
    }
    return _mapDownloadState(mediaId, state);
  }

  @override
  Future<PlayerDownloadState> cancelDownload(String downloadId, int version) async {
    final target = await _resolveDownloadTarget(downloadId, version);
    final state = await catalogApi.cancelTrackDownload(
      target.mediaId,
      downloadId,
      target.rawVersion,
    );
    if (state.problem != null) {
      throw StateError('cancel download failed: ${state.problem}');
    }
    return _mapDownloadState(target.mediaId, state);
  }

  @override
  Future<PlayerDownloadState> removeOfflineCopy(String downloadId, int version) async {
    final target = await _resolveDownloadTarget(downloadId, version);
    final state = await catalogApi.removeTrackOfflineCopy(
      target.mediaId,
      downloadId,
      target.rawVersion,
    );
    if (state.problem != null) {
      throw StateError('remove offline copy failed: ${state.problem}');
    }
    return _mapDownloadState(target.mediaId, state);
  }

  PlayerDownloadState _mapDownloadState(String mediaId, HostDownloadState state) {
    final phase = switch (state.phase) {
      HostDownloadPhase.none => PlayerDownloadPhase.none,
      HostDownloadPhase.queued => PlayerDownloadPhase.queued,
      HostDownloadPhase.downloading => PlayerDownloadPhase.downloading,
      HostDownloadPhase.completed => PlayerDownloadPhase.completed,
      HostDownloadPhase.failed => PlayerDownloadPhase.failed,
    };
    if (phase == PlayerDownloadPhase.none) {
      _evictDownloadsForMedia(mediaId);
    }
    final downloadId = state.downloadId;
    final intVersion = downloadId != null && phase != PlayerDownloadPhase.none
        ? _rememberDownloadVersion(downloadId, mediaId, state.version)
        : 0;
    return PlayerDownloadState(
      phase: phase,
      downloadId: downloadId,
      version: intVersion,
      bytesDownloaded: state.bytesDownloaded,
      totalBytes: state.totalBytes,
      reclaimableBytes: state.reclaimableBytes,
    );
  }
}
