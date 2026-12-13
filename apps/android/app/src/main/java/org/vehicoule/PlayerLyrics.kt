package org.vehicoule

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListLayoutInfo
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.vehicoule.shared.player.LyricsResult
import org.vehicoule.shared.player.PlaybackUi
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.player.TimedLyric
import org.vehicoule.shared.player.activeLineAt
import org.vehicoule.shared.player.parseTimedLyrics
import org.vehicoule.shared.theme.GraphiteColors

private sealed interface LyricsContent {
    data class Lines(val text: List<String>, val timing: List<TimedLyric>) : LyricsContent
    data class Message(val resource: Int) : LyricsContent
}

private fun LyricsResult.content(): LyricsContent = when (this) {
    LyricsResult.Instrumental -> LyricsContent.Message(R.string.lyrics_instrumental)
    LyricsResult.Unavailable -> LyricsContent.Message(R.string.lyrics_unavailable)
    LyricsResult.Offline -> LyricsContent.Message(R.string.lyrics_offline)
    LyricsResult.Failed -> LyricsContent.Message(R.string.lyrics_failed)
    is LyricsResult.Text -> {
        val timing = parseTimedLyrics(synced.orEmpty()).filter { it.text.isNotBlank() }
        val text = timing.map { it.text }.ifEmpty { plain.orEmpty().lines().filter { it.isNotBlank() } }
        if (text.isEmpty()) LyricsContent.Message(R.string.lyrics_unavailable)
        else LyricsContent.Lines(text, timing)
    }
}

@Composable
internal fun PlayerLyrics(trackId: String, loadId: ULong?, playback: PlaybackUi) {
    key(playback, trackId) {
        val content by produceState<LyricsContent?>(null) {
            val result = playback.lyrics(trackId)
            value = withContext(Dispatchers.Default) { result.content() }
        }
        Box(
            Modifier.fillMaxSize().padding(top = 8.dp, bottom = 42.dp),
            contentAlignment = Alignment.Center,
        ) {
            when (val lyrics = content) {
                null -> CircularProgressIndicator(color = GraphiteColors.fgPrimary)
                is LyricsContent.Message -> Text(
                    stringResource(lyrics.resource),
                    color = GraphiteColors.fgPrimary,
                    style = MaterialTheme.typography.titleMedium,
                )
                is LyricsContent.Lines -> key(loadId) { LyricList(lyrics, loadId, playback) }
            }
        }
    }
}

private const val ResumeFollowingMs = 3_500L
private const val SeekTimeoutMs = 1_500L

@Composable
private fun LyricList(lyrics: LyricsContent.Lines, loadId: ULong?, ui: PlaybackUi) {
    val list = rememberLazyListState()
    val lines = lyrics.timing
    val timed = lines.isNotEmpty()
    val manual = remember { mutableStateOf(false) }
    var seeking by remember { mutableStateOf<Int?>(null) }
    val active = remember { mutableIntStateOf(-1) }
    if (timed) {
        LaunchedEffect(ui, loadId) {
            ui.playhead.collect { head ->
                if (head.loadId == loadId) {
                    active.intValue = lines.activeLineAt(head.positionMs)
                }
            }
        }
        LaunchedEffect(list) {
            list.interactionSource.interactions.collectLatest { event ->
                when (event) {
                    is DragInteraction.Start -> {
                        manual.value = true
                        seeking = null
                    }
                    is DragInteraction.Stop, is DragInteraction.Cancel -> {
                        snapshotFlow { list.isScrollInProgress }.first { !it }
                        delay(ResumeFollowingMs)
                        manual.value = false
                    }
                }
            }
        }
        LaunchedEffect(seeking) {
            val target = seeking ?: return@LaunchedEffect
            // A rejected seek must not leave following disabled.
            withTimeoutOrNull(SeekTimeoutMs) { snapshotFlow { active.intValue }.first { it == target } }
            seeking = null
        }
        LaunchedEffect(list) {
            var initial = true
            snapshotFlow {
                val height = list.layoutInfo.viewportSize.height
                if (manual.value || seeking != null || height == 0) null
                else active.intValue.coerceAtLeast(0) to -(height * .35f).toInt()
            }.collectLatest { target ->
                if (target == null) return@collectLatest
                val (index, offset) = target
                if (initial) list.scrollToItem(index, offset)
                else list.animateScrollToItem(index, offset)
                initial = false
            }
        }
    }
    LazyColumn(
        Modifier.fillMaxSize(),
        state = list,
        contentPadding = PaddingValues(top = 32.dp, bottom = if (timed) 0.dp else 32.dp),
    ) {
        itemsIndexed(lyrics.text) { index, line ->
            val emphasis by remember(active, manual, index) {
                derivedStateOf {
                    when {
                        !timed || manual.value || index == active.intValue -> 1f
                        index < active.intValue -> .39f
                        index == active.intValue + 1 -> .79f
                        else -> .55f
                    }
                }
            }
            val opacity by animateFloatAsState(emphasis, label = "Lyric emphasis")
            val seek = if (!timed || loadId == null || loadId == 0uL) Modifier else Modifier.clickable {
                seeking = index
                manual.value = false
                ui.dispatch(PlayerIntent.Seek(loadId, lines[index].positionMs))
            }
            Text(
                line,
                Modifier.fillMaxWidth().then(seek).padding(horizontal = 8.dp, vertical = 12.dp)
                    .graphicsLayer { alpha = opacity * edgeFade(list.layoutInfo, index) },
                color = GraphiteColors.fgPrimary,
                style = MaterialTheme.typography.headlineMedium,
                fontWeight = FontWeight.Bold,
            )
        }
        if (timed) item { Spacer(Modifier.fillParentMaxHeight(.65f)) }
    }
}

private fun GraphicsLayerScope.edgeFade(layout: LazyListLayoutInfo, index: Int): Float {
    val visible = layout.visibleItemsInfo
    val first = visible.firstOrNull() ?: return 1f
    val item = visible.getOrNull(index - first.index) ?: return 1f
    val edge = minOf(
        item.offset - layout.viewportStartOffset,
        layout.viewportEndOffset - item.offset - item.size,
    )
    // Keep wrapped lines readable even when they extend beyond the viewport.
    return ((edge + 10.dp.toPx()) / 36.dp.toPx()).coerceIn(.35f, 1f)
}
