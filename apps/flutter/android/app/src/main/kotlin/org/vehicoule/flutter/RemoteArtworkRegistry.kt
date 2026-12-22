package org.vehicoule.flutter

import java.security.MessageDigest

// Bounded host-side LRU registry mapping opaque remote artwork tokens to
// `(pluginId, artworkUrl)` pairs.
//
// Security invariant (`docs/PLAN.md` §4): raw remote artwork URLs NEVER cross
// Pigeon into Dart. Bridges register `(pluginId, artworkUrl)` here and emit
// `media:remote:<32-hex>` refs; `ArtworkBridge` resolves `remote:<32-hex>` back
// to `(pluginId, artworkUrl)` on the host side and fetches strictly through
// Rust `VehicouleHost.artworkBytesForPluginUrl(pluginId, artworkUrl)` (plugin
// allowlisted egress + revocable grant + disk LRU cache).
internal data class RemoteArtworkTarget(
    val pluginId: String,
    val url: String,
)

internal class RemoteArtworkRegistry(
    private val maxEntries: Int = DEFAULT_MAX_ENTRIES,
) {
    private val lock = Any()
    private val entries = object : LinkedHashMap<String, RemoteArtworkTarget>(128, 0.75f, true) {
        override fun removeEldestEntry(
            eldest: MutableMap.MutableEntry<String, RemoteArtworkTarget>?,
        ): Boolean = size > maxEntries
    }

    /**
     * Registers `(pluginId, artworkUrl)` and returns an opaque `media:remote:<token>`
     * reference safe to send over Pigeon, or `null` when either input is blank.
     */
    fun register(pluginId: String, artworkUrl: String?): String? {
        val cleanPlugin = pluginId.trim()
        val cleanUrl = artworkUrl?.trim()
        if (cleanPlugin.isEmpty() || cleanUrl.isNullOrEmpty()) return null
        val token = tokenFor(cleanPlugin, cleanUrl)
        synchronized(lock) {
            entries[token] = RemoteArtworkTarget(pluginId = cleanPlugin, url = cleanUrl)
        }
        return mediaArtworkRef(token)
    }

    /**
     * Looks up a `remote:<token>` media ID (without the `media:` prefix).
     */
    fun resolve(mediaId: String): RemoteArtworkTarget? {
        if (!isRemoteToken(mediaId)) return null
        return synchronized(lock) { entries[mediaId] }
    }

    fun clear() {
        synchronized(lock) { entries.clear() }
    }

    companion object {
        internal const val REMOTE_TOKEN_PREFIX = "remote:"
        internal const val DEFAULT_MAX_ENTRIES = 1024

        fun isRemoteToken(mediaId: String): Boolean =
            mediaId.startsWith(REMOTE_TOKEN_PREFIX) && mediaId.length > REMOTE_TOKEN_PREFIX.length

        internal fun tokenFor(pluginId: String, url: String): String {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest("$pluginId\u0000$url".toByteArray(Charsets.UTF_8))
            val hex = buildString(32) {
                for (i in 0 until 16) {
                    val v = digest[i].toInt() and 0xff
                    append(HEX_CHARS[v ushr 4])
                    append(HEX_CHARS[v and 0x0f])
                }
            }
            return "$REMOTE_TOKEN_PREFIX$hex"
        }

        private const val HEX_CHARS = "0123456789abcdef"
    }
}
