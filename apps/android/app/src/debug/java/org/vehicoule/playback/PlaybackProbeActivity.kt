package org.vehicoule.playback

import android.content.ComponentName
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.withTimeout
import org.vehicoule.VehicouleApplication
import org.vehicoule.ffi.FfiDownloadStatus
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiUniverse

/** Debug-only entry point for exercising the native player without a product UI. */
@UnstableApi
class PlaybackProbeActivity : ComponentActivity() {
    private var connection: ListenableFuture<MediaController>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val token = SessionToken(this, ComponentName(this, VehicoulePlaybackService::class.java))
        val future = MediaController.Builder(this, token).buildAsync().also { connection = it }
        val connected = CompletableDeferred<Unit>()
        future.addListener({ connected.complete(Unit) }, mainExecutor)
        lifecycleScope.launch {
            try {
                withTimeout(20_000) { connected.await() }
                runProbe(future.get())
            } catch (error: TimeoutCancellationException) {
                releaseController()
                Log.e(TAG, "PROBE_FAILED timeout", error)
                finish()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Log.e(TAG, "PROBE_FAILED", error)
                finish()
            }
        }
    }

    private fun releaseController() {
        connection?.let { MediaController.releaseFuture(it) }
        connection = null
    }

    override fun onDestroy() {
        releaseController()
        super.onDestroy()
    }

    private suspend fun runProbe(controller: MediaController) {
        val mode = requireNotNull(intent.getStringExtra("mode"))
        if (mode == "checkpoint" || mode == "restore") {
            runLocalSessionProbe(application as VehicouleApplication, controller, mode == "restore") {
                // Wait for the session to reflect the final pause and seek before unbinding.
                awaitPlayback(controller, condition = {
                    !controller.playWhenReady && controller.currentPosition == PROBE_POSITION_MS
                }, action = {})
                releaseController()
                // Let the test driver stop the service after Media3 has unbound.
                Log.i(TAG, "LOCAL_PAUSED")
            }
            Log.i(TAG, "${mode.uppercase()}_OK")
            finish()
            return
        }
        require(mode == "stream" || mode == "offline")
        val dir = File(filesDir, "playback-probe")
        val host = withContext(Dispatchers.IO) { (application as VehicouleApplication).host }
        val track = withContext(Dispatchers.IO) {
            if (mode == "offline") {
                val id = File(dir, "media-id").readText()
                check(host.pluginCount() == 0u) { "Offline test requires a fresh process without a plugin" }
                check(host.listDownloads(null, FfiDownloadStatus.COMPLETED).any { it.mediaId == id })
                requireNotNull(host.getMediaItem(id))
            } else {
                val plugin = requireNotNull(intent.getStringExtra("plugin"))
                val query = requireNotNull(intent.getStringExtra("query"))
                host.installSignedPlugin(
                    listOf(File(dir, "keys.json").readText()),
                    File(dir, "index.json").readText(),
                    plugin,
                    File(dir, "plugin.wasm").readBytes(),
                )
                val hits = host.searchUnified(query, FfiUniverse.MUSIC, null, 10u, false)
                val result = hits.remoteItems.firstOrNull {
                    it.pluginId == plugin && it.item.kind == FfiMediaKind.TRACK
                }
                checkNotNull(result) { "No track found. Failed providers: ${hits.failedProviders}" }
                host.saveSearchHit(result).also { track ->
                    check(host.listDownloads(null, FfiDownloadStatus.COMPLETED).none { it.mediaId == track.id }) {
                        "Streaming test requires a track without a completed download"
                    }
                }
            }
        }

        val priorLoad = host.playerSnapshot().loadId
        try {
            awaitPlayback(
                controller,
                condition = {
                    val snapshot = host.playerSnapshot()
                    controller.isPlaying &&
                        snapshot.currentItem?.id == track.id &&
                        snapshot.loadId != null &&
                        snapshot.loadId != priorLoad &&
                        controller.currentMediaItem?.mediaId == snapshot.loadId.toString()
                },
                action = { withContext(Dispatchers.IO) { host.playbackSetQueue(listOf(track.id), 0uL) } },
            )
        } catch (_: TimeoutCancellationException) {
            error("Playback did not start: ${host.playerSnapshot().lastError}")
        }
        Log.i(TAG, "${mode.uppercase()}_PLAYING")
        awaitPlayback(controller, condition = { !controller.isPlaying }, action = { controller.pause() })
        awaitPlayback(controller, condition = { controller.isPlaying }, action = { controller.play() })
        Log.i(TAG, "CONTROLLER_PAUSE_RESUME")

        if (mode == "stream") {
            withContext(Dispatchers.IO) {
                val download = host.downloadSavedTrack(track.id)
                check(download.status == FfiDownloadStatus.COMPLETED)
                File(dir, "media-id").writeText(track.id)
            }
            Log.i(TAG, "DOWNLOAD_COMPLETE")
        }
    }

    private suspend fun awaitPlayback(
        controller: MediaController,
        condition: () -> Boolean,
        action: suspend () -> Unit,
    ) {
        val changed = CompletableDeferred<Unit>()
        val listener = object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) {
                if (condition()) changed.complete(Unit)
            }
        }
        controller.addListener(listener)
        try {
            action()
            if (!condition()) withTimeout(60_000L) { changed.await() }
        } finally {
            controller.removeListener(listener)
        }
    }

    private companion object {
        const val TAG = "VehicouleProbe"
    }
}
