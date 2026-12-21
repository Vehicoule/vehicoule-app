import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/timeline.dart';
import 'package:vehicoule/ui/press.dart';

import 'playback_clock_test_support.dart';
import 'player_test_support.dart';

const _portrait = Size(400, 890);
const _closedPoint = Offset(89, 776);

Future<Map<Type, int>> _recordRebuilds(Future<void> Function() body) async {
  final counts = <Type, int>{};
  final prev = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
    final t = e.widget.runtimeType;
    counts[t] = (counts[t] ?? 0) + 1;
    prev?.call(e, builtOnce);
  };
  try {
    await body();
  } finally {
    debugOnRebuildDirtyWidget = prev;
  }
  return counts;
}

void main() {
  Future<ValueNotifier<Position?>> mountSheet(
    WidgetTester t, {
    bool showDetails = false,
    bool playing = true,
    bool disableAnimations = false,
    ValueChanged<int>? onSeekMs,
  }) async {
    await t.binding.setSurfaceSize(_portrait);
    addTearDown(() => t.binding.setSurfaceSize(null));
    await loadPlayerFonts(t);
    final tracks = sheetTracks();
    final progress = ValueNotifier<Position?>(
      Position(loadId: 1, positionMs: 17400, durationMs: 45000, advancing: playing),
    );
    addTearDown(progress.dispose);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: playerTheme(Brightness.dark),
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('fr')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: MediaQuery(
          data: MediaQueryData(
            disableAnimations: disableAnimations,
            size: _portrait,
            padding: const EdgeInsets.only(top: 44, bottom: 24),
            devicePixelRatio: 3,
          ),
          child: PlayerSheet(
            tracks: tracks,
            showDetails: showDetails,
            current: tracks.first,
            playing: playing,
            play: (_) => () {},
            favorite: (_) => () {},
            progress: progress,
            onToggle: () {},
            onLike: () {},
            onSeek: acceptSeeks((ms) => onSeekMs?.call(ms)),
          ),
        ),
      ),
    );
    await t.pump();
    return progress;
  }

  testWidgets('open_close bounds motion-driven control rebuilds and preserves resting geometry', (
    t,
  ) async {
    await mountSheet(t, showDetails: false, playing: true);

    final playIconFinder = find.descendant(
      of: find.byType(PlayButton),
      matching: find.byType(IconButton),
    );
    expect(t.getRect(find.byType(PlayButton)).size, const Size.square(68));
    expect(t.getRect(playIconFinder).size, const Size.square(56));

    final openCounts = await _recordRebuilds(() async {
      await t.tapAt(_closedPoint);
      await t.pump();
      for (var i = 0; i < 90; i++) {
        await t.pump(const Duration(microseconds: 8333));
      }
    });

    final totalOpen = openCounts.values.fold(0, (a, b) => a + b);
    expect(totalOpen, lessThan(2500));
    expect(openCounts[Slider] ?? 0, lessThanOrEqualTo(1));
    expect(openCounts[SliderTheme] ?? 0, lessThanOrEqualTo(1));
    // PlayButton and PlaybackTimeline use zero TweenAnimationBuilders; only the
    // brief favorite-drag alpha ramp (4 frames, down from 352) invokes one.
    expect(openCounts[TweenAnimationBuilder<double>] ?? 0, lessThanOrEqualTo(6));
    expect(openCounts[AnimatedSwitcher] ?? 0, 0);
    expect(openCounts[ExpressiveIconButton] ?? 0, lessThanOrEqualTo(6));
    expect(openCounts[IconButton] ?? 0, lessThanOrEqualTo(8));
    expect(openCounts[Material] ?? 0, lessThanOrEqualTo(12));
    expect(openCounts[RawGestureDetector] ?? 0, lessThanOrEqualTo(20));

    // Expanded detent geometry and controls remain intact.
    expect(find.byType(Slider), findsOneWidget);
    expect(t.getRect(find.byType(PlayButton)).size, const Size.square(98));
    expect(t.getRect(playIconFinder).size, const Size.square(88));

    final closeCounts = await _recordRebuilds(() async {
      await t.tap(find.byTooltip('Collapse'));
      await t.pump();
      for (var i = 0; i < 90; i++) {
        await t.pump(const Duration(microseconds: 8333));
      }
    });

    expect(closeCounts[Slider] ?? 0, 0);
    expect(closeCounts[SliderTheme] ?? 0, 0);
    expect(closeCounts[TweenAnimationBuilder<double>] ?? 0, lessThanOrEqualTo(10));
    expect(closeCounts[AnimatedSwitcher] ?? 0, 0);
    expect(closeCounts[ExpressiveIconButton] ?? 0, lessThanOrEqualTo(10));
    expect(closeCounts[Material] ?? 0, lessThanOrEqualTo(16));

    expect(t.getRect(find.byType(PlayButton)).size, const Size.square(68));
    expect(t.getRect(playIconFinder).size, const Size.square(56));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('open with details keeps ExpressivePillButton and Slider single-build', (t) async {
    await mountSheet(t, showDetails: true, playing: true);

    final counts = await _recordRebuilds(() async {
      await t.tapAt(_closedPoint);
      await t.pump();
      for (var i = 0; i < 90; i++) {
        await t.pump(const Duration(microseconds: 8333));
      }
    });

    expect(counts[ExpressivePillButton] ?? 0, lessThanOrEqualTo(1));
    expect(counts[Slider] ?? 0, lessThanOrEqualTo(1));
    expect(counts[SliderTheme] ?? 0, lessThanOrEqualTo(1));
    expect(counts[TweenAnimationBuilder<double>] ?? 0, lessThanOrEqualTo(8));
    expect(counts[Material] ?? 0, lessThanOrEqualTo(18));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('timeline scrub isolates relayout boundaries, SliderTheme churn, and label builds', (
    t,
  ) async {
    final seeks = <int>[];
    await mountSheet(t, showDetails: false, playing: true, onSeekMs: seeks.add);

    await t.tapAt(_closedPoint);
    await t.pump();
    for (var i = 0; i < 90; i++) {
      await t.pump(const Duration(microseconds: 8333));
    }

    final sliderFinder = find.byType(Slider);
    final timelineFinder = find.byType(PlaybackTimeline);
    expect(sliderFinder, findsOneWidget);

    // Verify both the slider box and the elapsed timestamp sit inside hard
    // relayout boundaries below PlaybackTimeline's Column so neither can
    // propagate layout up to PlayerSheet's Stack during scrubbing.
    final sheetStack = t.renderObject(
      find.descendant(of: find.byType(PlayerSheet), matching: find.byType(Stack)).first,
    );
    final timelineColumn = t.renderObject(
      find.descendant(of: timelineFinder, matching: find.byType(Column)).first,
    );
    final sliderBox = t.renderObject(sliderFinder);
    final elapsedBox = t.renderObject(find.text('0:18'));

    sliderBox.markNeedsLayout();
    expect(timelineColumn.debugNeedsLayout, isFalse);
    expect(sheetStack.debugNeedsLayout, isFalse);
    await t.pump();

    elapsedBox.markNeedsLayout();
    expect(timelineColumn.debugNeedsLayout, isFalse);
    expect(sheetStack.debugNeedsLayout, isFalse);
    await t.pump();

    // Timestamp Stack must not clip the 1.28x scaled scrub readout.
    final timestampStack = t.widget<Stack>(
      find.descendant(of: timelineFinder, matching: find.byType(Stack)).first,
    );
    expect(timestampStack.clipBehavior, Clip.none);

    final rect = t.getRect(sliderFinder);
    late double previewBeforeRelease;
    late double dragTrackHeight;
    late Size dragThumbSize;

    final scrubCounts = await _recordRebuilds(() async {
      final g = await t.startGesture(rect.center);
      await t.pump();
      for (var i = 1; i <= 53; i++) {
        await g.moveTo(rect.center + Offset(rect.width * 0.22 * (i / 53), 0));
        await t.pump(const Duration(microseconds: 8333));
      }
      previewBeforeRelease = t.widget<Slider>(sliderFinder).value;
      final dragTheme = SliderTheme.of(t.element(sliderFinder));
      dragTrackHeight = dragTheme.trackHeight!;
      dragThumbSize = dragTheme.thumbSize!.resolve(const <WidgetState>{})!;
      await g.up();
      await t.pump();
    });

    expect(scrubCounts[SliderTheme] ?? 0, 2);
    expect(scrubCounts[PlaybackTimeline] ?? 0, 2);
    expect(scrubCounts[TweenAnimationBuilder<double>] ?? 0, 0);
    // 22% of 45s spans ~10 whole seconds across 53 drag steps.
    expect(scrubCounts[Text] ?? 0, lessThanOrEqualTo(14));

    // Exact drag theme, live seek commit, and resting recovery remain intact.
    expect(dragTrackHeight, 10.0);
    expect(dragThumbSize, const Size(6.5, 35.0));
    expect(seeks, [(previewBeforeRelease * 45000).round()]);

    final restTheme = SliderTheme.of(t.element(sliderFinder));
    expect(restTheme.trackHeight, 5.8);
    expect(restTheme.thumbSize!.resolve(const <WidgetState>{}), const Size(5.0, 29.0));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('PlayButton skips IconButton rebuilds while moving and settles cleanly', (t) async {
    final progress = ValueNotifier<Position?>(
      Position(loadId: 1, positionMs: 15000, durationMs: 60000, advancing: false),
    );
    final clock = PlaybackClock(vsync: const TestVSync(), progress: progress);
    addTearDown(() {
      clock.dispose();
      progress.dispose();
    });

    var diameter = 68.0;
    var transfer = 0.0;
    var moving = false;
    late StateSetter setHostState;

    await t.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.dark),
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (_, setState) {
                setHostState = setState;
                return PlayButton(
                  playing: false,
                  clock: clock,
                  diameter: diameter,
                  transfer: transfer,
                  moving: moving,
                  progress: progress,
                  onPressed: () {},
                );
              },
            ),
          ),
        ),
      ),
    );

    final iconFinder = find.descendant(
      of: find.byType(PlayButton),
      matching: find.byType(IconButton),
    );

    final motionCounts = await _recordRebuilds(() async {
      for (var i = 1; i <= 30; i++) {
        final p = i / 30;
        setHostState(() {
          moving = true;
          diameter = 68.0 + 30.0 * p;
          transfer = p;
        });
        await t.pump(const Duration(microseconds: 8333));
        final expectedButtonSize = diameter - 2 * (6 - transfer);
        expect(t.getRect(iconFinder).width, closeTo(expectedButtonSize, 0.05));
      }
    });

    expect(motionCounts[IconButton] ?? 0, 0);
    expect(motionCounts[TweenAnimationBuilder<double>] ?? 0, 0);

    // Settling restores native 88x88 layout in a single IconButton rebuild.
    final settleCounts = await _recordRebuilds(() async {
      setHostState(() => moving = false);
      await t.pump();
    });
    expect(settleCounts[IconButton] ?? 0, 1);
    expect(t.getRect(iconFinder).size, const Size.square(88));
  });

  testWidgets(
    'PlaybackTimeline reduced motion schedules zero animation tickers on scrub/key seek',
    (t) async {
      final seeks = <int>[];
      await mountSheet(
        t,
        showDetails: false,
        playing: true,
        disableAnimations: true,
        onSeekMs: seeks.add,
      );

      await t.tapAt(_closedPoint);
      await t.pump();
      expect(t.binding.transientCallbackCount, 0);

      final sliderFinder = find.byType(Slider);
      expect(sliderFinder, findsOneWidget);

      // Keyboard seek commits immediately and settles with zero idle tickers.
      t.widget<Slider>(sliderFinder).focusNode!.requestFocus();
      await t.pumpAndSettle();
      expect(t.binding.transientCallbackCount, 0);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      expect(seeks, hasLength(1));
      await t.pumpAndSettle();
      expect(t.binding.transientCallbackCount, 0);

      // Drag scrub snaps swell/wave immediately without scheduling timeline tickers;
      // Material's internal Slider overlay animation settles cleanly on release.
      final rect = t.getRect(sliderFinder);
      final g = await t.startGesture(rect.center);
      await t.pump();
      await g.moveBy(const Offset(40, 0));
      await t.pump();
      expect(SliderTheme.of(t.element(sliderFinder)).trackHeight, 10.0);
      await g.up();
      await t.pumpAndSettle();
      expect(seeks, hasLength(2));
      expect(SliderTheme.of(t.element(sliderFinder)).trackHeight, 5.8);
      expect(t.binding.transientCallbackCount, 0);
      await t.pumpWidget(const SizedBox());
    },
  );
}
