package org.vehicoule.flutter

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiSnapshotKind
import org.vehicoule.ffi.FfiUniverse

class PlaybackTest {
    @Test
    fun queuedCommandsCannotReplaceOrToggleANewerSelection() {
        val choose = PlaybackCommand(PlaybackAction.START, "b", "a", 7L, false, false)
        assertTrue(choose.matches("a", 7L, true, false))
        assertFalse(choose.matches("c", 8L, true, false))
        assertFalse(choose.matches(null, null, false, false))
        val toggle = choose.copy(action = PlaybackAction.TOGGLE, mediaId = "a")
        assertTrue(toggle.matches("a", 7L, true, false))
        assertFalse(toggle.matches("a", 8L, true, false))
        assertFalse(toggle.matches("a", 7L, true, true))
        assertFalse(toggle.copy(mediaId = "c").matches("a", 7L, true, false))
    }

    @Test
    fun seekRechecksHostPermissionEvenWhenIdentityIsUnchanged() {
        val seek = PlaybackCommand(PlaybackAction.SEEK, "a", "a", 7L, false, false, 12_345L)
        for (command in listOf(seek, seek.copy(loadId = null))) {
            assertTrue(command.matches("a", command.loadId, seekable = true, willPause = false))
            assertFalse(command.matches("a", command.loadId, seekable = false, willPause = false))
        }
    }

    @Test
    fun seekMatchesActiveAndRestoredSelectionsButRejectsBadInput() {
        val seek = PlaybackCommand(PlaybackAction.SEEK, "a", "a", 7L, false, false, 12_345L)
        val suspended = seek.copy(loadId = null)
        assertTrue(seek.matches("a", 7L, true, true))
        assertTrue(seek.copy(positionMs = 0L).matches("a", 7L, true, false))

        // Reject stale/wrong ids, non-positive live loads, and missing/negative positions.
        assertFalse(seek.matches("a", 8L, true, false))
        assertFalse(seek.matches("b", 7L, true, false))
        assertFalse(seek.copy(mediaId = "b").matches("a", 7L, true, false))
        assertFalse(seek.copy(selectedId = "b").matches("a", 7L, true, false))
        assertFalse(seek.copy(selectedId = null).matches("a", 7L, true, false))
        assertFalse(suspended.copy(selectedId = null).matches("a", null, true, false))
        assertFalse(seek.copy(loadId = null).matches("a", null, false, false))
        assertFalse(seek.copy(loadId = 0L).matches("a", 0L, true, false))
        assertFalse(seek.copy(loadId = -1L).matches("a", -1L, true, false))
        assertFalse(seek.copy(positionMs = null).matches("a", 7L, true, false))
        assertFalse(seek.copy(positionMs = -1L).matches("a", 7L, true, false))
        assertFalse(seek.copy(positionMs = Long.MIN_VALUE).matches("a", 7L, true, false))
    }

    @Test
    fun restoredSnapshotItemFillsInWhenLibraryLookupIsNull() {
        val current = mediaItem("a")
        val stored = mediaItem("a")
        assertSame(current, resolveItem(current, "a") { null })
        assertSame(stored, resolveItem(current, "a") { stored })
        assertSame(stored, resolveItem(null, "a") { stored })
        assertNull(resolveItem(null, null) { stored })
    }

    @Test
    fun libraryNotificationsUpdateMetadataWithoutRestartingPositionSampling() = runBlocking {
        withTimeout(1_000) {
            val changes = PlaybackChanges()
            var active: Sampling? = Sampling("a", 1L, true, 1000uL)
            var liked = false
            var pausedVersion = 0
            var playerReads = 0
            var tickCancellations = 0
            val metadata = Channel<Pair<Boolean, Long>>(Channel.UNLIMITED)
            val reads = Channel<Pair<Sampling, Int>>(Channel.UNLIMITED)
            val tickWaiting = Channel<Unit>(Channel.UNLIMITED)
            val tickGate = Channel<Unit>(Channel.RENDEZVOUS)

            val observer = launch {
                changes.observeSnapshots(
                    readPlayer = {
                        playerReads += 1
                        active
                    },
                    project = { snapshot, library ->
                        metadata.trySend(liked to library)
                        snapshot
                    },
                    tick = {
                        tickWaiting.trySend(Unit)
                        try {
                            tickGate.receive()
                        } catch (cancelled: CancellationException) {
                            tickCancellations += 1
                            throw cancelled
                        }
                    },
                    readPosition = { sample ->
                        reads.trySend(sample to pausedVersion)
                    },
                )
            }
            try {
                val playing = Sampling("a", 1L, true, 1000uL)
                assertEquals(false to 0L, metadata.receive())
                assertEquals(playing to 0, reads.receive())
                tickWaiting.receive()

                // Favorite/library change updates metadata without cancelling or restarting playing sampling.
                liked = true
                changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
                assertEquals(true to 1L, metadata.receive())
                assertEquals(1, playerReads)
                assertEquals(0, tickCancellations)
                assertTrue(reads.tryReceive().isFailure)

                // Releasing the original tick advances the uninterrupted playing sampler.
                tickGate.send(Unit)
                assertEquals(playing to 0, reads.receive())
                tickWaiting.receive()
                assertEquals(0, tickCancellations)

                // Pausing cancels the playing loop and performs one paused read.
                val paused = playing.copy(playing = false)
                active = paused
                changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
                assertEquals(true to 1L, metadata.receive())
                assertEquals(paused to 0, reads.receive())
                assertEquals(1, tickCancellations)

                // Favorite/library change while paused updates metadata without re-reading playhead.
                liked = false
                changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 2uL)
                assertEquals(false to 2L, metadata.receive())

                // Paused playhead changes still trigger a new read (version 1, proving no prior version 0 restart).
                pausedVersion = 1
                changes.onSnapshotChanged(FfiSnapshotKind.PAUSED_PLAYHEAD, 1uL)
                assertEquals(paused to 1, reads.receive())

                // New load restarts sampling scoped to the new load.
                val nextLoad = paused.copy(load = 2L)
                active = nextLoad
                changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 2uL)
                assertEquals(false to 2L, metadata.receive())
                assertEquals(nextLoad to 1, reads.receive())

                // Clearing selection stops sampling and ignores paused notifications.
                active = null
                changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 3uL)
                assertEquals(false to 2L, metadata.receive())
                changes.paused.subscriptionCount.first { it == 0 }
                pausedVersion = 2
                changes.onSnapshotChanged(FfiSnapshotKind.PAUSED_PLAYHEAD, 2uL)
                assertTrue(reads.tryReceive().isFailure)
            } finally {
                observer.cancel()
                observer.join()
            }
            assertEquals(0, changes.player.subscriptionCount.value)
            assertEquals(0, changes.library.subscriptionCount.value)
            assertEquals(0, changes.paused.subscriptionCount.value)
        }
    }

    @Test
    fun controllerTeardownReleasesPendingStartBeforeItsTimeout() = runBlocking {
        withTimeout(1_000) {
            val generation = MutableStateFlow<Any?>(null)
            val controller = Job()
            val pending = async { controller.awaitGeneration(generation) }
            generation.subscriptionCount.first { it == 1 }
            controller.cancel()
            assertNull(pending.await())
            assertEquals(0, generation.subscriptionCount.value)
        }
    }

    @Test
    fun onlyRelevantSnapshotsWakeThePlayerOrPausedPosition() {
        val changes = PlaybackChanges()
        changes.onSnapshotChanged(FfiSnapshotKind.HOME, 1uL)
        changes.onSnapshotChanged(FfiSnapshotKind.QUEUE, 1uL)
        changes.onSnapshotChanged(FfiSnapshotKind.PAUSED_PLAYHEAD, 1uL)
        assertEquals(0L, changes.player.value)
        assertEquals(0L, changes.library.value)
        assertEquals(1L, changes.paused.value)
        changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
        changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
        assertEquals(1L, changes.player.value)
        assertEquals(1L, changes.library.value)
        assertEquals(1L, changes.paused.value)
    }

    @Test
    fun samplesMustBelongToTheActiveLoadOrSuspendedSelection() {
        val sample = FfiPlayheadSnapshot(2uL, 500uL, 0uL, 0uL, true, 0)
        assertEquals(Position(2L, 500L, 1000L, true), sample.position(2L, 1000uL))
        assertNull(sample.position(1L, 1000uL))
        assertNull(sample.position(null, 1000uL))
        val suspended = sample.copy(loadId = 0uL, isPlaying = false)
        assertEquals(Position(null, 500L, 1000L, false), suspended.position(null, 1000uL))
        assertNull(suspended.position(2L, 1000uL))
    }

    @Test
    fun failedObservationDisconnectsAndClearsChoices() = runBlocking {
        val events = mutableListOf<PlaybackEvent>()
        lateinit var stale: (PlaybackEvent) -> Unit
        observePlayback(events::add) { forward ->
            stale = forward
            forward(Connection(true))
            error("Observer failed")
        }
        stale(Connection(true))
        assertEquals(
            listOf<PlaybackEvent>(
                Connection(true),
                Connection(false),
                Player(
                    choices = emptyList(),
                    playing = false,
                    selected = false,
                    problem = PlaybackProblem.STORAGE,
                    seekable = false,
                ),
            ),
            events,
        )
    }

    @Test
    fun cancelledObservationCannotEmitOverNewListener() = runBlocking {
        withTimeout(5000) {
            val events = mutableListOf<PlaybackEvent>()
            val callbacks = Channel<(PlaybackEvent) -> Unit>()
            val first = launch {
                observePlayback(events::add) { forward ->
                    callbacks.send(forward)
                    try {
                        awaitCancellation()
                    } finally {
                        forward(Connection(false))
                    }
                }
            }
            val stale = callbacks.receive()
            first.cancelAndJoin()
            observePlayback(events::add) { forward ->
                forward(Connection(true))
                stale(Connection(false))
            }
            assertEquals(listOf<PlaybackEvent>(Connection(true)), events)
        }
    }

    private fun mediaItem(id: String) = FfiMediaItem(
        id = id,
        universe = FfiUniverse.MUSIC,
        kind = FfiMediaKind.TRACK,
        title = id,
        subtitle = null,
        artists = listOf("Artist"),
        album = null,
        albumId = null,
        trackNumber = null,
        discNumber = null,
        durationMs = 60_000uL,
        isrc = null,
        artworkUrl = null,
        artworkPluginId = null,
        explicit = false,
        liked = false,
        likedAtMs = null,
        createdAtMs = 1L,
        updatedAtMs = 1L,
    )
}
