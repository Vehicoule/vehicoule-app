package org.vehicoule.flutter

import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.withContext
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiLyricMatch
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiRemoteSearchHit
import org.vehicoule.ffi.FfiUnifiedSearchResults
import org.vehicoule.ffi.FfiUniverse

// Bridges Pigeon SearchApi calls to the Rust host on the I/O dispatcher.
//
// Security invariant: raw remote URLs (artwork_url, preview_url) and local file
// paths NEVER cross Pigeon into Dart. Local hits emit opaque `media:<id>` refs
// via `artworkRefFor`, while transient remote hits emit opaque
// `media:remote:<token>` refs via `RemoteArtworkRegistry` and are held in a
// bounded host-side LRU cache keyed by opaque `(pluginId, providerId)`.
internal class SearchBridge(
    private val runtime: PlaybackRuntime,
    private val resultLimit: UInt = DEFAULT_SEARCH_LIMIT,
    private val remoteArtwork: RemoteArtworkRegistry = RemoteArtworkRegistry(),
) : SearchApi {
    private data class RemoteHitKey(val pluginId: String, val providerId: String)

    private val stateLock = Any()
    private var attached = false
    private var attachEpoch = 0L

    private val remoteHits = object : LinkedHashMap<RemoteHitKey, FfiRemoteSearchHit>(64, 0.75f, true) {
        override fun removeEldestEntry(
            eldest: MutableMap.MutableEntry<RemoteHitKey, FfiRemoteSearchHit>?,
        ): Boolean = size > MAX_CACHED_REMOTE_HITS
    }

    fun attach(messenger: BinaryMessenger) {
        synchronized(stateLock) {
            attached = true
            attachEpoch += 1
        }
        SearchApi.setUp(messenger, this)
    }

    fun detach(messenger: BinaryMessenger) {
        synchronized(stateLock) {
            attached = false
            attachEpoch += 1
            remoteHits.clear()
        }
        SearchApi.setUp(messenger, null)
        // Route-exit / teardown cancellation: abort any in-flight Rust search.
        runCatching { runtime.host.cancelSearch() }
    }

    private fun currentAttachedEpoch(): Long? = synchronized(stateLock) {
        if (attached) attachEpoch else null
    }

    private fun isAttachedAt(epoch: Long): Boolean = synchronized(stateLock) {
        attached && attachEpoch == epoch
    }

    override suspend fun searchUnified(
        query: String,
        universe: HostSearchUniverse,
        kind: HostSearchKind,
        includeLyrics: Boolean,
    ): HostSearchResults {
        val epoch = currentAttachedEpoch() ?: return disconnectedResults(query)
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext disconnectedResults(query)
            val lyricsOnly = kind == HostSearchKind.LYRICS
            val effectiveIncludeLyrics = lyricsOnly || (includeLyrics && kind == HostSearchKind.ALL)
            try {
                val results = runtime.host.searchUnified(
                    query = query,
                    universe = universe.toFfi(),
                    kind = kind.toFfiKind(),
                    limit = resultLimit,
                    includeLyricsSearch = effectiveIncludeLyrics,
                )
                val cached = synchronized(stateLock) {
                    if (!attached || attachEpoch != epoch) {
                        false
                    } else {
                        if (!lyricsOnly) {
                            for (hit in results.remoteItems) {
                                remoteHits[RemoteHitKey(hit.pluginId, hit.providerId)] = hit
                            }
                        }
                        true
                    }
                }
                if (!cached) return@withContext disconnectedResults(query)
                if (lyricsOnly) {
                    HostSearchResults(
                        query = results.query,
                        localHits = emptyList(),
                        remoteHits = emptyList(),
                        lyricMatches = results.lyricMatches.map { it.toPigeon() },
                        failedProviders = results.failedProviders.map { it.name.ifBlank { it.pluginId } },
                        problem = null,
                    )
                } else {
                    results.toPigeon(remoteArtwork)
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                if (!isAttachedAt(epoch)) {
                    disconnectedResults(query)
                } else if (e is FfiException.Cancelled) {
                    emptyResults(query, problem = null)
                } else {
                    emptyResults(query, problem = e.toSearchProblem())
                }
            } catch (_: IllegalStateException) {
                if (!isAttachedAt(epoch)) disconnectedResults(query) else emptyResults(query, HostSearchProblem.FAILED)
            } catch (_: Exception) {
                emptyResults(query, if (!isAttachedAt(epoch)) HostSearchProblem.DISCONNECTED else HostSearchProblem.FAILED)
            } finally {
                if (!isAttachedAt(epoch)) {
                    runCatching { runtime.host.cancelSearch() }
                }
            }
        }
    }

    override suspend fun searchLocal(
        query: String,
        universe: HostSearchUniverse,
        kind: HostSearchKind,
    ): HostSearchResults {
        val epoch = currentAttachedEpoch() ?: return disconnectedResults(query)
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext disconnectedResults(query)
            if (kind == HostSearchKind.LYRICS) {
                return@withContext emptyResults(query, problem = null)
            }
            try {
                val items = runtime.host.searchLocal(
                    query = query,
                    universe = universe.toFfi(),
                    kind = kind.toFfiKind(),
                    limit = resultLimit,
                )
                if (!isAttachedAt(epoch)) return@withContext disconnectedResults(query)
                HostSearchResults(
                    query = query,
                    localHits = items.map { it.toLocalSearchHit() },
                    remoteHits = emptyList(),
                    lyricMatches = emptyList(),
                    failedProviders = emptyList(),
                    problem = null,
                )
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                if (!isAttachedAt(epoch)) {
                    disconnectedResults(query)
                } else if (e is FfiException.Cancelled) {
                    emptyResults(query, problem = null)
                } else {
                    emptyResults(query, problem = e.toSearchProblem())
                }
            } catch (_: IllegalStateException) {
                if (!isAttachedAt(epoch)) disconnectedResults(query) else emptyResults(query, HostSearchProblem.FAILED)
            } catch (_: Exception) {
                emptyResults(query, if (!isAttachedAt(epoch)) HostSearchProblem.DISCONNECTED else HostSearchProblem.FAILED)
            }
        }
    }

    override suspend fun cancelSearch(): HostSearchProblem? {
        val epoch = currentAttachedEpoch() ?: return HostSearchProblem.DISCONNECTED
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext HostSearchProblem.DISCONNECTED
            try {
                runtime.host.cancelSearch()
                null
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                if (!isAttachedAt(epoch)) HostSearchProblem.DISCONNECTED else e.toSearchProblem()
            } catch (_: Exception) {
                if (!isAttachedAt(epoch)) HostSearchProblem.DISCONNECTED else HostSearchProblem.FAILED
            }
        }
    }

    override suspend fun saveSearchHit(pluginId: String, providerId: String): HostSaveHitResult {
        val (epoch, cached) = synchronized(stateLock) {
            if (!attached) {
                return HostSaveHitResult(savedId = null, problem = HostSearchProblem.DISCONNECTED)
            }
            attachEpoch to remoteHits[RemoteHitKey(pluginId, providerId)]
        }
        if (cached == null) {
            return HostSaveHitResult(savedId = null, problem = HostSearchProblem.FAILED)
        }
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) {
                return@withContext HostSaveHitResult(savedId = null, problem = HostSearchProblem.DISCONNECTED)
            }
            try {
                val saved = runtime.host.saveSearchHit(cached)
                if (!isAttachedAt(epoch)) {
                    return@withContext HostSaveHitResult(savedId = null, problem = HostSearchProblem.DISCONNECTED)
                }
                HostSaveHitResult(savedId = saved.id, problem = null)
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                HostSaveHitResult(
                    savedId = null,
                    problem = if (!isAttachedAt(epoch)) HostSearchProblem.DISCONNECTED else e.toSearchProblem(),
                )
            } catch (_: Exception) {
                HostSaveHitResult(
                    savedId = null,
                    problem = if (!isAttachedAt(epoch)) HostSearchProblem.DISCONNECTED else HostSearchProblem.FAILED,
                )
            }
        }
    }

    private fun disconnectedResults(query: String) =
        emptyResults(query, problem = HostSearchProblem.DISCONNECTED)

    private fun emptyResults(query: String, problem: HostSearchProblem?) = HostSearchResults(
        query = query,
        localHits = emptyList(),
        remoteHits = emptyList(),
        lyricMatches = emptyList(),
        failedProviders = emptyList(),
        problem = problem,
    )

    companion object {
        private const val DEFAULT_SEARCH_LIMIT: UInt = 50u
        internal const val MAX_CACHED_REMOTE_HITS: Int = 256
    }
}

private fun HostSearchUniverse.toFfi(): FfiUniverse = when (this) {
    HostSearchUniverse.MUSIC -> FfiUniverse.MUSIC
    HostSearchUniverse.VIDEO -> FfiUniverse.VIDEO
    HostSearchUniverse.BOOKS -> FfiUniverse.BOOKS
}

private fun HostSearchKind.toFfiKind(): FfiMediaKind? = when (this) {
    HostSearchKind.ALL -> null
    HostSearchKind.TRACKS -> FfiMediaKind.TRACK
    HostSearchKind.ALBUMS -> FfiMediaKind.ALBUM
    HostSearchKind.ARTISTS -> FfiMediaKind.ARTIST
    HostSearchKind.PLAYLISTS -> FfiMediaKind.PLAYLIST
    HostSearchKind.LYRICS -> null
}

private fun FfiMediaKind.toSearchKind(): HostSearchKind = when (this) {
    FfiMediaKind.TRACK -> HostSearchKind.TRACKS
    FfiMediaKind.ALBUM -> HostSearchKind.ALBUMS
    FfiMediaKind.ARTIST -> HostSearchKind.ARTISTS
    FfiMediaKind.PLAYLIST -> HostSearchKind.PLAYLISTS
    else -> HostSearchKind.TRACKS
}

private fun FfiMediaItem.toLocalSearchHit(): HostSearchHit = HostSearchHit(
    id = id,
    providerId = "",
    pluginId = "",
    providerName = "",
    kind = kind.toSearchKind(),
    title = title,
    subtitle = subtitle,
    artists = artists.joinToString(", "),
    album = album,
    durationMs = durationMs?.toLong(),
    artworkAsset = artworkRefFor(id, artworkUrl),
    explicit = explicit,
    isLocal = true,
)

private fun FfiRemoteSearchHit.toPigeon(
    remoteArtwork: RemoteArtworkRegistry,
): HostSearchHit = HostSearchHit(
    id = "",
    providerId = providerId,
    pluginId = pluginId,
    providerName = providerName.ifBlank { pluginId },
    kind = item.kind.toSearchKind(),
    title = item.title,
    subtitle = item.subtitle,
    artists = item.artists.joinToString(", "),
    album = item.album,
    durationMs = item.durationMs?.toLong(),
    // Security invariant: register raw artworkUrl behind an opaque
    // `media:remote:<token>` ref so raw URLs never cross Pigeon.
    artworkAsset = remoteArtwork.register(pluginId, item.artworkUrl),
    explicit = item.explicit,
    isLocal = false,
)

private fun FfiLyricMatch.toPigeon(): HostLyricMatch = HostLyricMatch(
    pluginId = pluginId,
    providerName = providerName.ifBlank { pluginId },
    providerId = providerId,
    title = title,
    artists = artists.joinToString(", "),
    album = album,
    durationMs = durationMs?.toLong(),
)

private fun FfiUnifiedSearchResults.toPigeon(
    remoteArtwork: RemoteArtworkRegistry,
): HostSearchResults = HostSearchResults(
    query = query,
    localHits = localItems.map { it.toLocalSearchHit() },
    remoteHits = remoteItems.map { it.toPigeon(remoteArtwork) },
    lyricMatches = lyricMatches.map { it.toPigeon() },
    failedProviders = failedProviders.map { it.name.ifBlank { it.pluginId } },
    problem = null,
)

private fun FfiException.toSearchProblem(): HostSearchProblem = when (this) {
    is FfiException.Offline -> HostSearchProblem.OFFLINE
    is FfiException.UpstreamTimeout, is FfiException.DeadlineExceeded -> HostSearchProblem.TIMEOUT
    is FfiException.Revoked -> HostSearchProblem.REVOKED
    is FfiException.NoActiveProvider, is FfiException.NotInstalled -> HostSearchProblem.NO_PROVIDER
    is FfiException.Storage, is FfiException.Io -> HostSearchProblem.STORAGE
    else -> HostSearchProblem.FAILED
}
