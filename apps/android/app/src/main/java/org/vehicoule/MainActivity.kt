package org.vehicoule

import android.app.Application
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.res.stringResource
import com.google.common.util.concurrent.MoreExecutors
import java.util.concurrent.Executors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.vehicoule.ffi.VehicouleHost
import org.vehicoule.shared.theme.VehicouleTheme

class VehicouleApplication : Application() {
    internal val playbackExecutor = MoreExecutors.listeningDecorator(Executors.newSingleThreadExecutor())

    val host: VehicouleHost by lazy {
        VehicouleHost.open(filesDir.absolutePath, cacheDir.absolutePath)
    }
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val app = application as VehicouleApplication
        setContent {
            val ready by produceState<Boolean?>(null, app) {
                value = withContext(Dispatchers.IO) {
                    try {
                        app.host
                        true
                    } catch (error: Exception) {
                        Log.e("Vehicoule", "Could not open the native host", error)
                        false
                    } catch (error: LinkageError) {
                        Log.e("Vehicoule", "Could not load the native library", error)
                        false
                    }
                }
            }
            VehicouleTheme {
                AndroidShell {
                    when (ready) {
                        null -> CircularProgressIndicator()
                        false -> Text(stringResource(R.string.host_error))
                        true -> Unit
                    }
                }
            }
        }
    }
}
