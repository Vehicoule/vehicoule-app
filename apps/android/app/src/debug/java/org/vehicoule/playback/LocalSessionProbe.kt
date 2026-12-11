package org.vehicoule.playback

import androidx.media3.session.MediaController
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.vehicoule.VehicouleApplication
import org.vehicoule.shared.player.FfiPlaybackUi
import org.vehicoule.shared.player.PlayerIntent
import org.vehicoule.shared.player.RepeatMode
import org.vehicoule.shared.player.TransportState

private const val ID = "local-session-probe"
internal const val PROBE_POSITION_MS = 4_000L

/** Called only after Media3 accepts the controller, on an isolated debug installation. */
internal suspend fun runLocalSessionProbe(
    app: VehicouleApplication,
    controller: MediaController,
    restore: Boolean,
    releaseService: suspend () -> Unit,
) = withContext(Dispatchers.IO) {
    val host = app.host
    val executor = app.playbackExecutor.asCoroutineDispatcher()
    FfiPlaybackUi(host, { null }, commandDispatcher = executor).use { ui ->
        withTimeout(20_000) {
            if (restore) {
                val player = ui.player.value
                check(player.track?.id == ID && player.loadId == null)
                check(player.state == TransportState.Paused && player.repeat == RepeatMode.All)
                check(ui.playhead.value.positionMs == PROBE_POSITION_MS)
                ui.dispatch(PlayerIntent.TogglePlayback)
            } else {
                check(ui.queue.value.entries.isEmpty()) { "Use an empty debug queue" }
                val file = File(app.filesDir, "downloads/$ID.wav")
                host.importBackupJson(localAudioFixture(file))
                host.playbackSetQueue(listOf(checkNotNull(host.getMediaItem(ID))), 0uL)
                ui.dispatch(PlayerIntent.CycleRepeat)
                ui.player.first { it.repeat == RepeatMode.All }
            }
            val playing = ui.player.first { it.state == TransportState.Playing }
            val load = checkNotNull(playing.loadId)
            if (restore) {
                // Media3 reports its confirmed position before publishing Playing.
                val sample = host.playheadSnapshot()
                check(sample.loadId == load && sample.isPlaying)
                check(sample.positionMs.toLong() in PROBE_POSITION_MS..(PROBE_POSITION_MS + 750)) {
                    "Unexpected start position: ${sample.positionMs}"
                }
            }
            withContext(Dispatchers.Main) { controller.pause() }
            ui.player.first { it.state == TransportState.Paused && it.loadId == load }
            if (restore) {
                ui.dispatch(PlayerIntent.Seek(load, 6_000))
                ui.playhead.first { it.loadId == load && it.positionMs == 6_000L }
            }
            ui.dispatch(PlayerIntent.Seek(load, PROBE_POSITION_MS))
            ui.playhead.first { it.loadId == load && it.positionMs == PROBE_POSITION_MS }
            withContext(Dispatchers.Main) { releaseService() }
            ui.player.first { it.state == TransportState.Paused && it.loadId == null }
            // Suspension publishes before the storage fence. Drain the service executor too.
            withContext(executor) { check(host.playheadSnapshot().positionMs == PROBE_POSITION_MS.toULong()) }
        }
    }
}

/** Thirty seconds of silent mono PCM, registered via the ordinary library import path. */
private fun localAudioFixture(file: File): String {
    val bytes = 30 * 8_000 * 2
    val wav = ByteBuffer.allocate(44 + bytes).order(ByteOrder.LITTLE_ENDIAN)
        .put("RIFF".toByteArray()).putInt(36 + bytes).put("WAVEfmt ".toByteArray())
        .putInt(16).putShort(1).putShort(1).putInt(8_000).putInt(16_000)
        .putShort(2).putShort(16).put("data".toByteArray()).putInt(bytes)
    check(file.createNewFile()) { "Use a fresh debug installation" }
    file.writeBytes(wav.array())
    return """
        {
          "schemaVersion":1,"exportedAtMs":1,
          "mediaItems":[{"id":"$ID","universe":"music","kind":"track","title":"$ID",
            "artists":[],"explicit":false,"liked":false,"duration_ms":30000,"created_at_ms":1,"updated_at_ms":1}],
          "providerRefs":[{"media_id":"$ID","plugin_id":"local","role":"local_file",
            "provider_item_id":${JSONObject.quote(file.canonicalPath)},"pinned_by_user":false,"updated_at_ms":1}],
          "collections":[],"collectionItems":[],"playbackProgress":[],"playHistory":[]
        }
    """.trimIndent()
}
