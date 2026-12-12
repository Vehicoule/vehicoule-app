package org.vehicoule

import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.vehicoule.shared.player.TransportState

class MiniPlayerTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    @Test
    fun reconnectsAfterFailureAndDisconnectionUntilCancelled() = runBlocking {
        val bound = CompletableDeferred<Unit>()
        var attempts = 0
        val job = launch {
            maintainSession {
                when (++attempts) {
                    1 -> error("Connection rejected")
                    2 -> Unit // The listener reported a disconnection.
                    else -> {
                        bound.complete(Unit)
                        awaitCancellation()
                    }
                }
            }
        }
        try {
            withTimeout(5_000) { bound.await() }
        } finally {
            job.cancelAndJoin()
        }
        assertEquals(3, attempts)
    }

    // check-session.sh prepares a real suspended queue on an isolated installation.
    @Test
    fun restoredPlayerControlsMedia3AndPersistsLikes() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("sessionProbe") == "true")
        val app = ui.activity.application as VehicouleApplication
        val player = app.playback
        val id = "local-session-probe"
        fun button(label: Int) = ui.activity.getString(label).let { name ->
            ui.waitUntil(10_000) {
                ui.onAllNodes(hasContentDescription(name)).fetchSemanticsNodes().isNotEmpty()
            }
            ui.onNodeWithContentDescription(name)
        }

        val play = button(R.string.play)
        ui.onNodeWithText(id).assertExists()
        val start = player.playhead.value.positionMs
        play.performClick()
        try {
            ui.waitUntil(10_000) {
                player.player.value.state == TransportState.Playing && player.playhead.value.positionMs > start
            }
            button(R.string.pause).performClick()
            ui.waitUntil(10_000) { player.player.value.state == TransportState.Paused }
            button(R.string.like).performClick()
            button(R.string.unlike).assertExists()
            ui.activityRule.scenario.recreate()
            button(R.string.unlike).performClick()
            button(R.string.like).assertExists()
            assertTrue(app.host.getMediaItem(id)?.liked == false)
            button(R.string.play).assertExists()
        } finally {
            app.host.playbackPause()
            app.host.setLiked(id, false, System.currentTimeMillis())
        }
    }
}
