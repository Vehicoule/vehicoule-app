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
import androidx.compose.material3.ButtonGroupDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.FilledIconToggleButton
import androidx.compose.material3.FilledTonalIconToggleButton
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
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
import androidx.compose.runtime.key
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
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import org.jetbrains.compose.resources.DrawableResource
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.resources.*
import org.vehicoule.shared.shell.Glyph
import org.vehicoule.shared.shell.MenuShape
import org.vehicoule.shared.theme.VehicouleTheme

@Composable
internal fun PlayerButton(
    icon: DrawableResource,
    label: StringResource,
    onClick: () -> Unit,
    enabled: Boolean = true,
    size: Dp = 48.dp,
    iconSize: Dp = 24.dp,
) {
    IconButton(
        onClick = onClick,
        enabled = enabled,
        shapes = IconButtonDefaults.shapes(),
        modifier = Modifier.size(size),
    ) {
        Glyph(icon, stringResource(label), Modifier.size(iconSize))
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
) {
    val colors = VehicouleTheme.colors
    FilledTonalIconToggleButton(
        checked = checked,
        onCheckedChange = { onClick() },
        shapes = IconButtonDefaults.toggleableShapes(),
        modifier = Modifier.size(size),
        colors =
            IconButtonDefaults.filledTonalIconToggleButtonColors(
                containerColor = Color.Transparent,
                contentColor = colors.fgSecondary,
                checkedContainerColor = colors.bgTonal,
                checkedContentColor = colors.fgPrimary,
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
) {
    val track = player.track ?: return
    val colors = VehicouleTheme.colors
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
    ) {
        Glyph(
            if (player.liked) Res.drawable.ic_heart_filled else Res.drawable.ic_heart,
            stringResource(if (player.liked) Res.string.unlike else Res.string.like),
            Modifier.size(iconSize),
        )
    }
}

@Composable
internal fun PreviousButton(
    onIntent: (PlayerIntent) -> Unit,
    enabled: Boolean = true,
    size: Dp = 48.dp,
    iconSize: Dp = 28.dp,
) {
    PlayerButton(
        Res.drawable.ic_previous,
        Res.string.previous,
        { onIntent(PlayerIntent.Previous) },
        enabled = enabled,
        size = size,
        iconSize = iconSize,
    )
}

@Composable
internal fun NextButton(
    onIntent: (PlayerIntent) -> Unit,
    enabled: Boolean = true,
    size: Dp = 48.dp,
    iconSize: Dp = 28.dp,
) {
    PlayerButton(
        Res.drawable.ic_next,
        Res.string.next,
        { onIntent(PlayerIntent.Next) },
        enabled = enabled,
        size = size,
        iconSize = iconSize,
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
            containerColor = colors.bgSurface,
            contentColor = colors.fgSecondary,
            checkedContainerColor = colors.bgTonal,
            checkedContentColor = colors.fgPrimary,
        )
    val height = if (compact) 40.dp else 44.dp
    val padding =
        if (compact) PaddingValues(horizontal = 14.dp, vertical = 0.dp)
        else PaddingValues(horizontal = 18.dp, vertical = 0.dp)
    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(ButtonGroupDefaults.ConnectedSpaceBetween),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ToggleButton(
            checked = queueSelected,
            onCheckedChange = { onQueue() },
            modifier = Modifier.height(height),
            shapes = ButtonGroupDefaults.connectedLeadingButtonShapes(),
            colors = buttonColors,
            contentPadding = padding,
        ) {
            Glyph(
                if (queueSelected) Res.drawable.ic_queue_filled else Res.drawable.ic_queue,
                stringResource(Res.string.queue),
                Modifier.size(18.dp),
            )
            Spacer(Modifier.width(8.dp))
            Text(
                stringResource(Res.string.queue),
                style = MaterialTheme.typography.labelLarge,
                fontWeight = if (queueSelected) FontWeight.SemiBold else FontWeight.Medium,
            )
        }
        ToggleButton(
            checked = lyricsSelected,
            onCheckedChange = { onLyrics() },
            modifier = Modifier.height(height),
            shapes = ButtonGroupDefaults.connectedTrailingButtonShapes(),
            colors = buttonColors,
            contentPadding = padding,
        ) {
            Glyph(
                if (lyricsSelected) Res.drawable.ic_lyrics_filled else Res.drawable.ic_lyrics,
                stringResource(Res.string.lyrics),
                Modifier.size(18.dp),
            )
            Spacer(Modifier.width(8.dp))
            Text(
                stringResource(Res.string.lyrics),
                style = MaterialTheme.typography.labelLarge,
                fontWeight = if (lyricsSelected) FontWeight.SemiBold else FontWeight.Medium,
            )
        }
    }
}

@Composable
internal fun SeekSlider(
    playback: PlaybackUi,
    player: PlayerUiSnapshot,
    trackHeight: Dp = 12.dp,
    thumbHeight: Dp = 30.dp,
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
        key(player.loadId, player.track?.id) {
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
                trackHeight = trackHeight,
                thumbHeight = thumbHeight,
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = label },
            )
        }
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
            iconSize = 22.dp,
        )
        DropdownMenu(
            expanded = open,
            onDismissRequest = { open = false },
            shape = MenuShape,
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
                    trackHeight = 10.dp,
                    thumbHeight = 26.dp,
                    modifier = Modifier.fillMaxWidth().semantics { contentDescription = label },
                )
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
    trackHeight: Dp = 12.dp,
    thumbHeight: Dp = 30.dp,
) {
    val slider = rememberSliderState(value = value)
    SideEffect { slider.value = value }
    val interaction = remember { MutableInteractionSource() }
    val colors = VehicouleTheme.colors
    val sliderColors =
        SliderDefaults.colors(
            thumbColor = colors.fgPrimary,
            activeTrackColor = colors.fgPrimary,
            inactiveTrackColor = colors.trackInactive,
            disabledThumbColor = colors.fgSecondary,
            disabledActiveTrackColor = colors.fgSecondary,
            disabledInactiveTrackColor = colors.trackInactive,
        )
    Slider(
        state = slider,
        onValueChange = onValueChange,
        onValueChangeFinished = onValueChangeFinished,
        enabled = enabled,
        modifier = modifier,
        interactionSource = interaction,
        colors = sliderColors,
        thumb = {
            SliderDefaults.Thumb(
                interactionSource = interaction,
                enabled = enabled,
                colors = sliderColors,
                thumbSize = DpSize(4.dp, thumbHeight),
            )
        },
        track = {
            SliderDefaults.Track(
                sliderState = it,
                modifier = Modifier.height(trackHeight),
                enabled = enabled,
                colors = sliderColors,
                thumbTrackGapSize = 6.dp,
            )
        },
    )
}
