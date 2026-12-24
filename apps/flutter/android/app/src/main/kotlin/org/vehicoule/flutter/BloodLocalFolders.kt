package org.vehicoule.flutter

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

// Local folder import adapter for Blood mode (design: local-folders-design.md §2).
//
// Security invariants:
// - The folderId → treeUri grant map lives app-privately in
//   <supportDir>/offline-v1/folders/grants.json (atomic tmp+rename). No URI,
//   path, URL or bookmark key or value ever appears in a reply or event map.
// - Every u64 field (folderId, scanId, durationMs, size, seen, imported,
//   skipped, bytes) is a canonical decimal string; grantValid is a Boolean.
// - Event maps carry an "event" discriminator: "fileStaged", "scanProgress"
//   or "scanComplete". Every event carries folderId + scanId for fencing.
// - Scans stage into offline-v1/incoming/<uuid>.part with incremental SHA-256
//   in bounded 64 KiB chunks; the Dart host publishes staged files through the
//   OfflineStore verified-publish pipeline. Native never publishes.
//
// File layout: the first section is a pure JVM core (no Android or Flutter
// types) so BloodLocalFoldersTest drives the real grant/scan/staging code
// against fake DocumentTreeAccess/inspector seams in temp dirs. The second
// section is the Android channel bridge.

// ---------------------------------------------------------------------------
// Pure JVM core
// ---------------------------------------------------------------------------

internal const val BLOOD_LOCAL_FOLDERS_METHOD_CHANNEL = "org.vehicoule/blood_local_folders"
internal const val BLOOD_LOCAL_FOLDERS_EVENT_CHANNEL = "org.vehicoule/blood_local_folder_events"

internal const val BLOOD_LOCAL_FOLDER_PROGRESS_INTERVAL_MS = 500L
internal const val BLOOD_LOCAL_FOLDER_PROGRESS_DELTA_BYTES = 1024L * 1024L
internal const val BLOOD_LOCAL_FOLDER_GRANTS_MAX_BYTES = 256L * 1024L
internal const val BLOOD_LOCAL_FOLDER_GRANT_URI_MAX_CHARS = 2048
private const val BLOOD_LOCAL_FOLDER_WORKER_JOIN_TIMEOUT_MS = 5_000L

private const val BLOOD_FOLDER_ROOT = "offline-v1"
private const val BLOOD_FOLDER_INCOMING = "incoming"
private const val BLOOD_FOLDER_GRANTS_DIR = "folders"
private const val BLOOD_FOLDER_GRANTS_FILE = "grants.json"
private const val BLOOD_FOLDER_GRANTS_TMP = "grants.json.tmp"
private const val BLOOD_FOLDER_PART_SUFFIX = ".part"

private val bloodFolderPartName = Regex("[A-Za-z0-9-]+\\.part")

/** Channel error codes. Messages, when present, are fixed snake_case tokens. */
internal object BloodLocalFoldersErrors {
    const val INVALID_ARGS = "invalid_args"
    const val REVOKED = "revoked"
    const val FAILED = "failed"
}

internal sealed class BloodLocalFoldersCallResult {
    data class Success(val value: Map<String, Any?>) : BloodLocalFoldersCallResult()
    data class Error(val code: String, val message: String? = null) : BloodLocalFoldersCallResult()
}

/** Dot-files and dot-directories are skipped without failing the scan. */
internal fun isHiddenBloodFolderDocumentName(displayName: String?): Boolean {
    val basename = displayName
        ?.replace('\\', '/')
        ?.substringAfterLast('/')
        ?.trim()
        ?: return false
    return basename.startsWith(".")
}

private fun sameBloodFolderOwner(first: File, second: File): Boolean = try {
    Files.getOwner(first.toPath(), LinkOption.NOFOLLOW_LINKS) ==
        Files.getOwner(second.toPath(), LinkOption.NOFOLLOW_LINKS)
} catch (_: Exception) {
    false
}

/** Creates each private directory one level at a time and rejects symlinks. */
internal fun ensureBloodLocalFoldersDirectory(supportDir: File): File? {
    try {
        if (Files.isSymbolicLink(supportDir.toPath())) return null
        if (!Files.exists(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS) &&
            !supportDir.mkdirs() &&
            !Files.isDirectory(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS)
        ) return null
        if (!Files.isDirectory(supportDir.toPath(), LinkOption.NOFOLLOW_LINKS)) return null
        val offlineRoot = File(supportDir, BLOOD_FOLDER_ROOT)
        val folders = File(offlineRoot, BLOOD_FOLDER_GRANTS_DIR)
        for (directory in listOf(offlineRoot, folders)) {
            val path = directory.toPath()
            if (Files.isSymbolicLink(path)) return null
            if (!Files.exists(path, LinkOption.NOFOLLOW_LINKS) &&
                !directory.mkdir() &&
                !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)
            ) return null
            if (!Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS) ||
                !sameBloodFolderOwner(supportDir, directory)
            ) return null
        }
        return folders.canonicalFile
    } catch (_: Exception) {
        return null
    }
}

private fun escapeBloodFolderJsonString(value: String): String {
    val out = StringBuilder(value.length + 8)
    for (c in value) {
        when (c) {
            '"' -> out.append("\\\"")
            '\\' -> out.append("\\\\")
            '\n' -> out.append("\\n")
            '\r' -> out.append("\\r")
            '\t' -> out.append("\\t")
            else -> {
                if (c.isISOControl()) {
                    out.append("\\u").append(c.code.toString(16).padStart(4, '0'))
                } else {
                    out.append(c)
                }
            }
        }
    }
    return out.toString()
}

/**
 * Serializes the grant map with deterministic key order. Canonical decimal
 * u64 keys sort numerically by (length, lexicographic) because they carry no
 * leading zeros.
 */
private fun serializeBloodFolderGrants(grants: Map<String, String>): String {
    val out = StringBuilder("{")
    var first = true
    val sorted = grants.entries.sortedWith(compareBy({ it.key.length }, { it.key }))
    for ((folderId, treeUri) in sorted) {
        if (!first) out.append(',')
        first = false
        out.append('"').append(folderId).append('"').append(':').append('"')
            .append(escapeBloodFolderJsonString(treeUri)).append('"')
    }
    return out.append('}').toString()
}

/**
 * Strict flat-JSON parser for the app-private grant map: string keys
 * (canonical u64 folder IDs) to string values (tree URIs), no nested
 * structures, no duplicate keys. Returns null on any deviation; a corrupt
 * map loads as empty.
 */
private fun parseBloodFolderGrantsJson(text: String): Map<String, String>? {
    if (text.length > BLOOD_LOCAL_FOLDER_GRANTS_MAX_BYTES) return null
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

    skipWhitespace()
    if (pos >= text.length || text[pos++] != '{') return null
    val fields = LinkedHashMap<String, String>()
    skipWhitespace()
    if (pos < text.length && text[pos] == '}') {
        pos += 1
    } else {
        while (true) {
            val key = parseString() ?: return null
            if (fields.containsKey(key)) return null
            skipWhitespace()
            if (pos >= text.length || text[pos++] != ':') return null
            val value = parseString() ?: return null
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
    for ((key, value) in fields) {
        if (canonicalBloodLocalFileId(key) != key) return null
        if (value.isBlank() || value.length > BLOOD_LOCAL_FOLDER_GRANT_URI_MAX_CHARS) return null
    }
    return fields
}

/**
 * Copies one candidate document off the main thread into a caller-named
 * staging file under offline-v1/incoming, hashing incrementally in bounded
 * chunks. Cancellation interrupts the worker and deletes the partial. The
 * caller supplies the inspector; successful staging files remain for the
 * Dart OfflineStore. The part name is caller-supplied so the scan can delete
 * its in-flight partial on cancel/preempt.
 */
internal suspend fun copyBloodLocalFolderAudio(
    input: InputStream,
    supportDir: File,
    partName: String,
    inspect: (File) -> BloodLocalAudioMetadata?,
    maxBytes: Long = BLOOD_LOCAL_AUDIO_MAX_BYTES,
): BloodLocalAudioImport = runInterruptible(Dispatchers.IO) {
    copyBloodLocalFolderAudioBlocking(input, supportDir, partName, inspect, maxBytes)
}

private fun copyBloodLocalFolderAudioBlocking(
    input: InputStream,
    supportDir: File,
    partName: String,
    inspect: (File) -> BloodLocalAudioMetadata?,
    maxBytes: Long,
): BloodLocalAudioImport {
    require(maxBytes > 0L) { "maxBytes must be positive" }
    require(bloodFolderPartName.matches(partName)) { "invalid part name" }
    val incoming = ensureBloodLocalAudioIncomingDirectory(supportDir)
        ?: throw IOException("invalid incoming directory")
    val staging = File(incoming, partName)
    var created = false
    try {
        Files.createFile(staging.toPath())
        created = true
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(BLOOD_LOCAL_AUDIO_BUFFER_BYTES)
        var size = 0L
        FileOutputStream(staging, false).use { output ->
            while (true) {
                // InterruptedException (not InterruptedIOException): runInterruptible
                // converts it to CancellationException on every exit path.
                if (Thread.currentThread().isInterrupted) {
                    throw InterruptedException("cancelled")
                }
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
        if (Thread.currentThread().isInterrupted) {
            throw InterruptedException("cancelled")
        }
        val metadata = inspect(staging) ?: throw InvalidBloodLocalAudioException()
        if (metadata.durationMs <= 0L || metadata.title.isBlank()) {
            throw InvalidBloodLocalAudioException()
        }
        if (Thread.currentThread().isInterrupted) {
            throw InterruptedException("cancelled")
        }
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

/**
 * Native folder-import engine: owns the app-private grant map, one active
 * scan per folder, bounded BFS enumeration through the injectable
 * [DocumentTreeAccess] seam, staged copies with incremental SHA-256, and
 * scanId fencing. All public methods are suspend and safe to call from any
 * coroutine; blocking provider work runs on Dispatchers.IO via
 * runInterruptible and never holds [lock].
 *
 * Locking: every mutable field is guarded by [lock]. [emitEvent] is invoked
 * only while holding [lock] — the bridge posts asynchronously to the main
 * handler, so emission is non-blocking and totally ordered. Blocking
 * provider calls (inspectRoot/listChildren/openDocument) never run under
 * [lock]; hasPersistedReadGrant only reads the local persisted-permission
 * list and is safe under it.
 *
 * Scan fencing: a new scanFolder on the same folder preempts the older scan
 * (stale scanId emits nothing further and loses its in-flight partial);
 * cancelScan aborts the matching scan with a terminal "cancelled" emitted
 * exactly once. Terminal emission is suppressed for preempted scans.
 */
internal class BloodLocalFoldersStore(
    private val supportDir: File,
    private val documents: DocumentTreeAccess,
    private val emitEvent: (Map<String, Any?>) -> Unit,
    private val inspect: (File, String) -> BloodLocalAudioMetadata?,
    private val bounds: FolderBounds = FolderBounds(maxFileBytes = BLOOD_LOCAL_AUDIO_MAX_BYTES),
    private val nowMs: () -> Long = System::currentTimeMillis,
) {
    private class ActiveScan(
        val folderId: String,
        val scanId: String,
        val treeUri: String,
    ) {
        lateinit var job: Job
        @Volatile var preempted: Boolean = false
        @Volatile var cancelRequested: Boolean = false
        var terminalEmitted: Boolean = false
        var currentPart: String? = null
        var seen: Int = 0
        var imported: Int = 0
        var skipped: Int = 0
        var bytes: Long = 0L
        var lastProgressAtMs: Long = 0L
        var lastProgressBytes: Long = 0L
    }

    private class ScanRevokedException : Exception("revoked")
    private class ScanFailedException : Exception("failed")

    private val lock = Any()
    private val workerScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val grants = LinkedHashMap<String, String>()
    private var grantsLoaded = false
    private val activeScans = LinkedHashMap<String, ActiveScan>()
    private var closed = false

    // -- Paths ------------------------------------------------------------------

    private fun offlineRoot(): File = File(supportDir, BLOOD_FOLDER_ROOT)
    private fun incomingDir(): File = File(offlineRoot(), BLOOD_FOLDER_INCOMING)
    private fun grantsDir(): File = File(offlineRoot(), BLOOD_FOLDER_GRANTS_DIR)
    private fun grantsFile(): File = File(grantsDir(), BLOOD_FOLDER_GRANTS_FILE)

    // -- Grant map persistence (caller holds [lock]) --------------------------------

    private fun ensureGrantsLoadedLocked() {
        if (grantsLoaded) return
        grantsLoaded = true
        try {
            val file = grantsFile()
            if (file.isFile && file.length() <= BLOOD_LOCAL_FOLDER_GRANTS_MAX_BYTES) {
                val parsed = parseBloodFolderGrantsJson(file.readText(StandardCharsets.UTF_8))
                if (parsed != null) grants.putAll(parsed)
            }
        } catch (_: Exception) {
            // Corrupt or unreadable grant map loads as empty.
        }
    }

    /** Atomic tmp+rename write of the whole grant map. */
    private fun persistGrantsLocked(): Boolean {
        return try {
            val dir = ensureBloodLocalFoldersDirectory(supportDir) ?: return false
            val tmp = File(dir, BLOOD_FOLDER_GRANTS_TMP)
            tmp.writeText(serializeBloodFolderGrants(grants), StandardCharsets.UTF_8)
            Files.move(
                tmp.toPath(),
                File(dir, BLOOD_FOLDER_GRANTS_FILE).toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    /** Deletes an in-flight staging partial by validated safe name. */
    private fun deletePartLocked(partName: String?) {
        if (partName == null || !bloodFolderPartName.matches(partName)) return
        try {
            Files.deleteIfExists(File(incomingDir(), partName).toPath())
        } catch (_: Exception) {
        }
    }

    // -- Events (invoked only while holding [lock]) ----------------------------------

    private fun isCurrentLocked(scan: ActiveScan): Boolean =
        activeScans[scan.folderId] === scan && !scan.preempted && !scan.cancelRequested

    private fun fileStagedEventLocked(scan: ActiveScan, staged: BloodLocalAudioImport): Map<String, Any?> =
        linkedMapOf(
            "event" to "fileStaged",
            "folderId" to scan.folderId,
            "scanId" to scan.scanId,
            "fileName" to staged.fileName,
            "title" to staged.title,
            "artist" to staged.artist,
            "album" to staged.album,
            "durationMs" to staged.durationMs.toString(),
            "size" to staged.size.toString(),
            "sha256" to staged.sha256,
        )

    private fun scanProgressEventLocked(scan: ActiveScan): Map<String, Any?> =
        linkedMapOf(
            "event" to "scanProgress",
            "folderId" to scan.folderId,
            "scanId" to scan.scanId,
            "seen" to scan.seen.toString(),
            "imported" to scan.imported.toString(),
            "skipped" to scan.skipped.toString(),
            "bytes" to scan.bytes.toString(),
        )

    private fun scanCompleteEventLocked(scan: ActiveScan, state: String): Map<String, Any?> =
        linkedMapOf(
            "event" to "scanComplete",
            "folderId" to scan.folderId,
            "scanId" to scan.scanId,
            "state" to state,
            "seen" to scan.seen.toString(),
            "imported" to scan.imported.toString(),
            "skipped" to scan.skipped.toString(),
        )

    private fun maybeEmitProgressLocked(scan: ActiveScan) {
        if (!isCurrentLocked(scan)) return
        val now = nowMs()
        if (now - scan.lastProgressAtMs >= BLOOD_LOCAL_FOLDER_PROGRESS_INTERVAL_MS ||
            scan.bytes - scan.lastProgressBytes >= BLOOD_LOCAL_FOLDER_PROGRESS_DELTA_BYTES
        ) {
            scan.lastProgressAtMs = now
            scan.lastProgressBytes = scan.bytes
            emitEvent(scanProgressEventLocked(scan))
        }
    }

    /**
     * Terminal emission is exactly-once and suppressed for preempted (stale)
     * scans. Any in-flight partial is unreported by construction (reported
     * files clear currentPart in the same locked section as their emit), so
     * it is always safe to delete here.
     */
    private fun finishScanLocked(scan: ActiveScan, state: String) {
        if (activeScans[scan.folderId] === scan) activeScans.remove(scan.folderId)
        val part = scan.currentPart
        scan.currentPart = null
        if (part != null) deletePartLocked(part)
        if (state != "silent" && !scan.preempted && !scan.terminalEmitted) {
            scan.terminalEmitted = true
            emitEvent(scanCompleteEventLocked(scan, state))
        }
    }

    private fun finishScan(scan: ActiveScan, state: String) {
        synchronized(lock) { finishScanLocked(scan, state) }
    }

    // -- Argument parsing ----------------------------------------------------------

    private data class ScanArgs(val folderId: String, val scanId: String)

    private fun parseFolderId(args: Map<*, *>?): String? =
        canonicalBloodLocalFileId(args?.get("folderId"))

    private fun parseScanArgs(args: Map<*, *>?): ScanArgs? {
        if (args == null) return null
        val folderId = canonicalBloodLocalFileId(args["folderId"]) ?: return null
        val scanId = canonicalBloodLocalFileId(args["scanId"]) ?: return null
        return ScanArgs(folderId, scanId)
    }

    // -- Public channel API ----------------------------------------------------------

    /**
     * Completes a picker selection: persists the read-only grant, dedups by
     * tree URI (a tree already mapped to another folderId replies with that
     * existing folderId and state "regranted"; the grant is refreshed either
     * way), and stores fresh mappings under the requested folderId with state
     * "granted". A folderId already mapped to a different tree is refused
     * with "failed"/"folder_conflict" rather than silently re-pointed. The
     * tree URI never leaves native code.
     */
    suspend fun completePickFolder(args: Map<*, *>?, treeUri: String): BloodLocalFoldersCallResult {
        val folderId = parseFolderId(args)
            ?: return BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.INVALID_ARGS)
        return runInterruptible(Dispatchers.IO) {
            if (!documents.isValidTreeUri(treeUri)) {
                return@runInterruptible BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.FAILED)
            }
            var tookNewGrant = false
            var recorded = false
            try {
                val wasPersisted = runCatching { documents.hasPersistedReadGrant(treeUri) }
                    .getOrDefault(false)
                try {
                    documents.takePersistableReadGrant(treeUri)
                } catch (_: SecurityException) {
                    return@runInterruptible BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.REVOKED)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    return@runInterruptible BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.FAILED)
                }
                tookNewGrant = !wasPersisted
                if (!runCatching { documents.hasPersistedReadGrant(treeUri) }.getOrDefault(false)) {
                    return@runInterruptible BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.REVOKED)
                }
                val root = try {
                    documents.inspectRoot(treeUri)
                } catch (_: SecurityException) {
                    return@runInterruptible BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.REVOKED)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    val stillGranted = runCatching { documents.hasPersistedReadGrant(treeUri) }
                        .getOrDefault(false)
                    return@runInterruptible if (stillGranted) {
                        BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.FAILED)
                    } else {
                        BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.REVOKED)
                    }
                }
                val title = root.title.trim().take(512).ifBlank { "Folder" }
                val outcome = synchronized(lock) {
                    ensureGrantsLoadedLocked()
                    if (closed) {
                        BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.FAILED)
                    } else {
                        val existing = grants.entries.firstOrNull { it.value == treeUri }?.key
                        when {
                            existing != null -> {
                                // Grant refreshed above; the mapping already exists.
                                recorded = true
                                BloodLocalFoldersCallResult.Success(
                                    mapOf(
                                        "folderId" to existing,
                                        "title" to title,
                                        "state" to if (existing != folderId) "regranted" else "granted",
                                    ),
                                )
                            }
                            grants.containsKey(folderId) -> {
                                BloodLocalFoldersCallResult.Error(
                                    BloodLocalFoldersErrors.FAILED, "folder_conflict",
                                )
                            }
                            else -> {
                                grants[folderId] = treeUri
                                if (persistGrantsLocked()) {
                                    recorded = true
                                    BloodLocalFoldersCallResult.Success(
                                        mapOf(
                                            "folderId" to folderId,
                                            "title" to title,
                                            "state" to "granted",
                                        ),
                                    )
                                } else {
                                    grants.remove(folderId)
                                    BloodLocalFoldersCallResult.Error(
                                        BloodLocalFoldersErrors.FAILED, "storage_unavailable",
                                    )
                                }
                            }
                        }
                    }
                }
                outcome
            } finally {
                if (tookNewGrant && !recorded) {
                    runCatching { documents.releasePersistableReadGrant(treeUri) }
                }
            }
        }
    }

    /**
     * Registers a scan for the folder, preempting any older scan on the same
     * folder (the stale scanId emits nothing further and loses its in-flight
     * partial). A missing or revoked grant emits a terminal "revoked"
     * scanComplete immediately and replies state "revoked". Replies state
     * "scanning" once the scan is registered; the terminal outcome arrives
     * as a scanComplete event.
     */
    suspend fun scanFolder(args: Map<*, *>?): BloodLocalFoldersCallResult {
        val parsed = parseScanArgs(args)
            ?: return BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.INVALID_ARGS)
        return withContext(Dispatchers.IO) {
            synchronized(lock) {
                ensureGrantsLoadedLocked()
                if (closed) {
                    return@synchronized BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.FAILED)
                }
                val treeUri = grants[parsed.folderId]
                if (treeUri == null ||
                    !runCatching { documents.hasPersistedReadGrant(treeUri) }.getOrDefault(false)
                ) {
                    emitEvent(
                        linkedMapOf(
                            "event" to "scanComplete",
                            "folderId" to parsed.folderId,
                            "scanId" to parsed.scanId,
                            "state" to "revoked",
                            "seen" to "0",
                            "imported" to "0",
                            "skipped" to "0",
                        ),
                    )
                    return@synchronized BloodLocalFoldersCallResult.Success(
                        mapOf(
                            "folderId" to parsed.folderId,
                            "scanId" to parsed.scanId,
                            "state" to "revoked",
                        ),
                    )
                }
                val existing = activeScans[parsed.folderId]
                if (existing != null) {
                    existing.preempted = true
                    existing.job.cancel()
                    val part = existing.currentPart
                    existing.currentPart = null
                    if (part != null) deletePartLocked(part)
                }
                val scan = ActiveScan(parsed.folderId, parsed.scanId, treeUri)
                scan.lastProgressAtMs = nowMs()
                val job = workerScope.launch(start = CoroutineStart.LAZY) { runScanWorker(scan) }
                scan.job = job
                activeScans[parsed.folderId] = scan
                job.start()
                BloodLocalFoldersCallResult.Success(
                    mapOf(
                        "folderId" to parsed.folderId,
                        "scanId" to parsed.scanId,
                        "state" to "scanning",
                    ),
                )
            }
        }
    }

    /**
     * Aborts the matching active scan, deletes its in-flight partial and
     * emits the terminal "cancelled" exactly once. Idempotent: unknown or
     * stale (folderId, scanId) pairs reply "cancelled" without emitting.
     */
    suspend fun cancelScan(args: Map<*, *>?): BloodLocalFoldersCallResult {
        val parsed = parseScanArgs(args)
            ?: return BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.INVALID_ARGS)
        val reply = mapOf(
            "folderId" to parsed.folderId,
            "scanId" to parsed.scanId,
            "state" to "cancelled",
        )
        val scan = withContext(Dispatchers.IO) {
            synchronized(lock) {
                val current = activeScans[parsed.folderId]
                if (current == null || current.scanId != parsed.scanId) {
                    null
                } else {
                    current.cancelRequested = true
                    current.job.cancel()
                    val part = current.currentPart
                    current.currentPart = null
                    if (part != null) deletePartLocked(part)
                    current
                }
            }
        } ?: return BloodLocalFoldersCallResult.Success(reply)
        withTimeoutOrNull(BLOOD_LOCAL_FOLDER_WORKER_JOIN_TIMEOUT_MS) { scan.job.join() }
        finishScan(scan, "cancelled")
        return BloodLocalFoldersCallResult.Success(reply)
    }

    /**
     * Stops the folder's scan (silently), releases the persisted read grant
     * and removes the grant entry. Never deletes published copies. Idempotent:
     * unknown folderIds reply "stopped". A failed grant release keeps the
     * entry and replies "failed" so a held grant is never orphaned silently.
     */
    suspend fun stopFolder(args: Map<*, *>?): BloodLocalFoldersCallResult {
        val folderId = parseFolderId(args)
            ?: return BloodLocalFoldersCallResult.Error(BloodLocalFoldersErrors.INVALID_ARGS)
        return withContext(Dispatchers.IO) {
            val scan = synchronized(lock) {
                ensureGrantsLoadedLocked()
                val current = activeScans[folderId]
                if (current != null) {
                    current.preempted = true
                    current.job.cancel()
                    val part = current.currentPart
                    current.currentPart = null
                    if (part != null) deletePartLocked(part)
                    activeScans.remove(folderId)
                }
                current
            }
            if (scan != null) {
                withTimeoutOrNull(BLOOD_LOCAL_FOLDER_WORKER_JOIN_TIMEOUT_MS) { scan.job.join() }
            }
            val treeUri = synchronized(lock) { grants[folderId] }
                ?: return@withContext BloodLocalFoldersCallResult.Success(
                    mapOf("folderId" to folderId, "state" to "stopped"),
                )
            val released = runCatching { documents.releasePersistableReadGrant(treeUri) }.isSuccess
            val stillHeld = runCatching { documents.hasPersistedReadGrant(treeUri) }.getOrDefault(true)
            if (!released || stillHeld) {
                return@withContext BloodLocalFoldersCallResult.Error(
                    BloodLocalFoldersErrors.FAILED, "grant_release_failed",
                )
            }
            val removed = synchronized(lock) {
                grants.remove(folderId)
                if (persistGrantsLocked()) {
                    true
                } else {
                    grants[folderId] = treeUri
                    false
                }
            }
            if (!removed) {
                return@withContext BloodLocalFoldersCallResult.Error(
                    BloodLocalFoldersErrors.FAILED, "storage_unavailable",
                )
            }
            BloodLocalFoldersCallResult.Success(mapOf("folderId" to folderId, "state" to "stopped"))
        }
    }

    /**
     * Cold-start reconciliation: replies one row per stored grant with
     * grantValid computed against the system-persisted URI permissions. A
     * corrupt or missing grant map yields an empty list; entries with an
     * invalid tree URI or no persisted permission yield grantValid false.
     * No paths or URIs are returned.
     */
    suspend fun listFolders(): BloodLocalFoldersCallResult = withContext(Dispatchers.IO) {
        val snapshot = synchronized(lock) {
            ensureGrantsLoadedLocked()
            LinkedHashMap(grants)
        }
        val rows = ArrayList<Map<String, Any?>>()
        for ((folderId, treeUri) in snapshot) {
            val valid = runCatching {
                documents.isValidTreeUri(treeUri) && documents.hasPersistedReadGrant(treeUri)
            }.getOrDefault(false)
            rows += mapOf("folderId" to folderId, "grantValid" to valid)
        }
        BloodLocalFoldersCallResult.Success(mapOf("folders" to rows))
    }

    /** Preempts every scan silently, deletes in-flight partials, cancels workers. */
    fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            for (scan in activeScans.values) {
                scan.preempted = true
                scan.job.cancel()
                val part = scan.currentPart
                scan.currentPart = null
                if (part != null) deletePartLocked(part)
            }
            activeScans.clear()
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

    // -- Scan worker ------------------------------------------------------------------

    private suspend fun stillGranted(treeUri: String): Boolean =
        runInterruptible(Dispatchers.IO) {
            runCatching { documents.hasPersistedReadGrant(treeUri) }.getOrDefault(false)
        }

    private suspend fun runScanWorker(scan: ActiveScan) {
        var state = "completed"
        var cancelled = false
        try {
            runScan(scan)
        } catch (_: ScanRevokedException) {
            state = "revoked"
        } catch (_: ScanFailedException) {
            state = "failed"
        } catch (_: CancellationException) {
            cancelled = true
        } catch (_: Throwable) {
            state = "failed"
        }
        // Cancellation flags win over any concurrently-mapped outcome: a scan
        // asked to cancel never reports completed/failed/revoked, and a
        // preempted (stale) scan stays silent. Provider streams can surface
        // interruption as InterruptedIOException, which runInterruptible does
        // not convert, so the flags are the authoritative signal here.
        state = synchronized(lock) {
            when {
                scan.preempted -> "silent"
                scan.cancelRequested -> "cancelled"
                cancelled -> "silent"
                else -> state
            }
        }
        finishScan(scan, state)
        if (cancelled) throw CancellationException("scan worker cancelled")
    }

    private suspend fun runScan(scan: ActiveScan) {
        val treeUri = scan.treeUri
        if (!stillGranted(treeUri)) throw ScanRevokedException()
        val root = try {
            runInterruptible(Dispatchers.IO) { documents.inspectRoot(treeUri) }
        } catch (_: SecurityException) {
            throw ScanRevokedException()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            throw if (stillGranted(treeUri)) ScanFailedException() else ScanRevokedException()
        }
        if (runInterruptible(Dispatchers.IO) { ensureBloodLocalAudioIncomingDirectory(supportDir) } == null) {
            throw ScanFailedException()
        }

        val queue = ArrayDeque<Pair<String, Int>>()
        val visitedDirs = HashSet<String>()
        val seenDocuments = HashSet<String>()
        queue.addLast(root.documentId to 0)
        visitedDirs.add(root.documentId)
        var directoriesVisited = 0
        var entriesVisited = 0

        while (queue.isNotEmpty()) {
            currentCoroutineContext().ensureActive()
            val (dirId, depth) = queue.removeFirst()
            directoriesVisited += 1
            if (directoriesVisited > bounds.maxDirectories) throw ScanFailedException()
            val remaining = (bounds.maxEntries - entriesVisited).coerceAtLeast(0)
            val children = try {
                runInterruptible(Dispatchers.IO) { documents.listChildren(treeUri, dirId, remaining) }
            } catch (_: FolderLimitExceededException) {
                throw ScanFailedException()
            } catch (_: SecurityException) {
                throw ScanRevokedException()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                throw if (stillGranted(treeUri)) ScanFailedException() else ScanRevokedException()
            }
            entriesVisited += children.size
            if (entriesVisited > bounds.maxEntries) throw ScanFailedException()
            for (entry in children) {
                currentCoroutineContext().ensureActive()
                if (entry.id.isBlank()) throw ScanFailedException()
                if (entry.isDirectory) {
                    if (isHiddenBloodFolderDocumentName(entry.displayName)) continue
                    if (!visitedDirs.add(entry.id)) continue
                    if (depth + 1 > bounds.maxDepth) throw ScanFailedException()
                    if (visitedDirs.size > bounds.maxDirectories) throw ScanFailedException()
                    queue.addLast(entry.id to (depth + 1))
                    synchronized(lock) { maybeEmitProgressLocked(scan) }
                    continue
                }
                // Out-of-policy documents never fail the scan and are not
                // counted as candidates: virtual, hidden, non-audio.
                if (entry.isVirtual) continue
                if (isHiddenBloodFolderDocumentName(entry.displayName)) continue
                if (!isAudioDocument(
                        entry.displayName,
                        entry.mimeType,
                        isDirectory = false,
                        isVirtual = false,
                    )
                ) continue
                if (!seenDocuments.add(entry.id)) continue
                synchronized(lock) { scan.seen += 1 }
                if (entry.size != null && entry.size > bounds.maxFileBytes) {
                    synchronized(lock) {
                        scan.skipped += 1
                        maybeEmitProgressLocked(scan)
                    }
                    continue
                }
                stageCandidate(scan, treeUri, entry)
            }
        }
    }

    /**
     * Stages one candidate document. Validation failures (invalid audio,
     * oversize stream, empty) skip the file without failing the scan; provider
     * IO errors fail the scan (or revoke it when the grant was lost), mirroring
     * the legacy FolderImportManager policy.
     */
    private suspend fun stageCandidate(scan: ActiveScan, treeUri: String, entry: TreeDocument) {
        val fallback = bloodLocalAudioFallbackTitle(entry.displayName)
        val partName = UUID.randomUUID().toString() + BLOOD_FOLDER_PART_SUFFIX
        synchronized(lock) { scan.currentPart = partName }
        val staged = try {
            val input = runInterruptible(Dispatchers.IO) { documents.openDocument(treeUri, entry.id) }
            input.use { stream ->
                copyBloodLocalFolderAudio(
                    input = stream,
                    supportDir = supportDir,
                    partName = partName,
                    inspect = { file -> inspect(file, fallback) },
                    maxBytes = bounds.maxFileBytes,
                )
            }
        } catch (_: InvalidBloodLocalAudioException) {
            synchronized(lock) {
                if (scan.currentPart == partName) scan.currentPart = null
                scan.skipped += 1
                maybeEmitProgressLocked(scan)
            }
            return
        } catch (cancelled: CancellationException) {
            synchronized(lock) { if (scan.currentPart == partName) scan.currentPart = null }
            throw cancelled
        } catch (_: SecurityException) {
            synchronized(lock) { if (scan.currentPart == partName) scan.currentPart = null }
            throw ScanRevokedException()
        } catch (_: Exception) {
            synchronized(lock) { if (scan.currentPart == partName) scan.currentPart = null }
            throw if (stillGranted(treeUri)) ScanFailedException() else ScanRevokedException()
        }
        val emitted = synchronized(lock) {
            if (scan.currentPart == partName) scan.currentPart = null
            if (isCurrentLocked(scan)) {
                scan.imported += 1
                scan.bytes += staged.size
                emitEvent(fileStagedEventLocked(scan, staged))
                maybeEmitProgressLocked(scan)
                true
            } else {
                false
            }
        }
        if (!emitted) {
            // Stale scan: the staged file was never reported; remove it.
            runInterruptible(Dispatchers.IO) {
                runCatching { Files.deleteIfExists(File(incomingDir(), staged.fileName).toPath()) }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Android channel bridge (not exercised by JVM unit tests)
// ---------------------------------------------------------------------------

/**
 * Method/event channel adapter for [BLOOD_LOCAL_FOLDERS_METHOD_CHANNEL] and
 * [BLOOD_LOCAL_FOLDERS_EVENT_CHANNEL]. Attached in Blood mode from
 * MainActivity.configureFlutterEngine alongside BloodLocalAudio/BloodDownloads.
 * The picker is injected so the activity owns the single shared picker slot
 * (no concurrent picker across audio/folder picks) and legacy !Blood-mode
 * folder import is untouched.
 */
internal class BloodLocalFoldersBridge(
    private val appContext: Context,
    private val pickFolder: suspend () -> PickerOutcome<Uri>,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL = BLOOD_LOCAL_FOLDERS_METHOD_CHANNEL
        const val EVENT_CHANNEL = BLOOD_LOCAL_FOLDERS_EVENT_CHANNEL
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var released = false

    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var store: BloodLocalFoldersStore? = null

    fun attach(messenger: BinaryMessenger) {
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        store = BloodLocalFoldersStore(
            supportDir = appContext.noBackupFilesDir,
            documents = AndroidDocumentTreeAccess(appContext.contentResolver),
            emitEvent = { event -> mainHandler.post { eventSink?.success(event) } },
            inspect = { file, fallback -> inspectBloodLocalAudio(file, fallback) },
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
            result.error(BloodLocalFoldersErrors.FAILED, null, null)
            return
        }
        val args = call.arguments as? Map<*, *>
        scope.launch {
            if (released) {
                result.error(BloodLocalFoldersErrors.FAILED, null, null)
                return@launch
            }
            try {
                when (call.method) {
                    "pickFolder" -> handlePickFolder(current, args, result)
                    "scanFolder" -> respond(current.scanFolder(args), result)
                    "cancelScan" -> respond(current.cancelScan(args), result)
                    "stopFolder" -> respond(current.stopFolder(args), result)
                    "listFolders" -> respond(current.listFolders(), result)
                    else -> result.notImplemented()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Throwable) {
                result.error(BloodLocalFoldersErrors.FAILED, null, null)
            }
        }
    }

    private suspend fun handlePickFolder(
        store: BloodLocalFoldersStore,
        args: Map<*, *>?,
        result: MethodChannel.Result,
    ) {
        // Validate before launching so a malformed call never opens the picker.
        if (canonicalBloodLocalFileId(args?.get("folderId")) == null) {
            result.error(BloodLocalFoldersErrors.INVALID_ARGS, null, null)
            return
        }
        when (val outcome = pickFolder()) {
            PickerOutcome.Cancelled -> result.success(null)
            PickerOutcome.Failed -> result.error(BloodLocalFoldersErrors.FAILED, null, null)
            is PickerOutcome.Selected -> {
                respond(store.completePickFolder(args, outcome.value.toString()), result)
            }
        }
    }

    private fun respond(outcome: BloodLocalFoldersCallResult, result: MethodChannel.Result) {
        when (outcome) {
            is BloodLocalFoldersCallResult.Success -> result.success(outcome.value)
            is BloodLocalFoldersCallResult.Error -> result.error(outcome.code, outcome.message, null)
        }
    }

    /** Detaches both channels, cancels the scope and preempts all scans. */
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
