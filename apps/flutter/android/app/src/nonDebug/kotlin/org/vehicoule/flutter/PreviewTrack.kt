package org.vehicoule.flutter

import org.vehicoule.PlaybackApplication

internal fun PlaybackApplication.installPreview(): List<String> = emptyList()

internal fun artworkAsset(id: String, artworkUrl: String?): String? = artworkRefFor(id, artworkUrl)
