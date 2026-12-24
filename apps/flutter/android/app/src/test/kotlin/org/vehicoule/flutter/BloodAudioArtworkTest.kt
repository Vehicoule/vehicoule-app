package org.vehicoule.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Focused JVM tests for the Android OS artwork pipeline in [BloodAudioBridge]:
 * input capping, off-UI downsample math, replacement/clear decisions and the
 * stale-load fence. Android graphics itself is not exercised here (no
 * Robolectric in this module); the decode wrapper only wires these pure
 * helpers to BitmapFactory.
 */
class BloodAudioArtworkTest {

    @Test
    fun inputCapAcceptsOnlyPositiveBoundedPayloads() {
        assertFalse(artworkInputAccepted(0))
        assertFalse(artworkInputAccepted(-1))
        assertTrue(artworkInputAccepted(1))
        assertTrue(artworkInputAccepted(MAX_ARTWORK_INPUT_BYTES))
        assertFalse(artworkInputAccepted(MAX_ARTWORK_INPUT_BYTES + 1))
    }

    @Test
    fun decodedPixelsCeilDividePerAxis() {
        assertEquals(12L, artworkDecodedPixels(4, 3, 1))
        assertEquals(4L, artworkDecodedPixels(4, 3, 2))
        assertEquals(2L, artworkDecodedPixels(4, 3, 3))
        assertEquals(1L, artworkDecodedPixels(4, 3, 8))
    }

    @Test
    fun decodeSampleSizeKeepsQualityForReasonableImages() {
        assertEquals(1, artworkDecodeSampleSize(300, 200))
        assertEquals(1, artworkDecodeSampleSize(512, 512))
        assertEquals(1, artworkDecodeSampleSize(513, 513))
        assertEquals(2, artworkDecodeSampleSize(1024, 1024))
        assertEquals(2, artworkDecodeSampleSize(1025, 1025))
        assertEquals(4, artworkDecodeSampleSize(2048, 2048))
        assertEquals(4, artworkDecodeSampleSize(4000, 3000))

        // Both decoded axes stay >= maxDimension when the source is large enough.
        val sample = artworkDecodeSampleSize(4000, 3000)
        assertTrue(4000 / sample >= MAX_ARTWORK_DIMENSION)
        assertTrue(3000 / sample >= MAX_ARTWORK_DIMENSION)
    }

    @Test
    fun decodeSampleSizeRejectsInvalidGeometry() {
        assertEquals(1, artworkDecodeSampleSize(0, 100))
        assertEquals(1, artworkDecodeSampleSize(100, 0))
        assertEquals(1, artworkDecodeSampleSize(-4, 100))
        assertEquals(1, artworkDecodeSampleSize(100, 100, maxDimension = 0))
        assertEquals(1, artworkDecodeSampleSize(100, 100, maxPixels = 0L))
    }

    @Test
    fun decodeSampleSizeIsPowerOfTwoAndRespectsPixelBudget() {
        val sizes = listOf(1, 100, 512, 513, 1000, 4096, 100_000, 1_000_000)
        for (w in sizes) {
            for (h in sizes) {
                val sample = artworkDecodeSampleSize(w, h)
                assertTrue("sample=$sample for ${w}x$h", sample >= 1)
                assertEquals("sample=$sample for ${w}x$h", 0, sample and (sample - 1))
                assertTrue(
                    "decode pixels for ${w}x$h at sample $sample",
                    artworkDecodedPixels(w, h, sample.toLong()) <= MAX_ARTWORK_DECODE_PIXELS,
                )
            }
        }

        // Panorama: the quality loop alone would decode 10M pixels; the pixel
        // budget raises the sample to bound transient memory.
        assertEquals(2, artworkDecodeSampleSize(100_000, 100))

        // Decompression bomb: decode stays within the budget.
        val bomb = artworkDecodeSampleSize(1_000_000, 1_000_000)
        assertTrue(
            artworkDecodedPixels(1_000_000, 1_000_000, bomb.toLong()) <= MAX_ARTWORK_DECODE_PIXELS,
        )

        // A custom tight budget forces a larger sample than quality alone.
        val tight = artworkDecodeSampleSize(4000, 3000, maxPixels = 1000L)
        assertTrue(tight >= 4)
        assertTrue(artworkDecodedPixels(4000, 3000, tight.toLong()) <= 1000L)
    }

    @Test
    fun fitDimensionsKeepSmallImagesUntouched() {
        assertEquals(300 to 200, artworkFitDimensions(300, 200))
        assertEquals(512 to 512, artworkFitDimensions(512, 512))
        assertEquals(1 to 1, artworkFitDimensions(1, 1))
    }

    @Test
    fun fitDimensionsDownscaleToMaxEdgePreservingAspect() {
        assertEquals(512 to 384, artworkFitDimensions(1000, 750))
        assertEquals(384 to 512, artworkFitDimensions(750, 1000))
        assertEquals(512 to 512, artworkFitDimensions(513, 513))
        assertEquals(512 to 5, artworkFitDimensions(10_000, 100))
        assertEquals(5 to 512, artworkFitDimensions(100, 10_000))
        assertEquals(1 to 512, artworkFitDimensions(1, 10_000))
        assertEquals(512 to 1, artworkFitDimensions(10_000, 1))
    }

    @Test
    fun fitDimensionsRejectInvalidGeometry() {
        assertEquals(0 to 0, artworkFitDimensions(0, 100))
        assertEquals(0 to 0, artworkFitDimensions(100, 0))
        assertEquals(0 to 0, artworkFitDimensions(-1, 5))
        assertEquals(0 to 0, artworkFitDimensions(100, 100, maxDimension = 0))
    }

    @Test
    fun fitDimensionsNeverExceedMaxEdge() {
        val sizes = listOf(1, 2, 100, 511, 512, 513, 1000, 4096, 100_000)
        for (w in sizes) {
            for (h in sizes) {
                val (outW, outH) = artworkFitDimensions(w, h)
                assertTrue("outW=$outW for ${w}x$h", outW in 1..MAX_ARTWORK_DIMENSION)
                assertTrue("outH=$outH for ${w}x$h", outH in 1..MAX_ARTWORK_DIMENSION)
                if (w > MAX_ARTWORK_DIMENSION || h > MAX_ARTWORK_DIMENSION) {
                    assertEquals("max edge for ${w}x$h", MAX_ARTWORK_DIMENSION, maxOf(outW, outH))
                } else {
                    assertEquals(w to h, outW to outH)
                }
            }
        }
    }

    @Test
    fun noArtworkKeyKeepsSameTrackAndClearsReplacedTrack() {
        assertEquals(
            ArtworkUpdate.KEEP,
            decideArtworkUpdate("a", null, "a", hasArtworkKey = false, newBytes = null),
        )
        assertEquals(
            ArtworkUpdate.CLEAR,
            decideArtworkUpdate("a", byteArrayOf(1), "b", hasArtworkKey = false, newBytes = null),
        )
        assertEquals(
            ArtworkUpdate.CLEAR,
            decideArtworkUpdate(null, null, "a", hasArtworkKey = false, newBytes = null),
        )
    }

    @Test
    fun missingEmptyOrOversizedBytesClearInsteadOfDecoding() {
        val valid = byteArrayOf(1, 2, 3)
        assertEquals(
            ArtworkUpdate.CLEAR,
            decideArtworkUpdate("a", valid, "a", hasArtworkKey = true, newBytes = null),
        )
        assertEquals(
            ArtworkUpdate.CLEAR,
            decideArtworkUpdate("a", valid, "a", hasArtworkKey = true, newBytes = byteArrayOf()),
        )
        assertEquals(
            ArtworkUpdate.CLEAR,
            decideArtworkUpdate(
                "a",
                valid,
                "a",
                hasArtworkKey = true,
                newBytes = ByteArray(MAX_ARTWORK_INPUT_BYTES + 1),
            ),
        )
        assertEquals(
            ArtworkUpdate.CLEAR,
            decideArtworkUpdate("a", valid, "b", hasArtworkKey = true, newBytes = null),
        )
    }

    @Test
    fun validBytesDecodeOnReplacementOrChangeAndKeepWhenIdentical() {
        val valid = byteArrayOf(1, 2, 3)

        // New track with artwork: decode (even when bytes match the old track's).
        assertEquals(
            ArtworkUpdate.DECODE,
            decideArtworkUpdate("a", valid, "b", hasArtworkKey = true, newBytes = valid),
        )
        // Same track, first artwork: decode.
        assertEquals(
            ArtworkUpdate.DECODE,
            decideArtworkUpdate("a", null, "a", hasArtworkKey = true, newBytes = valid),
        )
        // Same track, identical bytes (resume): keep, no redundant decode.
        assertEquals(
            ArtworkUpdate.KEEP,
            decideArtworkUpdate("a", valid, "a", hasArtworkKey = true, newBytes = byteArrayOf(1, 2, 3)),
        )
        // Same track, changed bytes: decode the replacement.
        assertEquals(
            ArtworkUpdate.DECODE,
            decideArtworkUpdate("a", valid, "a", hasArtworkKey = true, newBytes = byteArrayOf(9)),
        )
        // Fresh bridge (no identity yet) with artwork: decode.
        assertEquals(
            ArtworkUpdate.DECODE,
            decideArtworkUpdate(null, null, "a", hasArtworkKey = true, newBytes = valid),
        )
    }

    @Test
    fun fenceAppliesOnlyTheLatestLoadForTheSameIdentity() {
        val fence = ArtworkLoadFence()
        val first = fence.begin("a")
        assertTrue(fence.isCurrent(first, "a"))
        assertEquals("a", fence.currentIdentity())

        // Replacement fences the in-flight first load.
        val second = fence.begin("b")
        assertFalse(fence.isCurrent(first, "a"))
        assertFalse(fence.isCurrent(first, "b"))
        assertTrue(fence.isCurrent(second, "b"))
        assertFalse(fence.isCurrent(second, "a"))
    }

    @Test
    fun fenceInvalidateRejectsLateResults() {
        val fence = ArtworkLoadFence()
        val token = fence.begin("a")
        fence.invalidate()
        assertFalse(fence.isCurrent(token, "a"))
        assertNull(fence.currentIdentity())

        // A new load after invalidation gets a fresh, higher token.
        val next = fence.begin("a")
        assertTrue(next > token)
        assertTrue(fence.isCurrent(next, "a"))
        assertFalse(fence.isCurrent(token, "a"))
    }

    @Test
    fun fenceTokensIncreaseMonotonically() {
        val fence = ArtworkLoadFence()
        var previous = 0L
        repeat(50) { index ->
            val token = fence.begin("track-$index")
            assertTrue(token > previous)
            previous = token
            fence.invalidate()
        }
    }
}
