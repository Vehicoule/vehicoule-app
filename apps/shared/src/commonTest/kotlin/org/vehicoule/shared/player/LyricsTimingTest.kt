package org.vehicoule.shared.player

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class LyricsTimingTest {
    @Test
    fun sortsRepeatedTimestampsAndAppliesOffset() {
        val lines = parseTimedLyrics(
            """
            [00:30.2]Coda
            [00:01.50][00:14]Refrain
            [ar:Artist]
            [00:04.007]Words [01:00] in lyrics
            [offset:-250]
            """.trimIndent(),
        )
        assertEquals(listOf(1_250L, 3_757L, 13_750L, 29_950L), lines.map(TimedLyric::positionMs))
        assertEquals(listOf("Refrain", "Words [01:00] in lyrics", "Refrain", "Coda"), lines.map(TimedLyric::text))
        assertEquals(-1, lines.activeLineAt(1_249))
        assertEquals(0, lines.activeLineAt(1_250))
        assertEquals(2, lines.activeLineAt(20_000))
        assertEquals(3, lines.activeLineAt(30_000))
    }

    @Test
    fun skipsInvalidTimestampsAndKeepsTimedLineBreaks() {
        assertTrue(parseTimedLyrics("No timestamp\n[00:60]Invalid").isEmpty())
        val lines = parseTimedLyrics("[00:00.2]First\n[00:01]\n[offset:-500]")
        assertEquals(listOf(TimedLyric(0, "First"), TimedLyric(500, "")), lines)
    }
}
