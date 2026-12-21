package org.vehicoule.flutter

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.vehicoule.PlaybackApplication

private val samples = listOf(
    Triple("sillage", "Sillage", "Lina Mora"),
    Triple("outside", "Outside In", "Milo Jane"),
    Triple("mauve", "Mauve", "Romy Vale"),
    Triple("altitude", "Altitude", "Orée & Milo Jane"),
    Triple("vallee", "Vallée", "Avril"),
    Triple("rivages", "Rivages", "Lina Mora"),
    Triple("mirage", "Mirage", "Lune"),
    Triple("braise", "Braise", "Nora Vale"),
    Triple("lowlights", "Low Light", "Nils Bay"),
    Triple("daybreak", "Daybreak", "Vehicoule"),
)

// Keep existing favorites and the restored selection on subsequent launches.
internal fun PlaybackApplication.installPreview(): List<String> {
    val items = JSONArray()
    val refs = JSONArray()
    val ids = samples.map { (key, title, artist) ->
        val id = "vehicoule-$key"
        val file = File(filesDir, "downloads/$key.mp3")
        if (!file.exists()) {
            file.parentFile!!.mkdirs()
            val temp = File(file.parentFile, "$key.tmp")
            try {
                assets.open("$key.mp3").use { input -> temp.outputStream().use { input.copyTo(it) } }
                check(temp.renameTo(file))
            } finally {
                temp.delete()
            }
        }
        if (host.getMediaItem(id) == null) {
            items.put(JSONObject().apply {
                put("id", id)
                put("universe", "music")
                put("kind", "track")
                put("title", title)
                put("artists", JSONArray(listOf(artist)))
                put("explicit", false)
                put("liked", key == "outside")
                put("duration_ms", if (key == "daybreak") 180000 else 45000)
                put("created_at_ms", 1)
                put("updated_at_ms", 1)
            })
            refs.put(JSONObject().apply {
                put("media_id", id)
                put("plugin_id", "local")
                put("role", "local_file")
                put("provider_item_id", file.canonicalPath)
                put("pinned_by_user", false)
                put("updated_at_ms", 1)
            })
        }
        id
    }
    if (items.length() > 0) {
        host.importBackupJson(
            """{"schemaVersion":1,"exportedAtMs":1,"mediaItems":$items,"providerRefs":$refs,
                "collections":[],"collectionItems":[],"playbackProgress":[],"playHistory":[]}""",
        )
    }
    return ids
}

internal fun artworkAsset(id: String, artworkUrl: String?): String? =
    samples.firstOrNull { "vehicoule-${it.first}" == id }?.let { "${it.first}.jpg" }
        ?: artworkRefFor(id, artworkUrl)
