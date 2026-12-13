package org.vehicoule

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.produceState
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.PlayerTrack
import org.vehicoule.shared.theme.GraphiteColors
import org.vehicoule.shared.theme.VehicouleTheme

internal val LocalArtworkPlayback = staticCompositionLocalOf<PlaybackUi> {
    error("Provide the player playback adapter")
}

@Composable
internal fun PlayerArtwork(track: PlayerTrack, modifier: Modifier, large: Boolean = false) {
    val playback = LocalArtworkPlayback.current
    key(playback, track.id, large) {
        val artwork by produceState<ImageBitmap?>(null) {
            value = playback.artwork(track.id, large)
        }
        val bitmap = artwork
        if (bitmap != null) {
            Image(bitmap, null, modifier, contentScale = ContentScale.Crop)
        } else {
            val colors = if (large) GraphiteColors else VehicouleTheme.colors
            Box(modifier.background(colors.bgTonal), contentAlignment = Alignment.Center) {
                Icon(
                    painterResource(R.drawable.ic_music),
                    null,
                    Modifier.size(if (large) 64.dp else 24.dp),
                    tint = colors.fgSecondary,
                )
            }
        }
    }
}
