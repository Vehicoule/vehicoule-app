@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package org.vehicoule

import androidx.activity.compose.BackHandler
import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CornerSize
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.*
import androidx.compose.ui.res.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt
import kotlinx.coroutines.launch
import org.vehicoule.shared.player.*
import org.vehicoule.shared.player.RepeatMode
import org.vehicoule.shared.theme.GraphiteColors
import org.vehicoule.shared.theme.VehicouleTheme

// Every visual phase is a function of one drag fraction, including when reversing mid-gesture.
private class Expansion(val progress: Float) {
    fun phase(a: Float, b: Float): Float {
        val t = ((progress - a) / (b - a)).coerceIn(0f, 1f)
        return t * t * (3 - 2 * t)
    }

    val emerge = phase(.015f, .37f)
    val spread = phase(.018f, .205f)
    val shade = phase(.058f, .080f)
    val dock = phase(.016f, .128f)
    val expand = phase(.12f, .72f)
    val inset = 12.dp * (1 - phase(.055f, .258f))
    val shape =
        androidx.compose.foundation.shape.RoundedCornerShape(
            16.dp * (1 - progress) + 13.dp * (spread - expand)
        )
}

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
internal fun FullPlayer(
    ui: PlaybackUi,
    drag: AnchoredDraggableState<Position>,
    height: Dp,
    px: Float,
    travel: Travel,
    close: () -> Unit,
) {
    val player by ui.player.collectAsState()
    val track = player.track ?: return

    val c = VehicouleTheme.colors
    val scope = rememberCoroutineScope()
    val motion = MaterialTheme.motionScheme.defaultSpatialSpec<Float>()

    var lyrics by rememberSaveable { mutableStateOf(false) }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
        // Preserve touch targets in a short window by scrolling the bounded player viewport.
        val viewport = maxOf(maxHeight, 615.dp + bottom)
        val short = viewport > maxHeight
        val queueOpen = drag.settledValue == Position.Queue
        val lift by remember(drag) { derivedStateOf { drag.requireOffset().coerceIn(-px, 0f) } }
        val fraction = travel.progress
        val animation = Expansion(fraction)
        with(animation) {
            val opening = phase(.085f, .32f)
            val visibleHeight =
                68.dp +
                    (height - 68.dp) * progress +
                    44.dp * phase(.05f, .26f) * (1 - phase(.26f, .80f))
            val underlay = (maxHeight - visibleHeight) * (1f - opening)
            // Keep the seek thumb clear of the gesture bar as the transport enters.
            val room =
                viewport -
                    bottom -
                    visibleHeight - with(LocalDensity.current) { lift.toDp() } -
                    with(LocalDensity.current) { travel.distance.toDp() } * (1f - progress)
            val seekAlpha = ((room - 104.dp) / 30.dp).coerceIn(0f, 1f)
            val optionsAlpha = ((room - 166.dp) / 38.dp).coerceIn(0f, 1f)
            val shell =
                androidx.compose.ui.graphics.lerp(c.bgSurface, c.bgCanvas, phase(.085f, .20f))
            val spatial =
                MaterialTheme.motionScheme.defaultSpatialSpec<androidx.compose.ui.geometry.Rect>()
            val bounds = remember(spatial) { BoundsTransform { _, _ -> spatial } }
            fun go(to: Position) {
                scope.launch { drag.animateTo(to, motion) }
            }
            val back: () -> Unit = {
                when {
                    lyrics -> lyrics = false
                    queueOpen -> go(Position.Cover)
                    else -> close()
                }
            }
            BackHandler(onBack = back)
            val gesture =
                Modifier.anchoredDraggable(
                    drag,
                    Orientation.Vertical,
                    enabled = !lyrics,
                    flingBehavior =
                        AnchoredDraggableDefaults.flingBehavior(drag, animationSpec = motion),
                )
            if (progress < .38f)
                Box(
                    Modifier.align(Alignment.BottomCenter)
                        .fillMaxWidth()
                        .height(bottom + 64.dp)
                        .graphicsLayer { alpha = phase(0f, .085f) * (1f - phase(.24f, .38f)) }
                        .background(c.bgCanvas)
                )
            if (progress < 1f)
                Box(
                    Modifier.fillMaxSize()
                        .graphicsLayer { alpha = .30f * phase(0f, .29f) }
                        .background(Color.Black)
                )
            SharedTransitionLayout(
                Modifier.fillMaxSize()
                    .then(gesture)
                    .graphicsLayer {
                        translationY = drag.requireOffset().coerceIn(0f, travel.distance)
                        alpha = phase(0f, .009f)
                    }
                    .padding(horizontal = inset)
                    .clip(shape)
            ) {
                Box(
                    Modifier.fillMaxSize()
                        .padding(end = 80.dp * (1 - dock), bottom = underlay)
                        .background(shell, shape)
                )
                AnimatedContent(
                    lyrics,
                    transitionSpec = { fadeIn() togetherWith fadeOut() },
                    label = "Lyrics",
                ) { reading ->
                    val transition = this
                    val lyricsButton: @Composable () -> Unit = {
                        LyricsButton(
                            reading,
                            Modifier.sharedElement(
                                rememberSharedContentState("lyrics"),
                                transition,
                                boundsTransform = bounds,
                            ),
                        ) {
                            lyrics = !reading
                        }
                    }
                    val artHeight =
                        if (reading) (viewport - 155.dp - bottom).coerceAtLeast(0.dp)
                        else visibleHeight + with(LocalDensity.current) { lift.toDp() }
                    val collapse = (-lift / px).coerceIn(0f, 1f)
                    // Keep the queue viewport stable until the cover starts revealing rows.
                    val pageHeight =
                        if (reading || lift < 0f) viewport else viewport - height + artHeight
                    val overflow = if(short) Modifier.verticalScroll(rememberScrollState()) else Modifier
                    Column(Modifier.fillMaxWidth().then(overflow).height(pageHeight)) {
                        Box(Modifier.fillMaxWidth().height(artHeight + 53.dp)) {
                            Box(
                                Modifier.fillMaxWidth()
                                    .height(artHeight)
                                    .clip(
                                        MaterialTheme.shapes.extraLarge.copy(
                                            topStart = CornerSize(0.dp),
                                            topEnd = CornerSize(0.dp),
                                        )
                                    )
                            ) {
                                Cover(
                                    ui,
                                    player,
                                    reading,
                                    collapse,
                                    this@BoxWithConstraints.maxWidth,
                                )
                                Column(
                                    Modifier.fillMaxSize()
                                        .graphicsLayer {
                                            alpha = phase(.46f, .80f)
                                            translationY = -12.dp.toPx() * (1f - expand)
                                        }
                                        .statusBarsPadding()
                                        .padding(horizontal = 16.dp, vertical = 8.dp)
                                ) {
                                    Row(
                                        Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                                    ) {
                                        if (reading)
                                            PlayerArtwork(
                                                track,
                                                Modifier.size(52.dp)
                                                    .clip(MaterialTheme.shapes.medium),
                                            )
                                        else
                                            FilledTonalIconButton(
                                                back,
                                                modifier =
                                                    Modifier.size(
                                                        IconButtonDefaults.mediumContainerSize()
                                                    ),
                                                shapes =
                                                    IconButtonDefaults.shapes(
                                                        IconButtonDefaults.mediumRoundShape,
                                                        IconButtonDefaults.mediumPressedShape,
                                                    ),
                                                colors =
                                                    IconButtonDefaults.filledTonalIconButtonColors(
                                                        containerColor = c.bgSurface,
                                                        contentColor = c.fgPrimary,
                                                    ),
                                            ) {
                                                PlayerIcon(
                                                    R.drawable.ic_expand_more,
                                                    R.string.player_down,
                                                    24,
                                                )
                                            }
                                        if (reading) {
                                            Column(Modifier.weight(1f)) {
                                                TrackHeading(track, true)
                                            }
                                            lyricsButton()
                                        } else {
                                            Spacer(Modifier.weight(1f))
                                            PlayerSave(ui, track.id)
                                        }
                                    }
                                    if (reading) PlayerLyrics(track.id, player.loadId, ui)
                                }
                            }
                            Transport(
                                ui,
                                player,
                                Modifier.align(Alignment.BottomCenter)
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp)
                                    .sharedElement(
                                        rememberSharedContentState("transport"),
                                        transition,
                                        boundsTransform = bounds,
                                    ),
                            )
                        }
                        Column(
                            Modifier.graphicsLayer {
                                    alpha = seekAlpha
                                    translationY = 6.dp.toPx() * (1 - expand)
                                }
                                .padding(horizontal = 20.dp)
                                .padding(top = 8.dp)
                                .sharedElement(
                                    rememberSharedContentState("seek"),
                                    transition,
                                    boundsTransform = bounds,
                                )
                        ) {
                            PlaybackProgress(ui, player, stringResource(R.string.player_seek))
                        }
                        if (!reading) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .graphicsLayer { alpha = optionsAlpha }
                                    .padding(horizontal = 20.dp, vertical = 14.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                lyricsButton()
                                Spacer(Modifier.weight(1f))
                                PlayerToggle(
                                    player.shuffle,
                                    { ui.dispatch(PlayerIntent.ToggleShuffle) },
                                    R.drawable.ic_shuffle,
                                    R.string.player_shuffle,
                                )
                                PlayerToggle(
                                    player.repeat != RepeatMode.Off,
                                    { ui.dispatch(PlayerIntent.CycleRepeat) },
                                    if (player.repeat == RepeatMode.One) R.drawable.ic_repeat_one
                                    else R.drawable.ic_repeat,
                                    if (player.repeat == RepeatMode.One) R.string.player_one
                                    else R.string.player_repeat,
                                    true,
                                )
                            }
                            PlayerQueue(
                                ui,
                                drag,
                                px,
                                Modifier.weight(1f)
                                    .requiredWidth(this@BoxWithConstraints.maxWidth)
                                    .graphicsLayer { alpha = phase(.455f, .66f) },
                            ) {
                                go(Position.Cover)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun LyricsButton(reading: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = VehicouleTheme.colors
    val buttonSize = ButtonDefaults.MediumContainerHeight
    val source = remember { MutableInteractionSource() }
    FilledTonalButton(
        onClick = onClick,
        interactionSource = source,
        modifier = modifier.height(buttonSize),
        shapes = ButtonDefaults.shapesFor(buttonSize),
        contentPadding = ButtonDefaults.contentPaddingFor(buttonSize),
        colors =
            ButtonDefaults.filledTonalButtonColors(
                containerColor = if (reading) c.bgStrong else source.playerFill(),
                contentColor = if (reading) c.fgOnStrong else c.fgPrimary,
            ),
    ) {
        Icon(
            painterResource(R.drawable.ic_lyrics),
            null,
            Modifier.size(ButtonDefaults.iconSizeFor(buttonSize)),
        )
        Spacer(Modifier.width(ButtonDefaults.iconSpacingFor(buttonSize)))
        Text(
            stringResource(if (reading) R.string.close_words else R.string.flow_lyrics),
            style = ButtonDefaults.textStyleFor(buttonSize),
        )
    }
}

@Composable
private fun Expansion.Cover(
    ui: PlaybackUi,
    player: PlayerUiSnapshot,
    reading: Boolean,
    collapse: Float,
    width: Dp,
) {
    val c = VehicouleTheme.colors
    val track = player.track ?: return
    val grow = spread
    val start = 24.dp + 44.dp * (1 - phase(.078f, .30f))
    val end = (width - inset * 2 - 60.dp).coerceAtLeast(0.dp) * (1 - grow)
    val pad = 8.dp * (1 - dock)
    Box(Modifier.fillMaxSize()) {
        Box(
            Modifier.fillMaxSize()
                .padding(
                    start = pad,
                    top = pad,
                    bottom = pad,
                    end = end,
                )
                .clip(androidx.compose.foundation.shape.RoundedCornerShape(8.dp * (1 - grow)))
        ) {
            PlayerArtwork(track, Modifier.fillMaxSize(), true)
            Box(
                Modifier.fillMaxSize()
                    .graphicsLayer { alpha = phase(0f, .048f) }
                    .background(
                        Brush.verticalGradient(
                            if (reading)
                                listOf(
                                    GraphiteColors.bgCanvas.copy(.64f),
                                    GraphiteColors.bgCanvas.copy(.74f),
                                    GraphiteColors.bgCanvas.copy(.59f),
                                    GraphiteColors.bgCanvas.copy(.85f),
                                )
                            else
                                listOf(
                                    GraphiteColors.bgCanvas.copy(.42f),
                                    Color.Transparent,
                                    GraphiteColors.bgCanvas.copy(
                                        .57f * maxOf(collapse, 1 - emerge)
                                    ),
                                    GraphiteColors.bgCanvas.copy(.65f),
                                    GraphiteColors.bgCanvas.copy(.86f),
                                )
                        )
                    )
            )
        }
        // Feather the growing image into one backdrop for the whole title.
        // Keep that backdrop until the image reaches the trailing edge.
        if (!reading && spread > 0f && spread < 1f) {
            val backdrop =
                androidx.compose.ui.graphics.lerp(
                    c.bgSurface,
                    GraphiteColors.bgCanvas,
                    phase(.04f, .092f),
                )
            Box(
                Modifier.fillMaxSize().padding(end = 80.dp * (1 - dock)).clip(shape).drawWithCache {
                    val reveal = phase(.09f, .205f)
                    val right = size.width - end.toPx() + 80.dp.toPx() * (1f - dock)
                    val fadeStart = 52.dp.toPx() * (1f - shade)
                    val brush =
                        Brush.horizontalGradient(
                            listOf(backdrop.copy(alpha = 0f), backdrop),
                            startX = fadeStart + (right - 80.dp.toPx()).coerceAtLeast(0f) * reveal,
                            endX = start.toPx() * (1f - reveal) + right * reveal,
                        )
                    val opacity = phase(.018f, .045f) * (1 - phase(.165f, .205f))
                    onDrawBehind { drawRect(brush, alpha = opacity) }
                }
            )
        }
        if (!reading)
            Row(
                Modifier.align(Alignment.BottomStart)
                    .fillMaxWidth()
                    .padding(
                        start = start,
                        end = 21.dp + 61.dp * (1 - phase(.245f, .52f)),
                        bottom = 6.dp + 74.dp * emerge,
                    ),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    TrackHeading(track, false, collapse, expand, shade)
                }
                Box(Modifier.width(56.dp)) {
                    PlayerToggle(
                        player.liked,
                        {
                            ui.dispatch(PlayerIntent.SetLiked(track.id, it))
                        },
                        if (player.liked) R.drawable.ic_favorite
                        else R.drawable.ic_favorite_outline,
                        if (player.liked) R.string.unlike else R.string.like,
                        appearance = phase(.045f, .095f),
                    )
                }
            }
    }
}

@Composable
private fun Expansion.Transport(ui: PlaybackUi, player: PlayerUiSnapshot, modifier: Modifier) {
    val c = VehicouleTheme.colors
    Row(
        modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Row(
            Modifier.graphicsLayer {
                    alpha = phase(.18f, .222f)
                    translationX = -9.dp.toPx() * (1f - emerge)
                    scaleX = .70f + .30f * phase(.158f, .28f)
                    scaleY = scaleX
                }
                .background(
                    c.bgCanvas,
                    androidx.compose.foundation.shape.CircleShape,
                )
                .padding(5.dp),
            horizontalArrangement = Arrangement.spacedBy(ButtonGroupDefaults.ConnectedSpaceBetween),
        ) {
            listOf(false, true).forEach { next ->
                val source = remember { MutableInteractionSource() }
                FilledTonalIconButton(
                    {
                        ui.dispatch(if (next) PlayerIntent.Next else PlayerIntent.Previous)
                    },
                    interactionSource = source,
                    modifier =
                        Modifier.size(
                            IconButtonDefaults.mediumContainerSize(
                                IconButtonDefaults.IconButtonWidthOption.Wide
                            )
                        ),
                    shapes =
                        IconButtonDefaults.shapes(
                            if (next) ButtonGroupDefaults.connectedTrailingButtonShape
                            else ButtonGroupDefaults.connectedLeadingButtonShape,
                            if (next) ButtonGroupDefaults.connectedTrailingButtonPressShape
                            else ButtonGroupDefaults.connectedLeadingButtonPressShape,
                        ),
                    colors =
                        IconButtonDefaults.filledTonalIconButtonColors(
                            containerColor = source.playerFill(),
                            contentColor = c.fgPrimary,
                        ),
                ) {
                    PlayerIcon(
                        if (next) R.drawable.ic_skip_next else R.drawable.ic_skip_previous,
                        if (next) R.string.player_next else R.string.player_prev,
                        24,
                    )
                }
            }
        }
        val pause = player.toggleWillPause
        val playFill = c.bgStrong
        Box(
            Modifier.size(106.dp).graphicsLayer {
                scaleX = .64f + .36f * expand
                scaleY = scaleX
                translationY = -34.dp.toPx() * (1f - emerge)
                translationX = 23.dp.toPx() * (1f - expand)
            },
            contentAlignment = Alignment.Center,
        ) {
            OutlinedIconToggleButton(
                checked = pause,
                border = BorderStroke(5.dp, c.bgCanvas),
                onCheckedChange = { ui.dispatch(PlayerIntent.TogglePlayback) },
                modifier = Modifier.fillMaxSize(),
                shapes =
                    IconButtonDefaults.toggleableShapes(
                        IconButtonDefaults.largeRoundShape,
                        IconButtonDefaults.largePressedShape,
                        if (expand >= 1f) IconButtonDefaults.largeSquareShape
                        else
                            androidx.compose.foundation.shape.RoundedCornerShape(
                                53.dp - 25.dp * expand
                            ),
                    ),
                colors =
                    IconButtonDefaults.filledIconToggleButtonColors(
                        containerColor = playFill,
                        contentColor = c.fgOnStrong,
                        checkedContainerColor = playFill,
                        checkedContentColor = c.fgOnStrong,
                    ),
            ) {
                PlayerIcon(
                    if (pause) R.drawable.ic_pause else R.drawable.ic_play_arrow,
                    if (pause) R.string.pause else R.string.play,
                    (50 - 18 * expand).roundToInt(),
                )
            }
            if (progress < .23f)
                PlaybackRing(
                    ui,
                    player,
                    Modifier.graphicsLayer {
                        alpha = 1 - phase(.025f, .23f)
                        scaleX = 106f / 68f
                        scaleY = scaleX
                    },
                )
        }
    }
}

@Composable
private fun TrackHeading(
    track: PlayerTrack,
    small: Boolean,
    collapse: Float = 0f,
    grow: Float = 1f,
    shade: Float = 1f,
) {
    val size =
        if (small) 17f
        else 16f + ((if (track.title.length > 20) 30f else 48f - 16f * collapse) - 16f) * grow
    val ink = GraphiteColors.fgPrimary
    val mini = VehicouleTheme.colors
    val titleColor = androidx.compose.ui.graphics.lerp(mini.fgPrimary, ink, shade)
    val artistColor = androidx.compose.ui.graphics.lerp(mini.fgSecondary, ink.copy(.81f), shade)
    Text(
        track.title,
        color = titleColor,
        fontWeight = FontWeight((500 + 200 * grow).roundToInt()),
        fontSize = size.sp,
        lineHeight = (size + 8 - 5 * grow).sp,
        letterSpacing = if (small) 0.sp else (-1.6f * grow).sp,
        maxLines = if (small || collapse > .4f) 1 else 3,
        overflow = TextOverflow.Ellipsis,
    )
    Text(
        track.artists.joinToString(),
        Modifier.padding(top = if (small) 0.dp else 5.dp * grow),
        color = artistColor,
        fontSize = if (small) 14.sp else (14 + 5 * grow).sp,
        fontWeight = FontWeight.Medium,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
private fun MutableInteractionSource.playerFill(): Color {
    val c = VehicouleTheme.colors
    return if (c.bgSurface == Color.White && collectIsPressedAsState().value) c.bgTonal
    else c.bgSurface
}

@Composable
private fun PlayerToggle(
    active: Boolean,
    change: (Boolean) -> Unit,
    icon: Int,
    label: Int,
    square: Boolean = false,
    appearance: Float = 1f,
) {
    val c = VehicouleTheme.colors
    val round = IconButtonDefaults.mediumRoundShape
    val rect = IconButtonDefaults.mediumSquareShape
    val source = remember { MutableInteractionSource() }
    FilledTonalIconToggleButton(
        active,
        change,
        interactionSource = source,
        modifier = Modifier.size(IconButtonDefaults.mediumContainerSize()),
        shapes =
            IconButtonDefaults.toggleableShapes(
                if (square) rect else round,
                IconButtonDefaults.mediumPressedShape,
                if (square) round else rect,
            ),
        colors =
            IconButtonDefaults.filledTonalIconToggleButtonColors(
                containerColor = source.playerFill().copy(alpha = appearance),
                contentColor =
                    androidx.compose.ui.graphics.lerp(c.fgSecondary, c.fgPrimary, appearance),
                checkedContainerColor = c.bgStrong.copy(alpha = appearance),
                checkedContentColor =
                    androidx.compose.ui.graphics.lerp(c.fgPrimary, c.fgOnStrong, appearance),
            ),
    ) {
        Icon(
            painterResource(icon),
            stringResource(label),
            Modifier.size(IconButtonDefaults.mediumIconSize),
        )
    }
}

@Composable
private fun PlayerIcon(icon: Int, label: Int, size: Int) {
    Icon(painterResource(icon), stringResource(label), Modifier.size(size.dp))
}
