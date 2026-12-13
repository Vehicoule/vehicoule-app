package org.vehicoule

import androidx.activity.compose.setContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.compose.ui.test.swipeLeft
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flowOf
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.vehicoule.shared.player.LyricsResult
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.TrackDownload
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.player.PlayerTrack
import org.vehicoule.shared.player.PlayerUiSnapshot
import org.vehicoule.shared.player.PlayheadUiSnapshot
import org.vehicoule.shared.player.QueueRow
import org.vehicoule.shared.player.QueueUiSnapshot
import org.vehicoule.shared.theme.VehicouleTheme

class PlayerGestureTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    private val playback = GesturePlayback()

    private fun showPlayer() {
        val activity = ui.activity
        ui.runOnUiThread {
            activity.setContent { VehicouleTheme { PlayerShell(playback) } }
        }
    }

    @Test
    fun fullArtworkIgnoresHorizontalSwipeAndBackClosesQueueBeforePlayer() {
        showPlayer()
        val activity = ui.activity
        val collapse = ui.onNodeWithContentDescription(activity.getString(R.string.player_down))
        val next = ui.onNodeWithContentDescription(activity.getString(R.string.player_next))
        fun transportY() = next.fetchSemanticsNode().boundsInRoot.center.y
        fun back() = ui.runOnIdle { activity.onBackPressedDispatcher.onBackPressed() }

        collapse.assertDoesNotExist()
        ui.onNodeWithText(playback.current.title, useUnmergedTree = true)
            .performTouchInput { click() }
        collapse.assertIsDisplayed()
        val coverY = transportY()

        // The artwork fills the area above the transport, with action buttons along the top.
        ui.onRoot().performTouchInput {
            val y = coverY / 2
            swipe(Offset(width * 0.85f, y), Offset(width * 0.15f, y))
        }
        ui.onNodeWithText(playback.current.title).assertIsDisplayed()
        assertEquals(coverY, transportY(), 1f)
        ui.runOnIdle { assertTrue(playback.intents.isEmpty()) }

        ui.onRoot().performTouchInput {
            swipe(Offset(center.x, coverY * 0.85f), Offset(center.x, coverY * 0.15f))
        }
        assertTrue(transportY() < coverY)
        ui.onNodeWithText(playback.upcoming.title).assertIsDisplayed()
        back()
        collapse.assertIsDisplayed()
        assertEquals(coverY, transportY(), 1f)
        back()
        collapse.assertDoesNotExist()
        ui.onNodeWithText(playback.current.title).assertIsDisplayed()
        ui.runOnIdle { assertTrue(playback.intents.isEmpty()) }
    }

    @Test
    fun miniSwipeDispatchesOnlyTheNextQueueEntry() {
        showPlayer()
        val horizontal = SemanticsMatcher.keyIsDefined(SemanticsProperties.HorizontalScrollAxisRange)
        ui.onNode(
            horizontal and hasAnyDescendant(hasText(playback.current.title)),
            useUnmergedTree = true,
        ).performTouchInput { swipeLeft() }
        ui.runOnIdle { assertEquals(PlayerIntent.JumpTo(42uL), playback.intents.single()) }
        ui.onNodeWithContentDescription(ui.activity.getString(R.string.player_down))
            .assertDoesNotExist()
    }

    private class GesturePlayback : PlaybackUi {
        val current = PlayerTrack("one", "First song", listOf("Artist"), null, 120_000L)
        val upcoming = current.copy(id = "two", title = "Second song")
        val intents = mutableListOf<PlayerIntent>()
        override val player = MutableStateFlow(PlayerUiSnapshot(track = current))
        override val queue = MutableStateFlow(
            QueueUiSnapshot(listOf(QueueRow(17uL, current), QueueRow(42uL, upcoming)), 17uL),
        )
        override val playhead = MutableStateFlow(PlayheadUiSnapshot())

        override fun dispatch(intent: PlayerIntent) {
            intents.add(intent)
        }

        override fun queueLikes(mediaIds: Set<String>) = flowOf(mediaIds.associateWith { false })
        override suspend fun artwork(mediaId: String, large: Boolean) = null
        override suspend fun lyrics(mediaId: String) = LyricsResult.Unavailable
        override suspend fun musicPlaylists() = error("Unexpected playlist request")
        override suspend fun addToPlaylist(playlistId: String, mediaId: String) = error("Unexpected save")
        override fun trackDownload(mediaId: String) = flowOf(TrackDownload.Ready)
        override suspend fun downloadTrack(mediaId: String) = error("Unexpected download")
    }
}
