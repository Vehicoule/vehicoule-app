package org.vehicoule.flutter

import android.content.Intent
import android.net.Uri
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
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
    internal val importLock = Mutex()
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

    override suspend fun listeningPage(revision: Long, offset: Long, limit: Long, view: ListeningView, excluded: String?): MusicPage? =
        active?.musicPage(revision, offset, limit, view, excluded)

    override suspend fun directoryPage(
        revision: Long,
        artists: Boolean,
        favoritesOnly: Boolean,
        offset: Long,
        limit: Long,
    ): DirectoryPage? = active?.directoryPage(revision, artists, favoritesOnly, offset, limit)

    override suspend fun artistPage(
        revision: Long,
        bucket: String,
        favoritesOnly: Boolean,
        offset: Long,
        limit: Long,
    ): DirectoryPage? = active?.artistPage(revision, bucket, favoritesOnly, offset, limit)

    override suspend fun detailPage(
        revision: Long,
        parentId: String,
        offset: Long,
        limit: Long,
    ): MusicPage? = active?.detailPage(revision, parentId, offset, limit)

    override suspend fun discPage(
        revision: Long,
        parentId: String,
        disc: Long,
        offset: Long,
        limit: Long,
    ): MusicPage? = active?.discPage(revision, parentId, disc, offset, limit)

    override suspend fun shuffleDetail(
        revision: Long,
        parentId: String,
        excluded: String?,
    ): MusicPage? = active?.shuffleDetail(revision, parentId, excluded)

    override suspend fun shuffleDisc(
        revision: Long,
        parentId: String,
        disc: Long,
        excluded: String?,
    ): MusicPage? = active?.shuffleDisc(revision, parentId, disc, excluded)

    override suspend fun favoriteDestination(
        revision: Long,
        id: String,
        liked: Boolean,
    ): PlaybackProblem? {
        val session = active ?: return PlaybackProblem.DISCONNECTED
        return session.favoriteDestination(revision, id, liked)
    }

    override suspend fun playlists(
        revision: Long,
        offset: Long,
        limit: Long,
    ): PlaylistDirectory? = active?.playlists(revision, offset, limit)

    override suspend fun playlistPage(
        revision: Long,
        id: String,
        offset: Long,
        limit: Long,
    ): PlaylistPage? = active?.playlistPage(revision, id, offset, limit)

    override suspend fun playlistCandidates(
        revision: Long,
        offset: Long,
        limit: Long,
    ): MusicPage? = active?.playlistCandidates(revision, offset, limit)

    override suspend fun shufflePlaylist(
        revision: Long,
        id: String,
        excluded: String?,
    ): MusicPage? = active?.shufflePlaylist(revision, id, excluded)

    override suspend fun editPlaylist(
        revision: Long,
        edit: PlaylistEdit,
    ): PlaylistResult? = active?.editPlaylist(revision, edit)

    fun detach(messenger: BinaryMessenger) {
        subscription?.cancel()
        subscription = null
        active = null
        PlaybackApi.setUp(messenger, null)
        channel?.setStreamHandler(null)
        channel = null
    }
}

class MainActivity : FlutterActivity(), AudioImportApi {
    private val requestAudio = 0x5641
    private var picker: CompletableDeferred<Uri?>? = null

    override suspend fun pickAudio(): AudioImportResult {
        if (picker != null || isFinishing || isDestroyed) return AudioImportResult.FAILED
        val pending = CompletableDeferred<Uri?>()
        picker = pending
        val app = application as FlutterPlaybackApplication
        return try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "audio/*"
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
            startActivityForResult(intent, requestAudio)
            val uri = pending.await() ?: return AudioImportResult.CANCELLED
            withContext(Dispatchers.IO) {
                app.importLock.withLock { app.importDocument(uri) }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            AudioImportResult.FAILED
        } finally {
            if (picker === pending) picker = null
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == requestAudio) {
            picker?.complete(if (resultCode == RESULT_OK) data?.data else null)
        } else {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    private var bridge: PlaybackBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val app = application as FlutterPlaybackApplication
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        AudioImportApi.setUp(messenger, this)
        bridge?.detach(messenger)
        bridge = PlaybackBridge(AppPlaybackRuntime(app), lifecycleScope, lifecycle).also {
            it.attach(messenger)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        picker?.complete(null)
        AudioImportApi.setUp(flutterEngine.dartExecutor.binaryMessenger, null)
        bridge?.detach(flutterEngine.dartExecutor.binaryMessenger)
        bridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
