package org.vehicoule.flutter

import java.time.ZonedDateTime
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.vehicoule.ffi.FfiAppLanguage
import org.vehicoule.ffi.FfiAppSettings
import org.vehicoule.ffi.FfiAppTheme
import org.vehicoule.ffi.FfiCatalogCheckResult
import org.vehicoule.ffi.FfiCatalogEntry
import org.vehicoule.ffi.FfiDownloadStatus
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiLocalFolder
import org.vehicoule.ffi.FfiLyrics
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiMusicPlaylist
import org.vehicoule.ffi.FfiOfflineAction
import org.vehicoule.ffi.FfiOfflineEntry
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.ffi.FfiPlaybackState
import org.vehicoule.ffi.FfiPlayerError
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiPlaylistAction
import org.vehicoule.ffi.FfiPlaylistEdit
import org.vehicoule.ffi.FfiPluginActionResult
import org.vehicoule.ffi.FfiPluginCatalogState
import org.vehicoule.ffi.FfiPluginInfo
import org.vehicoule.ffi.FfiQueueSnapshot
import org.vehicoule.ffi.FfiRepeatMode
import org.vehicoule.ffi.FfiSnapshotKind
import org.vehicoule.ffi.SnapshotObserver
import org.vehicoule.ffi.VehicouleHostInterface
import org.vehicoule.maintainPlaybackConnection

internal data class Sampling(val id: String, val load: Long?, val playing: Boolean, val duration: ULong?)

private fun FfiMediaItem.track(
    parentId: String? = null,
    playlistId: String? = null,
    localOrigin: String? = null,
    downloadId: String? = null,
) = Track(
    id = id,
    title = title,
    artist = artists.joinToString(", "),
    liked = liked,
    artworkAsset = artworkAsset(id, artworkUrl),
    discNumber = discNumber?.toLong(),
    trackNumber = trackNumber?.toLong(),
    parentId = parentId,
    playlistId = playlistId,
    localOrigin = localOrigin,
    downloadId = downloadId,
)

private fun FfiMediaItem.destination() = MusicDestination(
    id = id,
    title = title,
    artist = kind == FfiMediaKind.ARTIST,
    liked = liked,
    subtitle = subtitle?.ifBlank { null } ?: artists.filter { it.isNotBlank() }.joinToString(", ").ifBlank { null },
    artworkAsset = artworkAsset(id, artworkUrl),
)

private fun FfiMusicPlaylist.playlist() = MusicPlaylist(
    id = id,
    title = title,
    version = version,
    count = count.toLong(),
    artworkAsset = coverId?.let(::mediaArtworkRef),
)

private fun FfiLocalFolder.folder() = LocalFolder(
    id = id,
    title = title,
    count = count.toLong(),
    revoked = revoked,
    failed = failed,
)

private fun ULong.toNonNegativeLong(): Long = minOf(this, Long.MAX_VALUE.toULong()).toLong()

private fun FfiUniverse.offlineUniverse() = when (this) {
    FfiUniverse.MUSIC -> OfflineUniverse.MUSIC
    FfiUniverse.VIDEO -> OfflineUniverse.VIDEO
    FfiUniverse.BOOKS -> OfflineUniverse.BOOKS
}

private fun FfiDownloadStatus.offlineStatus() = when (this) {
    FfiDownloadStatus.QUEUED -> OfflineStatus.QUEUED
    FfiDownloadStatus.DOWNLOADING -> OfflineStatus.DOWNLOADING
    FfiDownloadStatus.COMPLETED -> OfflineStatus.COMPLETED
    FfiDownloadStatus.FAILED -> OfflineStatus.FAILED
    FfiDownloadStatus.CANCELLED -> OfflineStatus.CANCELLED
}

private fun OfflineAction.toFfi() = when (this) {
    OfflineAction.CANCEL -> FfiOfflineAction.CANCEL
    OfflineAction.RETRY -> FfiOfflineAction.RETRY
    OfflineAction.REMOVE -> FfiOfflineAction.REMOVE
}

private fun FfiOfflineEntry.offlineEntry(transfers: Boolean): OfflineEntry {
    val playableMusicTrack =
        !transfers &&
            playable &&
            status == FfiDownloadStatus.COMPLETED &&
            item.universe == FfiUniverse.MUSIC &&
            item.kind == FfiMediaKind.TRACK &&
            id.isNotBlank()
    return OfflineEntry(
        id = id,
        version = version,
        item = item.track(downloadId = if (playableMusicTrack) id else null),
        universe = item.universe.offlineUniverse(),
        status = status.offlineStatus(),
        downloadedBytes = downloadedBytes.toNonNegativeLong(),
        totalBytes = totalBytes?.toNonNegativeLong(),
        reclaimableBytes = reclaimableBytes.toNonNegativeLong(),
        playable = playableMusicTrack,
        canCancel = canCancel,
        canRetry = canRetry,
        canRemove = canRemove,
    )
}

private fun Long?.toPlaylistIndex(): UInt? =
    this?.takeIf { it in 0L..UInt.MAX_VALUE.toLong() }?.toUInt()

private fun PlaylistEdit.toFfi(): FfiPlaylistEdit? {
    fun reqId() = id?.takeIf { it.isNotBlank() }
    fun reqVersion() = version?.takeIf { it.isNotBlank() }
    fun reqTitle() = title?.takeIf { it.isNotBlank() }
    fun reqTrackId() = trackId?.takeIf { it.isNotBlank() }
    return when (action) {
        PlaylistAction.CREATE -> {
            if (id != null || version != null || trackId != null || position != null || target != null) return null
            val title = reqTitle() ?: return null
            FfiPlaylistEdit(FfiPlaylistAction.CREATE, null, null, title, null, null, null)
        }
        PlaylistAction.RENAME -> {
            if (trackId != null || position != null || target != null) return null
            val id = reqId() ?: return null
            val version = reqVersion() ?: return null
            val title = reqTitle() ?: return null
            FfiPlaylistEdit(FfiPlaylistAction.RENAME, id, version, title, null, null, null)
        }
        PlaylistAction.APPEND -> {
            if (title != null || position != null || target != null) return null
            val id = reqId() ?: return null
            val version = reqVersion() ?: return null
            val trackId = reqTrackId() ?: return null
            FfiPlaylistEdit(FfiPlaylistAction.APPEND, id, version, null, trackId, null, null)
        }
        PlaylistAction.REMOVE -> {
            if (title != null || trackId != null || target != null) return null
            val id = reqId() ?: return null
            val version = reqVersion() ?: return null
            val position = position.toPlaylistIndex() ?: return null
            FfiPlaylistEdit(FfiPlaylistAction.REMOVE, id, version, null, null, position, null)
        }
        PlaylistAction.MOVE -> {
            if (title != null || trackId != null) return null
            val id = reqId() ?: return null
            val version = reqVersion() ?: return null
            val position = position.toPlaylistIndex() ?: return null
            val target = target.toPlaylistIndex() ?: return null
            FfiPlaylistEdit(FfiPlaylistAction.MOVE, id, version, null, null, position, target)
        }
        PlaylistAction.DELETE -> {
            if (title != null || trackId != null || position != null || target != null) return null
            val id = reqId() ?: return null
            val version = reqVersion() ?: return null
            FfiPlaylistEdit(FfiPlaylistAction.DELETE, id, version, null, null, null, null)
        }
    }
}

private fun FfiRepeatMode.toPigeon() = when (this) {
    FfiRepeatMode.OFF -> PlaybackRepeatMode.OFF
    FfiRepeatMode.ALL -> PlaybackRepeatMode.ALL
    FfiRepeatMode.ONE -> PlaybackRepeatMode.ONE
}

private fun FfiMediaItem.isMusicTrack() =
    universe == FfiUniverse.MUSIC && kind == FfiMediaKind.TRACK

private fun FfiMediaItem.isLikedTrack() =
    liked && isMusicTrack()

internal class PlaybackChanges : SnapshotObserver {
    val player = MutableStateFlow(0L)
    val library = MutableStateFlow(0L)
    val paused = MutableStateFlow(0L)
    val queue = MutableStateFlow(0L)
    val home = MutableStateFlow(0L to 0L)

    override fun onSnapshotChanged(kind: FfiSnapshotKind, version: ULong) {
        when (kind) {
            FfiSnapshotKind.PLAYER -> player.update { it + 1 }
            FfiSnapshotKind.LIBRARY -> library.update { it + 1 }
            FfiSnapshotKind.PAUSED_PLAYHEAD -> paused.update { it + 1 }
            FfiSnapshotKind.QUEUE -> queue.update { it + 1 }
            FfiSnapshotKind.HOME -> home.update { (seq, _) -> (seq + 1) to version.toNonNegativeLong() }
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
internal suspend fun <T : Any> Job.awaitGeneration(
    generation: MutableStateFlow<T?>,
    timeoutMs: Long = 5_000,
): T? =
    withTimeoutOrNull(timeoutMs) {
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

internal interface PlaybackRuntime {
    val host: VehicouleHostInterface
    val executor: CoroutineDispatcher
    val io: CoroutineDispatcher get() = Dispatchers.IO
    val changes: PlaybackChanges
    fun imports(): List<String> = emptyList()
    val preview: List<String>
    val playbackGeneration: Any?

    suspend fun maintainConnection(onConnected: () -> Unit, onDisconnected: () -> Unit)
}

internal class AppPlaybackRuntime(private val app: FlutterPlaybackApplication) : PlaybackRuntime {
    override val host: VehicouleHostInterface get() = app.host
    override val executor: CoroutineDispatcher = app.playbackExecutor.asCoroutineDispatcher()
    override val changes: PlaybackChanges get() = app.changes
    override fun imports() = host.recentAudioImports()
    override val preview: List<String> get() = app.preview
    override val playbackGeneration: Any? get() = app.playbackGeneration

    override suspend fun maintainConnection(
        onConnected: () -> Unit,
        onDisconnected: () -> Unit,
    ) = app.maintainPlaybackConnection(
        onConnected = { onConnected() },
        onDisconnected = onDisconnected,
    )
}

internal class PlaybackSession(
    private val runtime: PlaybackRuntime,
    private val scope: CoroutineScope,
    private val emit: (PlaybackEvent) -> Unit,
    private val tick: suspend () -> Unit = { delay(250) },
    private val connectTimeoutMs: Long = 5_000,
) {
    // Both the retry job and the service can outlive a controller. Use reference identity per binding.
    private class ControllerLease(val owner: Job, val service: Any)

    private val currentLease = MutableStateFlow<ControllerLease?>(null)
    private var connection: Job? = null
    private var startGeneration = 0L
    private var selected = false
    // Only IDs already projected to this session can start playback. Never query
    // the recent list on the FIFO dispatcher. Rust rechecks the item on admission.
    // Confined to the command executor. Only the last removal from Liked tracks has an undo action.
    private var removedId: String? = null
    @Volatile private var importedIds: Set<String> = emptySet()
    // The session and Pigeon handlers share the main dispatcher.
    private var libraryChanges: MutableStateFlow<Long>? = null
    private var queueChanges: MutableStateFlow<Long>? = null

    private fun connect(): Job {
        connection?.takeIf { it.isActive }?.let { return it }
        val job = scope.launch(start = CoroutineStart.LAZY) {
            val owner = coroutineContext.job
            runtime.maintainConnection(
                onConnected = {
                    if (connection !== owner || !owner.isActive) return@maintainConnection
                    val token = runtime.playbackGeneration
                    currentLease.value = token?.let { ControllerLease(owner, it) }
                    emit(Connection(token != null))
                },
                onDisconnected = {
                    if (connection !== owner) return@maintainConnection
                    val wasConnected = currentLease.value != null
                    currentLease.value = null
                    if (wasConnected) emit(Connection(false))
                },
            )
        }
        connection = job
        job.start()
        return job
    }

    private fun disconnect(job: Job?, notify: Boolean = true) {
        if (job == null) return
        job.cancel()
        if (connection === job) {
            connection = null
            if (currentLease.value != null) {
                currentLease.value = null
                if (notify) emit(Connection(false))
            }
        }
    }

    suspend fun observe() {
        emit(Connection(false))
        val samples = withContext(runtime.io) { runtime.preview }
        var imports = emptyList<String>()
        val changes = withContext(runtime.executor) { runtime.changes }
        libraryChanges = changes.library
        queueChanges = changes.queue
        var sentLibrary: Long? = null
        val queueJob = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            changes.queue.drop(1).collect { revision ->
                emit(QueueChanged(revision))
            }
        }
        val homeJob = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            changes.home.drop(1).collect { (_, version) ->
                emit(HomeChanged(version))
            }
        }
        try {
            changes.observeSnapshots(
                readPlayer = { withContext(runtime.io) { runtime.host.playerSnapshot() } },
                project = { snapshot, library ->
                    val current = snapshot.currentItem
                    val (item, choices) = withContext(runtime.io) {
                        val host = runtime.host
                        // Reuse even a missing result; the selection and choices must agree
                        // on the same library read without caching across emissions.
                        if (library != sentLibrary) imports = runtime.imports()
                        val ids = imports.ifEmpty { samples }
                        val preview = if (library == sentLibrary) null
                            else ids.toSet().associateWith(host::getMediaItem)
                        val item = resolveItem(current, ids.firstOrNull()) { id ->
                            if (preview != null && id in preview) preview[id] else host.getMediaItem(id)
                        }
                        val choices = preview?.let { byId ->
                            ids.mapNotNull { id ->
                                val track = byId[id]?.track() ?: return@mapNotNull null
                                if (id in imports) track.copy(imported = true) else track
                            }
                        }
                        item to choices
                    }
                    if (choices != null) importedIds = imports.toSet()
                    sentLibrary = library
                    val wasSelected = selected
                    selected = current != null
                    if (selected) connect() else if (wasSelected) disconnect(connection)
                    val load = snapshot.loadId?.toLong()
                    emit(
                        Player(
                            choices = choices,
                            libraryRevision = if (choices != null) library else null,
                            track = item?.track(),
                            loadId = load,
                            playing = snapshot.toggleWillPause,
                            selected = selected,
                            problem = snapshot.lastError?.problem(),
                            seekable = snapshot.seekable,
                            repeatMode = snapshot.repeatMode.toPigeon(),
                            shuffle = snapshot.shuffle,
                            queueRevision = changes.queue.value,
                        ),
                    )
                    current?.let {
                        Sampling(it.id, load, snapshot.state == FfiPlaybackState.PLAYING, item?.durationMs)
                    }
                },
                tick = tick,
                readPosition = { active ->
                    val sample = withContext(runtime.io) { runtime.host.playheadSnapshot() }
                    sample.position(active.load, active.duration)?.let(emit)
                },
            )
        } finally {
            queueJob.cancel()
            homeJob.cancel()
            disconnect(connection, notify = false)
        }
    }

    // A Pigeon call can outlive the STARTED session and a synchronous SQLite read.
    suspend fun musicPage(revision: Long, offset: Long, limit: Long, view: ListeningView? = null, excluded: String? = null): MusicPage? {
        if (!scope.isActive) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return MusicPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        val result = withContext(runtime.io) {
            try {
                val host = runtime.host
                if (view == null) {
                    val page = host.musicPage(offset.toUInt(), limit.toUInt())
                    MusicPage(
                        tracks = page.tracks.map { it.track() },
                        overview = page.overview?.let {
                            MusicOverview(it.savedTracks, it.likedTracks, it.hasHistory, it.hasAlbums, it.hasArtists)
                        },
                    )
                } else {
                    val entries = if (view == ListeningView.SHUFFLE_HISTORY) {
                        listOfNotNull(host.shuffleHistory(excluded))
                    } else if (view == ListeningView.HISTORY) {
                        host.musicHistory(offset.toUInt(), limit.toUInt())
                    } else {
                        val (previous, current, end) = view.windows(ZonedDateTime.now())
                        host.musicChart(previous, current, end)
                    }
                    MusicPage(entries.map {
                        it.track.track().copy(listening = ListeningInfo(it.occurrence, it.startedAtMs, it.plays, it.delta))
                    })
                }
            } catch (error: FfiException) {
                MusicPage(emptyList(), problem = error.problem())
            }
        }
        return result.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun directoryPage(
        revision: Long,
        artists: Boolean,
        favoritesOnly: Boolean,
        offset: Long,
        limit: Long,
    ): DirectoryPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return DirectoryPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        val result = withContext(runtime.io) {
            try {
                val host = runtime.host
                val items = host.musicDirectory(artists, favoritesOnly, offset.toUInt(), limit.toUInt())
                val artistIndex = if (artists && offset == 0L) {
                    if (!scope.isActive || changes.value != revision) return@withContext null
                    host.musicArtistIndex(favoritesOnly)
                } else {
                    null
                }
                DirectoryPage(items.map { it.destination() }, artistIndex = artistIndex)
            } catch (error: FfiException) {
                DirectoryPage(emptyList(), problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun artistPage(
        revision: Long,
        bucket: String,
        favoritesOnly: Boolean,
        offset: Long,
        limit: Long,
    ): DirectoryPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (bucket.isBlank() || offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return DirectoryPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        val result = withContext(runtime.io) {
            try {
                val items = runtime.host.musicArtistPage(bucket, favoritesOnly, offset.toUInt(), limit.toUInt())
                DirectoryPage(items.map { it.destination() })
            } catch (error: FfiException) {
                DirectoryPage(emptyList(), problem = error.problem())
            }
        }
        return result.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun detailPage(
        revision: Long,
        parentId: String,
        offset: Long,
        limit: Long,
    ): MusicPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return MusicPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        if (parentId.isBlank()) return MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
        val result = withContext(runtime.io) {
            try {
                val host = runtime.host
                val destination = host.musicDestination(parentId)
                if (destination == null) {
                    MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
                } else {
                    if (!scope.isActive || changes.value != revision) return@withContext null
                    val tracks = host.musicDetail(parentId, offset.toUInt(), limit.toUInt())
                    val discs = if (offset == 0L && destination.kind == FfiMediaKind.ALBUM) {
                        if (!scope.isActive || changes.value != revision) return@withContext null
                        host.musicDiscs(parentId).map { it.toLong() }
                    } else {
                        null
                    }
                    MusicPage(tracks.map { it.track(parentId) }, discs = discs)
                }
            } catch (error: FfiException) {
                MusicPage(emptyList(), problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun discPage(
        revision: Long,
        parentId: String,
        disc: Long,
        offset: Long,
        limit: Long,
    ): MusicPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (disc !in 0L..UInt.MAX_VALUE.toLong() || offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return MusicPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        if (parentId.isBlank()) return MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
        val result = withContext(runtime.io) {
            try {
                val host = runtime.host
                val destination = host.musicDestination(parentId)
                if (destination == null || destination.kind != FfiMediaKind.ALBUM) {
                    MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
                } else {
                    if (!scope.isActive || changes.value != revision) return@withContext null
                    val tracks = host.musicDiscPage(parentId, disc.toUInt(), offset.toUInt(), limit.toUInt())
                    MusicPage(tracks.map { it.track(parentId) })
                }
            } catch (error: FfiException) {
                MusicPage(emptyList(), problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun shuffleDetail(
        revision: Long,
        parentId: String,
        excluded: String?,
    ): MusicPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (parentId.isBlank()) return MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
        val result = withContext(runtime.io) {
            try {
                val host = runtime.host
                if (host.musicDestination(parentId) == null) {
                    MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
                } else {
                    if (!scope.isActive || changes.value != revision) return@withContext null
                    val track = host.shuffleDetail(parentId, excluded?.ifBlank { null })
                    MusicPage(listOfNotNull(track?.track(parentId)))
                }
            } catch (error: FfiException) {
                MusicPage(emptyList(), problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun shuffleDisc(
        revision: Long,
        parentId: String,
        disc: Long,
        excluded: String?,
    ): MusicPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (disc !in 0L..UInt.MAX_VALUE.toLong()) {
            return MusicPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        if (parentId.isBlank()) return MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
        val result = withContext(runtime.io) {
            try {
                val host = runtime.host
                val destination = host.musicDestination(parentId)
                if (destination == null || destination.kind != FfiMediaKind.ALBUM) {
                    MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
                } else {
                    if (!scope.isActive || changes.value != revision) return@withContext null
                    val track = host.shuffleDisc(parentId, disc.toUInt(), excluded?.ifBlank { null })
                    MusicPage(listOfNotNull(track?.track(parentId)))
                }
            } catch (error: FfiException) {
                MusicPage(emptyList(), problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun favoriteDestination(
        revision: Long,
        id: String,
        liked: Boolean,
    ): PlaybackProblem? {
        if (!scope.isActive) return PlaybackProblem.DISCONNECTED
        val changes = libraryChanges ?: return PlaybackProblem.DISCONNECTED
        if (changes.value != revision) return PlaybackProblem.UNAVAILABLE
        if (id.isBlank()) return PlaybackProblem.UNAVAILABLE
        return withContext(runtime.executor) {
            if (!scope.isActive) return@withContext PlaybackProblem.DISCONNECTED
            if (changes.value != revision) return@withContext PlaybackProblem.UNAVAILABLE
            try {
                val host = runtime.host
                val destination = host.musicDestination(id)
                if (!scope.isActive) return@withContext PlaybackProblem.DISCONNECTED
                if (changes.value != revision) return@withContext PlaybackProblem.UNAVAILABLE
                if (destination == null) return@withContext PlaybackProblem.UNAVAILABLE
                if (destination.liked != liked) {
                    host.setLiked(id, liked, System.currentTimeMillis())
                }
                null
            } catch (error: FfiException) {
                error.problem()
            }
        }
    }

    suspend fun playlists(
        revision: Long,
        offset: Long,
        limit: Long,
    ): PlaylistDirectory? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return PlaylistDirectory(emptyList(), problem = PlaybackProblem.FAILED)
        }
        val result = withContext(runtime.io) {
            try {
                val items = runtime.host.musicPlaylists(offset.toUInt(), limit.toUInt())
                PlaylistDirectory(items.map { it.playlist() })
            } catch (error: FfiException) {
                PlaylistDirectory(emptyList(), problem = error.problem())
            }
        }
        return result.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun playlistPage(
        revision: Long,
        id: String,
        offset: Long,
        limit: Long,
    ): PlaylistPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return PlaylistPage(tracks = emptyList(), problem = PlaybackProblem.FAILED)
        }
        if (id.isBlank()) {
            return PlaylistPage(tracks = emptyList(), problem = PlaybackProblem.UNAVAILABLE)
        }
        val result = withContext(runtime.io) {
            try {
                val page = runtime.host.musicPlaylistPage(id, offset.toUInt(), limit.toUInt())
                if (page == null) {
                    PlaylistPage(tracks = emptyList(), problem = PlaybackProblem.UNAVAILABLE)
                } else {
                    val playlist = page.playlist.playlist()
                    PlaylistPage(
                        playlist = playlist,
                        tracks = page.tracks.map { it.track(playlistId = playlist.id) },
                    )
                }
            } catch (error: FfiException) {
                PlaylistPage(tracks = emptyList(), problem = error.problem())
            }
        }
        return result.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun playlistCandidates(
        revision: Long,
        offset: Long,
        limit: Long,
    ): MusicPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return MusicPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        val result = withContext(runtime.io) {
            try {
                val tracks = runtime.host.musicPlaylistCandidates(offset.toUInt(), limit.toUInt())
                MusicPage(tracks.map { it.track() })
            } catch (error: FfiException) {
                MusicPage(emptyList(), problem = error.problem())
            }
        }
        return result.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun shufflePlaylist(
        revision: Long,
        id: String,
        excluded: String?,
    ): MusicPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (id.isBlank()) return MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
        val result = withContext(runtime.io) {
            try {
                val host = runtime.host
                val page = host.musicPlaylistPage(id, 0u, 1u)
                if (page == null) {
                    MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
                } else {
                    if (!scope.isActive || changes.value != revision) return@withContext null
                    val track = host.shufflePlaylist(id, excluded?.ifBlank { null })
                    MusicPage(listOfNotNull(track?.track(playlistId = page.playlist.id)))
                }
            } catch (error: FfiException) {
                MusicPage(emptyList(), problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun editPlaylist(
        revision: Long,
        edit: PlaylistEdit,
    ): PlaylistResult? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        val request = edit.toFfi()
            ?: return PlaylistResult(stale = false, problem = PlaybackProblem.FAILED)
        val result = withContext(runtime.executor) {
            if (!scope.isActive || changes.value != revision) return@withContext null
            try {
                val reply = runtime.host.editMusicPlaylist(request)
                PlaylistResult(stale = reply.stale, id = reply.id)
            } catch (error: FfiException) {
                PlaylistResult(stale = false, problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive }
    }

    suspend fun localFolders(
        revision: Long,
        offset: Long,
        limit: Long,
    ): FolderPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return FolderPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        val result = withContext(runtime.io) {
            try {
                val items = runtime.host.localFolders(offset.toUInt(), limit.toUInt())
                FolderPage(items.map { it.folder() })
            } catch (error: FfiException) {
                FolderPage(emptyList(), problem = error.problem())
            }
        }
        return result.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun localTracks(
        revision: Long,
        folderId: String?,
        offset: Long,
        limit: Long,
    ): MusicPage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return MusicPage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        if (folderId != null && folderId.isBlank()) {
            return MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
        }
        val result = withContext(runtime.io) {
            try {
                val host = runtime.host
                val origin = if (folderId == null) {
                    ""
                } else {
                    val folder = host.localFolder(folderId)
                        ?: return@withContext MusicPage(emptyList(), problem = PlaybackProblem.UNAVAILABLE)
                    if (!scope.isActive || changes.value != revision) return@withContext null
                    folder.id
                }
                val tracks = host.localTracks(folderId, offset.toUInt(), limit.toUInt())
                MusicPage(tracks.map { it.track(localOrigin = origin) })
            } catch (error: FfiException) {
                MusicPage(emptyList(), problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive && changes.value == revision }
    }

    suspend fun offlinePage(
        revision: Long,
        transfers: Boolean,
        offset: Long,
        limit: Long,
    ): OfflinePage? {
        if (!scope.isActive) return null
        val changes = libraryChanges ?: return null
        if (changes.value != revision) return null
        if (offset !in 0L..UInt.MAX_VALUE.toLong() || limit !in 1L..100L) {
            return OfflinePage(emptyList(), problem = PlaybackProblem.FAILED)
        }
        val result = withContext(runtime.io) {
            if (!scope.isActive || changes.value != revision) return@withContext null
            try {
                val items = runtime.host.offlinePage(transfers, offset.toUInt(), limit.toUInt())
                OfflinePage(items.map { it.offlineEntry(transfers) })
            } catch (error: FfiException) {
                OfflinePage(emptyList(), problem = error.problem())
            }
        }
        return result?.takeIf { scope.isActive && changes.value == revision }
    }

    // Run download mutations on IO without serializing them so playback stays responsive and
    // cancelling an in-flight retry is never blocked behind that retry.
    suspend fun manageDownload(
        revision: Long,
        id: String,
        version: String,
        action: OfflineAction,
    ): PlaybackProblem? {
        if (!scope.isActive) return PlaybackProblem.DISCONNECTED
        val changes = libraryChanges ?: return PlaybackProblem.DISCONNECTED
        if (changes.value != revision) return PlaybackProblem.UNAVAILABLE
        if (id.isBlank() || version.isBlank()) return PlaybackProblem.UNAVAILABLE
        val problem = withContext(runtime.io) {
            if (!scope.isActive) return@withContext PlaybackProblem.DISCONNECTED
            if (changes.value != revision) return@withContext PlaybackProblem.UNAVAILABLE
            try {
                if (runtime.host.manageDownload(id, version, action.toFfi())) null
                else PlaybackProblem.UNAVAILABLE
            } catch (error: FfiException) {
                error.problem()
            }
        }
        return if (scope.isActive) problem else PlaybackProblem.DISCONNECTED
    }

    suspend fun queueSnapshot(
        queueRevision: Long,
        libraryRevision: Long,
    ): QueueSnapshot? {
        if (!scope.isActive) return null
        val qChanges = queueChanges ?: return null
        val lChanges = libraryChanges ?: return null
        if (qChanges.value != queueRevision || lChanges.value != libraryRevision) return null
        val result = withContext(runtime.io) {
            if (!scope.isActive || qChanges.value != queueRevision || lChanges.value != libraryRevision) {
                return@withContext null
            }
            try {
                val host = runtime.host
                val snap = host.queueSnapshot()
                if (!scope.isActive || qChanges.value != queueRevision || lChanges.value != libraryRevision) {
                    return@withContext null
                }
                val likedById = snap.entries
                    .map { it.mediaId }
                    .distinct()
                    .associateWith { id -> host.getMediaItem(id)?.liked == true }
                QueueSnapshot(
                    entries = snap.entries.map { entry ->
                        QueueEntry(
                            entryId = entry.entryId.toNonNegativeLong(),
                            track = Track(
                                id = entry.mediaId,
                                title = entry.title,
                                artist = entry.artists.joinToString(", "),
                                liked = likedById[entry.mediaId] == true,
                                artworkAsset = artworkAsset(entry.mediaId, entry.artworkUrl),
                            ),
                        )
                    },
                    currentIndex = snap.currentIndex?.toNonNegativeLong(),
                    currentEntryId = snap.currentEntryId?.toNonNegativeLong(),
                    version = snap.version.toNonNegativeLong(),
                )
            } catch (error: FfiException) {
                QueueSnapshot(emptyList(), null, null, 0L, problem = error.problem())
            }
        }
        return result?.takeIf {
            scope.isActive && qChanges.value == queueRevision && lChanges.value == libraryRevision
        }
    }

    suspend fun sendQueue(command: QueueCommand): PlaybackProblem? {
        if (!scope.isActive) return PlaybackProblem.DISCONNECTED
        val controller = connection ?: return PlaybackProblem.DISCONNECTED
        val lease = currentLease.value
        if (lease == null || lease.owner !== controller || !isCurrent(lease)) {
            return PlaybackProblem.DISCONNECTED
        }
        if (!selected) return PlaybackProblem.UNAVAILABLE
        return withContext(runtime.executor) { dispatchQueue(command, lease) }
    }

    suspend fun fetchLyrics(mediaId: String): LyricsResult? {
        if (!scope.isActive) return LyricsResult(status = LyricsStatus.FAILED)
        if (mediaId.isBlank()) return LyricsResult(status = LyricsStatus.UNAVAILABLE)
        val result = withContext(runtime.io) {
            if (!scope.isActive) return@withContext LyricsResult(status = LyricsStatus.FAILED)
            try {
                val host = runtime.host
                val currentId = host.playerSnapshot().currentItem?.id
                if (!scope.isActive) return@withContext LyricsResult(status = LyricsStatus.FAILED)
                if (currentId != mediaId) return@withContext null
                val mapped = host.fetchLyrics(mediaId = mediaId, pluginId = null).toLyricsResult()
                if (!scope.isActive) return@withContext LyricsResult(status = LyricsStatus.FAILED)
                if (host.playerSnapshot().currentItem?.id != mediaId) return@withContext null
                mapped
            } catch (error: FfiException) {
                error.toLyricsResult()
            } catch (_: IllegalStateException) {
                if (!scope.isActive) {
                    LyricsResult(status = LyricsStatus.FAILED)
                } else {
                    LyricsResult(status = LyricsStatus.UNAVAILABLE)
                }
            }
        }
        return if (!scope.isActive) LyricsResult(status = LyricsStatus.FAILED) else result
    }

    suspend fun send(command: PlaybackCommand): PlaybackProblem? {
        // Only a first selection can wait for Media3. Never replay a tap across reconnection.
        if (!scope.isActive || (command.selectedId != null && !selected)) return PlaybackProblem.DISCONNECTED
        if (command.action == PlaybackAction.FAVORITE && command.selectedId == null) {
            return withContext(runtime.executor) { dispatch(command, null) }
        }
        val start = command.action == PlaybackAction.START && command.selectedId == null
        // A newer start can own this same retry job before its next lease is ready.
        val attempt = if (start) ++startGeneration else null
        val controller = (if (start) connect() else connection) ?: return PlaybackProblem.DISCONNECTED
        val lease = if (start) controller.awaitGeneration(currentLease, connectTimeoutMs) else currentLease.value
        val problem = if (lease == null || lease.owner !== controller || !isCurrent(lease)) {
            // A timed-out or stale lease must not queue even its reply behind a pending service suspension.
            PlaybackProblem.DISCONNECTED
        } else {
            withContext(runtime.executor) { dispatch(command, lease) }
        }
        if (attempt == startGeneration && problem != null && !selected) disconnect(controller)
        return problem
    }

    // Synchronous host getters can outlive the session. Recheck immediately before each mutation,
    // without holding a lock across FFI. This cannot cancel a mutation already admitted by Rust.
    private fun isCurrent(lease: ControllerLease?): Boolean =
        scope.isActive && (lease == null ||
            (lease.owner.isActive && currentLease.value === lease && runtime.playbackGeneration === lease.service))

    private fun dispatchQueue(command: QueueCommand, lease: ControllerLease): PlaybackProblem? {
        if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
        return try {
            val host = runtime.host
            val snapshot = host.playerSnapshot()
            if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
            val currentId = snapshot.currentItem?.id
            val currentLoad = snapshot.loadId?.toLong()
            if (currentId == null || command.selectedId != currentId || command.loadId != currentLoad) {
                return PlaybackProblem.UNAVAILABLE
            }
            fun loadFencedQueue(): Pair<FfiQueueSnapshot?, PlaybackProblem?> {
                val expectedVersion = command.queueVersion ?: return null to PlaybackProblem.UNAVAILABLE
                val queue = host.queueSnapshot()
                if (!isCurrent(lease)) return null to PlaybackProblem.DISCONNECTED
                if (queue.version.toNonNegativeLong() != expectedVersion) {
                    return null to PlaybackProblem.UNAVAILABLE
                }
                return queue to null
            }

            when (command.action) {
                QueueAction.NEXT,
                QueueAction.PREVIOUS,
                QueueAction.TOGGLE_SHUFFLE,
                QueueAction.CYCLE_REPEAT,
                -> {
                    if (command.queueVersion != null || command.entryId != null || command.toIndex != null) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                    if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                    when (command.action) {
                        QueueAction.NEXT -> host.playbackNext()
                        QueueAction.PREVIOUS -> host.playbackPrevious()
                        QueueAction.TOGGLE_SHUFFLE -> host.playbackToggleShuffle()
                        QueueAction.CYCLE_REPEAT -> host.playbackCycleRepeat()
                    }
                }
                QueueAction.JUMP_TO_ENTRY,
                QueueAction.REMOVE_ENTRY,
                -> {
                    val entryId = command.entryId?.takeIf { it >= 0L } ?: return PlaybackProblem.UNAVAILABLE
                    if (command.toIndex != null) return PlaybackProblem.UNAVAILABLE
                    val (queue, problem) = loadFencedQueue()
                    if (problem != null || queue == null) return problem
                    if (queue.entries.none { it.entryId.toNonNegativeLong() == entryId }) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                    if (command.action == QueueAction.JUMP_TO_ENTRY) {
                        host.playbackJumpToEntry(entryId.toULong())
                    } else {
                        host.playbackRemoveEntry(entryId.toULong())
                    }
                }
                QueueAction.MOVE_ENTRY -> {
                    val entryId = command.entryId?.takeIf { it >= 0L } ?: return PlaybackProblem.UNAVAILABLE
                    val toIndex = command.toIndex?.takeIf { it >= 0L } ?: return PlaybackProblem.UNAVAILABLE
                    val (queue, problem) = loadFencedQueue()
                    if (problem != null || queue == null) return problem
                    if (toIndex >= queue.entries.size.toLong()) return PlaybackProblem.UNAVAILABLE
                    if (queue.entries.none { it.entryId.toNonNegativeLong() == entryId }) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                    host.playbackMoveEntry(entryId.toULong(), toIndex.toULong())
                }
                QueueAction.CLEAR_QUEUE -> {
                    if (command.entryId != null || command.toIndex != null) return PlaybackProblem.UNAVAILABLE
                    val (_, problem) = loadFencedQueue()
                    if (problem != null) return problem
                    host.playbackClearQueue()
                }
            }
            null
        } catch (error: FfiException) {
            error.problem()
        }
    }

    private fun dispatch(command: PlaybackCommand, lease: ControllerLease?): PlaybackProblem? {
        if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
        return try {
            val host = runtime.host
            val snapshot = host.playerSnapshot()
            if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
            if (!command.matches(snapshot.currentItem?.id, snapshot.loadId?.toLong(), snapshot.seekable, snapshot.toggleWillPause)) {
                return PlaybackProblem.UNAVAILABLE
            }
            if (command.queueIds != null && command.action != PlaybackAction.START) {
                return PlaybackProblem.UNAVAILABLE
            }
            if (command.fromQueue == true && command.action != PlaybackAction.FAVORITE) {
                return PlaybackProblem.UNAVAILABLE
            }
            val id = command.mediaId
            val parent = command.parentId
            val playlist = command.playlistId
            val local = command.localOrigin
            val download = command.downloadId
            val origins = listOf(
                command.fromLikedTracks == true,
                command.fromListening == true,
                parent != null,
                playlist != null,
                local != null,
                download != null,
                command.fromQueue == true,
                command.fromCatalog == true,
            ).count { it }
            if (origins > 1) return PlaybackProblem.UNAVAILABLE
            val heard = command.fromListening == true && host.heardTrack(id)
            if (command.fromListening == true && !heard) return PlaybackProblem.UNAVAILABLE
            val member = if (parent != null) {
                val ok = parent.isNotBlank() && host.musicMember(parent, id)
                if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                if (!ok) return PlaybackProblem.UNAVAILABLE
                true
            } else {
                false
            }
            val playlistMember = if (playlist != null) {
                val ok = playlist.isNotBlank() && host.musicPlaylistMember(playlist, id)
                if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                if (!ok) return PlaybackProblem.UNAVAILABLE
                true
            } else {
                false
            }
            val localFolderId = if (local != null) {
                when {
                    local.isEmpty() -> null
                    local.isBlank() -> return PlaybackProblem.UNAVAILABLE
                    else -> local
                }
            } else {
                null
            }
            val localMember = if (local != null) {
                val ok = host.localTrackMember(localFolderId, id)
                if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                if (!ok) return PlaybackProblem.UNAVAILABLE
                true
            } else {
                false
            }
            val downloadMember = if (download != null) {
                val ok = download.isNotBlank() && host.offlineMember(download, id)
                if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                if (!ok) return PlaybackProblem.UNAVAILABLE
                true
            } else {
                false
            }
            val queueMember = if (command.fromQueue == true) {
                val ok = host.queueSnapshot().entries.any { it.mediaId == id }
                if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                if (!ok) return PlaybackProblem.UNAVAILABLE
                true
            } else {
                false
            }
            val catalogMember = if (command.fromCatalog == true) {
                val ok = id.isNotBlank() && host.getMediaItem(id)?.isMusicTrack() == true
                if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                if (!ok) return PlaybackProblem.UNAVAILABLE
                true
            } else {
                false
            }
            when (command.action) {
                PlaybackAction.START -> {
                    if (id !in runtime.preview && id !in importedIds && !heard && !member && !playlistMember && !localMember && !downloadMember && !catalogMember &&
                        (command.fromLikedTracks != true || host.getMediaItem(id)?.isLikedTrack() != true)
                    ) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                    val rawQueueIds = command.queueIds
                    val (queueIds, startIndex) = if (rawQueueIds == null) {
                        listOf(id) to 0
                    } else {
                        if (rawQueueIds.isEmpty() || rawQueueIds.size > 500) {
                            return PlaybackProblem.UNAVAILABLE
                        }
                        val index = rawQueueIds.indexOf(id)
                        if (index < 0) return PlaybackProblem.UNAVAILABLE
                        for (candidate in rawQueueIds.distinct()) {
                            if (candidate == id) continue
                            if (candidate.isBlank()) return PlaybackProblem.UNAVAILABLE
                            val allowed = when {
                                command.fromListening == true -> host.heardTrack(candidate)
                                parent != null -> host.musicMember(parent, candidate)
                                playlist != null -> host.musicPlaylistMember(playlist, candidate)
                                local != null -> host.localTrackMember(localFolderId, candidate)
                                download != null -> host.offlineMember(download, candidate)
                                command.fromCatalog == true -> host.getMediaItem(candidate)?.isMusicTrack() == true
                                command.fromLikedTracks == true -> host.getMediaItem(candidate)?.isLikedTrack() == true
                                else -> candidate in runtime.preview || candidate in importedIds
                            }
                            if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                            if (!allowed) return PlaybackProblem.UNAVAILABLE
                        }
                        rawQueueIds to index
                    }
                    if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                    if (!host.playbackSetQueueForSelection(queueIds, startIndex.toULong(), command.selectedId, snapshot.loadId)) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                }
                PlaybackAction.TOGGLE -> {
                    if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                    if (!host.playbackTogglePlayPauseForSelection(id, snapshot.loadId, command.playing)) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                }
                PlaybackAction.SEEK -> {
                    val positionMs = command.positionMs?.takeIf { it >= 0L } ?: return PlaybackProblem.UNAVAILABLE
                    if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                    if (!host.playbackSeekForSelection(id, snapshot.loadId, positionMs.toULong())) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                }
                PlaybackAction.FAVORITE -> {
                    val item = host.getMediaItem(id) ?: return PlaybackProblem.UNAVAILABLE
                    if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                    // Liked tracks offers undo only for a removal this command performed.
                    if ((command.fromLikedTracks == true || heard || member || playlistMember || localMember || downloadMember || queueMember || catalogMember) && item.liked != command.liked) {
                        return PlaybackProblem.UNAVAILABLE
                    }
                    val undo = command.fromLikedTracks == true && id == removedId && !command.liked
                    if (id != command.selectedId && id !in runtime.preview && id !in importedIds && !heard && !member && !playlistMember && !localMember && !downloadMember && !queueMember && !catalogMember &&
                        (command.fromLikedTracks != true || !item.isLikedTrack()) && !undo
                    ) return PlaybackProblem.UNAVAILABLE
                    if (item.liked == command.liked) {
                        if (!isCurrent(lease)) return PlaybackProblem.DISCONNECTED
                        host.setLiked(id, !command.liked, System.currentTimeMillis())
                        if (item.isLikedTrack() && command.fromLikedTracks == true) removedId = id
                        if (!command.liked && id == removedId) removedId = null
                    }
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

// Revalidate after queuing on the service executor, including a reload of the same item.
internal fun PlaybackCommand.matches(
    currentId: String?,
    load: Long?,
    seekable: Boolean,
    willPause: Boolean,
): Boolean =
    selectedId == currentId && loadId == load && when (action) {
        PlaybackAction.TOGGLE -> mediaId == currentId && playing == willPause
        PlaybackAction.SEEK ->
            currentId != null &&
                mediaId == currentId &&
                seekable &&
                (load == null || load > 0L) &&
                positionMs != null &&
                positionMs >= 0L
        PlaybackAction.START, PlaybackAction.FAVORITE -> true
    }

internal fun FfiPlayheadSnapshot.position(load: Long?, fallback: ULong?): Position? {
    if (loadId.toLong().takeUnless { it == 0L } != load) return null
    val duration = durationMs?.takeIf { it > 0uL } ?: fallback ?: 0uL
    return Position(load, positionMs.toLong(), duration.toLong(), isPlaying)
}

private fun FfiLyrics.toLyricsResult(): LyricsResult {
    if (instrumental) return LyricsResult(status = LyricsStatus.INSTRUMENTAL)
    val plain = plainLyrics?.takeIf { it.isNotBlank() }
    val synced = syncedLyrics?.takeIf { it.isNotBlank() }
    return if (plain != null || synced != null) {
        LyricsResult(status = LyricsStatus.TEXT, plain = plain, synced = synced)
    } else {
        LyricsResult(status = LyricsStatus.UNAVAILABLE)
    }
}

private fun FfiException.toLyricsResult(): LyricsResult = when (this) {
    is FfiException.Offline -> LyricsResult(status = LyricsStatus.OFFLINE)
    is FfiException.NotFound,
    is FfiException.NoActiveProvider,
    is FfiException.NoMatch,
    is FfiException.MatchNeedsReview,
    is FfiException.NotInstalled,
    is FfiException.Revoked,
    is FfiException.PolicyDenied,
    -> LyricsResult(status = LyricsStatus.UNAVAILABLE)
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
    -> LyricsResult(status = LyricsStatus.FAILED)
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

// Anchor both boundaries at the same local time, including leap days and DST changes.
internal fun ListeningView.windows(end: ZonedDateTime): Triple<Long, Long, Long> {
    fun boundary(n: Long) = when (this) {
        ListeningView.DAYS30 -> end.minusDays(30 * n)
        ListeningView.MONTHS6 -> end.minusMonths(6 * n)
        ListeningView.YEAR -> end.minusYears(n)
        ListeningView.SHUFFLE_HISTORY, ListeningView.HISTORY -> error("History has no comparison window")
    }.toInstant().toEpochMilli()
    return Triple(boundary(2), boundary(1), end.toInstant().toEpochMilli())
}

internal fun FfiAppTheme.toPigeon(): AppThemeMode = when (this) {
    FfiAppTheme.SYSTEM -> AppThemeMode.SYSTEM
    FfiAppTheme.ZINC -> AppThemeMode.ZINC
    FfiAppTheme.GRAPHITE -> AppThemeMode.GRAPHITE
}

internal fun AppThemeMode.toFfi(): FfiAppTheme = when (this) {
    AppThemeMode.SYSTEM -> FfiAppTheme.SYSTEM
    AppThemeMode.ZINC -> FfiAppTheme.ZINC
    AppThemeMode.GRAPHITE -> FfiAppTheme.GRAPHITE
}

internal fun FfiAppLanguage.toPigeon(): AppLanguageMode = when (this) {
    FfiAppLanguage.SYSTEM -> AppLanguageMode.SYSTEM
    FfiAppLanguage.EN -> AppLanguageMode.EN
    FfiAppLanguage.FR -> AppLanguageMode.FR
}

internal fun AppLanguageMode.toFfi(): FfiAppLanguage = when (this) {
    AppLanguageMode.SYSTEM -> FfiAppLanguage.SYSTEM
    AppLanguageMode.EN -> FfiAppLanguage.EN
    AppLanguageMode.FR -> FfiAppLanguage.FR
}

internal fun FfiAppSettings.toPigeon(): AppSettings =
    AppSettings(theme = theme.toPigeon(), language = language.toPigeon())

internal fun AppSettings.toFfi(): FfiAppSettings =
    FfiAppSettings(theme = theme.toFfi(), language = language.toFfi())

internal suspend fun PlaybackRuntime.readAppSettings(): AppSettingsResult =
    withContext(executor) {
        try {
            AppSettingsResult(settings = host.appSettings().toPigeon(), problem = null)
        } catch (error: FfiException) {
            AppSettingsResult(settings = null, problem = error.problem())
        } catch (_: IllegalStateException) {
            AppSettingsResult(settings = null, problem = PlaybackProblem.DISCONNECTED)
        }
    }

internal suspend fun PlaybackRuntime.writeAppSettings(settings: AppSettings): AppSettingsResult =
    withContext(executor) {
        try {
            AppSettingsResult(
                settings = host.setAppSettings(settings.toFfi()).toPigeon(),
                problem = null,
            )
        } catch (error: FfiException) {
            AppSettingsResult(settings = null, problem = error.problem())
        } catch (_: IllegalStateException) {
            AppSettingsResult(settings = null, problem = PlaybackProblem.DISCONNECTED)
        }
    }

private fun FfiException.pluginProblem(): PluginProblem = when (this) {
    is FfiException.Offline -> PluginProblem.OFFLINE
    is FfiException.UpstreamTimeout,
    is FfiException.DeadlineExceeded,
    -> PluginProblem.TIMEOUT
    is FfiException.InvalidArgument,
    is FfiException.PolicyDenied,
    -> PluginProblem.INVALID_SOURCE
    is FfiException.Trust,
    is FfiException.BadSignature,
    is FfiException.Preflight,
    -> PluginProblem.VERIFICATION_FAILED
    is FfiException.NotFound,
    is FfiException.NotInstalled,
    -> PluginProblem.NOT_FOUND
    is FfiException.Storage,
    is FfiException.Io,
    -> PluginProblem.STORAGE
    else -> PluginProblem.FAILED
}

internal fun FfiPluginInfo.toPigeon(): PluginInfo = PluginInfo(
    id = id,
    name = name,
    version = version,
    contractVersion = contractVersion,
    universes = universes,
    capabilities = capabilities,
    enabled = enabled,
    active = active,
    updateAvailableVersion = updateAvailableVersion,
)

internal fun FfiCatalogEntry.toPigeon(): CatalogEntry = CatalogEntry(
    id = id,
    name = name,
    version = version,
    contractVersion = contractVersion,
    universes = universes,
    capabilities = capabilities,
    installedVersion = installedVersion,
    updateAvailable = updateAvailable,
)

internal fun FfiPluginCatalogState.toPigeon(): PluginCatalogState = PluginCatalogState(
    firstRunComplete = firstRunComplete,
    catalogUrl = catalogUrl,
    defaultCatalogUrl = defaultCatalogUrl,
    plugins = plugins.map { it.toPigeon() },
    pendingUpdateCount = pendingUpdateCount.toLong(),
)

internal fun FfiCatalogCheckResult.toPigeon(): CatalogCheckResult = CatalogCheckResult(
    entries = entries.map { it.toPigeon() },
    state = state.toPigeon(),
    problem = null,
)

internal fun FfiPluginActionResult.toPigeon(): PluginActionResult = PluginActionResult(
    plugin = plugin.toPigeon(),
    state = state.toPigeon(),
    problem = null,
)

private suspend fun PlaybackRuntime.runPluginState(
    call: VehicouleHostInterface.() -> FfiPluginCatalogState,
): PluginStateResult = withContext(io) {
    try {
        PluginStateResult(state = host.call().toPigeon(), problem = null)
    } catch (error: FfiException) {
        PluginStateResult(state = null, problem = error.pluginProblem())
    } catch (_: IllegalStateException) {
        PluginStateResult(state = null, problem = PluginProblem.DISCONNECTED)
    }
}

private suspend fun PlaybackRuntime.runPluginAction(
    call: VehicouleHostInterface.() -> FfiPluginActionResult,
): PluginActionResult = withContext(io) {
    try {
        host.call().toPigeon()
    } catch (error: FfiException) {
        PluginActionResult(plugin = null, state = null, problem = error.pluginProblem())
    } catch (_: IllegalStateException) {
        PluginActionResult(plugin = null, state = null, problem = PluginProblem.DISCONNECTED)
    }
}

internal suspend fun PlaybackRuntime.readPluginState(): PluginStateResult =
    runPluginState { pluginCatalogState() }

internal suspend fun PlaybackRuntime.completePluginFirstRun(installAll: Boolean): PluginStateResult =
    runPluginState { completeFirstRun(installAll) }

internal suspend fun PlaybackRuntime.updateCatalogSource(url: String?): PluginStateResult =
    runPluginState { setCatalogSource(url) }

internal suspend fun PlaybackRuntime.checkCatalogUpdates(): CatalogCheckResult =
    withContext(io) {
        try {
            host.checkCatalogUpdates().toPigeon()
        } catch (error: FfiException) {
            CatalogCheckResult(entries = null, state = null, problem = error.pluginProblem())
        } catch (_: IllegalStateException) {
            CatalogCheckResult(entries = null, state = null, problem = PluginProblem.DISCONNECTED)
        }
    }

internal suspend fun PlaybackRuntime.installCatalogPlugin(pluginId: String): PluginActionResult =
    runPluginAction { installCatalogPlugin(pluginId) }

internal suspend fun PlaybackRuntime.updateInstalledPlugin(pluginId: String): PluginActionResult =
    runPluginAction { updatePlugin(pluginId) }

internal suspend fun PlaybackRuntime.dismissInstalledPluginUpdate(pluginId: String): PluginStateResult =
    runPluginState { dismissPluginUpdate(pluginId) }

internal suspend fun PlaybackRuntime.setInstalledPluginEnabled(
    pluginId: String,
    enabled: Boolean,
): PluginActionResult =
    runPluginAction { setPluginEnabled(pluginId, enabled) }

internal suspend fun PlaybackRuntime.uninstallInstalledPlugin(pluginId: String): PluginStateResult =
    runPluginState { uninstallPlugin(pluginId) }
