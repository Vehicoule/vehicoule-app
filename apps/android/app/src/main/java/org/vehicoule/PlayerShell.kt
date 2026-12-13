package org.vehicoule

import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.*
import androidx.compose.ui.res.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.vehicoule.shared.player.*
import org.vehicoule.shared.theme.VehicouleTheme

internal enum class Position {
    Queue,
    Cover,
    Mini,
}

internal class Travel(val drag: AnchoredDraggableState<Position>, val distance: Float) {
    val progress
        get() = 1f - (drag.requireOffset() / distance).coerceIn(0f, 1f)
}

@Composable
internal fun PlayerShell(ui: PlaybackUi?) {
    val act = LocalContext.current as MainActivity
    val scope = rememberCoroutineScope()
    val lightBars = VehicouleTheme.colors.bgCanvas.luminance() > .5f
    val view = LocalView.current
    val playerState = ui?.player?.collectAsState()
    val hasTrack = playerState?.value?.track != null
    // Taps travel the full screen. Keep their timing independent of drag settling.
    val motion = remember { tween<Float>(420, easing = EaseInOutSine) }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
        val available = maxHeight - bottom
        val height = (available - 335.dp).coerceIn(220.dp, 610.dp)
        val px = with(LocalDensity.current) { (height - minOf(326.dp, height - 64.dp)).toPx() }
        val distance =
            with(LocalDensity.current) {
                (maxHeight - bottom - 64.dp - 68.dp).toPx().coerceAtLeast(1f)
            }
        var settled by rememberSaveable { mutableStateOf(Position.Mini) }
        fun stops(position: Position) = DraggableAnchors {
            Position.Queue at -px
            Position.Cover at 0f
            if (position != Position.Queue) Position.Mini at distance
        }
        val drag = remember(px, distance) { AnchoredDraggableState(settled, stops(settled)) }
        val travel = remember(drag) { Travel(drag, distance) }
        LaunchedEffect(drag, drag.settledValue) {
            settled = drag.settledValue
            snapshotFlow { drag.isAnimationRunning }.first { !it }
            withFrameNanos {}
            val target = stops(settled)
            if (
                drag.anchors != target &&
                    drag.settledValue == settled &&
                    !drag.isAnimationRunning &&
                    drag.requireOffset() == target.positionOf(settled)
            )
                drag.updateAnchors(target, settled)
        }
        val open: () -> Unit =
            remember(drag) {
                {
                    scope.launch { drag.animateTo(Position.Cover, motion) }
                    Unit
                }
            }
        val showing by remember(travel) { derivedStateOf { travel.progress > .95f } }
        LaunchedEffect(view, showing, lightBars, hasTrack) {
            withFrameNanos {}
            androidx.core.view.WindowCompat.getInsetsController(act.window, view)
                .isAppearanceLightStatusBars = lightBars && !(showing && hasTrack)
        }
        val full by
            remember(travel) {
                derivedStateOf { travel.progress >= 1f && drag.settledValue != Position.Mini }
            }
        val mini by
            remember(travel) {
                derivedStateOf { travel.progress <= 0f && drag.settledValue == Position.Mini }
            }

        Box(
            Modifier.fillMaxSize()
                .drawWithContent { if (!full || !hasTrack) drawContent() }
                .then(if (!mini && hasTrack) Modifier.clearAndSetSemantics {} else Modifier)
        ) {
            AndroidShell(miniPlayer = {
                if (ui != null) MiniPlayer(ui, travel, open)
            })
        }
        if (ui != null)
            CompositionLocalProvider(LocalArtworkPlayback provides ui) {
                if (!mini && hasTrack)
                    FullPlayer(ui, drag, height, px, travel) {
                        scope.launch {
                            if (drag.anchors.positionOf(Position.Mini).isNaN())
                                drag.updateAnchors(stops(Position.Cover), Position.Cover)
                            drag.animateTo(Position.Mini, motion)
                        }
                    }
            }
    }
}

@Composable
internal fun Modifier.miniSlide(travel: Travel, stop: () -> Unit): Modifier {
    val motion = MaterialTheme.motionScheme.defaultSpatialSpec<Float>()
    val scope = rememberCoroutineScope()
    val drag = travel.drag
    return pointerInput(travel, stop, motion) {
        val threshold = 44.dp.toPx()
        val fling = 340.dp.toPx()
        val tracker = androidx.compose.ui.input.pointer.util.VelocityTracker()
        var down = 0f
        var opened = false
        var settling: kotlinx.coroutines.Job? = null
        fun settle(target: Position) {
            settling = scope.launch { drag.animateTo(target, motion) }
        }
        detectVerticalDragGestures(
            onDragStart = {
                settling?.cancel()
                tracker.resetTracking()
                opened = false
                down = 0f
            },
            onVerticalDrag = { change, delta ->
                tracker.addPosition(change.uptimeMillis, change.position)
                val used = drag.dispatchRawDelta(delta.coerceAtLeast(-drag.requireOffset()))
                if (travel.progress > .02f) opened = true
                down = (down + delta - used).coerceAtLeast(0f)
            },
            onDragCancel = { settle(Position.Mini) },
            onDragEnd = {
                val velocity = tracker.calculateVelocity().y
                val open = travel.progress > .42f && velocity < fling || velocity < -fling
                if (!opened && down > threshold && travel.progress == 0f) stop()
                else settle(if (open) Position.Cover else Position.Mini)
            },
        )
    }
}
