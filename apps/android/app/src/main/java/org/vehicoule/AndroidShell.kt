package org.vehicoule

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CornerSize
import androidx.compose.foundation.text.input.clearText
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.FloatingActionButtonDefaults
import androidx.compose.material3.FloatingActionButtonMenu
import androidx.compose.material3.FloatingActionButtonMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SearchBarDefaults
import androidx.compose.material3.SearchBarValue
import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarItem
import androidx.compose.material3.SmallExtendedFloatingActionButton
import androidx.compose.material3.SplitButtonDefaults
import androidx.compose.material3.SplitButtonLayout
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberSearchBarState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.HazeInput
import dev.chrisbanes.haze.HazePerformanceMode
import dev.chrisbanes.haze.HazeProgressive
import dev.chrisbanes.haze.blur.HazeBlurDefaults
import dev.chrisbanes.haze.blur.HazeBlurStyle
import dev.chrisbanes.haze.blur.hazeBlur
import dev.chrisbanes.haze.hazeSource
import dev.chrisbanes.haze.rememberHazeState
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.shared.theme.VehicouleTheme

private enum class Destination(val label: Int, val icon: Int) {
    Home(R.string.home, R.drawable.ic_home),
    Explore(R.string.explore, R.drawable.ic_explore),
    Library(R.string.library, R.drawable.ic_library),
}

private enum class Header { Browse, Universes, Search, Settings }

private val navigationBlur = HazeBlurStyle {
    progressive(HazeProgressive.verticalGradient())
    mask(Brush.verticalGradient(0f to Color.Transparent, 0.5f to Color.Black))
    noiseFactor(0f)
}

@Composable
internal fun AndroidShell(content: @Composable () -> Unit) {
    var universe by rememberSaveable { mutableStateOf(FfiUniverse.MUSIC) }
    var destination by rememberSaveable { mutableStateOf(Destination.Home) }
    var header by rememberSaveable { mutableStateOf(Header.Browse) }
    val menuOpen = header == Header.Universes
    val close = { header = Header.Browse }
    BackHandler(enabled = header != Header.Browse, onBack = close)
    val colors = VehicouleTheme.colors
    val haze = rememberHazeState()

    Surface(color = colors.bgCanvas, contentColor = colors.fgPrimary) {
        Column(
            Modifier.fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)),
        ) {
            ShellHeader(header, universe) { header = it }
            BoxWithConstraints(Modifier.fillMaxSize()) {
                Box(
                    Modifier.fillMaxSize().then(if (menuOpen) Modifier.clearAndSetSemantics {} else Modifier)
                        .hazeSource(haze)
                        .clip(MaterialTheme.shapes.extraLarge.copy(bottomStart = CornerSize(0.dp), bottomEnd = CornerSize(0.dp)))
                        .background(colors.bgSurface),
                    contentAlignment = Alignment.Center,
                ) { content() }
                if (header == Header.Browse || header == Header.Search) {
                    val veil = if (HazeBlurDefaults.isBlurEnabledByDefault()) {
                        Brush.verticalGradient(listOf(Color.Transparent, colors.bgCanvas.copy(alpha = 0.76f)))
                    } else {
                        Brush.verticalGradient(0f to Color.Transparent, 0.33f to colors.bgCanvas)
                    }
                    val inset = ((maxWidth - 64.dp * Destination.entries.size) / 2).coerceIn(0.dp, 48.dp)
                    ShortNavigationBar(
                        modifier = Modifier.align(Alignment.BottomCenter)
                            .hazeBlur(HazeInput.Sources(haze), navigationBlur, HazePerformanceMode.Performance)
                            .background(veil)
                            .padding(start = inset, end = inset, top = 32.dp),
                        containerColor = Color.Transparent,
                    ) {
                        Destination.entries.forEach { item ->
                            ShortNavigationBarItem(
                                selected = item == destination,
                                onClick = {
                                    destination = item
                                    close()
                                },
                                icon = {
                                    Icon(painterResource(item.icon), stringResource(item.label), Modifier.size(28.dp))
                                },
                                label = null,
                            )
                        }
                    }
                }
                if (menuOpen) {
                    Surface(
                        onClick = close,
                        color = colors.bgCanvas.copy(alpha = 0.88f),
                        modifier = Modifier.matchParentSize().clearAndSetSemantics {},
                    ) {}
                }
                // The trigger lives in the header so the native menu can sit below it.
                FloatingActionButtonMenu(
                    expanded = menuOpen,
                    button = {},
                    horizontalAlignment = Alignment.Start,
                    modifier = Modifier.padding(top = 8.dp)
                        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)),
                ) {
                    FfiUniverse.entries.filterNot { it == universe }.forEach { item ->
                        FloatingActionButtonMenuItem(
                            onClick = {
                                if (header == Header.Universes) {
                                    universe = item
                                    close()
                                }
                            },
                            icon = { Icon(painterResource(item.icon), null) },
                            text = { Text(stringResource(item.label)) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ShellHeader(header: Header, universe: FfiUniverse, open: (Header) -> Unit) {
    val colors = VehicouleTheme.colors
    AnimatedContent(
        targetState = header,
        transitionSpec = {
            when {
                targetState == Header.Search ->
                    (fadeIn() + expandHorizontally(expandFrom = Alignment.End)) togetherWith fadeOut()
                initialState == Header.Search ->
                    fadeIn() togetherWith (fadeOut() + shrinkHorizontally(shrinkTowards = Alignment.End))
                else -> EnterTransition.None togetherWith ExitTransition.None
            }
        },
        contentAlignment = Alignment.CenterEnd,
        modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 8.dp),
    ) { page ->
        if (page == Header.Browse) {
            BrowseActions(universe, open)
            return@AnimatedContent
        }
        Row(
            Modifier.fillMaxWidth().heightIn(min = SearchBarDefaults.InputFieldHeight),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            FilledTonalIconButton(
                onClick = { open(Header.Browse) },
                modifier = Modifier.align(Alignment.Top).size(IconButtonDefaults.mediumContainerSize()),
                colors = IconButtonDefaults.filledTonalIconButtonColors(containerColor = colors.bgSurface),
            ) {
                Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back))
            }
            if (page == Header.Search) SearchField()
            else Text(
                stringResource(if (page == Header.Settings) R.string.settings else universe.label),
                style = MaterialTheme.typography.titleLarge,
            )
        }
    }
}

@Composable
private fun BrowseActions(universe: FfiUniverse, open: (Header) -> Unit) {
    val colors = VehicouleTheme.colors
    val height = SplitButtonDefaults.MediumContainerHeight
    val iconSize = ButtonDefaults.iconSizeFor(height)
    val iconGap = ButtonDefaults.iconSpacingFor(height)
    val search = stringResource(R.string.search)
    val searchPadding = SplitButtonDefaults.leadingButtonContentPaddingFor(height)
    val direction = LocalLayoutDirection.current
    val searchMinWidth = iconSize +
        searchPadding.calculateLeftPadding(direction) + searchPadding.calculateRightPadding(direction)
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        // Reserve icon-only Search and square Settings before sizing the universe FAB.
        val fabMaxWidth = (maxWidth - searchMinWidth - SplitButtonDefaults.Spacing - height).coerceAtLeast(0.dp)
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            SmallExtendedFloatingActionButton(
                onClick = { open(Header.Universes) },
                modifier = Modifier.widthIn(max = fabMaxWidth).padding(end = 8.dp),
                containerColor = colors.bgSurface,
                elevation = FloatingActionButtonDefaults.bottomAppBarFabElevation(),
            ) {
                // Weight lets the label take priority over its decorative icon.
                BoxWithConstraints(Modifier.weight(1f, fill = false)) {
                    if (maxWidth >= iconSize + iconGap) {
                        Icon(painterResource(universe.icon), null, Modifier.padding(end = iconGap).size(iconSize))
                    }
                }
                Text(stringResource(universe.label), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            SplitButtonLayout(
                leadingButton = {
                    SplitButtonDefaults.LeadingButton(
                        onClick = { open(Header.Search) },
                        modifier = Modifier.heightIn(min = height),
                        shapes = SplitButtonDefaults.leadingButtonShapesFor(height),
                        contentPadding = searchPadding,
                    ) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(iconGap),
                            itemVerticalAlignment = Alignment.CenterVertically,
                            maxLines = 1,
                        ) {
                            Icon(painterResource(R.drawable.ic_search), search)
                            Text(search, Modifier.clearAndSetSemantics {}, style = ButtonDefaults.textStyleFor(height))
                        }
                    }
                },
                trailingButton = {
                    SplitButtonDefaults.TrailingButton(
                        onClick = { open(Header.Settings) },
                        colors = ButtonDefaults.filledTonalButtonColors(containerColor = colors.bgSurface),
                        shapes = SplitButtonDefaults.trailingButtonShapesFor(height),
                        contentPadding = SplitButtonDefaults.trailingButtonContentPaddingFor(height),
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_settings),
                            stringResource(R.string.settings),
                            Modifier.size(SplitButtonDefaults.trailingButtonIconSizeFor(height)),
                        )
                    }
                },
            )
        }
    }
}

private val FfiUniverse.label get() = when (this) {
    FfiUniverse.MUSIC -> R.string.music
    FfiUniverse.VIDEO -> R.string.video
    FfiUniverse.BOOKS -> R.string.books
}

private val FfiUniverse.icon get() = when (this) {
    FfiUniverse.MUSIC -> R.drawable.ic_music
    FfiUniverse.VIDEO -> R.drawable.ic_video
    FfiUniverse.BOOKS -> R.drawable.ic_books
}

@Composable
private fun SearchField() {
    val query = rememberTextFieldState()
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = remember { FocusRequester() }
    LaunchedEffect(focus) { focus.requestFocus() }
    SearchBarDefaults.InputField(
        textFieldState = query,
        searchBarState = rememberSearchBarState(SearchBarValue.Expanded),
        onSearch = { keyboard?.hide() },
        modifier = Modifier.fillMaxWidth().focusRequester(focus)
            .background(VehicouleTheme.colors.bgSurface, SearchBarDefaults.inputFieldShape),
        placeholder = { Text(stringResource(R.string.search), maxLines = 1, overflow = TextOverflow.Ellipsis) },
        leadingIcon = { Icon(painterResource(R.drawable.ic_search), null) },
        trailingIcon = {
            if (query.text.isNotEmpty()) {
                IconButton(onClick = { query.clearText() }) {
                    Icon(painterResource(R.drawable.ic_clear), stringResource(R.string.clear_search))
                }
            }
        },
    )
}
