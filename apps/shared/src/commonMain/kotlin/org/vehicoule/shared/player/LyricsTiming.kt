package org.vehicoule.shared.player

internal data class TimedLyric(val positionMs: Long, val text: String)

private val lyricOffset = Regex("""(?im)^\s*\[offset:([+-]?\d+)]\s*$""")
private val lyricTimestamp = Regex("""\[(\d{1,5}):([0-5]?\d)(?:[.:](\d{1,3}))?]""")

internal fun parseTimedLyrics(source: String): List<TimedLyric> {
    val offset = lyricOffset.find(source)?.groupValues?.get(1)?.toIntOrNull() ?: 0
    return buildList {
        for (line in source.lineSequence()) {
            val content = line.trim()
            var end = 0
            val timestamps = lyricTimestamp.findAll(content).takeWhile { match ->
                val isLeading = match.range.first == end
                if (isLeading) end = match.range.last + 1
                isLeading
            }.toList()
            if (timestamps.isEmpty()) continue
            val text = content.substring(end).trim()
            for (timestamp in timestamps) {
                val minutes = timestamp.groupValues[1].toLong()
                val seconds = timestamp.groupValues[2].toLong()
                val fraction = timestamp.groupValues[3].padEnd(3, '0').toLong()
                val position = (minutes * 60 + seconds) * 1_000 + fraction + offset
                add(TimedLyric(position.coerceAtLeast(0), text))
            }
        }
    }.sortedBy(TimedLyric::positionMs)
}

internal fun List<TimedLyric>.activeLineAt(positionMs: Long): Int {
    var low = 0
    var high = size
    while (low < high) {
        val index = low + (high - low) / 2
        if (this[index].positionMs <= positionMs) low = index + 1 else high = index
    }
    return low - 1
}
