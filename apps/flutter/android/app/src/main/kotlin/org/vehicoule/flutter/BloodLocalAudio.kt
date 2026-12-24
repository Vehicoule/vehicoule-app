package org.vehicoule.flutter

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.security.MessageDigest
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runInterruptible

internal const val BLOOD_LOCAL_AUDIO_CHANNEL = "org.vehicoule/blood_local_audio"
internal const val BLOOD_LOCAL_AUDIO_MAX_BYTES = 256L * 1024L * 1024L
internal const val BLOOD_LOCAL_AUDIO_BUFFER_BYTES = 64 * 1024

private const val BLOOD_LOCAL_AUDIO_ROOT = "offline-v1"
private const val BLOOD_LOCAL_AUDIO_INCOMING = "incoming"
private const val BLOOD_LOCAL_AUDIO_FILES = "files"
private val canonicalU64Decimal = Regex("0|[1-9][0-9]*")

internal class InvalidBloodLocalAudioException : Exception("invalid_audio")

internal data class BloodLocalAudioMetadata(
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
)

internal data class BloodLocalAudioImport(
    val fileName: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
    val size: Long,
    val sha256: String,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "fileName" to fileName,
        "title" to title,
        "artist" to artist,
        "album" to album,
        "durationMs" to durationMs,
        "size" to size,
        "sha256" to sha256,
    )
}

/** Returns a display-name basename, never a source path or URI. */
internal fun bloodLocalAudioFallbackTitle(displayName: String?): String {
    val basename = displayName
        ?.replace('\\', '/')
        ?.substringAfterLast('/')
        ?.trim()
        ?.takeIf { it.isNotEmpty() && it != "." && it != ".." }
        ?: return "Audio"
    return basename.take(512)
}

/** A missing provider MIME is checked against the actual extractor tracks. */
internal fun bloodLocalAudioMimeAccepted(mimeType: String?): Boolean {
    if (mimeType == null) return true
    return mimeType.trim().lowercase().startsWith("audio/")
}

/** Canonical unsigned decimal notation, including the full u64 range. */
internal fun canonicalBloodLocalFileId(value: Any?): String? {
    if (value !is String || !canonicalU64Decimal.matches(value)) return null
    val parsed = value.toULongOrNull() ?: return null
    return value.takeIf { parsed.toString() == it }
}

internal fun bloodLocalAudioFilesRoot(supportDir: File): File =
    File(File(supportDir, BLOOD_LOCAL_AUDIO_ROOT), BLOOD_LOCAL_AUDIO_FILES)

private fun bloodLocalAudioIncomingRoot(supportDir: File): File =
    File(File(supportDir, BLOOD_LOCAL_AUDIO_ROOT), BLOOD_LOCAL_AUDIO_INCOMING)

private fun sameOwner(first: File, second: File): Boolean = try {
    Files.getOwner(first.toPath(), LinkOption.NOFOLLOW_LINKS) ==
        Files.getOwner(second.toPath(), LinkOption.NOFOLLOW_LINKS)
} catch (_: Exception) {
    false
}

/**
 * Accepts only a direct, non-symlink regular file in the app-owned files root.
 * The owner comparison also rejects a pre-existing root not owned by the app.
 */
internal fun isOwnedRegularBloodLocalAudioFile(supportDir: File, candidate: File): Boolean {
    try {
        val offlineRoot = File(supportDir, BLOOD_LOCAL_AUDIO_ROOT)
        val filesRoot = bloodLocalAudioFilesRoot(supportDir)
        val candidatePath = candidate.toPath()
        if (candidatePath.parent != filesRoot.toPath()) return false
        if (Files.isSymbolicLink(supportDir.toPath()) ||
            Files.isSymbolicLink(offlineRoot.toPath()) ||
            Files.isSymbolicLink(filesRoot.toPath()) ||
            Files.isSymbolicLink(candidatePath)
        ) return false
        if (!Files.isDirectory(filesRoot.toPath(), LinkOption.NOFOLLOW_LINKS) ||
            !Files.isRegularFile(candidatePath, LinkOption.NOFOLLOW_LINKS)
        ) return false
        val canonicalRoot = filesRoot.canonicalFile
        val canonicalCandidate = candidate.canonicalFile
        if (canonicalCandidate.parentFile != canonicalRoot) return false
        return sameOwner(supportDir, offlineRoot) &&
            sameOwner(supportDir, filesRoot) &&
            sameOwner(supportDir, candidate)
    } catch (_: Exception) {
        return false
    }
}

/** Resolves an untrusted play argument without ever returning a source URI. */
internal fun resolveBloodLocalAudioFile(supportDir: File, rawId: Any?): File? {
    val id = canonicalBloodLocalFileId(rawId) ?: return null
    val candidate = File(bloodLocalAudioFilesRoot(supportDir), "$id.bin")
    if (!isOwnedRegularBloodLocalAudioFile(supportDir, candidate)) return null
    return try {
        candidate.canonicalFile
    } catch (_: Exception) {
        null
    }
}

/** Creates each private directory one level at a time and rejects symlinks. */
internal fun ensureBloodLocalAudioIncomingDirectory(supportDir: File): File? {
    try {
        if (Files.isSymbolicLink(supportDir.toPath())) return null
        if (!Files.exists(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS) &&
            !supportDir.mkdirs() &&
            !Files.isDirectory(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS)
        ) return null
        if (!Files.isDirectory(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS)) return null
        val offlineRoot = File(supportDir, BLOOD_LOCAL_AUDIO_ROOT)
        val incoming = bloodLocalAudioIncomingRoot(supportDir)
        for (directory in listOf(offlineRoot, incoming)) {
            val path = directory.toPath()
            if (Files.isSymbolicLink(path)) return null
            if (!Files.exists(path, LinkOption.NOFOLLOW_LINKS) &&
                !directory.mkdir() &&
                !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)
            ) return null
            if (!Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS) ||
                !sameOwner(supportDir, directory)
            ) return null
        }
        return incoming.canonicalFile
    } catch (_: Exception) {
        return null
    }
}

internal fun bloodLocalAudioHex(bytes: ByteArray): String {
    val result = StringBuilder(bytes.size * 2)
    for (byte in bytes) {
        val value = byte.toInt() and 0xff
        result.append(Character.forDigit(value ushr 4, 16))
        result.append(Character.forDigit(value and 0x0f, 16))
    }
    return result.toString()
}

/**
 * Copies one picked stream off the main thread into a unique staging file.
 * Cancellation interrupts the worker. The caller supplies the native inspector;
 * successful staging files remain for Dart OfflineStore.
 */
internal suspend fun copyBloodLocalAudio(
    input: InputStream,
    supportDir: File,
    inspect: (File) -> BloodLocalAudioMetadata?,
    maxBytes: Long = BLOOD_LOCAL_AUDIO_MAX_BYTES,
): BloodLocalAudioImport = runInterruptible(Dispatchers.IO) {
    copyBloodLocalAudioBlocking(input, supportDir, inspect, maxBytes)
}

private fun ensureBloodLocalAudioCopyActive() {
    if (Thread.currentThread().isInterrupted) throw InterruptedIOException("cancelled")
}

private fun copyBloodLocalAudioBlocking(
    input: InputStream,
    supportDir: File,
    inspect: (File) -> BloodLocalAudioMetadata?,
    maxBytes: Long,
): BloodLocalAudioImport {
    require(maxBytes > 0L) { "maxBytes must be positive" }
    val incoming = ensureBloodLocalAudioIncomingDirectory(supportDir)
        ?: throw IOException("invalid incoming directory")
    val staging = File(incoming, "${UUID.randomUUID()}.part")
    var created = false
    try {
        Files.createFile(staging.toPath())
        created = true
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(BLOOD_LOCAL_AUDIO_BUFFER_BYTES)
        var size = 0L
        FileOutputStream(staging, false).use { output ->
            while (true) {
                ensureBloodLocalAudioCopyActive()
                val count = input.read(buffer)
                if (count < 0) break
                if (count == 0) {
                    val next = input.read()
                    if (next < 0) break
                    if (size == maxBytes) throw InvalidBloodLocalAudioException()
                    size += 1L
                    digest.update(next.toByte())
                    output.write(next)
                    continue
                }
                if (count > maxBytes - size) throw InvalidBloodLocalAudioException()
                size += count.toLong()
                digest.update(buffer, 0, count)
                output.write(buffer, 0, count)
            }
            output.fd.sync()
        }
        if (size == 0L) throw InvalidBloodLocalAudioException()
        ensureBloodLocalAudioCopyActive()
        val metadata = inspect(staging) ?: throw InvalidBloodLocalAudioException()
        if (metadata.durationMs <= 0L || metadata.title.isBlank()) {
            throw InvalidBloodLocalAudioException()
        }
        ensureBloodLocalAudioCopyActive()
        return BloodLocalAudioImport(
            fileName = staging.name,
            title = metadata.title,
            artist = metadata.artist,
            album = metadata.album,
            durationMs = metadata.durationMs,
            size = size,
            sha256 = bloodLocalAudioHex(digest.digest()),
        )
    } catch (cancelled: CancellationException) {
        if (created) staging.delete()
        throw cancelled
    } catch (error: Throwable) {
        if (created) staging.delete()
        throw error
    }
}

/** Validates actual audio tracks and positive duration using platform media APIs. */
internal fun inspectBloodLocalAudio(file: File, fallbackTitle: String): BloodLocalAudioMetadata? {
    val retriever = MediaMetadataRetriever()
    val extractor = MediaExtractor()
    try {
        retriever.setDataSource(file.absolutePath)
        extractor.setDataSource(file.absolutePath)
        var audioTracks = 0
        for (index in 0 until extractor.trackCount) {
            val mime = extractor.getTrackFormat(index).getString(MediaFormat.KEY_MIME).orEmpty()
            if (mime.startsWith("audio/", ignoreCase = true)) audioTracks += 1
        }
        if (audioTracks == 0) return null
        val hasAudio = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)
        if (hasAudio != null && !hasAudio.equals("yes", ignoreCase = true)) return null

        val retrieverDuration = retriever.extractMetadata(
            MediaMetadataRetriever.METADATA_KEY_DURATION,
        )?.trim()?.toLongOrNull()
        val extractorDurationUs = extractor.cachedDuration
        val durationMs = when {
            retrieverDuration != null && retrieverDuration > 0L -> retrieverDuration
            extractorDurationUs > 0L && extractorDurationUs / 1000L > 0L -> extractorDurationUs / 1000L
            else -> return null
        }
        fun field(key: Int): String? = retriever.extractMetadata(key)
            ?.trim()
            ?.take(512)
            ?.ifBlank { null }
        val fallback = bloodLocalAudioFallbackTitle(fallbackTitle)
        return BloodLocalAudioMetadata(
            title = field(MediaMetadataRetriever.METADATA_KEY_TITLE) ?: fallback,
            artist = field(MediaMetadataRetriever.METADATA_KEY_ARTIST).orEmpty(),
            album = field(MediaMetadataRetriever.METADATA_KEY_ALBUM).orEmpty(),
            durationMs = durationMs,
        )
    } catch (_: Exception) {
        return null
    } catch (_: OutOfMemoryError) {
        return null
    } catch (_: StackOverflowError) {
        return null
    } finally {
        runCatching { extractor.release() }
        runCatching { retriever.release() }
    }
}

/** Imports only a content URI selected through ACTION_OPEN_DOCUMENT. */
internal suspend fun importBloodLocalAudio(context: Context, uri: Uri): BloodLocalAudioImport {
    if (uri.scheme != "content") throw InvalidBloodLocalAudioException()
    val resolver = context.contentResolver
    val mimeType = runInterruptible(Dispatchers.IO) { resolver.getType(uri) }
    if (!bloodLocalAudioMimeAccepted(mimeType)) {
        throw InvalidBloodLocalAudioException()
    }
    val displayName = runInterruptible(Dispatchers.IO) {
        resolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (column >= 0 && cursor.moveToFirst()) cursor.getString(column) else null
        }
    }
    val fallback = bloodLocalAudioFallbackTitle(displayName)
    val input = runInterruptible(Dispatchers.IO) { resolver.openInputStream(uri) }
        ?: throw InvalidBloodLocalAudioException()
    return input.use { stream ->
        copyBloodLocalAudio(
            stream,
            context.noBackupFilesDir,
            inspect = { staging -> inspectBloodLocalAudio(staging, fallback) },
        )
    }
}
