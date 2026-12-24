part of 'blood_host.dart';

// -----------------------------------------------------------------------------
// BloodSearchBackend (implements SearchBackend)
// -----------------------------------------------------------------------------

final class _BloodSearchBackend implements SearchBackend, SearchPlaybackContext {
  _BloodSearchBackend(this._host);

  final BloodCoreHost _host;
  int _searchEpoch = 0;

  /// Upper bound of playable track IDs retained per source (local/remote) for
  /// the current successful music search context. Matches the 500-track
  /// context cap the shell applies to `PlaybackCommand.queueIds` in
  /// `main.dart`, so a tap on any realistically visible result row still
  /// resolves a context while a huge library match cannot grow this state
  /// without bound.
  static const int maxContextIdsPerSource = 500;

  /// Upper bound of IDs returned by [contextForTrack], including the tapped
  /// track itself: the tapped track plus up to 50 successors, mirroring
  /// `defaultMaxContextEnqueue` in `queue_context.dart`.
  static const int maxContextSuffixIds = 51;

  // Ordered playable track IDs of the current successful music search, kept
  // as two separate lists: local library IDs and remote catalog IDs never mix
  // inside one context. Cleared when a new search starts (stale fencing) and
  // only repopulated when that search completes on the current epoch.
  List<String> _contextLocalTrackIds = const <String>[];
  List<String> _contextRemoteTrackIds = const <String>[];

  @override
  Future<void> cancelSearch() async {
    _searchEpoch++;
    _clearSearchContext();
  }

  @override
  Future<SearchResponse> searchLocal(String query, SearchUniverse universe, SearchKind kind) async {
    final epoch = ++_searchEpoch;
    // A new search immediately fences the previous context: taps landing while
    // this search is in flight must never see the previous query's tracks.
    _clearSearchContext();
    final trimmed = query.trim();
    if (trimmed.isEmpty || universe != SearchUniverse.music) {
      return SearchResponse(query: query);
    }
    final hits = await _matchLocal(trimmed, kind);
    if (epoch != _searchEpoch) return SearchResponse(query: query);
    _commitMusicSearchContext(localHits: hits, remoteHits: const <SearchHitItem>[]);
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
    // A new search immediately fences the previous context: taps landing while
    // this search is in flight must never see the previous query's tracks.
    _clearSearchContext();
    final trimmed = query.trim();
    if (trimmed.isEmpty) return SearchResponse(query: query);

    final localHits = universe == SearchUniverse.music
        ? await _matchLocal(trimmed, kind)
        : const <SearchHitItem>[];
    final remoteHits = <SearchHitItem>[];
    final lyricMatches = <SearchLyricMatch>[];
    final failedProviders = <String>[];
    final kindGapProviders = <String>[];

    // Primary-operation outcome tracking, used only to distinguish a totally
    // empty music response caused by timeout/offline/no active provider from a
    // legitimate zero-hit answer. The optional lyrics enrichment below never
    // feeds these counters: its failures already surface via failedProviders.
    var attemptedProviders = 0;
    var cleanCompletions = 0;
    var kindGaps = 0;
    var unexpectedFailures = 0;
    final failureCodes = <int>[];

    final providers = _host._providers;
    if (universe == SearchUniverse.music && providers != null) {
      final status = providers.status();
      if (kind != SearchKind.lyrics) {
        final searchKind = _toProviderKind(kind);
        for (final plugin in status.plugins) {
          if (epoch != _searchEpoch) return SearchResponse(query: query);
          if (!plugin.active || !plugin.capabilities.contains('search')) continue;
          attemptedProviders++;
          try {
            final res = providers.search(
              plugin.id,
              query: trimmed,
              kind: searchKind,
              limit: 20,
              universe: 'music',
            );
            // A completed call is a clean answer even when every returned item
            // is post-filtered out: the emptiness is then a genuine zero hit.
            cleanCompletions++;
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
              kindGaps++;
            } else {
              failedProviders.add(plugin.name);
              failureCodes.add(e.code);
              BloodCoreHost._logProviderErrorDetail('search', plugin.id, e);
            }
          } catch (e) {
            failedProviders.add(plugin.name);
            unexpectedFailures++;
            debugPrint('[BloodSearch] provider ${plugin.id} search unexpected error: $e');
          }
        }
      }

      // --- Lyrics kind: dedicated lyricsSearch ABI with graceful fallback ---
      if (kind == SearchKind.lyrics) {
        for (final plugin in status.plugins) {
          if (epoch != _searchEpoch) return SearchResponse(query: query);
          if (!plugin.active) continue;
          attemptedProviders++;

          // Prefer `vcp_lyrics_search` (find tracks by lyric line) on every
          // active plugin — the native host rejects unsupported ones. Fall back
          // to legacy `vcp_lyrics` fetch ONLY when the symbol is missing from
          // an older dylib or the provider reports `unsupported_format`.
          var handled = false;
          try {
            final res = providers.lyricsSearch(plugin.id, lyricQuery: trimmed, limit: 20);
            cleanCompletions++;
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
                e.code == ProviderHostException.unsupported && e.operation == 'lyricsSearch';
            final unsupportedFormat = e.errorCode == 'unsupported_format';
            if (!symbolMissing && !unsupportedFormat) {
              // Real failure (rate_limited, offline, …): surface it, never
              // silently swallow into an empty result.
              if (_isNoMatch(e)) {
                // Legitimate "no match" domain answer, not an outage.
                cleanCompletions++;
              } else {
                failedProviders.add(plugin.name);
                failureCodes.add(e.code);
              }
              BloodCoreHost._logProviderErrorDetail('lyricsSearch', plugin.id, e);
              continue;
            }
            BloodCoreHost._logProviderErrorDetail('lyricsSearch(fallback)', plugin.id, e);
            // Fall through to legacy lyrics() fetch below.
          } catch (e) {
            failedProviders.add(plugin.name);
            unexpectedFailures++;
            debugPrint('[BloodSearch] provider ${plugin.id} lyricsSearch unexpected: $e');
            continue;
          }
          if (handled) continue;

          // Fallback: legacy per-track lyrics fetch (older dylib or
          // unsupported_format from lyricsSearch).
          if (!plugin.capabilities.contains('lyrics')) {
            // Attempted but incapable of lyrics: a capability gap, not an
            // outage, and not a clean zero-hit answer either. Surface the
            // gap so an empty Lyrics screen explains itself instead of
            // silently showing nothing.
            kindGapProviders.add(plugin.name);
            kindGaps++;
            continue;
          }
          try {
            final res = providers.lyrics(plugin.id, title: trimmed, artist: trimmed);
            cleanCompletions++;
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
            if (_isNoMatch(e)) {
              // Legitimate "no match" domain answer, not an outage.
              cleanCompletions++;
            } else {
              failedProviders.add(plugin.name);
              failureCodes.add(e.code);
            }
            BloodCoreHost._logProviderErrorDetail('lyrics', plugin.id, e);
          } catch (e) {
            failedProviders.add(plugin.name);
            unexpectedFailures++;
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
            // Enrichment stays out of the problem counters, but an
            // unexpected error still surfaces the provider name so the
            // failure is never silently swallowed.
            failedProviders.add(plugin.name);
            debugPrint('[BloodSearch] provider ${plugin.id} lyrics unexpected: $e');
          }
        }
      }
    }

    if (epoch != _searchEpoch) return SearchResponse(query: query);
    if (universe == SearchUniverse.music) {
      _commitMusicSearchContext(localHits: localHits, remoteHits: remoteHits);
    }
    // A plugin that failed both the primary search and the optional lyrics
    // enrichment must appear once in the banner, not once per failed call.
    // First-occurrence order is preserved.
    final distinctFailedProviders = failedProviders.toSet().toList();
    final distinctKindGapProviders = kindGapProviders.toSet().toList();
    return SearchResponse(
      query: query,
      localHits: localHits,
      remoteHits: remoteHits,
      lyricMatches: lyricMatches,
      failedProviders: distinctFailedProviders,
      kindGapProviders: distinctKindGapProviders,
      problem: _deriveEmptySearchProblem(
        universe: universe,
        localHits: localHits,
        remoteHits: remoteHits,
        lyricMatches: lyricMatches,
        failedProviders: distinctFailedProviders,
        kindGapProviders: distinctKindGapProviders,
        attemptedProviders: attemptedProviders,
        cleanCompletions: cleanCompletions,
        kindGaps: kindGaps,
        unexpectedFailures: unexpectedFailures,
        failureCodes: failureCodes,
      ),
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

  // ---------------------------------------------------------------------------
  // Current successful music search context
  // ---------------------------------------------------------------------------

  /// Returns the bounded suffix of the current successful music search context
  /// beginning at [trackId], or null when there is no current context or the
  /// track is not part of it.
  ///
  /// Local and remote contexts are separate ordered lists: a tap on a local
  /// hit returns the following local track IDs only, and a tap on a remote hit
  /// returns the following remote track IDs only, so transient remote rows are
  /// never mixed into a library-derived context (or vice versa). When an ID
  /// appears in both lists the local context wins. The returned list starts
  /// with [trackId] itself and holds at most [maxContextSuffixIds] IDs.
  ///
  /// The context is cleared as soon as a new search starts (including empty
  /// queries and [cancelSearch]) and is only repopulated when a music search
  /// completes on the current epoch, so a stale in-flight search can never
  /// resurrect an older context. Remote IDs are guaranteed to be registered in
  /// the host catalog. This method is pure: it never starts playback or
  /// mutates host state.
  @override
  List<String>? contextForTrack(String trackId) {
    final localIndex = _contextLocalTrackIds.indexOf(trackId);
    if (localIndex >= 0) {
      return _contextSuffix(_contextLocalTrackIds, localIndex);
    }
    final remoteIndex = _contextRemoteTrackIds.indexOf(trackId);
    if (remoteIndex >= 0) {
      return _contextSuffix(_contextRemoteTrackIds, remoteIndex);
    }
    return null;
  }

  static List<String> _contextSuffix(List<String> ids, int start) {
    var end = start + maxContextSuffixIds;
    if (end > ids.length) end = ids.length;
    return List<String>.unmodifiable(ids.sublist(start, end));
  }

  void _clearSearchContext() {
    _contextLocalTrackIds = const <String>[];
    _contextRemoteTrackIds = const <String>[];
  }

  /// Replaces the current context with the playable track IDs of a successful
  /// music search that completed on the current epoch. Only track-kind rows
  /// are playable; remote IDs are additionally required to be registered in
  /// the host catalog so the context never references unknown recordings.
  void _commitMusicSearchContext({
    required List<SearchHitItem> localHits,
    required List<SearchHitItem> remoteHits,
  }) {
    final localIds = <String>[];
    final seenLocal = <String>{};
    for (final hit in localHits) {
      if (!hit.isLocal || hit.kind != SearchKind.tracks) continue;
      if (localIds.length >= maxContextIdsPerSource) break;
      if (seenLocal.add(hit.id)) localIds.add(hit.id);
    }
    final remoteIds = <String>[];
    final seenRemote = <String>{};
    for (final hit in remoteHits) {
      if (hit.isLocal || hit.kind != SearchKind.tracks) continue;
      if (remoteIds.length >= maxContextIdsPerSource) break;
      if (!_host._catalog.containsKey(hit.id)) continue;
      if (seenRemote.add(hit.id)) remoteIds.add(hit.id);
    }
    _contextLocalTrackIds = List<String>.unmodifiable(localIds);
    _contextRemoteTrackIds = List<String>.unmodifiable(remoteIds);
  }

  /// Distinguishes a totally empty music response caused by an unreachable or
  /// absent provider layer (timeout / offline / no active provider) from a
  /// legitimate zero-hit answer, which keeps `problem` null so the UI shows
  /// its normal "no results" state.
  ///
  /// Partial successes always keep `problem` null: any local, remote or lyrics
  /// hit means the response is delivered as-is with `failedProviders` /
  /// `kindGapProviders` banners. Capability gaps likewise never become a
  /// problem — they stay on `kindGapProviders` so an empty kind screen still
  /// explains itself. Only when every attempted provider failed with the same
  /// transport code does that code become the response problem; mixed or
  /// other failures keep surfacing through `failedProviders` alone.
  static SearchProblem? _deriveEmptySearchProblem({
    required SearchUniverse universe,
    required List<SearchHitItem> localHits,
    required List<SearchHitItem> remoteHits,
    required List<SearchLyricMatch> lyricMatches,
    required List<String> failedProviders,
    required List<String> kindGapProviders,
    required int attemptedProviders,
    required int cleanCompletions,
    required int kindGaps,
    required int unexpectedFailures,
    required List<int> failureCodes,
  }) {
    if (universe != SearchUniverse.music) return null;
    if (localHits.isNotEmpty || remoteHits.isNotEmpty || lyricMatches.isNotEmpty) {
      return null;
    }
    if (attemptedProviders == 0) {
      // No provider was even invoked for the requested kind. Only declare
      // "no active provider" when no other banner already explains the
      // emptiness, so surfaced failure/gap detail is never hidden.
      if (failedProviders.isEmpty && kindGapProviders.isEmpty) {
        return SearchProblem.noProvider;
      }
      return null;
    }
    if (cleanCompletions == 0 &&
        kindGaps == 0 &&
        unexpectedFailures == 0 &&
        failureCodes.isNotEmpty) {
      if (failureCodes.every((code) => code == ProviderHostException.timeout)) {
        return SearchProblem.timeout;
      }
      if (failureCodes.every((code) => code == ProviderHostException.offline)) {
        return SearchProblem.offline;
      }
    }
    return null;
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
          (meta.album.toLowerCase().contains(needle) ||
              meta.artist.toLowerCase().contains(needle)) &&
          seenAlbums.add(meta.albumId)) {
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
          meta.artist.toLowerCase().contains(needle) &&
          seenArtists.add(meta.artistId)) {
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
        final list = await _host._withReattach(() => _host._client.playlistListPaged());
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
