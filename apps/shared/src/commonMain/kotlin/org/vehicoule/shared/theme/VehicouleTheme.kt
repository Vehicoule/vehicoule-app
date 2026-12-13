package org.vehicoule.shared.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color

enum class VehicouleAppearance {
    System,
    Light,
    Dark,
}

@Immutable
data class VehicouleColors(
    val bgCanvas: Color,
    val bgSurface: Color,
    val bgTonal: Color,
    val bgStrong: Color,
    val fgPrimary: Color,
    val fgSecondary: Color,
    val fgOnStrong: Color,
    val borderChrome: Color,
    val borderSubtle: Color,
    val trackInactive: Color,
    val backdropVeil: Color,
    val row: Color = bgSurface,
)

private val ZincCanvas = Color(0xFFEFEFEF)
private val ZincFgPrimary = Color(0xFF191919)

val ZincColors =
    VehicouleColors(
        bgCanvas = ZincCanvas,
        bgSurface = Color(0xFFFFFFFF),
        bgTonal = Color(0xFFE2E2E2),
        bgStrong = ZincFgPrimary,
        fgPrimary = ZincFgPrimary,
        fgSecondary = Color(0xFF515151),
        fgOnStrong = Color(0xFFFFFFFF),
        borderChrome = ZincFgPrimary.copy(alpha = 0.12f),
        borderSubtle = Color(0xFFDADADA),
        trackInactive = Color(0xFF8C8C8C),
        backdropVeil = ZincCanvas.copy(alpha = 0.68f),
    )

private val GraphiteCanvas = Color(0xFF0D0F14)
private val GraphiteFgPrimary = Color(0xFFF4F6F9)

val GraphiteColors =
    VehicouleColors(
        bgCanvas = GraphiteCanvas,
        bgSurface = Color(0xFF434853),
        row = Color(0xFF292D36),
        bgTonal = Color(0xFF383D47),
        bgStrong = GraphiteFgPrimary,
        fgPrimary = GraphiteFgPrimary,
        fgSecondary = Color(0xFFCCD1DC),
        fgOnStrong = GraphiteCanvas,
        borderChrome = GraphiteFgPrimary.copy(alpha = 0.18f),
        borderSubtle = Color(0xFF464A56),
        trackInactive = Color(0xFF787F91),
        backdropVeil = GraphiteCanvas.copy(alpha = 0.72f),
    )

val ZincColorScheme: ColorScheme =
    lightColorScheme(
        primary = ZincColors.bgStrong,
        onPrimary = ZincColors.fgOnStrong,
        primaryContainer = ZincColors.bgStrong,
        onPrimaryContainer = ZincColors.fgOnStrong,
        inversePrimary = ZincColors.fgOnStrong,
        secondary = ZincColors.fgSecondary,
        onSecondary = ZincColors.fgOnStrong,
        secondaryContainer = ZincColors.bgTonal,
        onSecondaryContainer = ZincColors.fgPrimary,
        tertiary = ZincColors.fgSecondary,
        onTertiary = ZincColors.fgOnStrong,
        tertiaryContainer = ZincColors.bgTonal,
        onTertiaryContainer = ZincColors.fgPrimary,
        background = ZincColors.bgCanvas,
        onBackground = ZincColors.fgPrimary,
        surface = ZincColors.bgCanvas,
        onSurface = ZincColors.fgPrimary,
        surfaceVariant = ZincColors.bgTonal,
        onSurfaceVariant = ZincColors.fgSecondary,
        surfaceTint = Color.Transparent,
        inverseSurface = ZincColors.bgStrong,
        inverseOnSurface = ZincColors.fgOnStrong,
        outline = ZincColors.fgSecondary,
        outlineVariant = ZincColors.borderSubtle,
        scrim = GraphiteCanvas,
        surfaceBright = ZincColors.bgSurface,
        surfaceContainer = ZincColors.bgTonal,
        surfaceContainerHigh = ZincColors.bgTonal,
        surfaceContainerHighest = ZincColors.trackInactive,
        surfaceContainerLow = ZincColors.bgSurface,
        surfaceContainerLowest = ZincColors.bgSurface,
        surfaceDim = ZincColors.bgCanvas,
        primaryFixed = ZincColors.bgStrong,
        primaryFixedDim = ZincColors.fgSecondary,
        onPrimaryFixed = ZincColors.fgOnStrong,
        onPrimaryFixedVariant = ZincColors.fgOnStrong,
        secondaryFixed = ZincColors.bgTonal,
        secondaryFixedDim = ZincColors.bgTonal,
        onSecondaryFixed = ZincColors.fgPrimary,
        onSecondaryFixedVariant = ZincColors.fgSecondary,
        tertiaryFixed = ZincColors.bgTonal,
        tertiaryFixedDim = ZincColors.bgTonal,
        onTertiaryFixed = ZincColors.fgPrimary,
        onTertiaryFixedVariant = ZincColors.fgSecondary,
    )

val GraphiteColorScheme: ColorScheme =
    darkColorScheme(
        primary = GraphiteColors.bgStrong,
        onPrimary = GraphiteColors.fgOnStrong,
        primaryContainer = GraphiteColors.bgStrong,
        onPrimaryContainer = GraphiteColors.fgOnStrong,
        inversePrimary = GraphiteColors.fgOnStrong,
        secondary = GraphiteColors.fgSecondary,
        onSecondary = GraphiteColors.fgOnStrong,
        secondaryContainer = GraphiteColors.bgTonal,
        onSecondaryContainer = GraphiteColors.fgPrimary,
        tertiary = GraphiteColors.fgSecondary,
        onTertiary = GraphiteColors.fgOnStrong,
        tertiaryContainer = GraphiteColors.bgTonal,
        onTertiaryContainer = GraphiteColors.fgPrimary,
        background = GraphiteColors.bgCanvas,
        onBackground = GraphiteColors.fgPrimary,
        surface = GraphiteColors.bgCanvas,
        onSurface = GraphiteColors.fgPrimary,
        surfaceVariant = GraphiteColors.bgTonal,
        onSurfaceVariant = GraphiteColors.fgSecondary,
        surfaceTint = Color.Transparent,
        inverseSurface = GraphiteColors.bgStrong,
        inverseOnSurface = GraphiteColors.fgOnStrong,
        outline = GraphiteColors.fgSecondary,
        outlineVariant = GraphiteColors.borderSubtle,
        scrim = GraphiteCanvas,
        surfaceBright = GraphiteColors.bgTonal,
        surfaceContainer = GraphiteColors.bgTonal,
        surfaceContainerHigh = GraphiteColors.bgTonal,
        surfaceContainerHighest = GraphiteColors.trackInactive,
        surfaceContainerLow = GraphiteColors.bgSurface,
        surfaceContainerLowest = GraphiteColors.bgCanvas,
        surfaceDim = GraphiteColors.bgCanvas,
        primaryFixed = GraphiteColors.bgStrong,
        primaryFixedDim = GraphiteColors.fgSecondary,
        onPrimaryFixed = GraphiteColors.fgOnStrong,
        onPrimaryFixedVariant = GraphiteColors.fgOnStrong,
        secondaryFixed = GraphiteColors.bgTonal,
        secondaryFixedDim = GraphiteColors.bgTonal,
        onSecondaryFixed = GraphiteColors.fgPrimary,
        onSecondaryFixedVariant = GraphiteColors.fgSecondary,
        tertiaryFixed = GraphiteColors.bgTonal,
        tertiaryFixedDim = GraphiteColors.bgTonal,
        onTertiaryFixed = GraphiteColors.fgPrimary,
        onTertiaryFixedVariant = GraphiteColors.fgSecondary,
    )

val LocalVehicouleColors = staticCompositionLocalOf { ZincColors }

object VehicouleTheme {
    val colors: VehicouleColors
        @Composable @ReadOnlyComposable get() = LocalVehicouleColors.current
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun VehicouleTheme(
    appearance: VehicouleAppearance = VehicouleAppearance.System,
    content: @Composable () -> Unit,
) {
    val darkTheme =
        when (appearance) {
            VehicouleAppearance.System -> isSystemInDarkTheme()
            VehicouleAppearance.Light -> false
            VehicouleAppearance.Dark -> true
        }
    val semanticColors = if (darkTheme) GraphiteColors else ZincColors
    val colorScheme = if (darkTheme) GraphiteColorScheme else ZincColorScheme
    CompositionLocalProvider(LocalVehicouleColors provides semanticColors) {
        MaterialExpressiveTheme(
            colorScheme = colorScheme,
            content = content,
        )
    }
}
