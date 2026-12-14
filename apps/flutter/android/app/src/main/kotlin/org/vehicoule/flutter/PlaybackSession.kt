package org.vehicoule.flutter

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiPlaybackState
import org.vehicoule.ffi.FfiPlayerError
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiSnapshotKind
import org.vehicoule.ffi.SnapshotObserver
import org.vehicoule.maintainPlaybackConnection

internal class PlaybackChanges : SnapshotObserver {
    val player = MutableStateFlow(0L)
    val paused = MutableStateFlow(0L)

    override fun onSnapshotChanged(kind: FfiSnapshotKind, version: ULong) {
        when (kind) {
            FfiSnapshotKind.PLAYER, FfiSnapshotKind.LIBRARY -> player.update { it + 1 }
            FfiSnapshotKind.PAUSED_PLAYHEAD -> paused.update { it + 1 }
            else -> Unit
        }
    }
}

// Pigeon launches commands independently of the activity. Stop waiting when its controller dies.
internal suspend fun Job.awaitGeneration(generation: MutableStateFlow<Any?>): Any? =
    withTimeoutOrNull(5_000) {
        val ready = async { generation.first { it != null } }
        try {
            select {
                this@awaitGeneration.onJoin { null }
                ready.onAwait { it }
            }
        } finally {
            ready.cancel()
        }
    }

internal class PlaybackSession(
    private val app: FlutterPlaybackApplication,
    private val scope: CoroutineScope,
    private val emit: (PlaybackEvent) -> Unit,
) {
    private val executor = app.playbackExecutor.asCoroutineDispatcher()
    private val generation = MutableStateFlow<Any?>(null)
    private var connection: Job? = null
    private var selected = false

    private fun connect(): Job {
        connection?.takeIf { it.isActive }?.let { return it }
        return scope.launch {
            app.maintainPlaybackConnection(
                onConnected = {
                    generation.value = app.playbackGeneration
                    emit(Connection(generation.value != null))
                },
                onDisconnected = {
                    if (generation.value != null) emit(Connection(false))
                    generation.value = null
                },
            )
        }.also { connection = it }
    }

    suspend fun observe() {
        emit(Connection(false))
        val changes = withContext(executor) { app.changes }
        changes.player.collectLatest {
            val (snapshot, item) = withContext(Dispatchers.IO) {
                val preview = app.preview
                val current = app.host.playerSnapshot()
                current to (current.currentItem ?: preview)?.let { app.host.getMediaItem(it.id) }
            }
            val wasSelected = selected
            selected = snapshot.currentItem != null
            if (selected) connect() else if (wasSelected) connection?.cancel()
            val track = item?.let { Track(it.id, it.title, it.artists.joinToString(", "), it.liked, artworkAsset(it.id)) }
            val load = snapshot.loadId?.toLong()
            emit(Player(track, load, snapshot.toggleWillPause, selected, snapshot.lastError?.problem()))
            if (!selected) return@collectLatest
            changes.paused.collectLatest {
                do {
                    val sample = withContext(Dispatchers.IO) { app.host.playheadSnapshot() }
                    sample.position(load, item?.durationMs)?.let(emit)
                    if (snapshot.state != FfiPlaybackState.PLAYING) break
                    delay(250)
                } while (true)
            }
        }
    }

    suspend fun send(action: PlaybackAction, mediaId: String): PlaybackProblem? {
        val start = action == PlaybackAction.START
        val controller = (if (start) connect() else connection) ?: return PlaybackProblem.DISCONNECTED
        val token = if (start) controller.awaitGeneration(generation) else generation.value
        val problem = if (token == null) PlaybackProblem.DISCONNECTED
            else dispatch(action, mediaId, controller, token)
        if (start && problem != null && !selected) controller.cancel()
        return problem
    }

    private suspend fun dispatch(
        action: PlaybackAction,
        mediaId: String,
        controller: Job,
        token: Any,
    ): PlaybackProblem? {
        return withContext(executor) {
            if (!controller.isActive || generation.value !== token || app.playbackGeneration !== token) {
                return@withContext PlaybackProblem.DISCONNECTED
            }
            try {
                val host = app.host
                val current = host.playerSnapshot().currentItem
                if (action == PlaybackAction.START) {
                    if (current != null || app.preview?.id != mediaId) return@withContext PlaybackProblem.UNAVAILABLE
                    host.playbackSetQueue(listOf(mediaId), 0uL)
                } else {
                    if (current?.id != mediaId) return@withContext PlaybackProblem.UNAVAILABLE
                    if (action == PlaybackAction.TOGGLE) host.playbackTogglePlayPause()
                    else {
                        val item = host.getMediaItem(mediaId) ?: return@withContext PlaybackProblem.UNAVAILABLE
                        host.setLiked(mediaId, !item.liked, System.currentTimeMillis())
                    }
                }
                null
            } catch (error: FfiException) {
                when (error) {
                    is FfiException.Storage -> PlaybackProblem.STORAGE
                    is FfiException.Offline -> PlaybackProblem.OFFLINE
                    is FfiException.NotFound -> PlaybackProblem.UNAVAILABLE
                    else -> PlaybackProblem.FAILED
                }
            }
        }
    }
}

internal fun FfiPlayheadSnapshot.position(load: Long?, fallback: ULong?): Position? {
    if (loadId.toLong().takeUnless { it == 0L } != load) return null
    val duration = durationMs?.takeIf { it > 0uL } ?: fallback ?: 0uL
    return Position(load, if (duration == 0uL) 0.0 else positionMs.toDouble() / duration.toDouble())
}

private fun FfiPlayerError.problem() = when (this) {
    FfiPlayerError.Offline -> PlaybackProblem.OFFLINE
    FfiPlayerError.Storage -> PlaybackProblem.STORAGE
    FfiPlayerError.NoActiveProvider, FfiPlayerError.NoMatch, FfiPlayerError.MatchNeedsReview,
    FfiPlayerError.Revoked, FfiPlayerError.PolicyDenied -> PlaybackProblem.UNAVAILABLE
    else -> PlaybackProblem.FAILED
}
