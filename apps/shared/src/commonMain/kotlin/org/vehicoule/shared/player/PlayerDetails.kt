@file:OptIn(androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class)

package org.vehicoule.shared.player

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.resources.*
import org.vehicoule.shared.theme.VehicouleTheme

@Composable
internal fun PlayerMessage(message: StringResource, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Text(stringResource(message), color = VehicouleTheme.colors.fgSecondary)
    }
}

@Composable
internal fun QueueList(
    playback: PlaybackUi,
    listState: LazyListState,
    modifier: Modifier = Modifier,
) {
    val queue by playback.queue.collectAsState()
    if (queue.entries.isEmpty()) {
        PlayerMessage(Res.string.empty_queue, modifier)
        return
    }
    LazyColumn(
        modifier = modifier.fillMaxWidth(),
        state = listState,
        contentPadding = PaddingValues(vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(ListItemDefaults.SegmentedGap),
    ) {
        itemsIndexed(
            queue.entries,
            key = { _, row -> row.entryId.toString() },
            contentType = { _, _ -> "queue-entry" },
        ) { index, row ->
            val current = row.entryId == queue.currentEntryId
            val colors = VehicouleTheme.colors
            SegmentedListItem(
                selected = current,
                onClick = { playback.dispatch(PlayerIntent.JumpTo(row.entryId)) },
                shapes = ListItemDefaults.segmentedShapes(index, queue.entries.size),
                colors =
                    ListItemDefaults.segmentedColors(
                        containerColor = colors.bgSurface,
                        selectedContainerColor = colors.bgTonal,
                    ),
                content = {
                    Text(
                        row.track.title,
                        fontWeight = if (current) FontWeight.Bold else FontWeight.Normal,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                supportingContent = {
                    Text(
                        row.track.artists.joinToString(", "),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                leadingContent =
                    if (current) {
                        { Box(Modifier.size(6.dp).clip(CircleShape).background(colors.fgPrimary)) }
                    } else null,
            )
        }
    }
}

@Composable
internal fun LyricsPane(
    playback: PlaybackUi,
    player: PlayerUiSnapshot,
    modifier: Modifier = Modifier,
) {
    val track = player.track
    if (track == null) {
        PlayerMessage(Res.string.no_track, modifier)
        return
    }
    key(playback, track.id) {
        val lyrics by produceState<LyricsResult?>(null) { value = playback.lyrics(track.id) }
        when (val result = lyrics) {
            null -> PlayerMessage(Res.string.loading_lyrics, modifier)
            LyricsResult.Instrumental -> PlayerMessage(Res.string.instrumental, modifier)
            LyricsResult.Unavailable -> PlayerMessage(Res.string.no_lyrics, modifier)
            LyricsResult.Offline -> PlayerMessage(Res.string.offline, modifier)
            LyricsResult.Failed -> PlayerMessage(Res.string.lyrics_error, modifier)
            is LyricsResult.Text -> LyricsText(result, playback, player, modifier)
        }
    }
}

@Composable
private fun LyricsText(
    result: LyricsResult.Text,
    playback: PlaybackUi,
    player: PlayerUiSnapshot,
    modifier: Modifier,
) {
    val timed = remember(result.synced) { result.synced?.let(::parseTimedLyrics).orEmpty() }
    val lines =
        remember(result, timed) {
            if (timed.isEmpty()) result.plain.orEmpty().lines() else timed.map(TimedLyric::text)
        }
    if (lines.all(String::isBlank)) {
        PlayerMessage(Res.string.no_lyrics, modifier)
        return
    }
    val playhead = playback.playhead.collectAsState()
    val active by
        remember(timed, player.loadId, playhead) {
            derivedStateOf { timed.activeLineAt(player.scopedPosition(playhead).positionMs) }
        }
    val state = rememberLazyListState()
    LaunchedEffect(active) {
        if (active >= 0 && !state.isScrollInProgress) {
            state.animateScrollToItem((active - 1).coerceAtLeast(0))
        }
    }
    LazyColumn(
        modifier = modifier.fillMaxWidth(),
        state = state,
        contentPadding = PaddingValues(vertical = 20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        itemsIndexed(lines, contentType = { _, _ -> "lyric-line" }) { index, line ->
            val timestamp = timed.getOrNull(index)?.positionMs
            val loadId = player.loadId
            Text(
                line.ifEmpty { " " },
                modifier =
                    Modifier.fillMaxWidth()
                        .then(
                            if (timestamp == null || loadId == null) Modifier
                            else
                                Modifier.clickable {
                                    playback.dispatch(PlayerIntent.Seek(loadId, timestamp))
                                }
                        ),
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = if (active == index) FontWeight.Bold else FontWeight.Medium,
                color =
                    if (timed.isEmpty() || active == index) VehicouleTheme.colors.fgPrimary
                    else VehicouleTheme.colors.fgSecondary,
            )
        }
    }
}

@Composable
internal fun TrackTitle(
    track: PlayerTrack,
    modifier: Modifier = Modifier,
    compact: Boolean = false,
) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            track.title,
            style =
                if (compact) MaterialTheme.typography.titleSmall
                else MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.SemiBold,
            maxLines = if (compact) 1 else 2,
            overflow = TextOverflow.Ellipsis,
        )
        if (track.artists.isNotEmpty()) {
            Text(
                track.artists.joinToString(", "),
                color = VehicouleTheme.colors.fgSecondary,
                style =
                    if (compact) MaterialTheme.typography.bodySmall
                    else MaterialTheme.typography.bodyLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
internal fun PlayerProblem(problem: PlaybackProblem?) {
    val message =
        when (problem) {
            PlaybackProblem.Offline -> Res.string.offline
            PlaybackProblem.Unavailable -> Res.string.playback_unavailable
            PlaybackProblem.Failed -> Res.string.playback_error
            null -> return
        }
    Text(
        stringResource(message),
        Modifier.padding(vertical = 4.dp),
        color = VehicouleTheme.colors.fgSecondary,
    )
}
