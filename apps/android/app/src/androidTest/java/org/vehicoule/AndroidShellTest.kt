package org.vehicoule

import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test

class AndroidShellTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    private fun icon(label: Int) = ui.onNodeWithContentDescription(ui.activity.getString(label))

    private fun text(label: Int) = ui.onNodeWithText(ui.activity.getString(label))

    private fun awaitHost() {
        val loading = SemanticsMatcher.keyIsDefined(SemanticsProperties.ProgressBarRangeInfo)
        ui.waitUntil(timeoutMillis = 10_000) {
            ui.onAllNodes(loading).fetchSemanticsNodes().isEmpty()
        }
        text(R.string.host_error).assertDoesNotExist()
    }

    @Test
    fun closingMenuIgnoresAnotherSelection() {
        awaitHost()
        text(R.string.music).performClick()
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        try {
            text(R.string.video).performClick()
            ui.mainClock.advanceTimeByFrame()
            // The outgoing action at this position now points back to Music.
            text(R.string.music).performClick()
        } finally {
            ui.mainClock.autoAdvance = true
        }
        text(R.string.video).assertExists()
        text(R.string.music).assertDoesNotExist()
    }

    @Test
    fun backKeepsItsTouchBoundsAcrossHeaderModes() {
        awaitHost()
        text(R.string.music).performClick()
        val back = icon(R.string.back)
        val bounds = back.fetchSemanticsNode().boundsInRoot
        text(R.string.music).assertExists()
        text(R.string.video).assertExists()
        text(R.string.books).assertExists()
        back.performClick()
        icon(R.string.settings).performClick()
        assertEquals(bounds, back.fetchSemanticsNode().boundsInRoot)
        back.performClick()
        val search = ui.activity.getString(R.string.search)
        ui.onNode(hasText(search) or hasContentDescription(search)).performClick()
        assertEquals(bounds, back.fetchSemanticsNode().boundsInRoot)
        back.performClick()
        text(R.string.music).assertExists()
    }

    @Test
    fun searchAndSettingsReturnToTheSelectedUniverseAndDestination() {
        awaitHost()
        icon(R.string.home).assertIsSelected()
        text(R.string.music).performClick()
        text(R.string.books).performClick()
        icon(R.string.library).performClick()
        val search = ui.activity.getString(R.string.search)
        ui.onNode(hasText(search) or hasContentDescription(search)).performClick()
        ui.onNode(hasSetTextAction()).assertIsFocused().performTextInput("Dune")
        ui.activityRule.scenario.recreate()
        awaitHost()
        ui.onNode(hasSetTextAction()).assertTextContains("Dune")
        icon(R.string.clear_search).performClick()
        icon(R.string.clear_search).assertDoesNotExist()
        icon(R.string.back).performClick()
        icon(R.string.settings).performClick()
        text(R.string.settings).assertExists()
        ui.runOnUiThread { ui.activity.onBackPressedDispatcher.onBackPressed() }
        text(R.string.books).assertExists()
        icon(R.string.library).assertIsSelected()
        icon(R.string.explore).performClick().assertIsSelected()
    }
}
