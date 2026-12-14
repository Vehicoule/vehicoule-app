package org.vehicoule.flutter

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import org.vehicoule.PlaybackApplication

class FlutterPlaybackApplication : PlaybackApplication() {
    // One observer for the process. No UI, controller or sampling job is retained here.
    internal val changes by lazy { PlaybackChanges().also { host.attachSnapshotObserver(it) } }
    internal val preview by lazy { previewTrack() }
}

class MainActivity : FlutterActivity(), PlaybackApi {
    private var active: PlaybackSession? = null
    private var subscription: Job? = null
    private var channel: PlaybackEventsEventChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val app = application as FlutterPlaybackApplication
        PlaybackApi.setUp(messenger, this)
        channel = PlaybackEventsStreamHandler.register(messenger, object : PlaybackEventsStreamHandler() {
            override fun onListen(p0: Any?, sink: PigeonEventSink<PlaybackEvent>) {
                subscription?.cancel()
                subscription = lifecycleScope.launch {
                    repeatOnLifecycle(Lifecycle.State.STARTED) {
                        val session = PlaybackSession(app, this, sink::success)
                        active = session
                        try {
                            session.observe()
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            sink.success(Player(playing = false, selected = false, problem = PlaybackProblem.STORAGE))
                        } finally {
                            if (active === session) active = null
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

    override suspend fun send(action: PlaybackAction, mediaId: String): PlaybackProblem? {
        val session = active ?: return PlaybackProblem.DISCONNECTED
        return session.send(action, mediaId)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        subscription?.cancel()
        active = null
        PlaybackApi.setUp(flutterEngine.dartExecutor.binaryMessenger, null)
        channel?.setStreamHandler(null)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
