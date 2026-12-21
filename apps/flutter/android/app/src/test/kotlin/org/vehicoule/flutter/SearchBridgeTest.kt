package org.vehicoule.flutter

import io.flutter.plugin.common.BinaryMessenger
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Runnable
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiFailedProvider
import org.vehicoule.ffi.FfiLyricMatch
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiRemoteSearchHit
import org.vehicoule.ffi.FfiUnifiedSearchResults
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.ffi.VehicouleHostInterface
import kotlin.coroutines.ContinuationInterceptor
import kotlin.coroutines.CoroutineContext

class SearchBridgeTest {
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

    private class GatedDispatcher(private val delegate: CoroutineDispatcher) : CoroutineDispatcher() {
        private var pausePending = false
        private var paused: CompletableDeferred<Unit>? = null
        private val held = ArrayDeque<Pair<CoroutineContext, Runnable>>()

        fun pauseNext() {
            pausePending = true
            paused = CompletableDeferred()
        }

        suspend fun awaitPaused() {
            paused?.await()
        }

        fun release() {
            pausePending = false
            paused?.complete(Unit)
            while (held.isNotEmpty()) {
                val (context, block) = held.removeFirst()
                delegate.dispatch(context, block)
            }
        }

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            if (pausePending) {
                pausePending = false
                held.addLast(context to block)
                paused?.complete(Unit)
            } else {
                delegate.dispatch(context, block)
            }
        }
    }

    private class FakeSearchRuntime(
        override val executor: CoroutineDispatcher,
        override val io: CoroutineDispatcher,
    ) : PlaybackRuntime {
        override val changes = PlaybackChanges()
        override val preview: List<String> = emptyList()
        override val playbackGeneration: Any? = null

        var unifiedHandler: (String, FfiUniverse, FfiMediaKind?, UInt, Boolean) -> FfiUnifiedSearchResults =
            { query, _, _, _, _ ->
                FfiUnifiedSearchResults(query, emptyList(), emptyList(), emptyList(), emptyList())
            }
        var localHandler: (String, FfiUniverse?, FfiMediaKind?, UInt) -> List<FfiMediaItem> =
            { _, _, _, _ -> emptyList() }
        var saveHandler: (FfiRemoteSearchHit) -> FfiMediaItem = { hit -> hit.item.copy(id = "saved-1") }
        var cancelCalls = 0
        val savedHits = mutableListOf<FfiRemoteSearchHit>()

        override val host: VehicouleHostInterface =
            object : VehicouleHostInterface by unsupportedHostProxy() {
                override fun searchUnified(
                    query: String,
                    universe: FfiUniverse,
                    kind: FfiMediaKind?,
                    limit: UInt,
                    includeLyricsSearch: Boolean,
                ): FfiUnifiedSearchResults = unifiedHandler(query, universe, kind, limit, includeLyricsSearch)

                override fun searchLocal(
                    query: String,
                    universe: FfiUniverse?,
                    kind: FfiMediaKind?,
                    limit: UInt,
                ): List<FfiMediaItem> = localHandler(query, universe, kind, limit)

                override fun cancelSearch() {
                    cancelCalls++
                }

                override fun saveSearchHit(hit: FfiRemoteSearchHit): FfiMediaItem {
                    savedHits += hit
                    return saveHandler(hit)
                }
            }

        override suspend fun maintainConnection(onConnected: () -> Unit, onDisconnected: () -> Unit) = Unit
    }

    private companion object {
        fun unsupportedHostProxy(): VehicouleHostInterface = Proxy.newProxyInstance(
            VehicouleHostInterface::class.java.classLoader,
            arrayOf(VehicouleHostInterface::class.java),
        ) { _, method, _ ->
            throw UnsupportedOperationException("Unexpected host call: ${method.name}")
        } as VehicouleHostInterface

        fun dummyMessenger(): BinaryMessenger = object : BinaryMessenger {
            override fun send(channel: String, message: ByteBuffer?) = Unit
            override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
            override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
        }

        fun sampleMediaItem(
            id: String = "media-1",
            title: String = "Midnight",
            artworkUrl: String? = "https://cdn.example.invalid/cover.jpg",
            kind: FfiMediaKind = FfiMediaKind.TRACK,
        ) = FfiMediaItem(
            id = id,
            universe = FfiUniverse.MUSIC,
            kind = kind,
            title = title,
            subtitle = null,
            artists = listOf("Artist A", "Artist B"),
            album = "Album X",
            albumId = null,
            discNumber = null,
            trackNumber = null,
            durationMs = 210_000uL,
            isrc = null,
            artworkUrl = artworkUrl,
            artworkPluginId = null,
            explicit = true,
            liked = false,
            likedAtMs = null,
            createdAtMs = 1_000L,
            updatedAtMs = 1_000L,
        )
    }

    @Test
    fun `searchUnified runs on io dispatcher, strips raw urls, and caches remote hits for save`() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val exec = RecordingDispatcher(current)
        val io = RecordingDispatcher(current)
        withMainDispatcher(current) {
            val runtime = FakeSearchRuntime(executor = exec, io = io)
            val remoteHit = FfiRemoteSearchHit(
                pluginId = "org.vehicoule.ytm",
                providerName = "YouTube Music",
                providerId = "vid-42",
                item = sampleMediaItem(id = "", title = "Remote Track", artworkUrl = "https://secret.example/art.jpg"),
                previewUrl = "https://secret.example/preview.m4a",
            )
            runtime.unifiedHandler = { query, _, kind, _, includeLyrics ->
                assertEquals(FfiMediaKind.TRACK, kind)
                assertEquals(false, includeLyrics)
                FfiUnifiedSearchResults(
                    query = query,
                    localItems = listOf(sampleMediaItem(id = "local-1", artworkUrl = "embedded://sha")),
                    remoteItems = listOf(remoteHit),
                    lyricMatches = listOf(
                        FfiLyricMatch(
                            pluginId = "org.vehicoule.lrclib",
                            providerName = "LRCLIB",
                            providerId = "lyr-1",
                            title = "Midnight",
                            artists = listOf("Artist A"),
                            album = "Album X",
                            durationMs = 210_000uL,
                        ),
                    ),
                    failedProviders = listOf(FfiFailedProvider("org.vehicoule.bad", "Offline Radio")),
                )
            }
            val bridge = SearchBridge(runtime)
            bridge.attach(dummyMessenger())

            val results = bridge.searchUnified(
                "midnight",
                HostSearchUniverse.MUSIC,
                HostSearchKind.TRACKS,
                false,
            )

            assertEquals(0, exec.dispatches)
            assertTrue(io.dispatches > 0)
            assertNull(results.problem)
            assertEquals(1, results.localHits.size)
            assertEquals("media:local-1", results.localHits.single().artworkAsset)
            assertEquals(1, results.remoteHits.size)
            // Security invariant: raw artworkUrl / previewUrl never cross into Dart.
            assertNull(results.remoteHits.single().artworkAsset)
            assertEquals("YouTube Music", results.remoteHits.single().providerName)
            assertEquals(listOf("Offline Radio"), results.failedProviders)
            assertEquals("LRCLIB", results.lyricMatches.single().providerName)

            // Save resolves the authoritative cached FfiRemoteSearchHit (with its raw URLs intact host-side).
            val save = bridge.saveSearchHit("org.vehicoule.ytm", "vid-42")
            assertEquals("saved-1", save.savedId)
            assertNull(save.problem)
            assertEquals(remoteHit, runtime.savedHits.single())
        }
    }

    @Test
    fun `detach cancels in-flight search, clears remote cache, and rejects further calls`() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val gated = GatedDispatcher(current)
        withMainDispatcher(current) {
            val runtime = FakeSearchRuntime(executor = current, io = gated)
            val messenger = dummyMessenger()
            val bridge = SearchBridge(runtime)
            bridge.attach(messenger)

            gated.pauseNext()
            val pending = async {
                bridge.searchUnified("jazz", HostSearchUniverse.MUSIC, HostSearchKind.ALL, false)
            }
            gated.awaitPaused()
            bridge.detach(messenger)
            gated.release()

            val res = pending.await()
            assertEquals(HostSearchProblem.DISCONNECTED, res.problem)
            assertEquals(1, runtime.cancelCalls)

            val afterDetach = bridge.searchLocal("jazz", HostSearchUniverse.MUSIC, HostSearchKind.ALL)
            assertEquals(HostSearchProblem.DISCONNECTED, afterDetach.problem)
        }
    }

    @Test
    fun `maps FfiException variants to typed HostSearchProblem and treats Cancelled as non-error`() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        withMainDispatcher(current) {
            val runtime = FakeSearchRuntime(executor = current, io = current)
            val bridge = SearchBridge(runtime)
            bridge.attach(dummyMessenger())

            val cases = listOf(
                FfiException.Offline("offline") to HostSearchProblem.OFFLINE,
                FfiException.UpstreamTimeout("slow") to HostSearchProblem.TIMEOUT,
                FfiException.Revoked() to HostSearchProblem.REVOKED,
                FfiException.NoActiveProvider() to HostSearchProblem.NO_PROVIDER,
                FfiException.Storage("disk") to HostSearchProblem.STORAGE,
            )
            for ((err, expected) in cases) {
                runtime.unifiedHandler = { _, _, _, _, _ -> throw err }
                val res = bridge.searchUnified("q", HostSearchUniverse.MUSIC, HostSearchKind.ALL, false)
                assertEquals(expected, res.problem)
            }

            runtime.unifiedHandler = { _, _, _, _, _ -> throw FfiException.Cancelled() }
            val cancelled = bridge.searchUnified("q", HostSearchUniverse.MUSIC, HostSearchKind.ALL, false)
            assertNull(cancelled.problem)
            assertTrue(cancelled.localHits.isEmpty())
        }
    }

    @Test
    fun `rethrows CancellationException instead of swallowing it`() = runBlocking {
        val current = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        withMainDispatcher(current) {
            val runtime = FakeSearchRuntime(executor = current, io = current)
            runtime.localHandler = { _, _, _, _ -> throw CancellationException("scope cancelled") }
            val bridge = SearchBridge(runtime)
            bridge.attach(dummyMessenger())

            var caught: CancellationException? = null
            try {
                bridge.searchLocal("q", HostSearchUniverse.MUSIC, HostSearchKind.TRACKS)
            } catch (ce: CancellationException) {
                caught = ce
            }
            assertEquals("scope cancelled", caught?.message)
        }
    }
}
