package org.vehicoule

import androidx.activity.compose.setContent
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.assertHasNoClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flowOf
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.vehicoule.shared.player.LyricsResult
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.TrackDownload
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.player.PlayerUiSnapshot
import org.vehicoule.shared.player.PlayheadUiSnapshot
import org.vehicoule.shared.player.QueueUiSnapshot
import org.vehicoule.shared.theme.VehicouleTheme

class PlayerLyricsTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    @Test
    fun followsMatchingLoadAndSeeksToVisibleLine() {
        val playback = LyricsPlayback()
        val load = mutableStateOf(1uL)
        val activity = ui.activity
        ui.runOnUiThread {
            activity.setContent {
                VehicouleTheme { PlayerLyrics("timed", load.value, playback) }
            }
        }
        awaitText("Line 0")
        ui.runOnIdle { playback.playhead.value = PlayheadUiSnapshot(2uL, 50_000L) }
        ui.onNodeWithText("Line 0").assertExists()
        ui.runOnIdle { load.value = 2uL }
        awaitText("Line 50")
        ui.onNodeWithText("Line 50").performClick()
        ui.runOnIdle { assertEquals(PlayerIntent.Seek(2uL, 50_000L), playback.intents.single()) }
    }

    @Test
    fun replacingPendingTrackShowsOnlyPlainTextWithoutSeek() {
        val playback = LyricsPlayback()
        val media = mutableStateOf("pending")
        val activity = ui.activity
        ui.runOnUiThread {
            activity.setContent {
                VehicouleTheme { PlayerLyrics(media.value, 1uL, playback) }
            }
        }
        ui.waitUntil(5_000) { playback.started.isCompleted }
        ui.runOnIdle { media.value = "plain" }
        awaitText("Plain text")
        playback.pending.complete(LyricsResult.Text("Old text", null))
        ui.onNodeWithText("Plain text").assertHasNoClickAction()
        ui.onNodeWithText("Old text").assertDoesNotExist()
    }

    private fun awaitText(text: String) {
        ui.waitUntil(5_000) { ui.onAllNodes(hasText(text)).fetchSemanticsNodes().isNotEmpty() }
    }

    private class LyricsPlayback : PlaybackUi {
        override val player = MutableStateFlow(PlayerUiSnapshot())
        override val queue = MutableStateFlow(QueueUiSnapshot())
        override val playhead = MutableStateFlow(PlayheadUiSnapshot(1uL))
        val intents = mutableListOf<PlayerIntent>()
        val started = CompletableDeferred<Unit>()
        val pending = CompletableDeferred<LyricsResult>()

        override fun dispatch(intent: PlayerIntent) {
            intents.add(intent)
        }

        override suspend fun lyrics(mediaId: String): LyricsResult = when (mediaId) {
            "timed" -> LyricsResult.Text(null, (0..59).joinToString("\n") { "[00:$it]Line $it" })
            "pending" -> {
                started.complete(Unit)
                pending.await()
            }
            "plain" -> LyricsResult.Text("Plain text", "[00:60]Invalid")
            else -> error("Unexpected track")
        }

        override fun queueLikes(mediaIds: Set<String>) = error("Unexpected queue")
        override suspend fun musicPlaylists() = error("Unexpected save action")
        override suspend fun addToPlaylist(playlistId: String, mediaId: String) = error("Unexpected save action")
        override fun trackDownload(mediaId: String) = flowOf(TrackDownload.Ready)
        override suspend fun downloadTrack(mediaId: String) = error("Unexpected save action")
        override suspend fun artwork(mediaId: String, large: Boolean) = error("Unexpected artwork")
    }
}
