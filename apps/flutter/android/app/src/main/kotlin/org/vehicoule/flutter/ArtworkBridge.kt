package org.vehicoule.flutter

import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.withContext
import org.vehicoule.ffi.FfiException

// Bridges Pigeon ArtworkApi calls to the Rust host. Artwork bytes are resolved
// strictly on the I/O dispatcher (never the playback executor) so a slow disk
// read or plugin fetch cannot stall Media3 commands. Raw file paths and source
// URLs never cross into Dart; only opaque bytes + accent seed are returned.
//
// Genuine misses (unknown media ID, detached bridge, FfiException.NotFound)
// return null and may be negatively cached by Flutter. Transient host errors
// (Offline, Storage, UpstreamTimeout, etc.) propagate so Flutter renders the
// fallback placeholder without pinning a permanent negative cache entry.
internal class ArtworkBridge(
    private val runtime: PlaybackRuntime,
) : ArtworkApi {
    @Volatile private var attached = false

    fun attach(messenger: BinaryMessenger) {
        attached = true
        ArtworkApi.setUp(messenger, this)
    }

    fun detach(messenger: BinaryMessenger) {
        attached = false
        ArtworkApi.setUp(messenger, null)
    }

    override suspend fun artworkBytes(mediaId: String): ArtworkBytes? {
        if (!attached || mediaId.isBlank()) return null
        return withContext(runtime.io) {
            if (!attached) return@withContext null
            try {
                val result = runtime.host.artworkBytesForMedia(mediaId) ?: return@withContext null
                if (!attached) return@withContext null
                ArtworkBytes(
                    bytes = result.bytes,
                    accentR = result.accent.r.toLong(),
                    accentG = result.accent.g.toLong(),
                    accentB = result.accent.b.toLong(),
                    accentIsFallback = result.accent.isFallback,
                )
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: FfiException.NotFound) {
                null
            } catch (e: IllegalStateException) {
                if (!attached) null else throw e
            }
        }
    }
}
