@file:OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)

package org.vehicoule.shared.shell

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.v2.runDesktopComposeUiTest
import androidx.compose.ui.unit.dp
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.coroutines.flow.MutableStateFlow
import org.vehicoule.shared.player.LyricsResult
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.player.PlayerTrack
import org.vehicoule.shared.player.PlayerUiSnapshot
import org.vehicoule.shared.player.PlayheadUiSnapshot
import org.vehicoule.shared.player.QueueRow
import org.vehicoule.shared.player.QueueUiSnapshot
import org.vehicoule.shared.player.TransportState
import org.vehicoule.shared.theme.VehicouleAppearance
import org.vehicoule.shared.theme.VehicouleTheme

class DockedPlayerUiTest {
    @Test
    fun dockedPlayerShowsQueueAndSyncedLyricsAndDispatchesScopedIntents() =
        runDesktopComposeUiTest(width = 1280, height = 820) {
            val playback = RecordingPlayback()
            setContent {
                VehicouleTheme(VehicouleAppearance.Dark) {
                    VehicouleShell(playback, VehicouleAppearance.Dark, onAppearance = {})
                }
            }
            onNodeWithContentDescription("Explore").performClick()
            onNodeWithText("Queue").performClick()
            onNodeWithText("Upcoming track").assertIsDisplayed().performClick()
            runOnIdle { assertEquals(PlayerIntent.JumpTo(2UL), playback.lastIntent) }
            onNodeWithText("Lyrics").performClick()
            onNodeWithText("First line of the song").assertIsDisplayed().performClick()
            runOnIdle { assertEquals(PlayerIntent.Seek(8UL, 1000), playback.lastIntent) }
            onNodeWithContentDescription("Collapse player").performClick()
            onNodeWithText("First line of the song").assertIsDisplayed()
            onNodeWithContentDescription("Play").performClick()
            runOnIdle { assertEquals(PlayerIntent.TogglePlayback, playback.lastIntent) }
        }

    @Test
    fun compactShortPlayerOpensTheRestoredQueueWithoutASelectedTrack() =
        runDesktopComposeUiTest(width = 420, height = 400) {
            val playback = RecordingPlayback()
            playback.player.value = PlayerUiSnapshot()
            playback.queue.value = playback.queue.value.copy(currentEntryId = null)
            setContent {
                VehicouleTheme(VehicouleAppearance.Light) {
                    VehicouleShell(playback, VehicouleAppearance.Light, onAppearance = {})
                }
            }
            onNodeWithText("Queue").assertIsDisplayed().performClick()
            onNodeWithText("Upcoming track").assertIsDisplayed().performClick()
            runOnIdle { assertEquals(PlayerIntent.JumpTo(2UL), playback.lastIntent) }
        }

    @Test
    fun compactSettingsReplacesTopBarAndUpdatesAppearance() =
        runDesktopComposeUiTest(width = 420, height = 800) {
            val playback = RecordingPlayback()
            var selected = VehicouleAppearance.Dark
            setContent {
                VehicouleTheme(selected) {
                    VehicouleShell(playback, selected, onAppearance = { selected = it })
                }
            }
            onNodeWithContentDescription("Settings").performClick()
            onNodeWithContentDescription("Switch universe").assertDoesNotExist()
            onNodeWithText("Light").performClick()
            runOnIdle { assertEquals(VehicouleAppearance.Light, selected) }
            onNodeWithContentDescription("Back").performClick()
            onNodeWithContentDescription("Settings").assertIsDisplayed()
        }

    @Test
    fun shortDesktopWindowKeepsDockedPlayerControlsVisible() =
        runDesktopComposeUiTest(width = 1100, height = 560) {
            val playback = RecordingPlayback()
            setContent {
                VehicouleTheme(VehicouleAppearance.Dark) {
                    VehicouleShell(playback, VehicouleAppearance.Dark, onAppearance = {})
                }
            }
            onNodeWithText("Queue").assertIsDisplayed().performClick()
            onNodeWithText("Lyrics").assertIsDisplayed()
            onNodeWithContentDescription("Volume").assertIsDisplayed()
            onNodeWithContentDescription("Play").assertIsDisplayed().performClick()
            runOnIdle { assertEquals(PlayerIntent.TogglePlayback, playback.lastIntent) }
        }

    @Test
    fun narrowingFromDockedLyricsDoesNotOpenModalSheet() =
        runDesktopComposeUiTest(width = 1200, height = 720) {
            val playback = RecordingPlayback()
            var width by mutableStateOf(1200.dp)
            setContent {
                VehicouleTheme(VehicouleAppearance.Dark) {
                    Box(Modifier.size(width, 720.dp)) {
                        VehicouleShell(playback, VehicouleAppearance.Dark, onAppearance = {})
                    }
                }
            }
            onNodeWithText("Lyrics").performClick()
            onNodeWithText("First line of the song").assertIsDisplayed()
            runOnIdle { width = 820.dp }
            waitForIdle()
            onNodeWithContentDescription("Collapse player").assertDoesNotExist()
            onNodeWithContentDescription("Play").assertIsDisplayed()
        }

    private class RecordingPlayback : PlaybackUi {
        private val track =
            PlayerTrack("first", "Current track", listOf("Local artist"), null, 183_000L)
        override val player =
            MutableStateFlow(
                PlayerUiSnapshot(track = track, loadId = 8UL, state = TransportState.Paused)
            )
        override val playhead =
            MutableStateFlow(
                PlayheadUiSnapshot(loadId = 8UL, positionMs = 1000L, durationMs = 183_000L)
            )
        override val queue =
            MutableStateFlow(
                QueueUiSnapshot(
                    entries =
                        listOf(
                            QueueRow(1UL, track),
                            QueueRow(2UL, track.copy(id = "upcoming", title = "Upcoming track")),
                        ),
                    currentEntryId = 1UL,
                )
            )
        var lastIntent: PlayerIntent? = null

        override fun dispatch(intent: PlayerIntent) {
            lastIntent = intent
        }

        override suspend fun lyrics(mediaId: String): LyricsResult =
            LyricsResult.Text(
                null,
                "[00:01.00]First line of the song\n[00:05.00]Second line of the song",
            )

        override suspend fun artwork(mediaId: String): ImageBitmap? = null
    }
}
