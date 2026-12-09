package org.vehicoule

import android.app.Application
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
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
        val app = application as VehicouleApplication
        setContent {
            VehicouleTheme {
                VehicouleBootstrapScreen(app)
            }
        }
    }
}

private sealed interface HostBootstrapState {
    data object Loading : HostBootstrapState

    data class Ready(val version: String, val pluginCount: Int) : HostBootstrapState

    data object Failed : HostBootstrapState
}

@Composable
private fun VehicouleBootstrapScreen(app: VehicouleApplication) {
    val state by produceState<HostBootstrapState>(HostBootstrapState.Loading, app) {
        value = withContext(Dispatchers.IO) {
            try {
                val host = app.host
                HostBootstrapState.Ready(host.version(), host.pluginCount().toInt())
            } catch (error: Exception) {
                Log.e("Vehicoule", "Could not open the native host", error)
                HostBootstrapState.Failed
            } catch (error: LinkageError) {
                Log.e("Vehicoule", "Could not load the native library", error)
                HostBootstrapState.Failed
            }
        }
    }

    Scaffold(modifier = Modifier.fillMaxSize()) { innerPadding ->
        Column(
            modifier = Modifier.fillMaxSize().padding(innerPadding).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Text(
                text = stringResource(R.string.app_name),
                style = MaterialTheme.typography.headlineMedium,
            )
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(20.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = stringResource(R.string.ffi_bridge_title),
                        style = MaterialTheme.typography.titleMedium,
                    )
                    when (val current = state) {
                        HostBootstrapState.Loading -> {
                            Text(text = stringResource(R.string.ffi_status_loading))
                        }

                        is HostBootstrapState.Ready -> {
                            Text(
                                text = stringResource(R.string.ffi_status_ready),
                                style = MaterialTheme.typography.bodyLarge,
                            )
                            Text(
                                text = stringResource(R.string.ffi_version_label, current.version),
                                style = MaterialTheme.typography.bodyMedium,
                            )
                            Text(
                                text =
                                    stringResource(
                                        R.string.ffi_active_plugins_label,
                                        current.pluginCount,
                                    ),
                                style = MaterialTheme.typography.bodyMedium,
                            )
                        }

                        HostBootstrapState.Failed -> {
                            Text(
                                text = stringResource(R.string.ffi_status_error),
                                color = MaterialTheme.colorScheme.error,
                                style = MaterialTheme.typography.bodyMedium,
                            )
                        }
                    }
                }
            }
        }
    }
}
