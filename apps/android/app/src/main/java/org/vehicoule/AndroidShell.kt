package org.vehicoule

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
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
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Scrim
import androidx.compose.material3.SearchBarDefaults
import androidx.compose.material3.SearchBarValue
import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarDefaults
import androidx.compose.material3.ShortNavigationBarItem
import androidx.compose.material3.SmallExtendedFloatingActionButton
import androidx.compose.material3.SplitButtonDefaults
import androidx.compose.material3.SplitButtonLayout
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberSearchBarState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.theme.VehicouleTheme

private enum class Destination(val label: Int, val icon: Int) {
    Home(R.string.home, R.drawable.ic_home),
    Explore(R.string.explore, R.drawable.ic_explore),
    Library(R.string.library, R.drawable.ic_library),
}

private enum class Header { Browse, Universes, Search, Settings }

@Composable
internal fun AndroidShell(
    playback: PlaybackUi? = null,
    content: @Composable () -> Unit = {
        Box(Modifier.fillMaxSize().background(VehicouleTheme.colors.bgSurface))
    },
) {
    var universe by rememberSaveable { mutableStateOf(FfiUniverse.MUSIC) }
    var destination by rememberSaveable { mutableStateOf(Destination.Home) }
    var header by rememberSaveable { mutableStateOf(Header.Browse) }
    val contentState = rememberSaveableStateHolder()
    val menuOpen = header == Header.Universes
    // Keep the same actions mounted throughout the FAB menu's exit animation.
    var menuUniverse by remember { mutableStateOf(universe) }
    val close = { header = Header.Browse }
    BackHandler(enabled = header != Header.Browse, onBack = close)

    Scaffold(
        topBar = {
            ShellHeader(header, universe) {
                if (it == Header.Universes) menuUniverse = universe
                header = it
            }
        },
        bottomBar = {
            if (header != Header.Settings) {
                // Reserve the browse viewport without placing interactive controls over the scrim.
                Column(
                    Modifier.layout { measurable, constraints ->
                        val bar = measurable.measure(constraints)
                        layout(bar.width, bar.height) {
                            if (!menuOpen) bar.place(0, 0)
                        }
                    },
                ) {
                    if (header != Header.Search && playback != null) {
                        MiniPlayer(playback)
                    }
                    ShellNavigation(destination) {
                        destination = it
                        close()
                    }
                }
            }
        },
    ) { padding ->
        val insets = padding.asInsets()
        val overlayPadding = insets.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top).asPaddingValues()
        Box(Modifier.fillMaxSize().padding(overlayPadding).consumeWindowInsets(padding)) {
            if (header != Header.Settings) {
                Box(
                    Modifier.fillMaxSize()
                        .padding(insets.only(WindowInsetsSides.Bottom).asPaddingValues())
                        .padding(start = 12.dp, end = 12.dp, top = 4.dp)
                        .clip(MaterialTheme.shapes.large)
                        .then(if (menuOpen) Modifier.clearAndSetSemantics {} else Modifier),
                    contentAlignment = Alignment.Center,
                ) { contentState.SaveableStateProvider("content", content) }
            }
            if (menuOpen) {
                Scrim(
                    contentDescription = stringResource(R.string.close_menu),
                    onClick = close,
                    color = VehicouleTheme.colors.bgCanvas.copy(alpha = 0.88f),
                )
            }
            // M3's FAB menu expands upward above its button slot, so the trigger lives in the header.
            FloatingActionButtonMenu(
                modifier = Modifier.padding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom).asPaddingValues()),
                expanded = menuOpen,
                button = {},
                horizontalAlignment = Alignment.Start,
            ) {
                FfiUniverse.entries.filterNot { it == menuUniverse }.forEach { item ->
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

@Composable
private fun ShellNavigation(destination: Destination, select: (Destination) -> Unit) {
    BoxWithConstraints(
        Modifier.windowInsetsPadding(ShortNavigationBarDefaults.windowInsets.only(WindowInsetsSides.Horizontal)),
    ) {
        val inset = ((maxWidth - 64.dp * Destination.entries.size) / 2).coerceIn(0.dp, 48.dp)
        ShortNavigationBar(
            modifier = Modifier.padding(horizontal = inset),
            containerColor = VehicouleTheme.colors.bgCanvas,
        ) {
            Destination.entries.forEach { item ->
                ShortNavigationBarItem(
                    selected = item == destination,
                    onClick = { select(item) },
                    icon = {
                        Icon(painterResource(item.icon), stringResource(item.label), Modifier.size(28.dp))
                    },
                    label = null,
                )
            }
        }
    }
}

@Composable
private fun ShellHeader(header: Header, universe: FfiUniverse, open: (Header) -> Unit) {
    val headerModifier = Modifier.fillMaxWidth()
        .windowInsetsPadding(TopAppBarDefaults.windowInsets)
        .padding(horizontal = 16.dp, vertical = 8.dp)
    if (header == Header.Browse) {
        BrowseHeader(universe, open, headerModifier)
    } else {
        Row(
            modifier = headerModifier,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            FilledTonalIconButton(
                onClick = { open(Header.Browse) },
                modifier = Modifier.align(Alignment.Top).size(IconButtonDefaults.mediumContainerSize()),
                shapes = IconButtonDefaults.shapes(
                    shape = IconButtonDefaults.mediumRoundShape,
                    pressedShape = IconButtonDefaults.mediumPressedShape,
                ),
                colors = IconButtonDefaults.filledTonalIconButtonColors(containerColor = VehicouleTheme.colors.bgSurface),
            ) {
                Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back))
            }
            if (header == Header.Search) SearchField()
            else Text(
                stringResource(if (header == Header.Settings) R.string.settings else universe.label),
                style = MaterialTheme.typography.titleLarge,
            )
        }
    }
}

@Composable
private fun BrowseHeader(universe: FfiUniverse, open: (Header) -> Unit, modifier: Modifier) {
    val colors = VehicouleTheme.colors
    val height = SplitButtonDefaults.MediumContainerHeight
    val searchIconSize = SplitButtonDefaults.leadingButtonIconSizeFor(height)
    val searchIconGap = ButtonDefaults.iconSpacingFor(height)
    val search = stringResource(R.string.search)
    val searchPadding = SplitButtonDefaults.leadingButtonContentPaddingFor(height)
    val trailingPadding = SplitButtonDefaults.trailingButtonContentPaddingFor(height)
    val trailingIconSize = SplitButtonDefaults.trailingButtonIconSizeFor(height)
    val direction = LocalLayoutDirection.current
    fun PaddingValues.horizontal() = calculateLeftPadding(direction) + calculateRightPadding(direction)
    // Reserve icon-only Search and Settings before sizing the universe FAB.
    val splitMinWidth = searchIconSize + searchPadding.horizontal() +
        SplitButtonDefaults.Spacing + trailingIconSize + trailingPadding.horizontal()
    BoxWithConstraints(modifier) {
        val fabMaxWidth = (maxWidth - splitMinWidth).coerceAtLeast(0.dp)
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            SmallExtendedFloatingActionButton(
                onClick = { open(Header.Universes) },
                modifier = Modifier.widthIn(max = fabMaxWidth).padding(end = 8.dp),
                containerColor = colors.bgSurface,
                elevation = FloatingActionButtonDefaults.bottomAppBarFabElevation(),
            ) {
                // Measure the label first so the decorative icon can yield on narrow screens.
                val fabIconSize = 24.dp
                val fabIconGap = 8.dp
                BoxWithConstraints(Modifier.weight(1f, fill = false)) {
                    if (maxWidth >= fabIconSize + fabIconGap) {
                        Icon(painterResource(universe.icon), null, Modifier.padding(end = fabIconGap).size(fabIconSize))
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
                            horizontalArrangement = Arrangement.spacedBy(searchIconGap),
                            itemVerticalAlignment = Alignment.CenterVertically,
                            maxLines = 1,
                        ) {
                            Icon(painterResource(R.drawable.ic_search), search, Modifier.size(searchIconSize))
                            Text(search, Modifier.clearAndSetSemantics {}, style = ButtonDefaults.textStyleFor(height))
                        }
                    }
                },
                trailingButton = {
                    SplitButtonDefaults.TrailingButton(
                        onClick = { open(Header.Settings) },
                        colors = ButtonDefaults.filledTonalButtonColors(containerColor = colors.bgSurface),
                        shapes = SplitButtonDefaults.trailingButtonShapesFor(height),
                        contentPadding = trailingPadding,
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_settings),
                            stringResource(R.string.settings),
                            Modifier.size(trailingIconSize),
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
    val surface = VehicouleTheme.colors.bgSurface
    SearchBarDefaults.InputField(
        textFieldState = query,
        searchBarState = rememberSearchBarState(SearchBarValue.Expanded),
        onSearch = { keyboard?.hide() },
        modifier = Modifier.fillMaxWidth().focusRequester(focus)
            // This standalone field has no suggestions panel to announce.
            .semantics { stateDescription = "" },
        placeholder = { Text(stringResource(R.string.search), maxLines = 1, overflow = TextOverflow.Ellipsis) },
        leadingIcon = { Icon(painterResource(R.drawable.ic_search), null) },
        trailingIcon = {
            if (query.text.isNotEmpty()) {
                IconButton(onClick = { query.clearText() }) {
                    Icon(painterResource(R.drawable.ic_clear), stringResource(R.string.clear_search))
                }
            }
        },
        colors = SearchBarDefaults.inputFieldColors(
            focusedContainerColor = surface,
            unfocusedContainerColor = surface,
        ),
    )
}
