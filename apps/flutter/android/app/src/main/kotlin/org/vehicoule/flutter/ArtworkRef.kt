package org.vehicoule.flutter

// Opaque artwork reference handed to Flutter. The `media:` prefix tells the Dart
// side to resolve bytes through ArtworkApi.artworkBytes(mediaId) instead of
// treating the value as an asset name or URL. Raw paths and URLs never cross
// the boundary (`docs/ARCHITECTURE.md`).
internal const val MEDIA_ARTWORK_PREFIX = "media:"

internal fun mediaArtworkRef(mediaId: String): String? =
    mediaId.takeIf { it.isNotBlank() }?.let { "$MEDIA_ARTWORK_PREFIX$it" }

internal fun artworkRefFor(mediaId: String, artworkUrl: String?): String? =
    artworkUrl?.takeIf { it.isNotBlank() }?.let { mediaArtworkRef(mediaId) }
