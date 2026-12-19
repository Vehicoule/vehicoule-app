package org.vehicoule.flutter

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.vehicoule.PlaybackApplication

class FlutterPlaybackApplication : PlaybackApplication() {
    // One observer for the process. No UI, controller or sampling job is retained here.
    internal val changes by lazy { PlaybackChanges().also { host.attachSnapshotObserver(it) } }
    internal val preview by lazy { installPreview() }
}

// The observer and its connection callbacks share one lifetime, including on relisten.
internal suspend fun observePlayback(
    emit: (PlaybackEvent) -> Unit,
    observe: suspend CoroutineScope.((PlaybackEvent) -> Unit) -> Unit,
) {
    try {
        coroutineScope { observe { event -> if (isActive) emit(event) } }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        currentCoroutineContext().ensureActive()
        emit(Connection(ready = false))
        emit(Player(
            choices = emptyList(),
            playing = false,
            selected = false,
            seekable = false,
            problem = PlaybackProblem.STORAGE,
        ))
    }
}

internal class PlaybackBridge(
    private val runtime: PlaybackRuntime,
    private val scope: CoroutineScope,
    private val lifecycle: Lifecycle,
    private val tick: suspend () -> Unit = { delay(250) },
    private val connectTimeoutMs: Long = 5_000,
) : PlaybackApi {
    private var active: PlaybackSession? = null
    private var subscription: Job? = null
    private var channel: PlaybackEventsEventChannel? = null

    fun attach(messenger: BinaryMessenger) {
        subscription?.cancel()
        subscription = null
        active = null
        channel?.setStreamHandler(null)
        PlaybackApi.setUp(messenger, this)
        channel = PlaybackEventsStreamHandler.register(messenger, object : PlaybackEventsStreamHandler() {
            override fun onListen(p0: Any?, sink: PigeonEventSink<PlaybackEvent>) {
                subscription?.cancel()
                subscription = scope.launch {
                    lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                        observePlayback(sink::success) { forward ->
                            val session = PlaybackSession(runtime, this, forward, tick, connectTimeoutMs)
                            active = session
                            try {
                                session.observe()
                            } finally {
                                if (active === session) active = null
                            }
                        }
                    }
                }
            }

            override fun onCancel(p0: Any?) {
                subscription?.cancel()
                subscription = null
            }
        })
    }

    override suspend fun send(command: PlaybackCommand): PlaybackProblem? {
        val session = active ?: return PlaybackProblem.DISCONNECTED
        return session.send(command)
    }

    override suspend fun musicPage(revision: Long, offset: Long, limit: Long): MusicPage? =
        active?.musicPage(revision, offset, limit)

    fun detach(messenger: BinaryMessenger) {
        subscription?.cancel()
        subscription = null
        active = null
        PlaybackApi.setUp(messenger, null)
        channel?.setStreamHandler(null)
        channel = null
    }
}

class MainActivity : FlutterActivity() {
    private var bridge: PlaybackBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val app = application as FlutterPlaybackApplication
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        bridge?.detach(messenger)
        bridge = PlaybackBridge(AppPlaybackRuntime(app), lifecycleScope, lifecycle).also {
            it.attach(messenger)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        bridge?.detach(flutterEngine.dartExecutor.binaryMessenger)
        bridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
