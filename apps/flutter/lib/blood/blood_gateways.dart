part of 'blood_host.dart';

// -----------------------------------------------------------------------------
// BloodHomeGateway & BloodExploreGateway
// -----------------------------------------------------------------------------

final class _BloodHomeGateway implements HomeCatalogGateway, RemoteDetailContextGateway {
  _BloodHomeGateway(this._host);

  final BloodCoreHost _host;

  @override
  Future<HomeSnapshotData?> readHomeSnapshot() async {
    final ids = _host._effectiveLibraryTrackIds();
    final resume = <Track>[];
    final seen = <String>{};
    for (final entry in _host._history) {
      if (seen.add(entry.trackId)) resume.add(_host._buildTrack(entry.trackId));
      if (resume.length >= 8) break;
    }
    for (final row in _host._queueRows) {
      if (seen.add(row.trackId)) resume.add(_host._buildTrack(row.trackId));
      if (resume.length >= 8) break;
    }
    for (final id in ids) {
      if (seen.add(id)) resume.add(_host._buildTrack(id));
      if (resume.length >= 8) break;
    }
    final randomPick = ids.isNotEmpty ? _host._buildTrack(ids.first) : null;
    return HomeSnapshotData(
      version: _host._homeVersion,
      resumeItems: List<Track>.unmodifiable(resume),
      randomPick: randomPick,
      shelves: _host._cachedHomeShelves,
    );
  }

  @override
  Future<HomeSnapshotData?> refreshHome() async {
    final providers = _host._providers;
    if (providers == null) return readHomeSnapshot();
    final status = providers.status();
    final shelves = <AttributedHomeShelf>[];
    for (final plugin in status.plugins) {
      if (!plugin.active) continue;
      final catalog = await _host._fetchCatalogHomeAsync(plugin.id, universe: 'music');
      if (catalog != null && catalog.shelves.isNotEmpty) {
        for (var i = 0; i < catalog.shelves.length; i++) {
          final shelf = catalog.shelves[i];
          if (shelf.items.isEmpty) continue;
          final items = <HomeShelfItem>[];
          for (final item in shelf.items) {
            final itemKind = HomeItemKind.tryParse(item.kind) ?? HomeItemKind.track;
            if (itemKind == HomeItemKind.track) {
              final trackId = BloodCoreHost.deriveTrackId(item.pluginId, item.providerId);
              final artist = item.subtitle?.isNotEmpty == true ? item.subtitle! : plugin.name;
              _host.registerTrackMeta(
                BloodTrackMeta(
                  id: trackId,
                  title: item.title,
                  artist: artist,
                  album: item.title,
                  albumId: 'album:${BloodCoreHost.deriveTrackId(item.pluginId, item.title)}',
                  artistId: 'artist:${BloodCoreHost.deriveTrackId(item.pluginId, artist)}',
                  durationMs: 210000,
                  artworkAsset: item.artworkAsset,
                  explicit: item.explicit ?? false,
                  pluginId: item.pluginId,
                  providerId: item.providerId,
                ),
              );
            }
            items.add(
              HomeShelfItem(
                pluginId: item.pluginId,
                providerId: item.providerId,
                kind: itemKind,
                title: item.title,
                subtitle: item.subtitle,
                artworkAsset: item.artworkAsset,
                explicit: item.explicit ?? false,
              ),
            );
          }
          shelves.add(
            AttributedHomeShelf(
              id: shelf.id ?? 'shelf:${plugin.id}:$i',
              pluginId: plugin.id,
              providerName: plugin.name,
              title: shelf.title,
              subtitle: shelf.subtitle,
              items: List<HomeShelfItem>.unmodifiable(items),
            ),
          );
        }
        continue;
      }
      // Plugins without catalog_home contribute no shelves; empty stays empty.
    }
    _host._cachedHomeShelves = List<AttributedHomeShelf>.unmodifiable(shelves);
    _host._homeVersion++;
    return readHomeSnapshot();
  }

  @override
  Future<ShelfDetailData?> loadShelfDetail(
    String pluginId,
    String providerId,
    HomeItemKind kind,
  ) async {
    final remote = await _host._fetchCatalogDetailAsync(pluginId, providerId, kind);
    if (remote != null) {
      return ShelfDetailData(
        pluginId: remote.pluginId,
        providerId: remote.providerId,
        providerName: remote.providerName,
        kind: kind,
        title: remote.title,
        subtitle: remote.subtitle,
        artworkAsset: remote.artworkAsset,
        tracks: [
          for (final t in remote.tracks)
            HomeShelfItem(
              pluginId: t.pluginId,
              providerId: t.providerId,
              kind: HomeItemKind.track,
              title: t.title,
              subtitle: t.subtitle,
              artworkAsset: t.artworkAsset,
              explicit: t.explicit,
            ),
        ],
      );
    }
    final matching = _host._catalog.values
        .where(
          (m) => m.albumId == providerId || m.artistId == providerId || m.providerId == providerId,
        )
        .toList();
    if (matching.isEmpty) return null;
    final first = matching.first;
    return ShelfDetailData(
      pluginId: pluginId,
      providerId: providerId,
      providerName: pluginId.isEmpty ? 'Library' : pluginId,
      kind: kind,
      title: kind == HomeItemKind.artist ? first.artist : first.album,
      subtitle: first.artist,
      artworkAsset: first.artworkAsset,
      tracks: [
        for (final m in matching)
          HomeShelfItem(
            pluginId: m.pluginId ?? pluginId,
            providerId: m.providerId ?? m.id,
            kind: HomeItemKind.track,
            title: m.title,
            subtitle: m.artist,
            artworkAsset: m.artworkAsset,
            explicit: m.explicit,
          ),
      ],
    );
  }

  @override
  Future<String?> ingestAndPlayTrack(HomeShelfItem item) =>
      ingestAndPlayTrackInContext(item, <HomeShelfItem>[item]);

  @override
  Future<String?> ingestAndPlayTrackInContext(
    HomeShelfItem item,
    List<HomeShelfItem> orderedContext,
  ) async {
    // The ordered context starts at the tapped occurrence; degrade to the
    // single track when a caller hands an empty or misaligned list so a wrong
    // suffix is never enqueued.
    final context = orderedContext.isNotEmpty && identical(orderedContext.first, item)
        ? orderedContext
        : <HomeShelfItem>[item];
    final contextIds = <String>[for (final row in context) _ingestTrackMeta(row)];
    final problem = await _host._handlePlaybackCommand(
      PlaybackCommand(
        action: PlaybackAction.start,
        mediaId: contextIds.first,
        playing: false,
        liked: false,
        queueIds: contextIds.length > 1 ? contextIds : null,
      ),
    );
    return problem?.name;
  }

  /// Derives the canonical track ID from the item's opaque `(pluginId,
  /// providerId)` pair and registers catalog metadata when missing so the
  /// host resolves the track as playable. Registration records metadata only:
  /// it never likes or saves the track.
  String _ingestTrackMeta(HomeShelfItem item) {
    final trackId = item.pluginId.isNotEmpty && item.providerId.isNotEmpty
        ? BloodCoreHost.deriveTrackId(item.pluginId, item.providerId)
        : _host._canonicalTrackId(item.providerId);
    if (!_host._catalog.containsKey(trackId)) {
      _host.registerTrackMeta(
        BloodTrackMeta(
          id: trackId,
          title: item.title,
          artist: item.subtitle ?? 'Unknown Artist',
          album: item.title,
          albumId: 'album:${BloodCoreHost.deriveTrackId(item.pluginId, item.title)}',
          artistId:
              'artist:${BloodCoreHost.deriveTrackId(item.pluginId, item.subtitle ?? 'artist')}',
          durationMs: 210000,
          artworkAsset: item.artworkAsset,
          explicit: item.explicit,
          pluginId: item.pluginId.isEmpty ? null : item.pluginId,
          providerId: item.providerId.isEmpty ? null : item.providerId,
        ),
      );
    }
    return trackId;
  }
}

final class _BloodExploreGateway implements HostExploreCatalogGateway {
  _BloodExploreGateway(this._host);

  final BloodCoreHost _host;

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async {
    final shelves = <HostCatalogShelf>[];
    // Only surface real user-saved library tracks as "Featured Tracks".
    // Seed catalog fallback is intentionally excluded: Explore must never
    // present demo seed data as the user's real library.
    final ids = _host._savedTrackOrder;
    if (ids.isNotEmpty) {
      shelves.add(
        HostCatalogShelf(
          pluginId: 'blood.library',
          providerId: 'shelf:library',
          providerName: 'Library',
          title: 'Featured Tracks',
          items: [
            for (final id in ids)
              () {
                final m = _host.metaForTrackId(id);
                return HostCatalogItem(
                  pluginId: m.pluginId ?? 'blood.library',
                  providerId: m.providerId ?? m.id,
                  providerName: 'Library',
                  title: m.title,
                  kind: HostCatalogItemKind.track,
                  subtitle: m.artist,
                  artworkAsset: m.artworkAsset,
                  explicit: m.explicit,
                );
              }(),
          ],
        ),
      );
    }
    final providers = _host._providers;
    if (providers != null) {
      final status = providers.status();
      for (final plugin in status.plugins) {
        if (!plugin.active) continue;
        final catalog = await _host._fetchCatalogHomeAsync(plugin.id, universe: 'music');
        if (catalog != null && catalog.shelves.isNotEmpty) {
          for (var i = 0; i < catalog.shelves.length; i++) {
            final shelf = catalog.shelves[i];
            if (shelf.items.isEmpty) continue;
            shelves.add(
              HostCatalogShelf(
                pluginId: plugin.id,
                providerId: shelf.id ?? 'shelf:${plugin.id}:$i',
                providerName: plugin.name,
                title: shelf.title,
                subtitle: shelf.subtitle,
                items: [
                  for (final item in shelf.items)
                    HostCatalogItem(
                      pluginId: item.pluginId,
                      providerId: item.providerId,
                      providerName: plugin.name,
                      title: item.title,
                      kind: switch (item.kind) {
                        'album' => HostCatalogItemKind.album,
                        'artist' => HostCatalogItemKind.artist,
                        'playlist' => HostCatalogItemKind.playlist,
                        _ => HostCatalogItemKind.track,
                      },
                      subtitle: item.subtitle,
                      artworkAsset: item.artworkAsset,
                      explicit: item.explicit ?? false,
                    ),
                ],
              ),
            );
          }
        }
        // Plugins without catalog_home contribute no shelves; empty stays empty.
      }
    }
    return List<HostCatalogShelf>.unmodifiable(shelves);
  }

  @override
  Future<List<HostCatalogShelf>> loadCatalogExplore() => _loadNavShelves(
    (pluginId) async => (await _host._fetchCatalogExploreAsync(pluginId)).shelves,
  );

  @override
  Future<List<HostCatalogShelf>> loadCatalogMoodsGenres() => _loadNavShelves(
    (pluginId) async => (await _host._fetchCatalogMoodsGenresAsync(pluginId)).shelves,
  );

  /// Fetches wire-1.2 browse shelves (Explore or Moods & Genres) from every
  /// active plugin, preserving real navigation buttons on the mapped shelves.
  ///
  /// Plugins or dylibs without wire-1.2 support (optional symbol missing →
  /// `unsupported`, or plugin-emitted `unsupported_format`) are absorbed
  /// silently and contribute no shelves — never fake fallback content.
  /// `rate_limited` and other domain errors propagate with typed detail.
  Future<List<HostCatalogShelf>> _loadNavShelves(
    Future<List<ProviderCatalogShelf>> Function(String pluginId) fetch,
  ) async {
    final providers = _host._providers;
    if (providers == null) return const <HostCatalogShelf>[];
    final status = providers.status();
    final shelves = <HostCatalogShelf>[];
    for (final plugin in status.plugins) {
      if (!plugin.active) continue;
      try {
        shelves.addAll(_mapNavShelves(plugin, plugin.id, await fetch(plugin.id)));
      } on ProviderHostException catch (e) {
        if (_isUnsupportedV12(e)) continue;
        rethrow;
      }
    }
    return List<HostCatalogShelf>.unmodifiable(shelves);
  }

  @override
  Future<HostCatalogCategoryPage?> loadCatalogCategory(
    String pluginId,
    String params, {
    String? continuation,
  }) async {
    if (params.isEmpty) return null;
    final providers = _host._providers;
    if (providers == null) return null;
    final plugin = providers.status().pluginById(pluginId);
    try {
      final result = await _host._fetchCatalogCategoryAsync(
        pluginId,
        params: params,
        continuation: continuation,
      );
      return HostCatalogCategoryPage(
        pluginId: pluginId,
        providerName: plugin?.name ?? pluginId,
        title: result.title,
        shelves: _mapNavShelves(plugin, pluginId, result.shelves),
        continuation: result.continuation,
      );
    } on ProviderHostException catch (e) {
      if (_isUnsupportedV12(e)) return null;
      rethrow;
    }
  }

  /// Maps sanitized provider shelves onto [HostCatalogShelf], preserving real
  /// wire-1.2 navigation buttons (label, ARGB color, browseId, params).
  /// Button-only shelves (empty `items`) are kept: they are the authentic
  /// moods & genres tiles, not empty content.
  List<HostCatalogShelf> _mapNavShelves(
    ProviderPluginStatus? plugin,
    String pluginId,
    List<ProviderCatalogShelf> shelves,
  ) {
    final providerName = plugin?.name ?? pluginId;
    return [
      for (final (i, shelf) in shelves.indexed)
        HostCatalogShelf(
          pluginId: pluginId,
          providerId: shelf.id ?? 'shelf:$pluginId:nav:$i',
          providerName: providerName,
          title: shelf.title,
          subtitle: shelf.subtitle,
          items: [
            for (final item in shelf.items)
              HostCatalogItem(
                pluginId: item.pluginId,
                providerId: item.providerId,
                providerName: providerName,
                title: item.title,
                kind: switch (item.kind) {
                  'album' => HostCatalogItemKind.album,
                  'artist' => HostCatalogItemKind.artist,
                  'playlist' => HostCatalogItemKind.playlist,
                  _ => HostCatalogItemKind.track,
                },
                subtitle: item.subtitle,
                artworkAsset: item.artworkAsset,
                explicit: item.explicit ?? false,
              ),
          ],
          buttons: [
            for (final button in shelf.buttons)
              HostCatalogNavButton(
                label: button.label,
                colorArgb: button.colorArgb,
                browseId: button.browseId,
                params: button.params,
              ),
          ],
        ),
    ];
  }

  /// Whether [e] means "this plugin or dylib does not support wire 1.2":
  /// the optional `vcp_catalog_*` symbol is missing from the loaded library
  /// (`unsupported`), or the plugin answered `unsupported_format` at the
  /// negotiated wire version.
  static bool _isUnsupportedV12(ProviderHostException e) =>
      e.code == ProviderHostException.unsupported || e.errorCode == 'unsupported_format';

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HomeItemKind.album);

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HomeItemKind.artist);

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HomeItemKind.playlist);

  Future<HostCatalogDetail?> _loadDetail(
    String pluginId,
    String providerId,
    HomeItemKind kind,
  ) async {
    final remote = await _host._fetchCatalogDetailAsync(pluginId, providerId, kind);
    if (remote != null) return remote;
    final matching = _host._catalog.values
        .where(
          (m) => m.albumId == providerId || m.artistId == providerId || m.providerId == providerId,
        )
        .toList();
    if (matching.isEmpty) return null;
    final first = matching.first;
    return HostCatalogDetail(
      pluginId: pluginId,
      providerId: providerId,
      providerName: pluginId,
      title: first.album,
      subtitle: first.artist,
      artworkAsset: first.artworkAsset,
      tracks: [
        for (final m in matching)
          HostCatalogItem(
            pluginId: m.pluginId ?? pluginId,
            providerId: m.providerId ?? m.id,
            providerName: pluginId,
            title: m.title,
            subtitle: m.artist,
            artworkAsset: m.artworkAsset,
            explicit: m.explicit,
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// BloodPlayerActionsGateway (implements PlayerActionsGateway)
// -----------------------------------------------------------------------------

final class _BloodPlayerActionsGateway implements PlayerActionsGateway {
  _BloodPlayerActionsGateway(this._host);

  final BloodCoreHost _host;
  Map<String, String> _rawVersions = const <String, String>{};

  @override
  Future<List<PlayerPlaylistSummary>> listPlaylists() async {
    final dir = await _host._playbackApi.playlists(_host._libraryRevision, 0, 200);
    if (dir == null || dir.problem != null) {
      throw StateError('Failed to list Blood playlists: ${dir?.problem}');
    }
    final nextVersions = <String, String>{};
    final result = <PlayerPlaylistSummary>[];
    for (final item in dir.items) {
      nextVersions[item.id] = item.version;
      result.add(
        PlayerPlaylistSummary(
          id: item.id,
          name: item.title,
          trackCount: item.count,
          version: int.tryParse(item.version) ?? 0,
          artworkAsset: item.artworkAsset,
        ),
      );
    }
    _rawVersions = nextVersions;
    return List<PlayerPlaylistSummary>.unmodifiable(result);
  }

  @override
  Future<bool> appendToPlaylist({
    required String playlistId,
    required int version,
    required String trackId,
  }) async {
    Future<PlaylistResult?> attempt() async {
      var rawVersion = _rawVersions[playlistId];
      if (rawVersion == null) {
        await listPlaylists();
        rawVersion = _rawVersions[playlistId];
      }
      if (rawVersion == null) return null;
      return _host._playbackApi.editPlaylist(
        _host._libraryRevision,
        PlaylistEdit(
          action: PlaylistAction.append,
          id: playlistId,
          version: rawVersion,
          trackId: trackId,
        ),
      );
    }

    var res = await attempt();
    if (res == null || res.stale) {
      try {
        await listPlaylists();
      } catch (_) {
        return false;
      }
      res = await attempt();
    }
    return res != null && !res.stale && res.problem == null;
  }

  @override
  Future<PlayerDownloadState> readDownloadState(String mediaId) async {
    try {
      final trackId = _host._canonicalTrackId(mediaId);
      await _host._ensureDownloadsLoaded();
      final record = _host._downloadStateRecordForTrack(trackId);
      if (record == null) return PlayerDownloadState.none;
      return _host._playerDownloadStateForRecord(record);
    } catch (_) {
      return PlayerDownloadState.none;
    }
  }

  @override
  Future<PlayerDownloadState> startDownload(String mediaId) async {
    try {
      final trackId = _host._canonicalTrackId(mediaId);
      final ok = await _host.startTrackDownload(trackId);
      if (!ok) {
        return const PlayerDownloadState(phase: PlayerDownloadPhase.failed);
      }
      final record = _host._downloadStateRecordForTrack(trackId);
      if (record == null) {
        return const PlayerDownloadState(phase: PlayerDownloadPhase.queued);
      }
      return _host._playerDownloadStateForRecord(record);
    } catch (_) {
      return const PlayerDownloadState(phase: PlayerDownloadPhase.failed);
    }
  }

  @override
  Future<PlayerDownloadState> cancelDownload(String downloadId, int version) async {
    try {
      await _host._ensureDownloadsLoaded();
      final record = _host._downloadsByJobId[downloadId];
      if (record == null) return PlayerDownloadState.none;
      if (int.tryParse(record.attempt) != version) {
        // Stale version: report the current state instead of acting on it.
        return _host._playerDownloadStateForRecord(record);
      }
      await _host.cancelTrackDownload(downloadId, record.attempt);
      final current = _host._downloadsByJobId[downloadId];
      if (current == null) return PlayerDownloadState.none;
      return _host._playerDownloadStateForRecord(current);
    } catch (_) {
      return PlayerDownloadState.none;
    }
  }

  @override
  Future<PlayerDownloadState> removeOfflineCopy(String downloadId, int version) async {
    try {
      await _host._ensureDownloadsLoaded();
      final record = _host._downloadsByJobId[downloadId];
      if (record == null) return PlayerDownloadState.none;
      if (int.tryParse(record.attempt) != version) {
        // Stale version: report the current state instead of acting on it.
        return _host._playerDownloadStateForRecord(record);
      }
      await _host.removeTrackDownload(downloadId, record.attempt);
      final current = _host._downloadsByJobId[downloadId];
      if (current == null) return PlayerDownloadState.none;
      return _host._playerDownloadStateForRecord(current);
    } catch (_) {
      return PlayerDownloadState.none;
    }
  }
}
