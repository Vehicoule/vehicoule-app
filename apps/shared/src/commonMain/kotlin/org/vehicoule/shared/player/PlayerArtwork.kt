package org.vehicoule.shared.player

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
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
internal fun PlayerArtwork(bitmap: ImageBitmap?, shape: Shape, modifier: Modifier = Modifier) {
    Box(
        modifier.clip(shape).background(VehicouleTheme.colors.bgTonal),
        contentAlignment = Alignment.Center,
    ) {
        if (bitmap == null) {
            Glyph(Res.drawable.ic_music, modifier = Modifier.size(24.dp))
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
