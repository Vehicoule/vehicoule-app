package org.vehicoule.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.vehicoule.shared.player.PlayerTrack
import org.vehicoule.shared.player.PlayerUiSnapshot
import org.vehicoule.shared.player.PlayheadUiSnapshot

class PlaybackTest {
    @Test
    fun onlyMatchingSamplesCanAdvanceOrResetProgress() {
        val track = PlayerTrack("one", "One", emptyList(), null, 1000)
        val player = PlayerUiSnapshot(track = track, loadId = 2uL)
        val sample = PlayheadUiSnapshot(loadId = 2uL, positionMs = 500, durationMs = 0)
        assertEquals(0.5, player.progress(sample))
        assertNull(player.progress(sample.copy(loadId = 1uL)))
        assertNull(player.progress(sample.copy(loadId = null)))
        assertEquals(0.0, PlayerUiSnapshot().progress(sample))
        assertEquals(0.5, player.copy(loadId = null).progress(sample.copy(loadId = null)))
    }
}
