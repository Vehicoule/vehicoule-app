package org.vehicoule

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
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
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.shared.theme.VehicouleTheme

private enum class Destination(val label: Int, val icon: Int) {
    Home(R.string.home, R.drawable.ic_home),
    Explore(R.string.explore, R.drawable.ic_explore),
    Library(R.string.library, R.drawable.ic_library),
}

private enum class Header { Browse, Universes, Search, Settings }

@Composable
internal fun AndroidShell(content: @Composable () -> Unit) {
    var universe by rememberSaveable { mutableStateOf(FfiUniverse.MUSIC) }
    var destination by rememberSaveable { mutableStateOf(Destination.Home) }
    var header by rememberSaveable { mutableStateOf(Header.Browse) }
    val contentState = rememberSaveableStateHolder()
    val menuOpen = header == Header.Universes
    val close = { header = Header.Browse }
    BackHandler(enabled = header != Header.Browse, onBack = close)
    val colors = VehicouleTheme.colors

    Scaffold(
        containerColor = colors.bgCanvas,
        contentColor = colors.fgPrimary,
        topBar = { ShellHeader(header, universe) { header = it } },
        bottomBar = {
            if (header == Header.Browse || header == Header.Search) {
                ShellNavigation(destination) {
                    destination = it
                    close()
                }
            }
        },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding)) {
            if (header != Header.Settings) {
                Box(
                    Modifier.fillMaxSize().then(if (menuOpen) Modifier.clearAndSetSemantics {} else Modifier),
                    contentAlignment = Alignment.Center,
                ) { contentState.SaveableStateProvider("content", content) }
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

@Composable
private fun ShellNavigation(destination: Destination, select: (Destination) -> Unit) {
    BoxWithConstraints(Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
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
    val colors = VehicouleTheme.colors
    Row(
        Modifier.fillMaxWidth()
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
            .padding(horizontal = 16.dp, vertical = 8.dp)
            .heightIn(min = SearchBarDefaults.InputFieldHeight),
        horizontalArrangement = if (header == Header.Browse) Arrangement.SpaceBetween else Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (header == Header.Browse) {
            BrowseActions(universe, open)
        } else {
            FilledTonalIconButton(
                onClick = { open(Header.Browse) },
                modifier = Modifier.align(Alignment.Top).size(IconButtonDefaults.mediumContainerSize()),
                colors = IconButtonDefaults.filledTonalIconButtonColors(containerColor = colors.bgSurface),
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
private fun RowScope.BrowseActions(universe: FfiUniverse, open: (Header) -> Unit) {
    val colors = VehicouleTheme.colors
    val height = SplitButtonDefaults.MediumContainerHeight
    val iconSize = ButtonDefaults.iconSizeFor(height)
    val iconGap = ButtonDefaults.iconSpacingFor(height)
    SmallExtendedFloatingActionButton(
        onClick = { open(Header.Universes) },
        modifier = Modifier.weight(1f, fill = false).padding(end = 8.dp),
        containerColor = colors.bgSurface,
        elevation = FloatingActionButtonDefaults.bottomAppBarFabElevation(),
    ) {
        // Measure the label first so the decorative icon can yield on narrow screens.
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
                contentPadding = SplitButtonDefaults.leadingButtonContentPaddingFor(height),
            ) {
                Icon(painterResource(R.drawable.ic_search), stringResource(R.string.search), Modifier.size(iconSize))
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
