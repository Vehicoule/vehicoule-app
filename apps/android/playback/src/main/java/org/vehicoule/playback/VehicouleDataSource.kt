package org.vehicoule.playback

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import java.io.IOException
import org.vehicoule.ffi.EgressStreamHandleInterface
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.StreamIdentity
import org.vehicoule.ffi.VehicouleHostInterface

/**
 * Typed [IOException] carrying the underlying Rust [FfiException] across Media3's [DataSource] API.
 */
class VehicouleStreamException(val ffiError: FfiException) : IOException(ffiError.message, ffiError)

/**
 * Opens a revocable Rust egress stream for a Media3 [Uri] at [offset]. Media3 never opens raw URLs
 * or sockets directly; all bytes come from `vehicoule-egress`.
 */
fun interface EgressStreamOpener {
    @Throws(FfiException::class)
    fun open(
        uri: Uri,
        offset: Long,
        expectedIdentity: StreamIdentity?,
        timeoutMs: Long,
    ): EgressStreamHandleInterface
}

/**
 * Media3 [BaseDataSource] reading strictly from a revocable Rust [EgressStreamHandleInterface].
 *
 * Security invariants (`docs/PLAN.md` §4):
 * - Zero direct HTTP/socket access from Android/Media3.
 * - Preserves [StreamIdentity] across seeks/reopens on the same URI to reject stream splicing.
 * - Immediately fails with [VehicouleStreamException] ([FfiException.Revoked]) and zero-fills
 *   buffered and output bytes when the backing plugin grant is retired.
 */
@UnstableApi
class VehicouleDataSource(
    private val opener: EgressStreamOpener,
    private val readTimeoutMs: Long = DEFAULT_TIMEOUT_MS,
) : BaseDataSource(/* isNetwork= */ true) {

    private var stream: EgressStreamHandleInterface? = null
    private var currentUri: Uri? = null
    private var pinnedUri: Uri? = null
    private var pinnedIdentity: StreamIdentity? = null
    private var bytesRemaining: Long = 0L
    private var pendingChunk: ByteArray? = null
    private var pendingOffset: Int = 0
    private var opened: Boolean = false

    override fun open(dataSpec: DataSpec): Long {
        if (dataSpec.position < 0L) {
            throw IOException("Negative dataSpec position: ${dataSpec.position}")
        }
        if (stream != null) {
            close()
        }

        val uri = dataSpec.uri
        if (uri != pinnedUri) {
            pinnedUri = null
            pinnedIdentity = null
        }

        transferInitializing(dataSpec)
        val handle =
            try {
                opener.open(uri, dataSpec.position, pinnedIdentity, readTimeoutMs)
            } catch (e: FfiException) {
                throw VehicouleStreamException(e)
            }

        val identity = handle.identity()
        stream = handle
        currentUri = uri
        pinnedUri = uri
        pinnedIdentity = identity
        clearPendingChunk()

        val totalLen = identity.totalLen?.toLong()
        bytesRemaining =
            when {
                dataSpec.length != C.LENGTH_UNSET.toLong() -> dataSpec.length
                totalLen != null -> (totalLen - dataSpec.position).coerceAtLeast(0L)
                else -> C.LENGTH_UNSET.toLong()
            }

        opened = true
        transferStarted(dataSpec)
        return bytesRemaining
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) {
            return 0
        }
        if (bytesRemaining == 0L) {
            return C.RESULT_END_OF_INPUT
        }
        val active = stream ?: throw IOException("VehicouleDataSource is not open")

        if (active.isRevoked()) {
            clearPendingChunk()
            throw VehicouleStreamException(FfiException.Revoked())
        }

        var chunk = pendingChunk
        while (chunk == null || pendingOffset >= chunk.size) {
            clearPendingChunk()
            val next =
                try {
                    active.readChunk(readTimeoutMs.toULong())
                } catch (e: FfiException) {
                    clearPendingChunk()
                    throw VehicouleStreamException(e)
                }
            if (next == null) {
                if (active.isRevoked()) {
                    throw VehicouleStreamException(FfiException.Revoked())
                }
                return C.RESULT_END_OF_INPUT
            }
            if (next.isNotEmpty()) {
                pendingChunk = next
                pendingOffset = 0
                chunk = next
            }
        }

        if (active.isRevoked()) {
            clearPendingChunk()
            throw VehicouleStreamException(FfiException.Revoked())
        }

        val available = chunk.size - pendingOffset
        val maxRead =
            if (bytesRemaining != C.LENGTH_UNSET.toLong()) {
                minOf(length.toLong(), bytesRemaining).toInt()
            } else {
                length
            }
        val count = minOf(available, maxRead)
        System.arraycopy(chunk, pendingOffset, buffer, offset, count)

        // Post-read revocation check + zero-fill (never leak bytes after grant withdrawal).
        if (active.isRevoked()) {
            buffer.fill(0, offset, offset + count)
            clearPendingChunk()
            throw VehicouleStreamException(FfiException.Revoked())
        }

        pendingOffset += count
        if (pendingOffset >= chunk.size) {
            clearPendingChunk()
        }
        if (bytesRemaining != C.LENGTH_UNSET.toLong()) {
            bytesRemaining -= count
        }
        bytesTransferred(count)
        return count
    }

    override fun getUri(): Uri? = currentUri

    override fun close() {
        clearPendingChunk()
        val active = stream
        stream = null
        if (active != null) {
            try {
                active.closeStream()
            } finally {
                (active as? AutoCloseable)?.close()
            }
        }
        currentUri = null
        bytesRemaining = 0L
        if (opened) {
            opened = false
            transferEnded()
        }
    }

    private fun clearPendingChunk() {
        pendingChunk?.fill(0)
        pendingChunk = null
        pendingOffset = 0
    }

    class Factory(
        private val opener: EgressStreamOpener,
        private val readTimeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ) : DataSource.Factory {
        override fun createDataSource(): DataSource = VehicouleDataSource(opener, readTimeoutMs)
    }

    companion object {
        const val DEFAULT_TIMEOUT_MS: Long = 15_000L

        fun playbackUri(token: String): Uri =
            Uri.Builder().scheme("vehicoule").authority("playback").appendPath(token).build()

        fun openerForPlayback(host: VehicouleHostInterface): EgressStreamOpener =
            EgressStreamOpener { uri, offset, expectedIdentity, timeoutMs ->
                val token = uri.pathSegments.singleOrNull()
                if (
                    uri.scheme != "vehicoule" ||
                        uri.authority != "playback" ||
                        token.isNullOrEmpty()
                ) {
                    throw IOException("Expected an opaque Vehicoule playback URI")
                }
                host.openPlaybackStream(
                    streamToken = token,
                    offset = offset.toULong(),
                    expectedIdentity = expectedIdentity,
                    timeoutMs = timeoutMs.toULong(),
                )
            }
    }
}
