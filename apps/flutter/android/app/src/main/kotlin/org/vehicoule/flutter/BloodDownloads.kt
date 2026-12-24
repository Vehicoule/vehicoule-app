package org.vehicoule.flutter

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.sun.jna.Library
import com.sun.jna.Memory
import com.sun.jna.Native
import com.sun.jna.NativeLong
import com.sun.jna.Pointer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URI
import java.nio.charset.StandardCharsets
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Locale
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

// Provider download adapter for Blood mode (design: provider-downloads-design.md §1-2).
//
// Security invariants:
// - Stream URLs are resolved exclusively inside native code via the JNA
//   `vcp_resolve_playback_url` binding on the provider session handle. No URL,
//   header, credential or filesystem path ever crosses into a reply or event map.
// - The host measures size and SHA-256 during transfer; nothing supplied by the
//   provider (length, digest) is trusted. The staged file is re-read and re-hashed
//   before an atomic exclusive publication into offline-v1/files/<sourceId>.bin.
// - All IDs are canonical u64 decimal strings; staging and published files must be
//   owned regular files (no symlinks, no traversal), mirroring BloodLocalAudio.kt.
//
// File layout: the first section is a pure JVM core (no Android or Flutter types)
// so BloodDownloadsTest drives the real transfer/storage/verification code against
// a loopback HTTP server. The second section is the Android channel bridge.

// ---------------------------------------------------------------------------
// Pure JVM core
// ---------------------------------------------------------------------------

internal const val BLOOD_DOWNLOADS_METHOD_CHANNEL = "org.vehicoule/blood_downloads"
internal const val BLOOD_DOWNLOADS_EVENT_CHANNEL = "org.vehicoule/blood_download_events"

internal const val BLOOD_DOWNLOAD_MAX_FILE_BYTES = 256L * 1024L * 1024L
internal const val BLOOD_DOWNLOAD_QUOTA_BYTES = 2L * 1024L * 1024L * 1024L
internal const val BLOOD_DOWNLOAD_BUFFER_BYTES = 64 * 1024
internal const val BLOOD_DOWNLOAD_CONNECT_TIMEOUT_MS = 10_000
internal const val BLOOD_DOWNLOAD_READ_TIMEOUT_MS = 15_000
internal const val BLOOD_DOWNLOAD_PROGRESS_INTERVAL_MS = 500L
internal const val BLOOD_DOWNLOAD_PROGRESS_DELTA_BYTES = 1024L * 1024L
internal const val BLOOD_DOWNLOAD_MAX_RETRY_AFTER_MS = 60_000L
internal const val BLOOD_DOWNLOAD_MAX_REDIRECTS = 5
internal const val BLOOD_DOWNLOAD_SIDECAR_MAX_BYTES = 4096L

private const val BLOOD_DOWNLOAD_ROOT = "offline-v1"
private const val BLOOD_DOWNLOAD_STAGING = "downloads"
private const val BLOOD_DOWNLOAD_PART_SUFFIX = ".part"
private const val BLOOD_DOWNLOAD_SIDECAR_SUFFIX = ".json"
private const val BLOOD_DOWNLOAD_SIDECAR_TMP_SUFFIX = ".json.tmp"
private const val BLOOD_DOWNLOAD_USER_AGENT = "Vehicoule/1.0 (Android; BloodDownloads)"
private const val MAX_REQUESTS_PER_JOB = 16
private const val WORKER_JOIN_TIMEOUT_MS = 5_000L
private const val PUMP_POLL_MS = 200L
private const val MAX_PROVIDER_HEADERS = 32
private const val MAX_PROVIDER_HEADER_VALUE_CHARS = 1024
private const val MAX_PROVIDER_ID_CHARS = 512
private const val BLOOD_DOWNLOAD_QUOTA_WALK_MAX_DEPTH = 8
private const val BLOOD_DOWNLOAD_QUOTA_WALK_MAX_ENTRIES = 100_000

private const val HTTP_STATUS_OK = 200
private const val HTTP_STATUS_PARTIAL = 206
private const val HTTP_STATUS_FORBIDDEN = 403
private const val HTTP_STATUS_RATE_LIMITED = 429

private val bloodDownloadSafeToken = Regex("[A-Za-z0-9._-]+")
private val bloodDownloadHeaderName = Regex("[A-Za-z0-9-]+")
private val bloodDownloadSha256Hex = Regex("[0-9a-f]{64}")
private val bloodDownloadContentRange = Regex("bytes (\\d+)-(\\d+)/(\\d+|\\*)")
private val bloodDownloadSidecarStates = setOf("downloading", "paused", "failed", "published")
private val bloodDownloadBlockedHeaders = setOf(
    "host", "content-length", "range", "connection", "transfer-encoding",
    "accept-encoding", "expect", "upgrade",
)

/** Channel error codes. Messages, when present, are fixed snake_case tokens. */
internal object BloodDownloadErrors {
    const val INVALID_ARGS = "invalid_args"
    const val UNSUPPORTED_STREAM = "unsupported_stream"
    const val RESOLVE_FAILED = "resolve_failed"
    const val QUOTA_EXCEEDED = "quota_exceeded"
    const val FAILED = "failed"
}

internal sealed class BloodDownloadCallResult {
    data class Success(val value: Map<String, Any?>) : BloodDownloadCallResult()
    data class Error(val code: String, val message: String? = null) : BloodDownloadCallResult()
}

/** A provider stream resolved natively; never leaves the process. */
internal data class BloodResolvedDownloadStream(
    val url: String,
    val mime: String,
    val expiresAtMs: Long?,
    val headers: Map<String, String>,
)

internal fun interface BloodDownloadStreamResolver {
    @Throws(Exception::class)
    fun resolve(providerHandle: Long, pluginId: String, providerId: String): BloodResolvedDownloadStream
}

internal enum class BloodDownloadUrlCheck { OK, EXPIRED, INVALID }

/**
 * Validates a resolved URL. HTTPS is required in production; plain HTTP is
 * accepted only for loopback hosts and only when [allowLoopbackHTTP] is
 * explicitly set (JVM unit tests serving 127.0.0.1). The production default
 * refuses every plain-HTTP URL — loopback included — before any byte, which
 * closes the SSRF/plaintext path (an https page must not be able to redirect
 * or resolve into http://127.0.0.1). Userinfo, whitespace, control characters
 * and non-443 HTTPS ports are refused.
 */
internal fun checkBloodDownloadUrl(
    raw: String,
    expiresAtMs: Long?,
    nowMs: Long,
    allowLoopbackHTTP: Boolean = false,
): BloodDownloadUrlCheck {
    if (expiresAtMs != null && expiresAtMs <= nowMs) return BloodDownloadUrlCheck.EXPIRED
    if (raw.any { it.isWhitespace() || it.isISOControl() }) return BloodDownloadUrlCheck.INVALID
    val uri = try {
        URI(raw)
    } catch (_: Exception) {
        return BloodDownloadUrlCheck.INVALID
    }
    if (uri.userInfo != null) return BloodDownloadUrlCheck.INVALID
    val scheme = uri.scheme?.lowercase() ?: return BloodDownloadUrlCheck.INVALID
    val host = uri.host?.removePrefix("[")?.removeSuffix("]") ?: return BloodDownloadUrlCheck.INVALID
    if (host.isBlank()) return BloodDownloadUrlCheck.INVALID
    return when (scheme) {
        "https" -> {
            if (uri.port != -1 && uri.port != 443) BloodDownloadUrlCheck.INVALID
            else BloodDownloadUrlCheck.OK
        }
        "http" -> {
            if (allowLoopbackHTTP &&
                (host == "127.0.0.1" || host == "localhost" || host == "::1")
            ) {
                BloodDownloadUrlCheck.OK
            } else {
                BloodDownloadUrlCheck.INVALID
            }
        }
        else -> BloodDownloadUrlCheck.INVALID
    }
}

internal fun bloodDownloadMimeAccepted(mime: String): Boolean =
    mime.trim().lowercase().startsWith("audio/")

/** Retry-After (seconds or HTTP date), clamped to [0, 60 s]; unparseable -> cap. */
internal fun parseBloodDownloadRetryAfterMs(header: String?, nowMs: Long): Long {
    if (header.isNullOrBlank()) return BLOOD_DOWNLOAD_MAX_RETRY_AFTER_MS
    val trimmed = header.trim()
    val seconds = trimmed.toLongOrNull()
    val ms = if (seconds != null) {
        if (seconds <= 0L) 0L
        else seconds.coerceAtMost(BLOOD_DOWNLOAD_MAX_RETRY_AFTER_MS / 1000L) * 1000L
    } else {
        val date = try {
            SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss zzz", Locale.US).apply { isLenient = false }.parse(trimmed)
        } catch (_: Exception) {
            null
        }
        if (date == null) BLOOD_DOWNLOAD_MAX_RETRY_AFTER_MS
        else (date.time - nowMs).coerceAtLeast(0L)
    }
    return ms.coerceIn(0L, BLOOD_DOWNLOAD_MAX_RETRY_AFTER_MS)
}

internal data class BloodDownloadContentRange(val start: Long, val end: Long, val total: Long?)

internal fun parseBloodDownloadContentRange(header: String?): BloodDownloadContentRange? {
    if (header == null) return null
    val match = bloodDownloadContentRange.matchEntire(header.trim()) ?: return null
    val start = match.groupValues[1].toLongOrNull() ?: return null
    val end = match.groupValues[2].toLongOrNull() ?: return null
    if (end < start) return null
    val totalRaw = match.groupValues[3]
    val total = if (totalRaw == "*") null else totalRaw.toLongOrNull()
    return BloodDownloadContentRange(start, end, total)
}

/** Minimal sidecar metadata; no URLs, headers or credentials are persisted. */
internal data class BloodDownloadSidecar(
    val jobId: String,
    val sourceId: String,
    val state: String,
    val sha256: String?,
    val size: Long,
    val totalBytes: Long?,
)

private fun bloodDownloadSidecarToJson(meta: BloodDownloadSidecar): String {
    require(bloodDownloadSafeToken.matches(meta.jobId))
    require(bloodDownloadSafeToken.matches(meta.sourceId))
    require(meta.state in bloodDownloadSidecarStates)
    require(meta.sha256 == null || bloodDownloadSha256Hex.matches(meta.sha256))
    require(meta.size >= 0L)
    require(meta.totalBytes == null || meta.totalBytes >= 0L)
    val sha = if (meta.sha256 == null) "null" else "\"${meta.sha256}\""
    val total = if (meta.totalBytes == null) "null" else meta.totalBytes.toString()
    return "{\"jobId\":\"${meta.jobId}\",\"sourceId\":\"${meta.sourceId}\"," +
        "\"state\":\"${meta.state}\",\"sha256\":$sha,\"size\":${meta.size},\"totalBytes\":$total}"
}

private object BloodDownloadJsonNull

/**
 * Strict flat-JSON parser for sidecars: string/number/null values only, no
 * nested structures, no duplicate or unknown keys. Returns null on any deviation.
 */
private fun parseBloodDownloadSidecarJson(text: String): BloodDownloadSidecar? {
    if (text.length > BLOOD_DOWNLOAD_SIDECAR_MAX_BYTES) return null
    var pos = 0

    fun skipWhitespace() {
        while (pos < text.length && text[pos].isWhitespace()) pos += 1
    }

    fun parseString(): String? {
        skipWhitespace()
        if (pos >= text.length || text[pos] != '"') return null
        pos += 1
        val out = StringBuilder()
        while (pos < text.length) {
            when (val c = text[pos++]) {
                '"' -> return out.toString()
                '\\' -> {
                    if (pos >= text.length) return null
                    when (val esc = text[pos++]) {
                        '"', '\\', '/' -> out.append(esc)
                        'n' -> out.append('\n')
                        't' -> out.append('\t')
                        'r' -> out.append('\r')
                        'b' -> out.append('\b')
                        'f' -> out.append('\u000C')
                        'u' -> {
                            if (pos + 4 > text.length) return null
                            val code = text.substring(pos, pos + 4).toIntOrNull(16) ?: return null
                            out.append(code.toChar())
                            pos += 4
                        }
                        else -> return null
                    }
                }
                else -> {
                    if (c.isISOControl()) return null
                    out.append(c)
                }
            }
        }
        return null
    }

    fun parseValue(): Any? {
        skipWhitespace()
        if (pos >= text.length) return null
        return when (text[pos]) {
            '"' -> parseString()
            'n' -> {
                if (text.startsWith("null", pos)) {
                    pos += 4
                    BloodDownloadJsonNull
                } else {
                    null
                }
            }
            else -> {
                val start = pos
                if (text[pos] == '-') pos += 1
                while (pos < text.length && text[pos].isDigit()) pos += 1
                if (pos == start || (pos == start + 1 && text[start] == '-')) return null
                text.substring(start, pos).toLongOrNull()
            }
        }
    }

    skipWhitespace()
    if (pos >= text.length || text[pos++] != '{') return null
    val fields = LinkedHashMap<String, Any?>()
    skipWhitespace()
    if (pos < text.length && text[pos] == '}') {
        pos += 1
    } else {
        while (true) {
            val key = parseString() ?: return null
            if (fields.containsKey(key)) return null
            skipWhitespace()
            if (pos >= text.length || text[pos++] != ':') return null
            val value = parseValue() ?: return null
            fields[key] = value
            skipWhitespace()
            if (pos >= text.length) return null
            when (text[pos++]) {
                ',' -> continue
                '}' -> break
                else -> return null
            }
        }
    }
    skipWhitespace()
    if (pos != text.length) return null

    val allowed = setOf("jobId", "sourceId", "state", "sha256", "size", "totalBytes")
    if (fields.keys.any { it !in allowed }) return null
    val jobId = fields["jobId"] as? String ?: return null
    val sourceId = fields["sourceId"] as? String ?: return null
    val state = fields["state"] as? String ?: return null
    val size = fields["size"] as? Long ?: return null
    if (canonicalBloodLocalFileId(jobId) != jobId) return null
    if (canonicalBloodLocalFileId(sourceId) != sourceId) return null
    if (state !in bloodDownloadSidecarStates) return null
    if (size < 0L) return null
    val sha256 = when (val raw = fields["sha256"]) {
        null, BloodDownloadJsonNull -> null
        is String -> if (bloodDownloadSha256Hex.matches(raw)) raw else return null
        else -> return null
    }
    val totalBytes = when (val raw = fields["totalBytes"]) {
        null, BloodDownloadJsonNull -> null
        is Long -> if (raw >= 0L) raw else return null
        else -> return null
    }
    return BloodDownloadSidecar(jobId, sourceId, state, sha256, size, totalBytes)
}

/**
 * Native download engine: owns the job registry, the offline-v1/downloads
 * staging area, transfers, verification and atomic publication. All public
 * methods are suspend and safe to call from any coroutine; blocking work runs
 * on Dispatchers.IO via runInterruptible.
 *
 * Lock order (never inverted): `jobs` monitor, then [fileLock].
 *
 * [allowLoopbackHTTP] defaults to false: production refuses every plain-HTTP
 * stream URL (loopback included) at initial validation and at redirect-target
 * validation. Only JVM unit tests construct the store with true.
 */
internal class BloodDownloadStore(
    private val supportDir: File,
    private val resolver: BloodDownloadStreamResolver,
    private val emitEvent: (Map<String, Any?>) -> Unit,
    private val maxFileBytes: Long = BLOOD_DOWNLOAD_MAX_FILE_BYTES,
    private val quotaBytes: Long = BLOOD_DOWNLOAD_QUOTA_BYTES,
    private val allowLoopbackHTTP: Boolean = false,
    private val nowMs: () -> Long = System::currentTimeMillis,
    private val beforeVerifyHook: (File) -> Unit = {},
) {
    private enum class JobState { DOWNLOADING, PAUSING, PAUSED, CANCELLING, PUBLISHED, FAILED }

    private class DownloadJob(
        val jobId: String,
        val sourceId: String,
        val pluginId: String,
        val providerId: String,
        val providerHandle: Long,
        @Volatile var attempt: String,
        @Volatile var state: JobState = JobState.DOWNLOADING,
        @Volatile var bytes: Long = 0L,
        @Volatile var totalBytes: Long? = null,
        @Volatile var sha256: String? = null,
        @Volatile var lastError: String? = null,
        @Volatile var worker: Job? = null,
        @Volatile var activeConnection: HttpURLConnection? = null,
        @Volatile var generation: Long = 0L,
        @Volatile var lastProgressAtMs: Long = 0L,
        @Volatile var lastProgressBytes: Long = 0L,
    )

    private sealed class ResolveOutcome {
        data class Ok(val stream: BloodResolvedDownloadStream) : ResolveOutcome()
        data class Fail(val code: String, val message: String? = null) : ResolveOutcome()
    }

    private sealed class ReadOutcome {
        data class Complete(val size: Long, val sha256: String) : ReadOutcome()
        object Truncated : ReadOutcome()
        object CapExceeded : ReadOutcome()
        object Timeout : ReadOutcome()
        object IoError : ReadOutcome()
        object PartChanged : ReadOutcome()
    }

    private sealed class PublishOutcome {
        object Published : PublishOutcome()
        object Collision : PublishOutcome()
        object IoError : PublishOutcome()
    }

    private sealed class ChunkResult {
        data class Data(val bytes: ByteArray) : ChunkResult()
        object Eof : ChunkResult()
        data class Failure(val error: Throwable) : ChunkResult()
    }

    /**
     * Reads the response body on a dedicated daemon thread behind a bounded
     * queue so the worker loop can poll with a short wait and react to
     * pause/cancel within one poll interval. HttpURLConnection cannot be
     * unblocked from another thread (verified on the JVM: disconnect() and
     * stream.close() defer while a read is in progress, and the read timeout
     * cannot be changed mid-connection), so after [abandon] the pump thread
     * may linger until the socket read timeout; it publishes nothing once
     * abandoned and never writes to the staging file itself.
     */
    private class ChunkPump(input: InputStream, bufferBytes: Int) {
        private val queue = ArrayBlockingQueue<ChunkResult>(4)
        private val buffer = ByteArray(bufferBytes)

        @Volatile
        private var abandoned = false

        private val thread: Thread

        init {
            thread = Thread({ pump(input) }, "blood-download-pump").apply {
                isDaemon = true
                start()
            }
        }

        private fun pump(input: InputStream) {
            try {
                while (!abandoned) {
                    val count = input.read(buffer)
                    if (abandoned) return
                    if (count < 0) {
                        offer(ChunkResult.Eof)
                        return
                    }
                    if (count == 0) continue
                    offer(ChunkResult.Data(buffer.copyOf(count)))
                }
            } catch (error: Throwable) {
                if (!abandoned) offer(ChunkResult.Failure(error))
            }
        }

        private fun offer(result: ChunkResult) {
            try {
                while (!abandoned) {
                    if (queue.offer(result, 100L, TimeUnit.MILLISECONDS)) return
                }
            } catch (_: InterruptedException) {
                return
            }
        }

        @Throws(InterruptedIOException::class)
        fun poll(timeoutMs: Long): ChunkResult? = try {
            queue.poll(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            throw InterruptedIOException("cancelled")
        }

        fun abandon() {
            abandoned = true
        }
    }

    private val workerScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val jobs = LinkedHashMap<String, DownloadJob>()
    private val verifiedPublished = HashSet<String>()
    private var closed = false

    companion object {
        // Single process-wide lock serializing every native mutation of the
        // offline-v1 tree: sidecar writes, publication and reconcile deletes.
        private val fileLock = ReentrantLock()
    }

    // -- Paths ---------------------------------------------------------------

    private fun offlineRoot(): File = File(supportDir, BLOOD_DOWNLOAD_ROOT)
    private fun stagingDir(): File = File(offlineRoot(), BLOOD_DOWNLOAD_STAGING)
    private fun filesDir(): File = bloodLocalAudioFilesRoot(supportDir)
    private fun partFile(jobId: String): File = File(stagingDir(), jobId + BLOOD_DOWNLOAD_PART_SUFFIX)
    private fun sidecarFile(jobId: String): File = File(stagingDir(), jobId + BLOOD_DOWNLOAD_SIDECAR_SUFFIX)
    private fun publishedFile(sourceId: String): File = File(filesDir(), "$sourceId.bin")

    private fun sameOwner(first: File, second: File): Boolean = try {
        Files.getOwner(first.toPath(), LinkOption.NOFOLLOW_LINKS) ==
            Files.getOwner(second.toPath(), LinkOption.NOFOLLOW_LINKS)
    } catch (_: Exception) {
        false
    }

    /** Creates each private directory one level at a time and rejects symlinks. */
    private fun ensureDirectoriesLocked(): Boolean {
        try {
            if (Files.isSymbolicLink(supportDir.toPath())) return false
            if (!Files.exists(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS) &&
                !supportDir.mkdirs() &&
                !Files.isDirectory(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS)
            ) return false
            if (!Files.isDirectory(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS)) return false
            for (directory in listOf(offlineRoot(), stagingDir(), filesDir())) {
                val path = directory.toPath()
                if (Files.isSymbolicLink(path)) return false
                if (!Files.exists(path, LinkOption.NOFOLLOW_LINKS) &&
                    !directory.mkdir() &&
                    !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)
                ) return false
                if (!Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS) ||
                    !sameOwner(supportDir, directory)
                ) return false
            }
            return true
        } catch (_: Exception) {
            return false
        }
    }

    /** Accepts only a direct, non-symlink regular file in the downloads staging dir. */
    private fun isOwnedRegularStagingFile(candidate: File): Boolean {
        try {
            val directory = stagingDir()
            val path = candidate.toPath()
            if (path.parent != directory.toPath()) return false
            if (Files.isSymbolicLink(supportDir.toPath()) ||
                Files.isSymbolicLink(offlineRoot().toPath()) ||
                Files.isSymbolicLink(directory.toPath()) ||
                Files.isSymbolicLink(path)
            ) return false
            if (!Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)) return false
            if (candidate.canonicalFile.parentFile != directory.canonicalFile) return false
            return sameOwner(supportDir, offlineRoot()) &&
                sameOwner(supportDir, directory) &&
                sameOwner(supportDir, candidate)
        } catch (_: Exception) {
            return false
        }
    }

    /**
     * Bytes consumed across the whole offline-v1 tree, walked recursively;
     * caller holds [fileLock]. Published copies (files/), native download
     * staging and sidecars (downloads/), the Dart OfflineStore's local-import
     * staging (partial/) and the transient native import staging (incoming/)
     * all share one quota, so every writer's on-disk bytes are counted —
     * including bytes other in-flight jobs wrote after this transfer started.
     * Symlinks are never followed or counted. The walk is depth/entry bounded
     * and fails closed (reports the quota exhausted) when a bound is hit or
     * the root itself is a symlink; it early-exits once over [quotaBytes].
     */
    private fun quotaUsedBytesLocked(): Long {
        val root = offlineRoot()
        if (Files.isSymbolicLink(root.toPath())) return quotaBytes + 1L
        var total = 0L
        var visited = 0
        val stack = ArrayDeque<Pair<File, Int>>()
        stack.addLast(root to 0)
        while (stack.isNotEmpty()) {
            val (directory, depth) = stack.removeLast()
            if (depth > BLOOD_DOWNLOAD_QUOTA_WALK_MAX_DEPTH) return quotaBytes + 1L
            val children = try {
                if (Files.isSymbolicLink(directory.toPath())) return quotaBytes + 1L
                directory.listFiles()
            } catch (_: Exception) {
                null
            } ?: continue
            for (child in children) {
                visited += 1
                if (visited > BLOOD_DOWNLOAD_QUOTA_WALK_MAX_ENTRIES) return quotaBytes + 1L
                try {
                    val path = child.toPath()
                    if (Files.isSymbolicLink(path)) continue
                    when {
                        Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS) -> {
                            total += child.length()
                            if (total > quotaBytes) return total
                        }
                        Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS) ->
                            stack.addLast(child to depth + 1)
                    }
                } catch (_: Exception) {
                }
            }
        }
        return total
    }

    /**
     * Fail-closed reservation check for a transfer whose total size is known
     * (Content-Length / Content-Range total): completing the job would push
     * the shared offline-v1 tree past [quotaBytes]. Caller holds [fileLock].
     * The per-chunk locked re-check in [readBody] backstops this against
     * concurrent writers between the reservation and the first body byte.
     */
    private fun quotaReservationExceededLocked(jobId: String, totalBytes: Long): Boolean {
        val used = quotaUsedBytesLocked()
        if (used > quotaBytes) return true
        val part = partFile(jobId)
        val ownPart = if (part.isFile) part.length() else 0L
        return used - ownPart + totalBytes > quotaBytes
    }

    // -- Sidecars --------------------------------------------------------------

    private fun writeSidecarLocked(
        job: DownloadJob,
        state: String,
        sha256: String? = null,
        size: Long = job.bytes,
    ): Boolean = writeSidecarMetaLocked(
        BloodDownloadSidecar(job.jobId, job.sourceId, state, sha256, size, job.totalBytes),
    )

    private fun writeSidecarMetaLocked(meta: BloodDownloadSidecar): Boolean {
        if (canonicalBloodLocalFileId(meta.jobId) == null) return false
        val tmp = File(stagingDir(), meta.jobId + BLOOD_DOWNLOAD_SIDECAR_TMP_SUFFIX)
        return try {
            tmp.writeText(bloodDownloadSidecarToJson(meta), StandardCharsets.UTF_8)
            Files.move(
                tmp.toPath(),
                sidecarFile(meta.jobId).toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
            true
        } catch (_: Exception) {
            tmp.delete()
            false
        }
    }

    private fun parseSidecarFile(file: File): BloodDownloadSidecar? = try {
        if (!file.isFile || file.length() > BLOOD_DOWNLOAD_SIDECAR_MAX_BYTES) {
            null
        } else {
            parseBloodDownloadSidecarJson(file.readText(StandardCharsets.UTF_8))
        }
    } catch (_: Exception) {
        null
    }

    private fun deletePartLocked(jobId: String) {
        if (canonicalBloodLocalFileId(jobId) == null) return
        val part = partFile(jobId)
        if (Files.exists(part.toPath(), LinkOption.NOFOLLOW_LINKS)) part.delete()
    }

    private fun deleteSidecarLocked(jobId: String) {
        if (canonicalBloodLocalFileId(jobId) == null) return
        for (file in listOf(
            sidecarFile(jobId),
            File(stagingDir(), jobId + BLOOD_DOWNLOAD_SIDECAR_TMP_SUFFIX),
        )) {
            if (Files.exists(file.toPath(), LinkOption.NOFOLLOW_LINKS)) file.delete()
        }
    }

    private fun truncatePartLocked(jobId: String) {
        try {
            FileOutputStream(partFile(jobId), false).close()
        } catch (_: Exception) {
        }
    }

    // -- Events ----------------------------------------------------------------

    private fun jobEvent(
        job: DownloadJob,
        action: String,
        error: String? = null,
        retryAfterMs: Long? = null,
    ): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>()
        map["jobId"] = job.jobId
        map["attempt"] = job.attempt
        map["action"] = action
        map["bytes"] = job.bytes.toString()
        job.totalBytes?.let { map["totalBytes"] = it.toString() }
        if (error != null) map["error"] = error
        if (retryAfterMs != null) map["retryAfterMs"] = retryAfterMs
        return map
    }

    private fun emit(job: DownloadJob, action: String, error: String? = null, retryAfterMs: Long? = null) {
        emitEvent(jobEvent(job, action, error, retryAfterMs))
    }

    private fun maybeEmitProgress(job: DownloadJob) {
        val now = nowMs()
        val bytes = job.bytes
        if (now - job.lastProgressAtMs >= BLOOD_DOWNLOAD_PROGRESS_INTERVAL_MS ||
            bytes - job.lastProgressBytes >= BLOOD_DOWNLOAD_PROGRESS_DELTA_BYTES
        ) {
            job.lastProgressAtMs = now
            job.lastProgressBytes = bytes
            emit(job, "progress")
        }
    }

    // -- Argument parsing --------------------------------------------------------

    private data class StartArgs(
        val jobId: String,
        val attempt: String,
        val sourceId: String,
        val pluginId: String,
        val providerId: String,
        val providerHandle: Long,
    )

    private fun parseProviderToken(value: Any?): String? =
        (value as? String)?.takeIf {
            it.length <= MAX_PROVIDER_ID_CHARS && bloodDownloadSafeToken.matches(it)
        }

    private fun parseStartArgs(args: Map<*, *>?): StartArgs? {
        if (args == null) return null
        val jobId = canonicalBloodLocalFileId(args["jobId"]) ?: return null
        val attempt = canonicalBloodLocalFileId(args["attempt"]) ?: return null
        val sourceId = canonicalBloodLocalFileId(args["sourceId"]) ?: return null
        val pluginId = parseProviderToken(args["pluginId"]) ?: return null
        val providerId = parseProviderToken(args["providerId"]) ?: return null
        val handle = (args["providerHandle"] as? Number)?.toLong() ?: return null
        if (handle == 0L) return null
        return StartArgs(jobId, attempt, sourceId, pluginId, providerId, handle)
    }

    private fun parseJobAttempt(args: Map<*, *>?): Pair<String, String>? {
        if (args == null) return null
        val jobId = canonicalBloodLocalFileId(args["jobId"]) ?: return null
        val attempt = canonicalBloodLocalFileId(args["attempt"]) ?: return null
        return jobId to attempt
    }

    /**
     * Blood mints attempt serials monotonically (D34): every resume carries a
     * fresh serial strictly greater than the job's current one. A lower or
     * duplicate serial is stale and must never rewind the job's attempt, so
     * resume refuses it with `stale_attempt` before resolving or writing.
     */
    private fun isFreshResumeAttempt(currentAttempt: String, incomingAttempt: String): Boolean {
        val current = currentAttempt.toULongOrNull() ?: return false
        val incoming = incomingAttempt.toULongOrNull() ?: return false
        return incoming > current
    }

    // -- Resolution ----------------------------------------------------------------

    private fun validateResolvedStream(stream: BloodResolvedDownloadStream): BloodDownloadUrlCheck {
        if (!bloodDownloadMimeAccepted(stream.mime)) return BloodDownloadUrlCheck.INVALID
        return checkBloodDownloadUrl(stream.url, stream.expiresAtMs, nowMs(), allowLoopbackHTTP)
    }

    /** Resolves and validates; an expired grant gets one in-attempt re-resolve. */
    private fun resolveValidated(
        providerHandle: Long,
        pluginId: String,
        providerId: String,
    ): ResolveOutcome {
        var stream = try {
            resolver.resolve(providerHandle, pluginId, providerId)
        } catch (_: Throwable) {
            return ResolveOutcome.Fail(BloodDownloadErrors.RESOLVE_FAILED)
        }
        var check = validateResolvedStream(stream)
        if (check == BloodDownloadUrlCheck.EXPIRED) {
            stream = try {
                resolver.resolve(providerHandle, pluginId, providerId)
            } catch (_: Throwable) {
                return ResolveOutcome.Fail(BloodDownloadErrors.RESOLVE_FAILED)
            }
            check = validateResolvedStream(stream)
        }
        return when (check) {
            BloodDownloadUrlCheck.OK -> ResolveOutcome.Ok(stream)
            BloodDownloadUrlCheck.EXPIRED ->
                ResolveOutcome.Fail(BloodDownloadErrors.UNSUPPORTED_STREAM, "stream_expired")
            BloodDownloadUrlCheck.INVALID ->
                ResolveOutcome.Fail(BloodDownloadErrors.UNSUPPORTED_STREAM, "invalid_stream")
        }
    }

    // -- Public channel API ----------------------------------------------------------

    suspend fun startDownload(args: Map<*, *>?): BloodDownloadCallResult {
        val parsed = parseStartArgs(args)
            ?: return BloodDownloadCallResult.Error(BloodDownloadErrors.INVALID_ARGS)
        synchronized(jobs) {
            if (closed) return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "closed")
            if (jobs.containsKey(parsed.jobId)) {
                return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "download_conflict")
            }
        }
        return runInterruptible(Dispatchers.IO) {
            fileLock.withLock {
                if (!ensureDirectoriesLocked()) {
                    return@runInterruptible BloodDownloadCallResult.Error(
                        BloodDownloadErrors.FAILED, "storage_unavailable",
                    )
                }
                if (partFile(parsed.jobId).exists() || sidecarFile(parsed.jobId).exists()) {
                    return@runInterruptible BloodDownloadCallResult.Error(
                        BloodDownloadErrors.FAILED, "download_conflict",
                    )
                }
                if (Files.exists(publishedFile(parsed.sourceId).toPath(), LinkOption.NOFOLLOW_LINKS)) {
                    return@runInterruptible BloodDownloadCallResult.Error(
                        BloodDownloadErrors.FAILED, "source_conflict",
                    )
                }
                if (quotaUsedBytesLocked() >= quotaBytes) {
                    return@runInterruptible BloodDownloadCallResult.Error(BloodDownloadErrors.QUOTA_EXCEEDED)
                }
            }
            when (val outcome = resolveValidated(parsed.providerHandle, parsed.pluginId, parsed.providerId)) {
                is ResolveOutcome.Fail ->
                    return@runInterruptible BloodDownloadCallResult.Error(outcome.code, outcome.message)
                is ResolveOutcome.Ok -> {
                    val job = DownloadJob(
                        jobId = parsed.jobId,
                        sourceId = parsed.sourceId,
                        pluginId = parsed.pluginId,
                        providerId = parsed.providerId,
                        providerHandle = parsed.providerHandle,
                        attempt = parsed.attempt,
                    )
                    val registered = synchronized(jobs) {
                        if (closed || jobs.containsKey(parsed.jobId)) {
                            null
                        } else {
                            jobs[parsed.jobId] = job
                            job
                        }
                    } ?: return@runInterruptible BloodDownloadCallResult.Error(
                        BloodDownloadErrors.FAILED, "download_conflict",
                    )
                    val sidecarWritten = fileLock.withLock {
                        writeSidecarLocked(registered, "downloading", size = 0L)
                    }
                    if (!sidecarWritten) {
                        synchronized(jobs) { jobs.remove(parsed.jobId) }
                        return@runInterruptible BloodDownloadCallResult.Error(
                            BloodDownloadErrors.FAILED, "storage_unavailable",
                        )
                    }
                    launchWorker(registered, outcome.stream, resumeFrom = 0L)
                    BloodDownloadCallResult.Success(
                        mapOf(
                            "jobId" to registered.jobId,
                            "state" to "downloading",
                            "bytes" to "0",
                        ),
                    )
                }
            }
        }
    }

    suspend fun pauseDownload(args: Map<*, *>?): BloodDownloadCallResult {
        val (jobId, attempt) = parseJobAttempt(args)
            ?: return BloodDownloadCallResult.Error(BloodDownloadErrors.INVALID_ARGS)
        val job = synchronized(jobs) { jobs[jobId] }
            ?: return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "unknown_job")
        if (job.attempt != attempt) {
            return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "stale_attempt")
        }
        val worker = synchronized(jobs) {
            when (job.state) {
                JobState.DOWNLOADING -> {
                    job.state = JobState.PAUSING
                    job.worker
                }
                JobState.PAUSED -> null
                else -> return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "download_not_active")
            }
        }
        if (worker != null) {
            worker.cancel()
            job.activeConnection?.disconnect()
            withTimeoutOrNull(WORKER_JOIN_TIMEOUT_MS) { worker.join() }
        }
        // If the worker did not process the cancellation (join timeout or a
        // null-worker race), complete the transition here; exactly one side
        // performs the PAUSING -> PAUSED transition and emits the event.
        val transitionedHere = synchronized(jobs) {
            if (job.state == JobState.PAUSING) {
                job.state = JobState.PAUSED
                true
            } else {
                false
            }
        }
        if (transitionedHere) {
            runInterruptible(Dispatchers.IO) {
                fileLock.withLock { writeSidecarLocked(job, "paused", size = job.bytes) }
            }
            emit(job, "paused")
        }
        return BloodDownloadCallResult.Success(
            mapOf("jobId" to jobId, "state" to "paused", "bytes" to job.bytes.toString()),
        )
    }

    suspend fun resumeDownload(args: Map<*, *>?): BloodDownloadCallResult {
        val (jobId, attempt) = parseJobAttempt(args)
            ?: return BloodDownloadCallResult.Error(BloodDownloadErrors.INVALID_ARGS)
        val job = synchronized(jobs) { jobs[jobId] }
            ?: return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "unknown_job")
        synchronized(jobs) {
            when (job.state) {
                JobState.PAUSED, JobState.FAILED -> Unit
                JobState.PUBLISHED ->
                    return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "already_published")
                else ->
                    return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "download_active")
            }
            // Fence stale/duplicate resumes before any resolve or byte: only a
            // fresh Blood-minted serial (strictly greater than the current
            // one) may move the job forward.
            if (!isFreshResumeAttempt(job.attempt, attempt)) {
                return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "stale_attempt")
            }
        }
        return runInterruptible(Dispatchers.IO) {
            val partial = fileLock.withLock {
                if (!ensureDirectoriesLocked()) {
                    return@runInterruptible BloodDownloadCallResult.Error(
                        BloodDownloadErrors.FAILED, "storage_unavailable",
                    )
                }
                val part = partFile(jobId)
                when {
                    !part.exists() -> 0L
                    !isOwnedRegularStagingFile(part) -> {
                        part.delete()
                        0L
                    }
                    else -> part.length()
                }
            }
            if (partial > maxFileBytes) {
                fileLock.withLock { deletePartLocked(jobId) }
                return@runInterruptible BloodDownloadCallResult.Error(BloodDownloadErrors.QUOTA_EXCEEDED)
            }
            val used = fileLock.withLock { quotaUsedBytesLocked() }
            if (used >= quotaBytes) {
                return@runInterruptible BloodDownloadCallResult.Error(BloodDownloadErrors.QUOTA_EXCEEDED)
            }
            when (val outcome = resolveValidated(job.providerHandle, job.pluginId, job.providerId)) {
                is ResolveOutcome.Fail ->
                    return@runInterruptible BloodDownloadCallResult.Error(outcome.code, outcome.message)
                is ResolveOutcome.Ok -> {
                    // Re-check state and attempt freshness at assignment time:
                    // a concurrent resume may have moved the job while this
                    // call was resolving.
                    var startFailure = "download_active"
                    val started = synchronized(jobs) {
                        if (closed || (job.state != JobState.PAUSED && job.state != JobState.FAILED)) {
                            false
                        } else if (!isFreshResumeAttempt(job.attempt, attempt)) {
                            startFailure = "stale_attempt"
                            false
                        } else {
                            job.attempt = attempt
                            job.state = JobState.DOWNLOADING
                            job.lastError = null
                            job.bytes = partial
                            fileLock.withLock {
                                writeSidecarLocked(job, "downloading", size = partial)
                            }
                            true
                        }
                    }
                    if (!started) {
                        return@runInterruptible BloodDownloadCallResult.Error(
                            BloodDownloadErrors.FAILED, startFailure,
                        )
                    }
                    emit(job, "resumed")
                    launchWorker(job, outcome.stream, resumeFrom = partial)
                    BloodDownloadCallResult.Success(
                        mapOf(
                            "jobId" to jobId,
                            "state" to "downloading",
                            "bytes" to partial.toString(),
                        ),
                    )
                }
            }
        }
    }

    suspend fun cancelDownload(args: Map<*, *>?): BloodDownloadCallResult {
        val (jobId, attempt) = parseJobAttempt(args)
            ?: return BloodDownloadCallResult.Error(BloodDownloadErrors.INVALID_ARGS)
        val job = synchronized(jobs) { jobs[jobId] }
        if (job == null) {
            // Idempotent: clean any orphaned on-disk leftovers for this jobId.
            runInterruptible(Dispatchers.IO) {
                fileLock.withLock {
                    deletePartLocked(jobId)
                    deleteSidecarLocked(jobId)
                }
            }
            return BloodDownloadCallResult.Success(mapOf("jobId" to jobId, "state" to "cancelled"))
        }
        if (job.attempt != attempt) {
            return BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED, "stale_attempt")
        }
        val worker = synchronized(jobs) {
            when (job.state) {
                JobState.DOWNLOADING, JobState.PAUSING -> {
                    job.state = JobState.CANCELLING
                    job.worker
                }
                JobState.CANCELLING -> job.worker
                JobState.PAUSED, JobState.FAILED -> null
                JobState.PUBLISHED ->
                    return BloodDownloadCallResult.Success(mapOf("jobId" to jobId, "state" to "published"))
            }
        }
        if (worker != null) {
            worker.cancel()
            job.activeConnection?.disconnect()
            withTimeoutOrNull(WORKER_JOIN_TIMEOUT_MS) { worker.join() }
        }
        // Whoever removes the job from the registry deletes the files and
        // emits the terminal event, so both happen exactly once.
        val removedHere = synchronized(jobs) { jobs.remove(jobId) != null }
        if (removedHere) {
            runInterruptible(Dispatchers.IO) {
                fileLock.withLock {
                    deletePartLocked(jobId)
                    deleteSidecarLocked(jobId)
                }
            }
            emit(job, "cancelled")
        }
        return BloodDownloadCallResult.Success(
            mapOf("jobId" to jobId, "state" to "cancelled", "bytes" to job.bytes.toString()),
        )
    }

    suspend fun removeDownload(args: Map<*, *>?): BloodDownloadCallResult {
        if (args == null) return BloodDownloadCallResult.Error(BloodDownloadErrors.INVALID_ARGS)
        val jobId = canonicalBloodLocalFileId(args["jobId"])
            ?: return BloodDownloadCallResult.Error(BloodDownloadErrors.INVALID_ARGS)
        val sourceId = canonicalBloodLocalFileId(args["sourceId"])
            ?: return BloodDownloadCallResult.Error(BloodDownloadErrors.INVALID_ARGS)
        val job = synchronized(jobs) { jobs[jobId] }
        var worker: Job? = null
        if (job != null) {
            worker = synchronized(jobs) {
                when (job.state) {
                    JobState.DOWNLOADING, JobState.PAUSING -> {
                        job.state = JobState.CANCELLING
                        job.worker
                    }
                    else -> null
                }
            }
            if (worker != null) {
                worker.cancel()
                job.activeConnection?.disconnect()
                withTimeoutOrNull(WORKER_JOIN_TIMEOUT_MS) { worker.join() }
            }
        }
        val removedHere = synchronized(jobs) { jobs.remove(jobId) != null }
        val tiedToSource = job?.sourceId == sourceId
        runInterruptible(Dispatchers.IO) {
            fileLock.withLock {
                ensureDirectoriesLocked()
                // Only delete a published copy when this jobId is tied to the
                // sourceId (registry or sidecar), so a remove can never delete
                // an unrelated local import sharing offline-v1/files.
                val sidecarSource = parseSidecarFile(sidecarFile(jobId))?.sourceId
                deletePartLocked(jobId)
                deleteSidecarLocked(jobId)
                verifiedPublished.remove(jobId)
                if (tiedToSource || sidecarSource == sourceId) {
                    val published = publishedFile(sourceId)
                    if (Files.exists(published.toPath(), LinkOption.NOFOLLOW_LINKS) &&
                        isOwnedRegularBloodLocalAudioFile(supportDir, published)
                    ) {
                        published.delete()
                    }
                }
            }
        }
        if (removedHere && worker != null) {
            job?.let { emit(it, "cancelled") }
        }
        return BloodDownloadCallResult.Success(mapOf("jobId" to jobId, "state" to "removed"))
    }

    suspend fun listDownloads(): BloodDownloadCallResult {
        val snapshot = synchronized(jobs) { jobs.values.toList() }
        return runInterruptible(Dispatchers.IO) {
            fileLock.withLock {
                if (!ensureDirectoriesLocked()) {
                    return@runInterruptible BloodDownloadCallResult.Error(
                        BloodDownloadErrors.FAILED, "storage_unavailable",
                    )
                }
                val rows = ArrayList<Map<String, Any?>>()
                val seen = HashSet<String>()
                for (job in snapshot) {
                    seen += job.jobId
                    rows += liveRow(job)
                }
                reconcileDiskLocked(seen, rows)
                BloodDownloadCallResult.Success(mapOf("downloads" to rows))
            }
        }
    }

    fun close() {
        synchronized(jobs) {
            if (closed) return
            closed = true
        }
        workerScope.cancel()
    }

    internal suspend fun joinWorkers(timeoutMs: Long = 10_000L) {
        withTimeoutOrNull(timeoutMs) {
            val scopeJob = workerScope.coroutineContext[Job]
            if (scopeJob != null) {
                for (child in scopeJob.children) {
                    child.join()
                }
            }
        }
    }

    // -- List rows ------------------------------------------------------------------

    private fun liveRow(job: DownloadJob): Map<String, Any?> {
        val row = LinkedHashMap<String, Any?>()
        row["jobId"] = job.jobId
        row["sourceId"] = job.sourceId
        row["bytes"] = job.bytes.toString()
        job.totalBytes?.let { row["totalBytes"] = it.toString() }
        when (job.state) {
            JobState.DOWNLOADING, JobState.PAUSING -> row["state"] = "downloading"
            JobState.PAUSED, JobState.CANCELLING -> row["state"] = "paused"
            JobState.FAILED -> {
                row["state"] = "failed"
                job.lastError?.let { row["error"] = it }
            }
            JobState.PUBLISHED -> {
                row["state"] = "published"
                job.sha256?.let { row["sha256"] = it }
            }
        }
        return row
    }

    private fun diskRow(
        meta: BloodDownloadSidecar,
        state: String,
        bytes: Long,
        error: String? = null,
    ): Map<String, Any?> {
        val row = LinkedHashMap<String, Any?>()
        row["jobId"] = meta.jobId
        row["sourceId"] = meta.sourceId
        row["state"] = state
        row["bytes"] = bytes.toString()
        meta.totalBytes?.let { row["totalBytes"] = it.toString() }
        meta.sha256?.let { row["sha256"] = it }
        if (error != null) row["error"] = error
        return row
    }

    /** Cold-start reconciliation of the staging area and published copies. */
    private fun reconcileDiskLocked(seen: Set<String>, rows: MutableList<Map<String, Any?>>) {
        val children = stagingDir().listFiles() ?: emptyArray()
        for (child in children) {
            val name = child.name
            when {
                name.endsWith(BLOOD_DOWNLOAD_SIDECAR_TMP_SUFFIX) -> child.delete()
                name.endsWith(BLOOD_DOWNLOAD_PART_SUFFIX) -> {
                    val jobId = name.removeSuffix(BLOOD_DOWNLOAD_PART_SUFFIX)
                    if (jobId in seen) continue
                    // A partial without a sidecar belongs to no known job.
                    if (canonicalBloodLocalFileId(jobId) == null || !sidecarFile(jobId).isFile) {
                        child.delete()
                    }
                }
            }
        }
        for (child in children) {
            val name = child.name
            if (!name.endsWith(BLOOD_DOWNLOAD_SIDECAR_SUFFIX)) continue
            val jobId = name.removeSuffix(BLOOD_DOWNLOAD_SIDECAR_SUFFIX)
            if (jobId in seen) continue
            val meta = parseSidecarFile(child)
            if (meta == null || meta.jobId != jobId) {
                child.delete()
                continue
            }
            val part = partFile(jobId)
            val published = publishedFile(meta.sourceId)
            val publishedExists = Files.exists(published.toPath(), LinkOption.NOFOLLOW_LINKS) &&
                isOwnedRegularBloodLocalAudioFile(supportDir, published)
            if (meta.sha256 != null) {
                // Sidecar records a published copy: re-hash against it.
                if (!publishedExists) {
                    rows += diskRow(meta, "revoked", 0L, "missing")
                    child.delete()
                    continue
                }
                if (jobId in verifiedPublished) {
                    rows += diskRow(meta, "published", meta.size)
                    continue
                }
                val hashed = hashFileFully(published)
                if (hashed == null) {
                    rows += diskRow(meta, "failed", meta.size, "io_error")
                    continue
                }
                if (hashed.first == meta.size && hashed.second == meta.sha256) {
                    verifiedPublished += jobId
                    rows += diskRow(meta, "published", meta.size)
                    // A staging name left by a crash between link and delete.
                    if (part.exists() && isOwnedRegularStagingFile(part)) part.delete()
                } else {
                    // Tampered published copy: report revoked and remove it so
                    // the strict playback resolver can never serve those bytes.
                    rows += diskRow(meta, "revoked", hashed.first, "digest_mismatch")
                    published.delete()
                    child.delete()
                }
            } else {
                // No published copy recorded: a staging partial is resumable.
                if (part.isFile && isOwnedRegularStagingFile(part)) {
                    val size = part.length()
                    rows += diskRow(meta, "paused", size)
                    if (meta.state != "paused" || meta.size != size) {
                        writeSidecarMetaLocked(meta.copy(state = "paused", size = size))
                    }
                } else {
                    // Stale sidecar without bytes: the job expired on restart.
                    child.delete()
                }
            }
        }
    }

    // -- Worker ---------------------------------------------------------------------

    private fun launchWorker(job: DownloadJob, stream: BloodResolvedDownloadStream, resumeFrom: Long) {
        job.lastProgressAtMs = nowMs()
        job.lastProgressBytes = job.bytes
        // Every worker launch mints a new generation; a superseded worker
        // fences itself out of every state transition so a resumed job can
        // never be corrupted by a late-finishing previous worker.
        val generation = synchronized(jobs) { ++job.generation }
        job.worker = workerScope.launch {
            try {
                runInterruptible(Dispatchers.IO) {
                    transferBlocking(job, generation, stream, resumeFrom)
                }
                // Normal exit without a terminal transition means a pause or
                // cancel raced the worker between its last check and return.
                when (job.state) {
                    JobState.PAUSING, JobState.CANCELLING, JobState.DOWNLOADING ->
                        onWorkerCancelled(job, generation)
                    else -> Unit
                }
            } catch (_: CancellationException) {
                onWorkerCancelled(job, generation)
            } catch (_: SocketTimeoutException) {
                failJob(job, generation, "timeout", deletePart = false)
            } catch (_: InterruptedIOException) {
                onWorkerCancelled(job, generation)
            } catch (_: Throwable) {
                failJob(job, generation, "io_error", deletePart = false)
            }
        }
    }

    private fun onWorkerCancelled(job: DownloadJob, generation: Long) {
        var action: String? = null
        var deleteFiles = false
        var writePausedSidecar = false
        synchronized(jobs) {
            if (job.generation != generation) return
            when (job.state) {
                JobState.PAUSING -> {
                    job.state = JobState.PAUSED
                    action = "paused"
                    writePausedSidecar = true
                }
                JobState.CANCELLING -> {
                    if (jobs.remove(job.jobId) != null) {
                        action = "cancelled"
                        deleteFiles = true
                    }
                }
                JobState.DOWNLOADING -> {
                    // Store close: leave the partial resumable, emit nothing.
                    job.state = JobState.PAUSED
                    writePausedSidecar = true
                }
                else -> Unit
            }
        }
        if (deleteFiles || writePausedSidecar) {
            fileLock.withLock {
                if (deleteFiles) {
                    deletePartLocked(job.jobId)
                    deleteSidecarLocked(job.jobId)
                } else {
                    writeSidecarLocked(job, "paused", size = job.bytes)
                }
            }
        }
        if (action != null) emit(job, action)
    }

    /**
     * The worker may only make progress while its job is DOWNLOADING and its
     * generation is current; anything else aborts the transfer at the next
     * chunk boundary (bounded by [PUMP_POLL_MS] in the body read loop).
     */
    private fun ensureTransferActive(job: DownloadJob, generation: Long) {
        if (Thread.currentThread().isInterrupted) throw InterruptedIOException("cancelled")
        if (job.state != JobState.DOWNLOADING || job.generation != generation) {
            throw InterruptedIOException("cancelled")
        }
    }

    private fun failJob(job: DownloadJob, generation: Long, error: String, deletePart: Boolean) {
        val transitioned = synchronized(jobs) {
            if (job.state != JobState.DOWNLOADING || job.generation != generation) {
                false
            } else {
                job.state = JobState.FAILED
                job.lastError = error
                true
            }
        }
        if (!transitioned) return
        fileLock.withLock {
            if (deletePart) deletePartLocked(job.jobId)
            writeSidecarLocked(job, "failed", size = if (deletePart) 0L else job.bytes)
        }
        emit(job, "failed", error)
    }

    private fun pauseRateLimited(job: DownloadJob, generation: Long, retryAfterMs: Long) {
        val transitioned = synchronized(jobs) {
            if (job.state != JobState.DOWNLOADING || job.generation != generation) {
                false
            } else {
                job.state = JobState.PAUSED
                job.lastError = "rate_limited"
                true
            }
        }
        if (!transitioned) return
        fileLock.withLock { writeSidecarLocked(job, "paused", size = job.bytes) }
        emit(job, "paused", error = "rate_limited", retryAfterMs = retryAfterMs)
    }

    // -- Transfer ---------------------------------------------------------------------

    private fun sanitizeProviderHeader(name: String, value: String): Boolean {
        if (!bloodDownloadHeaderName.matches(name)) return false
        if (name.lowercase() in bloodDownloadBlockedHeaders) return false
        if (value.isEmpty() || value.length > MAX_PROVIDER_HEADER_VALUE_CHARS) return false
        if (value.any { it == '\r' || it == '\n' || it.isISOControl() }) return false
        return true
    }

    private fun openConnection(stream: BloodResolvedDownloadStream, rangeStart: Long): HttpURLConnection {
        val url = try {
            URI(stream.url).toURL()
        } catch (_: Exception) {
            throw IOException("invalid stream url")
        }
        val conn = url.openConnection() as? HttpURLConnection
            ?: throw IOException("stream url is not http")
        conn.connectTimeout = BLOOD_DOWNLOAD_CONNECT_TIMEOUT_MS
        conn.readTimeout = BLOOD_DOWNLOAD_READ_TIMEOUT_MS
        conn.instanceFollowRedirects = false
        conn.setRequestProperty("Accept-Encoding", "identity")
        conn.setRequestProperty("User-Agent", BLOOD_DOWNLOAD_USER_AGENT)
        var applied = 0
        for ((name, value) in stream.headers) {
            if (applied >= MAX_PROVIDER_HEADERS) break
            if (sanitizeProviderHeader(name, value)) {
                conn.setRequestProperty(name, value)
                applied += 1
            }
        }
        if (rangeStart > 0L) {
            conn.setRequestProperty("Range", "bytes=$rangeStart-")
        }
        return conn
    }

    private fun resolveRedirectUrl(current: String, location: String?): String? {
        if (location.isNullOrBlank()) return null
        return try {
            URI(current).resolve(location.trim()).toString()
        } catch (_: Exception) {
            null
        }
    }

    private fun transferBlocking(
        job: DownloadJob,
        generation: Long,
        initialStream: BloodResolvedDownloadStream,
        resumeFrom: Long,
    ) {
        var stream = initialStream
        var rangeStart = resumeFrom
        var retriedResolve = false
        var redirects = 0
        var requests = 0
        while (true) {
            ensureTransferActive(job, generation)
            requests += 1
            if (requests > MAX_REQUESTS_PER_JOB) {
                failJob(job, generation, "http_error", deletePart = false)
                return
            }
            val conn = try {
                openConnection(stream, rangeStart)
            } catch (_: Throwable) {
                failJob(job, generation, "io_error", deletePart = false)
                return
            }
            job.activeConnection = conn
            try {
                val code = try {
                    conn.responseCode
                } catch (_: SocketTimeoutException) {
                    failJob(job, generation, "timeout", deletePart = false)
                    return
                } catch (_: Throwable) {
                    failJob(job, generation, "io_error", deletePart = false)
                    return
                }
                when (code) {
                    HTTP_STATUS_OK -> {
                        if (rangeStart > 0L) {
                            // Range ignored: discard the partial and restart from
                            // zero on this same connection.
                            ensureTransferActive(job, generation)
                            rangeStart = 0L
                            job.bytes = 0L
                            fileLock.withLock { truncatePartLocked(job.jobId) }
                        }
                        val total = conn.contentLengthLong.takeIf { it >= 0L }
                        if (total != null && total > maxFileBytes) {
                            failJob(job, generation, "quota_exceeded", deletePart = true)
                            return
                        }
                        // Reserve against the shared quota up front when the
                        // total is known, before any body byte is read.
                        if (total != null && fileLock.withLock {
                                quotaReservationExceededLocked(job.jobId, total)
                            }
                        ) {
                            failJob(job, generation, "quota_exceeded", deletePart = true)
                            return
                        }
                        job.totalBytes = total
                        handleReadOutcome(
                            job,
                            generation,
                            readBody(job, generation, conn, append = false, expectedBytes = total, rangeStart = 0L),
                        )
                        return
                    }
                    HTTP_STATUS_PARTIAL -> {
                        if (rangeStart <= 0L) {
                            failJob(job, generation, "http_error", deletePart = true)
                            return
                        }
                        val contentRange = parseBloodDownloadContentRange(
                            conn.getHeaderField("Content-Range"),
                        )
                        if (contentRange == null || contentRange.start != rangeStart) {
                            // Wrong segment: discard the partial and restart from
                            // zero with a fresh request (no Range header).
                            ensureTransferActive(job, generation)
                            rangeStart = 0L
                            job.bytes = 0L
                            fileLock.withLock { truncatePartLocked(job.jobId) }
                            continue
                        }
                        val span = contentRange.end - contentRange.start + 1L
                        val total = contentRange.total
                        if (contentRange.end >= maxFileBytes || (total != null && total > maxFileBytes)) {
                            failJob(job, generation, "quota_exceeded", deletePart = true)
                            return
                        }
                        // Reserve the full object size against the shared quota
                        // (the kept partial already counts in the walk).
                        if (total != null && fileLock.withLock {
                                quotaReservationExceededLocked(job.jobId, total)
                            }
                        ) {
                            failJob(job, generation, "quota_exceeded", deletePart = true)
                            return
                        }
                        job.totalBytes = total
                        handleReadOutcome(
                            job,
                            generation,
                            readBody(job, generation, conn, append = true, expectedBytes = span, rangeStart = rangeStart),
                        )
                        return
                    }
                    HTTP_STATUS_FORBIDDEN -> {
                        if (retriedResolve) {
                            failJob(job, generation, "access_denied", deletePart = false)
                            return
                        }
                        retriedResolve = true
                        when (val outcome = resolveValidated(job.providerHandle, job.pluginId, job.providerId)) {
                            is ResolveOutcome.Fail -> {
                                failJob(job, generation, outcome.message ?: outcome.code, deletePart = false)
                                return
                            }
                            is ResolveOutcome.Ok -> {
                                stream = outcome.stream
                                continue
                            }
                        }
                    }
                    HTTP_STATUS_RATE_LIMITED -> {
                        val retryAfterMs = parseBloodDownloadRetryAfterMs(
                            conn.getHeaderField("Retry-After"),
                            nowMs(),
                        )
                        pauseRateLimited(job, generation, retryAfterMs)
                        return
                    }
                    in 300..399 -> {
                        if (redirects >= BLOOD_DOWNLOAD_MAX_REDIRECTS) {
                            failJob(job, generation, "http_error", deletePart = false)
                            return
                        }
                        val next = resolveRedirectUrl(stream.url, conn.getHeaderField("Location"))
                        if (next == null ||
                            checkBloodDownloadUrl(next, null, nowMs(), allowLoopbackHTTP) !=
                            BloodDownloadUrlCheck.OK
                        ) {
                            failJob(job, generation, "unsupported_stream", deletePart = false)
                            return
                        }
                        redirects += 1
                        stream = stream.copy(url = next)
                        continue
                    }
                    else -> {
                        failJob(job, generation, "http_error", deletePart = false)
                        return
                    }
                }
            } finally {
                job.activeConnection = null
                conn.disconnect()
            }
        }
    }

    private fun handleReadOutcome(job: DownloadJob, generation: Long, outcome: ReadOutcome) {
        when (outcome) {
            is ReadOutcome.Complete -> verifyAndPublish(job, generation, outcome.size, outcome.sha256)
            ReadOutcome.Truncated -> failJob(job, generation, "truncated", deletePart = false)
            ReadOutcome.CapExceeded -> failJob(job, generation, "quota_exceeded", deletePart = true)
            ReadOutcome.Timeout -> failJob(job, generation, "timeout", deletePart = false)
            ReadOutcome.IoError -> failJob(job, generation, "io_error", deletePart = false)
            ReadOutcome.PartChanged -> failJob(job, generation, "digest_mismatch", deletePart = true)
        }
    }

    private fun readBody(
        job: DownloadJob,
        generation: Long,
        conn: HttpURLConnection,
        append: Boolean,
        expectedBytes: Long?,
        rangeStart: Long,
    ): ReadOutcome {
        ensureTransferActive(job, generation)
        val part = partFile(job.jobId)
        val digest = MessageDigest.getInstance("SHA-256")
        if (append) {
            // Seed the incremental digest with the kept partial bytes.
            if (!part.isFile || part.length() != rangeStart || !isOwnedRegularStagingFile(part)) {
                return ReadOutcome.PartChanged
            }
            try {
                FileInputStream(part).use { input ->
                    val buffer = ByteArray(BLOOD_DOWNLOAD_BUFFER_BYTES)
                    var remaining = rangeStart
                    while (remaining > 0L) {
                        if (Thread.currentThread().isInterrupted) {
                            throw InterruptedIOException("cancelled")
                        }
                        val count = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                        if (count < 0) return ReadOutcome.PartChanged
                        digest.update(buffer, 0, count)
                        remaining -= count.toLong()
                    }
                }
            } catch (e: InterruptedIOException) {
                throw e
            } catch (_: IOException) {
                return ReadOutcome.PartChanged
            }
        }
        var sessionBytes = 0L
        var lastDataAtMs = nowMs()
        val pump = ChunkPump(conn.inputStream, BLOOD_DOWNLOAD_BUFFER_BYTES)
        try {
            FileOutputStream(part, append).use { output ->
                while (true) {
                    ensureTransferActive(job, generation)
                    val result = pump.poll(PUMP_POLL_MS)
                    if (result == null) {
                        // No chunk within the poll interval: abort only when the
                        // stream has been stalled beyond the read timeout.
                        if (nowMs() - lastDataAtMs > BLOOD_DOWNLOAD_READ_TIMEOUT_MS) {
                            return ReadOutcome.Timeout
                        }
                        continue
                    }
                    when (result) {
                        is ChunkResult.Data -> {
                            lastDataAtMs = nowMs()
                            val chunkBytes = result.bytes.size.toLong()
                            sessionBytes += chunkBytes
                            val newTotal = rangeStart + sessionBytes
                            if (newTotal > maxFileBytes) return ReadOutcome.CapExceeded
                            // Re-check the shared offline-v1 quota under the file
                            // lock before every chunk write. The walk counts every
                            // writer's on-disk bytes — other in-flight jobs,
                            // published copies, the Dart OfflineStore's partial/
                            // staging — so concurrent jobs cannot push the tree
                            // past the quota by more than one chunk each, and a
                            // baseline computed at transfer start never goes
                            // stale. The walk early-exits once over quota.
                            val withinQuota = fileLock.withLock {
                                quotaUsedBytesLocked() + chunkBytes <= quotaBytes
                            }
                            if (!withinQuota) return ReadOutcome.CapExceeded
                            digest.update(result.bytes)
                            output.write(result.bytes)
                            job.bytes = newTotal
                            maybeEmitProgress(job)
                        }
                        ChunkResult.Eof -> break
                        is ChunkResult.Failure -> {
                            when (val error = result.error) {
                                is SocketTimeoutException -> return ReadOutcome.Timeout
                                is InterruptedIOException -> throw error
                                is IOException -> {
                                    return if (expectedBytes != null && sessionBytes < expectedBytes) {
                                        ReadOutcome.Truncated
                                    } else {
                                        ReadOutcome.IoError
                                    }
                                }
                                else -> return ReadOutcome.IoError
                            }
                        }
                    }
                }
                output.fd.sync()
            }
        } finally {
            pump.abandon()
        }
        if (expectedBytes != null && sessionBytes != expectedBytes) {
            return ReadOutcome.Truncated
        }
        return ReadOutcome.Complete(job.bytes, bloodLocalAudioHex(digest.digest()))
    }

    /** Re-reads and re-hashes a file; null on IO error, throws on interrupt. */
    private fun hashFileFully(file: File): Pair<Long, String>? {
        val digest = MessageDigest.getInstance("SHA-256")
        var size = 0L
        try {
            FileInputStream(file).use { input ->
                val buffer = ByteArray(BLOOD_DOWNLOAD_BUFFER_BYTES)
                while (true) {
                    if (Thread.currentThread().isInterrupted) {
                        throw InterruptedIOException("cancelled")
                    }
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (count == 0) continue
                    size += count.toLong()
                    digest.update(buffer, 0, count)
                }
            }
        } catch (e: InterruptedIOException) {
            throw e
        } catch (_: IOException) {
            return null
        }
        return size to bloodLocalAudioHex(digest.digest())
    }

    /**
     * Verify-before-publish: the staged file is re-read and re-hashed and must
     * match the streaming measurements, then it is published atomically and
     * exclusively into offline-v1/files/<sourceId>.bin.
     *
     * Exclusivity uses Files.createLink (atomic fail-if-exists, same
     * filesystem) under the single process-wide publication lock; the public
     * Android SDK exposes no renameat2/RENAME_NOREPLACE (verified against the
     * API 37 android.jar), so if hard links are unsupported the fallback is
     * Files.move(ATOMIC_MOVE) under the same lock after re-checking absence.
     */
    private fun verifyAndPublish(job: DownloadJob, generation: Long, streamingSize: Long, streamingSha256: String) {
        ensureTransferActive(job, generation)
        val part = partFile(job.jobId)
        beforeVerifyHook(part)
        ensureTransferActive(job, generation)
        if (!isOwnedRegularStagingFile(part)) {
            failJob(job, generation, "digest_mismatch", deletePart = true)
            return
        }
        val hashed = hashFileFully(part)
        if (hashed == null) {
            failJob(job, generation, "io_error", deletePart = false)
            return
        }
        if (hashed.first != streamingSize || hashed.second != streamingSha256) {
            failJob(job, generation, "digest_mismatch", deletePart = true)
            return
        }
        val outcome = synchronized(jobs) {
            if (job.state != JobState.DOWNLOADING || job.generation != generation) {
                null // Superseded by a pause/cancel/resume; that path emits.
            } else {
                fileLock.withLock {
                    val target = publishedFile(job.sourceId)
                    if (Files.exists(target.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                        PublishOutcome.Collision
                    } else {
                        try {
                            Files.createLink(target.toPath(), part.toPath())
                            try {
                                Files.delete(part.toPath())
                            } catch (_: Exception) {
                                // Leftover staging name; reconcile removes it.
                            }
                            markPublishedLocked(job, hashed.first, hashed.second)
                            PublishOutcome.Published
                        } catch (_: FileAlreadyExistsException) {
                            PublishOutcome.Collision
                        } catch (_: IOException) {
                            try {
                                if (Files.exists(target.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                                    PublishOutcome.Collision
                                } else {
                                    Files.move(
                                        part.toPath(),
                                        target.toPath(),
                                        StandardCopyOption.ATOMIC_MOVE,
                                    )
                                    markPublishedLocked(job, hashed.first, hashed.second)
                                    PublishOutcome.Published
                                }
                            } catch (_: Exception) {
                                PublishOutcome.IoError
                            }
                        } catch (_: Exception) {
                            PublishOutcome.IoError
                        }
                    }
                }
            }
        }
        when (outcome) {
            null -> Unit
            PublishOutcome.Published -> {
                emit(job, "complete")
                emit(job, "verified")
            }
            PublishOutcome.Collision -> failJob(job, generation, "publish_conflict", deletePart = true)
            PublishOutcome.IoError -> failJob(job, generation, "io_error", deletePart = false)
        }
    }

    /** Caller holds `jobs` and [fileLock]; transitions the job to PUBLISHED. */
    private fun markPublishedLocked(job: DownloadJob, size: Long, sha256: String) {
        job.state = JobState.PUBLISHED
        job.sha256 = sha256
        job.bytes = size
        verifiedPublished += job.jobId
        writeSidecarLocked(job, "published", sha256 = sha256, size = size)
    }
}

// ---------------------------------------------------------------------------
// Android channel bridge (not exercised by JVM unit tests)
// ---------------------------------------------------------------------------

/**
 * Method/event channel adapter for [BLOOD_DOWNLOADS_METHOD_CHANNEL] and
 * [BLOOD_DOWNLOADS_EVENT_CHANNEL]. Attached in Blood mode from
 * MainActivity.configureFlutterEngine alongside BloodLocalAudio/BloodAudioBridge.
 */
class BloodDownloadsBridge(
    private val appContext: Context,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL = BLOOD_DOWNLOADS_METHOD_CHANNEL
        const val EVENT_CHANNEL = BLOOD_DOWNLOADS_EVENT_CHANNEL
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var released = false

    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var store: BloodDownloadStore? = null

    fun attach(messenger: BinaryMessenger) {
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        // Production store: allowLoopbackHTTP stays false (the default), so
        // every plain-HTTP stream URL — loopback included — is refused with
        // unsupported_stream before any byte, at initial validation and at
        // redirect-target validation. Only JVM unit tests opt in.
        store = BloodDownloadStore(
            supportDir = appContext.noBackupFilesDir,
            resolver = JnaBloodDownloadStreamResolver(),
            emitEvent = { event -> mainHandler.post { eventSink?.success(event) } },
            allowLoopbackHTTP = false,
        )
        methodChannel = MethodChannel(messenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(messenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val current = store
        if (released || current == null) {
            result.error(BloodDownloadErrors.FAILED, null, null)
            return
        }
        val args = call.arguments as? Map<*, *>
        scope.launch {
            if (released) {
                result.error(BloodDownloadErrors.FAILED, null, null)
                return@launch
            }
            val outcome = try {
                when (call.method) {
                    "startDownload" -> current.startDownload(args)
                    "pauseDownload" -> current.pauseDownload(args)
                    "resumeDownload" -> current.resumeDownload(args)
                    "cancelDownload" -> current.cancelDownload(args)
                    "removeDownload" -> current.removeDownload(args)
                    "listDownloads" -> current.listDownloads()
                    else -> {
                        result.notImplemented()
                        return@launch
                    }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Throwable) {
                BloodDownloadCallResult.Error(BloodDownloadErrors.FAILED)
            }
            when (outcome) {
                is BloodDownloadCallResult.Success -> result.success(outcome.value)
                is BloodDownloadCallResult.Error -> result.error(outcome.code, outcome.message, null)
            }
        }
    }

    /** Detaches both channels and cancels the scope and all transfer workers. */
    fun release() {
        if (released) return
        released = true
        scope.cancel()
        store?.close()
        store = null
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        eventSink = null
    }
}

/**
 * Minimal JNA binding of `vcp_resolve_playback_url` (libvehicoule_providers),
 * mirroring BloodAudioBridge's private interface. The resolved URL, headers
 * and expiry never leave native code. Duplicated rather than shared because
 * BloodAudioBridge's VcpNative is private; JNA caches the native library load
 * so a second interface proxy is safe.
 */
private class JnaBloodDownloadStreamResolver : BloodDownloadStreamResolver {

    private interface VcpNative : Library {
        fun vcp_resolve_playback_url(
            handle: Long,
            pluginIdPtr: ByteArray,
            pluginIdLen: NativeLong,
            providerIdPtr: ByteArray,
            providerIdLen: NativeLong,
            outPtr: Pointer?,
            outLen: NativeLong,
        ): Long
    }

    @Volatile
    private var vcpNative: VcpNative? = null

    @Volatile
    private var loadFailed = false

    private fun ensureNative(): VcpNative? {
        vcpNative?.let { return it }
        if (loadFailed) return null
        return synchronized(this) {
            vcpNative?.let { return@synchronized it }
            if (loadFailed) return@synchronized null
            try {
                val loaded = Native.load("vehicoule_providers", VcpNative::class.java)
                vcpNative = loaded
                loaded
            } catch (_: Throwable) {
                loadFailed = true
                null
            }
        }
    }

    override fun resolve(
        providerHandle: Long,
        pluginId: String,
        providerId: String,
    ): BloodResolvedDownloadStream {
        require(providerHandle != 0L) { "missing provider handle" }
        require(pluginId.isNotBlank() && providerId.isNotBlank()) { "missing provider identity" }
        val native = ensureNative()
            ?: throw IllegalStateException("libvehicoule_providers unavailable")
        val pluginBytes = pluginId.toByteArray(StandardCharsets.UTF_8)
        val providerBytes = providerId.toByteArray(StandardCharsets.UTF_8)
        var capacity = RESOLVE_INITIAL_CAPACITY
        while (capacity <= RESOLVE_MAX_CAPACITY) {
            val out = Memory(capacity)
            val written = native.vcp_resolve_playback_url(
                providerHandle,
                pluginBytes,
                NativeLong(pluginBytes.size.toLong()),
                providerBytes,
                NativeLong(providerBytes.size.toLong()),
                out,
                NativeLong(capacity),
            )
            if (written < 0L) throw IllegalStateException("vcp_resolve_playback_url failed")
            if (written == 0L) throw IllegalStateException("empty resolve payload")
            if (written <= capacity) {
                val json = JSONObject(
                    String(out.getByteArray(0L, written.toInt()), StandardCharsets.UTF_8),
                )
                val url = json.optString("url", "")
                if (url.isBlank()) throw IllegalStateException("empty resolved url")
                val mime = json.optString("mime", "")
                val expiresAtMs = if (json.has("expires_at") && !json.isNull("expires_at")) {
                    json.optLong("expires_at", -1L).takeIf { it >= 0L }
                } else {
                    null
                }
                val headers = LinkedHashMap<String, String>()
                val headersObj = json.optJSONObject("headers")
                if (headersObj != null) {
                    val keys = headersObj.keys()
                    while (keys.hasNext()) {
                        val key = keys.next()
                        val value = headersObj.optString(key, "")
                        if (key.isNotBlank() && value.isNotEmpty()) {
                            headers[key] = value
                        }
                    }
                }
                return BloodResolvedDownloadStream(url, mime, expiresAtMs, headers)
            }
            if (written > RESOLVE_MAX_CAPACITY) {
                throw IllegalStateException("resolve payload too large")
            }
            capacity = written
        }
        throw IllegalStateException("resolve buffer probe exhausted")
    }

    private companion object {
        const val RESOLVE_INITIAL_CAPACITY = 8192L
        const val RESOLVE_MAX_CAPACITY = 262_144L
    }
}
