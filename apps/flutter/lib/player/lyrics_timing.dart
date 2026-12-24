import 'dart:convert' show LineSplitter;
import 'dart:math' as math;

/// Source and expansion bounds mirroring the Blood core's `core/lrc.blood`
/// (`MAX_SOURCE_BYTES`, `MAX_TIMESTAMPS_PER_LINE`, `MAX_LINES`,
/// `MAX_WORDS_PER_LINE`, `MAX_WORDS_TOTAL`) so adversarial LRC input cannot
/// expand without bound in the UI parser either.
const maxSourceBytes = 262144;
const maxTimestampsPerLine = 32;
const maxLines = 4096;
const maxWordsPerLine = 1024;
const maxWordsTotal = 65536;

/// One word of a lyric line with its own absolute start time on the shared
/// timeline, in milliseconds. Matches the Blood core's `LyricWord`.
class TimedWord {
  const TimedWord({required this.positionMs, required this.text});

  final int positionMs;
  final String text;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TimedWord && positionMs == other.positionMs && text == other.text;

  @override
  int get hashCode => Object.hash(positionMs, text);

  @override
  String toString() => 'TimedWord(positionMs: $positionMs, text: $text)';
}

/// One timestamped line parsed from LRC synced lyrics.
///
/// [words] carries the enhanced-LRC word-level timings (`<mm:ss.xx>` tags).
/// An empty list means the line has no per-word timings and must be rendered
/// with line-level styling only.
class TimedLyric {
  const TimedLyric({required this.positionMs, required this.text, this.words = const []});

  final int positionMs;
  final String text;
  final List<TimedWord> words;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TimedLyric &&
          positionMs == other.positionMs &&
          text == other.text &&
          _wordsEqual(words, other.words);

  static bool _wordsEqual(List<TimedWord> a, List<TimedWord> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(positionMs, text, Object.hashAll(words));

  @override
  String toString() => 'TimedLyric(positionMs: $positionMs, text: $text, words: $words)';
}

final _lyricOffset = RegExp(
  r'^\s*\[offset:([+-]?\d+)\]\s*$',
  multiLine: true,
  caseSensitive: false,
);
final _lyricTimestamp = RegExp(r'\[(\d{1,5}):([0-5]?\d)(?:[.:](\d{1,3}))?\]');

/// Matches one enhanced-LRC word timestamp `<mm:ss.xx>` exactly at a given
/// offset. Same grammar as the line-level `[mm:ss.xx]` tag but with angle
/// brackets, mirroring the Blood core's `parse_tag(text, i, '<', '>')`:
/// 1-5 minute digits, `:`, 1-2 second digits worth at most 59, an optional
/// `.` or `:` fraction of 1-3 digits right-padded to milliseconds, then `>`.
final _wordTag = RegExp(r'<(\d{1,5}):([0-5]?\d)(?:[.:](\d{1,3}))?>');

/// One scanned word tag: byte span within the line text and raw milliseconds.
class _WordTagSpan {
  const _WordTagSpan(this.start, this.end, this.ms);

  final int start;
  final int end;
  final int ms;
}

/// Scans [text] for valid `<mm:ss.xx>` word tags, mirroring the Blood core's
/// `parse_words` tag scan: at each `<` the tag grammar is matched exactly at
/// that position; on mismatch the scan advances by one code unit so malformed
/// `<...>` groups stay literal and scanning continues inside them.
List<_WordTagSpan> _scanWordTags(String text) {
  final tags = <_WordTagSpan>[];
  final n = text.length;
  var i = 0;
  while (i < n) {
    if (text.codeUnitAt(i) == 0x3C) {
      // '<'
      final match = _wordTag.matchAsPrefix(text, i);
      if (match != null) {
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        final fraction = int.parse((match.group(3) ?? '').padRight(3, '0'));
        tags.add(_WordTagSpan(i, match.end, (minutes * 60 + seconds) * 1000 + fraction));
        i = match.end;
      } else {
        i++;
      }
    } else {
      i++;
    }
  }
  return tags;
}

/// Shifts [startMs] by [offsetMs], clamping at 0 so extreme negative offsets
/// neither wrap nor produce negative times. Mirrors the Blood core's
/// `apply_offset` (Dart ints are arbitrary-precision so the upper saturation
/// at `u64.MAX` is a no-op here).
int _applyOffset(int startMs, int offsetMs) {
  final shifted = startMs + offsetMs;
  return shifted < 0 ? 0 : shifted;
}

/// The result of parsing word sync for one line: the display text with valid
/// word tags stripped, the parsed words sorted stably by start time, and how
/// many emitted word entries they cost against the total budget.
class _WordSync {
  const _WordSync(this.text, this.words, this.count);

  final String text;
  final List<TimedWord> words;
  final int count;
}

/// Word sync for one line text, mirroring the Blood core's `parse_words`.
///
/// Valid `<mm:ss.xx>` tags are stripped from the display text and each starts
/// a word at its absolute, offset-shifted time; a word's text is the trimmed
/// segment up to the next valid tag, and empty segments produce no word. Text
/// before the first tag and malformed `<...>` groups stay literal. Falls back
/// to the literal text with no words when there are no tags, when the line
/// exceeds [maxWordsPerLine] tags, or when the remaining [budget] cannot cover
/// [copies] replications of the line.
_WordSync _parseWords(String text, int offset, int copies, int budget) {
  final tags = _scanWordTags(text);
  if (tags.isEmpty || tags.length > maxWordsPerLine || tags.length > budget ~/ copies) {
    return _WordSync(text, const [], 0);
  }

  final parts = <String>[];
  final words = <TimedWord>[];
  final count = tags.length;
  var cursor = 0;
  final n = text.length;
  for (var k = 0; k < count; k++) {
    final tag = tags[k];
    parts.add(text.substring(cursor, tag.start));
    cursor = tag.end;
    final segEnd = k + 1 < count ? tags[k + 1].start : n;
    final segment = text.substring(tag.end, segEnd).trim();
    if (segment.isNotEmpty) {
      words.add(TimedWord(positionMs: _applyOffset(tag.ms, offset), text: segment));
    }
  }
  parts.add(text.substring(cursor, n));
  final joined = parts.join().trim();

  // Stable sort by start time, matching the Blood core's `Lyrics.new`.
  final indexed = [for (var i = 0; i < words.length; i++) (word: words[i], order: i)];
  indexed.sort((a, b) {
    final byTime = a.word.positionMs.compareTo(b.word.positionMs);
    return byTime != 0 ? byTime : a.order.compareTo(b.order);
  });
  final sorted = [for (final entry in indexed) entry.word];

  return _WordSync(joined, sorted, words.length * copies);
}

/// Parses LRC synced lyrics into chronologically sorted [TimedLyric] entries.
///
/// Supports repeated leading timestamps (`[00:01.50][00:14]Refrain`), optional
/// centisecond/millisecond fractions with `.` or `:`, global `[offset:±ms]`,
/// empty-text timed breaks (`[00:30.00]`), and enhanced-LRC word timestamps
/// (`<mm:ss.xx>`) parsed per line within the same bounds as the Blood core.
/// Preserves source order for identical timestamps. Sources larger than
/// [maxSourceBytes] yield no entries; at most [maxLines] lines and
/// [maxTimestampsPerLine] timestamps per source line are emitted.
List<TimedLyric> parseTimedLyrics(String source) {
  if (source.length > maxSourceBytes) return const [];

  final offsetMatch = _lyricOffset.firstMatch(source);
  final offset = offsetMatch == null ? 0 : (int.tryParse(offsetMatch.group(1)!) ?? 0);

  final entries = <(TimedLyric lyric, int order)>[];
  var order = 0;
  var wordBudget = maxWordsTotal;
  var emittedLines = 0;

  for (final line in const LineSplitter().convert(source)) {
    if (emittedLines >= maxLines) break;
    final content = line.trim();
    if (content.isEmpty) continue;
    var end = 0;
    final timestamps = <RegExpMatch>[];
    for (final match in _lyricTimestamp.allMatches(content)) {
      if (match.start != end) break;
      if (timestamps.length >= maxTimestampsPerLine) break;
      timestamps.add(match);
      end = match.end;
    }
    if (timestamps.isEmpty) continue;
    final copies = math.min(timestamps.length, maxLines - emittedLines);
    final text = content.substring(end).trim();
    final sync = _parseWords(text, offset, copies, wordBudget);
    wordBudget -= sync.count;
    if (wordBudget < 0) wordBudget = 0;
    for (var k = 0; k < copies; k++) {
      final timestamp = timestamps[k];
      final minutes = int.parse(timestamp.group(1)!);
      final seconds = int.parse(timestamp.group(2)!);
      final fraction = int.parse((timestamp.group(3) ?? '').padRight(3, '0'));
      final raw = (minutes * 60 + seconds) * 1000 + fraction + offset;
      entries.add((
        TimedLyric(positionMs: raw < 0 ? 0 : raw, text: sync.text, words: sync.words),
        order++,
      ));
      emittedLines++;
    }
  }

  entries.sort((a, b) {
    final byTime = a.$1.positionMs.compareTo(b.$1.positionMs);
    return byTime != 0 ? byTime : a.$2.compareTo(b.$2);
  });
  return [for (final entry in entries) entry.$1];
}

/// Returns the index of the latest line whose [TimedLyric.positionMs] is
/// less than or equal to [positionMs], or `-1` when [positionMs] precedes the
/// first timestamp (or [lines] is empty).
int activeLyricIndexAt(List<TimedLyric> lines, int positionMs) {
  var low = 0;
  var high = lines.length;
  while (low < high) {
    final index = low + ((high - low) >> 1);
    if (lines[index].positionMs <= positionMs) {
      low = index + 1;
    } else {
      high = index;
    }
  }
  return low - 1;
}

/// Returns the index of the latest word whose [TimedWord.positionMs] is less
/// than or equal to [positionMs], or `-1` when no word has started yet (or
/// [words] is empty). Mirrors the Blood core's `Lyrics.word_at` binary search
/// over words sorted by start time. Among equal starts the last in sorted
/// order wins, matching the line-level `activeLyricIndexAt` semantics.
int activeWordIndexAt(List<TimedWord> words, int positionMs) {
  var low = 0;
  var high = words.length;
  while (low < high) {
    final index = low + ((high - low) >> 1);
    if (words[index].positionMs <= positionMs) {
      low = index + 1;
    } else {
      high = index;
    }
  }
  return low - 1;
}
