import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/player/lyrics_timing.dart';

void main() {
  group('TimedWord', () {
    test('equality, hashCode and toString', () {
      const a = TimedWord(positionMs: 1000, text: 'hello');
      const b = TimedWord(positionMs: 1000, text: 'hello');
      const c = TimedWord(positionMs: 2000, text: 'hello');
      const d = TimedWord(positionMs: 1000, text: 'world');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
      expect(a, isNot(d));
      expect(a.toString(), 'TimedWord(positionMs: 1000, text: hello)');
    });
  });

  group('TimedLyric word equality', () {
    test('lines with equal words are equal; differing words are not', () {
      const words = [TimedWord(positionMs: 100, text: 'a')];
      const sameWords = [TimedWord(positionMs: 100, text: 'a')];
      const otherWords = [TimedWord(positionMs: 200, text: 'a')];
      expect(
        const TimedLyric(positionMs: 0, text: 'x', words: words),
        const TimedLyric(positionMs: 0, text: 'x', words: sameWords),
      );
      expect(
        const TimedLyric(positionMs: 0, text: 'x', words: words),
        isNot(const TimedLyric(positionMs: 0, text: 'x', words: otherWords)),
      );
      expect(
        const TimedLyric(positionMs: 0, text: 'x'),
        const TimedLyric(positionMs: 0, text: 'x', words: []),
      );
      expect(
        const TimedLyric(positionMs: 0, text: 'x'),
        isNot(const TimedLyric(positionMs: 0, text: 'x', words: words)),
      );
    });

    test('toString includes words', () {
      const line = TimedLyric(
        positionMs: 500,
        text: 'hi',
        words: [TimedWord(positionMs: 500, text: 'hi')],
      );
      expect(
        line.toString(),
        'TimedLyric(positionMs: 500, text: hi, words: [TimedWord(positionMs: 500, text: hi)])',
      );
    });
  });

  group('parseTimedLyrics word tags', () {
    test('parses basic <mm:ss.xx> word tags and strips them from display text', () {
      final lines = parseTimedLyrics('[00:01.00]<00:01.00>Hello <00:02.50>world');
      expect(lines, hasLength(1));
      expect(lines[0].positionMs, 1000);
      expect(lines[0].text, 'Hello world');
      expect(lines[0].words, const [
        TimedWord(positionMs: 1000, text: 'Hello'),
        TimedWord(positionMs: 2500, text: 'world'),
      ]);
    });

    test('parses <mm:ss.xxx> millisecond fractions', () {
      final lines = parseTimedLyrics('[00:01.00]<00:01.250>Hello <00:02.500>world');
      expect(lines[0].words, const [
        TimedWord(positionMs: 1250, text: 'Hello'),
        TimedWord(positionMs: 2500, text: 'world'),
      ]);
    });

    test('parses colon fraction separator <mm:ss:xx>', () {
      final lines = parseTimedLyrics('[00:01.00]<00:01:50>Hello');
      expect(lines[0].words, const [TimedWord(positionMs: 1500, text: 'Hello')]);
    });

    test('accepts 1-5 minute digits in word tags', () {
      final lines = parseTimedLyrics(
        '[00:01.00]<0:01.00>a<00:02.00>b<000:03.00>c<0000:04.00>d<00000:05.00>e',
      );
      expect(lines[0].words.map((w) => w.positionMs).toList(), [1000, 2000, 3000, 4000, 5000]);
    });

    test('rejects word tags with seconds above 59', () {
      final lines = parseTimedLyrics('[00:01.00]<00:60.00>Hello <00:99.00>world');
      // Both tags are malformed; the raw text stays literal with no words.
      expect(lines[0].words, isEmpty);
      expect(lines[0].text, '<00:60.00>Hello <00:99.00>world');
    });

    test('rejects word tags with too many minute digits', () {
      final lines = parseTimedLyrics('[00:01.00]<000000:01.00>Hello');
      expect(lines[0].words, isEmpty);
      expect(lines[0].text, '<000000:01.00>Hello');
    });

    test('rejects word tags with empty fraction', () {
      final lines = parseTimedLyrics('[00:01.00]<00:01.>Hello');
      expect(lines[0].words, isEmpty);
      expect(lines[0].text, '<00:01.>Hello');
    });

    test('rejects word tags with fraction over 3 digits', () {
      final lines = parseTimedLyrics('[00:01.00]<00:01.0000>Hello');
      expect(lines[0].words, isEmpty);
      expect(lines[0].text, '<00:01.0000>Hello');
    });

    test('malformed tags stay literal while valid tags still parse', () {
      final lines = parseTimedLyrics('[00:01.00]<00:01.00>Hello <bad>middle <00:03.00>world');
      expect(lines[0].text, 'Hello <bad>middle world');
      expect(lines[0].words, const [
        TimedWord(positionMs: 1000, text: 'Hello <bad>middle'),
        TimedWord(positionMs: 3000, text: 'world'),
      ]);
    });

    test('unmatched angle brackets stay literal', () {
      final lines = parseTimedLyrics('[00:01.00]Hello <00:02.00>world <extra');
      expect(lines[0].text, 'Hello world <extra');
      expect(lines[0].words, const [TimedWord(positionMs: 2000, text: 'world <extra')]);
    });

    test('text before the first word tag stays literal in display text', () {
      final lines = parseTimedLyrics('[00:01.00]Intro <00:02.00>Hello <00:03.00>world');
      expect(lines[0].text, 'Intro Hello world');
      expect(lines[0].words, const [
        TimedWord(positionMs: 2000, text: 'Hello'),
        TimedWord(positionMs: 3000, text: 'world'),
      ]);
    });

    test('empty segments between tags produce no word', () {
      final lines = parseTimedLyrics('[00:01.00]<00:01.00><00:02.00>Hello<00:03.00>');
      expect(lines[0].text, 'Hello');
      expect(lines[0].words, const [TimedWord(positionMs: 2000, text: 'Hello')]);
    });

    test('applies global offset to word times, clamping at zero', () {
      final lines = parseTimedLyrics('[offset:-1500]\n[00:01.00]<00:01.00>Hello <00:03.00>world');
      expect(lines[0].positionMs, 0); // 1000 - 1500 clamps to 0
      expect(lines[0].words, const [
        TimedWord(positionMs: 0, text: 'Hello'), // 1000 - 1500 clamps to 0
        TimedWord(positionMs: 1500, text: 'world'), // 3000 - 1500
      ]);
    });

    test('applies positive offset to word times', () {
      final lines = parseTimedLyrics('[offset:500]\n[00:01.00]<00:01.00>Hello <00:02.00>world');
      expect(lines[0].positionMs, 1500);
      expect(lines[0].words, const [
        TimedWord(positionMs: 1500, text: 'Hello'),
        TimedWord(positionMs: 2500, text: 'world'),
      ]);
    });

    test('words are sorted stably by start time', () {
      // Out-of-order tags: second word starts before the first.
      final lines = parseTimedLyrics('[00:01.00]<00:05.00>Alpha <00:01.00>Beta');
      expect(lines[0].text, 'Alpha Beta');
      expect(lines[0].words, const [
        TimedWord(positionMs: 1000, text: 'Beta'),
        TimedWord(positionMs: 5000, text: 'Alpha'),
      ]);
    });

    test('words with equal start times keep tag order (stable sort)', () {
      final lines = parseTimedLyrics('[00:01.00]<00:02.00>Alpha <00:02.00>Beta');
      expect(lines[0].words, const [
        TimedWord(positionMs: 2000, text: 'Alpha'),
        TimedWord(positionMs: 2000, text: 'Beta'),
      ]);
    });

    test('multiple line timestamps replicate words across copies', () {
      final lines = parseTimedLyrics('[00:01.00][00:05.00]<00:01.00>Hello <00:02.00>world');
      expect(lines, hasLength(2));
      expect(lines[0].positionMs, 1000);
      expect(lines[1].positionMs, 5000);
      // Both copies share the same parsed words (absolute times).
      expect(lines[0].words, lines[1].words);
      expect(lines[0].words, const [
        TimedWord(positionMs: 1000, text: 'Hello'),
        TimedWord(positionMs: 2000, text: 'world'),
      ]);
    });

    test('lines without word tags keep exact existing behavior', () {
      final lines = parseTimedLyrics('[00:01.50][00:14]Refrain\n[00:30.2]Coda');
      expect(lines, const [
        TimedLyric(positionMs: 1500, text: 'Refrain'),
        TimedLyric(positionMs: 14000, text: 'Refrain'),
        TimedLyric(positionMs: 30200, text: 'Coda'),
      ]);
      for (final line in lines) {
        expect(line.words, isEmpty);
      }
    });

    test('mixed lines: some with words, some without', () {
      final lines = parseTimedLyrics(
        '[00:01.00]Plain line\n[00:02.00]<00:02.00>Word <00:03.00>line',
      );
      expect(lines, hasLength(2));
      expect(lines[0].words, isEmpty);
      expect(lines[0].text, 'Plain line');
      expect(lines[1].words, const [
        TimedWord(positionMs: 2000, text: 'Word'),
        TimedWord(positionMs: 3000, text: 'line'),
      ]);
      expect(lines[1].text, 'Word line');
    });
  });

  group('parseTimedLyrics bounds', () {
    test('source larger than maxSourceBytes yields no entries', () {
      final huge = '[00:01.00]x\n' * (maxSourceBytes ~/ 12 + 1);
      expect(huge.length, greaterThan(maxSourceBytes));
      expect(parseTimedLyrics(huge), isEmpty);
    });

    test('at most maxTimestampsPerLine timestamps per source line', () {
      final stamps = List.filled(maxTimestampsPerLine + 10, '[00:01.00]').join();
      final lines = parseTimedLyrics('${stamps}Text');
      expect(lines.length, maxTimestampsPerLine);
    });

    test('at most maxLines lines emitted', () {
      final buffer = StringBuffer();
      for (var i = 0; i < maxLines + 100; i++) {
        buffer.writeln('[00:01.00]Line $i');
      }
      final lines = parseTimedLyrics(buffer.toString());
      expect(lines.length, maxLines);
    });

    test('line exceeding maxWordsPerLine tags falls back to literal text', () {
      final tags = List.filled(maxWordsPerLine + 1, '<00:01.00>').join();
      final lines = parseTimedLyrics('[00:01.00]$tags Hello');
      expect(lines, hasLength(1));
      expect(lines[0].words, isEmpty);
      // The raw text with all tags is kept literal.
      expect(lines[0].text, contains('<00:01.00>'));
    });

    test('word budget across lines caps total emitted words', () {
      // Each source line has 32 timestamp copies x 200 word tags = 6400
      // emitted entries. After 10 lines (64000 entries) the remaining budget
      // (1536) cannot cover line 11's 200 tags x 32 copies, so lines 11+
      // fall back to literal text with no words.
      final stamps = List.filled(32, '[00:01.00]').join();
      final tags = StringBuffer();
      for (var i = 0; i < 200; i++) {
        tags.write('<0:0${i % 10}>x ');
      }
      final line = '$stamps$tags';
      final source = List.filled(30, line).join('\n');
      expect(source.length, lessThan(maxSourceBytes));

      final lines = parseTimedLyrics(source);
      var totalWords = 0;
      var linesWithWords = 0;
      var linesWithoutWords = 0;
      for (final l in lines) {
        totalWords += l.words.length;
        if (l.words.isNotEmpty) {
          linesWithWords++;
        } else {
          linesWithoutWords++;
        }
      }
      expect(totalWords, lessThanOrEqualTo(maxWordsTotal));
      expect(linesWithWords, greaterThan(0));
      expect(linesWithoutWords, greaterThan(0));
    });

    test('line whose copies exceed remaining budget falls back to literal', () {
      final stamps = List.filled(32, '[00:01.00]').join();

      // Line 1: 32 copies x 1024 tags = 32768 entries. Budget: 65536 -> 32768.
      final tags1 = StringBuffer();
      for (var i = 0; i < 1024; i++) {
        tags1.write('<0:0${i % 10}>a ');
      }
      // Line 2: 32 copies x 1000 tags = 32000 entries. Budget: 32768 -> 768.
      final tags2 = StringBuffer();
      for (var i = 0; i < 1000; i++) {
        tags2.write('<0:0${i % 10}>b ');
      }
      // Line 3: 32 copies x 100 tags. Check: 100 > 768 ~/ 32 = 24, so the
      // line falls back to literal text with no words.
      final tags3 = StringBuffer();
      for (var i = 0; i < 100; i++) {
        tags3.write('<0:0${i % 10}>c ');
      }

      final source = '$stamps$tags1\n$stamps$tags2\n$stamps$tags3\n';
      expect(source.length, lessThan(maxSourceBytes));

      final lines = parseTimedLyrics(source);
      // 3 source lines x 32 copies = 96 emitted lines.
      expect(lines.length, 96);
      // Lines 0-31 (source line 1) and 32-63 (source line 2) have words.
      expect(lines[0].words, isNotEmpty);
      expect(lines[63].words, isNotEmpty);
      // Lines 64-95 (source line 3) fell back to literal.
      expect(lines[64].words, isEmpty);
      expect(lines[95].words, isEmpty);
      expect(lines[64].text, contains('<0:0'));
    });
  });

  group('activeWordIndexAt', () {
    const words = [
      TimedWord(positionMs: 1000, text: 'a'),
      TimedWord(positionMs: 2000, text: 'b'),
      TimedWord(positionMs: 2000, text: 'c'),
      TimedWord(positionMs: 3000, text: 'd'),
    ];

    test('returns -1 before the first word and on empty list', () {
      expect(activeWordIndexAt(words, 999), -1);
      expect(activeWordIndexAt(words, 0), -1);
      expect(activeWordIndexAt(const [], 5000), -1);
    });

    test('returns the last word whose start is <= position', () {
      expect(activeWordIndexAt(words, 1000), 0);
      expect(activeWordIndexAt(words, 1500), 0);
      expect(activeWordIndexAt(words, 2000), 2); // among equal starts, last wins
      expect(activeWordIndexAt(words, 2500), 2);
      expect(activeWordIndexAt(words, 3000), 3);
      expect(activeWordIndexAt(words, 99999), 3);
    });
  });

  group('activeLyricIndexAt (regression)', () {
    test('existing behavior unchanged', () {
      final lines = parseTimedLyrics('[00:01.00]A\n[00:02.00]B\n[00:02.00]C');
      expect(activeLyricIndexAt(lines, 999), -1);
      expect(activeLyricIndexAt(lines, 1000), 0);
      expect(activeLyricIndexAt(lines, 2000), 2);
      expect(activeLyricIndexAt(lines, 5000), 2);
      expect(activeLyricIndexAt(const [], 1000), -1);
    });
  });
}
