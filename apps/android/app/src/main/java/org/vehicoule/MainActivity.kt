package org.vehicoule

import android.os.Bundle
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
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import org.vehicoule.ffi.VehicouleHost

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme {
                VehicouleBootstrapScreen()
            }
        }
    }
}

private sealed interface HostBootstrapState {
    data class Ready(val host: VehicouleHost, val version: String, val pluginCount: Int) :
        HostBootstrapState

    data class Failed(val detail: String) : HostBootstrapState
}

@Composable
private fun VehicouleBootstrapScreen() {
    val state = remember {
        try {
            val host = VehicouleHost()
            HostBootstrapState.Ready(
                host = host,
                version = host.version(),
                pluginCount = host.pluginCount().toInt(),
            )
        } catch (t: Throwable) {
            HostBootstrapState.Failed(t.message ?: t.javaClass.simpleName)
        }
    }

    DisposableEffect(state) {
        onDispose {
            if (state is HostBootstrapState.Ready) {
                state.host.close()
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
                    when (state) {
                        is HostBootstrapState.Ready -> {
                            Text(
                                text = stringResource(R.string.ffi_status_ready),
                                style = MaterialTheme.typography.bodyLarge,
                            )
                            Text(
                                text = stringResource(R.string.ffi_version_label, state.version),
                                style = MaterialTheme.typography.bodyMedium,
                            )
                            Text(
                                text =
                                    stringResource(
                                        R.string.ffi_active_plugins_label,
                                        state.pluginCount,
                                    ),
                                style = MaterialTheme.typography.bodyMedium,
                            )
                        }

                        is HostBootstrapState.Failed -> {
                            Text(
                                text = stringResource(R.string.ffi_status_error, state.detail),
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
