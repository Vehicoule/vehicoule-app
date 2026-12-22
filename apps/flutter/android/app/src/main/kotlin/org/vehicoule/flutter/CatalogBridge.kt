package org.vehicoule.flutter

import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import org.vehicoule.ffi.FfiCatalogItemRef
import org.vehicoule.ffi.FfiCatalogShelf
import org.vehicoule.ffi.FfiDownloadRecord
import org.vehicoule.ffi.FfiDownloadStatus
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiHomeSnapshot
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiOfflineAction
import org.vehicoule.ffi.FfiOfflineEntry
import org.vehicoule.ffi.FfiRemoteSearchHit
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.ffi.VehicouleHostInterface

// Bridges Pigeon CatalogApi calls to the Rust host on the I/O dispatcher.
//
// Security invariant: raw remote URLs (artwork_url, stream URLs) and local file
// paths NEVER cross Pigeon into Dart. Persisted items emit opaque `media:<id>`
// refs via `artworkRefFor`, while transient remote shelf items and detail
// headers emit opaque `media:remote:<token>` refs registered in
// `RemoteArtworkRegistry` and fetched strictly through Rust plugin egress.
internal class CatalogBridge(
    private val runtime: PlaybackRuntime,
    private val remoteArtwork: RemoteArtworkRegistry = RemoteArtworkRegistry(),
) : CatalogApi {
    private data class CatalogItemKey(val pluginId: String, val providerId: String)

    private data class StartDownloadTicket(
        val deferred: CompletableDeferred<FfiException?>,
        val created: Boolean,
        val scope: CoroutineScope,
        val beforeLibrary: Long,
    )

    private sealed interface CachedCatalogTrack {
        data class Saved(val mediaId: String) : CachedCatalogTrack
        data class Transient(val hit: FfiRemoteSearchHit) : CachedCatalogTrack
    }

    private val stateLock = Any()
    private var attached = false
    private var attachEpoch = 0L

    private val cachedTracks = object : LinkedHashMap<CatalogItemKey, CachedCatalogTrack>(64, 0.75f, true) {
        override fun removeEldestEntry(
            eldest: MutableMap.MutableEntry<CatalogItemKey, CachedCatalogTrack>?,
        ): Boolean = size > MAX_CACHED_CATALOG_ITEMS
    }

    // Track in-flight background downloads and transient track ingests so rapid
    // retries never spawn duplicate Rust FFI work. Captures only host + io dispatcher,
    // never Activity, and is cancelled on detach.
    private var downloadScope = CoroutineScope(SupervisorJob() + runtime.io)
    private val activeDownloads = mutableMapOf<String, CompletableDeferred<FfiException?>>()
    private val activeIngests = mutableMapOf<CatalogItemKey, CompletableDeferred<HostIngestTrackResult>>()

    fun attach(messenger: BinaryMessenger) {
        synchronized(stateLock) {
            attached = true
            attachEpoch += 1
            if (!downloadScope.isActive) {
                downloadScope = CoroutineScope(SupervisorJob() + runtime.io)
            }
        }
        CatalogApi.setUp(messenger, this)
    }

    fun detach(messenger: BinaryMessenger) {
        val scopeToCancel: CoroutineScope
        val pendingDownloads: List<CompletableDeferred<FfiException?>>
        val pendingIngests: List<CompletableDeferred<HostIngestTrackResult>>
        synchronized(stateLock) {
            attached = false
            attachEpoch += 1
            cachedTracks.clear()
            scopeToCancel = downloadScope
            pendingDownloads = activeDownloads.values.toList()
            activeDownloads.clear()
            pendingIngests = activeIngests.values.toList()
            activeIngests.clear()
        }
        scopeToCancel.cancel()
        val cancelled = FfiException.Cancelled()
        pendingDownloads.forEach { it.complete(cancelled) }
        val disconnectedIngest = HostIngestTrackResult(track = null, problem = HostCatalogProblem.DISCONNECTED)
        pendingIngests.forEach { it.complete(disconnectedIngest) }
        CatalogApi.setUp(messenger, null)
        // Dispatch non-playback FFI cancellation off the main thread.
        CoroutineScope(SupervisorJob() + runtime.io).launch {
            runCatching { runtime.host.cancelHomeRefresh() }
        }
    }

    private fun currentAttachedEpoch(): Long? = synchronized(stateLock) {
        if (attached) attachEpoch else null
    }

    private fun isAttachedAt(epoch: Long): Boolean = synchronized(stateLock) {
        attached && attachEpoch == epoch
    }

    override suspend fun homeSnapshot(): HostHomeSnapshot {
        val epoch = currentAttachedEpoch() ?: return disconnectedHome()
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext disconnectedHome()
            try {
                val host = runtime.host
                val snap = host.homeSnapshot()
                val names = providerNames(host)
                val mapped = mapHomeSnapshot(snap, names, epoch)
                    ?: return@withContext disconnectedHome()
                mapped
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                errorHome(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem())
            } catch (_: Exception) {
                errorHome(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED)
            }
        }
    }

    override suspend fun refreshHome(locale: String?): HostHomeSnapshot {
        val epoch = currentAttachedEpoch() ?: return disconnectedHome()
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext disconnectedHome()
            try {
                val host = runtime.host
                val snap = host.refreshHome(FfiUniverse.MUSIC, locale?.ifBlank { null })
                val names = providerNames(host)
                val mapped = mapHomeSnapshot(snap, names, epoch)
                    ?: return@withContext disconnectedHome()
                mapped
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                if (!isAttachedAt(epoch)) {
                    disconnectedHome()
                } else if (e is FfiException.Cancelled) {
                    errorHome(HostCatalogProblem.UNAVAILABLE)
                } else {
                    errorHome(e.toCatalogProblem())
                }
            } catch (_: Exception) {
                errorHome(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED)
            } finally {
                if (!isAttachedAt(epoch)) {
                    runCatching { runtime.host.cancelHomeRefresh() }
                }
            }
        }
    }

    override suspend fun catalogHome(locale: String?): HostExploreHomeResult {
        val epoch = currentAttachedEpoch()
            ?: return HostExploreHomeResult(emptyList(), HostCatalogProblem.DISCONNECTED)
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) {
                return@withContext HostExploreHomeResult(emptyList(), HostCatalogProblem.DISCONNECTED)
            }
            try {
                val host = runtime.host
                val catalogPlugins = host.pluginCatalogState()
                    .plugins
                    .filter { it.active && it.capabilities.contains("catalog") }
                    .sortedBy { it.id }
                if (catalogPlugins.isEmpty()) {
                    return@withContext HostExploreHomeResult(emptyList(), problem = null)
                }
                val shelves = mutableListOf<HostHomeShelf>()
                val transientToCache = mutableListOf<Pair<CatalogItemKey, CachedCatalogTrack>>()
                var lastProblem: HostCatalogProblem? = null
                val cleanLocale = locale?.ifBlank { null }
                for (plugin in catalogPlugins) {
                    if (!isAttachedAt(epoch)) {
                        return@withContext HostExploreHomeResult(emptyList(), HostCatalogProblem.DISCONNECTED)
                    }
                    val providerName = plugin.name.ifBlank { plugin.id }
                    try {
                        val page = host.catalogHome(
                            pluginId = plugin.id,
                            universe = FfiUniverse.MUSIC,
                            locale = cleanLocale,
                            continuation = null,
                        )
                        for ((idx, shelf) in page.shelves.withIndex()) {
                            shelves.add(
                                mapCatalogShelf(
                                    pluginId = page.pluginId,
                                    providerName = providerName,
                                    shelf = shelf,
                                    index = idx,
                                    transientOut = transientToCache,
                                ),
                            )
                        }
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (e: FfiException) {
                        lastProblem = e.toCatalogProblem()
                    } catch (_: Exception) {
                        lastProblem = HostCatalogProblem.FAILED
                    }
                }
                val committed = synchronized(stateLock) {
                    if (!attached || attachEpoch != epoch) {
                        false
                    } else {
                        for ((key, value) in transientToCache) {
                            cachedTracks[key] = value
                        }
                        true
                    }
                }
                if (!committed) {
                    return@withContext HostExploreHomeResult(emptyList(), HostCatalogProblem.DISCONNECTED)
                }
                HostExploreHomeResult(
                    shelves = shelves,
                    problem = if (shelves.isEmpty()) lastProblem else null,
                )
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                HostExploreHomeResult(
                    shelves = emptyList(),
                    problem = if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem(),
                )
            } catch (_: Exception) {
                HostExploreHomeResult(
                    shelves = emptyList(),
                    problem = if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED,
                )
            }
        }
    }

    override suspend fun catalogDetail(
        pluginId: String,
        providerId: String,
        kind: HostCatalogKind,
        locale: String?,
    ): HostCatalogDetailResult {
        val epoch = currentAttachedEpoch() ?: return errorDetail(HostCatalogProblem.DISCONNECTED)
        if (pluginId.isBlank() || providerId.isBlank() || kind == HostCatalogKind.TRACK) {
            return errorDetail(HostCatalogProblem.UNAVAILABLE)
        }
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext errorDetail(HostCatalogProblem.DISCONNECTED)
            try {
                val host = runtime.host
                val cleanLocale = locale?.ifBlank { null }
                val page = when (kind) {
                    HostCatalogKind.ALBUM -> host.catalogAlbum(pluginId, providerId, cleanLocale)
                    HostCatalogKind.ARTIST -> host.catalogArtist(pluginId, providerId, cleanLocale)
                    HostCatalogKind.PLAYLIST -> host.catalogPlaylist(pluginId, providerId, cleanLocale, null)
                    HostCatalogKind.TRACK -> return@withContext errorDetail(HostCatalogProblem.UNAVAILABLE)
                }
                val names = providerNames(host)
                val providerName = names[pluginId] ?: pluginId
                val savedTracks = mutableListOf<Pair<CatalogItemKey, CachedCatalogTrack>>()
                val mappedTracks = page.tracks.map { item ->
                    // Tracks returned by catalogAlbum/Artist/Playlist are already persisted
                    // into SQLite by Rust `finish_catalog_tracks`. Key them by their saved
                    // mediaId so `ingestCatalogTrack` resolves them directly without re-saving.
                    savedTracks.add(CatalogItemKey(pluginId, item.id) to CachedCatalogTrack.Saved(item.id))
                    HostHomeShelfItem(
                        pluginId = pluginId,
                        providerId = item.id,
                        kind = HostCatalogKind.TRACK,
                        title = item.title,
                        subtitle = item.artists.filter { it.isNotBlank() }.joinToString(", ").ifBlank { item.subtitle },
                        artworkAsset = artworkRefFor(item.id, item.artworkUrl),
                        explicit = item.explicit,
                    )
                }
                val committed = synchronized(stateLock) {
                    if (!attached || attachEpoch != epoch) {
                        false
                    } else {
                        for ((key, value) in savedTracks) {
                            cachedTracks[key] = value
                        }
                        true
                    }
                }
                if (!committed) return@withContext errorDetail(HostCatalogProblem.DISCONNECTED)
                // Register raw page.artworkUrl behind an opaque `media:remote:<token>`
                // ref so raw URLs never cross Pigeon; fall back to the first track's
                // opaque `media:<id>` artwork reference when the page omits a cover.
                val headerArtwork = remoteArtwork.register(pluginId, page.artworkUrl)
                    ?: mappedTracks.firstNotNullOfOrNull { it.artworkAsset }
                HostCatalogDetailResult(
                    pluginId = pluginId,
                    providerId = page.providerId.ifBlank { providerId },
                    providerName = providerName,
                    kind = kind,
                    title = page.title,
                    subtitle = page.subtitle,
                    artworkAsset = headerArtwork,
                    tracks = mappedTracks,
                    problem = null,
                )
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                errorDetail(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem())
            } catch (_: Exception) {
                errorDetail(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED)
            }
        }
    }

    override suspend fun ingestCatalogTrack(
        pluginId: String,
        providerId: String,
    ): HostIngestTrackResult {
        if (pluginId.isBlank() || providerId.isBlank()) {
            return HostIngestTrackResult(track = null, problem = HostCatalogProblem.UNAVAILABLE)
        }
        val key = CatalogItemKey(pluginId, providerId)
        val (epoch, entry) = synchronized(stateLock) {
            if (!attached) {
                return HostIngestTrackResult(track = null, problem = HostCatalogProblem.DISCONNECTED)
            }
            attachEpoch to cachedTracks[key]
        }
        if (entry == null) {
            return HostIngestTrackResult(track = null, problem = HostCatalogProblem.UNAVAILABLE)
        }
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) {
                return@withContext HostIngestTrackResult(track = null, problem = HostCatalogProblem.DISCONNECTED)
            }
            try {
                val host = runtime.host
                when (entry) {
                    is CachedCatalogTrack.Saved -> {
                        val saved = host.getMediaItem(entry.mediaId)
                            ?: return@withContext HostIngestTrackResult(
                                track = null,
                                problem = HostCatalogProblem.UNAVAILABLE,
                            )
                        if (!isAttachedAt(epoch)) {
                            return@withContext HostIngestTrackResult(
                                track = null,
                                problem = HostCatalogProblem.DISCONNECTED,
                            )
                        }
                        HostIngestTrackResult(track = saved.toCatalogTrack(), problem = null)
                    }
                    is CachedCatalogTrack.Transient -> {
                        val (deferred, created) = synchronized(stateLock) {
                            if (!attached || attachEpoch != epoch) {
                                return@withContext HostIngestTrackResult(
                                    track = null,
                                    problem = HostCatalogProblem.DISCONNECTED,
                                )
                            }
                            val existing = activeIngests[key]
                            if (existing != null && !existing.isCompleted) {
                                existing to false
                            } else {
                                val fresh = CompletableDeferred<HostIngestTrackResult>()
                                activeIngests[key] = fresh
                                fresh to true
                            }
                        }
                        if (!created) {
                            val shared = deferred.await()
                            return@withContext if (!isAttachedAt(epoch)) {
                                HostIngestTrackResult(track = null, problem = HostCatalogProblem.DISCONNECTED)
                            } else {
                                shared
                            }
                        }
                        val result = try {
                            val persisted = host.saveSearchHit(entry.hit)
                            synchronized(stateLock) {
                                if (attached && attachEpoch == epoch) {
                                    cachedTracks[key] = CachedCatalogTrack.Saved(persisted.id)
                                }
                            }
                            if (!isAttachedAt(epoch)) {
                                HostIngestTrackResult(track = null, problem = HostCatalogProblem.DISCONNECTED)
                            } else {
                                HostIngestTrackResult(track = persisted.toCatalogTrack(), problem = null)
                            }
                        } catch (ce: CancellationException) {
                            deferred.complete(
                                HostIngestTrackResult(
                                    track = null,
                                    problem = if (!isAttachedAt(epoch)) {
                                        HostCatalogProblem.DISCONNECTED
                                    } else {
                                        HostCatalogProblem.FAILED
                                    },
                                ),
                            )
                            throw ce
                        } catch (e: FfiException) {
                            HostIngestTrackResult(
                                track = null,
                                problem = if (!isAttachedAt(epoch)) {
                                    HostCatalogProblem.DISCONNECTED
                                } else {
                                    e.toCatalogProblem()
                                },
                            )
                        } catch (_: Exception) {
                            HostIngestTrackResult(
                                track = null,
                                problem = if (!isAttachedAt(epoch)) {
                                    HostCatalogProblem.DISCONNECTED
                                } else {
                                    HostCatalogProblem.FAILED
                                },
                            )
                        } finally {
                            synchronized(stateLock) {
                                if (activeIngests[key] === deferred) {
                                    activeIngests.remove(key)
                                }
                            }
                        }
                        deferred.complete(result)
                        result
                    }
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                HostIngestTrackResult(
                    track = null,
                    problem = if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem(),
                )
            } catch (_: Exception) {
                HostIngestTrackResult(
                    track = null,
                    problem = if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED,
                )
            }
        }
    }

    override suspend fun trackDownloadState(mediaId: String): HostDownloadState {
        val epoch = currentAttachedEpoch() ?: return disconnectedDownload()
        if (mediaId.isBlank()) return emptyDownload()
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext disconnectedDownload()
            try {
                val state = readDownloadStateForMedia(runtime.host, mediaId)
                if (!isAttachedAt(epoch)) disconnectedDownload() else state
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem())
            } catch (_: Exception) {
                failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED)
            }
        }
    }

    override suspend fun startTrackDownload(mediaId: String): HostDownloadState {
        val epoch = currentAttachedEpoch() ?: return disconnectedDownload()
        if (mediaId.isBlank()) return failedDownload(HostCatalogProblem.UNAVAILABLE)
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext disconnectedDownload()
            val host = runtime.host
            val ticket = synchronized(stateLock) {
                if (!attached || attachEpoch != epoch) {
                    return@withContext disconnectedDownload()
                }
                val rev = runtime.changes.library.value
                val existing = activeDownloads[mediaId]
                if (existing != null && !existing.isCompleted) {
                    StartDownloadTicket(existing, created = false, scope = downloadScope, beforeLibrary = rev)
                } else {
                    val fresh = CompletableDeferred<FfiException?>()
                    activeDownloads[mediaId] = fresh
                    StartDownloadTicket(fresh, created = true, scope = downloadScope, beforeLibrary = rev)
                }
            }
            val deferred = ticket.deferred
            if (ticket.created) {
                ticket.scope.launch {
                    val failure: FfiException? = try {
                        host.downloadSavedTrack(mediaId)
                        null
                    } catch (e: FfiException) {
                        e
                    } catch (_: Exception) {
                        FfiException.Io(detail = "download failed")
                    } finally {
                        synchronized(stateLock) {
                            if (activeDownloads[mediaId] === deferred) {
                                activeDownloads.remove(mediaId)
                            }
                        }
                    }
                    deferred.complete(failure)
                }
            } else if (hasActiveOrCompletedDownload(host, mediaId)) {
                // Another caller already reserved this download; return current state without stalling.
                return@withContext try {
                    val state = readDownloadStateForMedia(host, mediaId)
                    if (!isAttachedAt(epoch)) disconnectedDownload() else state
                } catch (ce: CancellationException) {
                    throw ce
                } catch (e: FfiException) {
                    failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem())
                } catch (_: Exception) {
                    failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED)
                }
            }
            // Wait until either the download finishes/fails immediately OR Rust
            // notifies a library revision change whose download row for this
            // mediaId is active/completed (filtering out unrelated library edits).
            val libraryChanged = async {
                runtime.changes.library.first { rev ->
                    rev != ticket.beforeLibrary && hasActiveOrCompletedDownload(host, mediaId)
                }
            }
            val immediateError: FfiException? = try {
                select {
                    deferred.onAwait { it }
                    libraryChanged.onAwait { null }
                }
            } finally {
                libraryChanged.cancel()
            }
            if (!isAttachedAt(epoch)) return@withContext disconnectedDownload()
            if (immediateError != null) {
                return@withContext failedDownload(immediateError.toCatalogProblem())
            }
            try {
                val state = readDownloadStateForMedia(host, mediaId)
                if (!isAttachedAt(epoch)) disconnectedDownload() else state
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem())
            } catch (_: Exception) {
                failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED)
            }
        }
    }

    override suspend fun cancelTrackDownload(
        mediaId: String,
        downloadId: String,
        version: String,
    ): HostDownloadState {
        val epoch = currentAttachedEpoch() ?: return disconnectedDownload()
        if (mediaId.isBlank() || downloadId.isBlank()) {
            return failedDownload(HostCatalogProblem.UNAVAILABLE)
        }
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext disconnectedDownload()
            try {
                val host = runtime.host
                val applied = version.isNotBlank() &&
                    host.manageDownload(downloadId, version, FfiOfflineAction.CANCEL)
                if (!applied) {
                    host.cancelDownloadsForMedia(mediaId)
                }
                if (!isAttachedAt(epoch)) return@withContext disconnectedDownload()
                readDownloadStateForMedia(host, mediaId)
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem())
            } catch (_: Exception) {
                failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED)
            }
        }
    }

    override suspend fun removeTrackOfflineCopy(
        mediaId: String,
        downloadId: String,
        version: String,
    ): HostDownloadState {
        val epoch = currentAttachedEpoch() ?: return disconnectedDownload()
        if (mediaId.isBlank() || downloadId.isBlank() || version.isBlank()) {
            return failedDownload(HostCatalogProblem.UNAVAILABLE)
        }
        return withContext(runtime.io) {
            if (!isAttachedAt(epoch)) return@withContext disconnectedDownload()
            try {
                val host = runtime.host
                val applied = host.manageDownload(downloadId, version, FfiOfflineAction.REMOVE)
                if (!isAttachedAt(epoch)) return@withContext disconnectedDownload()
                if (!applied) {
                    return@withContext readDownloadStateForMedia(host, mediaId)
                        .copy(problem = HostCatalogProblem.UNAVAILABLE)
                }
                readDownloadStateForMedia(host, mediaId)
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: FfiException) {
                failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else e.toCatalogProblem())
            } catch (_: Exception) {
                failedDownload(if (!isAttachedAt(epoch)) HostCatalogProblem.DISCONNECTED else HostCatalogProblem.FAILED)
            }
        }
    }

    private fun providerNames(host: VehicouleHostInterface): Map<String, String> =
        runCatching {
            host.pluginCatalogState().plugins.associate { it.id to it.name.ifBlank { it.id } }
        }.getOrDefault(emptyMap())

    private fun mapHomeSnapshot(
        snap: FfiHomeSnapshot,
        names: Map<String, String>,
        epoch: Long,
    ): HostHomeSnapshot? {
        val transientToCache = mutableListOf<Pair<CatalogItemKey, CachedCatalogTrack>>()
        val shelves = snap.catalogShelves.mapIndexed { idx, entry ->
            val providerName = names[entry.pluginId] ?: entry.pluginId
            mapCatalogShelf(
                pluginId = entry.pluginId,
                providerName = providerName,
                shelf = entry.shelf,
                index = idx,
                transientOut = transientToCache,
            )
        }
        val committed = synchronized(stateLock) {
            if (!attached || attachEpoch != epoch) {
                false
            } else {
                for ((key, value) in transientToCache) {
                    cachedTracks[key] = value
                }
                true
            }
        }
        if (!committed) return null
        return HostHomeSnapshot(
            version = snap.version.toCatalogNonNegativeLong(),
            resumeItems = snap.resumeItems.map { it.item.toCatalogTrack() },
            randomPick = snap.randomPick?.toCatalogTrack(),
            shelves = shelves,
            problem = null,
        )
    }

    private fun mapCatalogShelf(
        pluginId: String,
        providerName: String,
        shelf: FfiCatalogShelf,
        index: Int,
        transientOut: MutableList<Pair<CatalogItemKey, CachedCatalogTrack>>,
    ): HostHomeShelf {
        val items = shelf.items.mapNotNull { ref ->
            val kind = parseCatalogKind(ref.kind) ?: return@mapNotNull null
            if (kind == HostCatalogKind.TRACK && ref.providerId.isNotBlank()) {
                transientOut.add(
                    CatalogItemKey(pluginId, ref.providerId) to
                        CachedCatalogTrack.Transient(ref.toRemoteSearchHit(pluginId, providerName)),
                )
            }
            HostHomeShelfItem(
                pluginId = pluginId,
                providerId = ref.providerId,
                kind = kind,
                title = ref.title,
                subtitle = ref.subtitle,
                // Security invariant: register raw artworkUrl behind an opaque
                // `media:remote:<token>` ref so raw URLs never cross Pigeon.
                artworkAsset = remoteArtwork.register(pluginId, ref.artworkUrl),
                explicit = ref.explicit == true,
            )
        }
        val shelfId = shelf.id?.takeIf { it.isNotBlank() } ?: "$pluginId-shelf-$index"
        return HostHomeShelf(
            id = shelfId,
            pluginId = pluginId,
            providerName = providerName,
            title = shelf.title,
            subtitle = shelf.subtitle,
            items = items,
        )
    }

    private fun hasActiveOrCompletedDownload(
        host: VehicouleHostInterface,
        mediaId: String,
    ): Boolean = runCatching {
        host.listDownloads(FfiUniverse.MUSIC, null).any {
            it.mediaId == mediaId && (
                it.status == FfiDownloadStatus.QUEUED ||
                    it.status == FfiDownloadStatus.DOWNLOADING ||
                    it.status == FfiDownloadStatus.COMPLETED
                )
        }
    }.getOrDefault(false)

    private fun readDownloadStateForMedia(
        host: VehicouleHostInterface,
        mediaId: String,
    ): HostDownloadState {
        val records = host.listDownloads(FfiUniverse.MUSIC, null)
            .filter { it.mediaId == mediaId }
        if (records.isEmpty()) return emptyDownload()

        // Prefer live transfer state over completed copy so active/failed rows
        // carry exact Rust-computed versions and cancellability.
        val transfer = findOfflineEntry(host, transfers = true, mediaId = mediaId)
        if (transfer != null) return transfer.toHostDownloadState()

        val completed = findOfflineEntry(host, transfers = false, mediaId = mediaId)
        if (completed != null) return completed.toHostDownloadState()

        val latest = records.maxBy { it.updatedAtMs }
        return latest.toFallbackDownloadState()
    }

    private fun findOfflineEntry(
        host: VehicouleHostInterface,
        transfers: Boolean,
        mediaId: String,
    ): FfiOfflineEntry? {
        for (pageIndex in 0 until MAX_OFFLINE_SCAN_PAGES) {
            val offset = (pageIndex * OFFLINE_SCAN_PAGE_SIZE).toUInt()
            val page = host.offlinePage(transfers, offset, OFFLINE_SCAN_PAGE_SIZE.toUInt())
            val hit = page.firstOrNull { it.item.id == mediaId }
            if (hit != null) return hit
            if (page.size < OFFLINE_SCAN_PAGE_SIZE) break
        }
        return null
    }

    private fun disconnectedHome() = errorHome(HostCatalogProblem.DISCONNECTED)

    private fun errorHome(problem: HostCatalogProblem) = HostHomeSnapshot(
        version = 0L,
        resumeItems = emptyList(),
        randomPick = null,
        shelves = emptyList(),
        problem = problem,
    )

    private fun errorDetail(problem: HostCatalogProblem) = HostCatalogDetailResult(
        pluginId = null,
        providerId = null,
        providerName = null,
        kind = null,
        title = null,
        subtitle = null,
        artworkAsset = null,
        tracks = emptyList(),
        problem = problem,
    )

    private fun emptyDownload() = HostDownloadState(
        phase = HostDownloadPhase.NONE,
        downloadId = null,
        version = null,
        bytesDownloaded = 0L,
        totalBytes = null,
        reclaimableBytes = 0L,
        problem = null,
    )

    private fun disconnectedDownload() = failedDownload(HostCatalogProblem.DISCONNECTED)

    private fun failedDownload(problem: HostCatalogProblem) = HostDownloadState(
        phase = HostDownloadPhase.FAILED,
        downloadId = null,
        version = null,
        bytesDownloaded = 0L,
        totalBytes = null,
        reclaimableBytes = 0L,
        problem = problem,
    )

    companion object {
        internal const val MAX_CACHED_CATALOG_ITEMS = 256
        private const val OFFLINE_SCAN_PAGE_SIZE = 100
        private const val MAX_OFFLINE_SCAN_PAGES = 50
    }
}

private fun ULong.toCatalogNonNegativeLong(): Long = minOf(this, Long.MAX_VALUE.toULong()).toLong()

private fun parseCatalogKind(raw: String): HostCatalogKind? = when (raw.lowercase()) {
    "track" -> HostCatalogKind.TRACK
    "album" -> HostCatalogKind.ALBUM
    "artist" -> HostCatalogKind.ARTIST
    "playlist" -> HostCatalogKind.PLAYLIST
    else -> null
}

private fun FfiMediaItem.toCatalogTrack(): Track = Track(
    id = id,
    title = title,
    artist = artists.filter { it.isNotBlank() }.joinToString(", "),
    liked = liked,
    artworkAsset = artworkRefFor(id, artworkUrl),
    discNumber = discNumber?.toLong(),
    trackNumber = trackNumber?.toLong(),
)

private fun FfiCatalogItemRef.toRemoteSearchHit(
    pluginId: String,
    providerName: String,
): FfiRemoteSearchHit {
    val now = System.currentTimeMillis()
    val artists = subtitle?.takeIf { it.isNotBlank() }?.let { listOf(it) } ?: emptyList()
    return FfiRemoteSearchHit(
        pluginId = pluginId,
        providerName = providerName,
        providerId = providerId,
        item = FfiMediaItem(
            id = "",
            universe = FfiUniverse.MUSIC,
            kind = FfiMediaKind.TRACK,
            title = title,
            subtitle = subtitle,
            artists = artists,
            album = null,
            albumId = null,
            trackNumber = null,
            discNumber = null,
            durationMs = null,
            isrc = null,
            artworkUrl = artworkUrl,
            artworkPluginId = if (artworkUrl.isNullOrBlank()) null else pluginId,
            explicit = explicit == true,
            liked = false,
            likedAtMs = null,
            createdAtMs = now,
            updatedAtMs = now,
        ),
        previewUrl = null,
    )
}

private fun FfiDownloadStatus.toHostDownloadPhase(): HostDownloadPhase = when (this) {
    FfiDownloadStatus.QUEUED -> HostDownloadPhase.QUEUED
    FfiDownloadStatus.DOWNLOADING -> HostDownloadPhase.DOWNLOADING
    FfiDownloadStatus.COMPLETED -> HostDownloadPhase.COMPLETED
    FfiDownloadStatus.FAILED -> HostDownloadPhase.FAILED
    FfiDownloadStatus.CANCELLED -> HostDownloadPhase.NONE
}

private fun FfiOfflineEntry.toHostDownloadState(): HostDownloadState {
    val phase = status.toHostDownloadPhase()
    if (phase == HostDownloadPhase.NONE) {
        return HostDownloadState(
            phase = HostDownloadPhase.NONE,
            downloadId = null,
            version = null,
            bytesDownloaded = 0L,
            totalBytes = null,
            reclaimableBytes = 0L,
            problem = null,
        )
    }
    return HostDownloadState(
        phase = phase,
        downloadId = id,
        version = version,
        bytesDownloaded = downloadedBytes.toCatalogNonNegativeLong(),
        totalBytes = totalBytes?.toCatalogNonNegativeLong(),
        reclaimableBytes = reclaimableBytes.toCatalogNonNegativeLong(),
        problem = null,
    )
}

private fun FfiDownloadRecord.toFallbackDownloadState(): HostDownloadState {
    val phase = status.toHostDownloadPhase()
    if (phase == HostDownloadPhase.NONE) {
        return HostDownloadState(
            phase = HostDownloadPhase.NONE,
            downloadId = null,
            version = null,
            bytesDownloaded = 0L,
            totalBytes = null,
            reclaimableBytes = 0L,
            problem = null,
        )
    }
    return HostDownloadState(
        phase = phase,
        downloadId = id,
        version = null,
        bytesDownloaded = downloadedBytes.toCatalogNonNegativeLong(),
        totalBytes = totalBytes?.toCatalogNonNegativeLong(),
        reclaimableBytes = downloadedBytes.toCatalogNonNegativeLong(),
        problem = null,
    )
}

private fun FfiException.toCatalogProblem(): HostCatalogProblem = when (this) {
    is FfiException.Offline -> HostCatalogProblem.OFFLINE
    is FfiException.UpstreamTimeout,
    is FfiException.DeadlineExceeded,
    -> HostCatalogProblem.TIMEOUT
    is FfiException.NotFound,
    is FfiException.NotInstalled,
    is FfiException.NoActiveProvider,
    is FfiException.NoMatch,
    is FfiException.MatchNeedsReview,
    is FfiException.Revoked,
    is FfiException.PolicyDenied,
    -> HostCatalogProblem.UNAVAILABLE
    else -> HostCatalogProblem.FAILED
}
