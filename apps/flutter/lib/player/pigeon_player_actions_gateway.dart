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
  });

  final PlaybackApi playbackApi;
  final CatalogApi catalogApi;
  final int? Function() libraryRevision;

  final Map<String, String> _playlistRawVersions = {};
  final Map<String, int> _playlistIntVersions = {};
  final Map<String, String> _downloadRawVersions = {};
  final Map<String, String> _downloadMediaIds = {};
  final Map<String, int> _downloadIntVersions = {};
  int _nextVersionSeq = 1;

  int _rememberPlaylistVersion(String playlistId, String rawVersion) {
    final prevRaw = _playlistRawVersions[playlistId];
    if (prevRaw == rawVersion && _playlistIntVersions.containsKey(playlistId)) {
      return _playlistIntVersions[playlistId]!;
    }
    final next = _nextVersionSeq++;
    _playlistRawVersions[playlistId] = rawVersion;
    _playlistIntVersions[playlistId] = next;
    return next;
  }

  int _rememberDownloadVersion(String downloadId, String mediaId, String? rawVersion) {
    _downloadMediaIds[downloadId] = mediaId;
    final clean = rawVersion ?? '';
    final prevRaw = _downloadRawVersions[downloadId];
    if (prevRaw == clean && _downloadIntVersions.containsKey(downloadId)) {
      return _downloadIntVersions[downloadId]!;
    }
    final next = _nextVersionSeq++;
    _downloadRawVersions[downloadId] = clean;
    _downloadIntVersions[downloadId] = next;
    return next;
  }

  @override
  Future<List<PlayerPlaylistSummary>> listPlaylists() async {
    final rev = libraryRevision();
    if (rev == null) return const [];
    final page = await playbackApi.playlists(rev, 0, 100);
    if (page == null || page.problem != null) {
      throw StateError('playlist list failed: ${page?.problem}');
    }
    return List<PlayerPlaylistSummary>.unmodifiable([
      for (final playlist in page.items)
        PlayerPlaylistSummary(
          id: playlist.id,
          name: playlist.title,
          trackCount: playlist.count,
          version: _rememberPlaylistVersion(playlist.id, playlist.version),
          artworkAsset: playlist.artworkAsset,
        ),
    ]);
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
    final mediaId = _downloadMediaIds[downloadId] ?? '';
    final rawVersion = _downloadRawVersions[downloadId] ?? '';
    final state = await catalogApi.cancelTrackDownload(mediaId, downloadId, rawVersion);
    if (state.problem != null) {
      throw StateError('cancel download failed: ${state.problem}');
    }
    return _mapDownloadState(mediaId, state);
  }

  @override
  Future<PlayerDownloadState> removeOfflineCopy(String downloadId, int version) async {
    final mediaId = _downloadMediaIds[downloadId] ?? '';
    final rawVersion = _downloadRawVersions[downloadId] ?? '';
    final state = await catalogApi.removeTrackOfflineCopy(mediaId, downloadId, rawVersion);
    if (state.problem != null) {
      throw StateError('remove offline copy failed: ${state.problem}');
    }
    return _mapDownloadState(mediaId, state);
  }

  PlayerDownloadState _mapDownloadState(String mediaId, HostDownloadState state) {
    final phase = switch (state.phase) {
      HostDownloadPhase.none => PlayerDownloadPhase.none,
      HostDownloadPhase.queued => PlayerDownloadPhase.queued,
      HostDownloadPhase.downloading => PlayerDownloadPhase.downloading,
      HostDownloadPhase.completed => PlayerDownloadPhase.completed,
      HostDownloadPhase.failed => PlayerDownloadPhase.failed,
    };
    final downloadId = state.downloadId;
    final intVersion = downloadId != null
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
