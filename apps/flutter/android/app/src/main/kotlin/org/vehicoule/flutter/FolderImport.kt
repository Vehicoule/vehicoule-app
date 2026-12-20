package org.vehicoule.flutter

import android.content.ContentResolver
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.job
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.vehicoule.ffi.FfiAudioTags
import org.vehicoule.ffi.FfiLocalFolder
import org.vehicoule.ffi.VehicouleHostInterface

private val audioExtensions = setOf(
    "aac",
    "aif",
    "aiff",
    "alac",
    "amr",
    "ape",
    "caf",
    "dff",
    "dsf",
    "flac",
    "m4a",
    "mid",
    "midi",
    "mka",
    "mp3",
    "mp4a",
    "oga",
    "ogg",
    "opus",
    "spx",
    "wav",
    "wave",
    "wma",
    "wv",
)

internal enum class PickerRequest(val code: Int) {
    AUDIO(0x5641),
    FOLDER(0x5642),
}

internal sealed interface PickerOutcome<out T> {
    data class Selected<T>(val value: T) : PickerOutcome<T>
    data object Cancelled : PickerOutcome<Nothing>
    data object Failed : PickerOutcome<Nothing>
}

// Serializes Activity picker launches and ignores mismatched or stale activity results.
internal class DocumentPickerSlot<T> {
    private data class Pending<T>(
        val request: PickerRequest,
        val deferred: CompletableDeferred<T?>,
    )

    private var active: Pending<T>? = null

    suspend fun pick(
        request: PickerRequest,
        canLaunch: () -> Boolean,
        launch: (PickerRequest) -> Unit,
    ): PickerOutcome<T> {
        if (active != null || !canLaunch()) return PickerOutcome.Failed
        val pending = Pending(request, CompletableDeferred<T?>())
        active = pending
        return try {
            launch(request)
            val value = pending.deferred.await()
            if (value == null) PickerOutcome.Cancelled else PickerOutcome.Selected(value)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            PickerOutcome.Failed
        } finally {
            if (active === pending) active = null
        }
    }

    fun onResult(requestCode: Int, ok: Boolean, value: T?): Boolean {
        val request = PickerRequest.entries.firstOrNull { it.code == requestCode } ?: return false
        val current = active
        if (current != null && current.request == request) {
            current.deferred.complete(if (ok) value else null)
        }
        return true
    }

    fun cancel() {
        active?.deferred?.complete(null)
    }
}

internal fun audioPickerIntent(): Intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
    addCategory(Intent.CATEGORY_OPENABLE)
    type = "audio/*"
    putExtra(Intent.EXTRA_LOCAL_ONLY, true)
}

// Explicitly request persisted read-only SAF tree access without write flags.
internal fun folderPickerIntent(): Intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
    putExtra(Intent.EXTRA_LOCAL_ONLY, true)
    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
}

internal data class FolderBounds(
    val maxDepth: Int = 32,
    val maxDirectories: Int = 4_096,
    val maxEntries: Int = 50_000,
    val maxFileBytes: Long = 512L * 1024 * 1024,
)

internal data class TreeRoot(
    val documentId: String,
    val title: String,
)

internal data class TreeDocument(
    val id: String,
    val displayName: String?,
    val mimeType: String?,
    val size: Long?,
    val lastModified: Long?,
    val isDirectory: Boolean,
    val isVirtual: Boolean = false,
)

internal class FolderLimitExceededException : RuntimeException("Folder traversal bound exceeded")

// Empty stamp forces Rust to reimport when provider size or mtime metadata is absent or unreliable.
internal fun folderDocumentStamp(size: Long?, lastModified: Long?): String =
    if (size != null && size > 0L && lastModified != null && lastModified > 0L) {
        "$size:$lastModified"
    } else {
        ""
    }

internal fun fallbackFolderTitle(displayName: String?, rootDocumentId: String?): String =
    displayName?.trim()?.take(512)?.ifBlank { null }
        ?: rootDocumentId
            ?.substringAfterLast(':')
            ?.trimEnd('/')
            ?.substringAfterLast('/')
            ?.trim()
            ?.take(512)
            ?.ifBlank { null }
        ?: "Folder"

internal fun isAudioDocument(
    displayName: String?,
    mimeType: String?,
    isDirectory: Boolean,
    isVirtual: Boolean,
): Boolean {
    if (isDirectory || isVirtual) return false
    val normalizedMime = mimeType?.trim()?.lowercase(Locale.ROOT)
    if (!normalizedMime.isNullOrEmpty()) {
        if (normalizedMime.startsWith("audio/") || normalizedMime == "application/ogg") return true
        if (normalizedMime != "application/octet-stream") return false
    }
    val trimmed = displayName?.trim() ?: return false
    val dot = trimmed.lastIndexOf('.')
    if (dot <= 0 || dot == trimmed.lastIndex) return false
    val extension = trimmed.substring(dot + 1).lowercase(Locale.ROOT)
    return extension in audioExtensions
}

internal interface FolderStore {
    fun audioImportDirectory(): File
    fun localFolder(id: String): FfiLocalFolder?
    fun trackFolder(uri: String, title: String): FfiLocalFolder
    fun stopFolder(id: String): Boolean
    fun beginFolderScan(id: String): String
    fun touchFolderDocument(id: String, scan: String, document: String, stamp: String): Boolean
    fun importFolderAudio(
        id: String,
        scan: String,
        document: String,
        stamp: String,
        digest: String,
        tags: FfiAudioTags,
    ): String
    fun finishFolderScan(id: String, scan: String, revoked: Boolean, failed: Boolean)
}

internal class HostFolderStore(private val host: VehicouleHostInterface) : FolderStore {
    override fun audioImportDirectory(): File = File(host.audioImportDirectory())

    override fun localFolder(id: String): FfiLocalFolder? = host.localFolder(id)

    override fun trackFolder(uri: String, title: String): FfiLocalFolder = host.trackFolder(uri, title)

    override fun stopFolder(id: String): Boolean = host.stopFolder(id)

    override fun beginFolderScan(id: String): String = host.beginFolderScan(id)

    override fun touchFolderDocument(id: String, scan: String, document: String, stamp: String): Boolean =
        host.touchFolderDocument(id, scan, document, stamp)

    override fun importFolderAudio(
        id: String,
        scan: String,
        document: String,
        stamp: String,
        digest: String,
        tags: FfiAudioTags,
    ): String = host.importFolderAudio(id, scan, document, stamp, digest, tags)

    override fun finishFolderScan(id: String, scan: String, revoked: Boolean, failed: Boolean) {
        host.finishFolderScan(id, scan, revoked, failed)
    }
}

internal interface DocumentTreeAccess {
    fun isValidTreeUri(uri: String): Boolean
    fun hasPersistedReadGrant(uri: String): Boolean
    fun takePersistableReadGrant(uri: String)
    fun releasePersistableReadGrant(uri: String)
    fun inspectRoot(treeUri: String): TreeRoot
    fun listChildren(treeUri: String, directoryId: String, maxRows: Int): List<TreeDocument>
    fun openDocument(treeUri: String, documentId: String): InputStream
}

internal class AndroidDocumentTreeAccess(
    private val contentResolver: ContentResolver,
) : DocumentTreeAccess {
    override fun isValidTreeUri(uri: String): Boolean {
        val parsed = runCatching { Uri.parse(uri) }.getOrNull() ?: return false
        if (parsed.scheme != ContentResolver.SCHEME_CONTENT) return false
        if (!DocumentsContract.isTreeUri(parsed)) return false
        return !runCatching { DocumentsContract.getTreeDocumentId(parsed) }.getOrNull().isNullOrBlank()
    }

    override fun hasPersistedReadGrant(uri: String): Boolean {
        if (!isValidTreeUri(uri)) return false
        val parsed = Uri.parse(uri)
        return contentResolver.persistedUriPermissions.any { it.uri == parsed && it.isReadPermission }
    }

    override fun takePersistableReadGrant(uri: String) {
        if (!isValidTreeUri(uri)) throw SecurityException("Invalid tree URI")
        contentResolver.takePersistableUriPermission(
            Uri.parse(uri),
            Intent.FLAG_GRANT_READ_URI_PERMISSION,
        )
    }

    override fun releasePersistableReadGrant(uri: String) {
        if (!isValidTreeUri(uri)) return
        contentResolver.releasePersistableUriPermission(
            Uri.parse(uri),
            Intent.FLAG_GRANT_READ_URI_PERMISSION,
        )
    }

    override fun inspectRoot(treeUri: String): TreeRoot {
        if (!isValidTreeUri(treeUri)) throw IOException("Invalid tree URI")
        val parsed = Uri.parse(treeUri)
        val rootId = DocumentsContract.getTreeDocumentId(parsed)
        val rootUri = DocumentsContract.buildDocumentUriUsingTree(parsed, rootId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
        )
        val cursor = contentResolver.query(rootUri, projection, null, null, null)
            ?: throw IOException("Document provider returned null root cursor")
        cursor.use {
            if (!it.moveToFirst()) throw IOException("Document provider root not found")
            val nameCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
            val mime = runCatching {
                if (mimeCol >= 0 && !it.isNull(mimeCol)) it.getString(mimeCol) else null
            }.getOrNull()
            if (mime != null && mime != DocumentsContract.Document.MIME_TYPE_DIR) {
                throw IOException("Document tree root is not a directory")
            }
            val displayName = runCatching {
                if (nameCol >= 0 && !it.isNull(nameCol)) it.getString(nameCol) else null
            }.getOrNull()
            return TreeRoot(rootId, fallbackFolderTitle(displayName, rootId))
        }
    }

    override fun listChildren(treeUri: String, directoryId: String, maxRows: Int): List<TreeDocument> {
        if (!isValidTreeUri(treeUri)) throw IOException("Invalid tree URI")
        val parsed = Uri.parse(treeUri)
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(parsed, directoryId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_FLAGS,
        )
        val cursor = contentResolver.query(childrenUri, projection, null, null, null)
            ?: throw IOException("Document provider returned null children cursor")
        return readChildDocumentsCursor(cursor, maxRows)
    }

    override fun openDocument(treeUri: String, documentId: String): InputStream {
        if (!isValidTreeUri(treeUri)) throw IOException("Invalid tree URI")
        val docUri = DocumentsContract.buildDocumentUriUsingTree(Uri.parse(treeUri), documentId)
        return contentResolver.openInputStream(docUri)
            ?: throw IOException("Document provider returned null input stream")
    }
}

internal data class CursorExtrasState(
    val loading: Boolean = false,
    val error: String? = null,
)

internal fun readCursorExtras(extras: Bundle?): CursorExtrasState {
    if (extras == null) return CursorExtrasState()
    val loading = extras.getBoolean(DocumentsContract.EXTRA_LOADING, false)
    val error = extras.getCharSequence(DocumentsContract.EXTRA_ERROR)
        ?.toString()
        ?.trim()
        ?.ifEmpty { null }
    return CursorExtrasState(loading = loading, error = error)
}

internal fun readChildDocumentsCursor(
    cursor: Cursor,
    maxRows: Int,
    readExtras: (Cursor) -> CursorExtrasState = { readCursorExtras(it.extras) },
): List<TreeDocument> {
    fun ensureCompleteExtras(current: Cursor) {
        val extras = readExtras(current)
        if (extras.loading) {
            throw IOException("Document provider returned incomplete loading cursor")
        }
        if (!extras.error.isNullOrBlank()) {
            throw IOException("Document provider reported directory error: ${extras.error}")
        }
    }

    cursor.use {
        ensureCompleteExtras(it)
        val idCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
        if (idCol < 0) throw IOException("Document provider omitted document ID column")
        val mimeCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
        if (mimeCol < 0) throw IOException("Document provider omitted MIME type column")
        val nameCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        val sizeCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
        val modCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
        val flagsCol = it.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)

        val entries = ArrayList<TreeDocument>()
        while (it.moveToNext()) {
            if (entries.size >= maxRows) throw FolderLimitExceededException()
            val docId = if (!it.isNull(idCol)) it.getString(idCol) else null
            if (docId.isNullOrBlank()) throw IOException("Document provider returned blank document ID")
            val mime = if (!it.isNull(mimeCol)) it.getString(mimeCol)?.trim() else null
            if (mime.isNullOrBlank()) throw IOException("Document provider returned blank MIME type")
            val name = runCatching {
                if (nameCol >= 0 && !it.isNull(nameCol)) it.getString(nameCol) else null
            }.getOrNull()
            val size = runCatching {
                if (sizeCol >= 0 && !it.isNull(sizeCol)) it.getLong(sizeCol) else null
            }.getOrNull()
            val lastModified = runCatching {
                if (modCol >= 0 && !it.isNull(modCol)) it.getLong(modCol) else null
            }.getOrNull()
            val flags = runCatching {
                if (flagsCol >= 0 && !it.isNull(flagsCol)) it.getInt(flagsCol) else 0
            }.getOrDefault(0)
            entries.add(
                TreeDocument(
                    id = docId,
                    displayName = name,
                    mimeType = mime,
                    size = size,
                    lastModified = lastModified,
                    isDirectory = mime.equals(DocumentsContract.Document.MIME_TYPE_DIR, ignoreCase = true),
                    isVirtual = (flags and DocumentsContract.Document.FLAG_VIRTUAL_DOCUMENT) != 0,
                ),
            )
        }
        ensureCompleteExtras(it)
        return entries
    }
}

// Serializes folder tracking, incremental rescans and stops through the shared application importLock.
internal class FolderImportManager(
    private val store: FolderStore,
    private val documents: DocumentTreeAccess,
    private val importLock: Mutex,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val inspectAudio: (File, String) -> FfiAudioTags? = ::audioTags,
    private val bounds: FolderBounds = FolderBounds(),
) {
    private class ActiveScan(
        @Volatile var folderId: String?,
        val job: Job,
        @Volatile var preempted: Boolean = false,
    )

    private val stateLock = Any()
    private val activeScans = LinkedHashSet<ActiveScan>()
    private val pendingStops = HashMap<String, Int>()
    private var closed = false

    suspend fun trackAndScan(treeUri: String): FolderResult {
        if (!documents.isValidTreeUri(treeUri)) return FolderResult.FAILED
        return withContext(ioDispatcher) {
            runTrackedScan(initialFolderId = null) { onFolderKnown ->
                importLock.withLock {
                    var tookNewGrant = false
                    var tracked = false
                    try {
                        currentCoroutineContext().ensureActive()
                        val wasPersisted = runCatching { documents.hasPersistedReadGrant(treeUri) }
                            .getOrDefault(false)
                        try {
                            documents.takePersistableReadGrant(treeUri)
                        } catch (_: SecurityException) {
                            return@withLock FolderResult.REVOKED
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            return@withLock FolderResult.FAILED
                        }
                        if (!runCatching { documents.hasPersistedReadGrant(treeUri) }.getOrDefault(false)) {
                            return@withLock FolderResult.REVOKED
                        }
                        tookNewGrant = !wasPersisted
                        currentCoroutineContext().ensureActive()

                        val root = try {
                            documents.inspectRoot(treeUri)
                        } catch (_: SecurityException) {
                            return@withLock FolderResult.REVOKED
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            val stillGranted = runCatching { documents.hasPersistedReadGrant(treeUri) }
                                .getOrDefault(false)
                            return@withLock if (!stillGranted) FolderResult.REVOKED else FolderResult.FAILED
                        }
                        currentCoroutineContext().ensureActive()

                        val folder = try {
                            store.trackFolder(treeUri, root.title)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            return@withLock FolderResult.FAILED
                        }
                        tracked = true
                        onFolderKnown(folder.id)
                        scanLocked(folder, preInspectedRoot = root)
                    } finally {
                        if (tookNewGrant && !tracked) {
                            runCatching { documents.releasePersistableReadGrant(treeUri) }
                        }
                    }
                }
            }
        }
    }

    suspend fun rescanFolder(id: String): FolderResult {
        if (id.isBlank()) return FolderResult.FAILED
        return withContext(ioDispatcher) {
            runTrackedScan(initialFolderId = id) { onFolderKnown ->
                importLock.withLock {
                    currentCoroutineContext().ensureActive()
                    onFolderKnown(id)
                    val folder = try {
                        store.localFolder(id)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        return@withLock FolderResult.FAILED
                    } ?: return@withLock FolderResult.FAILED
                    scanLocked(folder, preInspectedRoot = null)
                }
            }
        }
    }

    suspend fun stopFolder(id: String): FolderResult {
        if (id.isBlank()) return FolderResult.FAILED
        return withContext(ioDispatcher) {
            synchronized(stateLock) {
                pendingStops[id] = (pendingStops[id] ?: 0) + 1
                for (scan in activeScans) {
                    if (scan.folderId == id) {
                        scan.preempted = true
                        scan.job.cancel(CancellationException("Folder stopped"))
                    }
                }
            }
            try {
                importLock.withLock {
                    currentCoroutineContext().ensureActive()
                    val folder = try {
                        store.localFolder(id)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        return@withLock FolderResult.FAILED
                    } ?: return@withLock FolderResult.FAILED

                    // Release only the persisted read grant before deleting the tracking row so
                    // grant check/release failures stay visible and retryable without orphaning
                    // persisted grants, and never write to the provider or delete private copies.
                    if (documents.isValidTreeUri(folder.uri)) {
                        val hadGrant = try {
                            documents.hasPersistedReadGrant(folder.uri)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            return@withLock FolderResult.FAILED
                        }
                        if (hadGrant) {
                            try {
                                documents.releasePersistableReadGrant(folder.uri)
                            } catch (cancelled: CancellationException) {
                                throw cancelled
                            } catch (_: Exception) {
                                // Re-check persisted grants to distinguish concurrent revocation
                                // from an actual release failure that leaves the grant held.
                            }
                            val stillHasGrant = try {
                                documents.hasPersistedReadGrant(folder.uri)
                            } catch (cancelled: CancellationException) {
                                throw cancelled
                            } catch (_: Exception) {
                                return@withLock FolderResult.FAILED
                            }
                            if (stillHasGrant) {
                                return@withLock FolderResult.FAILED
                            }
                        }
                    }

                    fun markRevokedIfNeeded() {
                        if (!folder.revoked) {
                            try {
                                val scan = store.beginFolderScan(id)
                                store.finishFolderScan(id, scan, revoked = true, failed = false)
                            } catch (cancelled: CancellationException) {
                                throw cancelled
                            } catch (_: Exception) {
                                // Best-effort reconciliation when the store itself is failing.
                            }
                        }
                    }

                    val stopped = try {
                        store.stopFolder(id)
                    } catch (cancelled: CancellationException) {
                        markRevokedIfNeeded()
                        throw cancelled
                    } catch (_: Exception) {
                        markRevokedIfNeeded()
                        return@withLock FolderResult.FAILED
                    }
                    if (!stopped) {
                        markRevokedIfNeeded()
                        return@withLock FolderResult.FAILED
                    }
                    FolderResult.COMPLETED
                }
            } finally {
                synchronized(stateLock) {
                    val remaining = (pendingStops[id] ?: 1) - 1
                    if (remaining <= 0) pendingStops.remove(id) else pendingStops[id] = remaining
                }
            }
        }
    }

    fun cancelActive() {
        synchronized(stateLock) {
            closed = true
            for (scan in activeScans) {
                scan.preempted = true
                scan.job.cancel(CancellationException("Folder import cancelled"))
            }
        }
    }

    private suspend fun runTrackedScan(
        initialFolderId: String?,
        block: suspend (onFolderKnown: (String) -> Unit) -> FolderResult,
    ): FolderResult {
        var scanRef: ActiveScan? = null
        return try {
            coroutineScope {
                val worker = async {
                    val scan = ActiveScan(initialFolderId, coroutineContext.job)
                    scanRef = scan
                    synchronized(stateLock) {
                        if (closed || (initialFolderId != null && (pendingStops[initialFolderId] ?: 0) > 0)) {
                            scan.preempted = true
                            throw CancellationException("Folder scan preempted")
                        }
                        activeScans.add(scan)
                    }
                    try {
                        block { resolvedId ->
                            synchronized(stateLock) {
                                scan.folderId = resolvedId
                                if (closed || (pendingStops[resolvedId] ?: 0) > 0) {
                                    scan.preempted = true
                                    throw CancellationException("Folder scan preempted")
                                }
                            }
                        }
                    } finally {
                        synchronized(stateLock) {
                            activeScans.remove(scan)
                        }
                    }
                }
                worker.await()
            }
        } catch (cancelled: CancellationException) {
            if (scanRef?.preempted == true && currentCoroutineContext().isActive) {
                FolderResult.CANCELLED
            } else {
                throw cancelled
            }
        }
    }

    private suspend fun scanLocked(folder: FfiLocalFolder, preInspectedRoot: TreeRoot?): FolderResult {
        val scan = try {
            store.beginFolderScan(folder.id)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            return FolderResult.FAILED
        }

        fun finish(revoked: Boolean, failed: Boolean): FolderResult = try {
            store.finishFolderScan(folder.id, scan, revoked = revoked, failed = failed)
            when {
                revoked -> FolderResult.REVOKED
                failed -> FolderResult.FAILED
                else -> FolderResult.COMPLETED
            }
        } catch (_: Exception) {
            FolderResult.FAILED
        }

        if (!documents.isValidTreeUri(folder.uri) ||
            !runCatching { documents.hasPersistedReadGrant(folder.uri) }.getOrDefault(false)
        ) {
            return finish(revoked = true, failed = false)
        }

        val root = preInspectedRoot ?: try {
            documents.inspectRoot(folder.uri)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SecurityException) {
            return finish(revoked = true, failed = false)
        } catch (_: Exception) {
            val stillGranted = runCatching { documents.hasPersistedReadGrant(folder.uri) }.getOrDefault(false)
            return finish(revoked = !stillGranted, failed = stillGranted)
        }

        val directory = try {
            store.audioImportDirectory().also {
                check(it.mkdirs() || it.isDirectory)
                check(it.canonicalFile == it)
                cleanupStaleAudioParts(it)
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            return finish(revoked = false, failed = true)
        }

        val queue = ArrayDeque<Pair<String, Int>>()
        val visitedDirs = HashSet<String>()
        val seenDocuments = HashSet<String>()
        queue.addLast(root.documentId to 0)
        visitedDirs.add(root.documentId)
        var directoriesVisited = 0
        var entriesVisited = 0
        var incomplete = false

        return try {
            while (queue.isNotEmpty()) {
                currentCoroutineContext().ensureActive()
                val (dirId, depth) = queue.removeFirst()
                directoriesVisited += 1
                if (directoriesVisited > bounds.maxDirectories) {
                    return finish(revoked = false, failed = true)
                }
                val remainingEntries = (bounds.maxEntries - entriesVisited).coerceAtLeast(0)
                val children = documents.listChildren(folder.uri, dirId, remainingEntries)
                entriesVisited += children.size
                if (entriesVisited > bounds.maxEntries) {
                    return finish(revoked = false, failed = true)
                }
                for (entry in children) {
                    currentCoroutineContext().ensureActive()
                    if (entry.id.isBlank()) {
                        return finish(revoked = false, failed = true)
                    }
                    if (entry.isDirectory) {
                        if (!visitedDirs.add(entry.id)) continue
                        if (depth + 1 > bounds.maxDepth) {
                            return finish(revoked = false, failed = true)
                        }
                        if (visitedDirs.size > bounds.maxDirectories) {
                            return finish(revoked = false, failed = true)
                        }
                        queue.addLast(entry.id to (depth + 1))
                        continue
                    }
                    if (!isAudioDocument(entry.displayName, entry.mimeType, isDirectory = false, isVirtual = entry.isVirtual)) {
                        continue
                    }
                    if (!seenDocuments.add(entry.id)) continue

                    // An oversized document must not starve later files or permit pruning.
                    if (entry.size != null && entry.size > bounds.maxFileBytes) {
                        incomplete = true
                        continue
                    }
                    val stamp = folderDocumentStamp(entry.size, entry.lastModified)
                    if (store.touchFolderDocument(folder.id, scan, entry.id, stamp)) {
                        continue
                    }

                    val fallbackTitle = fallbackAudioTitle(entry.displayName)
                    val imported = documents.openDocument(folder.uri, entry.id).use { input ->
                        copyAudio(
                            input = input,
                            directory = directory,
                            inspect = { file -> inspectAudio(file, fallbackTitle) },
                            maxBytes = bounds.maxFileBytes,
                            cleanStaleParts = false,
                        ) { digest, tags ->
                            store.importFolderAudio(folder.id, scan, entry.id, stamp, digest, tags)
                        }
                    }
                    when (imported) {
                        AudioImportResult.IMPORTED, AudioImportResult.INVALID_AUDIO -> Unit
                        // Streams with missing or inaccurate sizes still hit the copy limit.
                        AudioImportResult.FAILED -> incomplete = true
                        AudioImportResult.CANCELLED -> {
                            return finish(revoked = false, failed = true)
                        }
                    }
                }
            }
            currentCoroutineContext().ensureActive()
            finish(revoked = false, failed = incomplete)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SecurityException) {
            finish(revoked = true, failed = false)
        } catch (_: FolderLimitExceededException) {
            finish(revoked = false, failed = true)
        } catch (_: Exception) {
            val stillGranted = runCatching { documents.hasPersistedReadGrant(folder.uri) }.getOrDefault(false)
            finish(revoked = !stillGranted, failed = stillGranted)
        }
    }
}
