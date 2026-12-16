package org.vehicoule.shared.player

import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.stubbing.Answer
import org.vehicoule.ffi.FfiAccentSeed
import org.vehicoule.ffi.FfiCachedArtwork
import org.vehicoule.ffi.FfiException
import org.vehicoule.ffi.FfiLyrics
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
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

class FfiPlaybackUiTest {
    @Test
    fun mapsPendingToggleWithoutWaitingForATransportChange() = runBlocking {
        val fake = FakeHost()
        val loading = fake.playerSnap.get().copy(
            state = FfiPlaybackState.LOADING,
            toggleWillPause = true,
            version = 1uL,
        )
        fake.playerSnap.set(loading)
        FfiPlaybackUi(fake.host, { null }).use { ui ->
            assertTrue(ui.player.value.toggleWillPause)
            fake.playerSnap.set(loading.copy(toggleWillPause = false, version = 2uL))
            fake.observer.get()!!.onSnapshotChanged(FfiSnapshotKind.PLAYER, 2uL)
            withTimeout(3_000) { ui.player.first { !it.toggleWillPause } }
            assertEquals(TransportState.Loading, ui.player.value.state)
        }
    }

    @Test
    fun loadsInitialSnapshotsPreservesMonotonicVersionsAndRefreshesLikes() = runBlocking {
        val fake = FakeHost()
        fake.liked["track-1"] = true
        fake.playerSnap.set(
            playerSnapshot(
                item = mediaItem("track-1", "One More Time", liked = false),
                loadId = 7uL,
                state = FfiPlaybackState.PAUSED,
                version = 3uL,
            ),
        )
        fake.queueSnap.set(
            FfiQueueSnapshot(
                entries = listOf(
                    FfiQueueEntry(
                        entryId = 10uL,
                        mediaId = "track-1",
                        title = "One More Time",
                        artists = listOf("Daft Punk"),
                        album = "Discovery",
                        durationMs = 320_000uL,
                        artworkUrl = null,
                    ),
                ),
                currentIndex = 0uL,
                currentEntryId = 10uL,
                preResolvedNext = false,
                version = 2uL,
            ),
        )
        fake.playheadSnap.set(
            FfiPlayheadSnapshot(
                loadId = 7uL,
                positionMs = 45_000uL,
                bufferedMs = 45_000uL,
                durationMs = 320_000uL,
                isPlaying = false,
                updatedAtMs = 1L,
            ),
        )

        val executor = Executors.newSingleThreadExecutor()
        val ui = FfiPlaybackUi(
            host = fake.host,
            decodeArtwork = { null },
            commandDispatcher = executor.asCoroutineDispatcher(),
            nowMs = { 1234L },
        )
        try {
            assertEquals(1, fake.attachCount.get())
            assertEquals("track-1", ui.player.value.track?.id)
            assertTrue(ui.player.value.liked)
            assertEquals(TransportState.Paused, ui.player.value.state)
            assertEquals(10uL, ui.queue.value.currentEntryId)
            assertEquals(45_000L, ui.playhead.value.positionMs)

            // Out-of-order stale version must be ignored.
            val currentSnap = fake.playerSnap.get()
            fake.playerSnap.set(
                playerSnapshot(
                    item = mediaItem("track-old", "Stale", liked = false),
                    loadId = 2uL,
                    state = FfiPlaybackState.IDLE,
                    version = 2uL,
                ),
            )
            fake.observer.get()!!.onSnapshotChanged(FfiSnapshotKind.PLAYER, 2uL)
            assertEquals("track-1", ui.player.value.track?.id)
            fake.playerSnap.set(currentSnap)

            // Toggle like off and verify authoritative refresh without touching full library.
            val unlikeLatch = CountDownLatch(1)
            fake.onSetLiked = { unlikeLatch.countDown() }
            ui.dispatch(PlayerIntent.SetLiked("track-1", false))
            assertTrue(unlikeLatch.await(3, TimeUnit.SECONDS))
            withTimeout(3_000) { ui.player.first { !it.liked } }
            assertFalse(ui.player.value.liked)
            // A library action can change the current track without a new Player version.
            fake.liked["track-1"] = true
            fake.observer.get()!!.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 10uL)
            withTimeout(3_000) { ui.player.first { it.liked } }
            assertEquals(1, fake.attachCount.get())
            assertEquals(45_000L, ui.playhead.value.positionMs)
            assertTrue(fake.calls.none { it.startsWith("librarySnapshot") })
        } finally {
            ui.close()
            executor.shutdownNow()
        }
        assertEquals(1, fake.detachCount.get())
        assertEquals(0, fake.closeCount.get())
    }

    @Test
    fun pollsPlayheadOnlyWhilePlayingAndMapsTypedLyricsAndArtwork() = runBlocking {
        val fake = FakeHost()
        fake.playerSnap.set(
            playerSnapshot(
                item = mediaItem("track-1", "Aerodynamic", liked = false),
                loadId = 1uL,
                state = FfiPlaybackState.PAUSED,
                version = 1uL,
            ),
        )
        fake.lyricsResult = {
            FfiLyrics(
                pluginId = "org.vehicoule.lrclib",
                providerId = "lrclib-1",
                trackName = "Aerodynamic",
                artistName = "Daft Punk",
                albumName = "Discovery",
                durationMs = 212_000uL,
                instrumental = false,
                plainLyrics = "Plain line",
                syncedLyrics = "[00:01.00]Synced line",
                hasWordSync = false,
            )
        }
        fake.artworkResult = {
            FfiCachedArtwork(
                path = "/tmp/cover.jpg",
                accent = fallbackAccent(),
                bytesLen = 1024uL,
            )
        }

        val decodedPaths = CopyOnWriteArrayList<String>()
        val refreshDispatcher = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
        val ui = FfiPlaybackUi(
            ioDispatcher = refreshDispatcher,
            host = fake.host,
            decodeArtwork = { path ->
                decodedPaths += path
                null
            },
        )
        try {
            val pausedLatch = CountDownLatch(1)
            fake.onPlayheadRead = { pausedLatch.countDown() }
            assertFalse(pausedLatch.await(350, TimeUnit.MILLISECONDS))

            // Transition to Playing -> playhead polling starts and advances beyond the initial refresh.
            val playingTicks = CountDownLatch(2)
            fake.onPlayheadRead = { playingTicks.countDown() }
            fake.playerSnap.set(
                playerSnapshot(
                    item = mediaItem("track-1", "Aerodynamic", liked = false),
                    loadId = 1uL,
                    state = FfiPlaybackState.PLAYING,
                    version = 2uL,
                ),
            )
            fake.observer.get()!!.onSnapshotChanged(FfiSnapshotKind.PLAYER, 2uL)
            assertTrue(playingTicks.await(3, TimeUnit.SECONDS))

            // Transition back to Paused -> polling stops cleanly.
            val pauseRefresh = CountDownLatch(1)
            fake.onPlayheadRead = {
                if (ui.player.value.state == TransportState.Paused) pauseRefresh.countDown()
            }
            fake.playerSnap.set(
                playerSnapshot(
                    item = mediaItem("track-1", "Aerodynamic", liked = false),
                    loadId = 1uL,
                    state = FfiPlaybackState.PAUSED,
                    version = 3uL,
                ),
            )
            fake.observer.get()!!.onSnapshotChanged(FfiSnapshotKind.PLAYER, 3uL)
            withTimeout(3_000) { ui.player.first { it.state == TransportState.Paused } }
            assertTrue(pauseRefresh.await(3, TimeUnit.SECONDS))
            val afterPauseTick = CountDownLatch(1)
            fake.onPlayheadRead = { afterPauseTick.countDown() }
            assertFalse(afterPauseTick.await(350, TimeUnit.MILLISECONDS))

            val lyrics = ui.lyrics("track-1")
            assertTrue(lyrics is LyricsResult.Text)
            assertEquals("[00:01.00]Synced line", (lyrics as LyricsResult.Text).synced)

            fake.lyricsResult = { throw FfiException.Offline("offline") }
            assertEquals(LyricsResult.Offline, ui.lyrics("track-1"))

            assertNull(ui.artwork("track-1"))
            assertEquals(listOf("/tmp/cover.jpg"), decodedPaths)
        } finally {
            ui.close()
            refreshDispatcher.close()
        }
    }

    @Test
    fun dispatchesTransportQueueVolumeAndScopedSeekIntentsInOrder() = runBlocking {
        val fake = FakeHost()
        fake.playerSnap.set(
            playerSnapshot(
                item = mediaItem("track-1", "Digital Love", liked = false),
                loadId = 9uL,
                state = FfiPlaybackState.PAUSED,
                repeatMode = FfiRepeatMode.OFF,
                volume = 0.75f,
                version = 1uL,
            ),
        )
        val done = CountDownLatch(6)
        fake.onCommand = { done.countDown() }

        val ui = FfiPlaybackUi(host = fake.host, decodeArtwork = { null })
        try {
            assertEquals(0.75f, ui.player.value.volume, 0.0001f)

            ui.dispatch(PlayerIntent.CycleRepeat)
            ui.dispatch(PlayerIntent.CycleRepeat)
            ui.dispatch(PlayerIntent.Seek(loadId = 9uL, positionMs = 12_000L))
            ui.dispatch(PlayerIntent.Move(entryId = 42uL, toIndex = 1))
            ui.dispatch(PlayerIntent.SetVolume(0.4f))
            ui.dispatch(PlayerIntent.SetVolume(1.5f))

            assertTrue(done.await(3, TimeUnit.SECONDS))
            assertEquals(
                listOf(
                    "cycleRepeat",
                    "cycleRepeat",
                    "seekLoad:9:12000",
                    "moveEntry:42:1",
                    "volume:0.4",
                    "volume:1.0",
                ),
                fake.commandLog,
            )

            // The seek is queued. Only the backend knows its final position.
            assertEquals(0L, ui.playhead.value.positionMs)
            fake.playheadSnap.set(fake.playheadSnap.get().copy(loadId = 9uL, positionMs = 11_890uL))
            fake.observer.get()!!.onSnapshotChanged(FfiSnapshotKind.PAUSED_PLAYHEAD, 1uL)
            withTimeout(3_000) { ui.playhead.first { it.positionMs == 11_890L } }
            assertEquals(RepeatMode.Off, ui.player.value.repeat)

            fake.playerSnap.set(
                playerSnapshot(
                    item = mediaItem("track-1", "Digital Love", liked = false),
                    loadId = 9uL,
                    state = FfiPlaybackState.PAUSED,
                    repeatMode = FfiRepeatMode.ONE,
                    volume = 0.4f,
                    version = 2uL,
                ),
            )
            fake.observer.get()!!.onSnapshotChanged(FfiSnapshotKind.PLAYER, 2uL)
            withTimeout(3_000) { ui.player.first { kotlin.math.abs(it.volume - 0.4f) < 0.001f } }
            assertEquals(0.4f, ui.player.value.volume, 0.0001f)
        } finally {
            ui.close()
        }
    }

    private fun fallbackAccent() = FfiAccentSeed(
        r = 0u,
        g = 0u,
        b = 0u,
        isFallback = true,
    )

    private fun mediaItem(id: String, title: String, liked: Boolean) = FfiMediaItem(
        id = id,
        universe = FfiUniverse.MUSIC,
        kind = FfiMediaKind.TRACK,
        title = title,
        subtitle = null,
        artists = listOf("Daft Punk"),
        album = "Discovery",
        albumId = null,
        trackNumber = null,
        discNumber = null,
        durationMs = 240_000uL,
        isrc = null,
        artworkUrl = null,
        artworkPluginId = null,
        explicit = false,
        liked = liked,
        likedAtMs = if (liked) 1L else null,
        createdAtMs = 1L,
        updatedAtMs = 1L,
    )

    private fun playerSnapshot(
        item: FfiMediaItem?,
        loadId: ULong?,
        state: FfiPlaybackState,
        repeatMode: FfiRepeatMode = FfiRepeatMode.OFF,
        volume: Float = 1f,
        error: FfiPlayerError? = null,
        version: ULong = 1uL,
    ) = FfiPlayerSnapshot(
        currentItem = item,
        loadId = loadId,
        state = state,
        toggleWillPause = state == FfiPlaybackState.PLAYING,
        seekable = item != null && state != FfiPlaybackState.LOADING,
        repeatMode = repeatMode,
        shuffle = false,
        volume = volume,
        accent = fallbackAccent(),
        lastError = error,
        version = version,
    )

    private class FakeHost {
        val attachCount = AtomicInteger(0)
        val detachCount = AtomicInteger(0)
        val closeCount = AtomicInteger(0)
        val observer = AtomicReference<SnapshotObserver?>(null)
        val playerSnap = AtomicReference(
            FfiPlayerSnapshot(
                currentItem = null,
                loadId = null,
                state = FfiPlaybackState.IDLE,
                toggleWillPause = false,
                seekable = false,
                repeatMode = FfiRepeatMode.OFF,
                shuffle = false,
                volume = 1f,
                accent = FfiAccentSeed(0u, 0u, 0u, true),
                lastError = null,
                version = 0uL,
            ),
        )
        val queueSnap = AtomicReference(
            FfiQueueSnapshot(
                entries = emptyList(),
                currentIndex = null,
                currentEntryId = null,
                preResolvedNext = false,
                version = 0uL,
            ),
        )
        val playheadSnap = AtomicReference(
            FfiPlayheadSnapshot(
                loadId = 0uL,
                positionMs = 0uL,
                bufferedMs = 0uL,
                durationMs = null,
                isPlaying = false,
                updatedAtMs = 0L,
            ),
        )
        val liked = mutableMapOf<String, Boolean>()
        val calls = CopyOnWriteArrayList<String>()
        val commandLog = CopyOnWriteArrayList<String>()
        var onSetLiked: (() -> Unit)? = null
        var onCommand: (() -> Unit)? = null
        var onPlayheadRead: (() -> Unit)? = null
        var lyricsResult: () -> FfiLyrics = {
            FfiLyrics(
                pluginId = "org.vehicoule.lrclib",
                providerId = "none",
                trackName = "",
                artistName = "",
                albumName = null,
                durationMs = null,
                instrumental = false,
                plainLyrics = null,
                syncedLyrics = null,
                hasWordSync = null,
            )
        }
        var artworkResult: () -> FfiCachedArtwork? = { null }

        val host: VehicouleHostInterface = mock(
            VehicouleHostInterface::class.java,
            Answer { inv ->
                val method = inv.method
                val args = inv.arguments
                calls += method.name
                when {
                    method.name == "attachSnapshotObserver" -> {
                        attachCount.incrementAndGet()
                        observer.set(args[0] as SnapshotObserver)
                        null
                    }
                    method.name == "detachSnapshotObserver" -> {
                        detachCount.incrementAndGet()
                        observer.set(null)
                        null
                    }
                    method.name == "close" -> {
                        closeCount.incrementAndGet()
                        null
                    }
                    method.name == "playerSnapshot" -> playerSnap.get()
                    method.name == "queueSnapshot" -> queueSnap.get()
                    method.name == "playheadSnapshot" -> {
                        onPlayheadRead?.invoke()
                        playheadSnap.get()
                    }
                    method.name == "getMediaItem" -> {
                        val id = args[0] as String
                        val isLiked = liked[id] ?: return@Answer null
                        FfiMediaItem(
                            id = id,
                            universe = FfiUniverse.MUSIC,
                            kind = FfiMediaKind.TRACK,
                            title = "Track",
                            subtitle = null,
                            artists = listOf("Artist"),
                            album = null,
                            albumId = null,
                            trackNumber = null,
                            discNumber = null,
                            durationMs = 100_000uL,
                            isrc = null,
                            artworkUrl = null,
                            artworkPluginId = null,
                            explicit = false,
                            liked = isLiked,
                            likedAtMs = if (isLiked) 1L else null,
                            createdAtMs = 1L,
                            updatedAtMs = 1L,
                        )
                    }
                    method.name == "setLiked" -> {
                        liked[args[0] as String] = args[1] as Boolean
                        observer.get()?.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 9uL)
                        onSetLiked?.invoke()
                        null
                    }
                    method.name == "playbackCycleRepeat" -> {
                        commandLog += "cycleRepeat"
                        onCommand?.invoke()
                        FfiRepeatMode.ALL
                    }
                    method.name.startsWith("playbackSeekForLoad") -> {
                        val loadId = (args[0] as Number).toLong()
                        val pos = (args[1] as Number).toLong()
                        commandLog += "seekLoad:$loadId:$pos"
                        onCommand?.invoke()
                        null
                    }
                    method.name.startsWith("playbackMoveEntry") -> {
                        val entryId = (args[0] as Number).toLong()
                        val toIndex = (args[1] as Number).toLong()
                        commandLog += "moveEntry:$entryId:$toIndex"
                        onCommand?.invoke()
                        null
                    }
                    method.name == "playbackSetVolume" -> {
                        val vol = (args[0] as Number).toFloat()
                        commandLog += "volume:$vol"
                        onCommand?.invoke()
                        null
                    }
                    method.name == "fetchLyrics" -> lyricsResult()
                    method.name == "artworkForMedia" -> artworkResult()
                    else -> error("Unexpected host call: ${method.name}")
                }
            },
        )
    }
}
