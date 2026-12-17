package org.vehicoule.playback

import android.net.Uri
import android.os.Handler
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.FileDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import java.io.File
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiPlaybackSource
import org.vehicoule.ffi.FfiPlaybackState
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.PlatformPlayerBridge
import org.vehicoule.ffi.VehicouleHostInterface

/** Runs platform commands on ExoPlayer's looper. The Rust coordinator owns the queue. */
@UnstableApi
internal class Media3PlayerBridge(
    private val host: VehicouleHostInterface,
    private val player: ExoPlayer,
    private val handler: Handler = Handler(player.applicationLooper),
    private val mediaSourceBuilder: ((MediaItem.Builder, FfiPlaybackSource) -> MediaSource)? = null,
) : PlatformPlayerBridge, Player.Listener {
    private val remoteMedia = ProgressiveMediaSource.Factory(
        VehicouleDataSource.Factory(VehicouleDataSource.openerForPlayback(host)),
    )
    private val localMedia = ProgressiveMediaSource.Factory { FileDataSource() }
    private var closed = false
    private var currentLoad: Load? = null

    private class Load(val id: ULong) {
        var confirmed = false
        var finished = false
        var state: FfiPlaybackState? = null
        var requestedSeekId = 0uL
        var confirmedSeekId = 0uL
    }

    private val tick = object : Runnable {
        override fun run() {
            if (closed) return
            val load = matchingLoad()?.takeUnless { it.finished } ?: return
            reportPlayhead()
            if (player.isPlaying && !load.finished) handler.postDelayed(this, PLAYHEAD_INTERVAL_MS)
        }
    }

    init {
        player.addListener(this)
    }

    override fun onLoad(
        loadId: ULong,
        source: FfiPlaybackSource,
        startPaused: Boolean,
        startPositionMs: ULong,
    ) = dispatch {
        val snapshot = host.playerSnapshot()
        if (snapshot.loadId != loadId) return@dispatch
        handler.removeCallbacks(tick)
        currentLoad = null
        player.playWhenReady = false
        val track = snapshot.currentItem
        val builder = MediaItem.Builder().setMediaId(loadId.toString())
        if (track != null) {
            builder.setMediaMetadata(
                MediaMetadata.Builder()
                    .setTitle(track.title)
                    .setArtist(track.artists.joinToString(", "))
                    .setAlbumTitle(track.album)
                    .build(),
            )
        }
        val media = mediaSourceBuilder?.invoke(builder, source) ?: when (source) {
            is FfiPlaybackSource.RemoteStream -> remoteMedia.createMediaSource(
                builder.setUri(VehicouleDataSource.playbackUri(source.streamToken))
                    .setMimeType(source.mime.substringBefore(';'))
                    .build(),
            )
            is FfiPlaybackSource.LocalFile -> localMedia.createMediaSource(
                builder.setUri(Uri.fromFile(File(source.path))).build(),
            )
        }
        currentLoad = Load(loadId)
        val startPos = startPositionMs.coerceAtMost(Long.MAX_VALUE.toULong()).toLong()
        if (startPos > 0L) {
            player.setMediaSource(media, startPos)
        } else {
            player.setMediaSource(media)
        }
        player.prepare()
        player.playWhenReady = !startPaused
    }

    override fun onPlay() = dispatch {
        matchingLoad()?.takeUnless { it.finished } ?: return@dispatch
        player.play()
    }

    override fun onPause() = dispatch {
        matchingLoad()?.takeUnless { it.finished } ?: return@dispatch
        player.pause()
    }

    override fun onStop() = dispatch {
        handler.removeCallbacks(tick)
        currentLoad = null
        player.stop()
        player.clearMediaItems()
    }

    override fun onSeek(loadId: ULong, seekId: ULong, positionMs: ULong) = dispatch {
        val load = matchingLoad()?.takeUnless { it.finished } ?: return@dispatch
        if (load.id != loadId || seekId <= load.requestedSeekId) return@dispatch
        load.requestedSeekId = seekId
        player.seekTo(positionMs.coerceAtMost(Long.MAX_VALUE.toULong()).toLong())
    }

    override fun onSetVolume(volume: Float) = dispatch { player.volume = volume }

    override fun onEvents(player: Player, events: Player.Events) {
        val load = matchingLoad() ?: return
        if (load.finished) return
        player.playerError?.let { error ->
            handler.removeCallbacks(tick)
            reportPlayhead()
            load.finished = true
            val streamError = generateSequence<Throwable>(error) { it.cause }
                .filterIsInstance<VehicouleStreamException>().firstOrNull()
            host.reportPlaybackError(load.id, streamError?.ffiError ?: FfiException.Playback(error.errorCodeName))
            return
        }

        val state = when (player.playbackState) {
            Player.STATE_BUFFERING -> FfiPlaybackState.BUFFERING
            Player.STATE_READY -> {
                if (!load.confirmed) {
                    load.confirmed = true
                    host.reportPlaybackLoaded(load.id)
                }
                if (load.requestedSeekId > load.confirmedSeekId) {
                    load.confirmedSeekId = load.requestedSeekId
                }
                if (player.isPlaying) FfiPlaybackState.PLAYING else FfiPlaybackState.PAUSED
            }
            Player.STATE_ENDED -> {
                handler.removeCallbacks(tick)
                reportPlayhead()
                load.finished = true
                host.reportPlaybackEnded(load.id)
                return
            }
            else -> return
        }
        reportPlayhead()
        if (load.state != state) {
            load.state = state
            host.reportPlaybackState(load.id, state)
        }
        handler.removeCallbacks(tick)
        if (player.isPlaying) handler.postDelayed(tick, PLAYHEAD_INTERVAL_MS)
    }

    fun close() {
        reportPlayhead()
        closed = true
        handler.removeCallbacksAndMessages(null)
        player.removeListener(this)
    }

    private fun dispatch(command: () -> Unit) {
        handler.post { if (!closed) command() }
    }

    private fun matchingLoad(): Load? =
        currentLoad?.takeIf { player.currentMediaItem?.mediaId == it.id.toString() }

    private fun reportPlayhead() {
        val load = matchingLoad()?.takeUnless { it.finished } ?: return
        if (!load.confirmed) return
        host.reportPlayhead(
            FfiPlayheadSnapshot(
                loadId = load.id,
                positionMs = player.currentPosition.coerceAtLeast(0).toULong(),
                bufferedMs = player.bufferedPosition.coerceAtLeast(0).toULong(),
                durationMs = player.duration.takeUnless { it == C.TIME_UNSET || it <= 0L }?.toULong(),
                isPlaying = player.isPlaying,
                updatedAtMs = System.currentTimeMillis(),
            ),
            load.confirmedSeekId,
        )
    }

    private companion object {
        const val PLAYHEAD_INTERVAL_MS = 250L
    }
}
