import 'dart:convert' show LineSplitter;

/// One timestamped line parsed from LRC synced lyrics.
class TimedLyric {
  const TimedLyric({required this.positionMs, required this.text});

  final int positionMs;
  final String text;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TimedLyric && positionMs == other.positionMs && text == other.text;

  @override
  int get hashCode => Object.hash(positionMs, text);

  @override
  String toString() => 'TimedLyric(positionMs: $positionMs, text: $text)';
}

final _lyricOffset = RegExp(
  r'^\s*\[offset:([+-]?\d+)\]\s*$',
  multiLine: true,
  caseSensitive: false,
);
final _lyricTimestamp = RegExp(r'\[(\d{1,5}):([0-5]?\d)(?:[.:](\d{1,3}))?\]');

/// Parses LRC synced lyrics into chronologically sorted [TimedLyric] entries.
///
/// Supports repeated leading timestamps (`[00:01.50][00:14]Refrain`), optional
/// centisecond/millisecond fractions with `.` or `:`, global `[offset:±ms]`,
/// and empty-text timed breaks (`[00:30.00]`). Preserves source order for
/// identical timestamps.
List<TimedLyric> parseTimedLyrics(String source) {
  final offsetMatch = _lyricOffset.firstMatch(source);
  final offset = offsetMatch == null ? 0 : (int.tryParse(offsetMatch.group(1)!) ?? 0);

  final entries = <(TimedLyric lyric, int order)>[];
  var order = 0;

  for (final line in const LineSplitter().convert(source)) {
    final content = line.trim();
    if (content.isEmpty) continue;
    var end = 0;
    final timestamps = <RegExpMatch>[];
    for (final match in _lyricTimestamp.allMatches(content)) {
      if (match.start != end) break;
      timestamps.add(match);
      end = match.end;
    }
    if (timestamps.isEmpty) continue;
    final text = content.substring(end).trim();
    for (final timestamp in timestamps) {
      final minutes = int.parse(timestamp.group(1)!);
      final seconds = int.parse(timestamp.group(2)!);
      final fraction = int.parse((timestamp.group(3) ?? '').padRight(3, '0'));
      final raw = (minutes * 60 + seconds) * 1000 + fraction + offset;
      entries.add((TimedLyric(positionMs: raw < 0 ? 0 : raw, text: text), order++));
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
