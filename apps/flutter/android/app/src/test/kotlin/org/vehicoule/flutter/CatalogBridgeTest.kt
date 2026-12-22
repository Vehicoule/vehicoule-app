package org.vehicoule.flutter

import io.flutter.plugin.common.BinaryMessenger
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Runnable
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiCatalogCollectionPage
import org.vehicoule.ffi.FfiCatalogHomePage
import org.vehicoule.ffi.FfiCatalogItemRef
import org.vehicoule.ffi.FfiCatalogShelf
import org.vehicoule.ffi.FfiDownloadRecord
import org.vehicoule.ffi.FfiDownloadStatus
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiHomeCatalogShelf
import org.vehicoule.ffi.FfiHomeResumeEntry
import org.vehicoule.ffi.FfiHomeSnapshot
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiOfflineAction
import org.vehicoule.ffi.FfiOfflineEntry
import org.vehicoule.ffi.FfiPlaybackProgress
import org.vehicoule.ffi.FfiPluginCatalogState
import org.vehicoule.ffi.FfiPluginInfo
import org.vehicoule.ffi.FfiRemoteSearchHit
import org.vehicoule.ffi.FfiSnapshotKind
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.ffi.VehicouleHostInterface
import kotlin.coroutines.ContinuationInterceptor
import kotlin.coroutines.CoroutineContext

class CatalogBridgeTest {
    @OptIn(ExperimentalCoroutinesApi::class)
    private inline fun withMainDispatcher(dispatcher: CoroutineDispatcher, block: () -> Unit) {
        Dispatchers.setMain(dispatcher)
        try {
            block()
        } finally {
            Dispatchers.resetMain()
        }
    }

    private class RecordingDispatcher(private val delegate: CoroutineDispatcher) : CoroutineDispatcher() {
        var dispatches = 0
        override fun dispatch(context: CoroutineContext, block: Runnable) {
            dispatches++
            delegate.dispatch(context, block)
        }
    }

    private inner class FakeCatalogRuntime(
        override val executor: CoroutineDispatcher,
        override val io: CoroutineDispatcher,
    ) : PlaybackRuntime {
        override val changes = PlaybackChanges()
        override val preview: List<String> = emptyList()
        override val playbackGeneration: Any? = null

        var plugins: List<FfiPluginInfo> = emptyList()
        var homeSnap: FfiHomeSnapshot = FfiHomeSnapshot(
            universe = FfiUniverse.MUSIC,
            resumeItems = emptyList(),
            randomPick = null,
            recentItems = emptyList(),
            catalogShelves = emptyList(),
            version = 1uL,
        )
        var refreshHandler: (FfiUniverse, String?) -> FfiHomeSnapshot = { _, _ -> homeSnap }
        var catalogHomeHandler: (String?, FfiUniverse, String?, String?) -> FfiCatalogHomePage = { pid, _, _, _ ->
            FfiCatalogHomePage(pluginId = pid ?: "unknown", shelves = emptyList(), continuation = null)
        }
        var catalogAlbumHandler: (String?, String, String?) -> FfiCatalogCollectionPage = { _, id, _ ->
            FfiCatalogCollectionPage(id, "Album", null, null, null, null, emptyList(), emptyList(), null)
        }
        var mediaById = mutableMapOf<String, FfiMediaItem>()
        var saveHandler: (FfiRemoteSearchHit) -> FfiMediaItem = { hit ->
            val saved = hit.item.copy(id = "saved-${hit.providerId}")
            mediaById[saved.id] = saved
            saved
        }
        var downloads = mutableListOf<FfiDownloadRecord>()
        var transferEntries = mutableListOf<FfiOfflineEntry>()
        var completedEntries = mutableListOf<FfiOfflineEntry>()
        var downloadTrackHandler: (String) -> FfiDownloadRecord = { mediaId ->
            val rec = FfiDownloadRecord(
                id = "dl-$mediaId",
                mediaId = mediaId,
                pluginId = "plug-a",
                providerItemId = "prov-$mediaId",
                sourceUrl = "https://cdn.example/secret-$mediaId.flac",
                localPath = "/tmp/secret/$mediaId.flac",
                totalBytes = 4096uL,
                downloadedBytes = 4096uL,
                etag = "\"e1\"",
                lastModified = null,
                sha256 = null,
                status = FfiDownloadStatus.COMPLETED,
                errorCode = null,
                updatedAtMs = 2L,
            )
            downloads.removeAll { it.mediaId == mediaId }
            downloads.add(rec)
            val item = mediaById[mediaId] ?: sampleItem(mediaId, "Track", null)
            completedEntries.removeAll { it.item.id == mediaId }
            completedEntries.add(
                FfiOfflineEntry(
                    id = rec.id,
                    version = "v-completed-$mediaId",
                    item = item,
                    status = FfiDownloadStatus.COMPLETED,
                    downloadedBytes = 4096uL,
                    totalBytes = 4096uL,
                    reclaimableBytes = 4096uL,
                    playable = true,
                    canCancel = false,
                    canRetry = false,
                    canRemove = true,
                ),
            )
            rec
        }
        var manageHandler: (String, String, FfiOfflineAction) -> Boolean = { id, version, action ->
            when (action) {
                FfiOfflineAction.REMOVE -> {
                    val removed = completedEntries.removeAll { it.id == id && it.version == version }
                    if (removed) downloads.removeAll { it.id == id }
                    removed
                }
                FfiOfflineAction.CANCEL -> {
                    val cancelled = transferEntries.removeAll { it.id == id && it.version == version }
                    if (cancelled) downloads.removeAll { it.id == id }
                    cancelled
                }
                FfiOfflineAction.RETRY -> false
            }
        }
        var cancelHomeCalls = 0
        var cancelForMediaCalls = 0
        val savedHits = mutableListOf<FfiRemoteSearchHit>()
        val catalogHomeOrder = mutableListOf<String>()

        override val host: VehicouleHostInterface =
            object : VehicouleHostInterface by unsupportedHostProxy() {
                override fun pluginCatalogState(): FfiPluginCatalogState = FfiPluginCatalogState(
                    firstRunComplete = true,
                    catalogUrl = null,
                    defaultCatalogUrl = "https://example.invalid/index.json",
                    plugins = plugins,
                    pendingUpdateCount = 0u,
                )

                override fun homeSnapshot(): FfiHomeSnapshot = homeSnap

                override fun refreshHome(universe: FfiUniverse, locale: String?): FfiHomeSnapshot =
                    refreshHandler(universe, locale)

                override fun cancelHomeRefresh() {
                    cancelHomeCalls++
                }

                override fun catalogHome(
                    pluginId: String?,
                    universe: FfiUniverse,
                    locale: String?,
                    continuation: String?,
                ): FfiCatalogHomePage {
                    if (pluginId != null) catalogHomeOrder.add(pluginId)
                    return catalogHomeHandler(pluginId, universe, locale, continuation)
                }

                override fun catalogAlbum(
                    pluginId: String?,
                    providerAlbumId: String,
                    locale: String?,
                ): FfiCatalogCollectionPage = catalogAlbumHandler(pluginId, providerAlbumId, locale)

                override fun getMediaItem(mediaId: String): FfiMediaItem? = mediaById[mediaId]

                override fun saveSearchHit(hit: FfiRemoteSearchHit): FfiMediaItem {
                    savedHits.add(hit)
                    return saveHandler(hit)
                }

                override fun listDownloads(
                    universe: FfiUniverse?,
                    status: FfiDownloadStatus?,
                ): List<FfiDownloadRecord> = downloads.toList()

                override fun offlinePage(
                    transfers: Boolean,
                    offset: UInt,
                    limit: UInt,
                ): List<FfiOfflineEntry> {
                    val src = if (transfers) transferEntries else completedEntries
                    val start = offset.toInt().coerceAtMost(src.size)
                    val end = (start + limit.toInt()).coerceAtMost(src.size)
                    return src.subList(start, end)
                }

                override fun downloadSavedTrack(mediaId: String): FfiDownloadRecord =
                    downloadTrackHandler(mediaId)

                override fun manageDownload(
                    id: String,
                    version: String,
                    action: FfiOfflineAction,
                ): Boolean = manageHandler(id, version, action)

                override fun cancelDownloadsForMedia(mediaId: String): Boolean {
                    cancelForMediaCalls++
                    transferEntries.removeAll { it.item.id == mediaId }
                    downloads.removeAll { it.mediaId == mediaId }
                    return true
                }
            }

        override suspend fun maintainConnection(onConnected: () -> Unit, onDisconnected: () -> Unit) = Unit
    }

    private fun unsupportedHostProxy(): VehicouleHostInterface =
        Proxy.newProxyInstance(
            VehicouleHostInterface::class.java.classLoader,
            arrayOf(VehicouleHostInterface::class.java),
        ) { _, method, _ ->
            throw UnsupportedOperationException("Unexpected host call: ${method.name}")
        } as VehicouleHostInterface

    private fun noopMessenger(): BinaryMessenger = object : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) = Unit
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
    }

    private fun sampleItem(id: String, title: String, artworkUrl: String?) = FfiMediaItem(
        id = id,
        universe = FfiUniverse.MUSIC,
        kind = FfiMediaKind.TRACK,
        title = title,
        subtitle = null,
        artists = listOf("Artist"),
        album = "Album",
        albumId = null,
        trackNumber = 1u,
        discNumber = 1u,
        durationMs = 180_000uL,
        isrc = null,
        artworkUrl = artworkUrl,
        artworkPluginId = null,
        explicit = false,
        liked = false,
        likedAtMs = null,
        createdAtMs = 1L,
        updatedAtMs = 1L,
    )

    private fun pluginInfo(id: String, name: String, active: Boolean = true, catalog: Boolean = true) =
        FfiPluginInfo(
            id = id,
            name = name,
            version = "1.0.0",
            contractVersion = "1.1",
            universes = listOf("music"),
            capabilities = if (catalog) listOf("catalog", "stream") else listOf("lyrics"),
            enabled = active,
            active = active,
            updateAvailableVersion = null,
        )

    @Test
    fun homeSnapshotRunsOnIoAndNeverLeaksRawUrls() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val executor = RecordingDispatcher(current)
        val io = RecordingDispatcher(current)
        val runtime = FakeCatalogRuntime(executor, io)
        val messenger = noopMessenger()
        val bridge = CatalogBridge(runtime)

        runtime.plugins = listOf(pluginInfo("plug-a", "Bandcamp"))
        val resumeItem = sampleItem("local-1", "Saved Track", "https://cdn.example/secret-resume.jpg")
        runtime.homeSnap = FfiHomeSnapshot(
            universe = FfiUniverse.MUSIC,
            resumeItems = listOf(
                FfiHomeResumeEntry(
                    item = resumeItem,
                    progress = FfiPlaybackProgress("local-1", 10_000uL, 180_000uL, false, 1L),
                ),
            ),
            randomPick = sampleItem("local-2", "Pick", "/data/private/cover.png"),
            recentItems = emptyList(),
            catalogShelves = listOf(
                FfiHomeCatalogShelf(
                    pluginId = "plug-a",
                    shelf = FfiCatalogShelf(
                        id = "featured",
                        title = "Featured",
                        subtitle = "Fresh",
                        items = listOf(
                            FfiCatalogItemRef(
                                providerId = "prov-1",
                                kind = "track",
                                title = "Remote Track",
                                subtitle = "Remote Artist",
                                artworkUrl = "https://cdn.example/raw-url.jpg",
                                explicit = true,
                            ),
                            FfiCatalogItemRef(
                                providerId = "prov-unknown",
                                kind = "podcast",
                                title = "Should Be Dropped",
                                subtitle = null,
                                artworkUrl = "https://cdn.example/drop.jpg",
                                explicit = false,
                            ),
                        ),
                    ),
                ),
            ),
            version = 7uL,
        )

        withMainDispatcher(Dispatchers.Unconfined) {
            bridge.attach(messenger)
            val snap = bridge.homeSnapshot()
            assertNull(snap.problem)
            assertEquals(7L, snap.version)
            assertEquals("media:local-1", snap.resumeItems.single().artworkAsset)
            assertEquals("media:local-2", snap.randomPick?.artworkAsset)
            assertEquals(1, snap.shelves.size)
            assertEquals("Bandcamp", snap.shelves.single().providerName)
            assertEquals(1, snap.shelves.single().items.size)
            assertEquals("prov-1", snap.shelves.single().items.single().providerId)
            // Transient shelf items must NEVER emit raw URLs; they emit opaque media:remote:<hex> refs.
            val shelfArt = snap.shelves.single().items.single().artworkAsset
            assertTrue("expected opaque remote ref, got $shelfArt", shelfArt?.startsWith("media:remote:") == true)
            assertTrue("raw URL leaked: $shelfArt", shelfArt?.contains("cdn.example") != true)
            assertEquals(0, executor.dispatches)
            assertTrue(io.dispatches > 0)

            // Ingest cached transient track without passing any URL from Dart.
            val ingested = bridge.ingestCatalogTrack("plug-a", "prov-1")
            assertNull(ingested.problem)
            assertEquals("saved-prov-1", ingested.track?.id)
            assertEquals("media:saved-prov-1", ingested.track?.artworkAsset)
            assertEquals("https://cdn.example/raw-url.jpg", runtime.savedHits.single().item.artworkUrl)

            val ioBeforeDetach = io.dispatches
            bridge.detach(messenger)
            yield()
            assertTrue(io.dispatches > ioBeforeDetach)
            assertEquals(1, runtime.cancelHomeCalls)
            val afterDetach = bridge.ingestCatalogTrack("plug-a", "prov-1")
            assertEquals(HostCatalogProblem.DISCONNECTED, afterDetach.problem)
        }
    }

    @Test
    fun catalogHomeFansOutDeterministicallyAndSurvivesPartialFailure() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val executor = RecordingDispatcher(current)
        val io = RecordingDispatcher(current)
        val runtime = FakeCatalogRuntime(executor, io)
        val messenger = noopMessenger()
        val remoteArtwork = RemoteArtworkRegistry()
        val bridge = CatalogBridge(runtime, remoteArtwork)

        runtime.plugins = listOf(
            pluginInfo("plug-z", "Zeta"),
            pluginInfo("plug-a", "Alpha"),
            pluginInfo("plug-lyrics", "LyricsOnly", catalog = false),
            pluginInfo("plug-disabled", "Disabled", active = false),
        )
        runtime.catalogHomeHandler = { pid, _, _, _ ->
            if (pid == "plug-a") {
                throw FfiException.Offline(detail = "alpha down")
            }
            FfiCatalogHomePage(
                pluginId = pid!!,
                shelves = listOf(
                    FfiCatalogShelf(
                        id = "s1",
                        title = "Top Picks",
                        subtitle = null,
                        items = listOf(
                            FfiCatalogItemRef("t1", "track", "Zeta Song", "Z Artist", "https://z.example/a.jpg", false),
                        ),
                    ),
                ),
                continuation = null,
            )
        }

        withMainDispatcher(Dispatchers.Unconfined) {
            bridge.attach(messenger)
            val res = bridge.catalogHome("en")
            assertEquals(listOf("plug-a", "plug-z"), runtime.catalogHomeOrder)
            assertNull(res.problem)
            assertEquals(1, res.shelves.size)
            assertEquals("Zeta", res.shelves.single().providerName)
            val artRef = res.shelves.single().items.single().artworkAsset
            assertTrue("expected opaque remote ref, got $artRef", artRef?.startsWith("media:remote:") == true)
            val token = artRef!!.removePrefix("media:")
            assertEquals(
                RemoteArtworkTarget(pluginId = "plug-z", url = "https://z.example/a.jpg"),
                remoteArtwork.resolve(token),
            )
            bridge.detach(messenger)
        }
    }

    @Test
    fun catalogHomeSurfacesProblemWhenAllPluginsFail() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val runtime = FakeCatalogRuntime(RecordingDispatcher(current), RecordingDispatcher(current))
        val messenger = noopMessenger()
        val bridge = CatalogBridge(runtime)

        runtime.plugins = listOf(pluginInfo("plug-a", "Alpha"), pluginInfo("plug-b", "Beta"))
        runtime.catalogHomeHandler = { pid, _, _, _ ->
            if (pid == "plug-a") {
                throw FfiException.Offline(detail = "offline")
            }
            throw FfiException.UpstreamTimeout(detail = "timeout")
        }

        withMainDispatcher(Dispatchers.Unconfined) {
            bridge.attach(messenger)
            val res = bridge.catalogHome("en")
            assertTrue(res.shelves.isEmpty())
            assertEquals(HostCatalogProblem.TIMEOUT, res.problem)
            bridge.detach(messenger)
        }
    }

    @Test
    fun catalogDetailUsesOpaqueMediaRefsAndDownloadLifecycleWorks() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val executor = RecordingDispatcher(current)
        val io = RecordingDispatcher(current)
        val runtime = FakeCatalogRuntime(executor, io)
        val messenger = noopMessenger()
        val remoteArtwork = RemoteArtworkRegistry()
        val bridge = CatalogBridge(runtime, remoteArtwork)

        runtime.plugins = listOf(pluginInfo("plug-a", "Source A"))
        val savedTrack = sampleItem("track-42", "Detail Track", "https://cdn.example/track42.jpg")
        runtime.mediaById["track-42"] = savedTrack
        runtime.catalogAlbumHandler = { _, id, _ ->
            FfiCatalogCollectionPage(
                providerId = id,
                title = "Detail Album",
                subtitle = "Artist",
                year = 2025u,
                artworkUrl = "https://cdn.example/raw-album.jpg",
                description = null,
                tracks = listOf(savedTrack),
                shelves = emptyList(),
                continuation = null,
            )
        }

        withMainDispatcher(Dispatchers.Unconfined) {
            bridge.attach(messenger)
            val detail = bridge.catalogDetail("plug-a", "alb-1", HostCatalogKind.ALBUM, "fr")
            assertNull(detail.problem)
            assertEquals("Source A", detail.providerName)
            // Must emit opaque media:remote:<hex> ref for page header artwork, never the raw URL.
            val headerRef = detail.artworkAsset
            assertTrue("expected opaque remote header ref, got $headerRef", headerRef?.startsWith("media:remote:") == true)
            assertTrue("raw URL leaked: $headerRef", headerRef?.contains("cdn.example") != true)
            assertEquals(
                RemoteArtworkTarget(pluginId = "plug-a", url = "https://cdn.example/raw-album.jpg"),
                remoteArtwork.resolve(headerRef!!.removePrefix("media:")),
            )
            assertEquals("media:track-42", detail.tracks.single().artworkAsset)

            // Detail track resolves directly from SQLite without re-saving.
            val ingested = bridge.ingestCatalogTrack("plug-a", "track-42")
            assertNull(ingested.problem)
            assertEquals("track-42", ingested.track?.id)
            assertTrue(runtime.savedHits.isEmpty())

            // Download lifecycle: none -> completed -> removed.
            assertEquals(HostDownloadPhase.NONE, bridge.trackDownloadState("track-42").phase)
            val started = bridge.startTrackDownload("track-42")
            assertEquals(HostDownloadPhase.COMPLETED, started.phase)
            assertEquals("v-completed-track-42", started.version)
            assertEquals(4096L, started.reclaimableBytes)

            // Stale version on remove returns UNAVAILABLE without deleting the entry.
            val staleRemove = bridge.removeTrackOfflineCopy("track-42", started.downloadId!!, "wrong-version")
            assertEquals(HostCatalogProblem.UNAVAILABLE, staleRemove.problem)
            assertEquals(HostDownloadPhase.COMPLETED, staleRemove.phase)

            val removed = bridge.removeTrackOfflineCopy("track-42", started.downloadId, started.version!!)
            assertNull(removed.problem)
            assertEquals(HostDownloadPhase.NONE, removed.phase)
            bridge.detach(messenger)
        }
    }

    @Test
    fun ingestCacheMissAndLruEviction() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val runtime = FakeCatalogRuntime(RecordingDispatcher(current), RecordingDispatcher(current))
        val messenger = noopMessenger()
        val bridge = CatalogBridge(runtime)

        runtime.plugins = listOf(pluginInfo("plug-a", "Alpha"))
        val total = CatalogBridge.MAX_CACHED_CATALOG_ITEMS + 10
        runtime.homeSnap = runtime.homeSnap.copy(
            catalogShelves = listOf(
                FfiHomeCatalogShelf(
                    pluginId = "plug-a",
                    shelf = FfiCatalogShelf(
                        id = "many",
                        title = "Many",
                        subtitle = null,
                        items = (0 until total).map { i ->
                            FfiCatalogItemRef("item-$i", "track", "Song $i", "Artist", null, false)
                        },
                    ),
                ),
            ),
        )

        withMainDispatcher(Dispatchers.Unconfined) {
            bridge.attach(messenger)
            // Cache miss while attached -> UNAVAILABLE.
            val miss = bridge.ingestCatalogTrack("plug-a", "never-seen")
            assertEquals(HostCatalogProblem.UNAVAILABLE, miss.problem)

            bridge.homeSnapshot()
            // Oldest entry (item-0) evicted beyond MAX_CACHED_CATALOG_ITEMS.
            val evicted = bridge.ingestCatalogTrack("plug-a", "item-0")
            assertEquals(HostCatalogProblem.UNAVAILABLE, evicted.problem)
            // Newest entry remains cached and ingests cleanly.
            val fresh = bridge.ingestCatalogTrack("plug-a", "item-${total - 1}")
            assertNull(fresh.problem)
            assertEquals("saved-item-${total - 1}", fresh.track?.id)
            bridge.detach(messenger)
        }
    }

    @Test
    fun concurrentTransientIngestDeduplicatesSaveSearchHit() = runBlocking {
        val runtime = FakeCatalogRuntime(Dispatchers.IO, Dispatchers.IO)
        val messenger = noopMessenger()
        val bridge = CatalogBridge(runtime)
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val calls = AtomicInteger(0)

        runtime.plugins = listOf(pluginInfo("plug-a", "Alpha"))
        runtime.homeSnap = runtime.homeSnap.copy(
            catalogShelves = listOf(
                FfiHomeCatalogShelf(
                    pluginId = "plug-a",
                    shelf = FfiCatalogShelf(
                        id = "s1",
                        title = "Shelf",
                        subtitle = null,
                        items = listOf(FfiCatalogItemRef("dup-1", "track", "Song", "Artist", null, false)),
                    ),
                ),
            ),
        )
        runtime.saveHandler = { hit ->
            calls.incrementAndGet()
            entered.countDown()
            release.await(2, TimeUnit.SECONDS)
            val saved = hit.item.copy(id = "saved-${hit.providerId}")
            runtime.mediaById[saved.id] = saved
            saved
        }

        withMainDispatcher(Dispatchers.Unconfined) {
            bridge.attach(messenger)
            bridge.homeSnapshot()
            val first = async(Dispatchers.IO) { bridge.ingestCatalogTrack("plug-a", "dup-1") }
            assertTrue(entered.await(2, TimeUnit.SECONDS))
            val second = async(Dispatchers.IO) { bridge.ingestCatalogTrack("plug-a", "dup-1") }
            // Give second caller a moment to attach to activeIngests before releasing.
            Thread.sleep(50)
            release.countDown()
            val r1 = first.await()
            val r2 = second.await()
            assertEquals(1, calls.get())
            assertNull(r1.problem)
            assertNull(r2.problem)
            assertEquals("saved-dup-1", r1.track?.id)
            assertEquals("saved-dup-1", r2.track?.id)
            bridge.detach(messenger)
        }
    }

    @Test
    fun startDownloadDeduplicatesIgnoresUnrelatedLibraryChangeAndSurfacesFailure() = runBlocking {
        val runtime = FakeCatalogRuntime(Dispatchers.IO, Dispatchers.IO)
        val messenger = noopMessenger()
        val bridge = CatalogBridge(runtime)

        // 1. Concurrent dedup + unrelated library bump ignored until mediaId download row appears.
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val downloadCalls = AtomicInteger(0)
        runtime.mediaById["track-9"] = sampleItem("track-9", "Nine", null)
        runtime.downloadTrackHandler = { mediaId ->
            downloadCalls.incrementAndGet()
            entered.countDown()
            release.await(2, TimeUnit.SECONDS)
            val rec = FfiDownloadRecord(
                id = "dl-$mediaId",
                mediaId = mediaId,
                pluginId = "plug-a",
                providerItemId = "prov-$mediaId",
                sourceUrl = "https://cdn.example/secret.flac",
                localPath = "/tmp/secret.flac",
                totalBytes = 2048uL,
                downloadedBytes = 1024uL,
                etag = null,
                lastModified = null,
                sha256 = null,
                status = FfiDownloadStatus.DOWNLOADING,
                errorCode = null,
                updatedAtMs = 5L,
            )
            runtime.downloads.add(rec)
            runtime.transferEntries.add(
                FfiOfflineEntry(
                    id = rec.id,
                    version = "v-xfer-9",
                    item = runtime.mediaById[mediaId]!!,
                    status = FfiDownloadStatus.DOWNLOADING,
                    downloadedBytes = 1024uL,
                    totalBytes = 2048uL,
                    reclaimableBytes = 0uL,
                    playable = false,
                    canCancel = true,
                    canRetry = false,
                    canRemove = false,
                ),
            )
            runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
            rec
        }

        withMainDispatcher(Dispatchers.Unconfined) {
            bridge.attach(messenger)
            val first = async(Dispatchers.IO) { bridge.startTrackDownload("track-9") }
            assertTrue(entered.await(2, TimeUnit.SECONDS))
            // Unrelated library bump before download row exists must NOT prematurely unblock startTrackDownload.
            runtime.changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
            val second = async(Dispatchers.IO) { bridge.startTrackDownload("track-9") }
            Thread.sleep(50)
            release.countDown()
            val s1 = first.await()
            val s2 = second.await()
            assertEquals(1, downloadCalls.get())
            assertEquals(HostDownloadPhase.DOWNLOADING, s1.phase)
            assertEquals(HostDownloadPhase.DOWNLOADING, s2.phase)

            // 2. Stale version on cancel falls back to cancelDownloadsForMedia.
            val cancelled = bridge.cancelTrackDownload("track-9", "dl-track-9", "stale-v")
            assertEquals(1, runtime.cancelForMediaCalls)
            assertEquals(HostDownloadPhase.NONE, cancelled.phase)

            // 3. Failure path surfaces problem.
            runtime.downloadTrackHandler = { throw FfiException.Offline(detail = "no net") }
            val failed = bridge.startTrackDownload("track-9")
            assertEquals(HostDownloadPhase.FAILED, failed.phase)
            assertEquals(HostCatalogProblem.OFFLINE, failed.problem)
            bridge.detach(messenger)
        }
    }

    @Test
    fun playbackChangesTracksHomeSnapshotVersionMonotonically() {
        val changes = PlaybackChanges()
        assertEquals(0L to 0L, changes.home.value)
        changes.onSnapshotChanged(FfiSnapshotKind.HOME, 42uL)
        assertEquals(1L to 42L, changes.home.value)
        // Repeating the same Rust version still bumps the sequence counter so no event is conflated.
        changes.onSnapshotChanged(FfiSnapshotKind.HOME, 42uL)
        assertEquals(2L to 42L, changes.home.value)
    }
}
