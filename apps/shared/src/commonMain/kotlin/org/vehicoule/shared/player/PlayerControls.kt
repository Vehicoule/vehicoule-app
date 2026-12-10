@file:OptIn(androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class)

package org.vehicoule.shared.player

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ButtonGroup
import androidx.compose.material3.ButtonGroupDefaults
import androidx.compose.material3.DropdownMenuGroup
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.DropdownMenuPopup
import androidx.compose.material3.FilledIconToggleButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.FilledTonalIconToggleButton
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.ToggleButton
import androidx.compose.material3.ToggleButtonDefaults
import androidx.compose.material3.rememberSliderState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import org.jetbrains.compose.resources.DrawableResource
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.resources.*
import org.vehicoule.shared.shell.Glyph
import org.vehicoule.shared.theme.VehicouleTheme

@Composable
internal fun PlayerButton(
    icon: DrawableResource,
    label: StringResource,
    onClick: () -> Unit,
    enabled: Boolean = true,
    size: Dp = 48.dp,
    iconSize: Dp = 24.dp,
    tonal: Boolean = false,
) {
    val colors = VehicouleTheme.colors
    if (tonal) {
        FilledTonalIconButton(
            onClick = onClick,
            enabled = enabled,
            shapes = IconButtonDefaults.shapes(),
            modifier = Modifier.size(size),
            colors =
                IconButtonDefaults.filledTonalIconButtonColors(
                    containerColor = colors.bgTonal,
                    contentColor = colors.fgPrimary,
                    disabledContainerColor = colors.bgTonal.copy(alpha = 0.45f),
                    disabledContentColor = colors.fgSecondary.copy(alpha = 0.5f),
                ),
        ) {
            Glyph(icon, stringResource(label), Modifier.size(iconSize))
        }
    } else {
        IconButton(
            onClick = onClick,
            enabled = enabled,
            shapes = IconButtonDefaults.shapes(),
            modifier = Modifier.size(size),
        ) {
            Glyph(icon, stringResource(label), Modifier.size(iconSize))
        }
    }
}

@Composable
internal fun PlayerToggle(
    icon: DrawableResource,
    label: StringResource,
    checked: Boolean,
    onClick: () -> Unit,
    checkedIcon: DrawableResource = icon,
    size: Dp = 48.dp,
    iconSize: Dp = 22.dp,
    tonal: Boolean = false,
) {
    val colors = VehicouleTheme.colors
    FilledTonalIconToggleButton(
        checked = checked,
        onCheckedChange = { onClick() },
        shapes = IconButtonDefaults.toggleableShapes(),
        modifier = Modifier.size(size),
        colors =
            IconButtonDefaults.filledTonalIconToggleButtonColors(
                containerColor = if (tonal) colors.bgTonal else Color.Transparent,
                contentColor = if (tonal) colors.fgPrimary else colors.fgSecondary,
                checkedContainerColor = if (tonal) colors.bgStrong else colors.bgTonal,
                checkedContentColor = if (tonal) colors.fgOnStrong else colors.fgPrimary,
            ),
    ) {
        Glyph(
            if (checked) checkedIcon else icon,
            stringResource(label),
            Modifier.size(iconSize),
        )
    }
}

@Composable
internal fun PlayButton(
    player: PlayerUiSnapshot,
    onIntent: (PlayerIntent) -> Unit,
    size: Dp = 64.dp,
    width: Dp = size,
    enabled: Boolean = player.track != null,
) {
    val pause =
        player.state == TransportState.Playing ||
            player.state == TransportState.Buffering ||
            player.state == TransportState.Loading
    val colors = VehicouleTheme.colors
    val checkedCorner = (size.value * 0.30f).dp
    val pressedCorner = (size.value * 0.22f).dp
    val iconSize =
        when {
            size >= 68.dp -> 38.dp
            size >= 60.dp -> 34.dp
            size >= 52.dp -> 30.dp
            else -> 26.dp
        }
    FilledIconToggleButton(
        checked = pause,
        onCheckedChange = { onIntent(PlayerIntent.TogglePlayback) },
        enabled = enabled,
        modifier = Modifier.size(width = width, height = size),
        colors =
            IconButtonDefaults.filledIconToggleButtonColors(
                containerColor = colors.bgStrong,
                contentColor = colors.fgOnStrong,
                checkedContainerColor = colors.bgStrong,
                checkedContentColor = colors.fgOnStrong,
                disabledContainerColor = colors.bgTonal,
                disabledContentColor = colors.fgSecondary,
            ),
        shapes =
            IconButtonDefaults.toggleableShapes(
                shape = CircleShape,
                pressedShape = RoundedCornerShape(pressedCorner),
                checkedShape = RoundedCornerShape(checkedCorner),
            ),
    ) {
        Glyph(
            if (pause) Res.drawable.ic_pause else Res.drawable.ic_play,
            stringResource(if (pause) Res.string.pause else Res.string.play),
            Modifier.size(iconSize),
        )
    }
}

@Composable
internal fun LikeButton(
    player: PlayerUiSnapshot,
    onIntent: (PlayerIntent) -> Unit,
    size: Dp = 48.dp,
    iconSize: Dp = 24.dp,
    tonal: Boolean = false,
) {
    val track = player.track ?: return
    val colors = VehicouleTheme.colors
    val glyph: @Composable () -> Unit = {
        Glyph(
            if (player.liked) Res.drawable.ic_heart_filled else Res.drawable.ic_heart,
            stringResource(if (player.liked) Res.string.unlike else Res.string.like),
            Modifier.size(iconSize),
        )
    }
    if (tonal) {
        FilledTonalIconToggleButton(
            checked = player.liked,
            onCheckedChange = { onIntent(PlayerIntent.SetLiked(track.id, !player.liked)) },
            shapes = IconButtonDefaults.toggleableShapes(),
            modifier = Modifier.size(size),
            colors =
                IconButtonDefaults.filledTonalIconToggleButtonColors(
                    containerColor = colors.bgTonal,
                    contentColor = colors.fgSecondary,
                    checkedContainerColor = colors.bgTonal,
                    checkedContentColor = colors.fgPrimary,
                ),
            content = glyph,
        )
    } else {
        IconToggleButton(
            checked = player.liked,
            onCheckedChange = { onIntent(PlayerIntent.SetLiked(track.id, !player.liked)) },
            shapes = IconButtonDefaults.toggleableShapes(),
            modifier = Modifier.size(size),
            colors =
                IconButtonDefaults.iconToggleButtonColors(
                    contentColor = colors.fgSecondary,
                    checkedContentColor = colors.fgPrimary,
                ),
            content = glyph,
        )
    }
}

@Composable
internal fun PreviousButton(
    onIntent: (PlayerIntent) -> Unit,
    enabled: Boolean = true,
    size: Dp = 48.dp,
    iconSize: Dp = 28.dp,
    tonal: Boolean = false,
) {
    PlayerButton(
        Res.drawable.ic_previous,
        Res.string.previous,
        { onIntent(PlayerIntent.Previous) },
        enabled = enabled,
        size = size,
        iconSize = iconSize,
        tonal = tonal,
    )
}

@Composable
internal fun NextButton(
    onIntent: (PlayerIntent) -> Unit,
    enabled: Boolean = true,
    size: Dp = 48.dp,
    iconSize: Dp = 28.dp,
    tonal: Boolean = false,
) {
    PlayerButton(
        Res.drawable.ic_next,
        Res.string.next,
        { onIntent(PlayerIntent.Next) },
        enabled = enabled,
        size = size,
        iconSize = iconSize,
        tonal = tonal,
    )
}

@Composable
internal fun TransportCluster(
    player: PlayerUiSnapshot,
    onIntent: (PlayerIntent) -> Unit,
    playHeight: Dp = 64.dp,
    playWidth: Dp = 76.dp,
    canPlay: Boolean = player.track != null,
    modifier: Modifier = Modifier,
) {
    val repeatLabel =
        when (player.repeat) {
            RepeatMode.Off -> Res.string.repeat_off
            RepeatMode.All -> Res.string.repeat_all
            RepeatMode.One -> Res.string.repeat_one
        }
    Row(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PlayerToggle(
            icon = Res.drawable.ic_shuffle,
            label = Res.string.shuffle,
            checked = player.shuffle,
            onClick = { onIntent(PlayerIntent.ToggleShuffle) },
            size = 44.dp,
            iconSize = 21.dp,
        )
        PreviousButton(
            onIntent,
            enabled = player.track != null,
            size = 52.dp,
            iconSize = 30.dp,
        )
        PlayButton(
            player = player,
            onIntent = onIntent,
            size = playHeight,
            width = playWidth,
            enabled = canPlay,
        )
        NextButton(
            onIntent,
            enabled = player.track != null,
            size = 52.dp,
            iconSize = 30.dp,
        )
        PlayerToggle(
            icon =
                if (player.repeat == RepeatMode.One) Res.drawable.ic_repeat_one
                else Res.drawable.ic_repeat,
            label = repeatLabel,
            checked = player.repeat != RepeatMode.Off,
            onClick = { onIntent(PlayerIntent.CycleRepeat) },
            size = 44.dp,
            iconSize = 21.dp,
        )
    }
}

@Composable
internal fun PlayerViewBar(
    queueSelected: Boolean,
    lyricsSelected: Boolean,
    onQueue: () -> Unit,
    onLyrics: () -> Unit,
    compact: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val colors = VehicouleTheme.colors
    val buttonColors =
        ToggleButtonDefaults.colors(
            containerColor = colors.bgTonal,
            contentColor = colors.fgPrimary,
            checkedContainerColor = colors.bgStrong,
            checkedContentColor = colors.fgOnStrong,
        )
    val height = if (compact) 40.dp else 44.dp
    val padding =
        if (compact) PaddingValues(horizontal = 14.dp, vertical = 0.dp)
        else PaddingValues(horizontal = 18.dp, vertical = 0.dp)
    val queueLabel = stringResource(Res.string.queue)
    val lyricsLabel = stringResource(Res.string.lyrics)
    ButtonGroup(
        overflowIndicator = { menuState ->
            ButtonGroupDefaults.OverflowIndicator(menuState = menuState)
        },
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(ButtonGroupDefaults.ConnectedSpaceBetween),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        customItem(
            buttonGroupContent = {
                val interaction = remember { MutableInteractionSource() }
                ToggleButton(
                    checked = queueSelected,
                    onCheckedChange = { onQueue() },
                    interactionSource = interaction,
                    modifier = Modifier.height(height).animateWidth(interaction),
                    shapes = ButtonGroupDefaults.connectedLeadingButtonShapes(),
                    colors = buttonColors,
                    contentPadding = padding,
                ) {
                    Glyph(
                        if (queueSelected) Res.drawable.ic_queue_filled else Res.drawable.ic_queue,
                        description = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        queueLabel,
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = if (queueSelected) FontWeight.SemiBold else FontWeight.Medium,
                    )
                }
            },
            menuContent = { state ->
                DropdownMenuItem(
                    text = { Text(queueLabel) },
                    onClick = {
                        onQueue()
                        state.dismiss()
                    },
                )
            },
        )
        customItem(
            buttonGroupContent = {
                val interaction = remember { MutableInteractionSource() }
                ToggleButton(
                    checked = lyricsSelected,
                    onCheckedChange = { onLyrics() },
                    interactionSource = interaction,
                    modifier = Modifier.height(height).animateWidth(interaction),
                    shapes = ButtonGroupDefaults.connectedTrailingButtonShapes(),
                    colors = buttonColors,
                    contentPadding = padding,
                ) {
                    Glyph(
                        if (lyricsSelected) Res.drawable.ic_lyrics_filled
                        else Res.drawable.ic_lyrics,
                        description = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        lyricsLabel,
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = if (lyricsSelected) FontWeight.SemiBold else FontWeight.Medium,
                    )
                }
            },
            menuContent = { state ->
                DropdownMenuItem(
                    text = { Text(lyricsLabel) },
                    onClick = {
                        onLyrics()
                        state.dismiss()
                    },
                )
            },
        )
    }
}

@Composable
internal fun SeekSlider(
    playback: PlaybackUi,
    player: PlayerUiSnapshot,
) {
    val playhead = playback.playhead.collectAsState()
    val sample = player.scopedPosition(playhead)
    val duration = (sample.durationMs ?: player.track?.durationMs ?: 0L).coerceAtLeast(0L)
    var scrub by remember(player.loadId, player.track?.id) { mutableStateOf<Float?>(null) }
    val position =
        if (duration > 0) {
            scrub ?: (sample.positionMs.toFloat() / duration).coerceIn(0f, 1f)
        } else {
            0f
        }
    val label = stringResource(Res.string.seek)
    val colors = VehicouleTheme.colors
    Column(Modifier.fillMaxWidth()) {
        PlayerSlider(
            value = position,
            onValueChange = { scrub = it },
            onValueChangeFinished = {
                val loadId = player.loadId
                if (loadId != null)
                    scrub?.let {
                        playback.dispatch(
                            PlayerIntent.Seek(loadId, (it.toDouble() * duration).roundToLong())
                        )
                    }
                scrub = null
            },
            enabled = duration > 0 && player.loadId != null,
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = label },
        )
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 2.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            val style =
                MaterialTheme.typography.labelMedium.merge(TextStyle(fontFeatureSettings = "tnum"))
            Text(
                formatPlaybackTime(
                    if (scrub != null) (position.toDouble() * duration).roundToLong()
                    else sample.positionMs
                ),
                style = style,
                color = colors.fgSecondary,
            )
            if (duration > 0)
                Text(formatPlaybackTime(duration), style = style, color = colors.fgSecondary)
        }
    }
}

internal fun formatPlaybackTime(milliseconds: Long): String {
    val seconds = milliseconds.coerceAtLeast(0L) / 1_000L
    val minutes = seconds / 60L
    val trailing = (seconds % 60L).toString().padStart(2, '0')
    return if (minutes < 60L) "$minutes:$trailing"
    else "${minutes / 60L}:${(minutes % 60L).toString().padStart(2, '0')}:$trailing"
}

@Composable
internal fun VolumeButton(
    player: PlayerUiSnapshot,
    onIntent: (PlayerIntent) -> Unit,
    size: Dp = 44.dp,
) {
    var open by remember { mutableStateOf(false) }
    val colors = VehicouleTheme.colors
    Box {
        PlayerButton(
            if (player.volume == 0f) Res.drawable.ic_muted else Res.drawable.ic_volume,
            Res.string.volume,
            { open = true },
            size = size,
            iconSize = 20.dp,
            tonal = true,
        )
        DropdownMenuPopup(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuGroup(
                shapes = MenuDefaults.groupShape(0, 1),
                containerColor = colors.bgSurface,
                border = BorderStroke(1.dp, colors.borderChrome),
            ) {
                val label = stringResource(Res.string.volume)
                var adjustment by remember { mutableStateOf<Float?>(null) }
                val current = adjustment ?: player.volume
                Column(Modifier.width(220.dp).padding(horizontal = 16.dp, vertical = 8.dp)) {
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            label,
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            "${(current * 100f).roundToInt()}%",
                            style =
                                MaterialTheme.typography.labelMedium.merge(
                                    TextStyle(fontFeatureSettings = "tnum")
                                ),
                            color = colors.fgSecondary,
                        )
                    }
                    PlayerSlider(
                        value = current,
                        onValueChange = { adjustment = it },
                        onValueChangeFinished = {
                            adjustment?.let { onIntent(PlayerIntent.SetVolume(it)) }
                            adjustment = null
                        },
                        modifier = Modifier.fillMaxWidth().semantics { contentDescription = label },
                    )
                }
            }
        }
    }
}

@Composable
private fun PlayerSlider(
    value: Float,
    onValueChange: (Float) -> Unit,
    onValueChangeFinished: () -> Unit,
    modifier: Modifier,
    enabled: Boolean = true,
) {
    val colors = VehicouleTheme.colors
    val slider = rememberSliderState(value = value)
    SideEffect {
        if (!slider.isDragging) {
            slider.value = value
        }
    }
    Slider(
        state = slider,
        modifier = modifier,
        enabled = enabled,
        onValueChange = { next ->
            slider.value = next
            onValueChange(next)
        },
        onValueChangeFinished = onValueChangeFinished,
        colors =
            SliderDefaults.colors(
                thumbColor = colors.fgPrimary,
                activeTrackColor = colors.fgPrimary,
                inactiveTrackColor = colors.trackInactive,
                disabledThumbColor = colors.fgSecondary,
                disabledActiveTrackColor = colors.fgSecondary,
                disabledInactiveTrackColor = colors.trackInactive,
            ),
    )
}
