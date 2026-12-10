package org.vehicoule

import android.app.Application
import android.content.ComponentName
import android.graphics.BitmapFactory
import android.os.Bundle
import android.os.Looper
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asImageBitmap
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.MoreExecutors
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.vehicoule.ffi.VehicouleHost
import org.vehicoule.playback.VehicoulePlaybackService
import org.vehicoule.shared.player.FfiPlaybackUi
import org.vehicoule.shared.shell.VehicouleShell
import org.vehicoule.shared.shell.VehicouleStartup
import org.vehicoule.shared.theme.VehicouleAppearance
import org.vehicoule.shared.theme.VehicouleTheme

class VehicouleApplication : Application() {
    internal val playbackExecutor =
        MoreExecutors.listeningDecorator(Executors.newSingleThreadExecutor())

    val host: VehicouleHost by lazy {
        VehicouleHost.open(filesDir.absolutePath, cacheDir.absolutePath)
    }

    internal val playbackUi: FfiPlaybackUi by lazy {
        FfiPlaybackUi(
            host,
            { path -> BitmapFactory.decodeFile(path)?.asImageBitmap() },
            playbackExecutor.asCoroutineDispatcher(),
        )
    }
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { Content() }
    }

    @Composable
    private fun Content() {
        val app = application as VehicouleApplication
        val preferences = remember { getSharedPreferences("appearance", MODE_PRIVATE) }
        var appearance by remember {
            mutableStateOf(
                VehicouleAppearance.entries.firstOrNull {
                    it.name == preferences.getString("mode", null)
                } ?: VehicouleAppearance.System
            )
        }
        val dark =
            appearance == VehicouleAppearance.Dark ||
                (appearance == VehicouleAppearance.System && isSystemInDarkTheme())
        SideEffect {
            val transparent = android.graphics.Color.TRANSPARENT
            val style = SystemBarStyle.auto(transparent, transparent) { dark }
            enableEdgeToEdge(statusBarStyle = style, navigationBarStyle = style)
        }
        var attempt by remember { mutableIntStateOf(0) }
        val state by
            produceState<Connection>(Connection.Opening, attempt) {
                value = Connection.Opening
                val token =
                    SessionToken(
                        this@MainActivity,
                        ComponentName(this@MainActivity, VehicoulePlaybackService::class.java),
                    )
                val future =
                    MediaController.Builder(app, token)
                        .setApplicationLooper(Looper.getMainLooper())
                        .buildAsync()
                try {
                    suspendCancellableCoroutine { continuation ->
                        future.addListener(
                            {
                                try {
                                    continuation.resume(future.get())
                                } catch (failure: ExecutionException) {
                                    continuation.resumeWithException(failure.cause ?: failure)
                                } catch (failure: Exception) {
                                    continuation.resumeWithException(failure)
                                }
                            },
                            mainExecutor,
                        )
                    }
                    value = Connection.Ready(withContext(Dispatchers.IO) { app.playbackUi })
                    // The controller keeps the service bound while this activity can dispatch UI
                    // intents.
                    awaitCancellation()
                } catch (failure: CancellationException) {
                    throw failure
                } catch (failure: Exception) {
                    Log.e("Vehicoule", "Could not connect to playback", failure)
                    value = Connection.Failed
                } catch (failure: LinkageError) {
                    Log.e("Vehicoule", "Could not load the native playback host", failure)
                    value = Connection.Failed
                } finally {
                    mainExecutor.execute { MediaController.releaseFuture(future) }
                }
            }
        VehicouleTheme(appearance) {
            when (val current = state) {
                Connection.Opening -> VehicouleStartup(failed = false, onRetry = {})
                Connection.Failed -> VehicouleStartup(failed = true, onRetry = { attempt++ })
                is Connection.Ready ->
                    VehicouleShell(
                        current.playback,
                        appearance,
                        onAppearance = {
                            appearance = it
                            preferences.edit().putString("mode", it.name).apply()
                        },
                    )
            }
        }
    }

    private sealed interface Connection {
        data object Opening : Connection

        data object Failed : Connection

        data class Ready(val playback: FfiPlaybackUi) : Connection
    }
}
