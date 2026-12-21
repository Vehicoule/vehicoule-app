import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/lyrics_pane.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

const _lines = [
  'When the evening falls',
  'All the harbour lights',
  'Draw across the water',
  'An upside-down town',
  'We walk up the quay',
  'Losing track of time',
  'At the end of the pier',
  'A little daylight stays',
];

const _durationMs = 40000;

int _linePositionMs(int index, {int? count}) =>
    ((index * _durationMs) / (count ?? _lines.length)).ceil() + 500;

Future<
  ({
    ValueNotifier<Position?> progress,
    PlaybackClock clock,
    ScrollController scroll,
    List<PlaybackSeek> seeks,
  })
>
_mountLyrics(
  WidgetTester t, {
  Size viewportSize = const Size(360, 320),
  List<String> lines = _lines,
  int initialPositionMs = 500,
  double textScale = 1.0,
  bool reduced = false,
  ValueNotifier<bool>? mountedFlag,
  void Function(PlaybackSeek seek)? onSeek,
}) async {
  await loadPlayerFonts(t);
  final progress = ValueNotifier<Position?>(
    Position(positionMs: initialPositionMs, durationMs: _durationMs, advancing: false, loadId: 1),
  );
  addTearDown(progress.dispose);
  final clock = PlaybackClock(vsync: t, progress: progress, active: true, trackId: 'track-1');
  addTearDown(clock.dispose);
  final seeks = <PlaybackSeek>[];

  Widget buildView() => SyncedLyricsView(
    lyrics: testSyncedLyrics(lines: lines, durationMs: _durationMs),
    seekEpoch: 0,
    progress: progress,
    clock: clock,
    words: 1,
    settled: true,
    dragging: false,
    short: false,
    reduced: reduced,
    baseStyle: const TextStyle(fontFamily: 'Google Sans Flex', fontSize: 24),
    onSeek: (seek) {
      seeks.add(seek);
      if (onSeek != null) {
        onSeek(seek);
      } else {
        seek.admit();
      }
    },
  );

  await t.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.dark),
      home: MediaQuery(
        data: MediaQueryData(size: viewportSize, textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
              size: viewportSize,
              child: mountedFlag == null
                  ? buildView()
                  : ValueListenableBuilder<bool>(
                      valueListenable: mountedFlag,
                      builder: (_, visible, _) => visible ? buildView() : const SizedBox.shrink(),
                    ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();

  final scroll = t
      .widget<SingleChildScrollView>(find.byKey(const ValueKey('lyrics-scroll')))
      .controller!;
  return (progress: progress, clock: clock, scroll: scroll, seeks: seeks);
}

void main() {
  testWidgets('auto-follow waits for every stationary pointer to lift', (t) async {
    final state = await _mountLyrics(t, reduced: true);
    final first = await t.startGesture(const Offset(80, 90));
    final second = await t.startGesture(const Offset(210, 170));
    final before = state.scroll.offset;
    state.progress.value = Position(
      loadId: 1,
      positionMs: 39500,
      durationMs: _durationMs,
      advancing: false,
    );
    await t.pumpAndSettle();
    expect(state.scroll.offset, before);
    await first.cancel();
    await t.pumpAndSettle();
    expect(state.scroll.offset, before);
    await second.cancel();
    await t.pumpAndSettle();
    expect(state.scroll.offset, greaterThan(before));
  });

  testWidgets(
    'Rejected tap preserves manual scroll hold until 4s timer expires; admitted tap resumes immediately',
    (t) async {
      var shouldAdmit = false;
      final state = await _mountLyrics(
        t,
        viewportSize: const Size(360, 300),
        initialPositionMs: _linePositionMs(0),
        onSeek: (seek) {
          if (shouldAdmit) seek.admit();
        },
      );

      final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
      expect(state.scroll.position.maxScrollExtent, greaterThan(120));

      // Manually scroll down so auto-follow is paused for 4 s.
      await t.drag(scrollFinder, const Offset(0, -160));
      await t.pumpAndSettle();
      final manualOffset = state.scroll.offset;
      expect(manualOffset, greaterThan(80));

      // Tap within 4 s while seek is rejected -> manual hold stays active.
      await t.pump(const Duration(milliseconds: 500));
      final rejectedTarget = find.text(_lines[5]);
      expect(rejectedTarget.hitTestable(), findsOneWidget);
      await t.tap(rejectedTarget);
      await t.pumpAndSettle();
      expect(state.seeks, hasLength(1));
      expect(state.seeks.single.admitted, isFalse);
      expect(state.scroll.offset, closeTo(manualOffset, 0.5));

      // Genuine progress update (line 0 -> line 1) before 4 s must not yank manual scroll.
      state.progress.value = Position(
        positionMs: _linePositionMs(1),
        durationMs: _durationMs,
        advancing: false,
        loadId: 1,
      );
      await t.pump(const Duration(seconds: 2));
      expect(state.scroll.offset, closeTo(manualOffset, 0.5));

      // Once the 4 s idle timer expires, auto-follow resumes back to line 1.
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(state.scroll.offset, lessThan(manualOffset - 40));

      // Manually scroll down again, then tap with an admitted seek within 4 s.
      await t.drag(scrollFinder, const Offset(0, -160));
      await t.pumpAndSettle();
      final secondManualOffset = state.scroll.offset;
      expect(secondManualOffset, greaterThan(80));

      shouldAdmit = true;
      await t.pump(const Duration(milliseconds: 300));
      final admittedTarget = find.text(_lines[4]);
      expect(admittedTarget.hitTestable(), findsOneWidget);
      await t.tap(admittedTarget);
      await t.pump();
      expect(state.seeks, hasLength(2));
      expect(state.seeks.last.admitted, isTrue);

      // Confirm the seek at line 4 immediately so PlaybackClock's 900 ms rollback
      // cannot interfere with the subsequent progress check.
      state.progress.value = Position(
        positionMs: state.seeks.last.positionMs,
        durationMs: _durationMs,
        advancing: false,
        loadId: 1,
      );
      await t.pumpAndSettle();
      expect(state.clock.hasPendingSeek, isFalse);

      // Auto-follow is already active well before the 4 s timer: a distinct
      // progress update to line 0 scrolls back immediately.
      state.progress.value = Position(
        positionMs: _linePositionMs(0),
        durationMs: _durationMs,
        advancing: false,
        loadId: 1,
      );
      await t.pumpAndSettle();
      expect(state.scroll.offset, lessThan(secondManualOffset - 40));
    },
  );

  testWidgets('Admitted tap on the already-active line scrolled into fade band resumes follow', (
    t,
  ) async {
    final state = await _mountLyrics(
      t,
      viewportSize: const Size(360, 300),
      initialPositionMs: _linePositionMs(3),
    );

    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    final viewportRect = t.getRect(scrollFinder);
    final clearTop = viewportRect.top + viewportRect.height * 0.14;
    final clearBottom = viewportRect.top + viewportRect.height * 0.84;

    // Manually scroll downward slightly so the already-active line (index 3) sits inside
    // the top 14% fade band while remaining visible and hittable.
    final activeFinder = find.text(_lines[3]);
    final initialRect = t.getRect(activeFinder);
    final dragDistance = (initialRect.top - (viewportRect.top + 8)).clamp(40.0, 140.0);
    await t.drag(scrollFinder, Offset(0, -dragDistance));
    await t.pumpAndSettle();

    final fadedRect = t.getRect(activeFinder);
    expect(fadedRect.top, lessThan(clearTop));
    expect(fadedRect.bottom, greaterThan(viewportRect.top));

    // Tap the already-active line within 4 s -> admitted seek immediately scrolls it
    // back into the clear band and re-enables auto-follow.
    await t.pump(const Duration(milliseconds: 300));
    expect(activeFinder.hitTestable(), findsOneWidget);
    await t.tap(activeFinder);
    await t.pumpAndSettle();

    final settledRect = t.getRect(activeFinder);
    expect(settledRect.top, greaterThanOrEqualTo(clearTop - 1));
    expect(settledRect.bottom, lessThanOrEqualTo(clearBottom + 1));

    // Subsequent progress update auto-follows immediately without waiting 4 s.
    final offsetBeforeUpdate = state.scroll.offset;
    state.progress.value = Position(
      positionMs: _linePositionMs(7),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();
    expect(state.scroll.offset, greaterThan(offsetBeforeUpdate + 20));
  });

  testWidgets('Active lyric line in bottom 16% or top 14% fade band scrolls into clear band', (
    t,
  ) async {
    final state = await _mountLyrics(
      t,
      viewportSize: const Size(360, 300),
      initialPositionMs: _linePositionMs(0),
    );

    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    final viewportRect = t.getRect(scrollFinder);
    final clearTop = viewportRect.top + viewportRect.height * 0.14;
    final clearBottom = viewportRect.top + viewportRect.height * 0.84;

    // 1. Find a line intersecting the bottom 16% fade band and make it active.
    int? bottomBandIndex;
    for (var i = 1; i < _lines.length - 1; i++) {
      final rect = t.getRect(find.text(_lines[i]));
      if (rect.top < viewportRect.bottom && rect.bottom > clearBottom) {
        bottomBandIndex = i;
        break;
      }
    }
    expect(bottomBandIndex, isNotNull);

    final offsetBeforeBottom = state.scroll.offset;
    state.progress.value = Position(
      positionMs: _linePositionMs(bottomBandIndex!),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    expect(state.scroll.offset, greaterThan(offsetBeforeBottom));
    final bottomSettled = t.getRect(find.text(_lines[bottomBandIndex]));
    expect(bottomSettled.top, greaterThanOrEqualTo(clearTop - 1));
    expect(bottomSettled.bottom, lessThanOrEqualTo(clearBottom + 1));

    // 2. Advance further down so an earlier line intersects the top 14% fade band,
    // then activate that earlier line and verify it scrolls back into the clear band.
    state.progress.value = Position(
      positionMs: _linePositionMs(_lines.length - 1),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    int? topBandIndex;
    for (var i = 1; i < _lines.length - 1; i++) {
      final rect = t.getRect(find.text(_lines[i]));
      if (rect.bottom > viewportRect.top && rect.top < clearTop) {
        topBandIndex = i;
        break;
      }
    }
    expect(topBandIndex, isNotNull);

    final offsetBeforeTop = state.scroll.offset;
    state.progress.value = Position(
      positionMs: _linePositionMs(topBandIndex!),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    expect(state.scroll.offset, lessThan(offsetBeforeTop));
    final topSettled = t.getRect(find.text(_lines[topBandIndex]));
    expect(topSettled.top, greaterThanOrEqualTo(clearTop - 1));
    expect(topSettled.bottom, lessThanOrEqualTo(clearBottom + 1));
  });

  testWidgets('Active lyric line already inside clear 14%..84% band does not jump scroll offset', (
    t,
  ) async {
    final state = await _mountLyrics(
      t,
      viewportSize: const Size(360, 340),
      initialPositionMs: _linePositionMs(1),
    );

    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    final viewportRect = t.getRect(scrollFinder);
    final clearTop = viewportRect.top + viewportRect.height * 0.14;
    final clearBottom = viewportRect.top + viewportRect.height * 0.84;

    int? clearIndex;
    for (var i = 2; i < _lines.length; i++) {
      final rect = t.getRect(find.text(_lines[i]));
      if (rect.top >= clearTop + 2 && rect.bottom <= clearBottom - 2) {
        clearIndex = i;
        break;
      }
    }
    expect(clearIndex, isNotNull);

    final offsetBefore = state.scroll.offset;
    state.progress.value = Position(
      positionMs: _linePositionMs(clearIndex!),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    expect(state.scroll.offset, closeTo(offsetBefore, 0.01));
  });

  testWidgets('Tall active line that fits the 70% clear band clamps destination into clear band', (
    t,
  ) async {
    const tallLines = [
      'Short opening lyric line',
      'A tall wrapped lyric stanza that stays inside the clear band while passing thirty two percent alignment',
      'Short middle lyric line',
      'Short closing lyric line',
    ];
    final state = await _mountLyrics(
      t,
      viewportSize: const Size(260, 400),
      lines: tallLines,
      initialPositionMs: _linePositionMs(0, count: tallLines.length),
      textScale: 1.0,
      reduced: true,
    );

    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    final viewportRect = t.getRect(scrollFinder);
    final clearTop = viewportRect.top + viewportRect.height * 0.14;
    final clearBottom = viewportRect.top + viewportRect.height * 0.84;
    final clearBandHeight = clearBottom - clearTop;

    final tallTile = find.ancestor(of: find.text(tallLines[1]), matching: find.byType(InkWell));
    final tileHeight = t.getRect(tallTile).height;
    // Verify precondition: tile fits in the 70% clear band, yet pure 0.32 alignment
    // would place its top above clearTop (inside the 14% fade band).
    expect(tileHeight, lessThanOrEqualTo(clearBandHeight));
    expect(0.32 * (viewportRect.height - tileHeight), lessThan(viewportRect.height * 0.14));

    state.progress.value = Position(
      positionMs: _linePositionMs(1, count: tallLines.length),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    final settledRect = t.getRect(tallTile);
    expect(settledRect.top, greaterThanOrEqualTo(clearTop - 1));
    expect(settledRect.bottom, lessThanOrEqualTo(clearBottom + 1));
  });

  testWidgets('Oversized active line taller than the 70% clear band settles to preferred offset', (
    t,
  ) async {
    const oversizedLines = [
      'An oversized opening lyric line wrapped across enough lines to exceed seventy percent of a compact viewport height so both raw bounds fall below zero',
      'A very long wrapped lyric line designed to exceed seventy percent of a compact viewport height at large text scale',
      'Short closing lyric line',
    ];
    final state = await _mountLyrics(
      t,
      viewportSize: const Size(240, 280),
      lines: oversizedLines,
      initialPositionMs: _linePositionMs(0, count: oversizedLines.length),
      textScale: 1.6,
      reduced: true,
    );

    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    final viewportRect = t.getRect(scrollFinder);

    double expectedPreferred(String line) {
      final tile = find.ancestor(of: find.text(line), matching: find.byType(KeyedSubtree)).first;
      final render = t.renderObject(tile);
      final viewport = RenderAbstractViewport.of(render);
      return viewport
          .getOffsetToReveal(render, 0.32)
          .offset
          .clamp(state.scroll.position.minScrollExtent, state.scroll.position.maxScrollExtent);
    }

    // Opening oversized line: rawClearMin > rawClearMax even when clamped equal to 0,
    // yet preferred 0.32 offset is strictly positive and must be reached.
    final firstExpected = expectedPreferred(oversizedLines[0]);
    expect(firstExpected, greaterThan(1.0));
    expect(state.scroll.offset, closeTo(firstExpected, 0.5));

    // Middle oversized line: settles to its exact preferred 0.32 offset.
    final oversizedRect = t.getRect(find.text(oversizedLines[1]));
    expect(oversizedRect.height, greaterThan(viewportRect.height * 0.70));

    state.progress.value = Position(
      positionMs: _linePositionMs(1, count: oversizedLines.length),
      durationMs: _durationMs,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();
    final secondExpected = expectedPreferred(oversizedLines[1]);
    expect(state.scroll.offset, closeTo(secondExpected, 0.5));

    // Re-triggering follow on the same oversized line does not drift or throw.
    await t.tapAt(viewportRect.center);
    await t.pumpAndSettle();
    expect(state.seeks, hasLength(1));
    expect(state.scroll.offset, closeTo(secondExpected, 0.5));
  });

  testWidgets('Synchronous unmount inside onSeek after admitting does not crash', (t) async {
    final visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);
    late Element lyricsElement;

    await _mountLyrics(
      t,
      viewportSize: const Size(360, 300),
      mountedFlag: visible,
      initialPositionMs: _linePositionMs(0),
      onSeek: (seek) {
        seek.admit();
        visible.value = false;
        final binding = WidgetsBinding.instance;
        binding.handleBeginFrame(null);
        binding.handleDrawFrame();
        expect(lyricsElement.mounted, isFalse);
      },
    );

    lyricsElement = t.element(find.byType(SyncedLyricsView));
    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    await t.drag(scrollFinder, const Offset(0, -120));
    await t.pumpAndSettle();

    await t.pump(const Duration(milliseconds: 300));
    final tapTarget = find.text(_lines[4]);
    expect(tapTarget.hitTestable(), findsOneWidget);
    await t.tap(tapTarget);
    await t.pumpAndSettle();
    expect(find.byType(SyncedLyricsView), findsNothing);

    // Ensure no pending 4 s timer fires after unmount.
    await t.pump(const Duration(seconds: 5));
    expect(t.takeException(), isNull);
  });

  for (final reduced in [false, true]) {
    testWidgets(
      'First and last lyric lines clear the 14%..84% fade bands on a tall viewport (reduced: $reduced)',
      (t) async {
        final state = await _mountLyrics(
          t,
          viewportSize: const Size(360, 400),
          initialPositionMs: _linePositionMs(0),
          reduced: reduced,
        );

        final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
        final viewportRect = t.getRect(scrollFinder);
        final clearTop = viewportRect.top + viewportRect.height * 0.14;
        final clearBottom = viewportRect.top + viewportRect.height * 0.84;

        // First line must start inside the clear band (not clipped by top 14% fade).
        final firstRect = t.getRect(find.text(_lines.first));
        expect(firstRect.top, greaterThanOrEqualTo(clearTop - 1));
        expect(firstRect.bottom, lessThanOrEqualTo(clearBottom + 1));

        // Advancing to the last line must settle completely clear of the bottom 16% fade.
        state.progress.value = Position(
          positionMs: _linePositionMs(_lines.length - 1),
          durationMs: _durationMs,
          advancing: false,
          loadId: 1,
        );
        await t.pumpAndSettle();

        final lastRect = t.getRect(find.text(_lines.last));
        expect(lastRect.top, greaterThanOrEqualTo(clearTop - 1));
        expect(lastRect.bottom, lessThanOrEqualTo(clearBottom + 1));

        // Returning to the first line also lands cleanly inside the clear band.
        state.progress.value = Position(
          positionMs: _linePositionMs(0),
          durationMs: _durationMs,
          advancing: false,
          loadId: 1,
        );
        await t.pumpAndSettle();

        final returnedFirstRect = t.getRect(find.text(_lines.first));
        expect(returnedFirstRect.top, greaterThanOrEqualTo(clearTop - 1));
        expect(returnedFirstRect.bottom, lessThanOrEqualTo(clearBottom + 1));
      },
    );
  }
}
