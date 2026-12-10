@file:OptIn(
    androidx.compose.material3.ExperimentalMaterial3Api::class,
    androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class,
    androidx.compose.ui.ExperimentalComposeUiApi::class,
)

package org.vehicoule.shared.shell

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ButtonGroup
import androidx.compose.material3.ButtonGroupDefaults
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MediumFlexibleTopAppBar
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.ToggleButton
import androidx.compose.material3.ToggleButtonDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.backhandler.BackHandler
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.player.DockedPlayer
import org.vehicoule.shared.player.LyricsPane
import org.vehicoule.shared.player.MiniPlayer
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.PlayerArtwork
import org.vehicoule.shared.player.PlayerMessage
import org.vehicoule.shared.player.PlayerPage
import org.vehicoule.shared.player.PlayerSheet
import org.vehicoule.shared.player.QueueList
import org.vehicoule.shared.player.TrackTitle
import org.vehicoule.shared.player.TrackTitleSize
import org.vehicoule.shared.player.formatPlaybackTime
import org.vehicoule.shared.player.rememberArtwork
import org.vehicoule.shared.resources.*
import org.vehicoule.shared.theme.VehicouleAppearance
import org.vehicoule.shared.theme.VehicouleTheme

/** Navigation actions dispatched by platform shortcuts while the shell is visible. */
enum class ShellAction {
    Explore,
    Settings,
    TrackInformation,
    Back,
}

private enum class Detail {
    None,
    Settings,
    TrackInformation,
}

@Composable
fun VehicouleShell(
    playback: PlaybackUi,
    appearance: VehicouleAppearance,
    onAppearance: (VehicouleAppearance) -> Unit,
    actions: Flow<ShellAction> = emptyFlow(),
) {
    var destination by rememberSaveable { mutableStateOf(Destination.Home) }
    var detail by rememberSaveable { mutableStateOf(Detail.None) }
    var page by rememberSaveable { mutableStateOf(PlayerPage.Artwork) }
    var playerOpen by rememberSaveable { mutableStateOf(false) }
    var paneExpanded by rememberSaveable { mutableStateOf(true) }
    val colors = VehicouleTheme.colors
    val artwork = rememberArtwork(playback)
    val queueState = rememberLazyListState()
    val homeQueueState = rememberLazyListState()

    Surface(Modifier.fillMaxSize(), color = colors.bgCanvas, contentColor = colors.fgPrimary) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val rail = maxWidth >= 600.dp
            val docked = maxWidth >= 1080.dp
            val sheetVisible = !docked && (playerOpen || page != PlayerPage.Artwork)
            val showLyrics = docked && page == PlayerPage.Lyrics
            fun back() {
                when {
                    !docked && (playerOpen || page != PlayerPage.Artwork) -> {
                        playerOpen = false
                        page = PlayerPage.Artwork
                    }
                    detail != Detail.None -> detail = Detail.None
                    page != PlayerPage.Artwork -> page = PlayerPage.Artwork
                    destination != Destination.Home -> destination = Destination.Home
                }
            }
            fun navigate(target: Destination) {
                detail = Detail.None
                if (docked && page == PlayerPage.Lyrics) page = PlayerPage.Artwork
                destination = target
            }
            BackHandler(
                enabled =
                    !sheetVisible &&
                        (detail != Detail.None ||
                            page != PlayerPage.Artwork ||
                            destination != Destination.Home)
            ) {
                back()
            }
            LaunchedEffect(actions, docked) {
                actions.collect { action ->
                    when (action) {
                        ShellAction.Back -> back()
                        ShellAction.Explore -> navigate(Destination.Explore)
                        ShellAction.Settings -> detail = Detail.Settings
                        ShellAction.TrackInformation -> detail = Detail.TrackInformation
                    }
                }
            }
            if (!rail) {
                val appBarColors =
                    TopAppBarDefaults.topAppBarColors(
                        containerColor = colors.bgCanvas,
                        scrolledContainerColor = colors.bgCanvas,
                        navigationIconContentColor = colors.fgPrimary,
                        titleContentColor = colors.fgPrimary,
                        actionIconContentColor = colors.fgSecondary,
                    )
                if (detail == Detail.None) {
                    val scrollBehavior = TopAppBarDefaults.exitUntilCollapsedScrollBehavior()
                    Scaffold(
                        modifier =
                            Modifier.fillMaxSize().nestedScroll(scrollBehavior.nestedScrollConnection),
                        containerColor = colors.bgCanvas,
                        contentColor = colors.fgPrimary,
                        contentWindowInsets = WindowInsets.safeDrawing,
                        topBar = {
                            MediumFlexibleTopAppBar(
                                title = {
                                    Text(
                                        stringResource(destination.title),
                                        fontWeight = FontWeight.Bold,
                                    )
                                },
                                actions = {
                                    UniversePicker(compact = false)
                                    Spacer(Modifier.width(4.dp))
                                    SettingsButton(selected = false) { detail = Detail.Settings }
                                },
                                colors = appBarColors,
                                scrollBehavior = scrollBehavior,
                            )
                        },
                        bottomBar = {
                            Column(Modifier.fillMaxWidth()) {
                                MiniPlayer(
                                    playback = playback,
                                    artwork = artwork,
                                    onOpen = {
                                        if (playback.player.value.track == null) {
                                            page = PlayerPage.Queue
                                        }
                                        playerOpen = true
                                    },
                                    modifier =
                                        Modifier.fillMaxWidth()
                                            .padding(horizontal = 12.dp, vertical = 4.dp),
                                )
                                ShellBottomNavigation(destination, ::navigate)
                            }
                        },
                    ) { innerPadding ->
                        DestinationPane(
                            destination = destination,
                            playback = playback,
                            queueState = homeQueueState,
                            onSurface = false,
                            showTitle = false,
                            onOpen = { playerOpen = true },
                            modifier = Modifier.fillMaxSize().padding(innerPadding),
                        )
                    }
                } else {
                    Scaffold(
                        modifier = Modifier.fillMaxSize(),
                        containerColor = colors.bgCanvas,
                        contentColor = colors.fgPrimary,
                        contentWindowInsets = WindowInsets.safeDrawing,
                        topBar = {
                            TopAppBar(
                                title = {
                                    Text(
                                        stringResource(
                                            if (detail == Detail.Settings) Res.string.settings
                                            else Res.string.information
                                        ),
                                        fontWeight = FontWeight.SemiBold,
                                    )
                                },
                                navigationIcon = { PaneBack(::back) },
                                colors = appBarColors,
                            )
                        },
                    ) { innerPadding ->
                        val contentModifier = Modifier.fillMaxSize().padding(innerPadding)
                        when (detail) {
                            Detail.Settings ->
                                AppearancePane(
                                    appearance = appearance,
                                    onAppearance = onAppearance,
                                    onBack = ::back,
                                    compact = true,
                                    showHeader = false,
                                    modifier = contentModifier,
                                )
                            Detail.TrackInformation ->
                                TrackInformationPane(
                                    playback = playback,
                                    artwork = artwork,
                                    onBack = ::back,
                                    compact = true,
                                    showHeader = false,
                                    modifier = contentModifier,
                                )
                            Detail.None -> Unit
                        }
                    }
                }
            } else {
                Row(
                    Modifier.fillMaxSize()
                        .windowInsetsPadding(
                            WindowInsets.safeDrawing.only(
                                WindowInsetsSides.Horizontal + WindowInsetsSides.Top
                            )
                        )
                ) {
                    ShellRail(
                        destination = destination,
                        settingsSelected = detail == Detail.Settings,
                        onNavigate = ::navigate,
                        onSettings = { detail = Detail.Settings },
                    )
                    Column(Modifier.weight(1f).fillMaxHeight()) {
                        Surface(
                            modifier =
                                Modifier.weight(1f)
                                    .fillMaxWidth()
                                    .padding(
                                        start = 4.dp,
                                        end = if (docked) 0.dp else 16.dp,
                                        top = 12.dp,
                                        bottom = if (docked) 12.dp else 8.dp,
                                    ),
                            shape = ShellSurfaceShape,
                            color = colors.bgSurface,
                            border = BorderStroke(1.dp, colors.borderChrome),
                        ) {
                            when {
                                detail == Detail.Settings ->
                                    AppearancePane(
                                        appearance = appearance,
                                        onAppearance = onAppearance,
                                        onBack = ::back,
                                        compact = false,
                                        showHeader = true,
                                    )
                                detail == Detail.TrackInformation ->
                                    TrackInformationPane(
                                        playback = playback,
                                        artwork = artwork,
                                        onBack = ::back,
                                        compact = false,
                                        showHeader = true,
                                    )
                                showLyrics ->
                                    CentralLyrics(
                                        playback,
                                        artwork,
                                        onBack = { page = PlayerPage.Artwork },
                                    )
                                else ->
                                    DestinationPane(
                                        destination = destination,
                                        playback = playback,
                                        queueState = homeQueueState,
                                        onSurface = true,
                                        showTitle = true,
                                        onOpen = {
                                            if (docked) paneExpanded = true else playerOpen = true
                                        },
                                    )
                            }
                        }
                        if (!docked) {
                            MiniPlayer(
                                playback,
                                artwork,
                                onOpen = {
                                    if (playback.player.value.track == null) page = PlayerPage.Queue
                                    playerOpen = true
                                },
                                Modifier.fillMaxWidth()
                                    .padding(start = 4.dp, end = 16.dp, top = 4.dp, bottom = 12.dp),
                            )
                            Spacer(
                                Modifier.windowInsetsPadding(
                                    WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)
                                )
                            )
                        }
                    }
                    if (docked) {
                        DockedPlayer(
                            playback,
                            artwork,
                            queueState,
                            paneExpanded,
                            page == PlayerPage.Queue,
                            showLyrics,
                            onExpand = { paneExpanded = !paneExpanded },
                            onQueue = {
                                page =
                                    if (page == PlayerPage.Queue) PlayerPage.Artwork
                                    else PlayerPage.Queue
                            },
                            onLyrics = {
                                detail = Detail.None
                                page = if (showLyrics) PlayerPage.Artwork else PlayerPage.Lyrics
                            },
                            modifier =
                                Modifier.width(if (paneExpanded) 332.dp else 84.dp)
                                    .padding(
                                        start = if (paneExpanded) 16.dp else 12.dp,
                                        end = if (paneExpanded) 20.dp else 12.dp,
                                        top = 12.dp,
                                        bottom = 16.dp,
                                    )
                                    .windowInsetsPadding(
                                        WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)
                                    ),
                        )
                    }
                }
            }
            if (sheetVisible) {
                PlayerSheet(
                    playback,
                    artwork,
                    queueState,
                    page,
                    onPage = { page = it },
                    onDismiss = ::back,
                )
            }
        }
    }
}

@Composable
fun VehicouleStartup(failed: Boolean, onRetry: () -> Unit) {
    val colors = VehicouleTheme.colors
    Surface(Modifier.fillMaxSize(), color = colors.bgCanvas, contentColor = colors.fgPrimary) {
        Box(
            Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing),
            contentAlignment = Alignment.Center,
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                if (!failed) {
                    LoadingIndicator(color = colors.fgPrimary)
                }
                Text(
                    stringResource(if (failed) Res.string.host_error else Res.string.loading_host),
                    color = colors.fgSecondary,
                )
                if (failed) {
                    Button(onClick = onRetry, shapes = ButtonDefaults.shapes()) {
                        Text(stringResource(Res.string.retry))
                    }
                }
            }
        }
    }
}

@Composable
private fun DestinationPane(
    destination: Destination,
    playback: PlaybackUi,
    queueState: androidx.compose.foundation.lazy.LazyListState,
    onSurface: Boolean,
    showTitle: Boolean,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier.fillMaxSize(),
) {
    val colors = VehicouleTheme.colors
    val horizontalPadding = if (onSurface) 28.dp else 16.dp
    val topPadding = if (onSurface) 24.dp else 4.dp
    Column(
        modifier
            .padding(horizontal = horizontalPadding)
            .padding(top = topPadding, bottom = 12.dp)
    ) {
        if (showTitle) {
            PaneTitle(stringResource(destination.title), compact = !onSurface)
        }
        if (destination == Destination.Home) {
            val player by playback.player.collectAsState()
            val queue by playback.queue.collectAsState()
            val track = player.track
            if (track != null && queue.entries.isNotEmpty()) {
                if (showTitle) Spacer(Modifier.height(20.dp))
                Text(
                    stringResource(Res.string.queue),
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.fgSecondary,
                    modifier = Modifier.padding(bottom = 8.dp),
                )
                QueueList(
                    playback = playback,
                    listState = queueState,
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                    idleContainerColor = if (onSurface) Color.Transparent else colors.bgSurface,
                    onCurrentClick = onOpen,
                )
            } else if (track == null) {
                PlayerMessage(
                    Res.string.no_track,
                    Modifier.weight(1f),
                    icon = Res.drawable.ic_music,
                )
            }
        }
    }
}

@Composable
private fun PaneTitle(title: String, compact: Boolean = false) {
    val base =
        if (compact) MaterialTheme.typography.headlineMedium
        else MaterialTheme.typography.headlineLarge
    Text(
        title,
        style = base.copy(letterSpacing = (-0.4).sp),
        fontWeight = FontWeight.Bold,
    )
}

@Composable
private fun PaneBack(onBack: () -> Unit) {
    IconButton(
        onClick = onBack,
        shapes = IconButtonDefaults.shapes(),
        modifier = Modifier.size(48.dp),
    ) {
        Glyph(Res.drawable.ic_back, stringResource(Res.string.back), Modifier.size(22.dp))
    }
}

@Composable
private fun AppearancePane(
    appearance: VehicouleAppearance,
    onAppearance: (VehicouleAppearance) -> Unit,
    onBack: () -> Unit,
    compact: Boolean,
    showHeader: Boolean,
    modifier: Modifier = Modifier.fillMaxSize(),
) {
    val colors = VehicouleTheme.colors
    val pad = if (compact) 16.dp else 28.dp
    Column(
        modifier.padding(horizontal = pad, vertical = if (compact) 12.dp else 24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        if (showHeader) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                PaneBack(onBack)
                PaneTitle(stringResource(Res.string.settings), compact = compact)
            }
        }
        val section: @Composable () -> Unit = {
            Column(
                Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(
                    stringResource(Res.string.appearance),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.fgSecondary,
                )
                val options = VehicouleAppearance.entries
                val labels =
                    options.map { option ->
                        stringResource(
                            when (option) {
                                VehicouleAppearance.System -> Res.string.appearance_system
                                VehicouleAppearance.Light -> Res.string.appearance_light
                                VehicouleAppearance.Dark -> Res.string.appearance_dark
                            }
                        )
                    }
                val leadingShapes = ButtonGroupDefaults.connectedLeadingButtonShapes()
                val middleShapes = ButtonGroupDefaults.connectedMiddleButtonShapes()
                val trailingShapes = ButtonGroupDefaults.connectedTrailingButtonShapes()
                ButtonGroup(
                    overflowIndicator = { menuState ->
                        ButtonGroupDefaults.OverflowIndicator(menuState = menuState)
                    },
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement =
                        Arrangement.spacedBy(ButtonGroupDefaults.ConnectedSpaceBetween),
                ) {
                    options.forEachIndexed { index, option ->
                        val isSelected = option == appearance
                        val label = labels[index]
                        val shapes =
                            when (index) {
                                0 -> leadingShapes
                                options.lastIndex -> trailingShapes
                                else -> middleShapes
                            }
                        customItem(
                            buttonGroupContent = {
                                val interaction = remember { MutableInteractionSource() }
                                ToggleButton(
                                    checked = isSelected,
                                    onCheckedChange = { onAppearance(option) },
                                    interactionSource = interaction,
                                    shapes = shapes,
                                    colors =
                                        ToggleButtonDefaults.colors(
                                            containerColor = colors.bgCanvas,
                                            contentColor = colors.fgPrimary,
                                            checkedContainerColor = colors.bgStrong,
                                            checkedContentColor = colors.fgOnStrong,
                                        ),
                                    modifier =
                                        Modifier.weight(1f)
                                            .animateWidth(interaction)
                                            .semantics {
                                                role = Role.RadioButton
                                                selected = isSelected
                                            },
                                ) {
                                    Text(
                                        label,
                                        style = MaterialTheme.typography.labelLarge,
                                        fontWeight =
                                            if (isSelected) FontWeight.SemiBold
                                            else FontWeight.Medium,
                                        maxLines = 1,
                                    )
                                }
                            },
                            menuContent = { state ->
                                DropdownMenuItem(
                                    text = { Text(label) },
                                    onClick = {
                                        onAppearance(option)
                                        state.dismiss()
                                    },
                                )
                            },
                        )
                    }
                }
            }
        }
        if (compact) {
            Surface(
                modifier = Modifier.fillMaxWidth().widthIn(max = 520.dp),
                shape = MaterialTheme.shapes.extraLarge,
                color = colors.bgSurface,
                border = BorderStroke(1.dp, colors.borderChrome),
            ) {
                Box(Modifier.padding(16.dp)) { section() }
            }
        } else {
            Box(Modifier.widthIn(max = 480.dp)) { section() }
        }
    }
}

@Composable
private fun TrackInformationPane(
    playback: PlaybackUi,
    artwork: ImageBitmap?,
    onBack: () -> Unit,
    compact: Boolean,
    showHeader: Boolean,
    modifier: Modifier = Modifier.fillMaxSize(),
) {
    val player by playback.player.collectAsState()
    val colors = VehicouleTheme.colors
    val pad = if (compact) 16.dp else 28.dp
    Column(
        modifier.padding(horizontal = pad, vertical = if (compact) 12.dp else 24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        if (showHeader) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                PaneBack(onBack)
                PaneTitle(stringResource(Res.string.information), compact = compact)
            }
        }
        val track = player.track
        if (track == null) {
            PlayerMessage(Res.string.no_track, Modifier.weight(1f), icon = Res.drawable.ic_music)
        } else {
            val details: @Composable () -> Unit = {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    PlayerArtwork(artwork, RoundedCornerShape(14.dp), Modifier.size(84.dp))
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        TrackTitle(track, size = TrackTitleSize.Docked)
                        track.album?.let {
                            Text(
                                it,
                                style = MaterialTheme.typography.bodyMedium,
                                color = colors.fgSecondary,
                            )
                        }
                        track.durationMs?.let { duration ->
                            Text(
                                formatPlaybackTime(duration),
                                style =
                                    MaterialTheme.typography.labelMedium.merge(
                                        TextStyle(fontFeatureSettings = "tnum")
                                    ),
                                color = colors.fgSecondary,
                            )
                        }
                    }
                }
            }
            if (compact) {
                Surface(
                    modifier = Modifier.fillMaxWidth().widthIn(max = 560.dp),
                    shape = MaterialTheme.shapes.extraLarge,
                    color = colors.bgSurface,
                    border = BorderStroke(1.dp, colors.borderChrome),
                ) {
                    Box(Modifier.padding(16.dp)) { details() }
                }
            } else {
                Box(Modifier.widthIn(max = 560.dp)) { details() }
            }
        }
    }
}

@Composable
private fun CentralLyrics(
    playback: PlaybackUi,
    artwork: ImageBitmap?,
    onBack: () -> Unit,
) {
    val player by playback.player.collectAsState()
    Column(Modifier.fillMaxSize().padding(horizontal = 28.dp, vertical = 24.dp)) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            PaneBack(onBack)
            val track = player.track
            if (track != null) {
                PlayerArtwork(
                    artwork,
                    RoundedCornerShape(8.dp),
                    Modifier.size(40.dp),
                    placeholderIconSize = 18.dp,
                )
                TrackTitle(track, Modifier.weight(1f), size = TrackTitleSize.Compact)
            } else {
                PaneTitle(stringResource(Res.string.lyrics))
            }
        }
        Spacer(Modifier.height(16.dp))
        Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
            LyricsPane(playback, player, Modifier.widthIn(max = 680.dp).fillMaxHeight())
        }
    }
}
