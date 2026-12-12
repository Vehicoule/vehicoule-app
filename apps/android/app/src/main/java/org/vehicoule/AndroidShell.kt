package org.vehicoule

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CornerSize
import androidx.compose.foundation.text.input.clearText
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenuGroup
import androidx.compose.material3.DropdownMenuPopup
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.SearchBarDefaults
import androidx.compose.material3.SearchBarValue
import androidx.compose.material3.SelectableDropdownMenuItem
import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarArrangement
import androidx.compose.material3.ShortNavigationBarItem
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
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.HazeInput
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

private enum class Header { Browse, Search, Settings }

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
    val close = { header = Header.Browse }
    BackHandler(enabled = header != Header.Browse, onBack = close)
    val colors = VehicouleTheme.colors
    val haze = rememberHazeState()

    Surface(color = colors.bgCanvas, contentColor = colors.fgPrimary) {
        Column(
            Modifier.fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)),
        ) {
            Box(
                Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 4.dp)
                    .heightIn(min = SearchBarDefaults.InputFieldHeight),
                contentAlignment = Alignment.CenterStart,
            ) {
                if (header == Header.Settings) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = close) {
                            Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back))
                        }
                        Text(stringResource(R.string.settings), style = MaterialTheme.typography.titleLarge)
                    }
                } else {
                    AnimatedContent(
                        targetState = header == Header.Search,
                        transitionSpec = {
                            if (targetState) {
                                (fadeIn() + expandHorizontally(expandFrom = Alignment.End)) togetherWith fadeOut()
                            } else {
                                fadeIn() togetherWith (fadeOut() + shrinkHorizontally(shrinkTowards = Alignment.End))
                            }
                        },
                        contentAlignment = Alignment.CenterEnd,
                        modifier = Modifier.fillMaxWidth(),
                    ) { searching ->
                        if (searching) {
                            SearchField(close)
                        } else {
                            BrowseActions(universe, { universe = it }, { header = it })
                        }
                    }
                }
            }
            Box(Modifier.fillMaxSize()) {
                Box(
                    Modifier.fillMaxSize().hazeSource(haze)
                        .clip(MaterialTheme.shapes.extraLarge.copy(bottomStart = CornerSize(0.dp), bottomEnd = CornerSize(0.dp)))
                        .background(colors.bgSurface),
                    contentAlignment = Alignment.Center,
                ) { content() }
                if (header != Header.Settings) {
                    val veil = if (HazeBlurDefaults.isBlurEnabledByDefault()) {
                        Brush.verticalGradient(listOf(Color.Transparent, colors.bgCanvas.copy(alpha = 0.76f)))
                    } else {
                        Brush.verticalGradient(0f to Color.Transparent, 0.33f to colors.bgCanvas)
                    }
                    ShortNavigationBar(
                        modifier = Modifier.align(Alignment.BottomCenter)
                            .hazeBlur(HazeInput.Sources(haze), navigationBlur)
                            .background(veil)
                            .padding(top = 32.dp),
                        containerColor = Color.Transparent,
                        arrangement = ShortNavigationBarArrangement.Centered,
                    ) {
                        Destination.entries.forEach { item ->
                            ShortNavigationBarItem(
                                selected = item == destination,
                                onClick = {
                                    destination = item
                                    close()
                                },
                                icon = { Icon(painterResource(item.icon), stringResource(item.label)) },
                                label = null,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun BrowseActions(universe: FfiUniverse, select: (FfiUniverse) -> Unit, open: (Header) -> Unit) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val showLabel = maxWidth >= 196.dp + 136.dp * LocalDensity.current.fontScale
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.weight(1f)) {
                var expanded by remember { mutableStateOf(false) }
                FilledTonalButton(
                    onClick = { expanded = true },
                    shape = ButtonDefaults.squareShape,
                    contentPadding = ButtonDefaults.contentPaddingFor(
                        ButtonDefaults.MinHeight, hasStartIcon = true, hasEndIcon = true,
                    ),
                ) {
                    Icon(painterResource(universe.icon), null, Modifier.size(ButtonDefaults.SmallIconSize))
                    Spacer(Modifier.width(ButtonDefaults.IconSpacing))
                    Text(stringResource(universe.label))
                    Spacer(Modifier.width(ButtonDefaults.IconSpacing))
                    Icon(painterResource(R.drawable.ic_expand), null, Modifier.size(ButtonDefaults.SmallIconSize))
                }
                DropdownMenuPopup(expanded, onDismissRequest = { expanded = false }) {
                    DropdownMenuGroup(
                        shapes = MenuDefaults.groupShapes(),
                        border = BorderStroke(1.dp, VehicouleTheme.colors.borderChrome),
                    ) {
                        FfiUniverse.entries.forEachIndexed { index, item ->
                            SelectableDropdownMenuItem(
                                selected = item == universe,
                                onClick = {
                                    select(item)
                                    expanded = false
                                },
                                shapes = MenuDefaults.itemShape(index, FfiUniverse.entries.size),
                                leadingIcon = { Icon(painterResource(item.icon), null) },
                                text = { Text(stringResource(item.label)) },
                            )
                        }
                    }
                }
            }
            SplitButtonLayout(
                leadingButton = {
                    SplitButtonDefaults.LeadingButton(onClick = { open(Header.Search) }) {
                        val search = stringResource(R.string.search)
                        Icon(
                            painterResource(R.drawable.ic_search),
                            if (showLabel) null else search,
                            Modifier.size(SplitButtonDefaults.LeadingIconSize),
                        )
                        if (showLabel) {
                            Spacer(Modifier.width(ButtonDefaults.IconSpacing))
                            Text(search)
                        }
                    }
                },
                trailingButton = {
                    SplitButtonDefaults.TrailingButton(
                        onClick = { open(Header.Settings) },
                        colors = ButtonDefaults.filledTonalButtonColors(),
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_settings),
                            stringResource(R.string.settings),
                            Modifier.size(SplitButtonDefaults.TrailingIconSize),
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
private fun SearchField(close: () -> Unit) {
    val query = rememberTextFieldState()
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = remember { FocusRequester() }
    LaunchedEffect(focus) { focus.requestFocus() }
    SearchBarDefaults.InputField(
        textFieldState = query,
        searchBarState = rememberSearchBarState(SearchBarValue.Expanded),
        onSearch = { keyboard?.hide() },
        modifier = Modifier.fillMaxWidth().focusRequester(focus)
            .background(VehicouleTheme.colors.bgTonal, SearchBarDefaults.inputFieldShape),
        placeholder = { Text(stringResource(R.string.search)) },
        leadingIcon = {
            IconButton(onClick = close) {
                Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back))
            }
        },
        trailingIcon = {
            if (query.text.isNotEmpty()) {
                IconButton(onClick = { query.clearText() }) {
                    Icon(painterResource(R.drawable.ic_clear), stringResource(R.string.clear_search))
                }
            }
        },
    )
}
