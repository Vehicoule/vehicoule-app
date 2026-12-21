package org.vehicoule.flutter

import java.io.File
import java.io.IOException
import java.nio.file.Files
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.vehicoule.ffi.FfiAudioTags

class AudioImportTest {
    @Test
    fun ordinalsAcceptNumberAndTotalWithoutInventingMissingPositions() {
        assertEquals(2u, audioOrdinal(" 02 / 4"))
        assertEquals(12u, audioOrdinal("12"))
        for (invalid in listOf(null, "", "0/2", "-1", "CD 1", "4294967296")) {
            assertEquals(null, audioOrdinal(invalid))
        }
    }

    @Test
    fun onlyCompleteValidatedCopiesSurviveAndDuplicatesShareOneFile() = runBlocking {
        withTimeout(5_000) {
            val root = Files.createTempDirectory("audio").toFile().canonicalFile
            try {
                val tags = FfiAudioTags("Title", "Artist", 123uL, "Live", "Band", 2u, 3u, null)
                val bytes = byteArrayOf(1, 2, 3)
                val ids = mutableListOf<String>()
                suspend fun copy(limit: Long = 3, valid: Boolean = true, fail: Boolean = false) =
                    copyAudio(bytes.inputStream(), root, { tags.takeIf { valid } }, limit) { id, metadata ->
                        assertEquals(tags, metadata)
                        assertTrue(File(root, id).readBytes().contentEquals(bytes))
                        if (fail) throw IOException("registration")
                        ids.add(id)
                    }
                val blocked = File(root, "blocked").apply { writeBytes(bytes) }
                for (directory in listOf(blocked, File(root, "."))) {
                    val result = copyAudio(bytes.inputStream(), directory, { tags }) { _, _ ->
                        error("Invalid destination reached registration")
                    }
                    assertEquals(AudioImportResult.FAILED, result)
                }
                assertTrue(blocked.delete())
                assertEquals(AudioImportResult.FAILED, copy(limit = 2))
                assertEquals(AudioImportResult.INVALID_AUDIO, copy(valid = false))
                assertTrue(runCatching { copy(fail = true) }.exceptionOrNull() is IOException)
                assertTrue(root.list()!!.isEmpty())
                repeat(2) { assertEquals(AudioImportResult.IMPORTED, copy()) }
                assertTrue(runCatching { copy(fail = true) }.exceptionOrNull() is IOException)
                assertEquals(ids.first(), ids.last())
                assertEquals(ids.first(), root.list()!!.single())
            } finally {
                root.deleteRecursively()
            }
        }
    }

    @Test
    fun readEmbeddedPictureRejectsEmptyOversizeAndFailsSoftOnErrors() {
        val valid = byteArrayOf(1, 2, 3)
        assertTrue(readEmbeddedPicture { valid }.contentEquals(valid))
        assertEquals(null, readEmbeddedPicture { null })
        assertEquals(null, readEmbeddedPicture { ByteArray(0) })
        assertEquals(null, readEmbeddedPicture { ByteArray(MAX_EMBEDDED_ART_BYTES + 1) })
        assertEquals(null, readEmbeddedPicture { throw RuntimeException("corrupt tag") })
        assertEquals(null, readEmbeddedPicture { throw OutOfMemoryError("huge picture") })
        assertEquals(null, readEmbeddedPicture { throw StackOverflowError("deep atom") })
    }
}
