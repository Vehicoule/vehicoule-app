package org.vehicoule

import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import androidx.media3.session.MediaController
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.theme.VehicouleTheme

class MainActivity : ComponentActivity() {
    internal class Connection(val controller: MediaController, val playback: PlaybackUi)

    internal var connection by mutableStateOf<Connection?>(null)
        private set

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            VehicouleTheme {
                AndroidShell(playback = connection?.playback)
            }
        }
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                try {
                    val ui = withContext(Dispatchers.IO) { (application as VehicouleApplication).playback }
                    ui.player.map { it.track != null }.distinctUntilChanged().collectLatest { hasTrack ->
                        if (hasTrack) {
                            maintainPlaybackConnection(
                                onConnected = { connection = Connection(it, ui) },
                                onDisconnected = { connection = null },
                            )
                        }
                    }
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    Log.e("VehicoulePlayback", "Could not connect the mini-player", error)
                }
            }
        }
    }
}
