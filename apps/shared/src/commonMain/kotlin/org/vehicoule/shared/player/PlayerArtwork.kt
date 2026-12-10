package org.vehicoule.shared.player

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import org.vehicoule.shared.resources.Res
import org.vehicoule.shared.resources.ic_music
import org.vehicoule.shared.shell.Glyph
import org.vehicoule.shared.theme.VehicouleTheme

private data class ArtworkResult(val mediaId: String, val bitmap: ImageBitmap?)

@Composable
internal fun rememberArtwork(playback: PlaybackUi): ImageBitmap? {
    val player by playback.player.collectAsState()
    val id = player.track?.id
    val result by
        produceState<ArtworkResult?>(null, playback, id) {
            value = id?.let { ArtworkResult(it, playback.artwork(it)) }
        }
    return result?.takeIf { it.mediaId == id }?.bitmap
}

@Composable
internal fun PlayerArtwork(
    bitmap: ImageBitmap?,
    shape: Shape,
    modifier: Modifier = Modifier,
    border: BorderStroke? = BorderStroke(1.dp, VehicouleTheme.colors.borderChrome),
    placeholderIconSize: Dp = 24.dp,
) {
    val colors = VehicouleTheme.colors
    Box(
        modifier
            .clip(shape)
            .background(colors.bgTonal)
            .then(if (border != null) Modifier.border(border, shape) else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        if (bitmap == null) {
            CompositionLocalProvider(LocalContentColor provides colors.fgSecondary) {
                Glyph(Res.drawable.ic_music, modifier = Modifier.size(placeholderIconSize))
            }
        } else {
            Image(
                bitmap,
                contentDescription = null,
                Modifier.fillMaxSize(),
                contentScale = ContentScale.Crop,
            )
        }
    }
}

internal fun PlayerUiSnapshot.scopedPosition(state: State<PlayheadUiSnapshot>): PlayheadUiSnapshot {
    val sample = state.value
    return if (sample.loadId == loadId) sample else PlayheadUiSnapshot(loadId = loadId)
}
