package org.vehicoule

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onParent
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performTextInput
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.vehicoule.shared.theme.VehicouleTheme

class AndroidShellTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    private fun icon(label: Int) = ui.onNodeWithContentDescription(ui.activity.getString(label))

    private fun text(label: Int) = ui.onNodeWithText(ui.activity.getString(label))

    @Test
    fun applicationOpensNativeHost() {
        val app = ui.activity.application as VehicouleApplication
        assertTrue(app.host.version().isNotBlank())
    }

    @Test
    fun scrollingKeepsContentBetweenHeaderAndNavigation() {
        val activity = ui.activity
        ui.runOnUiThread {
            activity.setContent {
                VehicouleTheme {
                    AndroidShell {
                        LazyColumn(
                            Modifier.fillMaxSize().testTag("list"),
                            verticalArrangement = Arrangement.spacedBy(ListItemDefaults.SegmentedGap),
                        ) {
                            items(100) { index ->
                                SegmentedListItem(
                                    shapes = ListItemDefaults.segmentedShapes(index, 100),
                                    modifier = Modifier.testTag("row-$index"),
                                ) { Text(index.toString()) }
                            }
                        }
                    }
                }
            }
        }

        val list = ui.onNodeWithTag("list")
        fun viewportBounds() = list.fetchSemanticsNode().boundsInRoot.also { bounds ->
            val fab = text(R.string.music).fetchSemanticsNode().boundsInRoot
            val inset = with(ui.density) { 12.dp.toPx() }
            val root = ui.onRoot().fetchSemanticsNode().boundsInRoot
            val safe = ui.runOnIdle {
                checkNotNull(ViewCompat.getRootWindowInsets(activity.window.decorView))
                    .getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            }
            assertEquals(root.left + safe.left + inset, bounds.left, 1f)
            assertEquals(root.right - safe.right - inset, bounds.right, 1f)
            assertEquals(fab.bottom + inset, bounds.top, 1f)
            assertEquals(bounds.bottom, icon(R.string.home).onParent().fetchSemanticsNode().boundsInRoot.top, 1f)
        }

        val viewport = viewportBounds()
        assertEquals(viewport.top, ui.onNodeWithTag("row-0").fetchSemanticsNode().boundsInRoot.top, 0f)
        list.performScrollToIndex(99)
        text(R.string.music).performClick()
        val background = ui.onNodeWithTag("list", useUnmergedTree = true)
        assertEquals(viewport, background.fetchSemanticsNode().boundsInRoot)
        icon(R.string.close_menu).performClick()
        icon(R.string.settings).performClick()
        list.assertDoesNotExist()
        icon(R.string.back).performClick()
        assertEquals(viewport, viewportBounds())
        assertEquals(viewport.bottom, ui.onNodeWithTag("row-99").fetchSemanticsNode().boundsInRoot.bottom, 0f)
    }

    @Test
    fun shortMenuKeepsLastActionInsideSystemBars() {
        val activity = ui.activity
        ui.runOnUiThread {
            activity.setContent {
                VehicouleTheme {
                    val bars = WindowInsets.safeDrawing.asPaddingValues()
                    // Leave 84 dp below the 72 dp header, enough for one complete menu action.
                    val height = bars.calculateTopPadding() + 156.dp + bars.calculateBottomPadding()
                    Box(Modifier.height(height).testTag("window")) { AndroidShell() }
                }
            }
        }
        text(R.string.music).performClick()
        val last = text(R.string.books).performScrollTo().fetchSemanticsNode()
        val window = ui.onNodeWithTag("window").fetchSemanticsNode().boundsInRoot
        val bottom = ui.runOnIdle {
            checkNotNull(ViewCompat.getRootWindowInsets(activity.window.decorView))
                .getInsets(WindowInsetsCompat.Type.systemBars()).bottom
        }
        assertEquals(last.size.height.toFloat(), last.boundsInRoot.height, 1f)
        assertTrue(last.positionInRoot.y + last.size.height <= window.bottom - bottom + 1f)
        text(R.string.books).performClick()
        text(R.string.music).assertDoesNotExist()
        text(R.string.books).assertExists()
    }

    @Test
    fun closingMenuIgnoresAnotherSelection() {
        text(R.string.music).performClick()
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        try {
            text(R.string.video).performClick()
            ui.mainClock.advanceTimeByFrame()
            text(R.string.music).assertDoesNotExist()
            text(R.string.books).performClick()
        } finally {
            ui.mainClock.autoAdvance = true
        }
        text(R.string.video).assertExists()
        text(R.string.music).assertDoesNotExist()
    }

    @Test
    fun backKeepsItsTouchBoundsAcrossHeaderModes() {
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
        icon(R.string.home).assertIsSelected()
        text(R.string.music).performClick()
        text(R.string.books).performClick()
        icon(R.string.library).performClick()
        val search = ui.activity.getString(R.string.search)
        ui.onNode(hasText(search) or hasContentDescription(search)).performClick()
        val field = ui.onNode(hasSetTextAction()).assertIsFocused()
        assertEquals("", field.fetchSemanticsNode().config[SemanticsProperties.StateDescription])
        field.performTextInput("Dune")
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

    @Test
    fun scrimDismissesUniverseMenuWithoutChangingSelection() {
        text(R.string.music).performClick()
        text(R.string.books).performClick()
        text(R.string.books).performClick()
        text(R.string.video).assertExists()
        icon(R.string.close_menu).performClick()
        text(R.string.video).assertDoesNotExist()
        text(R.string.books).assertExists()
    }

    @Test
    fun narrowHeaderAtLargeFontPreservesNonOverlappingTouchTargets() {
        val activity = ui.activity
        ui.runOnUiThread {
            activity.setContent {
                val base = LocalDensity.current
                CompositionLocalProvider(
                    LocalDensity provides Density(base.density, fontScale = 2f),
                    LocalLayoutDirection provides LayoutDirection.Ltr,
                ) {
                    VehicouleTheme {
                        Box(
                            Modifier.width(320.dp)
                                .consumeWindowInsets(TopAppBarDefaults.windowInsets.only(WindowInsetsSides.Horizontal)),
                        ) {
                            AndroidShell()
                        }
                    }
                }
            }
        }
        val minTouchPx = with(ui.density) { 48.dp.toPx() }
        val maxWidthPx = with(ui.density) { 320.dp.toPx() }
        val fab = text(R.string.music).fetchSemanticsNode().boundsInRoot
        val search = icon(R.string.search).fetchSemanticsNode().boundsInRoot
        val settings = icon(R.string.settings).fetchSemanticsNode().boundsInRoot
        assertTrue("FAB width ${fab.width}px < ${minTouchPx}px", fab.width >= minTouchPx - 1f)
        assertTrue("FAB height ${fab.height}px < ${minTouchPx}px", fab.height >= minTouchPx - 1f)
        assertTrue("Search width ${search.width}px < ${minTouchPx}px", search.width >= minTouchPx - 1f)
        assertTrue("Search height ${search.height}px < ${minTouchPx}px", search.height >= minTouchPx - 1f)
        assertTrue("Settings width ${settings.width}px < ${minTouchPx}px", settings.width >= minTouchPx - 1f)
        assertTrue("Settings height ${settings.height}px < ${minTouchPx}px", settings.height >= minTouchPx - 1f)
        assertTrue("FAB ($fab) overlaps Search ($search)", fab.right <= search.left + 1f)
        assertTrue("Search ($search) overlaps Settings ($settings)", search.right <= settings.left + 1f)
        assertTrue("Settings ($settings) overflows ${maxWidthPx}px", settings.right <= maxWidthPx + 1f)
    }
}
