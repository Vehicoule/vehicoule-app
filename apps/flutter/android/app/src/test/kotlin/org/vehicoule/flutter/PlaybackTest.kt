package org.vehicoule.flutter

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiSnapshotKind

class PlaybackTest {
    @Test
    fun queuedCommandsCannotReplaceOrToggleANewerSelection() {
        val choose = PlaybackCommand(PlaybackAction.START, "b", "a", 7L, false, false)
        assertTrue(choose.matches("a", 7L, false))
        assertFalse(choose.matches("c", 8L, false))
        assertFalse(choose.matches(null, null, false))
        val toggle = choose.copy(action = PlaybackAction.TOGGLE, mediaId = "a")
        assertTrue(toggle.matches("a", 7L, false))
        assertFalse(toggle.matches("a", 8L, false))
        assertFalse(toggle.matches("a", 7L, true))
        assertFalse(toggle.copy(mediaId = "c").matches("a", 7L, false))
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
}
