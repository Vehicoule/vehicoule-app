package org.vehicoule

import android.app.Application
import android.content.ComponentName
import android.graphics.ImageDecoder
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asImageBitmap
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.MoreExecutors
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.vehicoule.ffi.VehicouleHost
import org.vehicoule.playback.VehicoulePlaybackService
import org.vehicoule.shared.player.FfiPlaybackUi
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.theme.VehicouleTheme

class VehicouleApplication : Application() {
    internal val playbackExecutor = MoreExecutors.listeningDecorator(Executors.newSingleThreadExecutor())

    val host: VehicouleHost by lazy {
        VehicouleHost.open(filesDir.absolutePath, cacheDir.absolutePath)
    }

    // One observer per native host, shared across activity and controller lifetimes.
    internal val playback: PlaybackUi by lazy {
        FfiPlaybackUi(host, commandDispatcher = playbackExecutor.asCoroutineDispatcher(), decodeArtwork = { path, large ->
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
                val limit = if (large) 1200 else 256
                val longest = maxOf(info.size.width, info.size.height)
                if (longest > limit) {
                    val scale = limit.toDouble() / longest
                    decoder.setTargetSize(
                        (info.size.width * scale).roundToInt().coerceAtLeast(1),
                        (info.size.height * scale).roundToInt().coerceAtLeast(1),
                    )
                }
            }.asImageBitmap()
        })
    }
}

class MainActivity : ComponentActivity() {
    internal class Connection(val controller: MediaController, val playback: PlaybackUi)

    internal var connection by mutableStateOf<Connection?>(null)
        private set

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            VehicouleTheme {
                PlayerShell(connection?.playback)
            }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                try {
                    val ui = withContext(Dispatchers.IO) { (application as VehicouleApplication).playback }
                    ui.player.map { it.track != null }.distinctUntilChanged().collectLatest { hasTrack ->
                        if (hasTrack) maintainSession { connectPlayer(ui) }
                    }
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    Log.e("VehicoulePlayback", "Could not connect the player", error)
                }
            }
        }
    }

    // Controller acceptance means the Rust bridge is attached, including for a restored queue.
    private suspend fun connectPlayer(ui: PlaybackUi) {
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
            connection = Connection(future.get(), ui)
            disconnected.await()
        } finally {
            connection = null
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
