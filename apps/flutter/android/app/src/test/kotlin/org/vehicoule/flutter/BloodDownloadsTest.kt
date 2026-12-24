package org.vehicoule.flutter

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.InetSocketAddress
import java.nio.file.Files
import java.security.MessageDigest
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

/**
 * JVM unit tests for [BloodDownloadStore] against a real loopback HTTP server
 * (127.0.0.1 only). No device, no external network, no real user files.
 */
class BloodDownloadsTest {

    private data class RecordedRequest(val path: String, val range: String?)

    private lateinit var root: File
    private lateinit var server: HttpServer
    private lateinit var executor: ExecutorService
    private val requests = Collections.synchronizedList(mutableListOf<RecordedRequest>())
    private val events = Collections.synchronizedList(mutableListOf<Map<String, Any?>>())

    @Volatile
    private var handler: (HttpExchange, Int) -> Unit = { exchange, _ ->
        exchange.sendResponseHeaders(404, -1)
        exchange.close()
    }

    private lateinit var resolver: FakeResolver
    private lateinit var store: BloodDownloadStore

    private class FakeResolver(private val port: Int) : BloodDownloadStreamResolver {
        val calls = AtomicInteger(0)

        @Volatile
        var paths: List<String> = listOf("/file")

        @Volatile
        var mime: String = "audio/mpeg"

        @Volatile
        var expiresAtMs: Long? = null

        @Volatile
        var urlOverride: String? = null

        @Volatile
        var failure: Throwable? = null

        override fun resolve(
            providerHandle: Long,
            pluginId: String,
            providerId: String,
        ): BloodResolvedDownloadStream {
            val index = calls.getAndIncrement()
            failure?.let { throw it }
            val url = urlOverride
                ?: "http://127.0.0.1:$port${paths[minOf(index, paths.size - 1)]}"
            return BloodResolvedDownloadStream(url, mime, expiresAtMs, emptyMap())
        }
    }

    @Before
    fun setUp() {
        root = Files.createTempDirectory("blood-downloads-test").toFile()
        requests.clear()
        events.clear()
        server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        executor = Executors.newCachedThreadPool()
        server.executor = executor
        server.createContext("/") { exchange ->
            val index = synchronized(requests) { requests.size }
            requests += RecordedRequest(
                exchange.requestURI.path,
                exchange.requestHeaders.getFirst("Range"),
            )
            try {
                handler(exchange, index)
            } catch (_: IOException) {
                exchange.close()
            }
        }
        server.start()
        resolver = FakeResolver(server.address.port)
        store = newStore()
    }

    @After
    fun tearDown() {
        if (::store.isInitialized) {
            runBlocking {
                store.close()
                store.joinWorkers()
            }
        }
        server.stop(0)
        executor.shutdownNow()
        root.deleteRecursively()
    }

    private fun newStore(
        maxFileBytes: Long = BLOOD_DOWNLOAD_MAX_FILE_BYTES,
        quotaBytes: Long = BLOOD_DOWNLOAD_QUOTA_BYTES,
        beforeVerifyHook: (File) -> Unit = {},
    ): BloodDownloadStore = BloodDownloadStore(
        supportDir = root,
        resolver = resolver,
        emitEvent = { event -> events += event },
        maxFileBytes = maxFileBytes,
        quotaBytes = quotaBytes,
        beforeVerifyHook = beforeVerifyHook,
    ).also { store = it }

    // -- Helpers ----------------------------------------------------------------

    private fun downloadsDir(): File = File(File(root, "offline-v1"), "downloads")
    private fun filesDir(): File = File(File(root, "offline-v1"), "files")
    private fun partFile(jobId: String): File = File(downloadsDir(), "$jobId.part")
    private fun sidecarFile(jobId: String): File = File(downloadsDir(), "$jobId.json")
    private fun publishedFile(sourceId: String): File = File(filesDir(), "$sourceId.bin")

    private fun startArgs(
        jobId: String = "1",
        attempt: String = "1",
        sourceId: String = "2",
    ): Map<String, Any?> = mapOf(
        "jobId" to jobId,
        "attempt" to attempt,
        "sourceId" to sourceId,
        "pluginId" to "org.vehicoule.test",
        "providerId" to "test-provider",
        "providerHandle" to 4242L,
    )

    private fun awaitEvent(action: String, jobId: String? = null, timeoutMs: Long = 20_000): Map<String, Any?> {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            synchronized(events) {
                val found = events.firstOrNull {
                    it["action"] == action && (jobId == null || it["jobId"] == jobId)
                }
                if (found != null) return found
            }
            Thread.sleep(25)
        }
        fail("timed out waiting for event action=$action jobId=$jobId; events=$events")
        @Suppress("UNREACHABLE_CODE")
        return emptyMap()
    }

    private fun waitForPartSize(jobId: String, minBytes: Long, timeoutMs: Long = 20_000) {
        val part = partFile(jobId)
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (part.isFile && part.length() >= minBytes) return
            Thread.sleep(25)
        }
        fail("part file for job $jobId never reached $minBytes bytes")
    }

    private fun respond(
        exchange: HttpExchange,
        code: Int,
        body: ByteArray,
        headers: Map<String, String> = emptyMap(),
        declaredLength: Long = body.size.toLong(),
    ) {
        for ((key, value) in headers) exchange.responseHeaders.set(key, value)
        exchange.sendResponseHeaders(code, declaredLength)
        if (declaredLength > 0L) {
            exchange.responseBody.write(body)
        }
        exchange.close()
    }

    private fun testBytes(size: Int, seed: Int = 7): ByteArray {
        val bytes = ByteArray(size)
        var state = seed
        for (i in bytes.indices) {
            state = (state * 1103515245 + 12345) and 0x7fffffff
            bytes[i] = (state ushr 8).toByte()
        }
        return bytes
    }

    private fun sha256Hex(bytes: ByteArray): String =
        bloodLocalAudioHex(MessageDigest.getInstance("SHA-256").digest(bytes))

    private fun sidecarJson(
        jobId: String,
        sourceId: String,
        state: String,
        sha256: String?,
        size: Long,
        totalBytes: Long?,
    ): String {
        val sha = if (sha256 == null) "null" else "\"$sha256\""
        val total = if (totalBytes == null) "null" else totalBytes.toString()
        return "{\"jobId\":\"$jobId\",\"sourceId\":\"$sourceId\",\"state\":\"$state\"," +
            "\"sha256\":$sha,\"size\":$size,\"totalBytes\":$total}"
    }

    private fun assertError(result: BloodDownloadCallResult, code: String, message: String? = null) {
        assertTrue("expected Error($code) but was $result", result is BloodDownloadCallResult.Error)
        val error = result as BloodDownloadCallResult.Error
        assertEquals(code, error.code)
        if (message != null) assertEquals(message, error.message)
    }

    // -- Tests --------------------------------------------------------------------

    @Test
    fun success200PublishesVerifiedCopyWithMeasuredSha256() = runBlocking {
        val content = testBytes(200 * 1024)
        handler = { exchange, _ -> respond(exchange, 200, content) }

        val result = store.startDownload(startArgs())
        assertTrue(result is BloodDownloadCallResult.Success)
        assertEquals(
            mapOf("jobId" to "1", "state" to "downloading", "bytes" to "0"),
            (result as BloodDownloadCallResult.Success).value,
        )

        val complete = awaitEvent("complete", "1")
        assertEquals(content.size.toString(), complete["bytes"])
        assertEquals("1", complete["attempt"])
        awaitEvent("verified", "1")

        val published = publishedFile("2")
        assertTrue(published.isFile)
        assertTrue(content.contentEquals(published.readBytes()))
        assertFalse(partFile("1").exists())

        val sidecar = sidecarFile("1")
        assertTrue(sidecar.isFile)
        assertTrue(sidecar.readText().contains(sha256Hex(content)))

        val list = store.listDownloads()
        assertTrue(list is BloodDownloadCallResult.Success)
        val rows = (list as BloodDownloadCallResult.Success).value["downloads"] as List<*>
        assertEquals(1, rows.size)
        val row = rows[0] as Map<*, *>
        assertEquals("published", row["state"])
        assertEquals(sha256Hex(content), row["sha256"])
        assertEquals(content.size.toString(), row["bytes"])
    }

    @Test
    fun resumeWithExactContentRangeAppendsToKeptPartial() = runBlocking {
        val content = testBytes(300 * 1024)
        val half = content.copyOfRange(0, 150 * 1024)
        handler = { exchange, index ->
            if (index == 0) {
                // Truncated first attempt: declares the full length, delivers half.
                exchange.sendResponseHeaders(200, content.size.toLong())
                exchange.responseBody.write(half)
                exchange.close()
            } else {
                val rest = content.copyOfRange(half.size, content.size)
                exchange.responseHeaders.set(
                    "Content-Range",
                    "bytes ${half.size}-${content.size - 1}/${content.size}",
                )
                respond(exchange, 206, rest)
            }
        }

        store.startDownload(startArgs())
        val failed = awaitEvent("failed", "1")
        assertEquals("truncated", failed["error"])
        assertEquals(half.size.toLong(), partFile("1").length())

        val resume = store.resumeDownload(mapOf("jobId" to "1", "attempt" to "2"))
        assertTrue(resume is BloodDownloadCallResult.Success)
        assertEquals(half.size.toString(), (resume as BloodDownloadCallResult.Success).value["bytes"])

        val complete = awaitEvent("complete", "1")
        assertEquals("2", complete["attempt"])
        awaitEvent("verified", "1")
        assertEquals("bytes=${half.size}-", requests[1].range)
        assertTrue(content.contentEquals(publishedFile("2").readBytes()))
    }

    @Test
    fun rangeIgnoredByServerRestartsFromZero() = runBlocking {
        val content = testBytes(256 * 1024)
        val half = content.copyOfRange(0, 100 * 1024)
        handler = { exchange, index ->
            if (index == 0) {
                exchange.sendResponseHeaders(200, content.size.toLong())
                exchange.responseBody.write(half)
                exchange.close()
            } else {
                // Ignores the Range header and returns the full body with 200.
                respond(exchange, 200, content)
            }
        }

        store.startDownload(startArgs())
        awaitEvent("failed", "1")
        store.resumeDownload(mapOf("jobId" to "1", "attempt" to "2"))
        awaitEvent("verified", "1")

        assertEquals("bytes=${half.size}-", requests[1].range)
        val published = publishedFile("2")
        assertEquals(content.size.toLong(), published.length())
        assertTrue(content.contentEquals(published.readBytes()))
    }

    @Test
    fun truncatedBodyFailsAndKeepsPartialForResume() = runBlocking {
        val content = testBytes(128 * 1024)
        handler = { exchange, _ ->
            exchange.sendResponseHeaders(200, content.size.toLong())
            exchange.responseBody.write(content.copyOfRange(0, 40 * 1024))
            exchange.close()
        }

        store.startDownload(startArgs())
        val failed = awaitEvent("failed", "1")
        assertEquals("truncated", failed["error"])
        assertEquals(40 * 1024L, partFile("1").length())
        assertFalse(publishedFile("2").exists())
        synchronized(events) {
            assertTrue(events.none { it["action"] == "complete" || it["action"] == "verified" })
        }
    }

    @Test
    fun forbiddenReresolvesOnceThenFails() = runBlocking {
        resolver.paths = listOf("/a", "/b")
        handler = { exchange, _ -> respond(exchange, 403, ByteArray(0), declaredLength = -1) }

        val result = store.startDownload(startArgs())
        assertTrue(result is BloodDownloadCallResult.Success)

        val failed = awaitEvent("failed", "1")
        assertEquals("access_denied", failed["error"])
        assertEquals(2, resolver.calls.get())
        assertEquals(2, requests.size)
        assertFalse(publishedFile("2").exists())
    }

    @Test
    fun forbiddenReresolveCanRecoverWithinAttempt() = runBlocking {
        val content = testBytes(64 * 1024)
        resolver.paths = listOf("/a", "/b")
        handler = { exchange, index ->
            if (index == 0) {
                respond(exchange, 403, ByteArray(0), declaredLength = -1)
            } else {
                respond(exchange, 200, content)
            }
        }

        store.startDownload(startArgs())
        awaitEvent("verified", "1")
        assertEquals(2, resolver.calls.get())
        assertTrue(content.contentEquals(publishedFile("2").readBytes()))
    }

    @Test
    fun rateLimitedPausesWithRetryAfterAndNoAutoRetry() = runBlocking {
        handler = { exchange, _ ->
            exchange.responseHeaders.set("Retry-After", "2")
            respond(exchange, 429, ByteArray(0), declaredLength = -1)
        }

        store.startDownload(startArgs())
        val paused = awaitEvent("paused", "1")
        assertEquals("rate_limited", paused["error"])
        assertEquals(2000L, paused["retryAfterMs"])

        Thread.sleep(400)
        assertEquals(1, requests.size)

        val list = store.listDownloads() as BloodDownloadCallResult.Success
        val rows = list.value["downloads"] as List<*>
        assertEquals(1, rows.size)
        assertEquals("paused", (rows[0] as Map<*, *>)["state"])
    }

    @Test
    fun rateLimitedRetryAfterIsBoundedToOneMinute() = runBlocking {
        handler = { exchange, _ ->
            exchange.responseHeaders.set("Retry-After", "999")
            respond(exchange, 429, ByteArray(0), declaredLength = -1)
        }

        store.startDownload(startArgs())
        val paused = awaitEvent("paused", "1")
        assertEquals(60_000L, paused["retryAfterMs"])
    }

    @Test
    fun unsupportedStreamsAreRefusedBeforeAnyByte() = runBlocking {
        // Plain HTTP to a non-loopback host.
        resolver.urlOverride = "http://example.com/file"
        assertError(store.startDownload(startArgs()), BloodDownloadErrors.UNSUPPORTED_STREAM)
        assertEquals(1, resolver.calls.get())

        // Non-audio MIME.
        resolver.urlOverride = null
        resolver.mime = "video/mp4"
        assertError(store.startDownload(startArgs()), BloodDownloadErrors.UNSUPPORTED_STREAM)

        // Expired grant: one in-attempt re-resolve, then refused.
        resolver.mime = "audio/mpeg"
        resolver.expiresAtMs = System.currentTimeMillis() - 60_000L
        val callsBefore = resolver.calls.get()
        assertError(
            store.startDownload(startArgs()),
            BloodDownloadErrors.UNSUPPORTED_STREAM,
            "stream_expired",
        )
        assertEquals(callsBefore + 2, resolver.calls.get())

        // Non-HTTP scheme.
        resolver.expiresAtMs = null
        resolver.urlOverride = "ftp://127.0.0.1/file"
        assertError(store.startDownload(startArgs()), BloodDownloadErrors.UNSUPPORTED_STREAM)

        assertEquals(0, requests.size)
        assertFalse(partFile("1").exists())
        assertFalse(publishedFile("2").exists())
    }

    @Test
    fun invalidArgumentsAreRejected() = runBlocking {
        val badArgs = listOf<Map<String, Any?>?>(
            null,
            startArgs().plus("jobId" to "01"),
            startArgs().plus("jobId" to "../1"),
            startArgs().plus("jobId" to 1L),
            startArgs().plus("attempt" to "-1"),
            startArgs().plus("sourceId" to "18446744073709551616"),
            startArgs().plus("providerHandle" to 0L),
            startArgs().plus("pluginId" to ""),
            startArgs().plus("pluginId" to "bad plugin!"),
            startArgs().plus("providerId" to null),
        )
        for (args in badArgs) {
            assertError(store.startDownload(args), BloodDownloadErrors.INVALID_ARGS)
        }
        assertError(
            store.pauseDownload(mapOf("jobId" to "1")),
            BloodDownloadErrors.INVALID_ARGS,
        )
        assertEquals(0, resolver.calls.get())
        assertEquals(0, requests.size)
    }

    @Test
    fun resolverFailureMapsToResolveFailed() = runBlocking {
        resolver.failure = IOException("boom")
        assertError(store.startDownload(startArgs()), BloodDownloadErrors.RESOLVE_FAILED)
        assertEquals(0, requests.size)
    }

    @Test
    fun digestMismatchDeletesPartialAndNeverPublishes() = runBlocking {
        val content = testBytes(128 * 1024)
        handler = { exchange, _ -> respond(exchange, 200, content) }
        newStore(beforeVerifyHook = { part ->
            // Flip one byte after the transfer fsync, before the re-hash.
            RandomAccessFile(part, "rw").use { raf ->
                raf.seek(10)
                val original = raf.readByte()
                raf.seek(10)
                raf.writeByte(original.toInt() xor 0xff)
            }
        })

        store.startDownload(startArgs())
        val failed = awaitEvent("failed", "1")
        assertEquals("digest_mismatch", failed["error"])
        assertFalse(partFile("1").exists())
        assertFalse(publishedFile("2").exists())
    }

    @Test
    fun exclusivePublicationCollisionKeepsExistingTarget() = runBlocking {
        val content = testBytes(64 * 1024)
        val foreign = testBytes(1024, seed = 99)
        handler = { exchange, _ -> respond(exchange, 200, content) }
        lateinit var target: File
        newStore(beforeVerifyHook = {
            // A concurrent publisher wins the target name mid-transfer.
            target = publishedFile("2")
            target.parentFile.mkdirs()
            target.writeBytes(foreign)
        })

        store.startDownload(startArgs())
        val failed = awaitEvent("failed", "1")
        assertEquals("publish_conflict", failed["error"])
        assertTrue(foreign.contentEquals(target.readBytes()))
        assertFalse(partFile("1").exists())
    }

    @Test
    fun startRefusesWhenPublishedTargetAlreadyExists() = runBlocking {
        filesDir().mkdirs()
        publishedFile("2").writeBytes(byteArrayOf(1, 2, 3))
        assertError(
            store.startDownload(startArgs()),
            BloodDownloadErrors.FAILED,
            "source_conflict",
        )
        assertEquals(0, resolver.calls.get())
    }

    @Test
    fun cancelDeletesPartialAndIsIdempotent() = runBlocking {
        val content = testBytes(512 * 1024)
        val release = CountDownLatch(1)
        handler = { exchange, _ ->
            exchange.sendResponseHeaders(200, content.size.toLong())
            exchange.responseBody.write(content.copyOfRange(0, 64 * 1024))
            exchange.responseBody.flush()
            release.await(10, TimeUnit.SECONDS)
            try {
                exchange.responseBody.write(content.copyOfRange(64 * 1024, content.size))
            } catch (_: IOException) {
            }
            exchange.close()
        }

        store.startDownload(startArgs())
        waitForPartSize("1", 64 * 1024L)

        val cancel = store.cancelDownload(mapOf("jobId" to "1", "attempt" to "1"))
        assertTrue(cancel is BloodDownloadCallResult.Success)
        awaitEvent("cancelled", "1")
        release.countDown()

        assertFalse(partFile("1").exists())
        assertFalse(sidecarFile("1").exists())
        assertFalse(publishedFile("2").exists())

        // Idempotent: a second cancel succeeds as a no-op.
        val again = store.cancelDownload(mapOf("jobId" to "1", "attempt" to "1"))
        assertTrue(again is BloodDownloadCallResult.Success)
    }

    @Test
    fun staleAttemptsAndUnknownJobsAreRefused() = runBlocking {
        assertError(
            store.pauseDownload(mapOf("jobId" to "42", "attempt" to "1")),
            BloodDownloadErrors.FAILED,
            "unknown_job",
        )

        val content = testBytes(256 * 1024)
        val release = CountDownLatch(1)
        handler = { exchange, _ ->
            exchange.sendResponseHeaders(200, content.size.toLong())
            exchange.responseBody.write(content.copyOfRange(0, 4096))
            exchange.responseBody.flush()
            release.await(10, TimeUnit.SECONDS)
            exchange.close()
        }

        store.startDownload(startArgs())
        waitForPartSize("1", 4096L)

        assertError(
            store.pauseDownload(mapOf("jobId" to "1", "attempt" to "2")),
            BloodDownloadErrors.FAILED,
            "stale_attempt",
        )
        assertError(
            store.cancelDownload(mapOf("jobId" to "1", "attempt" to "2")),
            BloodDownloadErrors.FAILED,
            "stale_attempt",
        )

        val pause = store.pauseDownload(mapOf("jobId" to "1", "attempt" to "1"))
        assertTrue(pause is BloodDownloadCallResult.Success)
        assertEquals("paused", (pause as BloodDownloadCallResult.Success).value["state"])
        awaitEvent("paused", "1")
        release.countDown()
    }

    @Test
    fun pauseKeepsPartialAndResumeReResolvesWithRange() = runBlocking {
        val content = testBytes(512 * 1024)
        val firstChunk = content.copyOfRange(0, 128 * 1024)
        val release = CountDownLatch(1)
        handler = { exchange, index ->
            if (index == 0) {
                exchange.sendResponseHeaders(200, content.size.toLong())
                exchange.responseBody.write(firstChunk)
                exchange.responseBody.flush()
                release.await(10, TimeUnit.SECONDS)
                try {
                    exchange.responseBody.write(content.copyOfRange(firstChunk.size, content.size))
                } catch (_: IOException) {
                }
                exchange.close()
            } else {
                val rest = content.copyOfRange(firstChunk.size, content.size)
                exchange.responseHeaders.set(
                    "Content-Range",
                    "bytes ${firstChunk.size}-${content.size - 1}/${content.size}",
                )
                respond(exchange, 206, rest)
            }
        }

        store.startDownload(startArgs())
        waitForPartSize("1", firstChunk.size.toLong())

        val pause = store.pauseDownload(mapOf("jobId" to "1", "attempt" to "1"))
        assertTrue(pause is BloodDownloadCallResult.Success)
        val paused = awaitEvent("paused", "1")
        assertEquals(firstChunk.size.toString(), paused["bytes"])
        release.countDown()
        assertEquals(firstChunk.size.toLong(), partFile("1").length())

        val resolvesBefore = resolver.calls.get()
        val resume = store.resumeDownload(mapOf("jobId" to "1", "attempt" to "2"))
        assertTrue(resume is BloodDownloadCallResult.Success)
        assertEquals(
            firstChunk.size.toString(),
            (resume as BloodDownloadCallResult.Success).value["bytes"],
        )
        assertTrue(resolver.calls.get() > resolvesBefore)
        awaitEvent("resumed", "1")
        awaitEvent("verified", "1")

        assertEquals("bytes=${firstChunk.size}-", requests[1].range)
        assertTrue(content.contentEquals(publishedFile("2").readBytes()))
    }

    @Test
    fun removeDeletesPublishedCopyAndRespectsOwnershipGuards() = runBlocking {
        val content = testBytes(64 * 1024)
        handler = { exchange, _ -> respond(exchange, 200, content) }

        store.startDownload(startArgs(jobId = "1", sourceId = "2"))
        awaitEvent("verified", "1")
        assertTrue(publishedFile("2").isFile)

        // An unrelated file (e.g. a local import) must survive a remove that
        // is not tied to it by registry or sidecar.
        filesDir().mkdirs()
        val localImport = publishedFile("777").apply { writeBytes(byteArrayOf(5, 6, 7)) }
        val wrongRemove = store.removeDownload(mapOf("jobId" to "999", "sourceId" to "777"))
        assertTrue(wrongRemove is BloodDownloadCallResult.Success)
        assertTrue(localImport.isFile)

        val remove = store.removeDownload(mapOf("jobId" to "1", "sourceId" to "2"))
        assertTrue(remove is BloodDownloadCallResult.Success)
        assertEquals("removed", (remove as BloodDownloadCallResult.Success).value["state"])
        assertFalse(publishedFile("2").exists())
        assertFalse(sidecarFile("1").exists())

        // Idempotent.
        assertTrue(
            store.removeDownload(mapOf("jobId" to "1", "sourceId" to "2"))
                is BloodDownloadCallResult.Success,
        )
    }

    @Test
    fun coldStartReconcilesPartialsAndPublishedCopies() = runBlocking {
        downloadsDir().mkdirs()
        filesDir().mkdirs()

        // Orphan partial without sidecar: deleted, no row.
        partFile("50").writeBytes(byteArrayOf(1, 2, 3))

        // Paused job: sidecar + partial.
        val pausedBytes = testBytes(4096, seed = 3)
        partFile("100").writeBytes(pausedBytes)
        sidecarFile("100").writeText(
            sidecarJson("100", "200", "paused", null, pausedBytes.size.toLong(), null),
        )

        // Published job, intact.
        val publishedBytes = testBytes(8192, seed = 4)
        publishedFile("201").writeBytes(publishedBytes)
        sidecarFile("101").writeText(
            sidecarJson(
                "101", "201", "published",
                sha256Hex(publishedBytes), publishedBytes.size.toLong(), publishedBytes.size.toLong(),
            ),
        )

        // Published job, tampered.
        val original = testBytes(8192, seed = 5)
        publishedFile("202").writeBytes(testBytes(8192, seed = 6))
        sidecarFile("102").writeText(
            sidecarJson("102", "202", "published", sha256Hex(original), original.size.toLong(), null),
        )

        // Published job, missing file.
        sidecarFile("103").writeText(
            sidecarJson("103", "203", "published", sha256Hex(original), original.size.toLong(), null),
        )

        // Fresh store over the same root: cold start.
        newStore()
        val list = store.listDownloads()
        assertTrue(list is BloodDownloadCallResult.Success)
        val rows = ((list as BloodDownloadCallResult.Success).value["downloads"] as List<*>)
            .map { it as Map<*, *> }
            .associateBy { it["jobId"] }

        assertEquals(setOf("100", "101", "102", "103"), rows.keys)
        assertEquals("paused", rows["100"]?.get("state"))
        assertEquals(pausedBytes.size.toString(), rows["100"]?.get("bytes"))
        assertEquals("published", rows["101"]?.get("state"))
        assertEquals(sha256Hex(publishedBytes), rows["101"]?.get("sha256"))
        assertEquals("revoked", rows["102"]?.get("state"))
        assertEquals("digest_mismatch", rows["102"]?.get("error"))
        assertEquals("revoked", rows["103"]?.get("state"))
        assertEquals("missing", rows["103"]?.get("error"))

        // Disk effects.
        assertFalse(partFile("50").exists())
        assertFalse(publishedFile("202").exists())
        assertFalse(sidecarFile("102").exists())
        assertFalse(sidecarFile("103").exists())
        assertTrue(publishedFile("201").isFile)
        assertTrue(partFile("100").isFile)
    }

    @Test
    fun quotaAndPerFileCapsAreEnforced() = runBlocking {
        // Total quota refused synchronously at start.
        filesDir().mkdirs()
        publishedFile("900").writeBytes(ByteArray(2048))
        newStore(quotaBytes = 1024L)
        assertError(
            store.startDownload(startArgs(jobId = "1", sourceId = "2")),
            BloodDownloadErrors.QUOTA_EXCEEDED,
        )
        assertEquals(0, resolver.calls.get())

        // Per-file cap from Content-Length: refused before reading the body.
        newStore(maxFileBytes = 1024L)
        handler = { exchange, _ -> respond(exchange, 200, testBytes(8192)) }
        store.startDownload(startArgs(jobId = "3", sourceId = "4"))
        val capFailed = awaitEvent("failed", "3")
        assertEquals("quota_exceeded", capFailed["error"])
        assertFalse(publishedFile("4").exists())

        // Per-file cap mid-transfer with a chunked (unknown length) body.
        newStore(maxFileBytes = 1024L)
        handler = { exchange, _ ->
            exchange.sendResponseHeaders(200, 0)
            exchange.responseBody.write(testBytes(8192))
            exchange.close()
        }
        store.startDownload(startArgs(jobId = "5", sourceId = "6"))
        val midFailed = awaitEvent("failed", "5")
        assertEquals("quota_exceeded", midFailed["error"])
        assertFalse(partFile("5").exists())
        assertFalse(publishedFile("6").exists())
    }

    @Test
    fun repliesAndEventsNeverContainUrlsHeadersOrPaths() = runBlocking {
        val content = testBytes(64 * 1024)
        handler = { exchange, _ -> respond(exchange, 200, content) }

        val startResult = store.startDownload(startArgs())
        awaitEvent("verified", "1")
        val listResult = store.listDownloads()

        val maps = mutableListOf<Map<*, *>>()
        if (startResult is BloodDownloadCallResult.Success) maps += startResult.value
        if (listResult is BloodDownloadCallResult.Success) {
            maps += listResult.value
            val rows = listResult.value["downloads"] as? List<*>
            rows?.forEach { if (it is Map<*, *>) maps += it }
        }
        synchronized(events) { maps += events }

        val forbiddenKeys = setOf("url", "uri", "headers", "path", "file", "location")
        for (map in maps) {
            for ((key, value) in map) {
                assertFalse("forbidden key $key in $map", key.toString().lowercase() in forbiddenKeys)
                if (value is String) {
                    assertFalse("url leak in $map", value.contains("http"))
                    assertFalse("host leak in $map", value.contains("127.0.0.1"))
                    assertFalse("path leak in $map", value.contains(root.absolutePath))
                    assertFalse("slash leak in $map", value.contains("/"))
                }
            }
        }

        val allowedEventKeys = setOf(
            "jobId", "attempt", "action", "bytes", "totalBytes", "error", "retryAfterMs",
        )
        synchronized(events) {
            assertTrue(events.isNotEmpty())
            for (event in events) {
                assertTrue("unexpected event keys ${event.keys}", event.keys.all { it in allowedEventKeys })
            }
        }
    }
}
