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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.player.DockedPlayer
import org.vehicoule.shared.player.LyricsPane
import org.vehicoule.shared.player.MiniPlayer
import org.vehicoule.shared.player.PlayButton
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.PlayerArtwork
import org.vehicoule.shared.player.PlayerPage
import org.vehicoule.shared.player.PlayerSheet
import org.vehicoule.shared.player.TrackTitle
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
                if (rail) ShellRail(destination, ::navigate) { detail = Detail.Settings }
                Column(Modifier.weight(1f).fillMaxHeight()) {
                    if (!rail) {
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 12.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            UniversePicker(compact = false)
                            SettingsButton { detail = Detail.Settings }
                        }
                    }
                    Surface(
                        modifier =
                            Modifier.weight(1f)
                                .fillMaxWidth()
                                .padding(
                                    start = if (rail) 4.dp else 12.dp,
                                    end = if (docked) 0.dp else 12.dp,
                                    top = if (rail) 16.dp else 4.dp,
                                    bottom = if (docked) 16.dp else 4.dp,
                                ),
                        shape = ShellSurfaceShape,
                        color = if (rail) colors.bgSurface else colors.bgCanvas,
                        border = if (rail) BorderStroke(1.dp, colors.borderChrome) else null,
                    ) {
                        when {
                            detail == Detail.Settings ->
                                AppearancePane(appearance, onAppearance, ::back)
                            detail == Detail.TrackInformation ->
                                TrackInformationPane(playback, ::back)
                            showLyrics ->
                                CentralLyrics(playback, onBack = { page = PlayerPage.Artwork })
                            else ->
                                DestinationPane(destination, playback, artwork) {
                                    if (docked) paneExpanded = true else playerOpen = true
                                }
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
                            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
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
                            Modifier.width(if (paneExpanded) 352.dp else 104.dp)
                                .padding(horizontal = 16.dp, vertical = 16.dp)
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
    artwork: ImageBitmap?,
    onOpen: () -> Unit,
) {
    Column(Modifier.fillMaxSize().padding(24.dp)) {
        PaneTitle(stringResource(destination.title))
        if (destination == Destination.Home) {
            val player by playback.player.collectAsState()
            val track = player.track
            if (track != null) {
                Spacer(Modifier.height(32.dp))
                Text(
                    stringResource(Res.string.now_playing),
                    style = MaterialTheme.typography.titleMedium,
                )
                Spacer(Modifier.height(12.dp))
                Surface(
                    onClick = onOpen,
                    modifier = Modifier.widthIn(max = 440.dp),
                    shape = MiniPlayerShape,
                    color = VehicouleTheme.colors.bgSurface,
                    border = BorderStroke(1.dp, VehicouleTheme.colors.borderChrome),
                ) {
                    Row(
                        Modifier.fillMaxWidth().padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        PlayerArtwork(artwork, RoundedCornerShape(8.dp), Modifier.size(52.dp))
                        TrackTitle(track, Modifier.weight(1f), compact = true)
                        PlayButton(player, playback::dispatch, size = 48.dp)
                    }
                }
            } else {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(
                        stringResource(Res.string.no_track),
                        color = VehicouleTheme.colors.fgSecondary,
                    )
                }
            }
        }
    }
}

@Composable
private fun PaneTitle(title: String) {
    Text(title, style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.SemiBold)
}

@Composable
private fun PaneBack(onBack: () -> Unit) {
    IconButton(onClick = onBack) { Glyph(Res.drawable.ic_back, stringResource(Res.string.back)) }
}

@Composable
private fun AppearancePane(
    appearance: VehicouleAppearance,
    onAppearance: (VehicouleAppearance) -> Unit,
    onBack: () -> Unit,
) {
    val colors = VehicouleTheme.colors
    Column(
        Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        PaneBack(onBack)
        PaneTitle(stringResource(Res.string.settings))
        Spacer(Modifier.height(12.dp))
        Text(stringResource(Res.string.appearance), style = MaterialTheme.typography.titleMedium)
        val options = VehicouleAppearance.entries
        SingleChoiceSegmentedButtonRow {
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
                            inactiveContainerColor = colors.bgSurface,
                        ),
                ) {
                    Text(stringResource(label))
                }
            }
        }
    }
}

@Composable
private fun TrackInformationPane(playback: PlaybackUi, onBack: () -> Unit) {
    val player by playback.player.collectAsState()
    Column(
        Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        PaneBack(onBack)
        PaneTitle(stringResource(Res.string.information))
        val track = player.track
        if (track == null) {
            Text(stringResource(Res.string.no_track))
        } else {
            TrackTitle(track)
            track.album?.let { Text(it, color = VehicouleTheme.colors.fgSecondary) }
        }
    }
}

@Composable
private fun CentralLyrics(playback: PlaybackUi, onBack: () -> Unit) {
    val player by playback.player.collectAsState()
    Column(Modifier.fillMaxSize().padding(32.dp)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            PaneBack(onBack)
            PaneTitle(stringResource(Res.string.lyrics))
        }
        player.track?.let {
            TrackTitle(it, Modifier.padding(horizontal = 12.dp, vertical = 12.dp), compact = true)
        }
        LyricsPane(playback, player, Modifier.weight(1f).padding(horizontal = 12.dp))
    }
}
