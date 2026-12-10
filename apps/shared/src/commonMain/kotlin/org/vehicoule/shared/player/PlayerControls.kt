@file:OptIn(androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class)

package org.vehicoule.shared.player

import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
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
) {
    IconButton(onClick = onClick, enabled = enabled, modifier = Modifier.size(48.dp)) {
        Glyph(icon, stringResource(label))
    }
}

@Composable
internal fun PlayerToggle(
    icon: DrawableResource,
    label: StringResource,
    checked: Boolean,
    onClick: () -> Unit,
) {
    val colors = VehicouleTheme.colors
    IconToggleButton(
        checked = checked,
        onCheckedChange = { onClick() },
        modifier = Modifier.size(48.dp),
        colors =
            IconButtonDefaults.iconToggleButtonColors(
                contentColor = colors.fgSecondary,
                checkedContentColor = colors.fgPrimary,
            ),
    ) {
        Glyph(icon, stringResource(label))
    }
}

@Composable
internal fun PlayButton(
    player: PlayerUiSnapshot,
    onIntent: (PlayerIntent) -> Unit,
    size: Dp = 64.dp,
    enabled: Boolean = player.track != null,
) {
    val pause =
        player.state == TransportState.Playing ||
            player.state == TransportState.Buffering ||
            player.state == TransportState.Loading
    val colors = VehicouleTheme.colors
    FilledIconButton(
        onClick = { onIntent(PlayerIntent.TogglePlayback) },
        enabled = enabled,
        modifier = Modifier.size(size),
        colors =
            IconButtonDefaults.filledIconButtonColors(
                containerColor = colors.bgStrong,
                contentColor = colors.fgOnStrong,
            ),
        shapes = IconButtonDefaults.shapes(),
    ) {
        Glyph(
            if (pause) Res.drawable.ic_pause else Res.drawable.ic_play,
            stringResource(if (pause) Res.string.pause else Res.string.play),
            Modifier.size(if (size >= 60.dp) 32.dp else 24.dp),
        )
    }
}

@Composable
internal fun LikeButton(player: PlayerUiSnapshot, onIntent: (PlayerIntent) -> Unit) {
    val track = player.track ?: return
    PlayerToggle(
        icon = if (player.liked) Res.drawable.ic_heart_filled else Res.drawable.ic_heart,
        label = if (player.liked) Res.string.unlike else Res.string.like,
        checked = player.liked,
        onClick = { onIntent(PlayerIntent.SetLiked(track.id, !player.liked)) },
    )
}

@Composable
internal fun PreviousButton(onIntent: (PlayerIntent) -> Unit, enabled: Boolean = true) {
    PlayerButton(
        Res.drawable.ic_previous,
        Res.string.previous,
        { onIntent(PlayerIntent.Previous) },
        enabled,
    )
}

@Composable
internal fun NextButton(onIntent: (PlayerIntent) -> Unit, enabled: Boolean = true) {
    PlayerButton(Res.drawable.ic_next, Res.string.next, { onIntent(PlayerIntent.Next) }, enabled)
}

@Composable
internal fun TransportControls(
    player: PlayerUiSnapshot,
    onIntent: (PlayerIntent) -> Unit,
    playSize: Dp = 64.dp,
    canPlay: Boolean = player.track != null,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PreviousButton(onIntent, enabled = player.track != null)
        PlayButton(player, onIntent, playSize, enabled = canPlay)
        NextButton(onIntent, enabled = player.track != null)
    }
}

@Composable
internal fun PlaybackModes(player: PlayerUiSnapshot, onIntent: (PlayerIntent) -> Unit) {
    PlayerToggle(Res.drawable.ic_shuffle, Res.string.shuffle, player.shuffle) {
        onIntent(PlayerIntent.ToggleShuffle)
    }
    val repeatLabel =
        when (player.repeat) {
            RepeatMode.Off -> Res.string.repeat_off
            RepeatMode.All -> Res.string.repeat_all
            RepeatMode.One -> Res.string.repeat_one
        }
    PlayerToggle(
        if (player.repeat == RepeatMode.One) Res.drawable.ic_repeat_one else Res.drawable.ic_repeat,
        repeatLabel,
        player.repeat != RepeatMode.Off,
    ) {
        onIntent(PlayerIntent.CycleRepeat)
    }
}

@Composable
internal fun SeekSlider(playback: PlaybackUi, player: PlayerUiSnapshot) {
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
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = label },
        )
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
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

internal fun formatPlaybackTime(milliseconds: Long): String {
    val seconds = milliseconds.coerceAtLeast(0L) / 1_000L
    val minutes = seconds / 60L
    val trailing = (seconds % 60L).toString().padStart(2, '0')
    return if (minutes < 60L) "$minutes:$trailing"
    else "${minutes / 60L}:${(minutes % 60L).toString().padStart(2, '0')}:$trailing"
}

@Composable
internal fun VolumeButton(player: PlayerUiSnapshot, onIntent: (PlayerIntent) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        PlayerButton(
            if (player.volume == 0f) Res.drawable.ic_muted else Res.drawable.ic_volume,
            Res.string.volume,
            { open = true },
        )
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            val label = stringResource(Res.string.volume)
            var adjustment by remember { mutableStateOf<Float?>(null) }
            Text(
                label,
                Modifier.padding(start = 16.dp),
                style = MaterialTheme.typography.labelLarge,
            )
            PlayerSlider(
                value = adjustment ?: player.volume,
                onValueChange = { adjustment = it },
                onValueChangeFinished = {
                    adjustment?.let { onIntent(PlayerIntent.SetVolume(it)) }
                    adjustment = null
                },
                modifier =
                    Modifier.width(192.dp).padding(horizontal = 16.dp).semantics {
                        contentDescription = label
                    },
            )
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
    val slider = rememberSliderState(value = value)
    SideEffect { slider.value = value }
    val interaction = remember { MutableInteractionSource() }
    val colors = VehicouleTheme.colors
    val sliderColors =
        SliderDefaults.colors(
            thumbColor = colors.fgPrimary,
            activeTrackColor = colors.fgPrimary,
            inactiveTrackColor = colors.trackInactive,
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
                interaction,
                enabled = enabled,
                colors = sliderColors,
                thumbSize = DpSize(4.dp, 24.dp),
            )
        },
        track = {
            SliderDefaults.Track(
                sliderState = it,
                modifier = Modifier.height(6.dp),
                enabled = enabled,
                colors = sliderColors,
                drawStopIndicator = null,
                thumbTrackGapSize = 4.dp,
            )
        },
    )
}
