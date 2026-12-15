package org.vehicoule.flutter

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiPlaybackState
import org.vehicoule.ffi.FfiPlayerError
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiSnapshotKind
import org.vehicoule.ffi.SnapshotObserver
import org.vehicoule.maintainPlaybackConnection

internal data class Sampling(val id: String, val load: Long?, val playing: Boolean, val duration: ULong?)

private fun FfiMediaItem.track() = Track(id, title, artists.joinToString(", "), liked, artworkAsset(id))

internal class PlaybackChanges : SnapshotObserver {
    val player = MutableStateFlow(0L)
    val library = MutableStateFlow(0L)
    val paused = MutableStateFlow(0L)

    override fun onSnapshotChanged(kind: FfiSnapshotKind, version: ULong) {
        when (kind) {
            FfiSnapshotKind.PLAYER -> player.update { it + 1 }
            FfiSnapshotKind.LIBRARY -> library.update { it + 1 }
            FfiSnapshotKind.PAUSED_PLAYHEAD -> paused.update { it + 1 }
            else -> Unit
        }
    }
}

internal suspend fun <S> PlaybackChanges.observeSnapshots(
    readPlayer: suspend () -> S,
    project: suspend (S, Long) -> Sampling?,
    tick: suspend () -> Unit = { delay(250) },
    readPosition: suspend (Sampling) -> Unit,
) {
    player.map { readPlayer() }
        .combine(library) { snapshot, version -> project(snapshot, version) }
        // Only changes to the active load or playback state should restart sampling.
        .distinctUntilChanged()
        .collectLatest { active ->
            if (active == null) return@collectLatest
            if (active.playing) {
                while (true) {
                    readPosition(active)
                    tick()
                }
            } else {
                paused.collectLatest { readPosition(active) }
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
        val ids = withContext(Dispatchers.IO) { app.preview }
        val changes = withContext(executor) { app.changes }
        var sentLibrary: Long? = null
        try {
            changes.observeSnapshots(
                readPlayer = { withContext(Dispatchers.IO) { app.host.playerSnapshot() } },
                project = { snapshot, library ->
                    val current = snapshot.currentItem
                    val (item, choices) = withContext(Dispatchers.IO) {
                        val host = app.host
                        val item = resolveItem(current, ids.firstOrNull(), host::getMediaItem)
                        val choices = if (library == sentLibrary) null
                            else ids.mapNotNull { host.getMediaItem(it)?.track() }
                        item to choices
                    }
                    sentLibrary = library
                    val wasSelected = selected
                    selected = current != null
                    if (selected) connect() else if (wasSelected) connection?.cancel()
                    val load = snapshot.loadId?.toLong()
                    emit(
                        Player(
                            choices = choices,
                            track = item?.track(),
                            loadId = load,
                            playing = snapshot.toggleWillPause,
                            selected = selected,
                            problem = snapshot.lastError?.problem(),
                            seekable = playerSeekable(snapshot.state, load, selected),
                        ),
                    )
                    current?.let {
                        Sampling(it.id, load, snapshot.state == FfiPlaybackState.PLAYING, item?.durationMs)
                    }
                },
                readPosition = { active ->
                    val sample = withContext(Dispatchers.IO) { app.host.playheadSnapshot() }
                    sample.position(active.load, active.duration)?.let(emit)
                },
            )
        } finally {
            connection?.cancel()
        }
    }

    suspend fun send(command: PlaybackCommand): PlaybackProblem? {
        // Only a first selection can wait for Media3. Never replay a tap across reconnection.
        if (!scope.isActive || (command.selectedId != null && !selected)) return PlaybackProblem.DISCONNECTED
        if (command.action == PlaybackAction.FAVORITE && command.selectedId == null) {
            return withContext(executor) { dispatch(command) }
        }
        val start = command.action == PlaybackAction.START && command.selectedId == null
        val controller = (if (start) connect() else connection) ?: return PlaybackProblem.DISCONNECTED
        val token = if (start) controller.awaitGeneration(generation) else generation.value
        val problem = withContext(executor) {
            if (token == null || !controller.isActive || generation.value !== token || app.playbackGeneration !== token) {
                PlaybackProblem.DISCONNECTED
            } else {
                dispatch(command)
            }
        }
        if (start && problem != null && !selected) controller.cancel()
        return problem
    }

    private fun dispatch(command: PlaybackCommand): PlaybackProblem? {
        if (!scope.isActive) return PlaybackProblem.DISCONNECTED
        return try {
            val host = app.host
            val snapshot = host.playerSnapshot()
            if (!command.matches(snapshot.currentItem?.id, snapshot.loadId?.toLong(), snapshot.state, snapshot.toggleWillPause)) {
                return PlaybackProblem.UNAVAILABLE
            }
            val id = command.mediaId
            when (command.action) {
                PlaybackAction.START -> {
                    if (id !in app.preview) return PlaybackProblem.UNAVAILABLE
                    if (!host.playbackSetQueueForSelection(listOf(id), 0uL, command.selectedId, snapshot.loadId)) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                }
                PlaybackAction.TOGGLE -> {
                    if (!host.playbackTogglePlayPauseForSelection(id, snapshot.loadId, command.playing)) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                }
                PlaybackAction.SEEK -> {
                    val positionMs = command.positionMs?.takeIf { it >= 0L } ?: return PlaybackProblem.UNAVAILABLE
                    if (!host.playbackSeekForSelection(id, snapshot.loadId, positionMs.toULong())) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                }
                PlaybackAction.FAVORITE -> {
                    if (id != command.selectedId && id !in app.preview) return PlaybackProblem.UNAVAILABLE
                    val item = host.getMediaItem(id) ?: return PlaybackProblem.UNAVAILABLE
                    if (item.liked == command.liked) host.setLiked(id, !command.liked, System.currentTimeMillis())
                }
            }
            null
        } catch (error: FfiException) {
            error.problem()
        }
    }
}

internal fun resolveItem(
    current: FfiMediaItem?,
    fallbackId: String?,
    lookup: (String) -> FfiMediaItem?,
): FfiMediaItem? = (current?.id ?: fallbackId)?.let(lookup) ?: current

internal fun seekAllowed(state: FfiPlaybackState, load: Long?): Boolean = when (state) {
    FfiPlaybackState.LOADING, FfiPlaybackState.IDLE -> false
    FfiPlaybackState.PLAYING, FfiPlaybackState.BUFFERING -> load != null && load > 0L
    FfiPlaybackState.PAUSED -> load == null || load > 0L
    FfiPlaybackState.ERROR -> load == null
}

internal fun playerSeekable(state: FfiPlaybackState, load: Long?, selected: Boolean): Boolean =
    selected && seekAllowed(state, load)

// Revalidate after queuing on the service executor, including a reload of the same item.
internal fun PlaybackCommand.matches(
    currentId: String?,
    load: Long?,
    state: FfiPlaybackState,
    willPause: Boolean,
): Boolean =
    selectedId == currentId && loadId == load && when (action) {
        PlaybackAction.TOGGLE -> mediaId == currentId && playing == willPause
        PlaybackAction.SEEK ->
            currentId != null &&
                mediaId == currentId &&
                seekAllowed(state, load) &&
                positionMs != null &&
                positionMs >= 0L
        PlaybackAction.START, PlaybackAction.FAVORITE -> true
    }

internal fun FfiPlayheadSnapshot.position(load: Long?, fallback: ULong?): Position? {
    if (loadId.toLong().takeUnless { it == 0L } != load) return null
    val duration = durationMs?.takeIf { it > 0uL } ?: fallback ?: 0uL
    return Position(load, positionMs.toLong(), duration.toLong(), isPlaying)
}

private fun FfiException.problem() = when (this) {
    is FfiException.Storage -> PlaybackProblem.STORAGE
    is FfiException.Offline -> PlaybackProblem.OFFLINE
    is FfiException.NotFound -> PlaybackProblem.UNAVAILABLE
    else -> PlaybackProblem.FAILED
}

private fun FfiPlayerError.problem() = when (this) {
    FfiPlayerError.Offline -> PlaybackProblem.OFFLINE
    FfiPlayerError.Storage -> PlaybackProblem.STORAGE
    FfiPlayerError.NoActiveProvider, FfiPlayerError.NoMatch, FfiPlayerError.MatchNeedsReview,
    FfiPlayerError.Revoked, FfiPlayerError.PolicyDenied -> PlaybackProblem.UNAVAILABLE
    else -> PlaybackProblem.FAILED
}
