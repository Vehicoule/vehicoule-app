package org.vehicoule.shared.player

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import org.vehicoule.shared.theme.VehicouleTheme

@Composable
fun TrackPages(
    ui: PlaybackUi,
    track: PlayerTrack,
    modifier: Modifier,
    content: @Composable (PlayerTrack) -> Unit,
) {
    val queue by ui.queue.collectAsState()
    val entries = queue.entries
    val current = queue.currentEntryId
    val index = entries.indexOfFirst { it.entryId == current }
    if (index < 0 || entries[index].track.id != track.id) {
        Box(modifier) { content(track) }
        return
    }

    val pager = rememberPagerState(initialPage = index) { entries.size }
    LaunchedEffect(pager, current, entries) {
        if (pager.currentPage != index || pager.currentPageOffsetFraction != 0f) {
            pager.scrollToPage(index)
        }
        snapshotFlow { pager.settledPage }.collectLatest { page ->
            val row = entries.getOrNull(page) ?: return@collectLatest
            // A reordered queue can invalidate a settled page before composition catches up.
            val latest = ui.queue.value
            if (page != index && latest.currentEntryId == current &&
                latest.entries.getOrNull(page)?.entryId == row.entryId
            ) {
                ui.dispatch(PlayerIntent.JumpTo(row.entryId))
                // Rust may reject a jump without emitting a new snapshot.
                val changed = withTimeoutOrNull(1500) { ui.queue.first { it != latest } }
                if (changed == null && !pager.isScrollInProgress && ui.queue.value == latest) {
                    pager.scrollToPage(index)
                }
            }
        }
    }
    HorizontalPager(
        state = pager,
        modifier = modifier,
        key = { entries[it].entryId.toLong() },
        pageSpacing = 2.dp,
        verticalAlignment = Alignment.CenterVertically,
    ) { page -> content(entries[page].track) }
}

@Composable
fun PlaybackRing(playback: PlaybackUi, player: PlayerUiSnapshot, modifier: Modifier = Modifier) {
    val track = player.track ?: return
    val playhead = playback.playhead.collectAsState()
    val colors = VehicouleTheme.colors
    CircularProgressIndicator(
        progress = {
            val sample = playhead.value
            val duration = sample.durationMs?.takeIf { it > 0 } ?: track.durationMs
            // A restored paused track and its saved position both have a null load ID.
            if (sample.loadId == player.loadId && duration != null && duration > 0) {
                (sample.positionMs.toFloat() / duration).coerceIn(0f, 1f)
            } else {
                0f
            }
        },
        modifier = modifier.size(68.dp),
        color = colors.fgPrimary,
        trackColor = colors.trackInactive,
    )
}
