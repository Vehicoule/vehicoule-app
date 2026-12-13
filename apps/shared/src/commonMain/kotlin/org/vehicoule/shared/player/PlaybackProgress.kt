@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package org.vehicoule.shared.player

import androidx.compose.animation.core.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.onSizeChanged
import kotlin.time.TimeSource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import kotlin.math.abs
import kotlin.math.sin

import org.vehicoule.shared.theme.VehicouleTheme

@Composable
fun PlaybackProgress(ui: PlaybackUi, player: PlayerUiSnapshot, label: String) {
    val sample by ui.playhead.collectAsState()
    val matching = sample.takeIf { it.loadId == player.loadId }
    val duration = matching?.durationMs?.takeIf { it > 0 } ?: player.track?.durationMs ?: 0L
    var widthPx by remember { mutableIntStateOf(0) }
    val target = matching?.positionMs ?: 0L
    val playing = player.state == TransportState.Playing
    val loadId = player.loadId?.takeUnless { it == 0uL }
    val canSeek = duration > 0 && loadId != null
    val slider = remember(player.loadId, player.track?.id) { SliderState(0f) }
    var dragging by remember(slider) { mutableStateOf(false) }
    var pending by remember(slider) { mutableStateOf<Long?>(null) }
    LaunchedEffect(pending) {
        if (pending != null) {
            kotlinx.coroutines.delay(450)
            pending = null
        }
    }
    LaunchedEffect(slider, target, duration, playing, dragging, pending, widthPx) {
        if (dragging || duration <= 0) return@LaunchedEffect
        pending?.let {
            if (abs(it - target) <= 1000L) pending = null
            return@LaunchedEffect
        }
        val start = TimeSource.Monotonic.markNow()
        val previous = (slider.value * duration).toLong()
        if (!playing || abs(previous - target) > 550L) slider.value = target.toFloat() / duration
        if (!playing || matching == null) return@LaunchedEffect
        val step = (duration / (2L * widthPx.coerceAtLeast(1))).coerceIn(16L, 64L)
        while (!dragging && !slider.isDragging) {
            val elapsed = start.elapsedNow().inWholeMilliseconds.coerceAtMost(550L)
            val next = (target + elapsed).coerceAtMost(duration)
            slider.value = maxOf(slider.value, next.toFloat() / duration)
            if (elapsed >= 550L || next == duration) break
            kotlinx.coroutines.delay(step)
        }
    }
    val seconds by
        remember(slider, duration) { derivedStateOf { (slider.value * duration).toLong() / 1000 } }
    val colors = SliderDefaults.colors(inactiveTrackColor = VehicouleTheme.colors.trackInactive)
    var focused by remember { mutableStateOf(false) }
    val interactions = remember { MutableInteractionSource() }
    Slider(
        state = slider,
        interactionSource = interactions,
        thumb = {
            SliderDefaults.Thumb(
                interactionSource = interactions,
                isVertical = false,
                enabled = canSeek,
                colors = colors,
                thumbSize = DpSize(8.dp, 44.dp),
            )
        },
        onValueChange = {
            dragging = true
            slider.value = it
        },
        modifier =
            Modifier.onFocusChanged { focused = it.isFocused }
                .onSizeChanged { widthPx = it.width }
                .semantics {
                    contentDescription = label
                    stateDescription = formatTime(seconds * 1000)
                },
        enabled = canSeek,
        track = { state ->
            PlaybackTrack(state, colors, canSeek, playing && !dragging && !focused)
        },
        onValueChangeFinished = {
            val seek = (slider.value * duration).toLong()
            pending = seek
            dragging = false
            if (canSeek && loadId != null) ui.dispatch(PlayerIntent.Seek(loadId, seek))
        },
        colors = colors,
    )
    TimeLabels(seconds, duration)
}

@Composable
private fun TimeLabels(seconds: Long, duration: Long) {
    val c = VehicouleTheme.colors
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        for (ms in listOf(seconds * 1000, duration)) Text(
            formatTime(ms),
            style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
            color = c.fgSecondary,
        )
    }
}

@Composable
private fun PlaybackTrack(
    state: SliderState,
    colors: SliderColors,
    enabled: Boolean,
    moving: Boolean,
) {
    val wave = moving && enabled && !state.isDragging
    val amplitude = animateFloatAsState(if (wave) 1f else 0f, tween(220), label = "Wave height")
    var phase by remember { mutableFloatStateOf(0f) }
    LaunchedEffect(wave) {
        if (!wave) return@LaunchedEffect
        var last = withFrameNanos { it }
        while (true) {
            val now = withFrameNanos { it }
            phase = (phase + (now - last) / 1_600_000_000f) % 1f
            last = now
        }
    }
    val flat = !wave && amplitude.value == 0f
    val rail by
        animateDpAsState(if (state.isDragging) 9.dp else 4.dp, tween(140), label = "Scrub width")
    SliderDefaults.Track(
        sliderState = state,
        enabled = enabled,
        colors = if (flat) colors else colors.copy(activeTrackColor = Color.Transparent),
        drawStopIndicator = { point ->
            with(SliderDefaults) {
                drawStopIndicator(
                    point,
                    TrackStopIndicatorSize,
                    if (enabled) colors.activeTrackColor else colors.disabledActiveTrackColor,
                )
            }
        },
        modifier =
            Modifier.height(rail)
                .then(
                    if (flat) Modifier
                    else
                        Modifier.drawWithCache {
                            val path = Path()
                            val stroke =
                                Stroke(
                                    width = maxOf(size.height, 6.dp.toPx()),
                                    cap = StrokeCap.Round,
                                )
                            val r = stroke.width / 2
                            val period = 30.dp.toPx()
                            val rtl = layoutDirection == LayoutDirection.Rtl
                            val gap = 10.dp.toPx() // 6 dp clearance plus half the 8 dp handle
                            val peak = 2.6.dp.toPx()
                            onDrawWithContent {
                                drawContent()
                                val end = size.width * state.value - gap - r
                                if (end <= r) return@onDrawWithContent
                                val height = peak * amplitude.value
                                val shift = phase
                                path.rewind()
                                var x = r
                                while (true) {
                                    val taper =
                                        (minOf(x - r, end - x) / (period * .25f)).coerceIn(0f, 1f)
                                    val y =
                                        center.y +
                                            height * taper * sin((x / period - shift) * 6.2831855f)
                                    val dx = if (rtl) size.width - x else x
                                    if (x == r) path.moveTo(dx, y) else path.lineTo(dx, y)
                                    if (x >= end) break
                                    x = minOf(end, x + period / 24)
                                }
                                drawPath(path, colors.activeTrackColor, style = stroke)
                            }
                        }
                ),
    )
}

fun formatTime(ms: Long): String {
    val seconds = ms.coerceAtLeast(0) / 1000
    fun Long.twoDigits() = toString().padStart(2, '0')
    val minutes = if (seconds >= 3600) "${seconds / 3600}:${(seconds / 60 % 60).twoDigits()}" else (seconds / 60).toString()
    return "$minutes:${(seconds % 60).twoDigits()}"
}
