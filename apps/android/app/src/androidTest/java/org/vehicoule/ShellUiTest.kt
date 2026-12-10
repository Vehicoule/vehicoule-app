package org.vehicoule

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import org.junit.Rule
import org.junit.Test

class ShellUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test
    fun iconNavigationAndAppearanceUseTheProductionShell() {
        compose.waitUntil(15_000L) {
            compose.onAllNodes(hasContentDescription("Settings")).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithContentDescription("Explore").performClick().assertIsSelected()
        compose.onNodeWithText("Explore").assertIsDisplayed()
        compose.onNodeWithContentDescription("Library").performClick().assertIsSelected()
        compose.onNodeWithContentDescription("Settings").performClick()
        compose.onNodeWithText("Dark").performClick().assertIsSelected()
        compose.onNodeWithText("System").performClick().assertIsSelected()
        compose.onNodeWithContentDescription("Back").performClick()
        compose.onNodeWithContentDescription("Library").assertIsSelected()
    }
}
