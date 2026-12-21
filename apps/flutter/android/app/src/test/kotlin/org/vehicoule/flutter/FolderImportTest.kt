package org.vehicoule.flutter

import android.content.ContentResolver
import android.database.CharArrayBuffer
import android.database.ContentObserver
import android.database.Cursor
import android.database.DataSetObserver
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiAudioTags
import org.vehicoule.ffi.FfiLocalFolder
import kotlin.coroutines.ContinuationInterceptor

class FolderImportTest {
    private val sampleTags = FfiAudioTags("Track", "Artist", 180_000uL, "Album", "Album Artist", 1u, 2u, null)

    private class FakeFolderStore(
        private val importDir: File,
    ) : FolderStore {
        data class Entry(val mediaId: String, val digest: String, val stamp: String, val tags: FfiAudioTags)
        data class FinishCall(val folderId: String, val scan: String, val revoked: Boolean, val failed: Boolean)

        private var nextFolder = 1
        private var nextScan = 1
        private var nextMedia = 1

        val folders = LinkedHashMap<String, FfiLocalFolder>()
        val uriToId = LinkedHashMap<String, String>()
        val entriesByFolder = LinkedHashMap<String, LinkedHashMap<String, Entry>>()
        val activeScans = LinkedHashMap<String, Pair<String, MutableSet<String>>>()
        val finishCalls = ArrayList<FinishCall>()
        val touchedStamps = ArrayList<Pair<String, String>>()
        val stopFolderCalls = ArrayList<String>()

        var failTrackFolder: Exception? = null
        var failStopFolder: Exception? = null
        var failBeginScan: Exception? = null
        var stopReturnsFalse = false

        override fun audioImportDirectory(): File = importDir

        override fun localFolder(id: String): FfiLocalFolder? = folders[id]

        override fun trackFolder(uri: String, title: String): FfiLocalFolder {
            failTrackFolder?.let { throw it }
            val existingId = uriToId[uri]
            if (existingId != null) {
                val existing = folders.getValue(existingId)
                val updated = existing.copy(title = title)
                folders[existingId] = updated
                return updated
            }
            val id = "folder-${nextFolder++}"
            val folder = FfiLocalFolder(id, title, uri, 0uL, revoked = false, failed = false)
            folders[id] = folder
            uriToId[uri] = id
            entriesByFolder[id] = LinkedHashMap()
            return folder
        }

        override fun stopFolder(id: String): Boolean {
            stopFolderCalls.add(id)
            failStopFolder?.let { throw it }
            if (stopReturnsFalse) return false
            val removed = folders.remove(id) ?: return false
            uriToId.remove(removed.uri)
            entriesByFolder.remove(id)
            activeScans.remove(id)
            return true
        }

        override fun beginFolderScan(id: String): String {
            failBeginScan?.let { throw it }
            check(folders.containsKey(id)) { "Unknown folder $id" }
            val scan = "scan-${nextScan++}"
            activeScans[id] = scan to LinkedHashSet()
            return scan
        }

        override fun touchFolderDocument(id: String, scan: String, document: String, stamp: String): Boolean {
            touchedStamps.add(document to stamp)
            val active = activeScans[id]
            check(active != null && active.first == scan) { "Stale scan $scan" }
            active.second.add(document)
            if (stamp.isEmpty()) return false
            val existing = entriesByFolder[id]?.get(document) ?: return false
            if (existing.stamp != stamp) return false
            return File(importDir, existing.digest).isFile
        }

        override fun importFolderAudio(
            id: String,
            scan: String,
            document: String,
            stamp: String,
            digest: String,
            tags: FfiAudioTags,
        ): String {
            val active = activeScans[id]
            check(active != null && active.first == scan) { "Stale scan $scan" }
            assertTrue("Private copy must exist before registration", File(importDir, digest).isFile)
            active.second.add(document)
            val map = entriesByFolder.getValue(id)
            val mediaId = map[document]?.mediaId ?: "media-${nextMedia++}"
            map[document] = Entry(mediaId, digest, stamp, tags)
            return mediaId
        }

        override fun finishFolderScan(id: String, scan: String, revoked: Boolean, failed: Boolean) {
            finishCalls.add(FinishCall(id, scan, revoked, failed))
            val active = activeScans[id]
            if (active == null || active.first != scan) return
            activeScans.remove(id)
            val map = entriesByFolder.getValue(id)
            if (!revoked && !failed) {
                map.keys.retainAll(active.second)
            }
            val current = folders.getValue(id)
            folders[id] = current.copy(
                count = map.size.toULong(),
                revoked = revoked,
                failed = failed,
            )
        }
    }

    private class FakeDocumentTreeAccess : DocumentTreeAccess {
        val validUris = LinkedHashSet<String>()
        val persistedGrants = LinkedHashSet<String>()
        val roots = LinkedHashMap<String, TreeRoot>()
        val children = LinkedHashMap<Pair<String, String>, List<TreeDocument>>()
        val payloads = LinkedHashMap<Pair<String, String>, ByteArray>()

        val openedDocuments = ArrayList<String>()
        val releaseCalls = ArrayList<String>()

        var takeGrantError: Exception? = null
        var persistGrantSucceeds = true
        var hasGrantError: Exception? = null
        var hasGrantHook: ((String) -> Boolean?)? = null
        var releaseGrantError: Exception? = null
        var releaseGrantHook: ((String) -> Unit)? = null
        var inspectRootError: Exception? = null
        var listChildrenHook: ((String, String, Int) -> List<TreeDocument>?)? = null
        var openDocumentHook: ((String, String) -> InputStream?)? = null

        override fun isValidTreeUri(uri: String): Boolean = uri in validUris

        override fun hasPersistedReadGrant(uri: String): Boolean {
            hasGrantHook?.invoke(uri)?.let { return it }
            hasGrantError?.let { throw it }
            return uri in persistedGrants
        }

        override fun takePersistableReadGrant(uri: String) {
            takeGrantError?.let { throw it }
            if (persistGrantSucceeds) persistedGrants.add(uri)
        }

        override fun releasePersistableReadGrant(uri: String) {
            releaseCalls.add(uri)
            releaseGrantHook?.let { hook ->
                hook(uri)
                return
            }
            releaseGrantError?.let { throw it }
            persistedGrants.remove(uri)
        }

        override fun inspectRoot(treeUri: String): TreeRoot {
            inspectRootError?.let { throw it }
            return roots[treeUri] ?: throw IOException("Missing root for $treeUri")
        }

        override fun listChildren(treeUri: String, directoryId: String, maxRows: Int): List<TreeDocument> {
            listChildrenHook?.invoke(treeUri, directoryId, maxRows)?.let { return it }
            val list = children[treeUri to directoryId] ?: emptyList()
            if (list.size > maxRows) throw FolderLimitExceededException()
            return list
        }

        override fun openDocument(treeUri: String, documentId: String): InputStream {
            openedDocuments.add(documentId)
            openDocumentHook?.invoke(treeUri, documentId)?.let { return it }
            val bytes = payloads[treeUri to documentId]
                ?: throw IOException("Missing payload for $documentId")
            return ByteArrayInputStream(bytes)
        }
    }

    private class FakeDocumentCursor(
        private val columns: Array<String>,
        private val rows: List<Map<String, Any?>>,
        private val cellError: ((rowIndex: Int, columnName: String) -> Exception?)? = null,
    ) : Cursor {
        private var pos = -1
        private var closed = false

        var rowsRead: Int = 0
            private set

        private fun valueAt(columnIndex: Int): Any? {
            check(!closed) { "Cursor closed" }
            check(pos in rows.indices) { "Invalid cursor position $pos" }
            val name = columns[columnIndex]
            cellError?.invoke(pos, name)?.let { throw it }
            return rows[pos][name]
        }

        override fun close() {
            closed = true
        }

        override fun isClosed(): Boolean = closed
        override fun getCount(): Int = rows.size
        override fun getPosition(): Int = pos
        override fun getColumnCount(): Int = columns.size
        override fun getColumnIndex(columnName: String?): Int = columns.indexOf(columnName)
        override fun getColumnIndexOrThrow(columnName: String?): Int {
            val idx = getColumnIndex(columnName)
            if (idx < 0) throw IllegalArgumentException("Missing column $columnName")
            return idx
        }

        override fun getColumnName(columnIndex: Int): String = columns[columnIndex]
        override fun getColumnNames(): Array<String> = columns.copyOf()

        override fun moveToNext(): Boolean {
            if (pos + 1 >= rows.size) {
                pos = rows.size
                return false
            }
            pos += 1
            rowsRead += 1
            return true
        }

        override fun moveToFirst(): Boolean = moveToPosition(0)
        override fun moveToLast(): Boolean = moveToPosition(rows.size - 1)
        override fun moveToPrevious(): Boolean = moveToPosition(pos - 1)
        override fun move(offset: Int): Boolean = moveToPosition(pos + offset)
        override fun moveToPosition(position: Int): Boolean {
            if (position < 0) {
                pos = -1
                return false
            }
            if (position >= rows.size) {
                pos = rows.size
                return false
            }
            pos = position
            return true
        }

        override fun isFirst(): Boolean = pos == 0 && rows.isNotEmpty()
        override fun isLast(): Boolean = pos == rows.size - 1 && rows.isNotEmpty()
        override fun isBeforeFirst(): Boolean = rows.isEmpty() || pos < 0
        override fun isAfterLast(): Boolean = rows.isEmpty() || pos >= rows.size
        override fun isNull(columnIndex: Int): Boolean = valueAt(columnIndex) == null
        override fun getString(columnIndex: Int): String? = valueAt(columnIndex) as String?
        override fun getLong(columnIndex: Int): Long = (valueAt(columnIndex) as Number).toLong()
        override fun getInt(columnIndex: Int): Int = (valueAt(columnIndex) as Number).toInt()
        override fun getShort(columnIndex: Int): Short = (valueAt(columnIndex) as Number).toShort()
        override fun getFloat(columnIndex: Int): Float = (valueAt(columnIndex) as Number).toFloat()
        override fun getDouble(columnIndex: Int): Double = (valueAt(columnIndex) as Number).toDouble()
        override fun getBlob(columnIndex: Int): ByteArray? = valueAt(columnIndex) as ByteArray?
        override fun getType(columnIndex: Int): Int = when (valueAt(columnIndex)) {
            null -> Cursor.FIELD_TYPE_NULL
            is String -> Cursor.FIELD_TYPE_STRING
            is ByteArray -> Cursor.FIELD_TYPE_BLOB
            is Float, is Double -> Cursor.FIELD_TYPE_FLOAT
            else -> Cursor.FIELD_TYPE_INTEGER
        }

        override fun copyStringToBuffer(columnIndex: Int, buffer: CharArrayBuffer?) = Unit
        @Deprecated("Deprecated in Java")
        override fun deactivate() = Unit
        @Deprecated("Deprecated in Java")
        override fun requery(): Boolean = false
        override fun registerContentObserver(observer: ContentObserver?) = Unit
        override fun unregisterContentObserver(observer: ContentObserver?) = Unit
        override fun registerDataSetObserver(observer: DataSetObserver?) = Unit
        override fun unregisterDataSetObserver(observer: DataSetObserver?) = Unit
        override fun setNotificationUri(cr: ContentResolver?, uri: Uri?) = Unit
        override fun getNotificationUri(): Uri? = null
        override fun getWantsAllOnMoveCalls(): Boolean = false
        override fun setExtras(extras: Bundle?) = Unit
        override fun getExtras(): Bundle? = null
        override fun respond(extras: Bundle?): Bundle? = null
    }

    private fun withTempDir(block: suspend CoroutineScope.(File) -> Unit) = runBlocking {
        withTimeout(5_000) {
            val root = Files.createTempDirectory("folder-import").toFile().canonicalFile
            try {
                block(root)
            } finally {
                root.deleteRecursively()
            }
        }
    }

    @Test
    fun stampRequiresPositiveSizeAndLastModified() {
        assertEquals("4096:1700000000000", folderDocumentStamp(4096L, 1_700_000_000_000L))
        assertEquals("", folderDocumentStamp(null, 1_700_000_000_000L))
        assertEquals("", folderDocumentStamp(0L, 1_700_000_000_000L))
        assertEquals("", folderDocumentStamp(-1L, 1_700_000_000_000L))
        assertEquals("", folderDocumentStamp(4096L, null))
        assertEquals("", folderDocumentStamp(4096L, 0L))
        assertEquals("", folderDocumentStamp(4096L, -5L))
    }

    @Test
    fun folderTitleAndAudioCandidateFilteringHandleEdgeCases() {
        assertEquals("My Music", fallbackFolderTitle("  My Music  ", "primary:Other"))
        assertEquals("Jazz", fallbackFolderTitle("   ", "primary:Music/Jazz/"))
        assertEquals("Folder", fallbackFolderTitle(null, "primary:"))
        assertEquals("Folder", fallbackFolderTitle(null, null))
        assertEquals(512, fallbackFolderTitle("a".repeat(600), null).length)

        assertTrue(isAudioDocument("01.mp3", "audio/mpeg", isDirectory = false, isVirtual = false))
        assertTrue(isAudioDocument("track.ogg", "application/ogg", isDirectory = false, isVirtual = false))
        assertTrue(isAudioDocument("song.FLAC", "application/octet-stream", isDirectory = false, isVirtual = false))
        assertTrue(isAudioDocument("song.opus", null, isDirectory = false, isVirtual = false))

        assertFalse(isAudioDocument("dir", "audio/mpeg", isDirectory = true, isVirtual = false))
        assertFalse(isAudioDocument("virtual.mp3", "audio/mpeg", isDirectory = false, isVirtual = true))
        assertFalse(isAudioDocument("cover.jpg", "image/jpeg", isDirectory = false, isVirtual = false))
        assertFalse(isAudioDocument("clip.mp4", "video/mp4", isDirectory = false, isVirtual = false))
        assertFalse(isAudioDocument(".mp3", null, isDirectory = false, isVirtual = false))
        assertFalse(isAudioDocument("notes.txt", null, isDirectory = false, isVirtual = false))
    }

    @Test
    fun pickerSlotSerializesRequestsIgnoresMismatchesAndHandlesTeardown() = runBlocking {
        withTimeout(2_000) {
            val slot = DocumentPickerSlot<String>()
            val launched = CompletableDeferred<PickerRequest>()

            // Cannot launch when activity is finishing/destroyed.
            assertEquals(
                PickerOutcome.Failed,
                slot.pick(PickerRequest.FOLDER, canLaunch = { false }, launch = { error("unexpected") }),
            )

            // Launch failure cleans up slot.
            assertEquals(
                PickerOutcome.Failed,
                slot.pick(PickerRequest.FOLDER, canLaunch = { true }, launch = { throw IllegalStateException("no picker") }),
            )

            val first = async {
                slot.pick(PickerRequest.FOLDER, canLaunch = { true }, launch = { launched.complete(it) })
            }
            assertEquals(PickerRequest.FOLDER, launched.await())

            // Concurrent picker launch is rejected without clobbering active request.
            assertEquals(
                PickerOutcome.Failed,
                slot.pick(PickerRequest.AUDIO, canLaunch = { true }, launch = { error("unexpected") }),
            )

            // Unrelated request code is not consumed; mismatched picker code does not complete FOLDER.
            assertFalse(slot.onResult(0x9999, true, "ignored"))
            assertTrue(slot.onResult(PickerRequest.AUDIO.code, true, "wrong"))
            assertFalse(first.isCompleted)

            // Matching request code delivers result.
            assertTrue(slot.onResult(PickerRequest.FOLDER.code, true, "content://tree/music"))
            assertEquals(PickerOutcome.Selected("content://tree/music"), first.await())

            // Engine teardown cancels an active picker cleanly.
            val launchedAgain = CompletableDeferred<Unit>()
            val second = async {
                slot.pick(PickerRequest.AUDIO, canLaunch = { true }, launch = { launchedAgain.complete(Unit) })
            }
            launchedAgain.await()
            slot.cancel()
            assertEquals(PickerOutcome.Cancelled, second.await())
        }
    }

    @Test
    fun incrementalScanSkipsUnchangedReimportsEmptyStampAndPrunesOnlyOnCleanSuccess() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://com.android.externalstorage.documents/tree/primary%3AMusic"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "Music")
        docs.children[uri to "root"] = listOf(
            TreeDocument("d1", "01.mp3", "audio/mpeg", 10L, 1000L, isDirectory = false),
            TreeDocument("d2", "cover.jpg", "image/jpeg", 500L, 1000L, isDirectory = false),
            TreeDocument("d3", "virtual.mp3", "audio/mpeg", 10L, 1000L, isDirectory = false, isVirtual = true),
            TreeDocument("d4", "corrupt.mp3", "audio/mpeg", 10L, 1000L, isDirectory = false),
            TreeDocument("sub", "Disc 1", null, null, null, isDirectory = true),
        )
        docs.children[uri to "sub"] = listOf(
            TreeDocument("d5", "02.flac", "application/octet-stream", null, 2000L, isDirectory = false),
            TreeDocument("d6", "03.ogg", "application/ogg", 20L, 3000L, isDirectory = false),
        )
        docs.payloads[uri to "d1"] = byteArrayOf(1, 2, 3)
        docs.payloads[uri to "d4"] = byteArrayOf(9, 9, 9)
        docs.payloads[uri to "d5"] = byteArrayOf(4, 5, 6)
        docs.payloads[uri to "d6"] = byteArrayOf(1, 2, 3) // duplicate content shares one private file

        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { file, fallback ->
                if (file.readBytes().contentEquals(byteArrayOf(9, 9, 9))) null
                else sampleTags.copy(title = fallback)
            },
        )

        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        assertTrue(docs.hasPersistedReadGrant(uri))
        val folder = store.folders.values.single()
        assertEquals("Music", folder.title)
        assertEquals(3uL, folder.count)
        assertFalse(folder.revoked)
        assertFalse(folder.failed)
        assertEquals(setOf("d1", "d5", "d6"), store.entriesByFolder.getValue(folder.id).keys)
        // d1 and d6 share identical SHA-256 content-addressed copy.
        assertEquals(
            store.entriesByFolder.getValue(folder.id).getValue("d1").digest,
            store.entriesByFolder.getValue(folder.id).getValue("d6").digest,
        )
        assertEquals(2, dir.list()!!.size)

        // Second scan: d1 unchanged (skipped!), d5 empty stamp (reimported!), d6 removed (pruned!).
        docs.openedDocuments.clear()
        store.touchedStamps.clear()
        docs.children[uri to "sub"] = listOf(
            TreeDocument("d5", "02.flac", "application/octet-stream", null, 2000L, isDirectory = false),
        )

        assertEquals(FolderResult.COMPLETED, manager.rescanFolder(folder.id))
        assertEquals(listOf("d4", "d5"), docs.openedDocuments) // d1 was NOT opened!
        assertTrue(("d1" to "10:1000") in store.touchedStamps)
        assertTrue(("d5" to "") in store.touchedStamps)
        assertEquals(setOf("d1", "d5"), store.entriesByFolder.getValue(folder.id).keys)
        assertEquals(2uL, store.localFolder(folder.id)?.count)
        // Private copy files remain intact on disk.
        assertEquals(2, dir.list()!!.size)
    }

    @Test
    fun revokedAccessPreservesExistingTracksAndRecoversOnReselect() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3AAlbums"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "Albums")
        docs.children[uri to "root"] = listOf(
            TreeDocument("t1", "song.mp3", "audio/mpeg", 12L, 5000L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(7, 8, 9)

        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
        )

        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val folderId = store.folders.keys.single()

        // Simulate OS revoking persisted read grant.
        docs.persistedGrants.remove(uri)
        assertEquals(FolderResult.REVOKED, manager.rescanFolder(folderId))
        val revokedFolder = store.localFolder(folderId)!!
        assertTrue(revokedFolder.revoked)
        assertFalse(revokedFolder.failed)
        assertEquals(1uL, revokedFolder.count) // Existing track association was NOT pruned.

        // Reselecting the same folder recovers grant and clears revoked flag under same folder ID.
        docs.roots[uri] = TreeRoot("root", "Albums Renamed")
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val recovered = store.localFolder(folderId)!!
        assertEquals("Albums Renamed", recovered.title)
        assertFalse(recovered.revoked)
        assertFalse(recovered.failed)
        assertEquals(1uL, recovered.count)
        assertTrue(docs.hasPersistedReadGrant(uri))
        assertEquals(1, store.folders.size)
    }

    @Test
    fun securityExceptionDuringScanMarksRevokedWithoutPruning() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3ALive"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "Live")
        docs.children[uri to "root"] = listOf(
            TreeDocument("t1", "a.mp3", "audio/mpeg", 10L, 100L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(1, 2)

        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
        )
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val folderId = store.folders.keys.single()

        // Grant still appears in persisted list, but provider throws SecurityException on query.
        docs.listChildrenHook = { _, _, _ -> throw SecurityException("revoked mid-scan") }
        assertEquals(FolderResult.REVOKED, manager.rescanFolder(folderId))
        val state = store.localFolder(folderId)!!
        assertTrue(state.revoked)
        assertFalse(state.failed)
        assertEquals(1uL, state.count)
    }

    @Test
    fun traversalAvoidsDirectoryLoopsAndBoundsFailWithoutPartialPrune() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3ALoop"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "Loop")
        // Cycle: root -> subA -> subB -> root and subB -> subA, plus duplicate file ID t1.
        docs.children[uri to "root"] = listOf(
            TreeDocument("subA", "A", null, null, null, isDirectory = true),
            TreeDocument("t1", "one.mp3", "audio/mpeg", 3L, 100L, isDirectory = false),
        )
        docs.children[uri to "subA"] = listOf(
            TreeDocument("subB", "B", null, null, null, isDirectory = true),
            TreeDocument("t1", "one-alias.mp3", "audio/mpeg", 3L, 100L, isDirectory = false),
        )
        docs.children[uri to "subB"] = listOf(
            TreeDocument("root", "BackRoot", null, null, null, isDirectory = true),
            TreeDocument("subA", "BackA", null, null, null, isDirectory = true),
            TreeDocument("t2", "two.mp3", "audio/mpeg", 3L, 200L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(1, 1, 1)
        docs.payloads[uri to "t2"] = byteArrayOf(2, 2, 2)

        val unbounded = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
            bounds = FolderBounds(maxDepth = 2, maxDirectories = 3, maxEntries = 7),
        )
        assertEquals(FolderResult.COMPLETED, unbounded.trackAndScan(uri))
        val folderId = store.folders.keys.single()
        assertEquals(setOf("t1", "t2"), store.entriesByFolder.getValue(folderId).keys)

        // Depth exceeded -> failed, no partial prune.
        val depthLimited = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
            bounds = FolderBounds(maxDepth = 1, maxDirectories = 10, maxEntries = 100),
        )
        assertEquals(FolderResult.FAILED, depthLimited.rescanFolder(folderId))
        assertTrue(store.localFolder(folderId)!!.failed)
        assertEquals(setOf("t1", "t2"), store.entriesByFolder.getValue(folderId).keys)

        // Entry bound exceeded -> failed, no partial prune.
        val entryLimited = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
            bounds = FolderBounds(maxDepth = 10, maxDirectories = 10, maxEntries = 3),
        )
        assertEquals(FolderResult.FAILED, entryLimited.rescanFolder(folderId))
        assertEquals(setOf("t1", "t2"), store.entriesByFolder.getValue(folderId).keys)

        // Exact entry budget with an extra empty directory succeeds cleanly.
        val uriExact = "content://provider/tree/primary%3AExact"
        docs.validUris.add(uriExact)
        docs.roots[uriExact] = TreeRoot("r", "Exact")
        docs.children[uriExact to "r"] = listOf(
            TreeDocument("emptySub", "Empty", null, null, null, isDirectory = true),
            TreeDocument("e1", "ok.mp3", "audio/mpeg", 2L, 50L, isDirectory = false),
        )
        docs.children[uriExact to "emptySub"] = emptyList()
        docs.payloads[uriExact to "e1"] = byteArrayOf(5, 6)
        val exactManager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
            bounds = FolderBounds(maxDepth = 2, maxDirectories = 2, maxEntries = 2),
        )
        assertEquals(FolderResult.COMPLETED, exactManager.trackAndScan(uriExact))
    }

    @Test
    fun providerErrorsNeverPruneAndFailedNewTrackReleasesGrant() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3AFail"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "Fail")

        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
            bounds = FolderBounds(maxFileBytes = 4),
        )

        // Invalid URI is rejected immediately.
        assertEquals(FolderResult.FAILED, manager.trackAndScan("file:///sdcard/Music"))
        assertTrue(store.folders.isEmpty())

        // Non-persistable grant returns REVOKED and does not create folder.
        docs.takeGrantError = SecurityException("not persistable")
        assertEquals(FolderResult.REVOKED, manager.trackAndScan(uri))
        assertTrue(store.folders.isEmpty())
        docs.takeGrantError = null

        // Root failure on brand new folder releases the newly acquired grant.
        docs.inspectRootError = IOException("unmounted")
        assertEquals(FolderResult.FAILED, manager.trackAndScan(uri))
        assertFalse(docs.hasPersistedReadGrant(uri))
        assertEquals(listOf(uri), docs.releaseCalls)
        docs.inspectRootError = null

        // trackFolder failure on brand new folder also releases newly acquired grant.
        store.failTrackFolder = IllegalStateException("db full")
        assertEquals(FolderResult.FAILED, manager.trackAndScan(uri))
        assertFalse(docs.hasPersistedReadGrant(uri))
        store.failTrackFolder = null

        // Initial healthy scan imports t1.
        docs.children[uri to "root"] = listOf(
            TreeDocument("t1", "ok.mp3", "audio/mpeg", 3L, 100L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(1, 2, 3)
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val folderId = store.folders.keys.single()

        // A known oversize is skipped before opening. Unknown sizes hit the stream limit.
        // Neither one prevents importing the later track, and the absent t1 leaves the folder but stays on disk.
        docs.openedDocuments.clear()
        docs.children[uri to "root"] = listOf(
            TreeDocument("t2", "huge.mp3", "audio/mpeg", 10L, 200L, isDirectory = false),
            TreeDocument("unknown", "large.mp3", "audio/mpeg", null, 200L, isDirectory = false),
            TreeDocument("later", "later.mp3", "audio/mpeg", 2L, 200L, isDirectory = false),
        )
        docs.payloads[uri to "unknown"] = byteArrayOf(1, 2, 3, 4, 5)
        docs.payloads[uri to "later"] = byteArrayOf(6, 7)
        assertEquals(FolderResult.COMPLETED, manager.rescanFolder(folderId))
        assertEquals(listOf("unknown", "later"), docs.openedDocuments)
        assertEquals(setOf("later"), store.entriesByFolder.getValue(folderId).keys)
        assertEquals(2, dir.list()!!.size)
        assertTrue(dir.list()!!.none { it.endsWith(".part") })

        // Provider runtime error mid-read fails without pruning the later track and leaves no .part files.
        docs.children[uri to "root"] = listOf(
            TreeDocument("t3", "boom.mp3", "audio/mpeg", 2L, 300L, isDirectory = false),
        )
        docs.openDocumentHook = { _, _ -> throw RuntimeException("provider died") }
        assertEquals(FolderResult.FAILED, manager.rescanFolder(folderId))
        assertEquals(setOf("later"), store.entriesByFolder.getValue(folderId).keys)
        assertEquals(2, dir.list()!!.size)
        assertTrue(dir.list()!!.none { it.endsWith(".part") })
    }

    @Test
    fun listChildrenCursorRejectsLoadingErrorAndMissingOrUnreadableMimeWithoutPruning() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3ACursorSafety"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "CursorSafety")
        docs.children[uri to "root"] = listOf(
            TreeDocument("t1", "01.mp3", "audio/mpeg", 3L, 100L, isDirectory = false),
            TreeDocument("sub", "Disc 1", DocumentsContract.Document.MIME_TYPE_DIR, null, null, isDirectory = true),
        )
        docs.children[uri to "sub"] = listOf(
            TreeDocument("t2", "02.mp3", "audio/mpeg", 3L, 200L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(1, 2, 3)
        docs.payloads[uri to "t2"] = byteArrayOf(4, 5, 6)

        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
        )
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val folderId = store.folders.keys.single()
        assertEquals(setOf("t1", "t2"), store.entriesByFolder.getValue(folderId).keys)

        val fullColumns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_FLAGS,
        )
        val partialRootRow = mapOf<String, Any?>(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID to "t1",
            DocumentsContract.Document.COLUMN_DISPLAY_NAME to "01.mp3",
            DocumentsContract.Document.COLUMN_MIME_TYPE to "audio/mpeg",
            DocumentsContract.Document.COLUMN_SIZE to 3L,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED to 100L,
            DocumentsContract.Document.COLUMN_FLAGS to 0,
        )
        val subdirRow = mapOf<String, Any?>(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID to "sub",
            DocumentsContract.Document.COLUMN_DISPLAY_NAME to "Disc 1",
            DocumentsContract.Document.COLUMN_MIME_TYPE to DocumentsContract.Document.MIME_TYPE_DIR,
            DocumentsContract.Document.COLUMN_SIZE to null,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED to null,
            DocumentsContract.Document.COLUMN_FLAGS to 0,
        )
        val subTrackRow = mapOf<String, Any?>(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID to "t2",
            DocumentsContract.Document.COLUMN_DISPLAY_NAME to "02.mp3",
            DocumentsContract.Document.COLUMN_MIME_TYPE to "audio/mpeg",
            DocumentsContract.Document.COLUMN_SIZE to 3L,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED to 200L,
            DocumentsContract.Document.COLUMN_FLAGS to 0,
        )

        suspend fun assertRescanFailsWithoutPruning(
            cursor: FakeDocumentCursor,
            readExtras: (Cursor) -> CursorExtrasState = { CursorExtrasState() },
        ) {
            docs.listChildrenHook = { _, _, maxRows ->
                readChildDocumentsCursor(cursor, maxRows, readExtras = readExtras)
            }
            assertEquals(FolderResult.FAILED, manager.rescanFolder(folderId))
            assertTrue("Cursor must be closed on failure", cursor.isClosed)
            val state = store.localFolder(folderId)!!
            assertTrue(state.failed)
            assertFalse(state.revoked)
            assertEquals(setOf("t1", "t2"), store.entriesByFolder.getValue(folderId).keys)
        }

        // 1. Eager EXTRA_LOADING partial cursor fails without pruning unseen t2.
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(fullColumns, listOf(partialRootRow)),
            readExtras = { CursorExtrasState(loading = true) },
        )

        // 2. Lazy EXTRA_LOADING set only after reading partial rows fails without pruning t2.
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(fullColumns, listOf(partialRootRow)),
            readExtras = { current ->
                CursorExtrasState(loading = (current as FakeDocumentCursor).rowsRead > 0)
            },
        )

        // 3. Eager EXTRA_ERROR partial cursor fails without pruning unseen t2.
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(fullColumns, listOf(partialRootRow)),
            readExtras = { CursorExtrasState(error = "provider timeout") },
        )

        // 4. Lazy EXTRA_ERROR set after reading partial rows fails without pruning t2.
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(fullColumns, listOf(partialRootRow)),
            readExtras = { current ->
                val error = if ((current as FakeDocumentCursor).rowsRead > 0) "partial read failed" else null
                CursorExtrasState(error = error)
            },
        )

        // 5. Unreadable cursor extras fails safely without pruning.
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(fullColumns, listOf(partialRootRow)),
            readExtras = { throw RuntimeException("bad parcelable extra") },
        )

        // 6. Missing COLUMN_MIME_TYPE column fails safely instead of skipping subdirectories and pruning t2.
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(
                columns = arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                ),
                rows = listOf(partialRootRow, subdirRow),
            ),
        )

        // 7. Null or blank COLUMN_MIME_TYPE on a directory row fails safely without skipping sub and pruning t2.
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(
                columns = fullColumns,
                rows = listOf(
                    partialRootRow,
                    subdirRow + (DocumentsContract.Document.COLUMN_MIME_TYPE to null),
                ),
            ),
        )
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(
                columns = fullColumns,
                rows = listOf(
                    partialRootRow,
                    subdirRow + (DocumentsContract.Document.COLUMN_MIME_TYPE to "   "),
                ),
            ),
        )

        // 8. Unreadable COLUMN_MIME_TYPE cell (throws) fails safely without skipping sub and pruning t2.
        assertRescanFailsWithoutPruning(
            cursor = FakeDocumentCursor(
                columns = fullColumns,
                rows = listOf(partialRootRow, subdirRow),
                cellError = { rowIndex, columnName ->
                    if (rowIndex == 1 && columnName == DocumentsContract.Document.COLUMN_MIME_TYPE) {
                        IllegalStateException("unreadable mime column")
                    } else {
                        null
                    }
                },
            ),
        )

        // 9. Clean complete cursors succeed, close every cursor, and clear failed state.
        val rootCursor = FakeDocumentCursor(fullColumns, listOf(partialRootRow, subdirRow))
        val subCursor = FakeDocumentCursor(fullColumns, listOf(subTrackRow))
        docs.listChildrenHook = { _, directoryId, maxRows ->
            val cursor = if (directoryId == "root") rootCursor else subCursor
            readChildDocumentsCursor(cursor, maxRows, readExtras = { CursorExtrasState() })
        }
        assertEquals(FolderResult.COMPLETED, manager.rescanFolder(folderId))
        assertTrue(rootCursor.isClosed)
        assertTrue(subCursor.isClosed)
        val recovered = store.localFolder(folderId)!!
        assertFalse(recovered.failed)
        assertFalse(recovered.revoked)
        assertEquals(setOf("t1", "t2"), store.entriesByFolder.getValue(folderId).keys)
    }

    @Test
    fun stopFolderReleasesGrantPreservesCopiesAndHandlesAlreadyRevokedGrant() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3AStop"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "Stop")
        docs.children[uri to "root"] = listOf(
            TreeDocument("t1", "keep.mp3", "audio/mpeg", 3L, 100L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(3, 4, 5)

        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
        )
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val folderId = store.folders.keys.single()
        val digest = store.entriesByFolder.getValue(folderId).getValue("t1").digest
        val privateCopy = File(dir, digest)
        assertTrue(privateCopy.isFile)
        val copyBytesBefore = privateCopy.readBytes()

        // Successful stop removes folder, releases grant, and preserves private copy.
        docs.openedDocuments.clear()
        assertEquals(FolderResult.COMPLETED, manager.stopFolder(folderId))
        assertNull(store.localFolder(folderId))
        assertFalse(docs.hasPersistedReadGrant(uri))
        assertTrue(privateCopy.isFile)
        assertTrue(privateCopy.readBytes().contentEquals(copyBytesBefore))
        assertTrue(docs.openedDocuments.isEmpty())
        assertEquals(FolderResult.FAILED, manager.stopFolder(folderId))
        assertEquals(FolderResult.FAILED, manager.stopFolder("   "))

        // Stopping a folder whose grant already disappeared succeeds without calling release.
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val secondId = store.folders.keys.single()
        docs.persistedGrants.remove(uri)
        docs.releaseCalls.clear()
        assertEquals(FolderResult.COMPLETED, manager.stopFolder(secondId))
        assertNull(store.localFolder(secondId))
        assertTrue(docs.releaseCalls.isEmpty())
        assertTrue(privateCopy.isFile)

        // Concurrent revocation race: release throws SecurityException because the grant disappeared
        // right before release, and the post-check confirms the grant is gone -> stop still succeeds.
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val thirdId = store.folders.keys.single()
        docs.releaseGrantHook = { target ->
            docs.persistedGrants.remove(target)
            throw SecurityException("already revoked concurrently")
        }
        assertEquals(FolderResult.COMPLETED, manager.stopFolder(thirdId))
        assertNull(store.localFolder(thirdId))
        assertFalse(docs.hasPersistedReadGrant(uri))
        assertTrue(privateCopy.isFile)
        docs.releaseGrantHook = null
    }

    @Test
    fun stopFolderHandlesGrantReleaseCheckAndStoreFailuresRecoverably() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3AStopRecover"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "StopRecover")
        docs.children[uri to "root"] = listOf(
            TreeDocument("t1", "keep.mp3", "audio/mpeg", 3L, 100L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(7, 8, 9)

        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = Mutex(),
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
        )
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val folderId = store.folders.keys.single()
        val digest = store.entriesByFolder.getValue(folderId).getValue("t1").digest
        val privateCopy = File(dir, digest)
        assertTrue(privateCopy.isFile)

        // 1. Actual release failure (throws while grant remains persisted) stays visible and retryable;
        // tracking row is NOT deleted, grant is NOT orphaned, and folder is NOT marked revoked.
        store.stopFolderCalls.clear()
        docs.releaseGrantError = SecurityException("release failed while grant still held")
        assertEquals(FolderResult.FAILED, manager.stopFolder(folderId))
        assertTrue(store.stopFolderCalls.isEmpty())
        assertNotNull(store.localFolder(folderId))
        assertFalse(store.localFolder(folderId)!!.revoked)
        assertTrue(docs.hasPersistedReadGrant(uri))
        assertEquals(setOf("t1"), store.entriesByFolder.getValue(folderId).keys)
        assertTrue(privateCopy.isFile)

        // 2. Runtime release failure while grant remains held also preserves tracking row.
        docs.releaseGrantError = RuntimeException("binder failure")
        assertEquals(FolderResult.FAILED, manager.stopFolder(folderId))
        assertTrue(store.stopFolderCalls.isEmpty())
        assertNotNull(store.localFolder(folderId))
        assertTrue(docs.hasPersistedReadGrant(uri))
        docs.releaseGrantError = null

        // 3. Silent non-release (no exception, grant still persisted) is caught by post-check.
        docs.releaseGrantHook = { /* intentionally leaves grant in persistedGrants */ }
        assertEquals(FolderResult.FAILED, manager.stopFolder(folderId))
        assertTrue(store.stopFolderCalls.isEmpty())
        assertNotNull(store.localFolder(folderId))
        assertTrue(docs.hasPersistedReadGrant(uri))
        docs.releaseGrantHook = null

        // 4. Grant check failure before release preserves tracking row without attempting release.
        docs.releaseCalls.clear()
        docs.hasGrantError = IllegalStateException("permission query failed")
        assertEquals(FolderResult.FAILED, manager.stopFolder(folderId))
        assertTrue(docs.releaseCalls.isEmpty())
        assertTrue(store.stopFolderCalls.isEmpty())
        assertNotNull(store.localFolder(folderId))
        docs.hasGrantError = null

        // 5. Grant check failure after release preserves tracking row so caller can retry cleanly.
        var checkAttempt = 0
        docs.hasGrantHook = { target ->
            checkAttempt += 1
            if (checkAttempt == 2) throw IllegalStateException("post-release check failed")
            target in docs.persistedGrants
        }
        assertEquals(FolderResult.FAILED, manager.stopFolder(folderId))
        assertTrue(store.stopFolderCalls.isEmpty())
        assertNotNull(store.localFolder(folderId))
        docs.hasGrantHook = null
        // Retry now sees grant already released and completes cleanly.
        assertEquals(FolderResult.COMPLETED, manager.stopFolder(folderId))
        assertNull(store.localFolder(folderId))
        assertFalse(docs.hasPersistedReadGrant(uri))
        assertTrue(privateCopy.isFile)

        // 6. Store exception AFTER grant release marks the still-tracked folder revoked without pruning,
        // preserves private copy, and retrying stopFolder succeeds without calling release again.
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val secondId = store.folders.keys.single()
        store.failStopFolder = IllegalStateException("db busy")
        assertEquals(FolderResult.FAILED, manager.stopFolder(secondId))
        assertFalse(docs.hasPersistedReadGrant(uri))
        val afterStoreError = store.localFolder(secondId)!!
        assertTrue(afterStoreError.revoked)
        assertFalse(afterStoreError.failed)
        assertEquals(setOf("t1"), store.entriesByFolder.getValue(secondId).keys)
        assertTrue(privateCopy.isFile)

        store.failStopFolder = null
        docs.releaseCalls.clear()
        assertEquals(FolderResult.COMPLETED, manager.stopFolder(secondId))
        assertNull(store.localFolder(secondId))
        assertTrue(docs.releaseCalls.isEmpty())
        assertTrue(privateCopy.isFile)

        // 7. store.stopFolder returning false after grant release also marks folder revoked and allows retry.
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val thirdId = store.folders.keys.single()
        store.stopReturnsFalse = true
        assertEquals(FolderResult.FAILED, manager.stopFolder(thirdId))
        assertFalse(docs.hasPersistedReadGrant(uri))
        val afterFalseStop = store.localFolder(thirdId)!!
        assertTrue(afterFalseStop.revoked)
        assertFalse(afterFalseStop.failed)
        assertEquals(setOf("t1"), store.entriesByFolder.getValue(thirdId).keys)
        assertTrue(privateCopy.isFile)

        store.stopReturnsFalse = false
        docs.releaseCalls.clear()
        assertEquals(FolderResult.COMPLETED, manager.stopFolder(thirdId))
        assertNull(store.localFolder(thirdId))
        assertTrue(docs.releaseCalls.isEmpty())
        assertTrue(privateCopy.isFile)

        // 8. Complete store failure (both stopFolder and beginFolderScan fail after release) fails cleanly
        // without crashing, preserves private copy, and recovers on retry.
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val fourthId = store.folders.keys.single()
        store.failStopFolder = IllegalStateException("db down")
        store.failBeginScan = IllegalStateException("db still down")
        assertEquals(FolderResult.FAILED, manager.stopFolder(fourthId))
        assertFalse(docs.hasPersistedReadGrant(uri))
        assertNotNull(store.localFolder(fourthId))
        assertTrue(privateCopy.isFile)

        store.failStopFolder = null
        store.failBeginScan = null
        assertEquals(FolderResult.COMPLETED, manager.stopFolder(fourthId))
        assertNull(store.localFolder(fourthId))
        assertTrue(privateCopy.isFile)
    }

    private fun slowStream(
        onReadStarted: CompletableDeferred<Unit>,
        closedFlag: AtomicBoolean? = null,
    ): InputStream = object : InputStream() {
        private val pace = CountDownLatch(1)
        override fun read(): Int {
            onReadStarted.complete(Unit)
            pace.await(1, TimeUnit.MILLISECONDS)
            return 42
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            onReadStarted.complete(Unit)
            pace.await(1, TimeUnit.MILLISECONDS)
            b[off] = 42
            return 1
        }

        override fun close() {
            closedFlag?.set(true)
            pace.countDown()
        }
    }

    @Test
    fun operationsSerializeThroughImportLockAndStopPreemptsActiveScanWithoutPruning() = withTempDir { dir ->
        val dispatcher = coroutineContext[ContinuationInterceptor] as CoroutineDispatcher
        val sharedLock = Mutex()
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3AConcurrent"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "Concurrent")
        docs.children[uri to "root"] = listOf(
            TreeDocument("t1", "a.mp3", "audio/mpeg", 3L, 100L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(1, 2, 3)

        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = sharedLock,
            ioDispatcher = dispatcher,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
        )
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val folderId = store.folders.keys.single()

        // Verify serialization against another caller holding shared app.importLock (e.g. pickAudio).
        val externalEntered = CompletableDeferred<Unit>()
        val releaseExternal = CompletableDeferred<Unit>()
        val externalHolding = AtomicBoolean(false)
        val overlapping = AtomicBoolean(false)
        docs.listChildrenHook = { _, _, _ ->
            if (externalHolding.get()) overlapping.set(true)
            null
        }
        val external = launch {
            sharedLock.withLock {
                externalHolding.set(true)
                externalEntered.complete(Unit)
                releaseExternal.await()
                externalHolding.set(false)
            }
        }
        externalEntered.await()

        val queuedScan = async(start = CoroutineStart.UNDISPATCHED) {
            manager.rescanFolder(folderId)
        }
        assertFalse(queuedScan.isCompleted)
        releaseExternal.complete(Unit)
        external.join()
        assertEquals(FolderResult.COMPLETED, queuedScan.await())
        assertFalse(overlapping.get())
        docs.listChildrenHook = null

        // Verify stopFolder preempts an in-flight rescan for the same folder without pruning.
        val bgManager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = sharedLock,
            ioDispatcher = Dispatchers.Default,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
        )
        val readStarted = CompletableDeferred<Unit>()
        val streamClosed = AtomicBoolean(false)
        val finishCountBefore = store.finishCalls.size
        docs.children[uri to "root"] = listOf(
            TreeDocument("t2", "slow.mp3", "audio/mpeg", null, null, isDirectory = false),
        )
        docs.openDocumentHook = { _, _ -> slowStream(readStarted, streamClosed) }

        val scanJob = async {
            bgManager.rescanFolder(folderId)
        }
        readStarted.await()
        val stopResult = bgManager.stopFolder(folderId)
        assertEquals(FolderResult.COMPLETED, stopResult)
        assertEquals(FolderResult.CANCELLED, scanJob.await())
        assertTrue(streamClosed.get())
        // Preempted scan must NOT have called finishFolderScan (no partial prune).
        assertEquals(finishCountBefore, store.finishCalls.size)
        assertFalse(docs.hasPersistedReadGrant(uri))
        assertTrue(dir.list()!!.none { it.endsWith(".part") })
    }

    @Test
    fun externalCancellationAndTeardownCancelActiveScanWithoutPruning() = withTempDir { dir ->
        val store = FakeFolderStore(dir)
        val docs = FakeDocumentTreeAccess()
        val uri = "content://provider/tree/primary%3ACancel"
        docs.validUris.add(uri)
        docs.roots[uri] = TreeRoot("root", "Cancel")
        docs.children[uri to "root"] = listOf(
            TreeDocument("t1", "ok.mp3", "audio/mpeg", 3L, 100L, isDirectory = false),
        )
        docs.payloads[uri to "t1"] = byteArrayOf(1, 2, 3)

        val sharedLock = Mutex()
        val manager = FolderImportManager(
            store = store,
            documents = docs,
            importLock = sharedLock,
            ioDispatcher = Dispatchers.Default,
            inspectAudio = { _, fallback -> sampleTags.copy(title = fallback) },
        )
        assertEquals(FolderResult.COMPLETED, manager.trackAndScan(uri))
        val folderId = store.folders.keys.single()

        // 1. Direct external coroutine cancellation propagates CancellationException and does not prune.
        val readStarted1 = CompletableDeferred<Unit>()
        docs.children[uri to "root"] = listOf(
            TreeDocument("t2", "slow.mp3", "audio/mpeg", null, null, isDirectory = false),
        )
        docs.openDocumentHook = { _, _ -> slowStream(readStarted1) }
        val finishBefore1 = store.finishCalls.size
        val externalJob = async { manager.rescanFolder(folderId) }
        readStarted1.await()
        externalJob.cancel()
        val thrown = runCatching { externalJob.await() }.exceptionOrNull()
        assertNotNull(thrown)
        assertTrue(thrown is CancellationException)
        assertEquals(finishBefore1, store.finishCalls.size)
        assertEquals(setOf("t1"), store.entriesByFolder.getValue(folderId).keys)

        // 2. Stopping a different (unknown) folder does not cancel an active scan of folderId.
        val readStartedOther = CompletableDeferred<Unit>()
        val allowFinishOther = CountDownLatch(1)
        docs.openDocumentHook = { _, _ ->
            object : InputStream() {
                private var done = false
                override fun read(): Int {
                    readStartedOther.complete(Unit)
                    allowFinishOther.await(4, TimeUnit.SECONDS)
                    if (done) return -1
                    done = true
                    return 7
                }

                override fun read(b: ByteArray, off: Int, len: Int): Int {
                    readStartedOther.complete(Unit)
                    allowFinishOther.await(4, TimeUnit.SECONDS)
                    if (done) return -1
                    done = true
                    b[off] = 7
                    return 1
                }
            }
        }
        val activeScan = async { manager.rescanFolder(folderId) }
        readStartedOther.await()
        val stopOther = async { manager.stopFolder("unrelated-folder") }
        allowFinishOther.countDown()
        assertEquals(FolderResult.COMPLETED, activeScan.await())
        assertEquals(FolderResult.FAILED, stopOther.await())

        // 3. Engine teardown (cancelActive) returns FolderResult.CANCELLED and releases importLock.
        val readStarted2 = CompletableDeferred<Unit>()
        docs.openDocumentHook = { _, _ -> slowStream(readStarted2) }
        val finishBefore2 = store.finishCalls.size
        val teardownScan = async { manager.rescanFolder(folderId) }
        readStarted2.await()
        manager.cancelActive()
        assertEquals(FolderResult.CANCELLED, teardownScan.await())
        assertEquals(finishBefore2, store.finishCalls.size)
        assertEquals(setOf("t2"), store.entriesByFolder.getValue(folderId).keys)
        // Lock was released cleanly.
        assertTrue(sharedLock.tryLock())
        sharedLock.unlock()
    }
}
