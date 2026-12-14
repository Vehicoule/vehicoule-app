package org.vehicoule.flutter

import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.vehicoule.ffi.FfiPlayheadSnapshot
import org.vehicoule.ffi.FfiSnapshotKind

class PlaybackTest {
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
        assertEquals(1L, changes.paused.value)
        changes.onSnapshotChanged(FfiSnapshotKind.PLAYER, 1uL)
        changes.onSnapshotChanged(FfiSnapshotKind.LIBRARY, 1uL)
        assertEquals(2L, changes.player.value)
        assertEquals(1L, changes.paused.value)
    }

    @Test
    fun samplesMustBelongToTheActiveLoadOrSuspendedSelection() {
        val sample = FfiPlayheadSnapshot(2uL, 500uL, 0uL, 0uL, true, 0)
        assertEquals(Position(2L, 0.5), sample.position(2L, 1000uL))
        assertNull(sample.position(1L, 1000uL))
        assertNull(sample.position(null, 1000uL))
        val suspended = sample.copy(loadId = 0uL, isPlaying = false)
        assertEquals(Position(null, 0.5), suspended.position(null, 1000uL))
        assertNull(suspended.position(2L, 1000uL))
    }
}
