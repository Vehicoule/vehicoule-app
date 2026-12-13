package org.vehicoule.shared.player

import androidx.compose.ui.graphics.ImageBitmap
import java.io.Closeable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
import org.vehicoule.ffi.FfiCollectionKind
import org.vehicoule.ffi.FfiDownloadStatus
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiLyrics
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiPlaybackState
import org.vehicoule.ffi.FfiPlayerError
import org.vehicoule.ffi.FfiPlayerSnapshot
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiQueueEntry
import org.vehicoule.ffi.FfiQueueSnapshot
import org.vehicoule.ffi.FfiRepeatMode
import org.vehicoule.ffi.FfiSnapshotKind
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.ffi.SnapshotObserver
import org.vehicoule.ffi.VehicouleHostInterface

/**
 * JVM/Android FFI adapter implementing [PlaybackUi] over a caller-owned [VehicouleHostInterface].
 *
 * Create off the UI thread (for example alongside `VehicouleHost.open` or `openDesktop`):
 * initialization attaches a single [SnapshotObserver] to [host] before reading the initial
 * player, queue, and playhead snapshots so no update between attach and initial load is missed.
 *
 * Ownership and lifecycle:
 * - [host] remains owned by the caller; [close] never closes [host].
 * - Call [close] to detach the observer, stop polling and pending intent/refresh work, and shut
 *   down any internally created command executor. On Desktop, call [close] before `host.close()`.
 * - On Android, retain a single instance on the `Application` alongside `host` and inject
 *   `playbackExecutor.asCoroutineDispatcher()` as [commandDispatcher] so UI intents stay ordered
 *   with `VehicoulePlaybackService` and survive `Activity` recreation without re-attaching
 *   observers.
 * - When [commandDispatcher] is supplied, the caller retains ownership of its backing executor.
 *
 * @param decodeArtwork Per-platform decoder invoked on [ioDispatcher] for a trusted local cache
 *   path returned by [VehicouleHostInterface.artworkForMedia].
 */
class FfiPlaybackUi(
    private val host: VehicouleHostInterface,
    private val decodeArtwork: (path: String, large: Boolean) -> ImageBitmap?,
    commandDispatcher: CoroutineDispatcher? = null,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val nowMs: () -> Long = System::currentTimeMillis,
) : PlaybackUi, Closeable {
    private val closed = AtomicBoolean(false)
    private val observerAttached = AtomicBoolean(false)

    // Distinct idle emissions ensure collectors refresh even if they missed a short download.
    private class DownloadActivity(val mediaId: String? = null)
    private val downloadActivity = MutableStateFlow(DownloadActivity())
    private val playlistEdits = Mutex()
    private val playerLock = Any()
    private val queueLock = Any()
    private val playheadLock = Any()
    private val pollingLock = Any()

    private var lastPlayerVersion: ULong? = null
    private var lastQueueVersion: ULong? = null
    private var activePollJob: Job? = null

    private val _player = MutableStateFlow(PlayerUiSnapshot())
    private val _queue = MutableStateFlow(QueueUiSnapshot())
    private val _playhead = MutableStateFlow(PlayheadUiSnapshot())

    override val player: StateFlow<PlayerUiSnapshot> = _player.asStateFlow()
    override val queue: StateFlow<QueueUiSnapshot> = _queue.asStateFlow()
    override val playhead: StateFlow<PlayheadUiSnapshot> = _playhead.asStateFlow()

    private val ownedCommandExecutor: ExecutorService? = if (commandDispatcher == null) {
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "vehicoule-playback-ui").apply { isDaemon = true }
        }
    } else {
        null
    }

    private val intentDispatcher: CoroutineDispatcher =
        commandDispatcher ?: ownedCommandExecutor!!.asCoroutineDispatcher()

    private val scope = CoroutineScope(SupervisorJob() + ioDispatcher)
    private val intents = Channel<PlayerIntent>(Channel.UNLIMITED)
    private val libraryVersion = MutableStateFlow(0uL)
    private val playerRefreshes = Channel<Unit>(Channel.CONFLATED)
    private val queueRefreshes = Channel<Unit>(Channel.CONFLATED)
    private val playheadRefreshes = Channel<Unit>(Channel.CONFLATED)

    private val observer = object : SnapshotObserver {
        override fun onSnapshotChanged(kind: FfiSnapshotKind, version: ULong) {
            if (closed.get()) return
            when (kind) {
                FfiSnapshotKind.PLAYER -> playerRefreshes.trySend(Unit)
                FfiSnapshotKind.LIBRARY -> {
                    libraryVersion.value = version
                    playerRefreshes.trySend(Unit)
                }
                FfiSnapshotKind.QUEUE -> queueRefreshes.trySend(Unit)
                FfiSnapshotKind.PAUSED_PLAYHEAD -> playheadRefreshes.trySend(Unit)
                FfiSnapshotKind.HOME -> Unit
            }
        }
    }

    init {
        try {
            // Attach first so updates published during initial snapshot reads are buffered.
            host.attachSnapshotObserver(observer)
            observerAttached.set(true)
            refreshPlayer()
            refreshQueue()
            startLoops()
        } catch (error: Throwable) {
            close()
            throw error
        }
    }

    override fun dispatch(intent: PlayerIntent) {
        if (closed.get()) return
        intents.trySend(intent)
    }

    override fun queueLikes(mediaIds: Set<String>): Flow<Map<String, Boolean>> =
        libraryVersion.map {
            withContext(ioDispatcher) {
                buildMap {
                    for (id in mediaIds) {
                        ensureActive()
                        if (closed.get()) break
                        storedLike(id)?.let { put(id, it) }
                    }
                }
            }
        }

    override suspend fun musicPlaylists(): List<MusicPlaylist>? = withContext(ioDispatcher) {
        if (closed.get()) return@withContext null
        try {
            host.refreshLibrary(FfiUniverse.MUSIC).collections.mapNotNull {
                if (it.universe == FfiUniverse.MUSIC && it.kind == FfiCollectionKind.PLAYLIST) {
                    MusicPlaylist(it.id, it.title)
                } else {
                    null
                }
            }
        } catch (_: FfiException) {
            null
        } catch (_: IllegalStateException) {
            null
        }
    }

    override suspend fun addToPlaylist(playlistId: String, mediaId: String): PlaylistResult =
        scope.async {
            // Serialize the membership check and append across player recreations.
            playlistEdits.withLock {
                if (closed.get()) return@withLock PlaylistResult.Failed
                try {
                    if (host.collectionItems(playlistId).any { it.id == mediaId }) {
                        PlaylistResult.AlreadyPresent
                    } else {
                        ensureActive()
                        if (closed.get()) return@withLock PlaylistResult.Failed
                        host.addToCollection(playlistId, mediaId, nowMs())
                        PlaylistResult.Added
                    }
                } catch (error: CancellationException) {
                    throw error
                } catch (_: FfiException) {
                    PlaylistResult.Failed
                } catch (_: IllegalStateException) {
                    PlaylistResult.Failed
                }
            }
        }.await()

    override fun trackDownload(mediaId: String): Flow<TrackDownload> =
        downloadActivity.map { activity ->
            if (activity.mediaId == mediaId) {
                TrackDownload.Downloading
            } else {
                withContext(ioDispatcher) {
                    if (closed.get()) return@withContext TrackDownload.Unknown
                    try {
                        if (isDownloaded(mediaId)) TrackDownload.Completed else TrackDownload.Ready
                    } catch (_: FfiException) {
                        TrackDownload.Unknown
                    } catch (_: IllegalStateException) {
                        TrackDownload.Unknown
                    }
                }
            }
        }

    private fun isDownloaded(mediaId: String): Boolean =
        host.listDownloads(FfiUniverse.MUSIC, FfiDownloadStatus.COMPLETED).any { it.mediaId == mediaId }

    // The adapter owns accepted writes. Leaving the player cancels only the wait for feedback.
    override suspend fun downloadTrack(mediaId: String): DownloadResult = scope.async {
        if (closed.get()) return@async DownloadResult.Unavailable
        val current = downloadActivity.value
        if (current.mediaId != null || !downloadActivity.compareAndSet(current, DownloadActivity(mediaId))) {
            return@async DownloadResult.Busy
        }
        try {
            if (isDownloaded(mediaId)) return@async DownloadResult.Completed
            ensureActive()
            val record = host.downloadSavedTrack(mediaId)
            if (record.mediaId == mediaId && record.status == FfiDownloadStatus.COMPLETED) {
                DownloadResult.Completed
            } else {
                DownloadResult.Failed
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: FfiException.Offline) {
            DownloadResult.Offline
        } catch (_: FfiException.NoActiveProvider) {
            DownloadResult.Unavailable
        } catch (_: FfiException) {
            DownloadResult.Failed
        } catch (_: IllegalStateException) {
            DownloadResult.Failed
        } finally {
            downloadActivity.value = DownloadActivity()
        }
    }.await()

    override suspend fun lyrics(mediaId: String): LyricsResult {
        if (closed.get()) return LyricsResult.Unavailable
        return withContext(ioDispatcher) {
            if (closed.get()) return@withContext LyricsResult.Unavailable
            try {
                host.fetchLyrics(mediaId = mediaId, pluginId = null).toLyricsResult()
            } catch (error: FfiException) {
                error.toLyricsResult()
            } catch (_: IllegalStateException) {
                if (closed.get()) LyricsResult.Unavailable else LyricsResult.Failed
            }
        }
    }

    override suspend fun artwork(mediaId: String, large: Boolean): ImageBitmap? {
        if (closed.get()) return null
        return withContext(ioDispatcher) {
            if (closed.get()) return@withContext null
            val cached = try {
                host.artworkForMedia(mediaId)
            } catch (_: FfiException) {
                return@withContext null
            } catch (_: IllegalStateException) {
                return@withContext null
            } ?: return@withContext null
            if (closed.get()) return@withContext null
            try {
                decodeArtwork(cached.path, large)
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                null
            }
        }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        cancelPollingJobs()
        if (observerAttached.compareAndSet(true, false)) {
            runCatching { host.detachSnapshotObserver() }
        }
        intents.close()
        playerRefreshes.close()
        queueRefreshes.close()
        playheadRefreshes.close()
        scope.cancel()
        ownedCommandExecutor?.shutdown()
    }

    private fun startLoops() {
        scope.launch(ioDispatcher) {
            for (notice in playheadRefreshes) {
                if (!isActive || closed.get()) break
                runHostGuard { refreshPlayhead() }
            }
        }
        scope.launch(intentDispatcher) {
            for (intent in intents) {
                if (!isActive || closed.get()) break
                executeIntent(intent)
                yield()
            }
        }
        scope.launch(ioDispatcher) {
            while (isActive && !closed.get()) {
                playerRefreshes.receiveCatching().getOrNull() ?: break
                runHostGuard { refreshPlayer() }
            }
        }
        scope.launch(ioDispatcher) {
            while (isActive && !closed.get()) {
                queueRefreshes.receiveCatching().getOrNull() ?: break
                runHostGuard { refreshQueue() }
            }
        }
    }

    private fun executeIntent(intent: PlayerIntent) {
        runHostGuard {
            when (intent) {
                PlayerIntent.TogglePlayback -> host.playbackTogglePlayPause()
                PlayerIntent.Stop -> host.playbackStop()
                PlayerIntent.Previous -> host.playbackPrevious()
                PlayerIntent.Next -> host.playbackNext()
                PlayerIntent.ToggleShuffle -> host.playbackToggleShuffle()
                PlayerIntent.CycleRepeat -> host.playbackCycleRepeat()
                is PlayerIntent.SetLiked -> {
                    host.setLiked(intent.mediaId, intent.liked, nowMs())
                }
                is PlayerIntent.SetVolume -> host.playbackSetVolume(intent.volume.coerceIn(0f, 1f))
                is PlayerIntent.Seek -> handleSeek(intent)
                is PlayerIntent.JumpTo -> host.playbackJumpToEntry(intent.entryId)
                is PlayerIntent.Remove -> host.playbackRemoveEntry(intent.entryId)
                is PlayerIntent.Move -> {
                    if (intent.toIndex >= 0) {
                        host.playbackMoveEntry(intent.entryId, intent.toIndex.toULong())
                    }
                }
            }
        }
    }

    private fun handleSeek(intent: PlayerIntent.Seek) {
        val targetPositionMs = intent.positionMs.coerceAtLeast(0L)
        if (intent.loadId != 0uL) host.playbackSeekForLoad(intent.loadId, targetPositionMs.toULong())
    }

    private fun refreshPlayer() {
        if (closed.get()) return
        val versionAdvanced = synchronized(playerLock) {
            if (closed.get()) return
            val snapshot = host.playerSnapshot()
            val previous = lastPlayerVersion
            if (previous != null && snapshot.version < previous) return
            // A Library notification can change the like without advancing Player.
            val liked = resolveAuthoritativeLiked(snapshot.currentItem)
            val advanced = previous == null || snapshot.version > previous
            lastPlayerVersion = snapshot.version
            _player.value = snapshot.toUiSnapshot(liked = liked)
            advanced
        }
        if (versionAdvanced) {
            refreshPlayhead()
            syncPlayheadPolling()
        }
    }

    private fun resolveAuthoritativeLiked(item: FfiMediaItem?): Boolean =
        item?.let { storedLike(it.id) ?: it.liked } ?: false

    private fun storedLike(mediaId: String): Boolean? = try {
        host.getMediaItem(mediaId)?.liked
    } catch (_: FfiException) {
        null
    } catch (_: IllegalStateException) {
        null
    }

    private fun refreshQueue() {
        if (closed.get()) return
        synchronized(queueLock) {
            if (closed.get()) return
            val snapshot = host.queueSnapshot()
            val previous = lastQueueVersion
            if (previous != null && snapshot.version <= previous) return
            lastQueueVersion = snapshot.version
            _queue.value = snapshot.toUiSnapshot()
        }
    }

    private fun refreshPlayhead() {
        synchronized(playheadLock) {
            if (closed.get()) return
            _playhead.value = host.playheadSnapshot().toUiSnapshot()
        }
    }

    private fun syncPlayheadPolling() {
        synchronized(pollingLock) {
            val state = _player.value.state
            val shouldPoll = !closed.get() && state == TransportState.Playing
            if (shouldPoll) {
                if (activePollJob?.isActive != true) {
                    activePollJob = scope.launch(ioDispatcher) {
                        while (isActive && !closed.get() && _player.value.state == TransportState.Playing) {
                            delay(PLAYHEAD_POLL_INTERVAL_MS)
                            if (closed.get() || _player.value.state != TransportState.Playing) break
                            runHostGuard { refreshPlayhead() }
                        }
                    }
                }
            } else {
                activePollJob?.cancel()
                activePollJob = null
            }
        }
    }

    private fun cancelPollingJobs() {
        synchronized(pollingLock) {
            activePollJob?.cancel()
            activePollJob = null
        }
    }

    private inline fun runHostGuard(block: () -> Unit) {
        try {
            block()
        } catch (error: CancellationException) {
            throw error
        } catch (_: FfiException) {
            // Host errors are surfaced through typed snapshots or return values.
        } catch (_: IllegalStateException) {
            // Ignore calls racing with caller-driven host shutdown.
        }
    }

    private companion object {
        const val PLAYHEAD_POLL_INTERVAL_MS = 250L
    }
}

private fun ULong.toClampedLong(): Long = coerceAtMost(Long.MAX_VALUE.toULong()).toLong()

private fun FfiMediaItem.toPlayerTrack(): PlayerTrack = PlayerTrack(
    id = id,
    title = title,
    artists = artists.toList(),
    album = album,
    durationMs = durationMs?.toClampedLong(),
)

private fun FfiQueueEntry.toPlayerTrack(): PlayerTrack = PlayerTrack(
    id = mediaId,
    title = title,
    artists = artists.toList(),
    album = album,
    durationMs = durationMs?.toClampedLong(),
)

private fun FfiPlaybackState.toTransportState(): TransportState = when (this) {
    FfiPlaybackState.IDLE -> TransportState.Idle
    FfiPlaybackState.LOADING -> TransportState.Loading
    FfiPlaybackState.BUFFERING -> TransportState.Buffering
    FfiPlaybackState.PLAYING -> TransportState.Playing
    FfiPlaybackState.PAUSED -> TransportState.Paused
    FfiPlaybackState.ERROR -> TransportState.Error
}

private fun FfiRepeatMode.toRepeatMode(): RepeatMode = when (this) {
    FfiRepeatMode.OFF -> RepeatMode.Off
    FfiRepeatMode.ALL -> RepeatMode.All
    FfiRepeatMode.ONE -> RepeatMode.One
}

private fun FfiPlayerError.toPlaybackProblem(): PlaybackProblem = when (this) {
    FfiPlayerError.Offline -> PlaybackProblem.Offline
    FfiPlayerError.NoActiveProvider,
    FfiPlayerError.NoMatch,
    FfiPlayerError.MatchNeedsReview,
    FfiPlayerError.Revoked,
    FfiPlayerError.PolicyDenied,
    -> PlaybackProblem.Unavailable
    FfiPlayerError.UpstreamTimeout,
    is FfiPlayerError.HttpStatus,
    FfiPlayerError.Playback,
    FfiPlayerError.Storage,
    FfiPlayerError.Io,
    FfiPlayerError.Plugin,
    -> PlaybackProblem.Failed
}

private fun FfiPlayerSnapshot.toUiSnapshot(liked: Boolean): PlayerUiSnapshot = PlayerUiSnapshot(
    track = currentItem?.toPlayerTrack(),
    loadId = loadId?.takeUnless { it == 0UL },
    state = state.toTransportState(),
    toggleWillPause = toggleWillPause,
    liked = if (currentItem != null) liked else false,
    shuffle = shuffle,
    repeat = repeatMode.toRepeatMode(),
    volume = volume.coerceIn(0f, 1f),
    problem = lastError?.toPlaybackProblem(),
)

private fun FfiQueueSnapshot.toUiSnapshot(): QueueUiSnapshot = QueueUiSnapshot(
    entries = entries.map { entry ->
        QueueRow(
            entryId = entry.entryId,
            track = entry.toPlayerTrack(),
        )
    },
    currentEntryId = currentEntryId,
)

private fun FfiPlayheadSnapshot.toUiSnapshot(): PlayheadUiSnapshot = PlayheadUiSnapshot(
    loadId = loadId.takeUnless { it == 0UL },
    positionMs = positionMs.toClampedLong(),
    durationMs = durationMs?.toClampedLong(),
)

private fun FfiLyrics.toLyricsResult(): LyricsResult {
    if (instrumental) return LyricsResult.Instrumental
    val plain = plainLyrics?.takeIf { it.isNotBlank() }
    val synced = syncedLyrics?.takeIf { it.isNotBlank() }
    return if (plain != null || synced != null) {
        LyricsResult.Text(plain = plain, synced = synced)
    } else {
        LyricsResult.Unavailable
    }
}

private fun FfiException.toLyricsResult(): LyricsResult = when (this) {
    is FfiException.Offline -> LyricsResult.Offline
    is FfiException.NotFound,
    is FfiException.NoActiveProvider,
    is FfiException.NoMatch,
    is FfiException.MatchNeedsReview,
    is FfiException.NotInstalled,
    is FfiException.Revoked,
    is FfiException.PolicyDenied,
    -> LyricsResult.Unavailable
    is FfiException.Init,
    is FfiException.Trust,
    is FfiException.BadSignature,
    is FfiException.Preflight,
    is FfiException.UpstreamTimeout,
    is FfiException.DeadlineExceeded,
    is FfiException.Cancelled,
    is FfiException.IdentityMismatch,
    is FfiException.HttpStatus,
    is FfiException.ResponseTooLarge,
    is FfiException.Plugin,
    is FfiException.InvalidArgument,
    is FfiException.Storage,
    is FfiException.BackupFormat,
    is FfiException.Playback,
    is FfiException.Io,
    -> LyricsResult.Failed
}
