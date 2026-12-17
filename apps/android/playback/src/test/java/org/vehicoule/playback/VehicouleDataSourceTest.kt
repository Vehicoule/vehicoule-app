package org.vehicoule.playback

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSpec
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.Mockito.verifyNoInteractions
import org.mockito.Mockito.`when`
import org.vehicoule.ffi.EgressStreamHandle
import org.vehicoule.ffi.EgressStreamHandleInterface
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.StreamIdentity
import org.vehicoule.ffi.VehicouleHostInterface

@UnstableApi
class VehicouleDataSourceTest {

    @Test
    fun playbackOpenerPassesTheOpaqueTokenAndRangeToRust() {
        val host = mock(VehicouleHostInterface::class.java)
        val uri = mock(Uri::class.java)
        val stream = mock(EgressStreamHandle::class.java)
        val identity = StreamIdentity(totalLen = 32uL, strongEtag = "\"v1\"", lastModified = null)
        `when`(uri.scheme).thenReturn("vehicoule")
        `when`(uri.authority).thenReturn("playback")
        `when`(uri.pathSegments).thenReturn(listOf("test-token"))
        `when`(host.openPlaybackStream("test-token", 17uL, identity, 100uL)).thenReturn(stream)

        assertSame(stream, VehicouleDataSource.openerForPlayback(host).open(uri, 17, identity, 100))
    }

    @Test
    fun playbackOpenerRejectsRawNetworkUrisWithoutCallingRust() {
        val host = mock(VehicouleHostInterface::class.java)
        val uri = mock(Uri::class.java)
        `when`(uri.scheme).thenReturn("https")
        `when`(uri.pathSegments).thenReturn(listOf("audio"))

        assertThrows(java.io.IOException::class.java) {
            VehicouleDataSource.openerForPlayback(host).open(uri, 0, null, 100)
        }
        verifyNoInteractions(host)
    }

    private class FakeStreamHandle(
        chunks: List<ByteArray>,
        private val streamIdentity: StreamIdentity =
            StreamIdentity(
                totalLen = chunks.sumOf { it.size }.toULong(),
                strongEtag = "\"etag-1\"",
                lastModified = null,
            ),
        private val onChunkRead: ((Int) -> Unit)? = null,
    ) : EgressStreamHandleInterface, AutoCloseable {
        private val queue = ArrayDeque(chunks)
        private val revoked = AtomicBoolean(false)
        private var reads = 0
        var streamClosed = false
            private set

        var handleClosed = false
            private set

        fun revoke() {
            revoked.set(true)
        }

        override fun readChunk(timeoutMs: ULong): ByteArray? {
            if (revoked.get()) {
                throw FfiException.Revoked()
            }
            if (streamClosed) {
                throw FfiException.Cancelled()
            }
            reads += 1
            onChunkRead?.invoke(reads)
            val next = queue.removeFirstOrNull() ?: return null
            if (revoked.get()) {
                next.fill(0)
                throw FfiException.Revoked()
            }
            return next
        }

        override fun identity(): StreamIdentity = streamIdentity

        override fun isRevoked(): Boolean = revoked.get()

        override fun closeStream() {
            streamClosed = true
        }

        override fun close() {
            handleClosed = true
        }
    }

    @Test
    fun readsAcrossMultipleChunksUntilEofAndClosesCleanly() {
        val uri = mock(Uri::class.java)
        val handle =
            FakeStreamHandle(
                chunks = listOf(byteArrayOf(1, 2, 3, 4), byteArrayOf(), byteArrayOf(5, 6, 7))
            )
        var capturedOffset = -1L
        val ds =
            VehicouleDataSource(
                opener = { _, offset, _, _ ->
                    capturedOffset = offset
                    handle
                }
            )

        val remaining = ds.open(DataSpec.Builder().setUri(uri).setPosition(0L).build())
        assertEquals(7L, remaining)
        assertEquals(0L, capturedOffset)
        assertEquals(uri, ds.uri)

        // Read smaller than first chunk, then remainder of first chunk, then second chunk.
        val out = ByteArray(10)
        assertEquals(3, ds.read(out, 0, 3))
        assertEquals(1, ds.read(out, 3, 3))
        assertEquals(3, ds.read(out, 4, 6))
        assertEquals(C.RESULT_END_OF_INPUT, ds.read(out, 7, 3))
        assertArrayEquals(byteArrayOf(1, 2, 3, 4, 5, 6, 7), out.copyOf(7))

        ds.close()
        assertTrue(handle.streamClosed)
        assertTrue(handle.handleClosed)
        assertNull(ds.uri)
    }

    @Test
    fun revocationFailsImmediatelyAndZeroFillsBufferedBytes() {
        val uri = mock(Uri::class.java)
        val handle = FakeStreamHandle(chunks = listOf(byteArrayOf(10, 20, 30, 40, 50)))
        val ds = VehicouleDataSource(opener = { _, _, _, _ -> handle })

        ds.open(DataSpec.Builder().setUri(uri).build())
        val first = ByteArray(2)
        assertEquals(2, ds.read(first, 0, 2))
        assertArrayEquals(byteArrayOf(10, 20), first)

        // Revoke while 3 bytes remain buffered inside VehicouleDataSource.
        handle.revoke()

        val second = byteArrayOf(99, 99, 99)
        try {
            ds.read(second, 0, second.size)
            fail("Expected VehicouleStreamException(Revoked)")
        } catch (e: VehicouleStreamException) {
            assertTrue(e.ffiError is FfiException.Revoked)
        }
        // Output buffer must not have been overwritten with any secret bytes after revocation.
        assertArrayEquals(byteArrayOf(99, 99, 99), second)
        ds.close()
    }

    @Test
    fun openPropagatesFfiRevokedAndPreservesIdentityAcrossReopen() {
        val uri = mock(Uri::class.java)
        val expectedId =
            StreamIdentity(totalLen = 100UL, strongEtag = "\"v1\"", lastModified = null)
        val seenIdentities = mutableListOf<StreamIdentity?>()

        val ds =
            VehicouleDataSource(
                opener = { _, _, expected, _ ->
                    seenIdentities += expected
                    if (seenIdentities.size == 1) {
                        FakeStreamHandle(
                            chunks = listOf(byteArrayOf(1, 2)),
                            streamIdentity = expectedId,
                        )
                    } else {
                        throw FfiException.IdentityMismatch()
                    }
                }
            )

        ds.open(DataSpec.Builder().setUri(uri).setPosition(0L).build())
        ds.close()

        try {
            ds.open(DataSpec.Builder().setUri(uri).setPosition(50L).build())
            fail("Expected IdentityMismatch on reopen")
        } catch (e: VehicouleStreamException) {
            assertTrue(e.ffiError is FfiException.IdentityMismatch)
        }
        assertEquals(listOf(null, expectedId), seenIdentities)
    }

    @Test
    fun unknownTotalLengthReadsUntilStreamReturnsNull() {
        val uri = mock(Uri::class.java)
        val handle =
            FakeStreamHandle(
                chunks = listOf(byteArrayOf(7, 8)),
                streamIdentity =
                    StreamIdentity(totalLen = null, strongEtag = null, lastModified = null),
            )
        val ds = VehicouleDataSource(opener = { _, _, _, _ -> handle })

        val len = ds.open(DataSpec.Builder().setUri(uri).build())
        assertEquals(C.LENGTH_UNSET.toLong(), len)

        val buf = ByteArray(8)
        assertEquals(2, ds.read(buf, 0, buf.size))
        assertEquals(C.RESULT_END_OF_INPUT, ds.read(buf, 2, 6))
        assertArrayEquals(byteArrayOf(7, 8), buf.copyOf(2))
        ds.close()
    }
}
