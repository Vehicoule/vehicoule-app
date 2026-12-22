import 'dart:async';

import 'package:flutter/foundation.dart';

/// Lifecycle phase of an offline download for the currently displayed track.
enum PlayerDownloadPhase { none, queued, downloading, completed, failed }

/// Immutable snapshot of the offline-download state for one media item.
@immutable
final class PlayerDownloadState {
  const PlayerDownloadState({
    this.phase = PlayerDownloadPhase.none,
    this.downloadId,
    this.version = 0,
    this.bytesDownloaded = 0,
    this.totalBytes,
    this.reclaimableBytes = 0,
  });

  final PlayerDownloadPhase phase;
  final String? downloadId;
  final int version;
  final int bytesDownloaded;
  final int? totalBytes;
  final int reclaimableBytes;

  static const none = PlayerDownloadState();

  bool get isActive =>
      phase == PlayerDownloadPhase.queued || phase == PlayerDownloadPhase.downloading;

  bool get hasOfflineCopy => phase == PlayerDownloadPhase.completed;

  PlayerDownloadState copyWith({
    PlayerDownloadPhase? phase,
    String? downloadId,
    int? version,
    int? bytesDownloaded,
    int? totalBytes,
    int? reclaimableBytes,
  }) => PlayerDownloadState(
    phase: phase ?? this.phase,
    downloadId: downloadId ?? this.downloadId,
    version: version ?? this.version,
    bytesDownloaded: bytesDownloaded ?? this.bytesDownloaded,
    totalBytes: totalBytes ?? this.totalBytes,
    reclaimableBytes: reclaimableBytes ?? this.reclaimableBytes,
  );

  @override
  bool operator ==(Object other) =>
      other is PlayerDownloadState &&
      other.phase == phase &&
      other.downloadId == downloadId &&
      other.version == version &&
      other.bytesDownloaded == bytesDownloaded &&
      other.totalBytes == totalBytes &&
      other.reclaimableBytes == reclaimableBytes;

  @override
  int get hashCode =>
      Object.hash(phase, downloadId, version, bytesDownloaded, totalBytes, reclaimableBytes);

  @override
  String toString() =>
      'PlayerDownloadState(phase: $phase, downloadId: $downloadId, version: $version, '
      'bytesDownloaded: $bytesDownloaded, totalBytes: $totalBytes, '
      'reclaimableBytes: $reclaimableBytes)';
}

/// Immutable summary of a playlist for the add-to-playlist picker.
@immutable
final class PlayerPlaylistSummary {
  const PlayerPlaylistSummary({
    required this.id,
    required this.name,
    required this.trackCount,
    required this.version,
    this.artworkAsset,
  });

  final String id;
  final String name;
  final int trackCount;
  final int version;
  final String? artworkAsset;

  @override
  bool operator ==(Object other) =>
      other is PlayerPlaylistSummary &&
      other.id == id &&
      other.name == name &&
      other.trackCount == trackCount &&
      other.version == version &&
      other.artworkAsset == artworkAsset;

  @override
  int get hashCode => Object.hash(id, name, trackCount, version, artworkAsset);

  @override
  String toString() =>
      'PlayerPlaylistSummary(id: $id, name: $name, trackCount: $trackCount, '
      'version: $version, artworkAsset: $artworkAsset)';
}

/// Abstract gateway bridging the player UI to the Rust core for playlist
/// mutations and offline-download lifecycle. Implementations must handle
/// stale-revision retries internally for [appendToPlaylist].
abstract interface class PlayerActionsGateway {
  Future<List<PlayerPlaylistSummary>> listPlaylists();

  /// Appends [trackId] to the playlist at [version]. Returns `true` on success.
  /// Handles stale-revision retry cleanly (reload + retry once) before
  /// returning `false`.
  Future<bool> appendToPlaylist({
    required String playlistId,
    required int version,
    required String trackId,
  });

  Future<PlayerDownloadState> readDownloadState(String mediaId);

  Future<PlayerDownloadState> startDownload(String mediaId);

  Future<PlayerDownloadState> cancelDownload(String downloadId, int version);

  Future<PlayerDownloadState> removeOfflineCopy(String downloadId, int version);
}

/// Coordinates live add-to-playlist and offline-download actions for the
/// player sheet and queue pane.
///
/// Uses generation fencing so rapid track skips never leak stale download
/// state across media items, prevents duplicate in-flight mutations via
/// [busyDownload] / [busyPlaylist], and stays safe when [dispose] runs while
/// gateway futures are still in flight.
class PlayerActionsController extends ChangeNotifier {
  PlayerActionsController({required this.gateway});

  final PlayerActionsGateway gateway;
  String? _mediaId;
  PlayerDownloadState _downloadState = PlayerDownloadState.none;
  int _generation = 0;
  int _downloadOpId = 0;
  bool _disposed = false;

  bool _busyDownload = false;
  bool _busyPlaylist = false;

  List<PlayerPlaylistSummary> _playlists = const [];
  bool _playlistsLoading = false;
  bool _playlistsFailed = false;
  String? _lastAddedPlaylistName;

  /// The media item whose download state this controller currently tracks.
  String? get mediaId => _mediaId;

  /// Latest known download state for [_mediaId].
  PlayerDownloadState get downloadState => _downloadState;

  /// Whether a download mutation (start / cancel / remove) is in flight.
  bool get busyDownload => _busyDownload;

  /// Whether a playlist mutation (append) is in flight.
  bool get busyPlaylist => _busyPlaylist;

  /// Cached playlist summaries from the last successful [loadPlaylists].
  List<PlayerPlaylistSummary> get playlists => _playlists;

  bool get playlistsLoading => _playlistsLoading;

  bool get playlistsFailed => _playlistsFailed;

  /// Name of the playlist the current track was last added to, for confirmation.
  String? get lastAddedPlaylistName => _lastAddedPlaylistName;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Switches the tracked media item. Bumps the generation so any in-flight
  /// read or download mutation for the previous track is fenced off and
  /// cannot overwrite state or leave [busyDownload] stuck.
  void setTrack(String? mediaId) {
    if (_mediaId == mediaId) return;
    _mediaId = mediaId;
    _generation++;
    _downloadOpId++;
    _busyDownload = false;
    _downloadState = PlayerDownloadState.none;
    _lastAddedPlaylistName = null;
    _notify();
    if (mediaId != null) {
      unawaited(refreshDownload());
    }
  }

  /// Re-reads the download state for the current track, fencing stale replies.
  Future<void> refreshDownload() async {
    final mediaId = _mediaId;
    if (mediaId == null || _disposed) return;
    final generation = _generation;
    try {
      final state = await gateway.readDownloadState(mediaId);
      if (_disposed || generation != _generation || mediaId != _mediaId) return;
      _downloadState = state;
      _notify();
    } catch (_) {
      if (_disposed || generation != _generation || mediaId != _mediaId) return;
      _downloadState = PlayerDownloadState.none;
      _notify();
    }
  }

  /// Toggles the offline download for the current track.
  ///
  /// - `none` / `failed` → starts a download.
  /// - `queued` / `downloading` → cancels the in-flight download.
  /// - `completed` → caller must show [confirmRemoveOfflineCopy] first; this
  ///   method is a no-op for `completed` to enforce the L8 confirmation gate.
  Future<void> toggleDownload() async {
    if (_disposed || _busyDownload) return;
    final mediaId = _mediaId;
    if (mediaId == null) return;
    final generation = _generation;
    final state = _downloadState;

    switch (state.phase) {
      case PlayerDownloadPhase.none:
      case PlayerDownloadPhase.failed:
        final opId = ++_downloadOpId;
        _busyDownload = true;
        _notify();
        try {
          final next = await gateway.startDownload(mediaId);
          if (_disposed || generation != _generation || mediaId != _mediaId) return;
          _downloadState = next;
        } catch (_) {
          if (_disposed || generation != _generation || mediaId != _mediaId) return;
          _downloadState = state.copyWith(phase: PlayerDownloadPhase.failed);
        } finally {
          if (!_disposed && opId == _downloadOpId) {
            _busyDownload = false;
            _notify();
          }
        }
      case PlayerDownloadPhase.queued:
      case PlayerDownloadPhase.downloading:
        final downloadId = state.downloadId;
        if (downloadId == null) return;
        final opId = ++_downloadOpId;
        _busyDownload = true;
        _notify();
        try {
          final next = await gateway.cancelDownload(downloadId, state.version);
          if (_disposed || generation != _generation || mediaId != _mediaId) return;
          _downloadState = next;
        } catch (_) {
          if (_disposed || generation != _generation || mediaId != _mediaId) return;
          // Keep the previous state on cancel failure; the download may
          // still be running on the host.
        } finally {
          if (!_disposed && opId == _downloadOpId) {
            _busyDownload = false;
            _notify();
          }
        }
      case PlayerDownloadPhase.completed:
        // L8: removing an offline copy requires explicit confirmation via
        // [confirmRemoveOfflineCopy]. toggleDownload never removes directly.
        return;
    }
  }

  /// Removes the offline copy for the current track after the user confirmed
  /// the reclaimable-bytes dialog. Preserves the saved library item (L8).
  Future<void> confirmRemoveOfflineCopy() async {
    if (_disposed || _busyDownload) return;
    final mediaId = _mediaId;
    if (mediaId == null) return;
    final generation = _generation;
    final state = _downloadState;
    if (state.phase != PlayerDownloadPhase.completed) return;
    final downloadId = state.downloadId;
    if (downloadId == null) return;

    final opId = ++_downloadOpId;
    _busyDownload = true;
    _notify();
    try {
      final next = await gateway.removeOfflineCopy(downloadId, state.version);
      if (_disposed || generation != _generation || mediaId != _mediaId) return;
      _downloadState = next;
    } catch (_) {
      if (_disposed || generation != _generation || mediaId != _mediaId) return;
      // Keep the completed state on failure so the user can retry.
    } finally {
      if (!_disposed && opId == _downloadOpId) {
        _busyDownload = false;
        _notify();
      }
    }
  }

  /// Loads the playlist summaries for the add-to-playlist picker.
  Future<void> loadPlaylists() async {
    if (_disposed || _playlistsLoading) return;
    _playlistsLoading = true;
    _playlistsFailed = false;
    _notify();
    try {
      final result = await gateway.listPlaylists();
      if (_disposed) return;
      _playlists = result;
      _playlistsFailed = false;
    } catch (_) {
      if (_disposed) return;
      _playlistsFailed = true;
    } finally {
      if (!_disposed) {
        _playlistsLoading = false;
        _notify();
      }
    }
  }

  /// Appends the current track to [playlist]. The gateway handles
  /// stale-revision retry; this method records the confirmation on success.
  Future<bool> addTrackToPlaylist(PlayerPlaylistSummary playlist) async {
    if (_disposed || _busyPlaylist) return false;
    final mediaId = _mediaId;
    if (mediaId == null) return false;
    final generation = _generation;

    _busyPlaylist = true;
    _notify();
    try {
      final ok = await gateway.appendToPlaylist(
        playlistId: playlist.id,
        version: playlist.version,
        trackId: mediaId,
      );
      if (_disposed) return false;
      if (ok) {
        if (generation == _generation && mediaId == _mediaId) {
          _lastAddedPlaylistName = playlist.name;
        }
        // Bump the local track count optimistically.
        _playlists = [
          for (final p in _playlists)
            p.id == playlist.id
                ? PlayerPlaylistSummary(
                    id: p.id,
                    name: p.name,
                    trackCount: p.trackCount + 1,
                    version: p.version + 1,
                    artworkAsset: p.artworkAsset,
                  )
                : p,
        ];
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      if (!_disposed) {
        _busyPlaylist = false;
        _notify();
      }
    }
  }

  /// Clears the last-added confirmation (e.g. after the snackbar is shown).
  void clearLastAdded() {
    if (_disposed || _lastAddedPlaylistName == null) return;
    _lastAddedPlaylistName = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
