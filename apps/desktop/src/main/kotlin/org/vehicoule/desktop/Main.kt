package org.vehicoule.desktop

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import dev.nucleusframework.application.Window
import dev.nucleusframework.application.nucleusApplication
import org.vehicoule.shared.theme.VehicouleTheme

fun main(args: Array<String>) {
    nucleusApplication(args) {
        Window(onCloseRequest = ::exitApplication, title = "Vehicoule") {
            VehicouleTheme {
                Surface(
                    modifier = Modifier.fillMaxSize(),
                    color = VehicouleTheme.colors.bgCanvas,
                ) {}
            }
        }
    }
}
