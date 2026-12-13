package org.vehicoule.shared.player

import androidx.compose.runtime.Immutable
import androidx.compose.ui.graphics.ImageBitmap
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow

@Immutable
data class PlayerTrack(
    val id: String,
    val title: String,
    val artists: List<String>,
    val album: String?,
    val durationMs: Long?,
)

enum class TransportState { Idle, Loading, Buffering, Playing, Paused, Error }

enum class RepeatMode { Off, All, One }

enum class PlaybackProblem { Offline, Unavailable, Failed }

@Immutable
data class PlayerUiSnapshot(
    val track: PlayerTrack? = null,
    val loadId: ULong? = null,
    val state: TransportState = TransportState.Idle,
    val toggleWillPause: Boolean = false,
    val liked: Boolean = false,
    val shuffle: Boolean = false,
    val repeat: RepeatMode = RepeatMode.Off,
    val volume: Float = 1f,
    val problem: PlaybackProblem? = null,
)

@Immutable
data class QueueRow(val entryId: ULong, val track: PlayerTrack)

@Immutable
data class QueueUiSnapshot(
    val entries: List<QueueRow> = emptyList(),
    val currentEntryId: ULong? = null,
)

@Immutable
data class PlayheadUiSnapshot(
    val loadId: ULong? = null,
    val positionMs: Long = 0,
    val durationMs: Long? = null,
)

sealed interface PlayerIntent {
    data object TogglePlayback : PlayerIntent
    data object Stop : PlayerIntent
    data object Previous : PlayerIntent
    data object Next : PlayerIntent
    data object ToggleShuffle : PlayerIntent
    data object CycleRepeat : PlayerIntent
    data class SetLiked(val mediaId: String, val liked: Boolean) : PlayerIntent
    data class SetVolume(val volume: Float) : PlayerIntent
    data class Seek(val loadId: ULong, val positionMs: Long) : PlayerIntent
    data class JumpTo(val entryId: ULong) : PlayerIntent
    data class Remove(val entryId: ULong) : PlayerIntent
    data class Move(val entryId: ULong, val toIndex: Int) : PlayerIntent
}

@Immutable
data class MusicPlaylist(val id: String, val title: String)

enum class PlaylistResult { Added, AlreadyPresent, Failed }
enum class TrackDownload { Ready, Downloading, Completed, Unknown }
enum class DownloadResult { Completed, Busy, Offline, Unavailable, Failed }

sealed interface LyricsResult {
    data class Text(val plain: String?, val synced: String?) : LyricsResult
    data object Instrumental : LyricsResult
    data object Unavailable : LyricsResult
    data object Offline : LyricsResult
    data object Failed : LyricsResult
}

/** Platform shells supply independent Rust snapshots and dispatch intents off the UI thread. */
interface PlaybackUi {
    val player: StateFlow<PlayerUiSnapshot>
    val queue: StateFlow<QueueUiSnapshot>
    val playhead: StateFlow<PlayheadUiSnapshot>

    fun dispatch(intent: PlayerIntent)

    /** Observe only visible rows. Missing IDs have no authoritative like state yet. */
    fun queueLikes(mediaIds: Set<String>): Flow<Map<String, Boolean>>

    /** Null indicates a failed read, an empty list means no playlists exist. */
    suspend fun musicPlaylists(): List<MusicPlaylist>?
    suspend fun addToPlaylist(playlistId: String, mediaId: String): PlaylistResult
    fun trackDownload(mediaId: String): Flow<TrackDownload>
    suspend fun downloadTrack(mediaId: String): DownloadResult

    suspend fun lyrics(mediaId: String): LyricsResult
    suspend fun artwork(mediaId: String, large: Boolean = false): ImageBitmap?
}
