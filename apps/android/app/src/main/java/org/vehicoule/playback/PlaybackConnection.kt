package org.vehicoule

import android.app.Application
import android.content.ComponentName
import android.content.Context
import android.graphics.ImageDecoder
import android.util.Log
import androidx.compose.ui.graphics.asImageBitmap
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.MoreExecutors
import java.io.File
import java.util.concurrent.Executors
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import org.vehicoule.ffi.VehicouleHost
import org.vehicoule.playback.VehicoulePlaybackService
import org.vehicoule.shared.player.FfiPlaybackUi
import org.vehicoule.shared.player.PlaybackUi

class VehicouleApplication : Application() {
    internal val playbackExecutor = MoreExecutors.listeningDecorator(Executors.newSingleThreadExecutor())

    // Controller disconnect callbacks may arrive after service teardown.
    @Volatile internal var playbackGeneration: Any? = null

    val host: VehicouleHost by lazy {
        VehicouleHost.open(filesDir.absolutePath, cacheDir.absolutePath)
    }

    // One observer per native host, shared across activity and controller lifetimes.
    internal val playback: PlaybackUi by lazy {
        FfiPlaybackUi(host, commandDispatcher = playbackExecutor.asCoroutineDispatcher(), decodeArtwork = { path ->
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
                decoder.setTargetSampleSize((maxOf(info.size.width, info.size.height) / 256).coerceAtLeast(1))
            }.asImageBitmap()
        })
    }
}

// Controller acceptance means the Rust bridge is attached, including for a restored queue.
internal suspend fun Context.maintainPlaybackConnection(
    onConnected: (MediaController) -> Unit,
    onDisconnected: () -> Unit,
) = maintainSession {
    val token = SessionToken(this, ComponentName(this, VehicoulePlaybackService::class.java))
    val disconnected = CompletableDeferred<Unit>()
    val listener = object : MediaController.Listener {
        override fun onDisconnected(controller: MediaController) {
            disconnected.complete(Unit)
        }
    }
    val future = MediaController.Builder(this, token).setListener(listener).buildAsync()
    try {
        val ready = CompletableDeferred<Unit>()
        future.addListener({ ready.complete(Unit) }, mainExecutor)
        ready.await()
        onConnected(future.get())
        disconnected.await()
    } finally {
        try {
            onDisconnected()
        } finally {
            MediaController.releaseFuture(future)
        }
    }
}

// A controller can disappear while the same selection remains visible. Losing the
// selection or stopping the activity cancels both the binding and its retry delay.
private suspend fun maintainSession(connect: suspend () -> Unit) {
    var backoffMs = 250L
    while (currentCoroutineContext().isActive) {
        try {
            connect()
            backoffMs = 250L
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            Log.w("VehicoulePlayback", "Media3 connection failed", error)
        }
        delay(backoffMs)
        backoffMs = (backoffMs * 2).coerceAtMost(10_000L)
    }
}
