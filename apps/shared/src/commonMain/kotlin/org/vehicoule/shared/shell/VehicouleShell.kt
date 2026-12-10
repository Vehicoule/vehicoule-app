@file:OptIn(
    androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class,
    androidx.compose.ui.ExperimentalComposeUiApi::class,
)

package org.vehicoule.shared.shell

import androidx.compose.foundation.BorderStroke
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
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.backhandler.BackHandler
import androidx.compose.ui.graphics.ImageBitmap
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
        BoxWithConstraints(
            Modifier.fillMaxSize()
                .windowInsetsPadding(
                    WindowInsets.safeDrawing.only(
                        WindowInsetsSides.Horizontal + WindowInsetsSides.Top
                    )
                )
        ) {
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
            Row(Modifier.fillMaxSize()) {
                if (rail) {
                    ShellRail(
                        destination = destination,
                        settingsSelected = detail == Detail.Settings,
                        onNavigate = ::navigate,
                        onSettings = { detail = Detail.Settings },
                    )
                }
                Column(Modifier.weight(1f).fillMaxHeight()) {
                    if (!rail) {
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 6.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            UniversePicker(compact = false)
                            SettingsButton(selected = detail == Detail.Settings) {
                                detail =
                                    if (detail == Detail.Settings) Detail.None else Detail.Settings
                            }
                        }
                    }
                    Surface(
                        modifier =
                            Modifier.weight(1f)
                                .fillMaxWidth()
                                .padding(
                                    start = if (rail) 4.dp else 0.dp,
                                    end = if (docked) 0.dp else if (rail) 16.dp else 0.dp,
                                    top = if (rail) 12.dp else 0.dp,
                                    bottom = if (docked) 12.dp else if (rail) 8.dp else 0.dp,
                                ),
                        shape = ShellSurfaceShape,
                        color = if (rail) colors.bgSurface else colors.bgCanvas,
                        border = if (rail) BorderStroke(1.dp, colors.borderChrome) else null,
                    ) {
                        when {
                            detail == Detail.Settings ->
                                AppearancePane(appearance, onAppearance, ::back, compact = !rail)
                            detail == Detail.TrackInformation ->
                                TrackInformationPane(playback, artwork, ::back, compact = !rail)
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
                                    onSurface = rail,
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
                                .padding(
                                    start = if (rail) 4.dp else 16.dp,
                                    end = 16.dp,
                                    top = 6.dp,
                                    bottom = if (rail) 12.dp else 6.dp,
                                ),
                        )
                    }
                    if (!rail) {
                        ShellBottomNavigation(destination, ::navigate)
                    } else if (!docked) {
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
    Surface(Modifier.fillMaxSize(), color = VehicouleTheme.colors.bgCanvas) {
        Box(
            Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing),
            contentAlignment = Alignment.Center,
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(stringResource(if (failed) Res.string.host_error else Res.string.loading_host))
                if (failed) Button(onClick = onRetry) { Text(stringResource(Res.string.retry)) }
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
    onOpen: () -> Unit,
) {
    val colors = VehicouleTheme.colors
    val horizontalPadding = if (onSurface) 28.dp else 16.dp
    val topPadding = if (onSurface) 24.dp else 8.dp
    Column(
        Modifier.fillMaxSize()
            .padding(horizontal = horizontalPadding)
            .padding(top = topPadding, bottom = 12.dp)
    ) {
        PaneTitle(stringResource(destination.title), compact = !onSurface)
        if (destination == Destination.Home) {
            val player by playback.player.collectAsState()
            val queue by playback.queue.collectAsState()
            val track = player.track
            if (track != null && queue.entries.isNotEmpty()) {
                Spacer(Modifier.height(20.dp))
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
                    idleContainerColor =
                        if (onSurface) colors.bgTonal.copy(alpha = 0.38f) else colors.bgSurface,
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
        modifier = Modifier.size(44.dp),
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
) {
    val colors = VehicouleTheme.colors
    val pad = if (compact) 16.dp else 28.dp
    Column(
        Modifier.fillMaxSize().padding(horizontal = pad, vertical = if (compact) 12.dp else 24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            PaneBack(onBack)
            PaneTitle(stringResource(Res.string.settings), compact = compact)
        }
        Column(
            Modifier.widthIn(max = 480.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                stringResource(Res.string.appearance),
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.SemiBold,
                color = colors.fgSecondary,
            )
            val options = VehicouleAppearance.entries
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                for ((index, option) in options.withIndex()) {
                    val label =
                        when (option) {
                            VehicouleAppearance.System -> Res.string.appearance_system
                            VehicouleAppearance.Light -> Res.string.appearance_light
                            VehicouleAppearance.Dark -> Res.string.appearance_dark
                        }
                    SegmentedButton(
                        selected = option == appearance,
                        onClick = { onAppearance(option) },
                        shape = SegmentedButtonDefaults.itemShape(index, options.size),
                        colors =
                            SegmentedButtonDefaults.colors(
                                activeContainerColor = colors.bgStrong,
                                activeContentColor = colors.fgOnStrong,
                                inactiveContainerColor =
                                    if (compact) colors.bgSurface else colors.bgCanvas,
                                inactiveContentColor = colors.fgPrimary,
                                activeBorderColor = colors.bgStrong,
                                inactiveBorderColor = colors.borderChrome,
                            ),
                    ) {
                        Text(
                            stringResource(label),
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight =
                                if (option == appearance) FontWeight.SemiBold else FontWeight.Medium,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun TrackInformationPane(
    playback: PlaybackUi,
    artwork: ImageBitmap?,
    onBack: () -> Unit,
    compact: Boolean,
) {
    val player by playback.player.collectAsState()
    val colors = VehicouleTheme.colors
    val pad = if (compact) 16.dp else 28.dp
    Column(
        Modifier.fillMaxSize().padding(horizontal = pad, vertical = if (compact) 12.dp else 24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            PaneBack(onBack)
            PaneTitle(stringResource(Res.string.information), compact = compact)
        }
        val track = player.track
        if (track == null) {
            PlayerMessage(Res.string.no_track, Modifier.weight(1f), icon = Res.drawable.ic_music)
        } else {
            Row(
                Modifier.widthIn(max = 560.dp),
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
