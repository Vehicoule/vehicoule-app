package org.vehicoule.flutter

import io.flutter.plugin.common.BinaryMessenger
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.util.concurrent.CompletableFuture
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Runnable
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiAccentSeed
import org.vehicoule.ffi.FfiArtworkBytes
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.VehicouleHostInterface
import kotlin.coroutines.ContinuationInterceptor
import kotlin.coroutines.CoroutineContext

class ArtworkBridgeTest {
    @OptIn(ExperimentalCoroutinesApi::class)
    private inline fun withMainDispatcher(dispatcher: CoroutineDispatcher, block: () -> Unit) {
        Dispatchers.setMain(dispatcher)
        try {
            block()
        } finally {
            Dispatchers.resetMain()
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
            while (held.isNotEmpty()) releaseNext()
        }

        fun releaseNext() {
            val (context, block) = held.removeFirst()
            delegate.dispatch(context, block)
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

    private class FakeArtworkRuntime(
        dispatcher: CoroutineDispatcher,
        override val io: CoroutineDispatcher = dispatcher,
    ) : PlaybackRuntime {
        override val executor: CoroutineDispatcher = dispatcher
        override val changes = PlaybackChanges()
        override val preview: List<String> = emptyList()
        override val playbackGeneration: Any? = null

        @Volatile var artworkHandler: (String) -> FfiArtworkBytes? = { null }
        @Volatile var pluginArtworkHandler: (String, String) -> FfiArtworkBytes? = { _, _ -> null }
        val artworkCalls = mutableListOf<String>()
        val pluginArtworkCalls = mutableListOf<Pair<String, String>>()

        override val host: VehicouleHostInterface = object : VehicouleHostInterface by unsupportedHostProxy() {
            override fun artworkBytesForMedia(mediaId: String): FfiArtworkBytes? {
                artworkCalls += mediaId
                return artworkHandler(mediaId)
            }

            override fun artworkBytesForPluginUrl(pluginId: String, url: String): FfiArtworkBytes? {
                pluginArtworkCalls += pluginId to url
                return pluginArtworkHandler(pluginId, url)
            }
        }

        override suspend fun maintainConnection(onConnected: () -> Unit, onDisconnected: () -> Unit) = Unit
    }

    private companion object {
        fun unsupportedHostProxy(): VehicouleHostInterface = Proxy.newProxyInstance(
            VehicouleHostInterface::class.java.classLoader,
            arrayOf(VehicouleHostInterface::class.java),
        ) { _, method, _ ->
            throw UnsupportedOperationException("Unexpected VehicouleHostInterface.${method.name}")
        } as VehicouleHostInterface
    }

    @Test
    fun detachedBridgeReturnsNullWithoutTouchingHost() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakeArtworkRuntime(dispatcher)
                val bridge = ArtworkBridge(runtime)

                // Detached: returns null and never calls the host.
                assertNull(bridge.artworkBytes("track-1"))
                assertTrue(runtime.artworkCalls.isEmpty())

                // Blank media ID: returns null even when attached.
                val messenger = FakeArtworkMessenger()
                bridge.attach(messenger)
                try {
                    assertNull(bridge.artworkBytes(""))
                    assertNull(bridge.artworkBytes("   "))
                    assertTrue(runtime.artworkCalls.isEmpty())
                } finally {
                    bridge.detach(messenger)
                }

                // After detach: returns null again.
                assertNull(bridge.artworkBytes("track-1"))
                assertTrue(runtime.artworkCalls.isEmpty())
            }
        }
    }

    @Test
    fun successfulResolutionReturnsBytesAndAccent() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakeArtworkRuntime(dispatcher)
                val expected = FfiArtworkBytes(
                    bytes = byteArrayOf(1, 2, 3, 4),
                    accent = FfiAccentSeed(0x5Bu, 0x7Cu, 0xFAu, false),
                )
                runtime.artworkHandler = { id ->
                    if (id == "track-1") expected else null
                }
                val bridge = ArtworkBridge(runtime)
                val messenger = FakeArtworkMessenger()
                bridge.attach(messenger)
                try {
                    val result = bridge.artworkBytes("track-1")
                    assertEquals(listOf("track-1"), runtime.artworkCalls)
                    assertTrue(result != null)
                    assertArrayEquals(byteArrayOf(1, 2, 3, 4), result?.bytes)
                    assertEquals(0x5BL, result?.accentR)
                    assertEquals(0x7CL, result?.accentG)
                    assertEquals(0xFAL, result?.accentB)
                    assertEquals(false, result?.accentIsFallback)

                    // Unknown ID resolves to null.
                    assertNull(bridge.artworkBytes("unknown"))
                } finally {
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun notFoundReturnsNullWhileTransientErrorsAndCancellationPropagate() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakeArtworkRuntime(dispatcher)
                val bridge = ArtworkBridge(runtime)
                val messenger = FakeArtworkMessenger()
                bridge.attach(messenger)
                try {
                    runtime.artworkHandler = { throw FfiException.NotFound("missing") }
                    assertNull(bridge.artworkBytes("track-1"))

                    runtime.artworkHandler = { throw FfiException.Storage("disk full") }
                    assertTrue(
                        runCatching { bridge.artworkBytes("track-1") }.exceptionOrNull() is FfiException.Storage,
                    )

                    runtime.artworkHandler = { throw FfiException.Offline("offline") }
                    assertTrue(
                        runCatching { bridge.artworkBytes("track-1") }.exceptionOrNull() is FfiException.Offline,
                    )

                    runtime.artworkHandler = { throw kotlinx.coroutines.CancellationException("cancelled") }
                    assertTrue(
                        runCatching { bridge.artworkBytes("track-1") }.exceptionOrNull() is kotlinx.coroutines.CancellationException,
                    )

                    runtime.artworkHandler = {
                        bridge.detach(messenger)
                        throw IllegalStateException("closed during detach")
                    }
                    assertNull(bridge.artworkBytes("track-1"))
                } finally {
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun artworkRefHelpersRejectBlankIdsAndBlankUrls() {
        assertNull(mediaArtworkRef(""))
        assertNull(mediaArtworkRef("   "))
        assertEquals("media:track-1", mediaArtworkRef("track-1"))

        assertNull(artworkRefFor("track-1", null))
        assertNull(artworkRefFor("track-1", ""))
        assertNull(artworkRefFor("track-1", "   "))
        assertNull(artworkRefFor("", "embedded:abc"))
        assertEquals("media:track-1", artworkRefFor("track-1", "embedded:abc"))
    }

    @Test
    fun artworkBytesRunOnIoDispatcherAndReturnNullWhenDetachedMidFlight() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val gatedIo = GatedDispatcher(dispatcher)
                val runtime = FakeArtworkRuntime(dispatcher, io = gatedIo)
                runtime.artworkHandler = { id ->
                    FfiArtworkBytes(
                        bytes = byteArrayOf(9, 9),
                        accent = FfiAccentSeed(1u, 2u, 3u, true),
                    )
                }
                val bridge = ArtworkBridge(runtime)
                val messenger = FakeArtworkMessenger()
                bridge.attach(messenger)
                try {
                    // Pause the IO dispatcher so the host call cannot complete yet.
                    gatedIo.pauseNext()
                    val pending = async { bridge.artworkBytes("track-1") }
                    gatedIo.awaitPaused()

                    // Detach while the IO work is still queued; the result must be null.
                    bridge.detach(messenger)
                    gatedIo.release()

                    assertNull(pending.await())
                } finally {
                    gatedIo.release()
                    bridge.detach(messenger)
                }
            }
        }
    }

    @Test
    fun remoteArtworkTokenRoutesToPluginUrlAndDistinguishesPermanentVsTransientErrors() = runBlocking {
        withTimeout(2_000) {
            val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
            withMainDispatcher(dispatcher) {
                val runtime = FakeArtworkRuntime(dispatcher)
                val registry = RemoteArtworkRegistry(maxEntries = 2)
                val ref1 = registry.register("org.vehicoule.ytm", "https://yt3.googleusercontent.com/cover1.jpg")
                assertTrue(ref1?.startsWith("media:remote:") == true)
                assertTrue(ref1?.contains("googleusercontent") != true)
                assertNull(registry.register("", "https://example.com/a.jpg"))
                assertNull(registry.register("org.vehicoule.ytm", "   "))

                val expected = FfiArtworkBytes(
                    bytes = byteArrayOf(7, 8, 9),
                    accent = FfiAccentSeed(0x11u, 0x22u, 0x33u, false),
                )
                runtime.pluginArtworkHandler = { pluginId, url ->
                    if (pluginId == "org.vehicoule.ytm" && url == "https://yt3.googleusercontent.com/cover1.jpg") {
                        expected
                    } else {
                        null
                    }
                }
                val bridge = ArtworkBridge(runtime, registry)
                val messenger = FakeArtworkMessenger()
                bridge.attach(messenger)
                try {
                    val token1 = ref1!!.removePrefix("media:")
                    val result = bridge.artworkBytes(token1)
                    assertEquals(listOf("org.vehicoule.ytm" to "https://yt3.googleusercontent.com/cover1.jpg"), runtime.pluginArtworkCalls)
                    assertTrue(runtime.artworkCalls.isEmpty())
                    assertArrayEquals(byteArrayOf(7, 8, 9), result?.bytes)
                    assertEquals(0x11L, result?.accentR)

                    // Unknown remote token returns null without touching host.
                    assertNull(bridge.artworkBytes("remote:deadbeefdeadbeefdeadbeefdeadbeef"))
                    assertEquals(1, runtime.pluginArtworkCalls.size)

                    // Permanent rejections return null (may be negatively cached).
                    for (perm in listOf(
                        FfiException.PolicyDenied("denied"),
                        FfiException.Revoked(),
                        FfiException.NotInstalled("uninstalled"),
                        FfiException.HttpStatus(404u),
                        FfiException.ResponseTooLarge(1_048_576uL),
                        FfiException.InvalidArgument("bad url"),
                    )) {
                        runtime.pluginArtworkHandler = { _, _ -> throw perm }
                        assertNull("expected null for $perm", bridge.artworkBytes(token1))
                    }

                    // Transient failures propagate so Flutter doesn't pin a negative cache entry.
                    runtime.pluginArtworkHandler = { _, _ -> throw FfiException.Offline("offline") }
                    assertTrue(
                        runCatching { bridge.artworkBytes(token1) }.exceptionOrNull() is FfiException.Offline,
                    )
                    runtime.pluginArtworkHandler = { _, _ -> throw FfiException.UpstreamTimeout("slow") }
                    assertTrue(
                        runCatching { bridge.artworkBytes(token1) }.exceptionOrNull() is FfiException.UpstreamTimeout,
                    )

                    // LRU eviction drops the oldest entry once capacity is exceeded.
                    val ref2 = registry.register("org.vehicoule.ytm", "https://yt3.googleusercontent.com/cover2.jpg")!!
                    val ref3 = registry.register("org.vehicoule.ytm", "https://yt3.googleusercontent.com/cover3.jpg")!!
                    assertNull(registry.resolve(token1))
                    assertEquals("https://yt3.googleusercontent.com/cover2.jpg", registry.resolve(ref2.removePrefix("media:"))?.url)
                    assertEquals("https://yt3.googleusercontent.com/cover3.jpg", registry.resolve(ref3.removePrefix("media:"))?.url)
                } finally {
                    bridge.detach(messenger)
                }
            }
        }
    }

    // Minimal BinaryMessenger that records setUp calls without encoding/decoding.
    private class FakeArtworkMessenger : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) = Unit
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
    }
}
