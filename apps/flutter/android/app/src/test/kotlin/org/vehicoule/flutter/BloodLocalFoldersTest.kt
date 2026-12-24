package org.vehicoule.flutter

import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.security.MessageDigest
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

/**
 * JVM unit tests for [BloodLocalFoldersStore] and [copyBloodLocalFolderAudio].
 * Temp dirs + fake [DocumentTreeAccess] + fake inspector + fake clock; no
 * device, no Android framework classes, no network, no real user files.
 */
class BloodLocalFoldersTest {

    private lateinit var root: File
    private lateinit var docs: FakeDocumentTreeAccess
    private lateinit var events: MutableList<Map<String, Any?>>
    private val stores = mutableListOf<BloodLocalFoldersStore>()

    @Volatile
    private var clockMs: Long = 0L

    @Before
    fun setUp() {
        root = Files.createTempDirectory("blood-local-folders-test").toFile()
        docs = FakeDocumentTreeAccess()
        events = Collections.synchronizedList(ArrayList())
        stores.clear()
        clockMs = 1_000_000L
    }

    @After
    fun tearDown() {
        runBlocking {
            for (store in stores) {
                store.close()
                store.joinWorkers()
            }
        }
        root.deleteRecursively()
    }

    // -- Fakes -------------------------------------------------------------------

    private class FakeDocumentTreeAccess : DocumentTreeAccess {
        val validUris = LinkedHashSet<String>()
        val persistedGrants = LinkedHashSet<String>()
        val roots = LinkedHashMap<String, TreeRoot>()
        val children = LinkedHashMap<Pair<String, String>, List<TreeDocument>>()
        val payloads = LinkedHashMap<Pair<String, String>, ByteArray>()

        val takeCalls = Collections.synchronizedList(ArrayList<String>())
        val releaseCalls = Collections.synchronizedList(ArrayList<String>())
        val openedDocuments = Collections.synchronizedList(ArrayList<String>())

        var takeGrantError: Exception? = null
        var persistGrantSucceeds = true
        var hasGrantError: Exception? = null
        var releaseGrantError: Exception? = null
        var inspectRootError: Exception? = null
        var listChildrenHook: ((String, String, Int) -> List<TreeDocument>?)? = null
        var openDocumentHook: ((String, String) -> InputStream?)? = null

        override fun isValidTreeUri(uri: String): Boolean = uri in validUris

        override fun hasPersistedReadGrant(uri: String): Boolean {
            hasGrantError?.let { throw it }
            return uri in persistedGrants
        }

        override fun takePersistableReadGrant(uri: String) {
            takeCalls.add(uri)
            takeGrantError?.let { throw it }
            if (persistGrantSucceeds) persistedGrants.add(uri)
        }

        override fun releasePersistableReadGrant(uri: String) {
            releaseCalls.add(uri)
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

    /** Blocks the first read until released or interrupted; then EOF. */
    private class BlockingInputStream(
        private val started: CountDownLatch,
        private val release: CountDownLatch,
    ) : InputStream() {
        private var blocked = false

        override fun read(): Int {
            block()
            return -1
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            block()
            return -1
        }

        private fun block() {
            if (blocked) return
            blocked = true
            started.countDown()
            // Lets the raw InterruptedException propagate: runInterruptible
            // converts exactly that type to CancellationException.
            release.await(5, TimeUnit.SECONDS)
        }
    }

    // -- Helpers -------------------------------------------------------------------

    private fun newStore(
        bounds: FolderBounds = FolderBounds(maxFileBytes = BLOOD_LOCAL_AUDIO_MAX_BYTES),
        inspect: (File, String) -> BloodLocalAudioMetadata? = { _, fallback ->
            BloodLocalAudioMetadata(fallback, "Artist", "Album", 1_000L)
        },
    ): BloodLocalFoldersStore {
        val store = BloodLocalFoldersStore(
            supportDir = root,
            documents = docs,
            emitEvent = { event -> events += event },
            inspect = inspect,
            bounds = bounds,
            nowMs = { clockMs },
        )
        stores += store
        return store
    }

    private fun eventSnapshot(): List<Map<String, Any?>> = synchronized(events) { events.toList() }

    private fun awaitEvent(
        timeoutMs: Long = 20_000,
        predicate: (Map<String, Any?>) -> Boolean,
    ): Map<String, Any?> {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            val found = eventSnapshot().firstOrNull(predicate)
            if (found != null) return found
            Thread.sleep(10)
        }
        fail("timed out waiting for event; saw: ${eventSnapshot()}")
        @Suppress("UNREACHABLE_CODE")
        return emptyMap()
    }

    private suspend fun awaitTerminal(store: BloodLocalFoldersStore, scanId: String): Map<String, Any?> {
        val terminal = awaitEvent { it["event"] == "scanComplete" && it["scanId"] == scanId }
        store.joinWorkers()
        return terminal
    }

    private fun assertSuccess(result: BloodLocalFoldersCallResult): Map<String, Any?> {
        assertTrue("expected Success but was $result", result is BloodLocalFoldersCallResult.Success)
        return (result as BloodLocalFoldersCallResult.Success).value
    }

    private fun assertError(
        result: BloodLocalFoldersCallResult,
        code: String,
        message: String? = null,
    ) {
        assertTrue("expected Error($code) but was $result", result is BloodLocalFoldersCallResult.Error)
        val error = result as BloodLocalFoldersCallResult.Error
        assertEquals(code, error.code)
        if (message != null) assertEquals(message, error.message)
    }

    private fun assertNoForbiddenKeys(value: Any?) {
        val forbidden = setOf("uri", "path", "url", "bookmark")
        when (value) {
            is Map<*, *> -> {
                for ((key, item) in value) {
                    assertFalse("forbidden key: $key", key in forbidden)
                    assertNoForbiddenKeys(item)
                }
            }
            is List<*> -> value.forEach { assertNoForbiddenKeys(it) }
        }
    }

    private fun sha256Hex(bytes: ByteArray): String =
        bloodLocalAudioHex(MessageDigest.getInstance("SHA-256").digest(bytes))

    private fun incomingDir(): File = File(File(root, "offline-v1"), "incoming")
    private fun grantsFile(): File = File(File(File(root, "offline-v1"), "folders"), "grants.json")

    private fun addTree(uri: String, rootId: String = "root", title: String = "Music") {
        docs.validUris += uri
        docs.roots[uri] = TreeRoot(rootId, title)
    }

    private fun addChild(uri: String, dirId: String, doc: TreeDocument) {
        val key = uri to dirId
        docs.children[key] = (docs.children[key] ?: emptyList()) + doc
    }

    private fun addPayload(uri: String, docId: String, bytes: ByteArray) {
        docs.payloads[uri to docId] = bytes
    }

    private fun audioDoc(
        id: String,
        name: String,
        size: Long? = null,
        mime: String? = "audio/mpeg",
        virtual: Boolean = false,
    ): TreeDocument = TreeDocument(id, name, mime, size, 1_000L, isDirectory = false, isVirtual = virtual)

    private fun dirDoc(id: String, name: String): TreeDocument =
        TreeDocument(id, name, "vnd.android.document/directory", null, null, isDirectory = true)

    private suspend fun pick(store: BloodLocalFoldersStore, folderId: String, treeUri: String) =
        store.completePickFolder(mapOf("folderId" to folderId), treeUri)

    private fun scanArgs(folderId: String, scanId: String): Map<String, String> =
        mapOf("folderId" to folderId, "scanId" to scanId)

    /** Installs a hook whose first open of [docId] blocks; later opens serve [payload]. */
    private fun blockFirstOpen(
        docId: String,
        payload: ByteArray,
        uri: String,
    ): Pair<CountDownLatch, CountDownLatch> {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val openCount = AtomicInteger(0)
        addPayload(uri, docId, payload)
        docs.openDocumentHook = { _, id ->
            if (id == docId && openCount.getAndIncrement() == 0) {
                BlockingInputStream(started, release)
            } else {
                null
            }
        }
        return started to release
    }

    // -- Grant picking ---------------------------------------------------------------

    @Test
    fun pickFolderPersistsGrantAtomicallyAndRepliesWithoutForbiddenKeys() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/primary%3AMusic"
        addTree(uri, title = "Music")
        val reply = assertSuccess(pick(store, "42", uri))
        assertEquals(
            mapOf("folderId" to "42", "title" to "Music", "state" to "granted"),
            reply,
        )
        assertEquals(listOf(uri), docs.takeCalls)
        assertTrue(uri in docs.persistedGrants)
        assertTrue(grantsFile().isFile)
        assertFalse(File(grantsFile().parentFile, "grants.json.tmp").exists())
        assertTrue(grantsFile().readText().contains("\"42\""))
        assertNoForbiddenKeys(reply)
        assertFalse(reply.toString().contains(uri))
        assertFalse(reply.toString().contains(root.absolutePath))
    }

    @Test
    fun pickFolderDuplicateTreeReturnsExistingFolderIdRegranted() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/primary%3AMusic"
        addTree(uri)
        assertEquals("granted", assertSuccess(pick(store, "1", uri))["state"])
        val second = assertSuccess(pick(store, "2", uri))
        assertEquals(
            mapOf("folderId" to "1", "title" to "Music", "state" to "regranted"),
            second,
        )
        // Grant refreshed on the repeat pick; mapping unchanged.
        assertEquals(2, docs.takeCalls.size)
        val rows = assertSuccess(store.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(1, rows.size)
        assertEquals("1", rows[0]["folderId"])
        assertEquals(true, rows[0]["grantValid"])
        // Same folderId re-pick of the same tree replies "granted" per spec.
        val third = assertSuccess(pick(store, "1", uri))
        assertEquals("1", third["folderId"])
        assertEquals("granted", third["state"])
    }

    @Test
    fun pickFolderRefusesFolderIdConflictAndInvalidInput() = runBlocking {
        val store = newStore()
        val uriA = "content://media/tree/a"
        val uriB = "content://media/tree/b"
        addTree(uriA)
        addTree(uriB)
        assertSuccess(pick(store, "1", uriA))
        assertError(pick(store, "1", uriB), BloodLocalFoldersErrors.FAILED, "folder_conflict")
        // The original mapping survives the refused conflict.
        val rows = assertSuccess(store.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(1, rows.size)
        assertEquals("1", rows[0]["folderId"])
        assertError(
            store.completePickFolder(null, uriA),
            BloodLocalFoldersErrors.INVALID_ARGS,
        )
        assertError(
            store.completePickFolder(mapOf("folderId" to "01"), uriA),
            BloodLocalFoldersErrors.INVALID_ARGS,
        )
        assertError(
            store.completePickFolder(mapOf("folderId" to 1L), uriA),
            BloodLocalFoldersErrors.INVALID_ARGS,
        )
        assertError(
            pick(store, "7", "content://media/tree/not-registered"),
            BloodLocalFoldersErrors.FAILED,
        )
    }

    @Test
    fun pickFolderMapsGrantFailuresToRevokedAndCleansUpNewGrants() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/primary%3AMusic"
        addTree(uri)

        docs.takeGrantError = SecurityException("denied")
        assertError(pick(store, "1", uri), BloodLocalFoldersErrors.REVOKED)
        docs.takeGrantError = null

        // Grant that does not stick after take -> revoked, and the newly taken
        // grant is released again so it is never orphaned.
        docs.persistGrantSucceeds = false
        assertError(pick(store, "2", uri), BloodLocalFoldersErrors.REVOKED)
        assertEquals(listOf(uri), docs.releaseCalls)
        docs.persistGrantSucceeds = true
        docs.releaseCalls.clear()

        docs.inspectRootError = SecurityException("revoked")
        assertError(pick(store, "3", uri), BloodLocalFoldersErrors.REVOKED)
        docs.inspectRootError = IOException("provider broke")
        assertError(pick(store, "4", uri), BloodLocalFoldersErrors.FAILED)
        docs.inspectRootError = null

        // Nothing was recorded for the failed picks.
        val rows = assertSuccess(store.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(0, rows.size)
    }

    @Test
    fun grantMapSurvivesRestartAndLoadsFromDisk() = runBlocking {
        val uri = "content://media/tree/primary%3AMusic"
        addTree(uri)
        addChild(uri, "root", audioDoc("a1", "song.mp3", size = 3))
        addPayload(uri, "a1", "abc".toByteArray())
        val first = newStore()
        assertSuccess(pick(first, "11", uri))

        val restarted = newStore()
        val rows = assertSuccess(restarted.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(1, rows.size)
        assertEquals("11", rows[0]["folderId"])
        assertEquals(true, rows[0]["grantValid"])

        val scan = assertSuccess(restarted.scanFolder(scanArgs("11", "5")))
        assertEquals("scanning", scan["state"])
        val terminal = awaitTerminal(restarted, "5")
        assertEquals("completed", terminal["state"])
        assertEquals("1", terminal["imported"])
    }

    // -- Scan staging ------------------------------------------------------------------

    @Test
    fun scanStagesAudioCandidatesAndSkipsOutOfPolicyDocuments() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/primary%3AMusic"
        addTree(uri)
        val payloads = mapOf(
            "a1" to "abc".toByteArray(),
            "a2" to "defg".toByteArray(),
            "o1" to "klmno".toByteArray(),
            "a3" to "hij".toByteArray(),
            "a4" to "zzz".toByteArray(),
        )
        addChild(uri, "root", audioDoc("a1", "song1.mp3", size = 3, mime = "audio/mpeg"))
        addChild(uri, "root", audioDoc("a2", "song2.flac", size = 4, mime = "audio/x-flac"))
        addChild(uri, "root", TreeDocument("n1", "notes.txt", "text/plain", 5L, null, false))
        addChild(uri, "root", audioDoc("v1", "virt.mp3", virtual = true))
        addChild(uri, "root", audioDoc("h1", ".hidden.mp3"))
        addChild(uri, "root", audioDoc("big1", "big.mp3", size = 300L * 1024 * 1024))
        addChild(uri, "root", TreeDocument("n2", "clip.mp4", "video/mp4", 10L, null, false))
        addChild(uri, "root", audioDoc("o1", "song5.mp3", mime = "application/octet-stream"))
        addChild(uri, "root", dirDoc("d1", "sub"))
        addChild(uri, "root", dirDoc("dh", ".secret"))
        addChild(uri, "d1", audioDoc("a3", "song3.ogg", mime = "application/ogg"))
        addChild(uri, "dh", audioDoc("a4", "hidden.mp3"))
        for ((id, bytes) in payloads) addPayload(uri, id, bytes)

        assertSuccess(pick(store, "7", uri))
        val scan = assertSuccess(store.scanFolder(scanArgs("7", "100")))
        assertEquals(
            mapOf("folderId" to "7", "scanId" to "100", "state" to "scanning"),
            scan,
        )
        val terminal = awaitTerminal(store, "100")
        assertEquals("completed", terminal["state"])
        assertEquals("7", terminal["folderId"])
        // Candidates: a1, a2, big1 (oversize), o1, a3. Non-audio, virtual,
        // hidden files and hidden directories are not candidates at all.
        assertEquals("5", terminal["seen"])
        assertEquals("4", terminal["imported"])
        assertEquals("1", terminal["skipped"])
        assertNoForbiddenKeys(terminal)

        val snapshot = eventSnapshot()
        val staged = snapshot.filter { it["event"] == "fileStaged" }
        assertEquals(4, staged.size)
        // BFS order: root files in listing order, then the subdirectory.
        assertEquals(listOf("a1", "a2", "o1", "a3"), staged.map { docIdFor(it, payloads) })
        for (event in staged) {
            assertEquals("7", event["folderId"])
            assertEquals("100", event["scanId"])
            assertTrue((event["fileName"] as String).endsWith(".part"))
            assertEquals("1000", event["durationMs"])
            assertEquals("Artist", event["artist"])
            assertEquals("Album", event["album"])
            assertNoForbiddenKeys(event)
            assertFalse(event.toString().contains(uri))
        }
        // Metadata: title falls back to the display name; digest and size are
        // measured natively from the copied bytes.
        val byDoc = staged.associateBy { docIdFor(it, payloads) }
        assertEquals("song1.mp3", byDoc.getValue("a1")["title"])
        assertEquals(sha256Hex(payloads.getValue("a1")), byDoc.getValue("a1")["sha256"])
        assertEquals("3", byDoc.getValue("a1")["size"])
        assertEquals(sha256Hex(payloads.getValue("a3")), byDoc.getValue("a3")["sha256"])

        // Staged files exist in offline-v1/incoming with the exact bytes.
        for (event in staged) {
            val staged = File(incomingDir(), event["fileName"] as String)
            assertTrue(staged.isFile)
            val docId = docIdFor(event, payloads)
            assertTrue(staged.readBytes().contentEquals(payloads.getValue(docId)))
        }
        // Out-of-policy documents were never opened.
        for (skipped in listOf("v1", "h1", "big1", "n1", "n2", "a4")) {
            assertFalse("opened $skipped", docs.openedDocuments.contains(skipped))
        }
        // Event order: every fileStaged precedes the terminal scanComplete.
        val terminalIndex = snapshot.indexOf(terminal)
        assertTrue(staged.all { snapshot.indexOf(it) < terminalIndex })
        // Frozen clock and < 1 MiB: no progress events.
        assertEquals(0, snapshot.count { it["event"] == "scanProgress" })
    }

    /** Maps a fileStaged event back to its document id via the staged bytes. */
    private fun docIdFor(event: Map<String, Any?>, payloads: Map<String, ByteArray>): String {
        val file = File(incomingDir(), event["fileName"] as String)
        val bytes = file.readBytes()
        return payloads.entries.first { it.value.contentEquals(bytes) }.key
    }

    @Test
    fun scanRespectsDepthDirectoryAndEntryBounds() = runBlocking {
        // Depth: root -> d1 (depth 1 allowed) -> d2 (depth 2 exceeds maxDepth 1).
        run {
            val uri = "content://media/tree/bounded-depth"
            addTree(uri)
            val store = newStore(
                bounds = FolderBounds(maxDepth = 1, maxDirectories = 100, maxEntries = 1000, maxFileBytes = 1024),
            )
            addChild(uri, "root", dirDoc("d1", "sub"))
            addChild(uri, "d1", dirDoc("d2", "deeper"))
            assertSuccess(pick(store, "1", uri))
            assertSuccess(store.scanFolder(scanArgs("1", "10")))
            assertEquals("failed", awaitTerminal(store, "10")["state"])
        }

        // Directories: more distinct directories than maxDirectories.
        run {
            val uri = "content://media/tree/bounded-dirs"
            addTree(uri)
            val store = newStore(
                bounds = FolderBounds(maxDepth = 32, maxDirectories = 2, maxEntries = 1000, maxFileBytes = 1024),
            )
            addChild(uri, "root", dirDoc("d1", "a"))
            addChild(uri, "root", dirDoc("d2", "b"))
            addChild(uri, "root", dirDoc("d3", "c"))
            assertSuccess(pick(store, "2", uri))
            assertSuccess(store.scanFolder(scanArgs("2", "20")))
            assertEquals("failed", awaitTerminal(store, "20")["state"])
        }

        // Entries: more children listed than maxEntries allows.
        run {
            val uri = "content://media/tree/bounded-entries"
            addTree(uri)
            val store = newStore(
                bounds = FolderBounds(maxDepth = 32, maxDirectories = 100, maxEntries = 3, maxFileBytes = 1024),
            )
            for (index in 1..4) {
                addChild(uri, "root", audioDoc("f$index", "song$index.mp3", size = 1))
                addPayload(uri, "f$index", byteArrayOf(1))
            }
            assertSuccess(pick(store, "3", uri))
            assertSuccess(store.scanFolder(scanArgs("3", "30")))
            assertEquals("failed", awaitTerminal(store, "30")["state"])
        }
    }

    @Test
    fun scanSkipsOversizeStreamsAndInvalidAudioWithoutFailing() = runBlocking {
        // Oversize discovered mid-stream (provider size unknown).
        run {
            val uri = "content://media/tree/skip-stream"
            addTree(uri)
            val store = newStore(
                bounds = FolderBounds(maxDepth = 32, maxDirectories = 100, maxEntries = 1000, maxFileBytes = 4),
            )
            addChild(uri, "root", audioDoc("a1", "song.mp3", size = null))
            addPayload(uri, "a1", ByteArray(10) { 1 })
            assertSuccess(pick(store, "1", uri))
            assertSuccess(store.scanFolder(scanArgs("1", "10")))
            val terminal = awaitTerminal(store, "10")
            assertEquals("completed", terminal["state"])
            assertEquals("1", terminal["seen"])
            assertEquals("0", terminal["imported"])
            assertEquals("1", terminal["skipped"])
            assertEquals(0, incomingDir().list()?.size ?: 0)
        }

        // Inspector rejections: null metadata, non-positive duration, empty file.
        run {
            val uri = "content://media/tree/skip-invalid"
            addTree(uri)
            val store = newStore(
                inspect = { file, fallback ->
                    when (file.readBytes().decodeToString()) {
                        "null" -> null
                        "zero" -> BloodLocalAudioMetadata(fallback, "", "", 0L)
                        else -> BloodLocalAudioMetadata(fallback, "", "", 1_000L)
                    }
                },
            )
            addChild(uri, "root", audioDoc("a1", "null.mp3", size = 4))
            addChild(uri, "root", audioDoc("a2", "zero.mp3", size = 4))
            addChild(uri, "root", audioDoc("a3", "empty.mp3", size = 0))
            addPayload(uri, "a1", "null".toByteArray())
            addPayload(uri, "a2", "zero".toByteArray())
            addPayload(uri, "a3", ByteArray(0))
            assertSuccess(pick(store, "2", uri))
            assertSuccess(store.scanFolder(scanArgs("2", "20")))
            val terminal = awaitTerminal(store, "20")
            assertEquals("completed", terminal["state"])
            assertEquals("3", terminal["seen"])
            assertEquals("0", terminal["imported"])
            assertEquals("3", terminal["skipped"])
            assertEquals(0, incomingDir().list()?.size ?: 0)
        }
    }

    @Test
    fun scanProgressIsThrottledByTimeAndByBytes() = runBlocking {
        // Time trigger: the inspector advances the fake clock 600 ms per file.
        run {
            val uri = "content://media/tree/progress-time"
            addTree(uri)
            val store = newStore(
                inspect = { _, fallback ->
                    clockMs += 600L
                    BloodLocalAudioMetadata(fallback, "", "", 1_000L)
                },
            )
            for (index in 1..3) {
                addChild(uri, "root", audioDoc("t$index", "song$index.mp3", size = 4))
                addPayload(uri, "t$index", "abc$index".toByteArray())
            }
            assertSuccess(pick(store, "1", uri))
            assertSuccess(store.scanFolder(scanArgs("1", "10")))
            val terminal = awaitTerminal(store, "10")
            assertEquals("completed", terminal["state"])
            val snapshot = eventSnapshot()
            val kinds = snapshot.map { it["event"] }
            assertEquals(
                listOf(
                    "fileStaged", "scanProgress",
                    "fileStaged", "scanProgress",
                    "fileStaged", "scanProgress",
                    "scanComplete",
                ),
                kinds,
            )
            val progress = snapshot.filter { it["event"] == "scanProgress" }
            assertEquals("3", progress.last()["imported"])
            assertEquals("12", progress.last()["bytes"])
            assertNoForbiddenKeys(progress)
        }
        events.clear()
        clockMs = 1_000_000L

        // Byte trigger: frozen clock, 1.5 MiB per file crosses the 1 MiB delta.
        run {
            val uri = "content://media/tree/progress-bytes"
            addTree(uri)
            val store = newStore()
            val big = ByteArray(1_500_000) { 7 }
            for (index in 1..2) {
                addChild(uri, "root", audioDoc("b$index", "big$index.mp3", size = big.size.toLong()))
                addPayload(uri, "b$index", big)
            }
            assertSuccess(pick(store, "2", uri))
            assertSuccess(store.scanFolder(scanArgs("2", "20")))
            val terminal = awaitTerminal(store, "20")
            assertEquals("completed", terminal["state"])
            val progress = eventSnapshot().filter { it["event"] == "scanProgress" }
            assertEquals(2, progress.size)
            assertEquals("1500000", progress[0]["bytes"])
            assertEquals("3000000", progress[1]["bytes"])
        }
    }

    // -- Fencing: preemption, cancel, close ----------------------------------------------

    @Test
    fun newScanPreemptsOlderSilentlyAndDeletesInFlightPart() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/preempt"
        addTree(uri)
        addChild(uri, "root", audioDoc("a1", "song.mp3", size = 9))
        val (started, release) = blockFirstOpen("a1", "payload-1".toByteArray(), uri)
        assertSuccess(pick(store, "5", uri))

        assertEquals("scanning", assertSuccess(store.scanFolder(scanArgs("5", "100")))["state"])
        assertTrue(started.await(5, TimeUnit.SECONDS))
        val partsBefore = incomingDir().list()?.toList() ?: emptyList()
        assertEquals(1, partsBefore.size)

        // A new scan on the same folder preempts the older one.
        assertEquals("scanning", assertSuccess(store.scanFolder(scanArgs("5", "200")))["state"])
        // The stale scan's in-flight partial is deleted synchronously.
        for (part in partsBefore) {
            assertFalse(File(incomingDir(), part).exists())
        }
        release.countDown()

        val terminal = awaitTerminal(store, "200")
        assertEquals("completed", terminal["state"])
        assertEquals("1", terminal["imported"])
        store.joinWorkers()
        Thread.sleep(150)
        val snapshot = eventSnapshot()
        // The stale scanId emitted nothing at all.
        assertEquals(0, snapshot.count { it["scanId"] == "100" })
        assertEquals(1, snapshot.count { it["event"] == "scanComplete" })
        assertEquals(1, snapshot.count { it["event"] == "fileStaged" && it["scanId"] == "200" })
    }

    @Test
    fun cancelScanDeletesPartialEmitsTerminalCancelledOnceAndIsIdempotent() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/cancel"
        addTree(uri)
        addChild(uri, "root", audioDoc("a1", "song.mp3", size = 9))
        val (started, release) = blockFirstOpen("a1", "payload-1".toByteArray(), uri)
        assertSuccess(pick(store, "5", uri))
        assertSuccess(store.scanFolder(scanArgs("5", "100")))
        assertTrue(started.await(5, TimeUnit.SECONDS))
        assertEquals(1, incomingDir().list()?.size ?: 0)

        val reply = assertSuccess(store.cancelScan(scanArgs("5", "100")))
        assertEquals(
            mapOf("folderId" to "5", "scanId" to "100", "state" to "cancelled"),
            reply,
        )
        // In-flight partial deleted synchronously.
        assertEquals(0, incomingDir().list()?.size ?: 0)
        release.countDown()

        val terminal = awaitTerminal(store, "100")
        assertEquals("cancelled", terminal["state"])
        assertEquals("1", terminal["seen"])
        assertEquals("0", terminal["imported"])
        store.joinWorkers()
        Thread.sleep(150)
        assertEquals(
            1,
            eventSnapshot().count { it["event"] == "scanComplete" && it["scanId"] == "100" },
        )

        // Idempotent: repeat and unknown cancels reply cancelled, emit nothing.
        assertEquals("cancelled", assertSuccess(store.cancelScan(scanArgs("5", "100")))["state"])
        assertEquals("cancelled", assertSuccess(store.cancelScan(scanArgs("5", "999")))["state"])
        assertEquals("cancelled", assertSuccess(store.cancelScan(scanArgs("77", "100")))["state"])
        Thread.sleep(150)
        assertEquals(
            1,
            eventSnapshot().count { it["event"] == "scanComplete" && it["scanId"] == "100" },
        )
    }

    @Test
    fun closePreemptsScansSilentlyAndRefusesNewWork() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/close"
        addTree(uri)
        addChild(uri, "root", audioDoc("a1", "song.mp3", size = 9))
        val (started, release) = blockFirstOpen("a1", "payload-1".toByteArray(), uri)
        assertSuccess(pick(store, "5", uri))
        assertSuccess(store.scanFolder(scanArgs("5", "100")))
        assertTrue(started.await(5, TimeUnit.SECONDS))
        assertEquals(1, incomingDir().list()?.size ?: 0)

        store.close()
        assertEquals(0, incomingDir().list()?.size ?: 0)
        release.countDown()
        store.joinWorkers()
        Thread.sleep(150)
        assertEquals(0, eventSnapshot().count { it["scanId"] == "100" })

        assertError(store.scanFolder(scanArgs("5", "200")), BloodLocalFoldersErrors.FAILED)
        assertError(pick(store, "6", uri), BloodLocalFoldersErrors.FAILED)
        assertEquals(0, eventSnapshot().size)
    }

    // -- Revocation ----------------------------------------------------------------------

    @Test
    fun scanWithMissingOrRevokedGrantEmitsTerminalRevoked() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/revoked"
        addTree(uri)
        addChild(uri, "root", audioDoc("a1", "song.mp3", size = 3))
        addPayload(uri, "a1", "abc".toByteArray())

        // Unknown folder: no grant entry at all.
        val missing = assertSuccess(store.scanFolder(scanArgs("42", "1")))
        assertEquals("revoked", missing["state"])
        val terminalMissing = awaitEvent { it["event"] == "scanComplete" && it["scanId"] == "1" }
        assertEquals("revoked", terminalMissing["state"])
        assertEquals("42", terminalMissing["folderId"])
        assertEquals("0", terminalMissing["seen"])

        // Grant entry exists but the persisted permission is gone.
        assertSuccess(pick(store, "7", uri))
        docs.persistedGrants.remove(uri)
        val revoked = assertSuccess(store.scanFolder(scanArgs("7", "2")))
        assertEquals("revoked", revoked["state"])
        val terminalRevoked = awaitEvent { it["event"] == "scanComplete" && it["scanId"] == "2" }
        assertEquals("revoked", terminalRevoked["state"])

        // Grant lost mid-scan: provider starts throwing SecurityException.
        docs.persistedGrants.add(uri)
        val calls = AtomicInteger(0)
        addChild(uri, "root", dirDoc("d1", "sub"))
        docs.listChildrenHook = { _, _, _ ->
            if (calls.getAndIncrement() >= 1) throw SecurityException("revoked") else null
        }
        assertSuccess(store.scanFolder(scanArgs("7", "3")))
        val terminalMid = awaitTerminal(store, "3")
        assertEquals("revoked", terminalMid["state"])
        // The root file was staged before the revocation was discovered.
        assertEquals("1", terminalMid["imported"])
        assertEquals(1, eventSnapshot().count { it["event"] == "fileStaged" && it["scanId"] == "3" })
    }

    // -- Stop and list ---------------------------------------------------------------------

    @Test
    fun stopFolderReleasesGrantRemovesEntryPreemptsScanAndKeepsPublishedCopies() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/stop"
        addTree(uri)
        addChild(uri, "root", audioDoc("a1", "song.mp3", size = 9))
        val (started, release) = blockFirstOpen("a1", "payload-1".toByteArray(), uri)
        assertSuccess(pick(store, "9", uri))
        assertSuccess(store.scanFolder(scanArgs("9", "100")))
        assertTrue(started.await(5, TimeUnit.SECONDS))

        // A published copy must survive stopFolder.
        val filesDir = File(File(root, "offline-v1"), "files").apply { mkdirs() }
        val published = File(filesDir, "77.bin").apply { writeBytes(byteArrayOf(1, 2, 3)) }

        val reply = assertSuccess(store.stopFolder(mapOf("folderId" to "9")))
        assertEquals(mapOf("folderId" to "9", "state" to "stopped"), reply)
        assertEquals(listOf(uri), docs.releaseCalls)
        assertFalse(uri in docs.persistedGrants)
        assertTrue(published.isFile)
        assertEquals(0, incomingDir().list()?.size ?: 0)
        release.countDown()
        store.joinWorkers()
        Thread.sleep(150)
        // The preempted scan emitted nothing.
        assertEquals(0, eventSnapshot().count { it["scanId"] == "100" })

        val rows = assertSuccess(store.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(0, rows.size)
        assertFalse(grantsFile().readText().contains("\"9\""))

        // Idempotent for known and unknown folderIds.
        assertEquals("stopped", assertSuccess(store.stopFolder(mapOf("folderId" to "9")))["state"])
        assertEquals("stopped", assertSuccess(store.stopFolder(mapOf("folderId" to "123")))["state"])
        assertNoForbiddenKeys(reply)
    }

    @Test
    fun stopFolderKeepsEntryAndFailsWhenGrantReleaseFails() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/stopfail"
        addTree(uri)
        assertSuccess(pick(store, "9", uri))
        docs.releaseGrantError = IOException("cannot release")
        assertError(
            store.stopFolder(mapOf("folderId" to "9")),
            BloodLocalFoldersErrors.FAILED,
            "grant_release_failed",
        )
        // Entry kept; the grant is still held so listFolders reports it valid.
        val rows = assertSuccess(store.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(1, rows.size)
        assertEquals("9", rows[0]["folderId"])
        assertEquals(true, rows[0]["grantValid"])

        docs.releaseGrantError = null
        assertEquals("stopped", assertSuccess(store.stopFolder(mapOf("folderId" to "9")))["state"])
        val after = assertSuccess(store.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(0, after.size)
    }

    @Test
    fun listFoldersReportsGrantValidityPerRowAndHandlesCorruptMap() = runBlocking {
        val store = newStore()
        val uriA = "content://media/tree/a"
        val uriB = "content://media/tree/b"
        val uriC = "content://media/tree/c"
        addTree(uriA)
        addTree(uriB)
        addTree(uriC)
        assertSuccess(pick(store, "1", uriA))
        assertSuccess(pick(store, "2", uriB))
        assertSuccess(pick(store, "3", uriC))
        docs.persistedGrants.remove(uriB) // permission missing -> false
        docs.validUris.remove(uriC)       // corrupt entry (invalid tree URI) -> false

        val result = assertSuccess(store.listFolders())
        val rows = result["folders"] as List<Map<String, Any?>>
        assertEquals(3, rows.size)
        val byId = rows.associateBy { it["folderId"] }
        assertEquals(true, byId.getValue("1")["grantValid"])
        assertEquals(false, byId.getValue("2")["grantValid"])
        assertEquals(false, byId.getValue("3")["grantValid"])
        assertNoForbiddenKeys(result)
        assertFalse(result.toString().contains("content://"))

        // A corrupt grants.json loads as an empty map on a fresh store.
        grantsFile().writeText("{not json")
        val fresh = newStore()
        val corrupt = assertSuccess(fresh.listFolders())
        assertEquals(0, (corrupt["folders"] as List<*>).size)
    }

    // -- Arguments ------------------------------------------------------------------------

    @Test
    fun invalidArgsAreRejectedForEveryMethod() = runBlocking {
        val store = newStore()
        val badFolderIds = listOf(
            null,
            emptyMap<String, String>(),
            mapOf("folderId" to "01"),
            mapOf("folderId" to "+1"),
            mapOf("folderId" to "../1"),
            mapOf("folderId" to "18446744073709551616"),
            mapOf("folderId" to 1L),
        )
        for (bad in badFolderIds) {
            assertError(store.scanFolder(bad), BloodLocalFoldersErrors.INVALID_ARGS)
            assertError(store.cancelScan(bad), BloodLocalFoldersErrors.INVALID_ARGS)
            assertError(store.stopFolder(bad), BloodLocalFoldersErrors.INVALID_ARGS)
            assertError(
                store.completePickFolder(bad, "content://media/tree/x"),
                BloodLocalFoldersErrors.INVALID_ARGS,
            )
        }
        assertError(
            store.scanFolder(mapOf("folderId" to "1")),
            BloodLocalFoldersErrors.INVALID_ARGS,
        )
        assertError(
            store.scanFolder(mapOf("scanId" to "1")),
            BloodLocalFoldersErrors.INVALID_ARGS,
        )
        assertError(
            store.cancelScan(mapOf("folderId" to "1", "scanId" to "1.0")),
            BloodLocalFoldersErrors.INVALID_ARGS,
        )
        assertEquals(0, eventSnapshot().size)
    }

    // -- Concurrency ------------------------------------------------------------------------

    @Test
    fun concurrentPicksOnDistinctFoldersPersistAtomically() = runBlocking {
        val store = newStore()
        val uris = (1..8).map { "content://media/tree/f$it" }
        uris.forEach { addTree(it) }
        coroutineScope {
            val results = uris.mapIndexed { index, uri ->
                async(Dispatchers.Default) {
                    pick(store, (index + 1).toString(), uri)
                }
            }.awaitAll()
            results.forEach { assertTrue("pick failed: $it", it is BloodLocalFoldersCallResult.Success) }
        }
        val rows = assertSuccess(store.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(8, rows.size)
        // The persisted map is still strict-parseable for a fresh store.
        val fresh = newStore()
        val reloaded = assertSuccess(fresh.listFolders())["folders"] as List<Map<String, Any?>>
        assertEquals(8, reloaded.size)
        assertFalse(File(grantsFile().parentFile, "grants.json.tmp").exists())
    }

    @Test
    fun concurrentCancelsEmitExactlyOneTerminal() = runBlocking {
        val store = newStore()
        val uri = "content://media/tree/race"
        addTree(uri)
        addChild(uri, "root", audioDoc("a1", "song.mp3", size = 9))
        val (started, release) = blockFirstOpen("a1", "payload-1".toByteArray(), uri)
        assertSuccess(pick(store, "5", uri))
        assertSuccess(store.scanFolder(scanArgs("5", "100")))
        assertTrue(started.await(5, TimeUnit.SECONDS))

        coroutineScope {
            val replies = (1..8).map {
                async(Dispatchers.Default) { store.cancelScan(scanArgs("5", "100")) }
            }.awaitAll()
            replies.forEach {
                assertEquals("cancelled", assertSuccess(it)["state"])
            }
        }
        release.countDown()
        store.joinWorkers()
        Thread.sleep(200)
        val terminals = eventSnapshot().filter { it["event"] == "scanComplete" && it["scanId"] == "100" }
        assertEquals(1, terminals.size)
        assertEquals("cancelled", terminals[0]["state"])
    }

    @Test
    fun concurrentScansOnDifferentFoldersBothComplete() = runBlocking {
        val store = newStore()
        val uriA = "content://media/tree/pa"
        val uriB = "content://media/tree/pb"
        addTree(uriA)
        addTree(uriB)
        addChild(uriA, "root", audioDoc("a1", "a.mp3", size = 3))
        addChild(uriB, "root", audioDoc("b1", "b.mp3", size = 3))
        addPayload(uriA, "a1", "aaa".toByteArray())
        addPayload(uriB, "b1", "bbb".toByteArray())
        assertSuccess(pick(store, "1", uriA))
        assertSuccess(pick(store, "2", uriB))

        coroutineScope {
            val scans = listOf(
                async(Dispatchers.Default) { store.scanFolder(scanArgs("1", "10")) },
                async(Dispatchers.Default) { store.scanFolder(scanArgs("2", "20")) },
            ).awaitAll()
            scans.forEach { assertEquals("scanning", assertSuccess(it)["state"]) }
        }
        val terminalA = awaitTerminal(store, "10")
        val terminalB = awaitTerminal(store, "20")
        assertEquals("completed", terminalA["state"])
        assertEquals("completed", terminalB["state"])
        assertEquals("1", terminalA["folderId"])
        assertEquals("2", terminalB["folderId"])
        assertEquals(1, eventSnapshot().count { it["event"] == "fileStaged" && it["scanId"] == "10" })
        assertEquals(1, eventSnapshot().count { it["event"] == "fileStaged" && it["scanId"] == "20" })
    }

    // -- Staged copy unit tests ---------------------------------------------------------------

    @Test
    fun copyStagesBoundedChunksWithDigestAndMetadata() = runBlocking {
        val bytes = ByteArray(200_000) { (it % 251).toByte() }
        val readSizes = mutableListOf<Int>()
        val input = object : InputStream() {
            private val delegate = bytes.inputStream()
            override fun read(): Int = delegate.read()
            override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                readSizes += length
                return delegate.read(buffer, offset, length)
            }
        }
        var inspected: File? = null
        val result = copyBloodLocalFolderAudio(
            input = input,
            supportDir = root,
            partName = "test-copy-1.part",
            inspect = { file ->
                inspected = file
                assertTrue(file.readBytes().contentEquals(bytes))
                BloodLocalAudioMetadata("Title", "Artist", "Album", 1_234L)
            },
        )
        val staging = inspected ?: error("inspector was not called")
        assertEquals("test-copy-1.part", result.fileName)
        assertEquals(bytes.size.toLong(), result.size)
        assertEquals(sha256Hex(bytes), result.sha256)
        assertEquals("Title", result.title)
        assertEquals(1_234L, result.durationMs)
        assertEquals(incomingDir().canonicalFile, staging.parentFile?.canonicalFile)
        assertTrue(staging.isFile)
        assertTrue(readSizes.isNotEmpty())
        assertTrue(readSizes.all { it <= BLOOD_LOCAL_AUDIO_BUFFER_BYTES })
    }

    @Test
    fun copyRejectsUnsafePartNamesAndInvalidContent() = runBlocking {
        for (bad in listOf("../evil.part", "evil.png", "a/b.part", ".part", "x.part ")) {
            try {
                copyBloodLocalFolderAudio(
                    ByteArrayInputStream(byteArrayOf(1)),
                    root,
                    bad,
                    { BloodLocalAudioMetadata("T", "", "", 1L) },
                )
                fail("expected IllegalArgumentException for part name: $bad")
            } catch (_: IllegalArgumentException) {
                // expected
            }
        }
        // Oversize mid-stream leaves no partial behind.
        try {
            copyBloodLocalFolderAudio(
                ByteArrayInputStream(ByteArray(4) { 1 }),
                root,
                "oversize-1.part",
                { BloodLocalAudioMetadata("T", "", "", 1L) },
                maxBytes = 3L,
            )
            fail("expected InvalidBloodLocalAudioException")
        } catch (_: InvalidBloodLocalAudioException) {
            // expected
        }
        assertEquals(0, incomingDir().list()?.size ?: 0)
        // Inspector rejection leaves no partial behind.
        try {
            copyBloodLocalFolderAudio(
                ByteArrayInputStream(byteArrayOf(1, 2, 3)),
                root,
                "invalid-1.part",
                { null },
            )
            fail("expected InvalidBloodLocalAudioException")
        } catch (_: InvalidBloodLocalAudioException) {
            // expected
        }
        assertEquals(0, incomingDir().list()?.size ?: 0)
    }

    @Test
    fun copyCancellationDeletesOnlyThePendingPartial() = runBlocking {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val input = BlockingInputStream(started, release)
        val job = launch(Dispatchers.Default) {
            copyBloodLocalFolderAudio(
                input,
                root,
                "cancel-1.part",
                { BloodLocalAudioMetadata("T", "", "", 1L) },
            )
        }
        try {
            assertTrue(started.await(5, TimeUnit.SECONDS))
            val sibling = File(incomingDir(), "keep.part").apply { writeBytes(byteArrayOf(7)) }
            job.cancel()
            kotlinx.coroutines.withTimeout(5_000) { job.join() }
            assertTrue(job.isCancelled)
            assertFalse(File(incomingDir(), "cancel-1.part").exists())
            assertTrue(sibling.isFile)
        } finally {
            release.countDown()
            job.join()
        }
    }

    // -- Small pure helpers ------------------------------------------------------------------

    @Test
    fun hiddenNamesAndFoldersDirectoryRejectSymlinks() {
        assertTrue(isHiddenBloodFolderDocumentName(".hidden"))
        assertTrue(isHiddenBloodFolderDocumentName("dir/.hidden.mp3"))
        assertTrue(isHiddenBloodFolderDocumentName(".."))
        assertFalse(isHiddenBloodFolderDocumentName("normal.mp3"))
        assertFalse(isHiddenBloodFolderDocumentName(null))
        assertFalse(isHiddenBloodFolderDocumentName(""))

        val supportDir = Files.createTempDirectory("blood-folders-dir").toFile()
        try {
            val created = ensureBloodLocalFoldersDirectory(supportDir)
            assertTrue(created != null && created.isDirectory)
            assertEquals(
                File(File(supportDir, "offline-v1"), "folders").canonicalFile,
                created,
            )
        } finally {
            supportDir.deleteRecursively()
        }

        val linked = Files.createTempDirectory("blood-folders-link").toFile()
        try {
            val offline = File(linked, "offline-v1").apply { mkdirs() }
            val outside = File(linked, "outside").apply { mkdir() }
            Files.createSymbolicLink(File(offline, "folders").toPath(), outside.toPath())
            assertEquals(null, ensureBloodLocalFoldersDirectory(linked))
            assertEquals(0, outside.list()?.size ?: 0)
        } finally {
            linked.deleteRecursively()
        }
    }
}
