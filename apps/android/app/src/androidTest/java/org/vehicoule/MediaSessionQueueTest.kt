package org.vehicoule

import android.content.ComponentName
import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiMediaItem
import org.vehicoule.ffi.FfiMediaKind
import org.vehicoule.ffi.FfiUniverse
import org.vehicoule.ffi.VehicouleHost
import org.vehicoule.playback.VehicoulePlaybackService
import org.vehicoule.shared.player.TransportState

class MediaSessionQueueTest {
    @Test
    fun mediaControllerSkipsBetweenLocalRustQueueEntries() =
        runBlocking<Unit> {
            val app =
                InstrumentationRegistry.getInstrumentation().targetContext.applicationContext
                    as VehicouleApplication
            val host = app.host
            val ui = app.playbackUi
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val token =
                SessionToken(context, ComponentName(context, VehicoulePlaybackService::class.java))
            val connection =
                withContext(Dispatchers.Main) {
                    MediaController.Builder(context, token).buildAsync()
                }
            val tracks = localTrackIds.map { id -> checkNotNull(host.getMediaItem(id)) }
            try {
                val controller = connection.get(10, TimeUnit.SECONDS)
                withContext(Dispatchers.Main) {
                    assertTrue(
                        controller.isCommandAvailable(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
                    )
                    assertTrue(
                        controller.isCommandAvailable(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                    )
                }
                host.playbackSetQueue(tracks, 0UL)
                withTimeout(10_000) {
                    ui.player.first {
                        it.track?.id == tracks[0].id && it.state == TransportState.Playing
                    }
                }
                withContext(Dispatchers.Main) { controller.seekToNextMediaItem() }
                withTimeout(10_000) {
                    ui.player.first {
                        it.track?.id == tracks[1].id && it.state == TransportState.Playing
                    }
                }
                withContext(Dispatchers.Main) { controller.seekToPreviousMediaItem() }
                withTimeout(10_000) {
                    ui.player.first {
                        it.track?.id == tracks[0].id && it.state == TransportState.Playing
                    }
                }
            } finally {
                try {
                    host.playbackClearQueue()
                } finally {
                    withContext(Dispatchers.Main) { MediaController.releaseFuture(connection) }
                }
            }
        }
}

private val localTrackIds = listOf("session-first", "session-second")

internal fun seedLocalTracks(files: File, cache: File) {
    val tracks = localTrackIds.map(::localTrack)
    VehicouleHost.open(files.path, cache.path).use { host ->
        tracks.forEach(host::upsertMediaItem)
    }
    // Local file import ships in M3. Seed references before the live Rust host opens its test
    // database.
    SQLiteDatabase.openDatabase(
            File(files, "library.sqlite").path,
            null,
            SQLiteDatabase.OPEN_READWRITE,
        )
        .use { db ->
            for (track in tracks) {
                val audio = File(files, "downloads/${track.id}.wav")
                writeLocalAudio(audio)
                db.insertOrThrow(
                    "provider_refs",
                    null,
                    ContentValues().apply {
                        put("media_id", track.id)
                        put("plugin_id", "local")
                        put("role", "local_file")
                        put("provider_item_id", audio.canonicalPath)
                        put("updated_at_ms", 1L)
                    },
                )
            }
        }
}

private fun localTrack(id: String) =
    FfiMediaItem(
        id = id,
        universe = FfiUniverse.MUSIC,
        kind = FfiMediaKind.TRACK,
        title = id,
        subtitle = null,
        artists = emptyList(),
        album = null,
        albumId = null,
        trackNumber = null,
        discNumber = null,
        durationMs = 8_000UL,
        isrc = null,
        artworkUrl = null,
        artworkPluginId = null,
        explicit = false,
        liked = false,
        likedAtMs = null,
        createdAtMs = 1L,
        updatedAtMs = 1L,
    )

private fun writeLocalAudio(file: File) {
    val pcmBytes = 8_000 * 8 * 2
    file.writeBytes(
        ByteBuffer.allocate(44 + pcmBytes)
            .order(ByteOrder.LITTLE_ENDIAN)
            .apply {
                put("RIFF".toByteArray()).putInt(36 + pcmBytes).put("WAVEfmt ".toByteArray())
                putInt(16)
                    .putShort(1)
                    .putShort(1)
                    .putInt(8_000)
                    .putInt(16_000)
                    .putShort(2)
                    .putShort(16)
                put("data".toByteArray()).putInt(pcmBytes)
            }
            .array()
    )
}
