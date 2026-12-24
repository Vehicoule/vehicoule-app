package org.vehicoule.flutter

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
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
    @Volatile private var attached = false
    private var active: PlaybackSession? = null
    private var subscription: Job? = null
    private var channel: PlaybackEventsEventChannel? = null

    fun attach(messenger: BinaryMessenger) {
        attached = true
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

    override suspend fun localFolders(
        revision: Long,
        offset: Long,
        limit: Long,
    ): FolderPage? = active?.localFolders(revision, offset, limit)

    override suspend fun localTracks(
        revision: Long,
        folderId: String?,
        offset: Long,
        limit: Long,
    ): MusicPage? = active?.localTracks(revision, folderId, offset, limit)

    override suspend fun offlinePage(
        revision: Long,
        transfers: Boolean,
        offset: Long,
        limit: Long,
    ): OfflinePage? = active?.offlinePage(revision, transfers, offset, limit)

    override suspend fun manageDownload(
        revision: Long,
        id: String,
        version: String,
        action: OfflineAction,
    ): PlaybackProblem? {
        val session = active ?: return PlaybackProblem.DISCONNECTED
        return session.manageDownload(revision, id, version, action)
    }

    override suspend fun queueSnapshot(
        queueRevision: Long,
        libraryRevision: Long,
    ): QueueSnapshot? = active?.queueSnapshot(queueRevision, libraryRevision)

    override suspend fun sendQueue(command: QueueCommand): PlaybackProblem? {
        val session = active ?: return PlaybackProblem.DISCONNECTED
        return session.sendQueue(command)
    }

    override suspend fun fetchLyrics(mediaId: String): LyricsResult? {
        val session = active ?: return LyricsResult(status = LyricsStatus.FAILED)
        return session.fetchLyrics(mediaId)
    }

    override suspend fun appSettings(): AppSettingsResult? {
        if (!attached) return AppSettingsResult(settings = null, problem = PlaybackProblem.DISCONNECTED)
        val result = runtime.readAppSettings()
        if (!attached) return AppSettingsResult(settings = null, problem = PlaybackProblem.DISCONNECTED)
        return result
    }

    override suspend fun updateAppSettings(settings: AppSettings): AppSettingsResult? {
        if (!attached) return AppSettingsResult(settings = null, problem = PlaybackProblem.DISCONNECTED)
        val result = runtime.writeAppSettings(settings)
        if (!attached) return AppSettingsResult(settings = null, problem = PlaybackProblem.DISCONNECTED)
        return result
    }

    fun detach(messenger: BinaryMessenger) {
        attached = false
        subscription?.cancel()
        subscription = null
        active = null
        PlaybackApi.setUp(messenger, null)
        channel?.setStreamHandler(null)
        channel = null
    }
}

internal class PluginBridge(
    private val runtime: PlaybackRuntime,
) : PluginApi {
    @Volatile private var attached = false

    fun attach(messenger: BinaryMessenger) {
        attached = true
        PluginApi.setUp(messenger, this)
    }

    fun detach(messenger: BinaryMessenger) {
        attached = false
        PluginApi.setUp(messenger, null)
    }

    private fun disconnectedState() =
        PluginStateResult(state = null, problem = PluginProblem.DISCONNECTED)

    private fun disconnectedCheck() =
        CatalogCheckResult(entries = null, state = null, problem = PluginProblem.DISCONNECTED)

    private fun disconnectedAction() =
        PluginActionResult(plugin = null, state = null, problem = PluginProblem.DISCONNECTED)

    override suspend fun pluginState(): PluginStateResult {
        if (!attached) return disconnectedState()
        val result = runtime.readPluginState()
        if (!attached) return disconnectedState()
        return result
    }

    override suspend fun completeFirstRun(installAll: Boolean): PluginStateResult {
        if (!attached) return disconnectedState()
        val result = runtime.completePluginFirstRun(installAll)
        if (!attached) return disconnectedState()
        return result
    }

    override suspend fun setCatalogSource(url: String?): PluginStateResult {
        if (!attached) return disconnectedState()
        val result = runtime.updateCatalogSource(url)
        if (!attached) return disconnectedState()
        return result
    }

    override suspend fun checkCatalogUpdates(): CatalogCheckResult {
        if (!attached) return disconnectedCheck()
        val result = runtime.checkCatalogUpdates()
        if (!attached) return disconnectedCheck()
        return result
    }

    override suspend fun installPlugin(pluginId: String): PluginActionResult {
        if (!attached) return disconnectedAction()
        val result = runtime.installCatalogPlugin(pluginId)
        if (!attached) return disconnectedAction()
        return result
    }

    override suspend fun updatePlugin(pluginId: String): PluginActionResult {
        if (!attached) return disconnectedAction()
        val result = runtime.updateInstalledPlugin(pluginId)
        if (!attached) return disconnectedAction()
        return result
    }

    override suspend fun dismissPluginUpdate(pluginId: String): PluginStateResult {
        if (!attached) return disconnectedState()
        val result = runtime.dismissInstalledPluginUpdate(pluginId)
        if (!attached) return disconnectedState()
        return result
    }

    override suspend fun setPluginEnabled(pluginId: String, enabled: Boolean): PluginActionResult {
        if (!attached) return disconnectedAction()
        val result = runtime.setInstalledPluginEnabled(pluginId, enabled)
        if (!attached) return disconnectedAction()
        return result
    }

    override suspend fun uninstallPlugin(pluginId: String): PluginStateResult {
        if (!attached) return disconnectedState()
        val result = runtime.uninstallInstalledPlugin(pluginId)
        if (!attached) return disconnectedState()
        return result
    }
}

class MainActivity : FlutterActivity(), AudioImportApi {
    private val picker = DocumentPickerSlot<Uri>()
    private var folderImport: FolderImportManager? = null
    private var bridge: PlaybackBridge? = null
    private var pluginBridge: PluginBridge? = null
    private var artworkBridge: ArtworkBridge? = null
    private var searchBridge: SearchBridge? = null
    private var catalogBridge: CatalogBridge? = null
    private var remoteArtwork: RemoteArtworkRegistry? = null
    private var bloodAudioBridge: BloodAudioBridge? = null
    private var bloodLocalAudioChannel: MethodChannel? = null
    private var bloodLocalAudioJob: Job? = null
    private var bloodDownloadsBridge: BloodDownloadsBridge? = null
    private var bloodLocalFoldersBridge: BloodLocalFoldersBridge? = null

    private val isBloodMode: Boolean by lazy {
        packageManager
            .getApplicationInfo(packageName, PackageManager.GET_META_DATA)
            .metaData
            ?.getBoolean(BLOOD_MODE_META_DATA, false) == true
    }

    private fun detachBloodLocalAudio() {
        bloodLocalAudioJob?.cancel()
        bloodLocalAudioJob = null
        bloodLocalAudioChannel?.setMethodCallHandler(null)
        bloodLocalAudioChannel = null
    }

    private fun detachBloodDownloads() {
        bloodDownloadsBridge?.release()
        bloodDownloadsBridge = null
    }

    private fun attachBloodDownloads(messenger: BinaryMessenger) {
        detachBloodDownloads()
        bloodDownloadsBridge = BloodDownloadsBridge(applicationContext).also {
            it.attach(messenger)
        }
    }

    private fun detachBloodLocalFolders() {
        bloodLocalFoldersBridge?.release()
        bloodLocalFoldersBridge = null
    }

    private fun attachBloodLocalFolders(messenger: BinaryMessenger) {
        detachBloodLocalFolders()
        bloodLocalFoldersBridge = BloodLocalFoldersBridge(
            appContext = applicationContext,
            pickFolder = {
                picker.pick(
                    request = PickerRequest.FOLDER,
                    canLaunch = {
                        !isFinishing && !isDestroyed &&
                            lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
                    },
                    launch = { request -> startActivityForResult(folderPickerIntent(), request.code) },
                )
            },
        ).also { it.attach(messenger) }
    }

    private fun attachBloodLocalAudio(messenger: BinaryMessenger) {
        detachBloodLocalAudio()
        val channel = MethodChannel(messenger, BLOOD_LOCAL_AUDIO_CHANNEL)
        bloodLocalAudioChannel = channel
        channel.setMethodCallHandler { call, result ->
            if (call.method != "pickAudio") {
                result.notImplemented()
            } else if (!isBloodMode || call.arguments != null || bloodLocalAudioJob?.isActive == true) {
                result.error("failed", null, null)
            } else {
                bloodLocalAudioJob = lifecycleScope.launch {
                    try {
                        val outcome = picker.pick(
                            request = PickerRequest.AUDIO,
                            canLaunch = {
                                !isFinishing && !isDestroyed &&
                                    lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
                            },
                            launch = { request ->
                                startActivityForResult(audioPickerIntent(), request.code)
                            },
                        )
                        when (outcome) {
                            PickerOutcome.Cancelled -> result.success(null)
                            PickerOutcome.Failed -> result.error("failed", null, null)
                            is PickerOutcome.Selected -> {
                                val imported = withContext(Dispatchers.IO) {
                                    importBloodLocalAudio(applicationContext, outcome.value)
                                }
                                result.success(imported.toMap())
                            }
                        }
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: InvalidBloodLocalAudioException) {
                        result.error("invalid_audio", null, null)
                    } catch (_: Throwable) {
                        result.error("failed", null, null)
                    }
                }
            }
        }
    }

    override suspend fun pickAudio(): AudioImportResult {
        if (isBloodMode) return AudioImportResult.FAILED
        val outcome = picker.pick(
            request = PickerRequest.AUDIO,
            canLaunch = { !isFinishing && !isDestroyed },
            launch = { request -> startActivityForResult(audioPickerIntent(), request.code) },
        )
        val uri = when (outcome) {
            PickerOutcome.Cancelled -> return AudioImportResult.CANCELLED
            PickerOutcome.Failed -> return AudioImportResult.FAILED
            is PickerOutcome.Selected -> outcome.value
        }
        val app = application as FlutterPlaybackApplication
        return try {
            withContext(Dispatchers.IO) {
                app.importLock.withLock { app.importDocument(uri) }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            AudioImportResult.FAILED
        }
    }

    override suspend fun pickFolder(): FolderResult {
        val manager = folderImport ?: return FolderResult.FAILED
        val outcome = picker.pick(
            request = PickerRequest.FOLDER,
            canLaunch = { !isFinishing && !isDestroyed },
            launch = { request -> startActivityForResult(folderPickerIntent(), request.code) },
        )
        val uri = when (outcome) {
            PickerOutcome.Cancelled -> return FolderResult.CANCELLED
            PickerOutcome.Failed -> return FolderResult.FAILED
            is PickerOutcome.Selected -> outcome.value
        }
        return manager.trackAndScan(uri.toString())
    }

    override suspend fun rescanFolder(id: String): FolderResult {
        val manager = folderImport ?: return FolderResult.FAILED
        return manager.rescanFolder(id)
    }

    override suspend fun stopFolder(id: String): FolderResult {
        val manager = folderImport ?: return FolderResult.FAILED
        return manager.stopFolder(id)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!picker.onResult(requestCode, resultCode == RESULT_OK, data?.data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        if (isBloodMode) {
            attachBloodLocalAudio(messenger)
            attachBloodDownloads(messenger)
            attachBloodLocalFolders(messenger)
        } else {
            detachBloodLocalAudio()
            detachBloodDownloads()
            detachBloodLocalFolders()
        }
        if (!isBloodMode) {
            val app = application as FlutterPlaybackApplication
            val runtime = AppPlaybackRuntime(app)
            remoteArtwork?.clear()
            val artworkRegistry = RemoteArtworkRegistry()
            remoteArtwork = artworkRegistry
            folderImport?.cancelActive()
            folderImport = FolderImportManager(
                store = HostFolderStore(app.host),
                documents = AndroidDocumentTreeAccess(applicationContext.contentResolver),
                importLock = app.importLock,
            )
            AudioImportApi.setUp(messenger, this)
            bridge?.detach(messenger)
            bridge = PlaybackBridge(runtime, lifecycleScope, lifecycle).also {
                it.attach(messenger)
            }
            pluginBridge?.detach(messenger)
            pluginBridge = PluginBridge(runtime).also {
                it.attach(messenger)
            }
            artworkBridge?.detach(messenger)
            artworkBridge = ArtworkBridge(runtime, artworkRegistry).also {
                it.attach(messenger)
            }
            searchBridge?.detach(messenger)
            searchBridge = SearchBridge(runtime, remoteArtwork = artworkRegistry).also {
                it.attach(messenger)
            }
            catalogBridge?.detach(messenger)
            catalogBridge = CatalogBridge(runtime, artworkRegistry).also {
                it.attach(messenger)
            }
        }
        bloodAudioBridge?.release()
        bloodAudioBridge = BloodAudioBridge(applicationContext).also {
            it.attach(messenger)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        picker.cancel()
        detachBloodLocalAudio()
        detachBloodDownloads()
        detachBloodLocalFolders()
        folderImport?.cancelActive()
        folderImport = null
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        AudioImportApi.setUp(messenger, null)
        bridge?.detach(messenger)
        bridge = null
        pluginBridge?.detach(messenger)
        pluginBridge = null
        artworkBridge?.detach(messenger)
        artworkBridge = null
        searchBridge?.detach(messenger)
        searchBridge = null
        catalogBridge?.detach(messenger)
        catalogBridge = null
        remoteArtwork?.clear()
        remoteArtwork = null
        bloodAudioBridge?.release()
        bloodAudioBridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        picker.cancel()
        detachBloodLocalAudio()
        detachBloodDownloads()
        detachBloodLocalFolders()
        folderImport?.cancelActive()
        folderImport = null
        bloodAudioBridge?.release()
        bloodAudioBridge = null
        super.onDestroy()
    }

    private companion object {
        const val BLOOD_MODE_META_DATA = "org.vehicoule.flutter.BLOOD_MODE"
    }
}
