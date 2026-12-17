package org.vehicoule

import android.graphics.ImageDecoder
import androidx.compose.ui.graphics.asImageBitmap
import java.io.File
import kotlinx.coroutines.asCoroutineDispatcher
import org.vehicoule.shared.player.FfiPlaybackUi
import org.vehicoule.shared.player.PlaybackUi

class VehicouleApplication : PlaybackApplication() {
    // One observer per native host, shared across activity and controller lifetimes.
    internal val playback: PlaybackUi by lazy {
        FfiPlaybackUi(host, commandDispatcher = playbackExecutor.asCoroutineDispatcher(), decodeArtwork = { path ->
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
                decoder.setTargetSampleSize((maxOf(info.size.width, info.size.height) / 256).coerceAtLeast(1))
            }.asImageBitmap()
        })
    }
}
