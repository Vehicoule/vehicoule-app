package org.vehicoule

import android.widget.Toast
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.SplitButtonDefaults
import androidx.compose.material3.SplitButtonLayout
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import org.vehicoule.shared.player.DownloadResult
import org.vehicoule.shared.player.MusicPlaylist
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.PlaylistResult
import org.vehicoule.shared.player.TrackDownload
import org.vehicoule.shared.theme.VehicouleTheme

@Composable
internal fun PlayerSave(ui: PlaybackUi, trackId: String) {
    key(ui, trackId) {
        val scope = rememberCoroutineScope()
        val context = LocalContext.current
        var toast by remember { mutableStateOf<Toast?>(null) }
        DisposableEffect(Unit) { onDispose { toast?.cancel() } }
        fun feedback(message: Int) {
            if (ui.player.value.track?.id != trackId) return
            toast?.cancel()
            toast = Toast.makeText(context, message, Toast.LENGTH_SHORT).also { it.show() }
        }

        var choices by remember { mutableStateOf<List<MusicPlaylist>>(emptyList()) }
        var editing by remember { mutableStateOf(false) }
        val status by remember { ui.trackDownload(trackId) }.collectAsState(initial = null)
        val downloading = status == TrackDownload.Downloading
        val downloaded = status == TrackDownload.Completed
        val palette = VehicouleTheme.colors
        val colors = ButtonDefaults.filledTonalButtonColors(
            containerColor = palette.bgSurface,
            contentColor = palette.fgPrimary,
        )
        val height = SplitButtonDefaults.MediumContainerHeight
        Box {
            SplitButtonLayout(
                leadingButton = {
                    SplitButtonDefaults.LeadingButton(
                        onClick = {
                            if (!editing) {
                                editing = true
                                scope.launch {
                                    val playlists = ui.musicPlaylists()
                                    when {
                                        playlists == null -> feedback(R.string.player_playlist_failed)
                                        playlists.isEmpty() -> feedback(R.string.player_playlist_empty)
                                        else -> choices = playlists
                                    }
                                    editing = false
                                }
                            }
                        },
                        enabled = !editing,
                        modifier = Modifier.height(height),
                        colors = colors,
                        shapes = SplitButtonDefaults.leadingButtonShapesFor(height),
                        contentPadding = SplitButtonDefaults.leadingButtonContentPaddingFor(height),
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_playlist_add),
                            stringResource(R.string.player_playlist_add),
                            Modifier.size(SplitButtonDefaults.leadingButtonIconSizeFor(height)),
                        )
                    }
                },
                trailingButton = {
                    SplitButtonDefaults.TrailingButton(
                        onClick = {
                            if (!downloading && !downloaded) {
                                scope.launch(start = CoroutineStart.UNDISPATCHED) {
                                    val result = ui.downloadTrack(trackId)
                                    feedback(
                                        when (result) {
                                            DownloadResult.Completed -> R.string.player_download_done
                                            DownloadResult.Busy -> R.string.player_download_busy
                                            DownloadResult.Offline -> R.string.player_download_offline
                                            DownloadResult.Unavailable -> R.string.player_download_unavailable
                                            DownloadResult.Failed -> R.string.player_download_failed
                                        },
                                    )
                                }
                            }
                        },
                        enabled = status != null && !downloading && !downloaded,
                        modifier = Modifier.height(height),
                        colors = colors,
                        shapes = SplitButtonDefaults.trailingButtonShapesFor(height),
                        contentPadding = SplitButtonDefaults.trailingButtonContentPaddingFor(height),
                    ) {
                        val icon = Modifier.size(SplitButtonDefaults.trailingButtonIconSizeFor(height))
                        if (downloading) {
                            CircularProgressIndicator(modifier = icon)
                        } else {
                            Icon(
                                painterResource(if (downloaded) R.drawable.ic_download_done else R.drawable.ic_download),
                                stringResource(if (downloaded) R.string.player_download_done else R.string.player_download),
                                icon,
                            )
                        }
                    }
                },
            )
            if (choices.isNotEmpty()) {
                PlaylistMenu(choices, dismiss = { choices = emptyList() }) { playlist ->
                    choices = emptyList()
                    editing = true
                    scope.launch(start = CoroutineStart.UNDISPATCHED) {
                        feedback(
                            when (ui.addToPlaylist(playlist.id, trackId)) {
                                PlaylistResult.Added -> R.string.player_playlist_added
                                PlaylistResult.AlreadyPresent -> R.string.player_playlist_present
                                PlaylistResult.Failed -> R.string.player_playlist_failed
                            },
                        )
                        editing = false
                    }
                }
            }
        }
    }
}

// DropdownMenu composes all its children eagerly.
private const val PLAYLIST_PAGE_SIZE = 8

@Composable
private fun PlaylistMenu(playlists: List<MusicPlaylist>, dismiss: () -> Unit, select: (MusicPlaylist) -> Unit) {
    var start by remember { mutableIntStateOf(0) }
    DropdownMenu(expanded = true, onDismissRequest = dismiss) {
        if (start > 0) {
            DropdownMenuItem(
                text = { Text(stringResource(R.string.player_playlist_previous)) },
                onClick = { start -= PLAYLIST_PAGE_SIZE },
            )
        }
        val end = minOf(start + PLAYLIST_PAGE_SIZE, playlists.size)
        for (index in start until end) {
            val playlist = playlists[index]
            DropdownMenuItem(
                text = { Text(playlist.title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                onClick = { select(playlist) },
            )
        }
        if (end < playlists.size) {
            DropdownMenuItem(
                text = { Text(stringResource(R.string.player_playlist_next)) },
                onClick = { start = end },
            )
        }
    }
}
