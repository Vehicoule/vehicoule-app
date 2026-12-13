package org.vehicoule.shared.theme

import androidx.compose.ui.graphics.Color
import kotlin.math.pow
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class VehicouleThemeTest {
    @Test
    fun zincTokensAndMaterialSlotsMatchDesignSpec() {
        assertEquals(Color(0xFFEFEFEF), ZincColors.bgCanvas)
        assertEquals(Color(0xFFFFFFFF), ZincColors.bgSurface)
        assertEquals(Color(0xFFE2E2E2), ZincColors.bgTonal)
        assertEquals(Color(0xFF191919), ZincColors.bgStrong)
        assertEquals(Color(0xFF191919), ZincColors.fgPrimary)
        assertEquals(Color(0xFF515151), ZincColors.fgSecondary)
        assertEquals(Color(0xFFFFFFFF), ZincColors.fgOnStrong)
        assertEquals(Color(0xFF191919).copy(alpha = 0.12f), ZincColors.borderChrome)
        assertEquals(Color(0xFFDADADA), ZincColors.borderSubtle)
        assertEquals(Color(0xFF8C8C8C), ZincColors.trackInactive)
        assertEquals(Color(0xFFEFEFEF).copy(alpha = 0.68f), ZincColors.backdropVeil)

        assertEquals(ZincColors.bgCanvas, ZincColorScheme.surface)
        assertEquals(ZincColors.bgSurface, ZincColorScheme.surfaceContainerLowest)
        assertEquals(ZincColors.bgTonal, ZincColorScheme.surfaceContainer)
        assertEquals(ZincColors.bgTonal, ZincColorScheme.surfaceContainerHigh)
        assertEquals(ZincColors.bgTonal, ZincColorScheme.secondaryContainer)
        assertEquals(ZincColors.bgStrong, ZincColorScheme.primary)
        assertEquals(ZincColors.bgStrong, ZincColorScheme.primaryContainer)
        assertEquals(ZincColors.fgPrimary, ZincColorScheme.onSurface)
        assertEquals(ZincColors.fgSecondary, ZincColorScheme.onSurfaceVariant)
        assertEquals(ZincColors.fgOnStrong, ZincColorScheme.onPrimary)
        assertEquals(ZincColors.fgOnStrong, ZincColorScheme.onPrimaryContainer)
        assertEquals(ZincColors.borderSubtle, ZincColorScheme.outlineVariant)
        assertEquals(ZincColors.trackInactive, ZincColorScheme.surfaceContainerHighest)
        assertEquals(Color.Transparent, ZincColorScheme.surfaceTint)
    }

    @Test
    fun graphiteTokensAndMaterialSlotsMatchDesignSpec() {
        assertEquals(Color(0xFF0D0F14), GraphiteColors.bgCanvas)
        assertEquals(Color(0xFF434853), GraphiteColors.bgSurface)
        assertEquals(Color(0xFF292D36), GraphiteColors.row)
        assertEquals(Color(0xFF383D47), GraphiteColors.bgTonal)
        assertEquals(Color(0xFFF4F6F9), GraphiteColors.bgStrong)
        assertEquals(Color(0xFFF4F6F9), GraphiteColors.fgPrimary)
        assertEquals(Color(0xFFCCD1DC), GraphiteColors.fgSecondary)
        assertEquals(Color(0xFF0D0F14), GraphiteColors.fgOnStrong)
        assertEquals(Color(0xFFF4F6F9).copy(alpha = 0.18f), GraphiteColors.borderChrome)
        assertEquals(Color(0xFF464A56), GraphiteColors.borderSubtle)
        assertEquals(Color(0xFF787F91), GraphiteColors.trackInactive)
        assertEquals(Color(0xFF0D0F14).copy(alpha = 0.72f), GraphiteColors.backdropVeil)

        assertEquals(GraphiteColors.bgCanvas, GraphiteColorScheme.surface)
        assertEquals(GraphiteColors.bgSurface, GraphiteColorScheme.surfaceContainerLow)
        assertEquals(GraphiteColors.bgTonal, GraphiteColorScheme.surfaceContainer)
        assertEquals(GraphiteColors.bgTonal, GraphiteColorScheme.surfaceContainerHigh)
        assertEquals(GraphiteColors.bgTonal, GraphiteColorScheme.secondaryContainer)
        assertEquals(GraphiteColors.bgStrong, GraphiteColorScheme.primary)
        assertEquals(GraphiteColors.bgStrong, GraphiteColorScheme.primaryContainer)
        assertEquals(GraphiteColors.fgPrimary, GraphiteColorScheme.onSurface)
        assertEquals(GraphiteColors.fgSecondary, GraphiteColorScheme.onSurfaceVariant)
        assertEquals(GraphiteColors.fgOnStrong, GraphiteColorScheme.onPrimary)
        assertEquals(GraphiteColors.fgOnStrong, GraphiteColorScheme.onPrimaryContainer)
        assertEquals(GraphiteColors.borderSubtle, GraphiteColorScheme.outlineVariant)
        assertEquals(GraphiteColors.trackInactive, GraphiteColorScheme.surfaceContainerHighest)
        assertEquals(Color.Transparent, GraphiteColorScheme.surfaceTint)
    }

    @Test
    fun tonalSecondaryTextMeetsDesignContrastFloors() {
        val zincRatio = contrastRatio(ZincColors.fgSecondary, ZincColors.bgTonal)
        val graphiteRatio = contrastRatio(GraphiteColors.fgSecondary, GraphiteColors.bgTonal)

        assertTrue(
            zincRatio >= 6.0,
            "Expected Zinc tonal secondary contrast >= 6.0, got $zincRatio",
        )
        assertTrue(
            graphiteRatio >= 6.5,
            "Expected Graphite tonal secondary contrast >= 6.5, got $graphiteRatio",
        )
    }

    private fun contrastRatio(foreground: Color, background: Color): Double {
        val l1 = relativeLuminance(foreground)
        val l2 = relativeLuminance(background)
        val lighter = maxOf(l1, l2)
        val darker = minOf(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private fun relativeLuminance(color: Color): Double {
        fun linear(channel: Float): Double {
            val c = channel.toDouble()
            return if (c <= 0.03928) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * linear(color.red) +
            0.7152 * linear(color.green) +
            0.0722 * linear(color.blue)
    }
}
