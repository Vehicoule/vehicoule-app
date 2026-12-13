package org.vehicoule

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.material3.ShortNavigationBarDefaults
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertRangeInfoEquals
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.isOff
import androidx.compose.ui.test.isOn
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flowOf
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.vehicoule.shared.player.LyricsResult
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.TrackDownload
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.player.PlayerTrack
import org.vehicoule.shared.player.PlayerUiSnapshot
import org.vehicoule.shared.player.PlayheadUiSnapshot
import org.vehicoule.shared.player.QueueUiSnapshot
import org.vehicoule.shared.player.TransportState
import org.vehicoule.shared.theme.VehicouleTheme

class MiniPlayerTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    @Test
    fun largeFontAdaptsToAvailableWidthInBothDirections() {
        val track = PlayerTrack("id", "A long title that needs two lines", listOf("Artist"), null, 1000L)
        val playback = object : PlaybackUi {
            override val player = MutableStateFlow(PlayerUiSnapshot(track = track))
            override val queue = MutableStateFlow(QueueUiSnapshot())
            override val playhead = MutableStateFlow(PlayheadUiSnapshot(positionMs = 500))
            override fun dispatch(intent: PlayerIntent) = error("Unexpected intent")
            override fun queueLikes(mediaIds: Set<String>) = MutableStateFlow(emptyMap<String, Boolean>())
            override suspend fun musicPlaylists() = error("Unexpected save action")
            override suspend fun addToPlaylist(playlistId: String, mediaId: String) = error("Unexpected save action")
            override fun trackDownload(mediaId: String) = flowOf(TrackDownload.Ready)
            override suspend fun downloadTrack(mediaId: String) = error("Unexpected save action")
            override suspend fun lyrics(mediaId: String) = LyricsResult.Unavailable
            var artworkRequests = 0
            override suspend fun artwork(mediaId: String, large: Boolean): Nothing? {
                artworkRequests++
                return null
            }
        }
        val travel = Travel(androidx.compose.foundation.gestures.AnchoredDraggableState(Position.Mini, androidx.compose.foundation.gestures.DraggableAnchors { Position.Mini at 1f }), 1f)
        val width = mutableStateOf(320.dp)
        val activity = ui.activity
        ui.runOnUiThread {
            activity.setContent {
                val density = Density(LocalDensity.current.density, fontScale = 2f)
                CompositionLocalProvider(LocalDensity provides density) {
                    VehicouleTheme {
                        Box(
                            Modifier.requiredWidth(width.value)
                                .consumeWindowInsets(ShortNavigationBarDefaults.windowInsets.only(WindowInsetsSides.Horizontal)),
                        ) {
                            MiniPlayer(playback, travel) {}
                        }
                    }
                }
            }
        }
        fun checkTitle(lines: Int, artworkRequests: Int) {
            val results = mutableListOf<TextLayoutResult>()
            ui.onNodeWithText(track.title, useUnmergedTree = true).performSemanticsAction(SemanticsActions.GetTextLayoutResult) {
                it(results)
            }
            assertEquals(lines, results.single().lineCount)
            ui.runOnIdle { assertEquals(artworkRequests, playback.artworkRequests) }
        }

        checkTitle(2, 0)
        ui.onNodeWithContentDescription(activity.getString(R.string.playback_progress))
            .assertRangeInfoEquals(ProgressBarRangeInfo(0.5f, 0f..1f))
        ui.runOnIdle { width.value = 400.dp }
        checkTitle(1, 1)
        ui.runOnIdle { width.value = 320.dp }
        checkTitle(2, 1)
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

        fun favorite(checked: Boolean) {
            val label = hasContentDescription(ui.activity.getString(R.string.favorite))
            val matcher = label and (if (checked) isOn() else isOff())
            ui.waitUntil(10_000) { ui.onAllNodes(matcher).fetchSemanticsNodes().isNotEmpty() }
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
            favorite(false)
            button(R.string.favorite).performClick()
            favorite(true)
            ui.activityRule.scenario.recreate()
            favorite(true)
            button(R.string.favorite).performClick()
            favorite(false)
            assertTrue(app.host.getMediaItem(id)?.liked == false)
            button(R.string.play).assertExists()
        } finally {
            app.host.playbackPause()
            app.host.setLiked(id, false, System.currentTimeMillis())
        }
    }
}
