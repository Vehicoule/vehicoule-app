package org.vehicoule.flutter

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.vehicoule.VehicouleApplication
import org.vehicoule.ffi.FfiException
import org.vehicoule.maintainPlaybackConnection
import org.vehicoule.shared.player.PlayerUiSnapshot
import org.vehicoule.shared.player.PlayheadUiSnapshot

class MainActivity : FlutterActivity(), EventChannel.StreamHandler {
    private val app get() = application as VehicouleApplication
    private var subscription: Job? = null
    private val commands = MainScope()
    @Volatile private var connected: Any? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, EVENTS).setStreamHandler(this)
        MethodChannel(messenger, COMMANDS).setMethodCallHandler { call, result ->
            val generation = connected
            if (generation == null) {
                result.error("disconnected", null, null)
                return@setMethodCallHandler
            }
            if (call.method !in listOf("start", "toggle", "like")) {
                return@setMethodCallHandler result.notImplemented()
            }
            // Admission only. The next Rust snapshot supplies the confirmed state.
            commands.launch {
                try {
                    withContext<Unit>(app.playbackExecutor.asCoroutineDispatcher()) {
                        check(connected === generation && app.playbackGeneration === generation)
                        val host = app.host
                        when (call.method) {
                            "start" -> if (host.playerSnapshot().currentItem == null) {
                                host.playbackSetQueue(listOf(SAMPLE_ID), 0uL)
                            }
                            "toggle" -> host.playbackTogglePlayPause()
                            "like" -> {
                                val id = host.playerSnapshot().currentItem?.id
                                val item = id?.let { host.getMediaItem(it) }
                                if (item == null) throw FfiException.NotFound("Missing selection")
                                host.setLiked(item.id, !item.liked, System.currentTimeMillis())
                            }
                        }
                    }
                    result.success(null)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: FfiException) {
                    val code = when (error) {
                        is FfiException.Storage -> "storage"
                        is FfiException.NotFound -> "unavailable"
                        is FfiException.Offline -> "offline"
                        else -> "command"
                    }
                    result.error(code, null, null)
                } catch (_: IllegalStateException) {
                    result.error("disconnected", null, null)
                }
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        subscription?.cancel()
        subscription = lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                val ui = try {
                    withContext(app.playbackExecutor.asCoroutineDispatcher()) {
                        app.installSample()
                        app.playback
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    events.error("storage", null, null)
                    return@repeatOnLifecycle
                }
                launch {
                    maintainPlaybackConnection(
                        onConnected = {
                            connected = app.playbackGeneration
                            events.success(connected != null)
                        },
                        onDisconnected = {
                            connected = null
                            events.success(false)
                        },
                    )
                }
                ui.player.collectLatest { player ->
                    val track = player.track
                    events.success(mapOf(
                        "title" to (track?.title ?: SAMPLE_TITLE),
                        "artist" to (track?.artists?.joinToString(", ") ?: SAMPLE_ARTIST),
                        "selected" to (track != null),
                        "playing" to player.toggleWillPause,
                        "liked" to player.liked,
                        "problem" to player.problem?.name,
                    ))
                    // Cancel the previous load's collection before publishing the next one.
                    ui.playhead.collect { sample ->
                        player.progress(sample)?.let { events.success(it) }
                    }
                }
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        subscription?.cancel()
        subscription = null
        connected = null
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        onCancel(null)
        commands.cancel()
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, EVENTS).setStreamHandler(null)
        MethodChannel(messenger, COMMANDS).setMethodCallHandler(null)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private companion object {
        const val EVENTS = "org.vehicoule/player"
        const val COMMANDS = "org.vehicoule/commands"
    }
}

internal fun PlayerUiSnapshot.progress(sample: PlayheadUiSnapshot): Double? {
    val current = track ?: return 0.0
    if (sample.loadId != loadId) return null
    val duration = sample.durationMs?.takeIf { it > 0 } ?: current.durationMs ?: return 0.0
    return if (duration > 0) sample.positionMs.toDouble() / duration else 0.0
}
