package org.vehicoule

import androidx.compose.animation.core.AnimationSpec
import androidx.compose.foundation.gestures.AnchoredDraggableState
import androidx.compose.foundation.gestures.animateTo
import androidx.compose.foundation.gestures.snapTo
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.Icon
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlinx.coroutines.flow.collectLatest
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.formatTime
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.player.PlayerTrack
import org.vehicoule.shared.player.QueueRow
import org.vehicoule.shared.player.QueueUiSnapshot
import org.vehicoule.shared.player.RepeatMode
import org.vehicoule.shared.theme.VehicouleTheme

@Composable
internal fun PlayerQueue(
    ui: PlaybackUi,
    drag: AnchoredDraggableState<Position>,
    px: Float,
    modifier: Modifier,
    onSelected: () -> Unit,
) {
    val queue by ui.queue.collectAsState()
    val player = ui.player.collectAsState()
    val repeat by remember(player) { derivedStateOf { player.value.repeat } }
    val entries = remember(queue, repeat) { queue.upcoming(repeat) }
    val rows = remember(entries.firstOrNull()?.entryId) { LazyListState() }
    val likes = produceState<Map<String, Boolean>>(emptyMap(), ui, entries, rows) {
        snapshotFlow {
            rows.layoutInfo.visibleItemsInfo.mapNotNullTo(mutableSetOf<String>()) { item ->
                entries.getOrNull(item.index)?.track?.id
            }
        }.collectLatest { ids ->
            value = value.filterKeys { it in ids }
            if (ids.isNotEmpty()) ui.queueLikes(ids).collect { value = it }
        }
    }
    val motion = MaterialTheme.motionScheme.defaultSpatialSpec<Float>()
    val connection = remember(drag, px, motion) { QueueScrollConnection(drag, px, motion) }
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val colors = VehicouleTheme.colors

    LazyColumn(
        modifier = modifier.padding(horizontal = 12.dp)
            .clip(MaterialTheme.shapes.large)
            .drawWithCache {
                val fade = Brush.verticalGradient(
                    listOf(Color.Transparent, colors.bgCanvas.copy(alpha = 0.75f)),
                    startY = (size.height - (bottom + 14.dp).toPx()).coerceAtLeast(0f),
                    endY = size.height,
                )
                onDrawWithContent {
                    drawContent()
                    if (rows.canScrollForward) drawRect(fade)
                }
            }
            .nestedScroll(connection),
        state = rows,
        contentPadding = PaddingValues(bottom = bottom + 12.dp),
        verticalArrangement = Arrangement.spacedBy(ListItemDefaults.SegmentedGap),
    ) {
        if (entries.isEmpty()) {
            item {
                Text(stringResource(R.string.queue_end), Modifier.padding(24.dp), color = colors.fgSecondary)
            }
        }
        itemsIndexed(entries, key = { _, row -> row.entryId.toLong() }) { index, row ->
            val track = row.track
            val liked by remember(likes, track.id) { derivedStateOf { likes.value[track.id] } }
            SegmentedListItem(
                selected = false,
                onClick = {
                    ui.dispatch(PlayerIntent.JumpTo(row.entryId))
                    onSelected()
                },
                shapes = ListItemDefaults.segmentedShapes(index, entries.size),
                colors = ListItemDefaults.segmentedColors(
                    containerColor = colors.row,
                    contentColor = colors.fgPrimary,
                    supportingContentColor = colors.fgSecondary,
                    trailingContentColor = colors.fgSecondary,
                ),
                leadingContent = {
                    PlayerArtwork(track, Modifier.size(56.dp).clip(MaterialTheme.shapes.medium))
                },
                supportingContent = if (track.artists.isEmpty()) null else {
                    { QueueMetadata(track) }
                },
                trailingContent = {
                    val checked = liked == true
                    IconToggleButton(
                        checked = checked,
                        onCheckedChange = { ui.dispatch(PlayerIntent.SetLiked(track.id, it)) },
                        enabled = liked != null,
                    ) {
                        Icon(
                            painterResource(if (checked) R.drawable.ic_favorite else R.drawable.ic_favorite_outline),
                            stringResource(if (checked) R.string.unlike else R.string.like),
                            tint = if (checked) colors.fgPrimary else colors.fgSecondary,
                        )
                    }
                },
            ) {
                Text(
                    track.title,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Medium,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun QueueMetadata(track: PlayerTrack) {
    val artists = track.artists.joinToString()
    val duration = track.durationMs?.takeIf { it > 0 }
    Text(
        if (duration == null) artists else artists + "  ·  " + formatTime(duration),
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

private fun QueueUiSnapshot.upcoming(repeat: RepeatMode): List<QueueRow> {
    val index = entries.indexOfFirst { it.entryId == currentEntryId }
    val remaining = entries.drop(index + 1)
    return if (repeat == RepeatMode.All && index > 0) remaining + entries.take(index) else remaining
}

// Expand before scrolling the list. On the way back, only consume the overscroll up to Cover.
private class QueueScrollConnection(
    private val drag: AnchoredDraggableState<Position>,
    private val distance: Float,
    private val motion: AnimationSpec<Float>,
) : NestedScrollConnection {
    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
        if (source != NestedScrollSource.UserInput || available.y >= 0f) return Offset.Zero
        return Offset(0f, drag.dispatchRawDelta(available.y))
    }

    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
        if (source != NestedScrollSource.UserInput || available.y <= 0f) return Offset.Zero
        val toCover = (-drag.requireOffset()).coerceAtLeast(0f)
        return Offset(0f, drag.dispatchRawDelta(available.y.coerceAtMost(toCover)))
    }

    override suspend fun onPreFling(available: Velocity): Velocity {
        val offset = drag.requireOffset()
        if (offset <= -distance || offset >= 0f) {
            val reached = if (offset <= -distance) Position.Queue else Position.Cover
            if (drag.settledValue != reached) drag.snapTo(reached)
            return Velocity.Zero
        }
        val open = if (abs(available.y) > 350f) available.y < 0f else offset < -distance / 2
        drag.animateTo(if (open) Position.Queue else Position.Cover, motion)
        return Velocity(0f, available.y)
    }
}
