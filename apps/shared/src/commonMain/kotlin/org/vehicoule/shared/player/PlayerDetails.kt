@file:OptIn(androidx.compose.material3.ExperimentalMaterial3ExpressiveApi::class)

package org.vehicoule.shared.player

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.jetbrains.compose.resources.DrawableResource
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource
import org.vehicoule.shared.resources.*
import org.vehicoule.shared.shell.Glyph
import org.vehicoule.shared.theme.VehicouleTheme

internal enum class TrackTitleSize {
    Compact,
    Docked,
    Hero,
}

@Composable
internal fun PlayerMessage(
    message: StringResource,
    modifier: Modifier = Modifier,
    icon: DrawableResource? = null,
    loading: Boolean = false,
) {
    val colors = VehicouleTheme.colors
    Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.padding(24.dp),
        ) {
            if (loading) {
                LoadingIndicator(color = colors.fgPrimary)
            } else if (icon != null) {
                CompositionLocalProvider(LocalContentColor provides colors.fgSecondary) {
                    Glyph(icon, modifier = Modifier.size(28.dp))
                }
            }
            Text(
                stringResource(message),
                style = MaterialTheme.typography.bodyMedium,
                color = colors.fgSecondary,
            )
        }
    }
}

@Composable
internal fun QueueList(
    playback: PlaybackUi,
    listState: LazyListState,
    modifier: Modifier = Modifier,
    idleContainerColor: Color = VehicouleTheme.colors.bgSurface,
    onCurrentClick: (() -> Unit)? = null,
) {
    val queue by playback.queue.collectAsState()
    val player by playback.player.collectAsState()
    if (queue.entries.isEmpty()) {
        PlayerMessage(Res.string.empty_queue, modifier, icon = Res.drawable.ic_queue)
        return
    }
    val colors = VehicouleTheme.colors
    val timeStyle =
        MaterialTheme.typography.labelMedium.merge(TextStyle(fontFeatureSettings = "tnum"))
    LazyColumn(
        modifier = modifier.fillMaxWidth(),
        state = listState,
        contentPadding = PaddingValues(vertical = 4.dp),
        verticalArrangement = Arrangement.spacedBy(ListItemDefaults.SegmentedGap),
    ) {
        itemsIndexed(
            queue.entries,
            key = { _, row -> row.entryId.toString() },
            contentType = { _, _ -> "queue-entry" },
        ) { index, row ->
            val current = row.entryId == queue.currentEntryId
            val liked = current && player.liked
            SegmentedListItem(
                selected = current,
                onClick = {
                    if (current && onCurrentClick != null) onCurrentClick()
                    else playback.dispatch(PlayerIntent.JumpTo(row.entryId))
                },
                shapes = ListItemDefaults.segmentedShapes(index, queue.entries.size),
                colors =
                    ListItemDefaults.segmentedColors(
                        containerColor = idleContainerColor,
                        selectedContainerColor = colors.bgTonal,
                        contentColor = colors.fgPrimary,
                        selectedContentColor = colors.fgPrimary,
                        supportingContentColor = colors.fgSecondary,
                        selectedSupportingContentColor = colors.fgSecondary,
                        trailingContentColor = colors.fgSecondary,
                        selectedTrailingContentColor = colors.fgSecondary,
                    ),
                content = {
                    Text(
                        row.track.title,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = if (current) FontWeight.Bold else FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                supportingContent = {
                    Text(
                        row.track.artists.joinToString(", "),
                        style = MaterialTheme.typography.bodySmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                leadingContent =
                    if (current) {
                        {
                            Box(
                                Modifier.size(6.dp).clip(CircleShape).background(colors.fgPrimary)
                            )
                        }
                    } else null,
                trailingContent =
                    if (liked || row.track.durationMs != null) {
                        {
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                if (liked) {
                                    CompositionLocalProvider(
                                        LocalContentColor provides colors.fgPrimary
                                    ) {
                                        Glyph(
                                            Res.drawable.ic_heart_filled,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    }
                                }
                                row.track.durationMs?.let { duration ->
                                    Text(formatPlaybackTime(duration), style = timeStyle)
                                }
                            }
                        }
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
        PlayerMessage(Res.string.no_track, modifier, icon = Res.drawable.ic_music)
        return
    }
    key(playback, track.id) {
        val lyrics by produceState<LyricsResult?>(null) { value = playback.lyrics(track.id) }
        when (val result = lyrics) {
            null -> PlayerMessage(Res.string.loading_lyrics, modifier, loading = true)
            LyricsResult.Instrumental ->
                PlayerMessage(Res.string.instrumental, modifier, icon = Res.drawable.ic_music)
            LyricsResult.Unavailable ->
                PlayerMessage(Res.string.no_lyrics, modifier, icon = Res.drawable.ic_lyrics)
            LyricsResult.Offline ->
                PlayerMessage(Res.string.offline, modifier, icon = Res.drawable.ic_lyrics)
            LyricsResult.Failed ->
                PlayerMessage(Res.string.lyrics_error, modifier, icon = Res.drawable.ic_lyrics)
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
        PlayerMessage(Res.string.no_lyrics, modifier, icon = Res.drawable.ic_lyrics)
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
        contentPadding = PaddingValues(vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        itemsIndexed(lines, contentType = { _, _ -> "lyric-line" }) { index, line ->
            val timestamp = timed.getOrNull(index)?.positionMs
            val loadId = player.loadId
            val isActive = timed.isEmpty() || active == index
            Text(
                line.ifEmpty { " " },
                modifier =
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .then(
                            if (timestamp == null || loadId == null) Modifier
                            else
                                Modifier.clickable {
                                    playback.dispatch(PlayerIntent.Seek(loadId, timestamp))
                                }
                        )
                        .padding(horizontal = 4.dp, vertical = 4.dp),
                style =
                    MaterialTheme.typography.headlineSmall.copy(
                        lineHeight = 32.sp,
                        letterSpacing = (-0.25).sp,
                    ),
                fontWeight = if (isActive) FontWeight.Bold else FontWeight.Medium,
                color =
                    if (isActive) VehicouleTheme.colors.fgPrimary
                    else VehicouleTheme.colors.fgSecondary,
            )
        }
    }
}

@Composable
internal fun TrackTitle(
    track: PlayerTrack,
    modifier: Modifier = Modifier,
    size: TrackTitleSize = TrackTitleSize.Hero,
) {
    val titleStyle =
        when (size) {
            TrackTitleSize.Compact -> MaterialTheme.typography.titleSmall
            TrackTitleSize.Docked ->
                MaterialTheme.typography.titleLarge.copy(
                    fontSize = 21.sp,
                    lineHeight = 26.sp,
                    letterSpacing = (-0.2).sp,
                )
            TrackTitleSize.Hero ->
                MaterialTheme.typography.headlineSmall.copy(
                    lineHeight = 30.sp,
                    letterSpacing = (-0.3).sp,
                )
        }
    val artistStyle =
        when (size) {
            TrackTitleSize.Compact -> MaterialTheme.typography.bodySmall
            TrackTitleSize.Docked -> MaterialTheme.typography.bodyMedium
            TrackTitleSize.Hero -> MaterialTheme.typography.bodyLarge
        }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            track.title,
            style = titleStyle,
            fontWeight = if (size == TrackTitleSize.Compact) FontWeight.SemiBold else FontWeight.Bold,
            maxLines = if (size == TrackTitleSize.Hero) 2 else 1,
            overflow = TextOverflow.Ellipsis,
        )
        if (track.artists.isNotEmpty()) {
            Text(
                track.artists.joinToString(", "),
                color = VehicouleTheme.colors.fgSecondary,
                style = artistStyle,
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
        style = MaterialTheme.typography.bodySmall,
        color = VehicouleTheme.colors.fgSecondary,
    )
}
