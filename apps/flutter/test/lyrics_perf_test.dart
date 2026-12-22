import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/lyrics_pane.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

const _durationMs = 180000;
const _lineCount = 300;

/// Generates [count] evenly-spaced synced LRC lines for perf testing.
LyricsResult _longSyncedLyrics(int count) {
  final buffer = StringBuffer();
  for (var i = 0; i < count; i++) {
    final ms = ((i * _durationMs) / count).ceil();
    final minutes = (ms ~/ 60000).toString().padLeft(2, '0');
    final seconds = ((ms % 60000) ~/ 1000).toString().padLeft(2, '0');
    final millis = (ms % 1000).toString().padLeft(3, '0');
    buffer.writeln('[$minutes:$seconds.$millis]Perf lyric line ${i + 1}');
  }
  return LyricsResult(status: LyricsStatus.text, synced: buffer.toString());
}

int _linePositionMs(int index) => ((index * _durationMs) / _lineCount).ceil() + 500;

Future<({ValueNotifier<Position?> progress, PlaybackClock clock, ScrollController scroll})>
_mountLongLyrics(
  WidgetTester t, {
  Size viewportSize = const Size(360, 400),
  LyricsResult? lyrics,
}) async {
  await loadPlayerFonts(t);
  final progress = ValueNotifier<Position?>(
    Position(positionMs: 500, durationMs: _durationMs, advancing: false, loadId: 1),
  );
  addTearDown(progress.dispose);
  final clock = PlaybackClock(vsync: t, progress: progress, active: true, trackId: 'perf-track');
  addTearDown(clock.dispose);

  await t.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.dark),
      home: MediaQuery(
        data: MediaQueryData(size: viewportSize),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
              size: viewportSize,
              child: SyncedLyricsView(
                lyrics: lyrics ?? _longSyncedLyrics(_lineCount),
                seekEpoch: 0,
                progress: progress,
                clock: clock,
                words: 1,
                settled: true,
                dragging: false,
                short: false,
                reduced: true,
                baseStyle: const TextStyle(fontFamily: 'Google Sans Flex', fontSize: 24),
                onSeek: (seek) => seek.admit(),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();

  final scroll = t.widget<ListView>(find.byKey(const ValueKey('lyrics-scroll'))).controller!;
  return (progress: progress, clock: clock, scroll: scroll);
}

/// Counts how many synced lyric line widgets are currently built (mounted).
int _builtLineCount(WidgetTester t) => find
    .descendant(of: find.byType(SyncedLyricsView), matching: find.byType(AnimatedDefaultTextStyle))
    .evaluate()
    .length;

void main() {
  testWidgets('300-line synced track builds only the visible viewport sliver', (t) async {
    final state = await _mountLongLyrics(t);

    // The pane must use the lazy ListView path (300 > _lazyThreshold).
    final listView = t.widget<ListView>(find.byKey(const ValueKey('lyrics-scroll')));
    expect(
      listView.childrenDelegate,
      isA<SliverChildBuilderDelegate>(),
      reason: 'Long tracks must use ListView.builder (SliverChildBuilderDelegate)',
    );
    expect(
      (listView.childrenDelegate as SliverChildBuilderDelegate).childCount,
      _lineCount,
      reason: 'The lazy delegate must know the full line count',
    );

    final built = _builtLineCount(t);
    expect(
      built,
      lessThan(40),
      reason:
          'Lazy list must build only the visible viewport sliver, not all $_lineCount lines. Built: $built',
    );
    expect(built, greaterThan(0), reason: 'Some lines must be visible');

    // The scroll controller must know the full extent (all 300 lines laid out).
    expect(
      state.scroll.position.maxScrollExtent,
      greaterThan(1000),
      reason: '300 lines must produce a large max scroll extent',
    );
  });

  testWidgets('lazy list stays lazy after scrolling to the end', (t) async {
    final state = await _mountLongLyrics(t);

    state.scroll.jumpTo(state.scroll.position.maxScrollExtent);
    await t.pumpAndSettle();

    final built = _builtLineCount(t);
    expect(built, lessThan(40), reason: 'Still lazy after scrolling to end. Built: $built');
    expect(
      find.text('Perf lyric line $_lineCount'),
      findsOneWidget,
      reason: 'Last line must be built when scrolled to the end',
    );
    expect(
      find.text('Perf lyric line 1'),
      findsNothing,
      reason: 'First line must be garbage-collected when scrolled to the end',
    );
  });

  testWidgets('active line updates cleanly on playhead change with lazy list', (t) async {
    final state = await _mountLongLyrics(t);

    AnimatedDefaultTextStyle lineStyle(int lineNumber) => t.widget<AnimatedDefaultTextStyle>(
      find
          .ancestor(
            of: find.text('Perf lyric line $lineNumber'),
            matching: find.byType(AnimatedDefaultTextStyle),
          )
          .first,
    );

    // Initially line 1 (index 0) is active at position 500ms.
    expect(lineStyle(1).style.fontWeight, FontWeight.w800);
    expect(lineStyle(2).style.fontWeight, FontWeight.w600);

    // Advance the playhead to activate line 3 (index 2), still visible.
    state.progress.value = Position(
      positionMs: _linePositionMs(2),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    expect(lineStyle(3).style.fontWeight, FontWeight.w800);
    expect(lineStyle(1).style.fontWeight, FontWeight.w500);
    expect(lineStyle(2).style.fontWeight, FontWeight.w500);

    // Only the previously active and newly active lines changed styling;
    // upcoming lines keep their w600 weight.
    expect(lineStyle(4).style.fontWeight, FontWeight.w600);
    expect(lineStyle(5).style.fontWeight, FontWeight.w600);
  });

  testWidgets('off-screen auto-follow jumps to estimated offset then fine-tunes', (t) async {
    final state = await _mountLongLyrics(t);

    // Scroll far down manually, then activate a line near the end so the
    // active index actually changes (triggering auto-follow).
    state.scroll.jumpTo(state.scroll.position.maxScrollExtent);
    await t.pumpAndSettle();

    // Activate the last line (visible at max scroll extent).
    state.progress.value = Position(
      positionMs: _linePositionMs(_lineCount - 1),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    // Line 1 is now off-screen (not built).
    expect(find.text('Perf lyric line 1'), findsNothing);

    // Activate line 1 via a progress update. The active index changes from
    // the last line to line 1, triggering auto-follow. The follow must bring
    // the off-screen line back into the built range and position it in the
    // clear band.
    state.progress.value = Position(
      positionMs: _linePositionMs(0),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    expect(
      find.text('Perf lyric line 1'),
      findsOneWidget,
      reason: 'Off-screen auto-follow must build and reveal the target line',
    );

    // The active line must settle inside the clear band (14%..84%).
    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    final viewportRect = t.getRect(scrollFinder);
    final clearTop = viewportRect.top + viewportRect.height * 0.14;
    final clearBottom = viewportRect.top + viewportRect.height * 0.84;
    final settledRect = t.getRect(find.text('Perf lyric line 1'));
    expect(settledRect.top, greaterThanOrEqualTo(clearTop - 1));
    expect(settledRect.bottom, lessThanOrEqualTo(clearBottom + 1));
  });

  testWidgets('each synced line is wrapped in its own RepaintBoundary', (t) async {
    await _mountLongLyrics(t);

    final lineText = find.text('Perf lyric line 1');
    expect(lineText, findsOneWidget);

    // Walk up from the Text to find a RepaintBoundary that is a direct
    // ancestor of the line subtree (added per-line in _buildSyncedLine).
    RenderObject? ro = t.renderObject(lineText);
    var foundLineBoundary = false;
    while (ro != null) {
      if (ro is RenderRepaintBoundary) {
        foundLineBoundary = true;
        break;
      }
      ro = ro.parent;
    }
    expect(
      foundLineBoundary,
      isTrue,
      reason: 'Each synced line must be isolated by a RepaintBoundary',
    );
  });

  testWidgets('off-screen auto-follow converges to mid-list line with heterogeneous heights', (
    t,
  ) async {
    final buffer = StringBuffer();
    for (var i = 0; i < _lineCount; i++) {
      final ms = ((i * _durationMs) / _lineCount).ceil();
      final minutes = (ms ~/ 60000).toString().padLeft(2, '0');
      final seconds = ((ms % 60000) ~/ 1000).toString().padLeft(2, '0');
      final millis = (ms % 1000).toString().padLeft(3, '0');
      final text = i % 3 == 0
          ? 'Line ${i + 1} with a much longer chorus phrase that wraps onto multiple lines inside the lyrics pane'
          : 'Short line ${i + 1}';
      buffer.writeln('[$minutes:$seconds.$millis]$text');
    }
    final state = await _mountLongLyrics(
      t,
      lyrics: LyricsResult(status: LyricsStatus.text, synced: buffer.toString()),
    );

    const targetIndex = 250;
    expect(find.text('Short line 251'), findsNothing);

    state.progress.value = Position(
      positionMs: _linePositionMs(targetIndex),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    expect(
      find.text('Short line 251'),
      findsOneWidget,
      reason: 'Auto-follow must converge onto off-screen line 251 despite mixed heights',
    );
    final viewportRect = t.getRect(find.byKey(const ValueKey('lyrics-scroll')));
    final clearTop = viewportRect.top + viewportRect.height * 0.14;
    final clearBottom = viewportRect.top + viewportRect.height * 0.84;
    final settledRect = t.getRect(find.text('Short line 251'));
    expect(settledRect.top, greaterThanOrEqualTo(clearTop - 1));
    expect(settledRect.bottom, lessThanOrEqualTo(clearBottom + 1));
  });
}
