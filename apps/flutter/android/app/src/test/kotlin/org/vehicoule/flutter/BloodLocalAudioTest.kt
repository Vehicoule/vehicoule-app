package org.vehicoule.flutter

import java.io.File
import java.io.InputStream
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BloodLocalAudioTest {
    @Test
    fun canonicalIdsCoverTheWholeU64RangeAndRejectOtherNotation() {
        assertEquals("0", canonicalBloodLocalFileId("0"))
        assertEquals("1", canonicalBloodLocalFileId("1"))
        assertEquals("18446744073709551615", canonicalBloodLocalFileId("18446744073709551615"))
        for (invalid in listOf(
            null,
            1L,
            "",
            "00",
            "01",
            "+1",
            "-1",
            " 1",
            "1 ",
            "1\n",
            "1.0",
            "../1",
            "18446744073709551616",
        )) {
            assertNull("invalid ID: $invalid", canonicalBloodLocalFileId(invalid))
        }
    }

    @Test
    fun fallbackTitleAndMimeNeverTrustSourcePaths() {
        assertEquals("Song.mp3", bloodLocalAudioFallbackTitle("../Music/Song.mp3"))
        assertEquals("Song.mp3", bloodLocalAudioFallbackTitle("..\\Music\\Song.mp3"))
        assertEquals("Audio", bloodLocalAudioFallbackTitle(null))
        assertEquals("Audio", bloodLocalAudioFallbackTitle(".."))
        assertTrue(bloodLocalAudioMimeAccepted("audio/mpeg"))
        assertTrue(bloodLocalAudioMimeAccepted(" AUDIO/OGG "))
        assertTrue(bloodLocalAudioMimeAccepted(null))
        assertFalse(bloodLocalAudioMimeAccepted("video/mp4"))
        assertFalse(bloodLocalAudioMimeAccepted(""))
    }

    @Test
    fun copyReturnsOnlyBoundedStagingMetadataAndPlatformDigest() = runBlocking {
        val root = Files.createTempDirectory("blood-local-copy").toFile()
        try {
            val bytes = "abc".toByteArray(Charsets.UTF_8)
            val readSizes = mutableListOf<Int>()
            val input = object : InputStream() {
                private val delegate = bytes.inputStream()
                override fun read(): Int = delegate.read()
                override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                    readSizes += length
                    return delegate.read(buffer, offset, length)
                }
            }
            var staged: File? = null
            val result = copyBloodLocalAudio(input, root, { file ->
                staged = file
                assertTrue(file.readBytes().contentEquals(bytes))
                BloodLocalAudioMetadata("Title", "", "Album", 1_234L)
            }, maxBytes = bytes.size.toLong())
            val staging = staged ?: error("inspector was not called")
            assertEquals(bytes.size.toLong(), result.size)
            assertEquals(1_234L, result.durationMs)
            assertEquals("Title", result.title)
            assertEquals("", result.artist)
            assertEquals("Album", result.album)
            assertEquals(
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                result.sha256,
            )
            assertTrue(result.fileName.endsWith(".part"))
            assertEquals(result.fileName, staging.name)
            assertEquals(
                File(File(root, "offline-v1"), "incoming").canonicalFile,
                staging.parentFile?.canonicalFile,
            )
            assertTrue(staging.isFile)
            assertTrue(readSizes.isNotEmpty())
            assertTrue(readSizes.all { it <= BLOOD_LOCAL_AUDIO_BUFFER_BYTES })
            assertEquals(
                setOf("fileName", "title", "artist", "album", "durationMs", "size", "sha256"),
                result.toMap().keys,
            )
            assertFalse(result.toMap().toString().contains(root.absolutePath))
            assertEquals(256L * 1024L * 1024L, BLOOD_LOCAL_AUDIO_MAX_BYTES)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun invalidOrOversizeCopiesLeaveNoStagingFile() = runBlocking {
        val root = Files.createTempDirectory("blood-local-invalid").toFile()
        try {
            val incoming = File(File(root, "offline-v1"), "incoming")
            expectInvalid {
                copyBloodLocalAudio(byteArrayOf(1, 2, 3, 4).inputStream(), root, {
                    BloodLocalAudioMetadata("Title", "", "", 1L)
                }, maxBytes = 3L)
            }
            assertEquals(0, incoming.list()?.size ?: 0)
            expectInvalid {
                copyBloodLocalAudio(byteArrayOf(1).inputStream(), root, { null })
            }
            assertEquals(0, incoming.list()?.size ?: 0)
            expectInvalid {
                copyBloodLocalAudio(byteArrayOf(1).inputStream(), root, {
                    BloodLocalAudioMetadata("Title", "", "", 0L)
                })
            }
            assertEquals(0, incoming.list()?.size ?: 0)
            expectInvalid {
                copyBloodLocalAudio(ByteArray(0).inputStream(), root, {
                    BloodLocalAudioMetadata("Title", "", "", 1L)
                })
            }
            assertEquals(0, incoming.list()?.size ?: 0)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun playbackResolutionRejectsTraversalMissingNonRegularAndSymlinkFiles() {
        val root = Files.createTempDirectory("blood-local-playback").toFile()
        try {
            val files = File(File(root, "offline-v1"), "files").apply { mkdirs() }
            val valid = File(files, "42.bin").apply { writeBytes(byteArrayOf(1, 2, 3)) }
            assertEquals(valid.canonicalFile, resolveBloodLocalAudioFile(root, "42"))
            assertNull(resolveBloodLocalAudioFile(root, "042"))
            assertNull(resolveBloodLocalAudioFile(root, "../42"))
            assertNull(resolveBloodLocalAudioFile(root, "43"))
            assertNull(resolveBloodLocalAudioFile(root, 42L))
            File(files, "44.bin").apply { mkdir() }
            assertNull(resolveBloodLocalAudioFile(root, "44"))

            val outside = File(root, "outside.bin").apply { writeBytes(byteArrayOf(9)) }
            val link = File(files, "45.bin")
            Files.createSymbolicLink(link.toPath(), outside.toPath())
            assertNull(resolveBloodLocalAudioFile(root, "45"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun incomingDirectoryRejectsSymlinkInsteadOfWritingThroughIt() {
        val root = Files.createTempDirectory("blood-local-incoming").toFile()
        try {
            val offline = File(root, "offline-v1").apply { mkdirs() }
            val outside = File(root, "outside").apply { mkdir() }
            Files.createSymbolicLink(File(offline, "incoming").toPath(), outside.toPath())
            assertNull(ensureBloodLocalAudioIncomingDirectory(root))
            assertEquals(0, outside.list()?.size ?: 0)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun cancellationDuringBlockedReadDeletesOnlyThePendingStagingFile() = runBlocking {
        val root = Files.createTempDirectory("blood-local-cancel").toFile()
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val input = object : InputStream() {
            private val delegate = byteArrayOf(1).inputStream()
            override fun read(): Int = delegate.read()
            override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                started.countDown()
                release.await(5, TimeUnit.SECONDS)
                return delegate.read(buffer, offset, length)
            }
        }
        val job = launch(Dispatchers.Default) {
            copyBloodLocalAudio(input, root, {
                BloodLocalAudioMetadata("Title", "", "", 1L)
            })
        }
        try {
            assertTrue(started.await(5, TimeUnit.SECONDS))
            val incoming = File(File(root, "offline-v1"), "incoming")
            val sibling = File(incoming, "keep.part").apply { writeBytes(byteArrayOf(7)) }
            job.cancel()
            withTimeout(1_000) { job.join() }
            assertTrue(job.isCancelled)
            assertTrue(sibling.isFile)
            assertEquals(1, incoming.list()?.size ?: 0)
        } finally {
            release.countDown()
            withContext(NonCancellable) { job.join() }
            root.deleteRecursively()
        }
    }

    private suspend fun expectInvalid(block: suspend () -> Unit) {
        try {
            block()
        } catch (_: InvalidBloodLocalAudioException) {
            return
        }
        throw AssertionError("expected invalid_audio")
    }
}
