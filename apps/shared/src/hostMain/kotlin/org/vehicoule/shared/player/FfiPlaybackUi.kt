package org.vehicoule.shared.player

import androidx.compose.ui.graphics.ImageBitmap
import java.io.Closeable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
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
    private val decodeArtwork: (String) -> ImageBitmap?,
    commandDispatcher: CoroutineDispatcher? = null,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val nowMs: () -> Long = System::currentTimeMillis,
) : PlaybackUi, Closeable {
    private val closed = AtomicBoolean(false)
    private val observerAttached = AtomicBoolean(false)

    private val playerLock = Any()
    private val queueLock = Any()
    private val playheadLock = Any()
    private val pollingLock = Any()

    private var lastPlayerVersion: ULong? = null
    private var lastQueueVersion: ULong? = null
    private var pendingRepeat: Pair<ULong, FfiRepeatMode>? = null
    private var activePollJob: Job? = null
    private var seekRefreshJob: Job? = null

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
    private val playerRefreshes = Channel<Unit>(Channel.CONFLATED)
    private val queueRefreshes = Channel<Unit>(Channel.CONFLATED)

    private val observer = object : SnapshotObserver {
        override fun onSnapshotChanged(kind: FfiSnapshotKind, version: ULong) {
            if (closed.get()) return
            when (kind) {
                FfiSnapshotKind.PLAYER -> playerRefreshes.trySend(Unit)
                FfiSnapshotKind.QUEUE -> queueRefreshes.trySend(Unit)
                FfiSnapshotKind.HOME, FfiSnapshotKind.LIBRARY -> Unit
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

    override suspend fun artwork(mediaId: String): ImageBitmap? {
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
                decodeArtwork(cached.path)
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
        scope.cancel()
        ownedCommandExecutor?.shutdown()
    }

    private fun startLoops() {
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
                PlayerIntent.TogglePlayback -> {
                    if (host.playerSnapshot().state == FfiPlaybackState.BUFFERING) {
                        host.playbackPause()
                    } else {
                        host.playbackTogglePlayPause()
                    }
                }
                PlayerIntent.Previous -> host.playbackPrevious()
                PlayerIntent.Next -> host.playbackNext()
                PlayerIntent.ToggleShuffle -> host.playbackToggleShuffle()
                PlayerIntent.CycleRepeat -> {
                    val snapshot = host.playerSnapshot()
                    val current = pendingRepeat
                        ?.takeIf { it.first == snapshot.version }
                        ?.second
                        ?: snapshot.repeatMode
                    val nextMode = current.next()
                    pendingRepeat = snapshot.version to nextMode
                    host.playbackSetRepeatMode(nextMode)
                }
                is PlayerIntent.SetLiked -> {
                    host.setLiked(intent.mediaId, intent.liked, nowMs())
                    refreshLikedForCurrentTrack(intent.mediaId)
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
        val scopedLoadId = intent.loadId?.takeUnless { it == 0UL }
        val before = _playhead.value
        if (scopedLoadId != null) {
            host.playbackSeekForLoad(scopedLoadId, targetPositionMs.toULong())
        } else {
            host.playbackSeek(targetPositionMs.toULong())
        }
        val after = refreshPlayhead()
        val currentPlayer = _player.value
        if (currentPlayer.state != TransportState.Playing &&
            shouldRefreshPausedSeek(currentPlayer, before, after, scopedLoadId, targetPositionMs)
        ) {
            schedulePausedSeekRefresh(
                baselinePositionMs = after.positionMs,
                targetLoadId = scopedLoadId ?: currentPlayer.loadId,
                targetPositionMs = targetPositionMs,
            )
        }
    }

    private fun shouldRefreshPausedSeek(
        playerSnapshot: PlayerUiSnapshot,
        before: PlayheadUiSnapshot,
        after: PlayheadUiSnapshot,
        scopedLoadId: ULong?,
        targetPositionMs: Long,
    ): Boolean {
        if (playerSnapshot.track == null) return false
        if (scopedLoadId != null && playerSnapshot.loadId != null && scopedLoadId != playerSnapshot.loadId) {
            return false
        }
        if (after.positionMs == targetPositionMs) return false
        if (after.positionMs != before.positionMs &&
            abs(after.positionMs - targetPositionMs) <= SEEK_SETTLE_TOLERANCE_MS
        ) {
            return false
        }
        return true
    }

    private fun refreshPlayer() {
        if (closed.get()) return
        val updated = synchronized(playerLock) {
            if (closed.get()) return
            val snapshot = host.playerSnapshot()
            val previous = lastPlayerVersion
            if (previous != null && snapshot.version <= previous) return
            val liked = resolveAuthoritativeLiked(snapshot.currentItem)
            lastPlayerVersion = snapshot.version
            _player.value = snapshot.toUiSnapshot(liked = liked)
            true
        }
        if (updated) {
            refreshPlayhead()
            syncPlayheadPolling()
        }
    }

    private fun refreshLikedForCurrentTrack(mediaId: String) {
        if (closed.get()) return
        val versionAdvanced = synchronized(playerLock) {
            if (closed.get()) return
            val snapshot = host.playerSnapshot()
            val previous = lastPlayerVersion
            if (previous != null && snapshot.version < previous) return
            val currentItem = snapshot.currentItem ?: return
            if (currentItem.id != mediaId) return
            val liked = resolveAuthoritativeLiked(currentItem)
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

    private fun resolveAuthoritativeLiked(item: FfiMediaItem?): Boolean {
        if (item == null) return false
        val stored = try {
            host.getMediaItem(item.id)
        } catch (_: FfiException) {
            null
        } catch (_: IllegalStateException) {
            null
        }
        return stored?.liked ?: item.liked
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

    private fun refreshPlayhead(): PlayheadUiSnapshot {
        if (closed.get()) return _playhead.value
        return synchronized(playheadLock) {
            if (closed.get()) return _playhead.value
            val mapped = host.playheadSnapshot().toUiSnapshot()
            _playhead.value = mapped
            mapped
        }
    }

    private fun syncPlayheadPolling() {
        synchronized(pollingLock) {
            val state = _player.value.state
            val shouldPoll = !closed.get() && state == TransportState.Playing
            if (shouldPoll) {
                seekRefreshJob?.cancel()
                seekRefreshJob = null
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
                if (closed.get() || state == TransportState.Idle) {
                    seekRefreshJob?.cancel()
                    seekRefreshJob = null
                }
            }
        }
    }

    private fun schedulePausedSeekRefresh(
        baselinePositionMs: Long,
        targetLoadId: ULong?,
        targetPositionMs: Long,
    ) {
        synchronized(pollingLock) {
            seekRefreshJob?.cancel()
            seekRefreshJob = null
            if (closed.get() || _player.value.state == TransportState.Playing) return
            seekRefreshJob = scope.launch(ioDispatcher) {
                var lastPositionMs = baselinePositionMs
                var moved = false
                repeat(PAUSED_SEEK_MAX_ATTEMPTS) {
                    delay(PAUSED_SEEK_INTERVAL_MS)
                    if (closed.get() || _player.value.state == TransportState.Playing) return@launch
                    val current = runHostGuardValue { refreshPlayhead() } ?: return@launch
                    if (targetLoadId != null && current.loadId != null && current.loadId != targetLoadId) {
                        return@launch
                    }
                    if (current.positionMs != baselinePositionMs) {
                        if (abs(current.positionMs - targetPositionMs) <= SEEK_SETTLE_TOLERANCE_MS) {
                            return@launch
                        }
                        if (moved && current.positionMs == lastPositionMs) {
                            return@launch
                        }
                        moved = true
                    }
                    lastPositionMs = current.positionMs
                }
            }
        }
    }

    private fun cancelPollingJobs() {
        synchronized(pollingLock) {
            activePollJob?.cancel()
            activePollJob = null
            seekRefreshJob?.cancel()
            seekRefreshJob = null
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

    private inline fun <T> runHostGuardValue(block: () -> T): T? =
        try {
            block()
        } catch (error: CancellationException) {
            throw error
        } catch (_: FfiException) {
            null
        } catch (_: IllegalStateException) {
            null
        }

    private companion object {
        const val PLAYHEAD_POLL_INTERVAL_MS = 250L
        const val PAUSED_SEEK_INTERVAL_MS = 125L
        const val PAUSED_SEEK_MAX_ATTEMPTS = 8
        const val SEEK_SETTLE_TOLERANCE_MS = 250L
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

private fun FfiRepeatMode.next(): FfiRepeatMode = when (this) {
    FfiRepeatMode.OFF -> FfiRepeatMode.ALL
    FfiRepeatMode.ALL -> FfiRepeatMode.ONE
    FfiRepeatMode.ONE -> FfiRepeatMode.OFF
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
