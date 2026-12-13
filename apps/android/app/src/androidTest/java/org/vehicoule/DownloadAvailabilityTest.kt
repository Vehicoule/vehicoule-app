package org.vehicoule

import android.database.sqlite.SQLiteDatabase
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Test
import org.vehicoule.ffi.VehicouleHost
import org.vehicoule.shared.player.FfiPlaybackUi
import org.vehicoule.shared.player.TrackDownload

class DownloadAvailabilityTest {
    @Test
    fun completedRecordWithoutItsFileCanBeDownloadedAgain() {
        val cache = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir
        val root = Files.createTempDirectory(cache.toPath(), "availability").toFile()
        try {
            fun open() = VehicouleHost.open(root.path, File(root, "cache").path)
            open().use { host ->
                host.importBackupJson(
                    """{"schemaVersion":1,"exportedAtMs":1,"mediaItems":[
                    {"id":"track","universe":"music","kind":"track","title":"Test","artists":[],
                     "explicit":false,"liked":false,"created_at_ms":1,"updated_at_ms":1}],
                    "providerRefs":[],"collections":[],"collectionItems":[],"playbackProgress":[],"playHistory":[]}"""
                )
            }
            val file = File(root, "downloads/test.opus")
            file.writeBytes(byteArrayOf(1, 2, 3))
            // Seed a completed row without a network provider. The host owns all subsequent reads.
            SQLiteDatabase.openDatabase(
                    File(root, "library.sqlite").path,
                    null,
                    SQLiteDatabase.OPEN_READWRITE,
                )
                .use {
                    it.execSQL(
                        """INSERT INTO downloads(id,media_id,plugin_id,provider_item_id,source_url,
                       local_path,downloaded_bytes,status,updated_at_ms)
                       VALUES('id','track','test','item','',?,3,'completed',1)""",
                        arrayOf(file.path),
                    )
                }
            open().use { host ->
                FfiPlaybackUi(host, { _, _ -> null }).use { ui ->
                    runBlocking {
                        withTimeout(5_000) {
                            assertEquals(TrackDownload.Completed, ui.trackDownload("track").first())
                            assertEquals(TrackDownload.Ready, ui.trackDownload("other").first())
                            check(file.delete())
                            assertEquals(TrackDownload.Ready, ui.trackDownload("track").first())
                        }
                    }
                }
            }
        } finally {
            root.deleteRecursively()
        }
    }
}
