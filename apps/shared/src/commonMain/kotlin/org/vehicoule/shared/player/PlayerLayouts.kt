@file:OptIn(
    androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class,
    androidx.compose.material3.ExperimentalMaterial3Api::class,
)

package org.vehicoule.shared.player

import androidx.compose.animation.core.animateFloatAsState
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
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BottomSheetDefaults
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.resources.*
import org.vehicoule.shared.theme.VehicouleTheme

private val MiniPlayerShape = RoundedCornerShape(18.dp)
private val AlbumArtworkShape = RoundedCornerShape(14.dp)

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
                .heightIn(min = 60.dp)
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
                    .heightIn(min = 60.dp)
                    .clickable(
                        onClickLabel = stringResource(Res.string.open_player),
                        onClick = onOpen,
                    )
                    .padding(start = 8.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                MiniArtwork(playback, player, artwork, boxSize = 44.dp)
                if (track == null)
                    Text(
                        stringResource(Res.string.queue),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                else TrackTitle(track, Modifier.weight(1f), size = TrackTitleSize.Compact)
            }
            LikeButton(player, playback::dispatch, size = 48.dp, iconSize = 22.dp)
            Spacer(Modifier.width(2.dp))
        }
        PlayButton(player, playback::dispatch, size = 56.dp, enabled = true)
    }
}

@Composable
internal fun MiniArtwork(
    playback: PlaybackUi,
    player: PlayerUiSnapshot,
    artwork: ImageBitmap?,
    modifier: Modifier = Modifier,
    boxSize: Dp = 44.dp,
) {
    val playhead = playback.playhead.collectAsState()
    val colors = VehicouleTheme.colors
    val outerRadius = if (boxSize >= 52.dp) 14.dp else 11.dp
    val inset = 4.dp
    val innerRadius = (outerRadius - 3.dp).coerceAtLeast(6.dp)
    Box(
        modifier
            .size(boxSize)
            .drawWithCache {
                val strokeWidth = 2.5.dp.toPx()
                val stroke = Stroke(strokeWidth, cap = StrokeCap.Round)
                val half = strokeWidth / 2f
                val left = half
                val top = half
                val right = size.width - half
                val bottom = size.height - half
                val r = outerRadius.toPx().coerceAtMost((right - left) / 2f)
                val cx = (left + right) / 2f
                // Sweep clockwise starting at 12 o'clock (top center).
                val outline =
                    Path().apply {
                        moveTo(cx, top)
                        lineTo(right - r, top)
                        arcTo(Rect(right - 2f * r, top, right, top + 2f * r), -90f, 90f, false)
                        lineTo(right, bottom - r)
                        arcTo(
                            Rect(right - 2f * r, bottom - 2f * r, right, bottom),
                            0f,
                            90f,
                            false,
                        )
                        lineTo(left + r, bottom)
                        arcTo(Rect(left, bottom - 2f * r, left + 2f * r, bottom), 90f, 90f, false)
                        lineTo(left, top + r)
                        arcTo(Rect(left, top, left + 2f * r, top + 2f * r), 180f, 90f, false)
                        lineTo(cx, top)
                        close()
                    }
                val perimeter = PathMeasure().apply { setPath(outline, false) }
                val segment = Path()
                onDrawBehind {
                    drawPath(outline, colors.trackInactive, style = stroke)
                    val sample = player.scopedPosition(playhead)
                    val duration = sample.durationMs ?: player.track?.durationMs ?: 0L
                    if (duration > 0 && sample.positionMs > 0) {
                        val progress = (sample.positionMs.toFloat() / duration).coerceIn(0f, 1f)
                        segment.reset()
                        perimeter.getSegment(0f, perimeter.length * progress, segment, true)
                        drawPath(segment, colors.fgPrimary, style = stroke)
                    }
                }
            }
            .padding(inset)
    ) {
        PlayerArtwork(
            artwork,
            RoundedCornerShape(innerRadius),
            Modifier.fillMaxSize(),
            border = null,
            placeholderIconSize = 18.dp,
        )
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
    val isPlaying = player.state == TransportState.Playing
    val artworkScale by
        animateFloatAsState(
            targetValue = if (isPlaying) 1f else 0.94f,
            animationSpec = MaterialTheme.motionScheme.defaultSpatialSpec(),
        )
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheet,
        shape = BottomSheetDefaults.ExpandedShape,
        containerColor = colors.bgCanvas,
        contentColor = colors.fgPrimary,
        scrimColor = colors.backdropVeil,
        dragHandle = { BottomSheetDefaults.DragHandle(color = colors.trackInactive) },
    ) {
        BoxWithConstraints(
            Modifier.fillMaxWidth()
                .fillMaxHeight()
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom))
                .padding(horizontal = 24.dp)
                .padding(bottom = 12.dp)
        ) {
            val short = maxHeight < 600.dp
            val scrolling = maxHeight < 480.dp
            Column(
                Modifier.widthIn(max = 480.dp)
                    .fillMaxSize()
                    .align(Alignment.TopCenter)
                    .then(
                        if (scrolling) Modifier.verticalScroll(rememberScrollState()) else Modifier
                    ),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Row(
                    Modifier.fillMaxWidth().padding(bottom = if (short) 4.dp else 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    PlayerButton(
                        Res.drawable.ic_collapse,
                        Res.string.collapse_player,
                        onDismiss,
                        size = 44.dp,
                        iconSize = 22.dp,
                        tonal = true,
                    )
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                        if (page != PlayerPage.Artwork) {
                            Text(
                                stringResource(
                                    if (page == PlayerPage.Queue) Res.string.queue
                                    else Res.string.lyrics
                                ),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = colors.fgPrimary,
                            )
                        }
                    }
                    Spacer(Modifier.size(44.dp))
                }
                Box(
                    (if (scrolling) Modifier.height(220.dp) else Modifier.weight(1f))
                        .fillMaxWidth()
                        .padding(vertical = if (short) 4.dp else 10.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    when (page) {
                        PlayerPage.Artwork ->
                            BoxWithConstraints(
                                Modifier.fillMaxSize(),
                                contentAlignment = Alignment.Center,
                            ) {
                                val side = minOf(maxWidth, maxHeight, 380.dp)
                                PlayerArtwork(
                                    artwork,
                                    AlbumArtworkShape,
                                    Modifier.size(side).graphicsLayer {
                                        scaleX = artworkScale
                                        scaleY = artworkScale
                                    },
                                    placeholderIconSize = 40.dp,
                                )
                            }
                        PlayerPage.Queue -> QueueList(playback, queueState, Modifier.fillMaxSize())
                        PlayerPage.Lyrics -> LyricsPane(playback, player, Modifier.fillMaxSize())
                    }
                }
                Column(
                    Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(if (short) 6.dp else 12.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    player.track?.let { track ->
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            TrackTitle(
                                track,
                                Modifier.weight(1f),
                                size = if (short) TrackTitleSize.Compact else TrackTitleSize.Hero,
                            )
                            LikeButton(
                                player,
                                playback::dispatch,
                                size = 44.dp,
                                iconSize = 22.dp,
                                tonal = true,
                            )
                        }
                    }
                    PlayerProblem(player.problem)
                    SeekSlider(playback, player)
                    TransportCluster(
                        player,
                        playback::dispatch,
                        playHeight = if (short) 56.dp else 72.dp,
                        playWidth = if (short) 56.dp else 72.dp,
                        canPlay = canPlay,
                    )
                    PlayerViewBar(
                        queueSelected = page == PlayerPage.Queue,
                        lyricsSelected = page == PlayerPage.Lyrics,
                        onQueue = {
                            onPage(
                                if (page == PlayerPage.Queue) PlayerPage.Artwork
                                else PlayerPage.Queue
                            )
                        },
                        onLyrics = {
                            onPage(
                                if (page == PlayerPage.Lyrics) PlayerPage.Artwork
                                else PlayerPage.Lyrics
                            )
                        },
                        compact = short,
                        modifier = Modifier.padding(top = if (short) 2.dp else 4.dp),
                    )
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
    val isPlaying = player.state == TransportState.Playing
    val artworkScale by
        animateFloatAsState(
            targetValue = if (isPlaying) 1f else 0.95f,
            animationSpec = MaterialTheme.motionScheme.defaultSpatialSpec(),
        )
    val colors = VehicouleTheme.colors
    BoxWithConstraints(modifier.fillMaxHeight()) {
        val short = maxHeight < 620.dp
        val scrolling = maxHeight < 450.dp
        if (expanded) {
            Column(
                Modifier.fillMaxSize()
                    .then(if (scrolling) Modifier.verticalScroll(rememberScrollState()) else Modifier),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Row(
                    Modifier.fillMaxWidth().height(40.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(Modifier.weight(1f)) {
                        if (queue) {
                            Text(
                                stringResource(Res.string.queue),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = colors.fgPrimary,
                            )
                        }
                    }
                    PlayerButton(
                        Res.drawable.ic_panel_collapse,
                        Res.string.collapse_player,
                        onExpand,
                        size = 40.dp,
                        iconSize = 18.dp,
                        tonal = true,
                    )
                }
                Box(
                    (if (scrolling) Modifier.height(176.dp) else Modifier.weight(1f))
                        .fillMaxWidth()
                        .padding(vertical = if (short) 8.dp else 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    when {
                        queue -> QueueList(playback, queueState, Modifier.fillMaxSize())
                        player.track == null ->
                            PlayerMessage(
                                Res.string.no_track,
                                Modifier.fillMaxSize(),
                                icon = Res.drawable.ic_music,
                            )
                        else ->
                            BoxWithConstraints(
                                Modifier.fillMaxSize(),
                                contentAlignment = Alignment.Center,
                            ) {
                                val side = minOf(maxWidth, maxHeight, 312.dp)
                                PlayerArtwork(
                                    artwork,
                                    AlbumArtworkShape,
                                    Modifier.size(side).graphicsLayer {
                                        scaleX = artworkScale
                                        scaleY = artworkScale
                                    },
                                    placeholderIconSize = 36.dp,
                                )
                            }
                    }
                }
                Column(
                    Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(if (short) 6.dp else 10.dp),
                ) {
                    player.track?.let { track ->
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            TrackTitle(
                                track,
                                Modifier.weight(1f),
                                size = if (short) TrackTitleSize.Compact else TrackTitleSize.Docked,
                            )
                            LikeButton(
                                player,
                                playback::dispatch,
                                size = 40.dp,
                                iconSize = 20.dp,
                                tonal = true,
                            )
                        }
                    }
                    PlayerProblem(player.problem)
                    SeekSlider(playback, player)
                    TransportCluster(
                        player,
                        playback::dispatch,
                        playHeight = if (short) 52.dp else 60.dp,
                        playWidth = if (short) 52.dp else 60.dp,
                        canPlay = canPlay,
                    )
                }
                Spacer(Modifier.height(if (short) 10.dp else 14.dp))
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    PlayerViewBar(
                        queueSelected = queue,
                        lyricsSelected = lyrics,
                        onQueue = onQueue,
                        onLyrics = onLyrics,
                        compact = true,
                    )
                    VolumeButton(player, playback::dispatch, size = 40.dp)
                }
            }
        } else {
            val railScrolling = maxHeight < 440.dp
            Column(
                Modifier.fillMaxSize()
                    .then(
                        if (railScrolling) Modifier.verticalScroll(rememberScrollState())
                        else Modifier
                    ),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                PlayerButton(
                    Res.drawable.ic_panel_expand,
                    Res.string.open_player,
                    onExpand,
                    size = 44.dp,
                    iconSize = 18.dp,
                    tonal = true,
                )
                if (player.track != null) {
                    Spacer(Modifier.height(12.dp))
                    MiniArtwork(
                        playback = playback,
                        player = player,
                        artwork = artwork,
                        boxSize = 48.dp,
                        modifier =
                            Modifier.clip(RoundedCornerShape(12.dp))
                                .clickable(
                                    onClickLabel = stringResource(Res.string.open_player),
                                    onClick = onExpand,
                                ),
                    )
                }
                Box(
                    if (railScrolling) Modifier.padding(vertical = 12.dp) else Modifier.weight(1f),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        PreviousButton(
                            playback::dispatch,
                            enabled = player.track != null,
                            size = 40.dp,
                            iconSize = 24.dp,
                        )
                        PlayButton(player, playback::dispatch, size = 48.dp, enabled = canPlay)
                        NextButton(
                            playback::dispatch,
                            enabled = player.track != null,
                            size = 40.dp,
                            iconSize = 24.dp,
                        )
                    }
                }
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    LikeButton(
                        player,
                        playback::dispatch,
                        size = 40.dp,
                        iconSize = 20.dp,
                        tonal = true,
                    )
                    PlayerToggle(
                        Res.drawable.ic_lyrics,
                        Res.string.lyrics,
                        lyrics,
                        onLyrics,
                        checkedIcon = Res.drawable.ic_lyrics_filled,
                        size = 40.dp,
                        iconSize = 20.dp,
                        tonal = true,
                    )
                    VolumeButton(player, playback::dispatch, size = 40.dp)
                }
            }
        }
    }
}
