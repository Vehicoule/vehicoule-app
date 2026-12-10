@file:OptIn(
    androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class,
    androidx.compose.material3.ExperimentalMaterial3Api::class,
)

package org.vehicoule.shared.player

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.resources.*
import org.vehicoule.shared.shell.MiniPlayerShape
import org.vehicoule.shared.shell.ShellSurfaceShape
import org.vehicoule.shared.theme.VehicouleTheme

internal enum class PlayerPage {
    Artwork,
    Queue,
    Lyrics,
}

internal enum class MiniPlayerGesture {
    Open,
    Next,
    Previous,
}

internal fun miniPlayerGesture(dx: Float, dy: Float, threshold: Float): MiniPlayerGesture? =
    when {
        abs(dx) >= threshold && abs(dx) > abs(dy) ->
            if (dx < 0f) MiniPlayerGesture.Next else MiniPlayerGesture.Previous
        dy <= -threshold && abs(dy) > abs(dx) -> MiniPlayerGesture.Open
        else -> null
    }

@Composable
internal fun MiniPlayer(
    playback: PlaybackUi,
    artwork: ImageBitmap?,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val player by playback.player.collectAsState()
    val track = player.track
    if (track == null && playback.queue.collectAsState().value.entries.isEmpty()) return
    val open by rememberUpdatedState(onOpen)
    var drag by remember(track?.id) { mutableStateOf(Offset.Zero) }
    val colors = VehicouleTheme.colors
    Row(
        modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            Modifier.weight(1f)
                .heightIn(min = 64.dp)
                .offset {
                    IntOffset(
                        (drag.x * .22f).roundToInt(),
                        (drag.y.coerceAtMost(0f) * .22f).roundToInt(),
                    )
                }
                .clip(MiniPlayerShape)
                .background(colors.bgSurface)
                .border(1.dp, colors.borderChrome, MiniPlayerShape)
                .pointerInput(playback, track?.id) {
                    val threshold = 40.dp.toPx()
                    detectDragGestures(
                        onDragStart = { drag = Offset.Zero },
                        onDragCancel = { drag = Offset.Zero },
                        onDragEnd = {
                            val gesture = miniPlayerGesture(drag.x, drag.y, threshold)
                            drag = Offset.Zero
                            when (gesture) {
                                MiniPlayerGesture.Open -> open()
                                MiniPlayerGesture.Next -> playback.dispatch(PlayerIntent.Next)
                                MiniPlayerGesture.Previous ->
                                    playback.dispatch(PlayerIntent.Previous)
                                null -> Unit
                            }
                        },
                    ) { change, delta ->
                        change.consume()
                        drag += delta
                    }
                },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                Modifier.weight(1f)
                    .heightIn(min = 64.dp)
                    .clickable(
                        onClickLabel = stringResource(Res.string.open_player),
                        onClick = onOpen,
                    )
                    .padding(start = 8.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                MiniArtwork(playback, player, artwork)
                if (track == null)
                    Text(
                        stringResource(Res.string.queue),
                        style = MaterialTheme.typography.titleSmall,
                    )
                else TrackTitle(track, Modifier.weight(1f), compact = true)
            }
            LikeButton(player, playback::dispatch)
        }
        PlayButton(player, playback::dispatch, size = 56.dp, enabled = true)
    }
}

@Composable
private fun MiniArtwork(playback: PlaybackUi, player: PlayerUiSnapshot, artwork: ImageBitmap?) {
    val playhead = playback.playhead.collectAsState()
    val colors = VehicouleTheme.colors
    Box(
        Modifier.size(48.dp)
            .drawWithCache {
                val strokeWidth = 2.dp.toPx()
                val stroke = Stroke(strokeWidth, cap = StrokeCap.Round)
                val outline =
                    Path().apply {
                        addRoundRect(
                            RoundRect(
                                Rect(
                                    strokeWidth,
                                    strokeWidth,
                                    size.width - strokeWidth,
                                    size.height - strokeWidth,
                                ),
                                CornerRadius(10.dp.toPx()),
                            )
                        )
                    }
                val perimeter = PathMeasure().apply { setPath(outline, true) }
                val segment = Path()
                onDrawBehind {
                    drawPath(outline, colors.trackInactive, style = stroke)
                    val sample = player.scopedPosition(playhead)
                    val duration = sample.durationMs ?: player.track?.durationMs ?: 0L
                    if (duration > 0 && sample.positionMs > 0) {
                        val progress = (sample.positionMs.toFloat() / duration).coerceIn(0f, 1f)
                        segment.reset()
                        perimeter.getSegment(0f, perimeter.length * progress, segment)
                        drawPath(segment, colors.fgPrimary, style = stroke)
                    }
                }
            }
            .padding(5.dp)
    ) {
        PlayerArtwork(artwork, RoundedCornerShape(7.dp), Modifier.fillMaxSize())
    }
}

@Composable
internal fun PlayerSheet(
    playback: PlaybackUi,
    artwork: ImageBitmap?,
    queueState: LazyListState,
    page: PlayerPage,
    onPage: (PlayerPage) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = VehicouleTheme.colors
    val sheet =
        rememberBottomSheetState(
            initialValue = SheetValue.Hidden,
            enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded),
        )
    val player by playback.player.collectAsState()
    val canPlay = player.track != null || playback.queue.collectAsState().value.entries.isNotEmpty()
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheet,
        shape = ShellSurfaceShape,
        containerColor = colors.bgCanvas,
        contentColor = colors.fgPrimary,
        scrimColor = colors.backdropVeil,
        dragHandle = null,
    ) {
        BoxWithConstraints(Modifier.fillMaxWidth().fillMaxHeight().padding(horizontal = 24.dp)) {
            val short = maxHeight < 580.dp
            val scrolling = maxHeight < 460.dp
            Column(
                Modifier.widthIn(max = 500.dp)
                    .fillMaxSize()
                    .align(Alignment.TopCenter)
                    .then(
                        if (scrolling) Modifier.verticalScroll(rememberScrollState()) else Modifier
                    ),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    PlayerButton(Res.drawable.ic_collapse, Res.string.collapse_player, onDismiss)
                    Text(
                        stringResource(
                            when (page) {
                                PlayerPage.Artwork -> Res.string.now_playing
                                PlayerPage.Queue -> Res.string.queue
                                PlayerPage.Lyrics -> Res.string.lyrics
                            }
                        ),
                        style = MaterialTheme.typography.titleSmall,
                        color = colors.fgSecondary,
                    )
                }
                Box(
                    (if (scrolling) Modifier.height(216.dp) else Modifier.weight(1f))
                        .fillMaxWidth()
                        .padding(vertical = if (short) 4.dp else 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    when (page) {
                        PlayerPage.Artwork ->
                            BoxWithConstraints(
                                Modifier.fillMaxSize(),
                                contentAlignment = Alignment.Center,
                            ) {
                                val side = minOf(maxWidth, maxHeight, 420.dp)
                                PlayerArtwork(
                                    artwork,
                                    RoundedCornerShape(14.dp),
                                    Modifier.size(side),
                                )
                            }
                        PlayerPage.Queue -> QueueList(playback, queueState, Modifier.fillMaxSize())
                        PlayerPage.Lyrics -> LyricsPane(playback, player, Modifier.fillMaxSize())
                    }
                }
                player.track?.let { track ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        TrackTitle(track, Modifier.weight(1f), compact = short)
                        LikeButton(player, playback::dispatch)
                    }
                }
                PlayerProblem(player.problem)
                SeekSlider(playback, player)
                Spacer(Modifier.height(if (short) 0.dp else 8.dp))
                TransportControls(
                    player,
                    playback::dispatch,
                    playSize = if (short) 52.dp else 64.dp,
                    canPlay = canPlay,
                )
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    PlaybackModes(player, playback::dispatch)
                    Spacer(Modifier.weight(1f))
                    PlayerToggle(
                        Res.drawable.ic_queue,
                        Res.string.queue,
                        page == PlayerPage.Queue,
                    ) {
                        onPage(
                            if (page == PlayerPage.Queue) PlayerPage.Artwork else PlayerPage.Queue
                        )
                    }
                    PlayerToggle(
                        Res.drawable.ic_lyrics,
                        Res.string.lyrics,
                        page == PlayerPage.Lyrics,
                    ) {
                        onPage(
                            if (page == PlayerPage.Lyrics) PlayerPage.Artwork else PlayerPage.Lyrics
                        )
                    }
                }
            }
        }
    }
}

@Composable
internal fun DockedPlayer(
    playback: PlaybackUi,
    artwork: ImageBitmap?,
    queueState: LazyListState,
    expanded: Boolean,
    queue: Boolean,
    lyrics: Boolean,
    onExpand: () -> Unit,
    onQueue: () -> Unit,
    onLyrics: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val player by playback.player.collectAsState()
    val canPlay = player.track != null || playback.queue.collectAsState().value.entries.isNotEmpty()
    BoxWithConstraints(modifier.fillMaxHeight()) {
        val scrolling = maxHeight < 520.dp
        Column(
            Modifier.fillMaxSize()
                .then(
                    if (expanded && scrolling) Modifier.verticalScroll(rememberScrollState())
                    else Modifier
                ),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (expanded) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        stringResource(if (queue) Res.string.queue else Res.string.now_playing),
                        Modifier.weight(1f),
                        style = MaterialTheme.typography.titleMedium,
                    )
                    PlayerButton(Res.drawable.ic_panel, Res.string.collapse_player, onExpand)
                }
                Box(
                    (if (scrolling) Modifier.height(240.dp) else Modifier.weight(1f))
                        .fillMaxWidth(),
                    contentAlignment = if (queue) Alignment.TopCenter else Alignment.Center,
                ) {
                    if (queue) {
                        QueueList(playback, queueState, Modifier.fillMaxSize())
                    } else if (player.track == null) {
                        PlayerMessage(Res.string.no_track)
                    } else {
                        BoxWithConstraints(
                            Modifier.fillMaxSize().padding(vertical = 12.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            PlayerArtwork(
                                artwork,
                                RoundedCornerShape(14.dp),
                                Modifier.size(minOf(maxWidth, maxHeight)),
                            )
                        }
                    }
                }
                player.track?.let { track ->
                    Row(
                        Modifier.fillMaxWidth().padding(top = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        TrackTitle(track, Modifier.weight(1f))
                        LikeButton(player, playback::dispatch)
                    }
                }
                PlayerProblem(player.problem)
                SeekSlider(playback, player)
                TransportControls(player, playback::dispatch, canPlay = canPlay)
                HorizontalDivider(
                    Modifier.padding(top = 12.dp, bottom = 4.dp),
                    color = VehicouleTheme.colors.borderSubtle,
                )
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    PlaybackModes(player, playback::dispatch)
                    Spacer(Modifier.weight(1f))
                    PlayerToggle(Res.drawable.ic_queue, Res.string.queue, queue, onQueue)
                    PlayerToggle(Res.drawable.ic_lyrics, Res.string.lyrics, lyrics, onLyrics)
                    VolumeButton(player, playback::dispatch)
                }
            } else {
                Column(
                    Modifier.fillMaxWidth().verticalScroll(rememberScrollState()),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    PlayerButton(Res.drawable.ic_panel, Res.string.open_player, onExpand)
                    player.track?.let { track ->
                        Spacer(Modifier.height(16.dp))
                        PlayerArtwork(
                            artwork,
                            RoundedCornerShape(10.dp),
                            Modifier.fillMaxWidth().aspectRatio(1f),
                        )
                        Text(
                            track.title,
                            Modifier.padding(top = 8.dp),
                            style = MaterialTheme.typography.titleSmall,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.Center,
                        )
                        Spacer(Modifier.height(16.dp))
                    }
                    PlayButton(player, playback::dispatch, size = 52.dp, enabled = canPlay)
                    PreviousButton(playback::dispatch, enabled = player.track != null)
                    NextButton(playback::dispatch, enabled = player.track != null)
                    LikeButton(player, playback::dispatch)
                    PlayerToggle(Res.drawable.ic_lyrics, Res.string.lyrics, lyrics, onLyrics)
                    VolumeButton(player, playback::dispatch)
                }
            }
        }
    }
}
