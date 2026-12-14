package org.vehicoule.flutter

import java.io.File
import org.json.JSONObject
import org.vehicoule.PlaybackApplication
import org.vehicoule.ffi.FfiMediaItem

private const val SAMPLE_ID = "vehicoule-daybreak"
private const val SAMPLE_TITLE = "Daybreak"
private const val SAMPLE_ARTIST = "Vehicoule"

// Register the bundled recording once. Never replace a restored queue or start automatically.
private fun PlaybackApplication.installSample() {
    val file = File(filesDir, "downloads/daybreak.mp3")
    file.parentFile!!.mkdirs()
    if (!file.exists()) {
        val temp = File(file.parentFile, "daybreak.tmp")
        try {
            assets.open("daybreak.mp3").use { input ->
                temp.outputStream().use { input.copyTo(it) }
            }
            check(temp.renameTo(file))
        } finally {
            temp.delete()
        }
    }
    if (host.getMediaItem(SAMPLE_ID) != null) return
    host.importBackupJson(
        """
        {
          "schemaVersion":1,"exportedAtMs":1,
          "mediaItems":[{"id":"$SAMPLE_ID","universe":"music","kind":"track","title":"$SAMPLE_TITLE",
            "artists":["$SAMPLE_ARTIST"],"explicit":false,"liked":false,"duration_ms":180000,
            "created_at_ms":1,"updated_at_ms":1}],
          "providerRefs":[{"media_id":"$SAMPLE_ID","plugin_id":"local","role":"local_file",
            "provider_item_id":${JSONObject.quote(file.canonicalPath)},"pinned_by_user":false,"updated_at_ms":1}],
          "collections":[],"collectionItems":[],"playbackProgress":[],"playHistory":[]
        }
        """.trimIndent(),
    )
}

internal fun PlaybackApplication.previewTrack(): FfiMediaItem? {
    installSample()
    return host.getMediaItem(SAMPLE_ID)
}

internal fun artworkAsset(id: String): String? = "daybreak.jpg".takeIf { id == SAMPLE_ID }
