@file:OptIn(androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class)

package org.vehicoule.shared.shell

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.NavigationItemIconPosition
import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarItem
import androidx.compose.material3.ShortNavigationBarItemDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.WideNavigationRail
import androidx.compose.material3.WideNavigationRailDefaults
import androidx.compose.material3.WideNavigationRailItem
import androidx.compose.material3.WideNavigationRailValue
import androidx.compose.material3.rememberWideNavigationRailState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.DrawableResource
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.painterResource
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.resources.*
import org.vehicoule.shared.theme.VehicouleTheme

internal enum class Destination(val title: StringResource, val icon: DrawableResource) {
    Home(Res.string.home, Res.drawable.ic_home),
    Explore(Res.string.explore, Res.drawable.ic_explore),
    Library(Res.string.library, Res.drawable.ic_library),
}

private enum class Universe(val title: StringResource, val icon: DrawableResource) {
    Music(Res.string.music, Res.drawable.ic_music),
    Video(Res.string.video, Res.drawable.ic_video),
    Books(Res.string.books, Res.drawable.ic_books),
}

internal val ShellSurfaceShape: Shape = ContinuousCorners(32.dp)
internal val MiniPlayerShape: Shape = ContinuousCorners(24.dp)

private class ContinuousCorners(private val radius: Dp) : Shape {
    override fun createOutline(
        size: Size,
        layoutDirection: LayoutDirection,
        density: Density,
    ): Outline {
        val r = with(density) { radius.toPx() }.coerceAtMost(size.minDimension / 2f)
        val w = size.width
        val h = size.height
        val q = r / 4f
        val half = r / 2f
        // The cubic pairs have matching curvature at their midpoint and zero curvature at each
        // edge.
        val path =
            Path().apply {
                moveTo(r, 0f)
                lineTo(w - r, 0f)
                cubicTo(w - r + q, 0f, w - half, 0f, w - q, q)
                cubicTo(w, half, w, r - q, w, r)
                lineTo(w, h - r)
                cubicTo(w, h - r + q, w, h - half, w - q, h - q)
                cubicTo(w - half, h, w - r + q, h, w - r, h)
                lineTo(r, h)
                cubicTo(r - q, h, half, h, q, h - q)
                cubicTo(0f, h - half, 0f, h - r + q, 0f, h - r)
                lineTo(0f, r)
                cubicTo(0f, r - q, 0f, half, q, q)
                cubicTo(half, 0f, r - q, 0f, r, 0f)
                close()
            }
        return Outline.Generic(path)
    }
}

@Composable
internal fun Glyph(
    resource: DrawableResource,
    description: String? = null,
    modifier: Modifier = Modifier,
) {
    Icon(painterResource(resource), description, modifier)
}

@Composable
internal fun UniversePicker(compact: Boolean) {
    var open by remember { mutableStateOf(false) }
    val universe = Universe.Music
    val title = stringResource(universe.title)
    Box {
        if (compact) {
            IconButton(onClick = { open = true }) { Glyph(universe.icon, title) }
        } else {
            TextButton(onClick = { open = true }) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Glyph(universe.icon)
                    Text(title)
                    Glyph(Res.drawable.ic_chevron_down, stringResource(Res.string.switch_universe))
                }
            }
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            for (option in Universe.entries) {
                DropdownMenuItem(
                    text = { Text(stringResource(option.title)) },
                    leadingIcon = { Glyph(option.icon) },
                    trailingIcon =
                        if (option == universe) {
                            { Glyph(Res.drawable.ic_check) }
                        } else null,
                    enabled = option == Universe.Music,
                    onClick = { open = false },
                )
            }
        }
    }
}

@Composable
internal fun SettingsButton(onClick: () -> Unit) {
    IconButton(onClick = onClick) {
        Glyph(Res.drawable.ic_settings, stringResource(Res.string.settings))
    }
}

@Composable
internal fun ShellBottomNavigation(destination: Destination, onNavigate: (Destination) -> Unit) {
    val colors = VehicouleTheme.colors
    ShortNavigationBar(containerColor = colors.bgCanvas, contentColor = colors.fgPrimary) {
        for (item in Destination.entries) {
            ShortNavigationBarItem(
                selected = destination == item,
                onClick = { onNavigate(item) },
                icon = { Glyph(item.icon, stringResource(item.title)) },
                label = null,
                colors =
                    ShortNavigationBarItemDefaults.colors(
                        selectedIconColor = colors.fgOnStrong,
                        selectedIndicatorColor = colors.bgStrong,
                        unselectedIconColor = colors.fgSecondary,
                    ),
            )
        }
    }
}

@Composable
internal fun ShellRail(
    destination: Destination,
    onNavigate: (Destination) -> Unit,
    onSettings: () -> Unit,
) {
    val rail = rememberWideNavigationRailState()
    val expanded = rail.targetValue == WideNavigationRailValue.Expanded
    val scope = rememberCoroutineScope()
    val colors = VehicouleTheme.colors
    WideNavigationRail(
        state = rail,
        modifier = Modifier.fillMaxHeight(),
        colors = WideNavigationRailDefaults.colors(containerColor = colors.bgCanvas),
        windowInsets = WindowInsets(0, 0, 0, 0),
        header = {
            Column(
                Modifier.then(if (expanded) Modifier else Modifier.width(96.dp))
                    .padding(bottom = 16.dp),
                horizontalAlignment =
                    if (expanded) Alignment.Start else Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                IconButton(onClick = { scope.launch { rail.toggle() } }) {
                    Glyph(
                        Res.drawable.ic_rail_expand,
                        stringResource(
                            if (expanded) Res.string.collapse_navigation
                            else Res.string.expand_navigation
                        ),
                    )
                }
                UniversePicker(compact = !expanded)
            }
        },
    ) {
        for (item in Destination.entries) {
            WideNavigationRailItem(
                selected = item == destination,
                onClick = { onNavigate(item) },
                icon = { Glyph(item.icon, if (expanded) null else stringResource(item.title)) },
                label =
                    if (expanded) {
                        { Text(stringResource(item.title)) }
                    } else null,
                railExpanded = expanded,
                iconPosition =
                    if (expanded) NavigationItemIconPosition.Start
                    else NavigationItemIconPosition.Top,
            )
        }
        WideNavigationRailItem(
            selected = false,
            onClick = onSettings,
            icon = {
                Glyph(
                    Res.drawable.ic_settings,
                    if (expanded) null else stringResource(Res.string.settings),
                )
            },
            label =
                if (expanded) {
                    { Text(stringResource(Res.string.settings)) }
                } else null,
            railExpanded = expanded,
            iconPosition =
                if (expanded) NavigationItemIconPosition.Start else NavigationItemIconPosition.Top,
        )
    }
}
