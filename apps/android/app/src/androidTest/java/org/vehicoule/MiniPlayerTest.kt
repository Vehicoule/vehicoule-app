package org.vehicoule

import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.vehicoule.shared.player.TransportState

class MiniPlayerTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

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

        button(R.string.play).assertExists()
        ui.onNodeWithText(id).assertExists()
        val activity = ui.activity
        val first = ui.runOnIdle {
            checkNotNull(activity.connection).also { it.controller.release() }
        }
        ui.waitUntil(10_000) {
            activity.connection?.let { it !== first } == true
        }
        assertSame(activity, ui.activity)
        ui.onNodeWithText(id).assertExists()
        val play = button(R.string.play)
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
