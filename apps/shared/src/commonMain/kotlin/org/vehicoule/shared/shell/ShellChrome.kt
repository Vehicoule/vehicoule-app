@file:OptIn(androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class)

package org.vehicoule.shared.shell

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenuGroup
import androidx.compose.material3.DropdownMenuPopup
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.NavigationItemIconPosition
import androidx.compose.material3.SelectableDropdownMenuItem
import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarItem
import androidx.compose.material3.ShortNavigationBarItemDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.WideNavigationRail
import androidx.compose.material3.WideNavigationRailDefaults
import androidx.compose.material3.WideNavigationRailItem
import androidx.compose.material3.WideNavigationRailItemDefaults
import androidx.compose.material3.WideNavigationRailValue
import androidx.compose.material3.rememberWideNavigationRailState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.text.font.FontWeight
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

/** Continuous-corner shape reserved for the expanded central floating surface (docs/DESIGN.md). */
internal val ShellSurfaceShape: Shape = ContinuousCorners(28.dp)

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
internal fun TonalIconButton(
    icon: DrawableResource,
    description: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    iconSize: Dp = 20.dp,
    containerColor: Color = VehicouleTheme.colors.bgTonal,
    contentColor: Color = VehicouleTheme.colors.fgPrimary,
) {
    val colors = VehicouleTheme.colors
    FilledTonalIconButton(
        onClick = onClick,
        shapes = IconButtonDefaults.shapes(),
        enabled = enabled,
        modifier = modifier,
        colors =
            IconButtonDefaults.filledTonalIconButtonColors(
                containerColor = containerColor,
                contentColor = contentColor,
                disabledContainerColor = colors.bgTonal.copy(alpha = 0.45f),
                disabledContentColor = colors.fgSecondary.copy(alpha = 0.5f),
            ),
    ) {
        Glyph(icon, description, Modifier.size(iconSize))
    }
}

@Composable
internal fun UniversePicker(compact: Boolean) {
    var open by remember { mutableStateOf(false) }
    val universe = Universe.Music
    val title = stringResource(universe.title)
    val colors = VehicouleTheme.colors
    Box {
        if (compact) {
            TonalIconButton(
                icon = universe.icon,
                description = title,
                onClick = { open = true },
                modifier = Modifier.size(44.dp),
                iconSize = 20.dp,
            )
        } else {
            FilledTonalButton(
                onClick = { open = true },
                shapes = ButtonDefaults.shapes(),
                modifier = Modifier.heightIn(min = 40.dp),
                colors =
                    ButtonDefaults.filledTonalButtonColors(
                        containerColor = colors.bgTonal,
                        contentColor = colors.fgPrimary,
                    ),
                contentPadding = PaddingValues(start = 14.dp, end = 10.dp, top = 0.dp, bottom = 0.dp),
            ) {
                Glyph(universe.icon, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text(
                    title,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.width(6.dp))
                Glyph(
                    Res.drawable.ic_chevron_down,
                    stringResource(Res.string.switch_universe),
                    Modifier.size(16.dp),
                )
            }
        }
        DropdownMenuPopup(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuGroup(
                shapes = MenuDefaults.groupShape(0, 1),
                containerColor = colors.bgSurface,
                border = BorderStroke(1.dp, colors.borderChrome),
            ) {
                val itemColors =
                    MenuDefaults.selectableItemColors(
                        textColor = colors.fgPrimary,
                        containerColor = Color.Transparent,
                        leadingIconColor = colors.fgSecondary,
                        trailingContentColor = colors.fgSecondary,
                        disabledTextColor = colors.fgSecondary.copy(alpha = 0.5f),
                        disabledContainerColor = Color.Transparent,
                        disabledLeadingIconColor = colors.fgSecondary.copy(alpha = 0.5f),
                        disabledTrailingContentColor = colors.fgSecondary.copy(alpha = 0.5f),
                        selectedTextColor = colors.fgPrimary,
                        selectedContainerColor = colors.bgTonal,
                        selectedLeadingIconColor = colors.fgPrimary,
                        selectedTrailingContentColor = colors.fgPrimary,
                    )
                Universe.entries.forEachIndexed { index, option ->
                    val selected = option == universe
                    SelectableDropdownMenuItem(
                        selected = selected,
                        onClick = { open = false },
                        text = {
                            Text(
                                stringResource(option.title),
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                            )
                        },
                        shapes = MenuDefaults.itemShape(index, Universe.entries.size),
                        leadingIcon = { Glyph(option.icon, modifier = Modifier.size(20.dp)) },
                        selectedLeadingIcon = {
                            Glyph(option.icon, modifier = Modifier.size(20.dp))
                        },
                        trailingContent =
                            if (selected) {
                                { Glyph(Res.drawable.ic_check, modifier = Modifier.size(18.dp)) }
                            } else null,
                        enabled = option == Universe.Music,
                        colors = itemColors,
                    )
                }
            }
        }
    }
}

@Composable
internal fun SettingsButton(selected: Boolean = false, onClick: () -> Unit) {
    val colors = VehicouleTheme.colors
    TonalIconButton(
        icon = Res.drawable.ic_settings,
        description = stringResource(Res.string.settings),
        onClick = onClick,
        modifier = Modifier.size(44.dp),
        iconSize = 20.dp,
        containerColor = if (selected) colors.bgStrong else colors.bgTonal,
        contentColor = if (selected) colors.fgOnStrong else colors.fgPrimary,
    )
}

@Composable
internal fun ShellBottomNavigation(destination: Destination, onNavigate: (Destination) -> Unit) {
    val colors = VehicouleTheme.colors
    ShortNavigationBar(containerColor = colors.bgCanvas, contentColor = colors.fgPrimary) {
        for (item in Destination.entries) {
            ShortNavigationBarItem(
                selected = destination == item,
                onClick = { onNavigate(item) },
                icon = {
                    Glyph(item.icon, stringResource(item.title), Modifier.size(22.dp))
                },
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
    settingsSelected: Boolean,
    allowExpanded: Boolean,
    onNavigate: (Destination) -> Unit,
    onSettings: () -> Unit,
) {
    val rail = rememberWideNavigationRailState()
    val expanded = rail.targetValue == WideNavigationRailValue.Expanded
    val scope = rememberCoroutineScope()
    val colors = VehicouleTheme.colors
    LaunchedEffect(allowExpanded) {
        if (!allowExpanded && rail.targetValue == WideNavigationRailValue.Expanded) {
            rail.collapse()
        }
    }
    val itemColors =
        WideNavigationRailItemDefaults.colors(
            selectedIconColor = colors.fgPrimary,
            selectedTextColorTopIconPosition = colors.fgPrimary,
            selectedTextColorStartIconPosition = colors.fgPrimary,
            selectedIndicatorColor = colors.bgTonal,
            unselectedIconColor = colors.fgSecondary,
            unselectedTextColor = colors.fgSecondary,
        )
    WideNavigationRail(
        state = rail,
        modifier = Modifier.fillMaxHeight(),
        colors = WideNavigationRailDefaults.colors(containerColor = colors.bgCanvas),
        windowInsets = WindowInsets(0, 0, 0, 0),
        header = {
            if (expanded) {
                Row(
                    Modifier.width(220.dp).padding(start = 16.dp, end = 12.dp, bottom = 12.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    UniversePicker(compact = false)
                    TonalIconButton(
                        icon = Res.drawable.ic_rail_collapse,
                        description = stringResource(Res.string.collapse_navigation),
                        onClick = { scope.launch { rail.collapse() } },
                        modifier = Modifier.size(40.dp),
                        iconSize = 18.dp,
                    )
                }
            } else {
                Column(
                    Modifier.width(96.dp).padding(bottom = 12.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (allowExpanded) {
                        TonalIconButton(
                            icon = Res.drawable.ic_rail_expand,
                            description = stringResource(Res.string.expand_navigation),
                            onClick = { scope.launch { rail.expand() } },
                            modifier = Modifier.size(44.dp),
                            iconSize = 18.dp,
                        )
                    }
                    UniversePicker(compact = true)
                }
            }
        },
    ) {
        for (item in Destination.entries) {
            val selected = !settingsSelected && item == destination
            WideNavigationRailItem(
                selected = selected,
                onClick = { onNavigate(item) },
                icon = {
                    Glyph(
                        item.icon,
                        if (expanded) null else stringResource(item.title),
                        Modifier.size(22.dp),
                    )
                },
                label =
                    if (expanded) {
                        {
                            Text(
                                stringResource(item.title),
                                style = MaterialTheme.typography.labelLarge,
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                            )
                        }
                    } else null,
                railExpanded = expanded,
                iconPosition =
                    if (expanded) NavigationItemIconPosition.Start
                    else NavigationItemIconPosition.Top,
                colors = itemColors,
            )
        }
        HorizontalDivider(
            Modifier.width(if (expanded) 220.dp else 96.dp)
                .padding(horizontal = if (expanded) 20.dp else 28.dp, vertical = 8.dp),
            color = colors.borderSubtle,
        )
        WideNavigationRailItem(
            selected = settingsSelected,
            onClick = onSettings,
            icon = {
                Glyph(
                    Res.drawable.ic_settings,
                    if (expanded) null else stringResource(Res.string.settings),
                    Modifier.size(22.dp),
                )
            },
            label =
                if (expanded) {
                    {
                        Text(
                            stringResource(Res.string.settings),
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight =
                                if (settingsSelected) FontWeight.SemiBold else FontWeight.Medium,
                        )
                    }
                } else null,
            railExpanded = expanded,
            iconPosition =
                if (expanded) NavigationItemIconPosition.Start else NavigationItemIconPosition.Top,
            colors = itemColors,
        )
    }
}
