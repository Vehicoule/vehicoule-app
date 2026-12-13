package org.vehicoule

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ShortNavigationBarDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.theme.VehicouleTheme

@Composable
internal fun MiniPlayer(playback: PlaybackUi) {
    val player = playback.player.collectAsState().value
    val track = player.track ?: return
    val playhead = playback.playhead.collectAsState()
    val colors = VehicouleTheme.colors
    val progressLabel = stringResource(R.string.playback_progress)
    val showPause = player.toggleWillPause

    BoxWithConstraints(
        Modifier.windowInsetsPadding(ShortNavigationBarDefaults.windowInsets.only(WindowInsetsSides.Horizontal)),
    ) {
        val compact = LocalDensity.current.fontScale >= 1.5f && maxWidth < 400.dp
        Row(
            Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, top = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Surface(
                modifier = Modifier.weight(1f),
                shape = MaterialTheme.shapes.large,
                color = colors.bgSurface,
                border = BorderStroke(1.dp, colors.borderChrome),
            ) {
                Row(
                    Modifier.heightIn(min = 68.dp).padding(
                        start = if (compact) 12.dp else 8.dp,
                        end = 6.dp,
                        top = 8.dp,
                        bottom = 8.dp,
                    ),
                    horizontalArrangement = Arrangement.spacedBy(if (compact) 0.dp else 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (!compact) {
                        key(playback, track.id) {
                            val artwork by produceState<ImageBitmap?>(null) {
                                value = playback.artwork(track.id)
                            }
                            val cover = Modifier.size(52.dp).clip(MaterialTheme.shapes.small)
                            val bitmap = artwork
                            if (bitmap != null) {
                                Image(bitmap, null, cover, contentScale = ContentScale.Crop)
                            } else {
                                Icon(
                                    painterResource(R.drawable.ic_music),
                                    null,
                                    cover.background(colors.bgTonal).padding(14.dp),
                                    tint = colors.fgSecondary,
                                )
                            }
                        }
                    }
                    Column(Modifier.weight(1f)) {
                        Text(
                            track.title,
                            style = if (compact) MaterialTheme.typography.titleSmall else MaterialTheme.typography.titleMedium,
                            maxLines = if (compact) 2 else 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        val subtitle = track.artists.joinToString(", ").ifBlank { track.album.orEmpty() }
                        if (subtitle.isNotBlank()) {
                            Text(
                                subtitle,
                                style = MaterialTheme.typography.bodyMedium,
                                color = colors.fgSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    IconToggleButton(
                        checked = player.liked,
                        colors = IconButtonDefaults.iconToggleButtonVibrantColors(),
                        onCheckedChange = { playback.dispatch(PlayerIntent.SetLiked(track.id, it)) },
                    ) {
                        Icon(
                            painterResource(if (player.liked) R.drawable.ic_favorite else R.drawable.ic_favorite_outline),
                            stringResource(R.string.favorite),
                        )
                    }
                }
            }
            Box(contentAlignment = Alignment.Center) {
                CircularProgressIndicator(
                    progress = {
                        val sample = playhead.value
                        val duration = sample.durationMs?.takeIf { it > 0 } ?: track.durationMs
                        // A restored paused track and its saved position both have a null load ID.
                        if (sample.loadId == player.loadId && duration != null && duration > 0) {
                            (sample.positionMs.toFloat() / duration).coerceIn(0f, 1f)
                        } else {
                            0f
                        }
                    },
                    modifier = Modifier.size(68.dp).semantics { contentDescription = progressLabel },
                    color = colors.fgPrimary,
                    trackColor = colors.trackInactive,
                )
                FilledIconButton(
                    onClick = { playback.dispatch(PlayerIntent.TogglePlayback) },
                    modifier = Modifier.size(56.dp),
                    shapes = IconButtonDefaults.shapes(
                        shape = IconButtonDefaults.mediumRoundShape,
                        pressedShape = IconButtonDefaults.mediumPressedShape,
                    ),
                ) {
                    Icon(
                        painterResource(if (showPause) R.drawable.ic_pause else R.drawable.ic_play_arrow),
                        stringResource(if (showPause) R.string.pause else R.string.play),
                        Modifier.size(32.dp),
                    )
                }
            }
        }
    }
}
