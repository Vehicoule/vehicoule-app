package org.vehicoule

import android.app.Application
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.google.common.util.concurrent.MoreExecutors
import java.util.concurrent.Executors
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
        setContent {
            VehicouleTheme {
                AndroidShell {}
            }
        }
    }
}
