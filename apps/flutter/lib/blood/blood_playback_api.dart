part of 'blood_host.dart';

// -----------------------------------------------------------------------------
// BloodPlaybackApi (implements PlaybackApi)
// -----------------------------------------------------------------------------

final class _BloodPlaybackApi implements PlaybackApi {
  _BloodPlaybackApi(this._host);

  final BloodCoreHost _host;

  @override
  // ignore: non_constant_identifier_names
  BinaryMessenger? get pigeonVar_binaryMessenger => null;

  @override
  // ignore: non_constant_identifier_names
  String get pigeonVar_messageChannelSuffix => '';

  @override
  Future<PlaybackProblem?> send(PlaybackCommand command) => _host._handlePlaybackCommand(command);

  @override
  Future<PlaybackProblem?> sendQueue(QueueCommand command) => _host._handleQueueCommand(command);

  @override
  Future<QueueSnapshot?> queueSnapshot(int queueRevision, int libraryRevision) {
    return _host._serialized(() async {
      if (queueRevision != _host._queueRevision || libraryRevision != _host._libraryRevision) {
        return null;
      }
      try {
        await _host._refreshQueueFromHost();
        final entries = <QueueEntry>[];
        int? currentIndex;
        int? currentEntryId;
        for (var i = 0; i < _host._queueRows.length; i++) {
          final row = _host._queueRows[i];
          final entryId = _host._intIdForLoad(row.entry);
          entries.add(QueueEntry(entryId: entryId, track: _host._buildTrack(row.trackId)));
          if (_host._selectedEntry == row.entry) {
            currentIndex = i;
            currentEntryId = entryId;
          }
        }
        return QueueSnapshot(
          entries: entries,
          currentIndex: currentIndex,
          currentEntryId: currentEntryId,
          version: _host._queueRevision,
        );
      } catch (error) {
        return QueueSnapshot(
          entries: const <QueueEntry>[],
          version: _host._queueRevision,
          problem: BloodCoreHost._mapProblem(error),
        );
      }
    });
  }

  @override
  Future<MusicPage?> musicPage(int revision, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      try {
        await _host._refreshSavedLibraryFromHost();
        final allIds = _host._effectiveLibraryTrackIds();
        final start = offset.clamp(0, allIds.length);
        final end = limit <= 0 ? start : (start + limit).clamp(start, allIds.length);
        final tracks = [for (var i = start; i < end; i++) _host._buildTrack(allIds[i])];
        final likedCount = allIds.where(_host._favoriteTrackIds.contains).length;
        final albums = {for (final id in allIds) _host.metaForTrackId(id).albumId};
        final artists = {for (final id in allIds) _host.metaForTrackId(id).artistId};
        return MusicPage(
          tracks: tracks,
          overview: MusicOverview(
            savedTracks: allIds.length,
            likedTracks: likedCount,
            hasHistory: _host._history.isNotEmpty,
            hasAlbums: albums.isNotEmpty,
            hasArtists: artists.isNotEmpty,
          ),
        );
      } catch (error) {
        return MusicPage(tracks: const <Track>[], problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<MusicPage?> listeningPage(
    int revision,
    int offset,
    int limit,
    ListeningView view,
    String? excluded,
  ) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final source = <Track>[];
      if (view == ListeningView.history || view == ListeningView.shuffleHistory) {
        for (var i = 0; i < _host._history.length; i++) {
          final item = _host._history[i];
          if (excluded != null && item.trackId == excluded) continue;
          source.add(
            _host._buildTrack(
              item.trackId,
              listening: ListeningInfo(
                occurrence: i,
                startedAtMs: item.startedAtMs,
                plays: _host._playCounts[item.trackId] ?? 1,
              ),
            ),
          );
        }
      } else {
        final ranked = _host._playCounts.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        for (final entry in ranked) {
          if (excluded != null && entry.key == excluded) continue;
          source.add(_host._buildTrack(entry.key, listening: ListeningInfo(plays: entry.value)));
        }
      }
      final start = offset.clamp(0, source.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, source.length);
      return MusicPage(tracks: source.sublist(start, end));
    });
  }

  @override
  Future<DirectoryPage?> directoryPage(
    int revision,
    bool artists,
    bool favoritesOnly,
    int offset,
    int limit,
  ) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final destinations = _buildDestinations(artists: artists, favoritesOnly: favoritesOnly);
      final buckets = artists
          ? ({for (final d in destinations) BloodCoreHost._artistBucket(d.title)}.toList()..sort())
          : null;
      final start = offset.clamp(0, destinations.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, destinations.length);
      return DirectoryPage(items: destinations.sublist(start, end), artistIndex: buckets);
    });
  }

  @override
  Future<DirectoryPage?> artistPage(
    int revision,
    String bucket,
    bool favoritesOnly,
    int offset,
    int limit,
  ) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final destinations = _buildDestinations(
        artists: true,
        favoritesOnly: favoritesOnly,
      ).where((d) => BloodCoreHost._artistBucket(d.title) == bucket.toUpperCase()).toList();
      final start = offset.clamp(0, destinations.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, destinations.length);
      return DirectoryPage(items: destinations.sublist(start, end));
    });
  }

  List<MusicDestination> _buildDestinations({required bool artists, required bool favoritesOnly}) {
    final ids = _host._effectiveLibraryTrackIds();
    final map = <String, MusicDestination>{};
    for (final id in ids) {
      final meta = _host.metaForTrackId(id);
      final destId = artists ? meta.artistId : meta.albumId;
      if (map.containsKey(destId)) continue;
      final liked = _host._destinationFavorites[destId] ?? false;
      if (favoritesOnly && !liked) continue;
      map[destId] = MusicDestination(
        id: destId,
        title: artists ? meta.artist : meta.album,
        artist: artists,
        liked: liked,
        subtitle: artists ? null : meta.artist,
        artworkAsset: meta.artworkAsset,
      );
    }
    final list = map.values.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return list;
  }

  List<BloodTrackMeta> _tracksForParent(String parentId) {
    final ids = _host._effectiveLibraryTrackIds();
    final matched = <BloodTrackMeta>[];
    for (final id in ids) {
      final meta = _host.metaForTrackId(id);
      if (meta.albumId == parentId || meta.artistId == parentId) {
        matched.add(meta);
      }
    }
    matched.sort((a, b) {
      final d = a.discNumber.compareTo(b.discNumber);
      if (d != 0) return d;
      return a.trackNumber.compareTo(b.trackNumber);
    });
    return matched;
  }

  @override
  Future<MusicPage?> detailPage(int revision, String parentId, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final matched = _tracksForParent(parentId);
      final discs = ({for (final m in matched) m.discNumber}.toList()..sort());
      final start = offset.clamp(0, matched.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, matched.length);
      return MusicPage(
        tracks: [
          for (var i = start; i < end; i++) _host._buildTrack(matched[i].id, parentId: parentId),
        ],
        discs: discs.length > 1 ? discs : null,
      );
    });
  }

  @override
  Future<MusicPage?> discPage(int revision, String parentId, int disc, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final matched = _tracksForParent(parentId).where((m) => m.discNumber == disc).toList();
      final start = offset.clamp(0, matched.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, matched.length);
      return MusicPage(
        tracks: [
          for (var i = start; i < end; i++) _host._buildTrack(matched[i].id, parentId: parentId),
        ],
      );
    });
  }

  @override
  Future<MusicPage?> shuffleDetail(int revision, String parentId, String? excluded) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final matched = _tracksForParent(parentId)
          .where((m) => excluded == null || m.id != excluded)
          .toList();
      return MusicPage(
        tracks: [for (final m in matched) _host._buildTrack(m.id, parentId: parentId)],
      );
    });
  }

  @override
  Future<MusicPage?> shuffleDisc(int revision, String parentId, int disc, String? excluded) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      final matched = _tracksForParent(parentId)
          .where((m) => m.discNumber == disc && (excluded == null || m.id != excluded))
          .toList();
      return MusicPage(
        tracks: [for (final m in matched) _host._buildTrack(m.id, parentId: parentId)],
      );
    });
  }

  @override
  Future<PlaybackProblem?> favoriteDestination(int revision, String id, bool liked) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return PlaybackProblem.failed;
      _host._destinationFavorites[id] = liked;
      if (id.startsWith('album:')) {
        final numeric = BloodCoreHost.deriveTrackId('album', id);
        try {
          await _host._withReattach(
            () => _host._client.setFavorite(ItemRef('album', numeric), liked),
          );
        } catch (_) {
          // Keep destination favorite resilient even if album item is local-only.
        }
      }
      _host._libraryRevision++;
      _host._publishPlayerSnapshot();
      return null;
    });
  }

  @override
  Future<PlaylistDirectory?> playlists(int revision, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      try {
        final list = await _host._withReattach(() => _host._client.playlistListPaged());
        final all = list.playlists;
        final start = offset.clamp(0, all.length);
        final end = limit <= 0 ? start : (start + limit).clamp(start, all.length);
        return PlaylistDirectory(
          items: [
            for (var i = start; i < end; i++)
              MusicPlaylist(
                id: all[i].id,
                title: all[i].name,
                version: all[i].revision,
                count: int.tryParse(all[i].count) ?? 0,
              ),
          ],
        );
      } catch (error) {
        return PlaylistDirectory(
          items: const <MusicPlaylist>[],
          problem: BloodCoreHost._mapProblem(error),
        );
      }
    });
  }

  @override
  Future<PlaylistPage?> playlistPage(int revision, String id, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      try {
        final list = await _host._withReattach(() => _host._client.playlistListPaged());
        PlaylistSummary? summary;
        for (final p in list.playlists) {
          if (p.id == id) {
            summary = p;
            break;
          }
        }
        if (summary == null) {
          return PlaylistPage(tracks: const <Track>[], problem: PlaybackProblem.unavailable);
        }
        final page = await _host._withReattach(
          () => _host._client.playlistPage(
            playlist: summary!.id,
            revision: summary.revision,
            start: '${offset < 0 ? 0 : offset}',
            limit: '${limit <= 0 ? 50 : limit}',
          ),
        );
        return PlaylistPage(
          playlist: MusicPlaylist(
            id: summary.id,
            title: summary.name,
            version: summary.revision,
            count: int.tryParse(summary.count) ?? page.rows.length,
          ),
          tracks: [
            for (final row in page.rows) _host._buildTrack(row.trackId, playlistId: summary.id),
          ],
        );
      } catch (error) {
        return PlaylistPage(tracks: const <Track>[], problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<MusicPage?> playlistCandidates(int revision, int offset, int limit) =>
      musicPage(revision, offset, limit);

  @override
  Future<MusicPage?> shufflePlaylist(int revision, String id, String? excluded) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      try {
        final list = await _host._withReattach(() => _host._client.playlistListPaged());
        PlaylistSummary? summary;
        for (final p in list.playlists) {
          if (p.id == id) {
            summary = p;
            break;
          }
        }
        if (summary == null) {
          return MusicPage(tracks: const <Track>[], problem: PlaybackProblem.unavailable);
        }
        final page = await _host._withReattach(
          () => _host._client.playlistPage(
            playlist: summary!.id,
            revision: summary.revision,
            start: '0',
            limit: '500',
          ),
        );
        return MusicPage(
          tracks: [
            for (final row in page.rows)
              if (excluded == null || row.trackId != excluded)
                _host._buildTrack(row.trackId, playlistId: summary.id),
          ],
        );
      } catch (error) {
        return MusicPage(tracks: const <Track>[], problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<PlaylistResult?> editPlaylist(int revision, PlaylistEdit edit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) {
        return PlaylistResult(stale: true);
      }
      try {
        switch (edit.action) {
          case PlaylistAction.create:
            final created = await _host._withReattach(
              () => _host._client.createPlaylist(edit.title ?? ''),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: created.playlist);
          case PlaylistAction.rename:
            final id = edit.id;
            final version = edit.version;
            final title = edit.title;
            if (id == null || version == null || title == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            await _host._withReattach(
              () => _host._client.renamePlaylist(playlist: id, name: title, revision: version),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: id);
          case PlaylistAction.append:
            final id = edit.id;
            final version = edit.version;
            final trackId = edit.trackId;
            if (id == null || version == null || trackId == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            await _host._withReattach(
              () => _host._client.addPlaylistTrack(
                playlist: id,
                trackId: _host._canonicalTrackId(trackId),
                revision: version,
              ),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: id);
          case PlaylistAction.remove:
            final id = edit.id;
            final version = edit.version;
            final position = edit.position;
            if (id == null || version == null || position == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            final page = await _host._withReattach(
              () => _host._client.playlistPage(
                playlist: id,
                revision: version,
                start: '0',
                limit: '500',
              ),
            );
            if (position < 0 || position >= page.rows.length) {
              return PlaylistResult(stale: true);
            }
            await _host._withReattach(
              () => _host._client.removePlaylistEntry(
                playlist: id,
                entry: page.rows[position].entry,
                revision: version,
              ),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: id);
          case PlaylistAction.move:
            final id = edit.id;
            final version = edit.version;
            final position = edit.position;
            final target = edit.target;
            if (id == null || version == null || position == null || target == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            final page = await _host._withReattach(
              () => _host._client.playlistPage(
                playlist: id,
                revision: version,
                start: '0',
                limit: '500',
              ),
            );
            if (position < 0 || position >= page.rows.length) {
              return PlaylistResult(stale: true);
            }
            final moving = page.rows[position].entry;
            final remaining = [
              for (var i = 0; i < page.rows.length; i++)
                if (i != position) page.rows[i].entry,
            ];
            final clampedTarget = target.clamp(0, remaining.length);
            final before = clampedTarget < remaining.length ? remaining[clampedTarget] : null;
            await _host._withReattach(
              () => _host._client.movePlaylistEntry(
                playlist: id,
                entry: moving,
                before: before,
                revision: version,
              ),
            );
            _host._libraryRevision++;
            _host._publishPlayerSnapshot();
            return PlaylistResult(stale: false, id: id);
          case PlaylistAction.delete:
            final id = edit.id;
            final version = edit.version;
            if (id == null || version == null) {
              return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
            }
            // Verify revision freshness before surfacing unavailable for Blood API v1.
            await _host._withReattach(
              () => _host._client.playlistPage(
                playlist: id,
                revision: version,
                start: '0',
                limit: '1',
              ),
            );
            return PlaylistResult(stale: false, problem: PlaybackProblem.unavailable);
        }
      } on BridgeRefusedException catch (error) {
        if (error.refusal == 'stale_revision' || error.refusal == 'missing_playlist') {
          return PlaylistResult(stale: true);
        }
        return PlaylistResult(stale: false, problem: PlaybackProblem.failed);
      } catch (error) {
        return PlaylistResult(stale: false, problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  // Keep the host boundary aligned with core/lrc.blood. Reject an oversized
  // variant independently so a valid plain fallback can still be displayed.
  static String? _boundedLyrics(String? text) {
    const maxBytes = 256 * 1024;
    if (text == null || text.length > maxBytes || text.trim().isEmpty) return null;
    if (utf8.encode(text).length > maxBytes) return null;
    if (const LineSplitter().convert(text).length > 4096) return null;
    return text;
  }

  @override
  Future<LyricsResult?> fetchLyrics(String mediaId) {
    return _host._serialized(() async {
      final providers = _host._providers;
      if (providers == null) {
        return LyricsResult(status: LyricsStatus.unavailable);
      }
      final status = providers.status();
      final lrclib = status.pluginById(ProviderHost.lrclibPluginId);
      if (lrclib == null || !lrclib.active) {
        return LyricsResult(status: LyricsStatus.unavailable);
      }
      final meta = _host.metaForTrackId(_host._canonicalTrackId(mediaId));
      try {
        final result = providers.lyrics(
          ProviderHost.lrclibPluginId,
          title: meta.title,
          artist: meta.artist,
          album: meta.album,
          durationMs: meta.durationMs,
        );
        if (result.instrumental) {
          return LyricsResult(status: LyricsStatus.instrumental);
        }
        final plain = _boundedLyrics(result.plainLyrics);
        final synced = _boundedLyrics(result.syncedLyrics);
        if (plain == null && synced == null) {
          return LyricsResult(status: LyricsStatus.unavailable);
        }
        // Project the bounded provider text through the Blood core when it
        // belongs to the active music load. The core re-validates the text,
        // fences it by load and owns the parsed timeline; without an active
        // matching load there is nothing to project into and the bounded
        // provider text is returned directly.
        final active = _host._activeLoad;
        final activeTrack = _host._currentTrackId;
        if (active != null &&
            activeTrack != null &&
            activeTrack == _host._canonicalTrackId(mediaId)) {
          try {
            if (synced != null) {
              final accepted = await _host._withReattach(
                () => _host._client.projectLyrics(active, synced, synced: true),
              );
              if (accepted) {
                return LyricsResult(status: LyricsStatus.text, plain: plain, synced: synced);
              }
            }
            if (plain != null) {
              final accepted = await _host._withReattach(
                () => _host._client.projectLyrics(active, plain, synced: false),
              );
              if (accepted) {
                return LyricsResult(status: LyricsStatus.text, plain: plain);
              }
            }
            return LyricsResult(status: LyricsStatus.unavailable);
          } on BridgeRefusedException catch (error) {
            if (error.refusal == 'stale_load' ||
                error.refusal == 'stale_request' ||
                error.refusal == 'lyrics_too_large') {
              return LyricsResult(status: LyricsStatus.unavailable);
            }
            debugPrint('[BloodLyrics] lyrics.project refused: ${error.refusal}');
            return LyricsResult(status: LyricsStatus.failed);
          } catch (error) {
            debugPrint(
              '[BloodLyrics] lyrics.project error: '
              '${BloodCoreHost._sanitizeEngineError(error.toString())}',
            );
            return LyricsResult(status: LyricsStatus.failed);
          }
        }
        return LyricsResult(status: LyricsStatus.text, plain: plain, synced: synced);
      } on ProviderHostException catch (error) {
        // Surface typed error detail in diagnostics; never flatten rate_limited
        // + retryAfterMs into a generic failure silently.
        BloodCoreHost._logProviderErrorDetail('fetchLyrics', error.operation, error);
        if (error.code == ProviderHostException.offline) {
          return LyricsResult(status: LyricsStatus.offline);
        }
        if (error.errorCode == 'no_match') {
          return LyricsResult(status: LyricsStatus.unavailable);
        }
        if (error.isRateLimited || error.isCoolingDown) {
          return LyricsResult(status: LyricsStatus.failed);
        }
        if (error.isNotActive ||
            error.isRevoked ||
            error.code == ProviderHostException.policyDenied ||
            error.code == ProviderHostException.unsupported) {
          return LyricsResult(status: LyricsStatus.unavailable);
        }
        return LyricsResult(status: LyricsStatus.failed);
      } catch (e) {
        debugPrint('[BloodLyrics] fetchLyrics unexpected error: $e');
        return LyricsResult(status: LyricsStatus.failed);
      }
    });
  }

  @override
  Future<AppSettingsResult?> appSettings() {
    return _host._serialized(() async {
      try {
        final snapshot = await _host._withReattach(() => _host._client.getSettings());
        _host._settingsSnapshot = snapshot;
        return AppSettingsResult(
          settings: AppSettings(
            theme: BloodCoreHost._themeFromWire(snapshot.theme),
            language: BloodCoreHost._languageFromWire(snapshot.language),
          ),
        );
      } catch (error) {
        return AppSettingsResult(problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<AppSettingsResult?> updateAppSettings(AppSettings settings) {
    return _host._serialized(() async {
      try {
        final wireTheme = BloodCoreHost._themeToWire(settings.theme);
        final wireLang = BloodCoreHost._languageToWire(settings.language);
        final result = await _host._withReattach(
          () => _host._client.setSettings(theme: wireTheme, language: wireLang),
        );
        final SettingsSnapshot effective =
            result.settings ?? await _host._withReattach(() => _host._client.getSettings());
        _host._settingsSnapshot = effective;
        return AppSettingsResult(
          settings: AppSettings(
            theme: BloodCoreHost._themeFromWire(effective.theme),
            language: BloodCoreHost._languageFromWire(effective.language),
          ),
        );
      } catch (error) {
        return AppSettingsResult(problem: BloodCoreHost._mapProblem(error));
      }
    });
  }

  @override
  Future<FolderPage?> localFolders(int revision, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      await _host._ensureLocalAudioLoaded();
      await _host._ensureLocalFoldersLoaded();
      final published = await _host._publishedLocalAudioRecords();
      if (revision != _host._libraryRevision) return null;
      final publishedByFileId = <String, _LocalAudioRecord>{
        for (final record in published) record.fileId: record,
      };
      final rows = <_LocalFolderRecord>[
        for (final folderId in _host._localFolderOrder) ?_host._localFoldersById[folderId],
      ];
      rows.sort((a, b) {
        final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        return byTitle != 0 ? byTitle : a.folderId.compareTo(b.folderId);
      });
      final start = offset.clamp(0, rows.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, rows.length);
      return FolderPage(
        items: [
          for (var i = start; i < end; i++)
            () {
              final row = rows[i];
              final members = row.fileIds.toSet();
              final count = members.where(publishedByFileId.containsKey).length;
              return LocalFolder(
                id: row.folderId,
                title: row.title,
                count: count,
                revoked: row.revoked,
                failed: row.failed,
              );
            }(),
        ],
      );
    });
  }

  @override
  Future<MusicPage?> localTracks(int revision, String? folderId, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      await _host._ensureLocalAudioLoaded();
      await _host._ensureLocalFoldersLoaded();
      final published = await _host._publishedLocalAudioRecords();
      if (revision != _host._libraryRevision) return null;
      final byFileId = <String, _LocalAudioRecord>{
        for (final record in published) record.fileId: record,
      };
      final activeMembers = <String>{
        for (final row in _host._localFoldersById.values) ...row.fileIds,
      };
      final selected = <_LocalAudioRecord>[];
      if (folderId != null) {
        final row = _host._localFoldersById[folderId];
        if (row == null) return MusicPage(tracks: const <Track>[]);
        final seen = <String>{};
        for (final fileId in row.fileIds) {
          if (!seen.add(fileId)) continue;
          final record = byFileId[fileId];
          if (record != null) selected.add(record);
        }
      } else {
        // Individual picks and copies orphaned by stopFolder share this page;
        // members of every still-tracked folder stay in their folder page.
        for (final record in published) {
          if (!activeMembers.contains(record.fileId)) selected.add(record);
        }
      }
      // Match the legacy local-track listing: case-insensitive title, exact
      // title, case-insensitive artist, exact artist, then canonical track ID.
      // Membership and catalog insertion order never leak into page walks.
      selected.sort((a, b) {
        final aMeta = _host.metaForTrackId(a.trackId);
        final bMeta = _host.metaForTrackId(b.trackId);
        var comparison = aMeta.title.toLowerCase().compareTo(bMeta.title.toLowerCase());
        if (comparison != 0) return comparison;
        comparison = aMeta.title.compareTo(bMeta.title);
        if (comparison != 0) return comparison;
        comparison = aMeta.artist.toLowerCase().compareTo(bMeta.artist.toLowerCase());
        if (comparison != 0) return comparison;
        comparison = aMeta.artist.compareTo(bMeta.artist);
        if (comparison != 0) return comparison;
        return a.trackId.compareTo(b.trackId);
      });
      final start = offset.clamp(0, selected.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, selected.length);
      return MusicPage(
        tracks: [
          for (var i = start; i < end; i++)
            _host._buildTrack(selected[i].trackId, localOrigin: folderId ?? ''),
        ],
      );
    });
  }

  @override
  Future<OfflinePage?> offlinePage(int revision, bool transfers, int offset, int limit) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return null;
      await _host._ensureDownloadsLoaded();
      if (revision != _host._libraryRevision) return null;
      final records = _host._downloadRecordsForOfflinePage(transfers);
      final start = offset.clamp(0, records.length);
      final end = limit <= 0 ? start : (start + limit).clamp(start, records.length);
      return OfflinePage(items: [for (var i = start; i < end; i++) _buildOfflineEntry(records[i])]);
    });
  }

  /// Maps one durable catalog record onto a Pigeon [OfflineEntry].
  ///
  /// `id` is the jobId, `version` the attempt serial string, and the item
  /// track carries `downloadId: jobId` so the Downloads flow stamps it as the
  /// exclusive playback origin on playable copies. Phases map to statuses:
  /// active/verifying → downloading, paused → queued, published → completed,
  /// failed/revoked → failed, cancelled → cancelled.
  ///
  /// A native 429 rate-limited pause is already stored as `failed` by the
  /// host (the Pigeon action set has no resume), so these rows surface with
  /// `canRetry: true` and the user-driven retry restarts the transfer.
  OfflineEntry _buildOfflineEntry(_DownloadRecord record) {
    final status = switch (record.phase) {
      'active' || 'verifying' => OfflineStatus.downloading,
      'paused' => OfflineStatus.queued,
      'published' => OfflineStatus.completed,
      'cancelled' => OfflineStatus.cancelled,
      _ => OfflineStatus.failed,
    };
    final published = record.phase == 'published';
    final downloadedBytes = int.tryParse(record.bytes) ?? 0;
    final totalBytes = record.totalBytes == null ? null : int.tryParse(record.totalBytes!);
    final unfinished =
        record.phase == 'active' || record.phase == 'paused' || record.phase == 'verifying';
    final dead =
        record.phase == 'failed' || record.phase == 'cancelled' || record.phase == 'revoked';
    return OfflineEntry(
      id: record.jobId,
      version: record.attempt,
      item: _host._buildTrack(record.trackId, downloadId: record.jobId),
      universe: OfflineUniverse.music,
      status: status,
      downloadedBytes: downloadedBytes,
      totalBytes: totalBytes,
      reclaimableBytes: published ? downloadedBytes : 0,
      playable: published,
      canCancel: unfinished,
      canRetry: dead,
      canRemove: published || dead,
    );
  }

  @override
  Future<PlaybackProblem?> manageDownload(
    int revision,
    String id,
    String version,
    OfflineAction action,
  ) {
    return _host._serialized(() async {
      if (revision != _host._libraryRevision) return PlaybackProblem.failed;
      try {
        final ok = await _host._manageDownloadAction(id, version, action);
        return ok ? null : PlaybackProblem.failed;
      } catch (error) {
        debugPrint('[BloodHost] manageDownload failed: $error');
        return PlaybackProblem.failed;
      }
    });
  }
}
