package org.vehicoule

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
import org.junit.Rule
import org.junit.Test

class AndroidShellTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    private fun icon(label: Int) = ui.onNodeWithContentDescription(ui.activity.getString(label))

    private fun text(label: Int) = ui.onNodeWithText(ui.activity.getString(label))

    @Test
    fun searchAndSettingsReturnToTheSelectedUniverseAndDestination() {
        icon(R.string.home).assertIsSelected()
        text(R.string.music).performClick()
        text(R.string.books).performClick()
        icon(R.string.library).performClick()
        val search = ui.activity.getString(R.string.search)
        ui.onNode(hasText(search) or hasContentDescription(search)).performClick()
        ui.onNode(hasSetTextAction()).assertIsFocused().performTextInput("Dune")
        ui.activityRule.scenario.recreate()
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
