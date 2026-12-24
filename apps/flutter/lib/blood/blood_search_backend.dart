part of 'blood_host.dart';

// -----------------------------------------------------------------------------
// BloodSearchBackend (implements SearchBackend)
// -----------------------------------------------------------------------------

final class _BloodSearchBackend implements SearchBackend {
  _BloodSearchBackend(this._host);

  final BloodCoreHost _host;
  int _searchEpoch = 0;

  @override
  Future<void> cancelSearch() async {
    _searchEpoch++;
  }

  @override
  Future<SearchResponse> searchLocal(String query, SearchUniverse universe, SearchKind kind) async {
    final epoch = ++_searchEpoch;
    final trimmed = query.trim();
    if (trimmed.isEmpty || universe != SearchUniverse.music) {
      return SearchResponse(query: query);
    }
    final hits = await _matchLocal(trimmed, kind);
    if (epoch != _searchEpoch) return SearchResponse(query: query);
    return SearchResponse(query: query, localHits: hits);
  }

  @override
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  ) async {
    final epoch = ++_searchEpoch;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return SearchResponse(query: query);

    final localHits = universe == SearchUniverse.music
        ? await _matchLocal(trimmed, kind)
        : const <SearchHitItem>[];
    final remoteHits = <SearchHitItem>[];
    final lyricMatches = <SearchLyricMatch>[];
    final failedProviders = <String>[];
    final kindGapProviders = <String>[];

    final providers = _host._providers;
    if (universe == SearchUniverse.music && providers != null) {
      final status = providers.status();
      if (kind != SearchKind.lyrics) {
        final searchKind = _toProviderKind(kind);
        for (final plugin in status.plugins) {
          if (epoch != _searchEpoch) return SearchResponse(query: query);
          if (!plugin.active || !plugin.capabilities.contains('search')) continue;
          try {
            final res = providers.search(
              plugin.id,
              query: trimmed,
              kind: searchKind,
              limit: 20,
              universe: 'music',
            );
            for (final item in res.items) {
              final mappedKind = _fromProviderKind(item.kind);
              if (kind != SearchKind.all && kind != SearchKind.lyrics && mappedKind != kind) {
                continue;
              }
              final key = '${item.pluginId}/${item.providerId}';
              _host._remoteSearchItems[key] = item;
              final trackId = BloodCoreHost.deriveTrackId(item.pluginId, item.providerId);
              final artistLine = item.artists.isEmpty ? plugin.name : item.artists.join(', ');
              final albumTitle = item.album ?? item.title;
              _host.registerTrackMeta(
                BloodTrackMeta(
                  id: trackId,
                  title: item.title,
                  artist: artistLine,
                  album: albumTitle,
                  albumId: 'album:${BloodCoreHost.deriveTrackId(item.pluginId, albumTitle)}',
                  artistId: 'artist:${BloodCoreHost.deriveTrackId(item.pluginId, artistLine)}',
                  durationMs: item.durationMs ?? 210000,
                  artworkAsset: item.artworkAsset,
                  pluginId: item.pluginId,
                  providerId: item.providerId,
                ),
              );
              remoteHits.add(
                SearchHitItem(
                  id: trackId,
                  providerId: item.providerId,
                  pluginId: item.pluginId,
                  providerName: plugin.name,
                  kind: mappedKind,
                  title: item.title,
                  subtitle: artistLine,
                  artists: artistLine,
                  album: item.album ?? '',
                  durationMs: item.durationMs,
                  artworkAsset: item.artworkAsset,
                  isLocal: false,
                ),
              );
            }
          } on ProviderHostException catch (e) {
            // Treat unsupported non-track scopes as a capability gap, not a provider
            // outage, but surface the gap so an empty kind screen explains itself
            // instead of silently showing nothing.
            final isKindGap =
                e.code == ProviderHostException.unsupported &&
                searchKind != null &&
                searchKind != 'tracks';
            if (isKindGap) {
              kindGapProviders.add(plugin.name);
            } else {
              failedProviders.add(plugin.name);
              BloodCoreHost._logProviderErrorDetail('search', plugin.id, e);
            }
          } catch (e) {
            failedProviders.add(plugin.name);
            debugPrint('[BloodSearch] provider ${plugin.id} search unexpected error: $e');
          }
        }
      }

      // --- Lyrics kind: dedicated lyricsSearch ABI with graceful fallback ---
      if (kind == SearchKind.lyrics) {
        for (final plugin in status.plugins) {
          if (epoch != _searchEpoch) return SearchResponse(query: query);
          if (!plugin.active) continue;

          // Prefer `vcp_lyrics_search` (find tracks by lyric line) on every
          // active plugin — the native host rejects unsupported ones. Fall back
          // to legacy `vcp_lyrics` fetch ONLY when the symbol is missing from
          // an older dylib or the provider reports `unsupported_format`.
          var handled = false;
          try {
            final res = providers.lyricsSearch(
              plugin.id,
              lyricQuery: trimmed,
              limit: 20,
            );
            for (final candidate in res.candidates) {
              final artistLine = candidate.artists.isEmpty
                  ? plugin.name
                  : candidate.artists.join(', ');
              lyricMatches.add(
                SearchLyricMatch(
                  pluginId: plugin.id,
                  providerName: plugin.name,
                  providerId: candidate.providerId,
                  title: candidate.title,
                  artists: artistLine,
                  album: candidate.album ?? '',
                  durationMs: candidate.durationMs,
                ),
              );
            }
            handled = true;
          } on ProviderHostException catch (e) {
            final symbolMissing =
                e.code == ProviderHostException.unsupported &&
                e.operation == 'lyricsSearch';
            final unsupportedFormat = e.errorCode == 'unsupported_format';
            if (!symbolMissing && !unsupportedFormat) {
              // Real failure (rate_limited, offline, …): surface it, never
              // silently swallow into an empty result.
              if (!_isNoMatch(e)) {
                failedProviders.add(plugin.name);
              }
              BloodCoreHost._logProviderErrorDetail('lyricsSearch', plugin.id, e);
              continue;
            }
            BloodCoreHost._logProviderErrorDetail('lyricsSearch(fallback)', plugin.id, e);
            // Fall through to legacy lyrics() fetch below.
          } catch (e) {
            failedProviders.add(plugin.name);
            debugPrint('[BloodSearch] provider ${plugin.id} lyricsSearch unexpected: $e');
            continue;
          }
          if (handled) continue;

          // Fallback: legacy per-track lyrics fetch (older dylib or
          // unsupported_format from lyricsSearch).
          if (!plugin.capabilities.contains('lyrics')) continue;
          try {
            final res = providers.lyrics(
              plugin.id,
              title: trimmed,
              artist: trimmed,
            );
            if (!res.instrumental && (res.hasSyncedLyrics || res.hasPlainLyrics)) {
              lyricMatches.add(
                SearchLyricMatch(
                  pluginId: plugin.id,
                  providerName: plugin.name,
                  providerId: res.providerId,
                  title: res.trackName.isNotEmpty ? res.trackName : trimmed,
                  artists: res.artistName.isNotEmpty ? res.artistName : trimmed,
                  album: res.albumName ?? '',
                  durationMs: res.durationMs,
                ),
              );
            }
          } on ProviderHostException catch (e) {
            if (!_isNoMatch(e)) {
              failedProviders.add(plugin.name);
            }
            BloodCoreHost._logProviderErrorDetail('lyrics', plugin.id, e);
          } catch (e) {
            debugPrint('[BloodSearch] provider ${plugin.id} lyrics unexpected: $e');
          }
        }
      } else if (includeLyrics) {
        // --- Lyrics enrichment for non-lyrics kinds: legacy fetch only ---
        for (final plugin in status.plugins) {
          if (epoch != _searchEpoch) return SearchResponse(query: query);
          if (!plugin.active || !plugin.capabilities.contains('lyrics')) continue;
          try {
            final seed = remoteHits.isNotEmpty
                ? remoteHits.first
                : (localHits.isNotEmpty ? localHits.first : null);
            final lyricsTitle = seed?.title ?? trimmed;
            final lyricsArtist = seed != null && seed.artists.isNotEmpty ? seed.artists : trimmed;
            final res = providers.lyrics(
              plugin.id,
              title: lyricsTitle,
              artist: lyricsArtist,
              album: seed != null && seed.album.isNotEmpty ? seed.album : null,
              durationMs: seed?.durationMs,
            );
            if (!res.instrumental && (res.hasSyncedLyrics || res.hasPlainLyrics)) {
              lyricMatches.add(
                SearchLyricMatch(
                  pluginId: plugin.id,
                  providerName: plugin.name,
                  providerId: res.providerId,
                  title: res.trackName.isNotEmpty ? res.trackName : lyricsTitle,
                  artists: res.artistName.isNotEmpty ? res.artistName : lyricsArtist,
                  album: res.albumName ?? '',
                  durationMs: res.durationMs,
                ),
              );
            }
          } on ProviderHostException catch (e) {
            // Lyrics enrichment is optional; omit on no_match, but surface
            // rate_limited/offline so the user sees why results are missing.
            if (!_isNoMatch(e)) {
              failedProviders.add(plugin.name);
            }
            BloodCoreHost._logProviderErrorDetail('lyrics', plugin.id, e);
          } catch (e) {
            debugPrint('[BloodSearch] provider ${plugin.id} lyrics unexpected: $e');
          }
        }
      }
    }

    if (epoch != _searchEpoch) return SearchResponse(query: query);
    return SearchResponse(
      query: query,
      localHits: localHits,
      remoteHits: remoteHits,
      lyricMatches: lyricMatches,
      failedProviders: failedProviders,
      kindGapProviders: kindGapProviders,
    );
  }

  @override
  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit) {
    return _host._serialized(() async {
      try {
        final trackId = hit.pluginId.isNotEmpty && hit.providerId.isNotEmpty
            ? BloodCoreHost.deriveTrackId(hit.pluginId, hit.providerId)
            : _host._canonicalTrackId(hit.id);
        final artist = hit.artists.isNotEmpty
            ? hit.artists
            : (hit.subtitle.isNotEmpty ? hit.subtitle : 'Unknown Artist');
        final album = hit.album.isNotEmpty ? hit.album : hit.title;
        _host.registerTrackMeta(
          BloodTrackMeta(
            id: trackId,
            title: hit.title,
            artist: artist,
            album: album,
            albumId: 'album:${BloodCoreHost.deriveTrackId(hit.pluginId, album)}',
            artistId: 'artist:${BloodCoreHost.deriveTrackId(hit.pluginId, artist)}',
            durationMs: hit.durationMs ?? 210000,
            artworkAsset: hit.artworkAsset,
            explicit: hit.explicit,
            pluginId: hit.pluginId.isEmpty ? null : hit.pluginId,
            providerId: hit.providerId.isEmpty ? null : hit.providerId,
          ),
        );
        await _host._withReattach(() => _host._client.setSaved(ItemRef('track', trackId), true));
        await _host._refreshSavedLibraryFromHost();
        // Flush durably before returning so an immediate force-stop keeps the
        // saved track's metadata on disk.
        await _host._flushTrackMetaPersist();
        _host._libraryRevision++;
        _host._homeVersion++;
        _host._publishPlayerSnapshot();
        _host._emit(HomeChanged(version: _host._homeVersion));
        return SaveSearchHitResult(savedId: trackId);
      } on BridgeTransportException {
        return const SaveSearchHitResult(problem: SearchProblem.disconnected);
      } catch (_) {
        return const SaveSearchHitResult(problem: SearchProblem.storage);
      }
    });
  }

  Future<List<SearchHitItem>> _matchLocal(String query, SearchKind kind) async {
    final needle = query.toLowerCase();
    final hits = <SearchHitItem>[];
    final seenAlbums = <String>{};
    final seenArtists = <String>{};
    final ids = _host._effectiveLibraryTrackIds();

    for (final id in ids) {
      final meta = _host.metaForTrackId(id);
      if (kind == SearchKind.all || kind == SearchKind.tracks) {
        if (meta.title.toLowerCase().contains(needle) ||
            meta.artist.toLowerCase().contains(needle) ||
            meta.album.toLowerCase().contains(needle)) {
          hits.add(
            SearchHitItem(
              id: meta.id,
              providerId: '',
              pluginId: '',
              providerName: 'Library',
              kind: SearchKind.tracks,
              title: meta.title,
              subtitle: meta.artist,
              artists: meta.artist,
              album: meta.album,
              durationMs: meta.durationMs,
              artworkAsset: meta.artworkAsset,
              explicit: meta.explicit,
              isLocal: true,
            ),
          );
        }
      }
      if ((kind == SearchKind.all || kind == SearchKind.albums) &&
          seenAlbums.add(meta.albumId) &&
          (meta.album.toLowerCase().contains(needle) ||
              meta.artist.toLowerCase().contains(needle))) {
        hits.add(
          SearchHitItem(
            id: meta.albumId,
            providerId: '',
            pluginId: '',
            providerName: 'Library',
            kind: SearchKind.albums,
            title: meta.album,
            subtitle: meta.artist,
            artists: meta.artist,
            album: meta.album,
            artworkAsset: meta.artworkAsset,
            isLocal: true,
          ),
        );
      }
      if ((kind == SearchKind.all || kind == SearchKind.artists) &&
          seenArtists.add(meta.artistId) &&
          meta.artist.toLowerCase().contains(needle)) {
        hits.add(
          SearchHitItem(
            id: meta.artistId,
            providerId: '',
            pluginId: '',
            providerName: 'Library',
            kind: SearchKind.artists,
            title: meta.artist,
            artists: meta.artist,
            isLocal: true,
          ),
        );
      }
    }
    if (kind == SearchKind.all || kind == SearchKind.playlists) {
      try {
        final list = await _host._withReattach(() => _host._client.playlistList());
        for (final p in list.playlists) {
          if (p.name.toLowerCase().contains(needle)) {
            hits.add(
              SearchHitItem(
                id: p.id,
                providerId: '',
                pluginId: '',
                providerName: 'Library',
                kind: SearchKind.playlists,
                title: p.name,
                isLocal: true,
              ),
            );
          }
        }
      } catch (_) {
        // Local playlist lookup is best-effort; return matched tracks/albums/artists.
      }
    }
    return hits;
  }

  static String? _toProviderKind(SearchKind kind) => switch (kind) {
    SearchKind.all => null,
    SearchKind.albums => 'albums',
    SearchKind.artists => 'artists',
    SearchKind.playlists => 'playlists',
    SearchKind.tracks || SearchKind.lyrics => 'tracks',
  };

  static SearchKind _fromProviderKind(String kind) => switch (kind) {
    'album' || 'albums' => SearchKind.albums,
    'artist' || 'artists' => SearchKind.artists,
    'playlist' || 'playlists' => SearchKind.playlists,
    _ => SearchKind.tracks,
  };

  /// Returns true when [e] represents a legitimate "no results" domain response
  /// (`no_match` errorCode) rather than a provider failure. These must not be
  /// surfaced as provider outages in [SearchResponse.failedProviders].
  static bool _isNoMatch(ProviderHostException e) => e.errorCode == 'no_match';
}

