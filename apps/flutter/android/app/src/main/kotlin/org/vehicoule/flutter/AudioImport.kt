package org.vehicoule.flutter

import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.vehicoule.ffi.FfiAudioTags

// ID3 and Vorbis may store either the ordinal or an ordinal/total pair.
internal fun audioOrdinal(raw: String?): UInt? =
    raw?.substringBefore('/')?.trim()?.toUIntOrNull()?.takeIf { it > 0u }

internal fun fallbackAudioTitle(displayName: String?): String =
    displayName?.substringBeforeLast('.')?.trim()?.take(512)?.ifBlank { null } ?: "Audio"

// Embedded artwork is fail-soft: unreadable, empty, or oversize payloads become null
// and never reject the audio import (`M3.3`). Android's MediaMetadataRetriever does
// not expose embedded picture size before allocation, so OOM/StackOverflowError from
// malformed containers are caught fail-soft alongside RuntimeException.
internal const val MAX_EMBEDDED_ART_BYTES = 4 * 1024 * 1024

internal fun readEmbeddedPicture(read: () -> ByteArray?): ByteArray? =
    try {
        read()?.takeIf { it.isNotEmpty() && it.size <= MAX_EMBEDDED_ART_BYTES }
    } catch (_: RuntimeException) {
        null
    } catch (_: OutOfMemoryError) {
        null
    } catch (_: StackOverflowError) {
        null
    }

private fun embeddedPicture(reader: MediaMetadataRetriever): ByteArray? =
    readEmbeddedPicture { reader.embeddedPicture }

internal fun audioTags(file: File, fallback: String): FfiAudioTags? {
    val reader = MediaMetadataRetriever()
    try {
        file.inputStream().use { reader.setDataSource(it.fd) }
        fun field(key: Int) = reader.extractMetadata(key)?.trim()?.take(512)?.ifBlank { null }
        if (field(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) != "yes" ||
            field(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) == "yes") return null
        val duration = field(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toULongOrNull() ?: return null
        if (duration == 0uL) return null
        return FfiAudioTags(
            title = field(MediaMetadataRetriever.METADATA_KEY_TITLE) ?: fallback,
            artist = field(MediaMetadataRetriever.METADATA_KEY_ARTIST),
            durationMs = duration,
            album = field(MediaMetadataRetriever.METADATA_KEY_ALBUM),
            albumArtist = field(MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST),
            discNumber = audioOrdinal(field(MediaMetadataRetriever.METADATA_KEY_DISC_NUMBER)),
            trackNumber = audioOrdinal(field(MediaMetadataRetriever.METADATA_KEY_CD_TRACK_NUMBER)),
            embeddedArt = embeddedPicture(reader),
        )
    } catch (_: RuntimeException) {
        return null
    } finally {
        runCatching { reader.release() }
    }
}

internal fun ensureAudioDirectory(directory: File): Boolean =
    (directory.mkdirs() || directory.isDirectory) && directory.canonicalFile == directory

internal fun cleanupStaleAudioParts(directory: File) {
    directory.listFiles()?.filter { it.name.startsWith("audio-") && it.name.endsWith(".part") }
        ?.forEach { it.delete() }
}

// One writer per application, including across activity recreation.
internal suspend fun copyAudio(
    input: InputStream,
    directory: File,
    inspect: (File) -> FfiAudioTags?,
    maxBytes: Long = 512L * 1024 * 1024,
    cleanStaleParts: Boolean = true,
    oversizeResult: AudioImportResult = AudioImportResult.FAILED,
    register: (String, FfiAudioTags) -> Unit,
): AudioImportResult {
    if (!ensureAudioDirectory(directory)) return AudioImportResult.FAILED
    // A process kill can bypass finally. This directory has a single serialized writer.
    if (cleanStaleParts) cleanupStaleAudioParts(directory)
    val temp = File.createTempFile("audio-", ".part", directory)
    try {
        val hash = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        var size = 0L
        temp.outputStream().use { output ->
            while (true) {
                currentCoroutineContext().ensureActive()
                val count = input.read(buffer)
                if (count < 0) break
                size += count
                if (size > maxBytes) return oversizeResult
                hash.update(buffer, 0, count)
                output.write(buffer, 0, count)
            }
            output.fd.sync()
        }
        if (size == 0L) return AudioImportResult.INVALID_AUDIO
        val metadata = inspect(temp) ?: return AudioImportResult.INVALID_AUDIO
        val digest = hash.digest().joinToString("") { "%02x".format(it) }
        val destination = File(directory, digest)
        currentCoroutineContext().ensureActive()
        val created = !destination.exists()
        if (created && !temp.renameTo(destination)) return AudioImportResult.FAILED
        try {
            register(digest, metadata)
        } catch (error: Exception) {
            if (created) destination.delete()
            throw error
        }
        return AudioImportResult.IMPORTED
    } finally {
        temp.delete()
    }
}

internal suspend fun FlutterPlaybackApplication.importDocument(uri: Uri): AudioImportResult {
    if (uri.scheme != "content") return AudioImportResult.INVALID_AUDIO
    val displayName = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
        ?.use { cursor ->
            val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (column >= 0 && cursor.moveToFirst()) cursor.getString(column) else null
        }
    val name = fallbackAudioTitle(displayName)
    return checkNotNull(contentResolver.openInputStream(uri)).use { input ->
        copyAudio(input, File(host.audioImportDirectory()), { audioTags(it, name) }) { digest, tag ->
            host.importAudio(digest, tag)
        }
    }
}
