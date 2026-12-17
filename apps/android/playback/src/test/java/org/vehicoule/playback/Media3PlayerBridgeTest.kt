package org.vehicoule.playback

import android.os.Handler
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlaybackException
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.MediaSource
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.Mockito.never
import org.mockito.Mockito.verify
import org.mockito.Mockito.`when`
import org.mockito.stubbing.Answer
import org.vehicoule.ffi.FfiAccentSeed
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiPlaybackSource
import org.vehicoule.ffi.FfiPlaybackState
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiPlayerSnapshot
import org.vehicoule.ffi.FfiRepeatMode
import org.vehicoule.ffi.VehicouleHostInterface

@UnstableApi
class Media3PlayerBridgeTest {

    private class HostRecorder(var snapshot: FfiPlayerSnapshot) {
        val playheads = mutableListOf<FfiPlayheadSnapshot>()
        val playheadSeekIds = mutableListOf<ULong>()
        val loadedIds = mutableListOf<Long>()
        val states = mutableListOf<FfiPlaybackState>()
        val errors = mutableListOf<FfiException>()
        val endedIds = mutableListOf<Long>()

        val proxy: VehicouleHostInterface = mock(
            VehicouleHostInterface::class.java,
            Answer { inv ->
                val name = inv.method.name
                when {
                    name == "playerSnapshot" -> snapshot
                    name.startsWith("reportPlayhead") -> {
                        playheads += inv.arguments[0] as FfiPlayheadSnapshot
                        playheadSeekIds += (inv.arguments[1] as Number).toLong().toULong()
                        null
                    }
                    name.startsWith("reportPlaybackLoaded") -> {
                        loadedIds += (inv.arguments[0] as Number).toLong()
                        null
                    }
                    name.startsWith("reportPlaybackState") -> {
                        states += inv.arguments[1] as FfiPlaybackState
                        null
                    }
                    name.startsWith("reportPlaybackError") -> {
                        errors += inv.arguments[1] as FfiException
                        null
                    }
                    name.startsWith("reportPlaybackEnded") -> {
                        endedIds += (inv.arguments[0] as Number).toLong()
                        null
                    }
                    else -> null
                }
            },
        )
    }

    private fun immediateHandler(delayed: MutableList<Runnable>? = null): Handler = mock(
        Handler::class.java,
        Answer { inv ->
            when (inv.method.name) {
                "post" -> {
                    (inv.arguments[0] as Runnable).run()
                    true
                }
                "postDelayed" -> {
                    delayed?.add(inv.arguments[0] as Runnable)
                    true
                }
                "removeCallbacks" -> {
                    delayed?.remove(inv.arguments[0] as Runnable)
                    null
                }
                else -> null
            }
        },
    )

    private fun snapshotFor(loadId: ULong): FfiPlayerSnapshot = FfiPlayerSnapshot(
        currentItem = null,
        loadId = loadId,
        state = FfiPlaybackState.LOADING,
        toggleWillPause = true,
        seekable = true,
        repeatMode = FfiRepeatMode.OFF,
        shuffle = false,
        volume = 1.0f,
        accent = FfiAccentSeed(r = 0u, g = 0u, b = 0u, isFallback = true),
        lastError = null,
        version = 1uL,
    )

    @Test
    fun unconfirmedBufferingAndEarlyErrorNeverOverwriteStartPositionWithPlayhead() {
        val loadId = 7uL
        val host = HostRecorder(snapshotFor(loadId))
        val player = mock(ExoPlayer::class.java)
        val mediaSource = mock(MediaSource::class.java)
        val events = mock(Player.Events::class.java)
        val mediaItem = MediaItem.Builder().setMediaId(loadId.toString()).build()

        `when`(player.currentMediaItem).thenReturn(mediaItem)
        `when`(player.currentPosition).thenReturn(0L)
        `when`(player.bufferedPosition).thenReturn(0L)
        `when`(player.duration).thenReturn(C.TIME_UNSET)
        `when`(player.isPlaying).thenReturn(false)

        val bridge = Media3PlayerBridge(
            host = host.proxy,
            player = player,
            handler = immediateHandler(),
            mediaSourceBuilder = { _, _ -> mediaSource },
        )

        bridge.onLoad(
            loadId = loadId,
            source = FfiPlaybackSource.RemoteStream(
                streamToken = "tok-1",
                pluginId = "org.vehicoule.ytm",
                mime = "audio/webm",
                contentLength = null,
            ),
            startPaused = false,
            startPositionMs = 45_000uL,
        )
        verify(player).setMediaSource(mediaSource, 45_000L)
        verify(player).prepare()

        // 1. STATE_BUFFERING before STATE_READY must emit BUFFERING without reporting playhead 0.
        `when`(player.playbackState).thenReturn(Player.STATE_BUFFERING)
        `when`(player.playerError).thenReturn(null)
        bridge.onEvents(player, events)
        assertEquals(listOf(FfiPlaybackState.BUFFERING), host.states)
        assertTrue("unconfirmed load must not report playhead", host.playheads.isEmpty())
        assertTrue(host.loadedIds.isEmpty())

        // 2. Player error before STATE_READY must emit error without clobbering startPositionMs.
        val streamErr = VehicouleStreamException(FfiException.HttpStatus(403u))
        val exoErr = ExoPlaybackException.createForSource(
            streamErr,
            PlaybackException.ERROR_CODE_IO_UNSPECIFIED,
        )
        `when`(player.playerError).thenReturn(exoErr)
        bridge.onEvents(player, events)
        assertTrue("early error must not report unconfirmed playhead", host.playheads.isEmpty())
        assertEquals(1, host.errors.size)
        assertTrue(host.errors[0] is FfiException.HttpStatus)
    }

    @Test
    fun closeReportsFinalConfirmedPlayheadAndIgnoresLaterCommands() {
        val loadId = 12uL
        val host = HostRecorder(snapshotFor(loadId))
        val player = mock(ExoPlayer::class.java)
        val mediaSource = mock(MediaSource::class.java)
        val mediaItem = MediaItem.Builder().setMediaId(loadId.toString()).build()
        `when`(player.currentMediaItem).thenReturn(mediaItem)
        `when`(player.playbackState).thenReturn(Player.STATE_READY)
        `when`(player.currentPosition).thenReturn(3_000L)
        val bridge = Media3PlayerBridge(host.proxy, player, immediateHandler()) { _, _ -> mediaSource }

        bridge.onLoad(loadId, FfiPlaybackSource.LocalFile(path = "/tmp/sample.wav"), false, 0uL)
        bridge.onEvents(player, mock(Player.Events::class.java))
        `when`(player.currentPosition).thenReturn(8_000L)
        bridge.close()
        bridge.onPlay()

        assertEquals(listOf(3_000uL, 8_000uL), host.playheads.map { it.positionMs })
        verify(player, never()).play()
    }

    @Test
    fun confirmedReadyLoadReportsPlayheadAndSubsequentErrorPreservesReachedPosition() {
        val loadId = 11uL
        val host = HostRecorder(snapshotFor(loadId))
        val player = mock(ExoPlayer::class.java)
        val mediaSource = mock(MediaSource::class.java)
        val events = mock(Player.Events::class.java)
        val mediaItem = MediaItem.Builder().setMediaId(loadId.toString()).build()

        `when`(player.currentMediaItem).thenReturn(mediaItem)
        `when`(player.currentPosition).thenReturn(45_000L)
        `when`(player.bufferedPosition).thenReturn(60_000L)
        `when`(player.duration).thenReturn(180_000L)
        `when`(player.isPlaying).thenReturn(true)
        `when`(player.playbackState).thenReturn(Player.STATE_READY)
        `when`(player.playerError).thenReturn(null)

        val bridge = Media3PlayerBridge(
            host = host.proxy,
            player = player,
            handler = immediateHandler(),
            mediaSourceBuilder = { _, _ -> mediaSource },
        )

        bridge.onLoad(
            loadId = loadId,
            source = FfiPlaybackSource.LocalFile(path = "/tmp/sample.wav"),
            startPaused = false,
            startPositionMs = 45_000uL,
        )

        // STATE_READY confirms load and begins reporting playhead updates.
        bridge.onEvents(player, events)
        assertEquals(listOf(loadId.toLong()), host.loadedIds)
        assertEquals(listOf(FfiPlaybackState.PLAYING), host.states)
        assertEquals(1, host.playheads.size)
        assertEquals(45_000uL, host.playheads[0].positionMs)
        assertEquals(180_000uL, host.playheads[0].durationMs)
        assertEquals(listOf(0uL), host.playheadSeekIds)

        // Once confirmed, an error at 62_500 ms reports the reached playhead before reporting error.
        `when`(player.currentPosition).thenReturn(62_500L)
        `when`(player.playerError).thenReturn(
            ExoPlaybackException.createForSource(
                IOException("network dropped"),
                PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
            ),
        )
        bridge.onEvents(player, events)
        assertEquals(2, host.playheads.size)
        assertEquals(62_500uL, host.playheads[1].positionMs)
        assertEquals(listOf(0uL, 0uL), host.playheadSeekIds)
        assertEquals(1, host.errors.size)
    }

    @Test
    fun seekIdConfirmedOnlyOnReadySurvivesPreSeekTickBufferingErrorAndZeroDuration() {
        val loadId = 21uL
        val host = HostRecorder(snapshotFor(loadId))
        val player = mock(ExoPlayer::class.java)
        val mediaSource = mock(MediaSource::class.java)
        val events = mock(Player.Events::class.java)
        val mediaItem = MediaItem.Builder().setMediaId(loadId.toString()).build()
        val delayed = mutableListOf<Runnable>()

        `when`(player.currentMediaItem).thenReturn(mediaItem)
        `when`(player.currentPosition).thenReturn(10_000L)
        `when`(player.bufferedPosition).thenReturn(20_000L)
        `when`(player.duration).thenReturn(0L)
        `when`(player.isPlaying).thenReturn(true)
        `when`(player.playbackState).thenReturn(Player.STATE_READY)
        `when`(player.playerError).thenReturn(null)

        val bridge = Media3PlayerBridge(
            host = host.proxy,
            player = player,
            handler = immediateHandler(delayed),
            mediaSourceBuilder = { _, _ -> mediaSource },
        )

        bridge.onLoad(loadId, FfiPlaybackSource.LocalFile(path = "/tmp/sample.wav"), false, 0uL)
        bridge.onEvents(player, events)
        assertEquals(null, host.playheads.last().durationMs)
        assertEquals(listOf(0uL), host.playheadSeekIds)
        assertEquals(1, delayed.size)

        // Pre-seek periodic tick reports seekId = 0.
        `when`(player.currentPosition).thenReturn(10_250L)
        delayed.removeAt(0).run()
        assertEquals(10_250uL, host.playheads.last().positionMs)
        assertEquals(0uL, host.playheadSeekIds.last())

        // Seek 1 enters buffering before STATE_READY: buffering report must keep seekId = 0.
        bridge.onSeek(loadId, 1uL, 50_000uL)
        verify(player).seekTo(50_000L)
        `when`(player.playbackState).thenReturn(Player.STATE_BUFFERING)
        `when`(player.isPlaying).thenReturn(false)
        `when`(player.currentPosition).thenReturn(10_250L)
        bridge.onEvents(player, events)
        assertEquals(0uL, host.playheadSeekIds.last())

        // STATE_READY confirms seek 1 with seekId = 1.
        `when`(player.playbackState).thenReturn(Player.STATE_READY)
        `when`(player.duration).thenReturn(180_000L)
        `when`(player.currentPosition).thenReturn(50_000L)
        bridge.onEvents(player, events)
        assertEquals(50_000uL, host.playheads.last().positionMs)
        assertEquals(180_000uL, host.playheads.last().durationMs)
        assertEquals(1uL, host.playheadSeekIds.last())

        // Duplicate or older seekId must be ignored.
        bridge.onSeek(loadId, 1uL, 12_000uL)
        verify(player, never()).seekTo(12_000L)

        // Seek 2 fails with playerError before STATE_READY: must keep confirmedSeekId = 1.
        bridge.onSeek(loadId, 2uL, 90_000uL)
        verify(player).seekTo(90_000L)
        `when`(player.playerError).thenReturn(
            ExoPlaybackException.createForSource(
                IOException("410 gone"),
                PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS,
            ),
        )
        bridge.onEvents(player, events)
        assertEquals(1uL, host.playheadSeekIds.last())
        assertEquals(1, host.errors.size)
        assertTrue(delayed.isEmpty())

        // Commands dispatched after playerError must be ignored.
        bridge.onSeek(loadId, 3uL, 95_000uL)
        bridge.onPlay()
        bridge.onPause()
        verify(player, never()).seekTo(95_000L)
        verify(player, never()).play()
        verify(player, never()).pause()
    }

    @Test
    fun dispatchGuardsCommandsAfterEndedLoadSwitchAndStop() {
        val load1 = 31uL
        val load2 = 32uL
        val host = HostRecorder(snapshotFor(load1))
        val player = mock(ExoPlayer::class.java)
        val mediaSource = mock(MediaSource::class.java)
        val events = mock(Player.Events::class.java)
        val mediaItem1 = MediaItem.Builder().setMediaId(load1.toString()).build()
        val mediaItem2 = MediaItem.Builder().setMediaId(load2.toString()).build()
        val delayed = mutableListOf<Runnable>()

        `when`(player.currentMediaItem).thenReturn(mediaItem1)
        `when`(player.currentPosition).thenReturn(10_000L)
        `when`(player.bufferedPosition).thenReturn(10_000L)
        `when`(player.duration).thenReturn(10_000L)
        `when`(player.isPlaying).thenReturn(true)
        `when`(player.playbackState).thenReturn(Player.STATE_READY)
        `when`(player.playerError).thenReturn(null)

        val bridge = Media3PlayerBridge(
            host = host.proxy,
            player = player,
            handler = immediateHandler(delayed),
            mediaSourceBuilder = { _, _ -> mediaSource },
        )

        bridge.onLoad(load1, FfiPlaybackSource.LocalFile(path = "/tmp/1.wav"), false, 0uL)
        bridge.onEvents(player, events)
        assertEquals(1, delayed.size)

        // Transition to STATE_ENDED clears ticks and blocks later play/pause/seek on load1.
        `when`(player.playbackState).thenReturn(Player.STATE_ENDED)
        `when`(player.isPlaying).thenReturn(false)
        bridge.onEvents(player, events)
        assertEquals(listOf(load1.toLong()), host.endedIds)
        assertTrue(delayed.isEmpty())

        bridge.onSeek(load1, 1uL, 4_000uL)
        bridge.onPlay()
        bridge.onPause()
        verify(player, never()).seekTo(4_000L)
        verify(player, never()).play()
        verify(player, never()).pause()

        // Switch to load2: stale seek for load1 is ignored; seek for load2 succeeds.
        host.snapshot = snapshotFor(load2)
        `when`(player.currentMediaItem).thenReturn(mediaItem2)
        `when`(player.playbackState).thenReturn(Player.STATE_READY)
        bridge.onLoad(load2, FfiPlaybackSource.LocalFile(path = "/tmp/2.wav"), true, 0uL)
        bridge.onEvents(player, events)

        bridge.onSeek(load1, 1uL, 5_000uL)
        verify(player, never()).seekTo(5_000L)

        bridge.onSeek(load2, 1uL, 6_000uL)
        verify(player).seekTo(6_000L)

        // Stop clears currentLoad and blocks later commands.
        bridge.onStop()
        bridge.onSeek(load2, 2uL, 7_000uL)
        bridge.onPlay()
        bridge.onPause()
        verify(player, never()).seekTo(7_000L)
        verify(player, never()).play()
        verify(player, never()).pause()
    }
}
