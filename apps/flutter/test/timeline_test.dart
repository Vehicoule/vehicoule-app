import 'dart:ui' show SemanticsAction;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/timeline.dart';

import 'playback_clock_test_support.dart';

// Inspect the rendered handle, since interpolated frames deliberately leave
// the Material slider's keyboard and semantics value unchanged.
double paintedFraction(WidgetTester tester) {
  final slider = find.byType(Slider);
  final width = tester.getSize(slider).width - 16;
  late double fraction;
  double translation = 0;
  expect(
    slider,
    paints..something((method, args) {
      if (method == #translate) translation = args.first as double;
      if (method != #drawRRect) return false;
      final rect = args.first as RRect;
      if (rect.height < 20) return false;
      fraction = (translation + rect.center.dx) / width;
      return true;
    }),
  );
  return fraction;
}

void main() {
  final slider = find.byType(Slider);
  late ValueNotifier<Position?> progress;
  late PlaybackClock clock;
  late List<int> seeks;
  setUp(() {
    progress = ValueNotifier<Position?>(
      Position(loadId: 1, positionMs: 15000, durationMs: 60000, advancing: false),
    );
    clock = PlaybackClock(vsync: const TestVSync(), progress: progress);
    seeks = [];
    addTearDown(() {
      clock.dispose();
      progress.dispose();
    });
  });

  Future<void> mount(
    WidgetTester t, {
    int? load = 1,
    int ms = 15000,
    int duration = 60000,
    bool hasSample = true,
    bool enabled = true,
    bool reduced = false,
    bool moving = false,
    bool vertical = false,
    bool keyed = true,
  }) async {
    final sample = hasSample
        ? Position(loadId: load, positionMs: ms, durationMs: duration, advancing: moving)
        : null;
    progress.value = sample;
    clock.update(active: moving && enabled, reduced: reduced);
    await t.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.dark),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Scaffold(
            body: GestureDetector(
              onVerticalDragUpdate: vertical ? (_) {} : null,
              child: Center(
                child: SizedBox(
                  width: 360,
                  child: PlaybackTimeline(
                    key: keyed ? const ValueKey('track') : null,
                    sample: sample,
                    progress: progress,
                    clock: clock,
                    onSeek: enabled ? acceptSeeks(seeks.add) : null,
                    transfer: 1,
                    labels: 1,
                    origin: 0,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  double value(WidgetTester t) => t.widget<Slider>(slider).value;
  double height(WidgetTester t) => SliderTheme.of(t.element(slider)).trackHeight!;
  Size thumbSize(WidgetTester t) =>
      SliderTheme.of(t.element(slider)).thumbSize!.resolve(<WidgetState>{})!;
  Future<TestGesture> start(WidgetTester t) async {
    final g = await t.startGesture(t.getCenter(slider));
    await t.pump();
    await t.pump(const Duration(milliseconds: 180));
    await g.moveBy(const Offset(30, 0));
    await g.moveBy(const Offset(55, 0));
    await t.pump();
    return g;
  }

  testWidgets('Playback repaints the slider independently of its surroundings', (t) async {
    await mount(t, moving: true);
    final boundary = t.element(slider).findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
    boundary.debugResetMetrics();
    final control = t.widget<Slider>(slider);
    final label = t.widget<Text>(find.text('0:15'));
    final initial = paintedFraction(t);
    await t.pump(const Duration(milliseconds: 16));
    clock.update(active: false);
    expect(paintedFraction(t), greaterThan(initial));
    expect(t.widget<Slider>(slider), same(control));
    expect(t.widget<Text>(find.text('0:15')), same(label));
    expect(boundary.debugAsymmetricPaintCount, greaterThan(0));
    expect(boundary.debugSymmetricPaintCount, 0);
  });

  testWidgets('host polls refresh keyboard and semantics without rebuilding the timeline', (
    t,
  ) async {
    await mount(t, moving: true);
    final timeline = t.widget<PlaybackTimeline>(find.byType(PlaybackTimeline));
    progress.value = Position(loadId: 1, positionMs: 30000, durationMs: 60000, advancing: true);
    await t.pump();
    expect(t.widget<PlaybackTimeline>(find.byType(PlaybackTimeline)), same(timeline));
    expect(find.semantics.byAction(SemanticsAction.increase).evaluate().single.value, '0:30');
    expect(value(t), closeTo(.5, .001));
    final control = t.widget<Slider>(slider);
    await t.pump(const Duration(milliseconds: 16));
    expect(t.widget<Slider>(slider), same(control));
    control.focusNode!.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(seeks.single, greaterThan(30000));
    clock.cancelPendingSeek();
  });

  testWidgets('a second boundary repaints only the timestamp subtree', (t) async {
    await mount(t, ms: 15950, moving: true);
    await t.pump();
    final boundary = t
        .element(find.text('0:15'))
        .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
    boundary.debugResetMetrics();
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('0:16'), findsOneWidget);
    expect(boundary.debugAsymmetricPaintCount, greaterThan(0));
    expect(boundary.debugSymmetricPaintCount, 0);
  });

  testWidgets('elapsed time ignores polls within a second and changes at the boundary', (t) async {
    await mount(t, ms: 15000);
    final label = t.widget<Text>(find.text('0:15'));
    for (final ms in [15250, 15500, 15750, 15999]) {
      await mount(t, ms: ms);
      expect(t.widget<Text>(find.text('0:15')), same(label));
    }
    await mount(t, ms: 16000);
    expect(find.text('0:16'), findsOneWidget);
  });

  testWidgets('Active track stays 5.8 dp across pause and play over a 4.0 dp inactive bar', (
    t,
  ) async {
    bool inactiveTrack(double expectedHeight, Symbol method, List<dynamic> args) =>
        method == #drawRRect &&
        args.isNotEmpty &&
        args.first is RRect &&
        ((args.first as RRect).height - expectedHeight).abs() < 1e-5;
    bool activeStroke(
      Symbol expectedMethod,
      double expectedWidth,
      Symbol method,
      List<dynamic> a,
    ) =>
        method == expectedMethod &&
        a.isNotEmpty &&
        a.last is Paint &&
        ((a.last as Paint).strokeWidth - expectedWidth).abs() < 1e-5;

    await mount(t);
    expect(height(t), 5.8);
    expect(thumbSize(t), const Size(4, 22));
    expect(SliderTheme.of(t.element(slider)).trackGap, 4);
    expect(
      slider,
      paints
        ..something((m, a) => inactiveTrack(4.0, m, a))
        ..something((m, a) => activeStroke(#drawLine, 5.8, m, a)),
    );
    expect(t.binding.transientCallbackCount, 0);

    await mount(t, moving: true);
    await t.pump(const Duration(milliseconds: 250));
    expect(height(t), 5.8);
    expect(thumbSize(t), const Size(4, 22));
    expect(
      slider,
      paints
        ..something((m, a) => inactiveTrack(4.0, m, a))
        ..something((m, a) => activeStroke(#drawPath, 5.8, m, a)),
    );

    final g = await start(t);
    await t.pump(const Duration(milliseconds: 100));
    expect(height(t), 10);
    expect(thumbSize(t), const Size(6.5, 35));
    expect(
      slider,
      paints
        ..something((m, a) => inactiveTrack(8.2, m, a))
        ..something((m, a) => activeStroke(#drawLine, 10.0, m, a)),
    );

    await g.up();
    await mount(t, moving: false);
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    expect(height(t), 5.8);
    expect(thumbSize(t), const Size(4, 22));
    expect(t.binding.transientCallbackCount, 0);
  });

  testWidgets('Early playback draws a rounded active stub and reduced motion stays flat', (
    t,
  ) async {
    await mount(t, ms: 1500, duration: 60000);
    expect(
      slider,
      paints
        ..something(
          (m, a) =>
              m == #drawRRect &&
              a.isNotEmpty &&
              a.first is RRect &&
              ((a.first as RRect).height - 4.0).abs() < 1e-5,
        )
        ..circle()
        ..circle(),
    );

    await mount(t, ms: 15000, duration: 60000, moving: true, reduced: true);
    await t.pumpAndSettle();
    expect(height(t), 5.8);
    expect(
      slider,
      paints..something(
        (m, a) =>
            m == #drawLine &&
            a.isNotEmpty &&
            a.last is Paint &&
            ((a.last as Paint).strokeWidth - 5.8).abs() < 1e-5,
      ),
    );
    expect(t.binding.transientCallbackCount, 0);
  });

  testWidgets('Drag previews locally, grows without reflow and commits once', (t) async {
    await mount(t);
    final rect = t.getRect(slider);
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(height(t), 5.8);
    expect(thumbSize(t), const Size(4, 22));
    final g = await start(t);
    expect(t.getRect(slider), rect);
    expect(height(t), 10);
    expect(thumbSize(t), const Size(6.5, 35));
    final preview = value(t);
    expect(preview, greaterThan(.5));
    await mount(t, ms: 16800);
    expect(value(t), preview);
    expect(seeks, isEmpty);
    await g.up();
    await t.pump();
    expect(seeks, [(preview * 60000).round()]);
    await mount(t, ms: 18000);
    expect(value(t), closeTo(preview, 1 / 60000));
    await mount(t, ms: seeks.single + 120);
    expect(value(t), clock.value);
    expect(value(t), closeTo((seeks.single + 120) / 60000, 1e-6));
    await t.pumpAndSettle();
    expect(height(t), 5.8);
    expect(thumbSize(t), const Size(4, 22));
  });
  testWidgets('Playback coasts through stale reports and delayed seek confirmation', (t) async {
    await mount(t, moving: true);
    final g = await start(t);
    await g.up();
    await t.pump();
    final target = seeks.single;
    double last = paintedFraction(t);
    for (int i = 1; i <= 60; i++) {
      final ms = i * 16;
      await t.pump(const Duration(milliseconds: 16));
      if (i == 6) await mount(t, moving: true, ms: 15000 + ms);
      if (i == 15 || i == 31 || i == 47) await mount(t, moving: true, ms: target + ms - 100);
      final current = paintedFraction(t);
      expect((current - last) * 60000, inInclusiveRange(10, 21), reason: 'frame $i');
      last = current;
    }
    expect(last, closeTo(clock.value, .00001));
    expect((last * 60000 - (target + 60 * 16 - 100)).abs(), lessThan(25));
    clock.update(active: false);
    await t.pumpAndSettle();
  });

  testWidgets('Pointer cancel discards the drag and a later tap seeks', (t) async {
    await mount(t);
    final g = await start(t);
    await g.cancel();
    await t.pumpAndSettle();
    expect(seeks, isEmpty);
    expect(value(t), .25);
    await t.tap(slider);
    await t.pump();
    expect(seeks, [30000]);
    await t.pump(const Duration(seconds: 1));
    expect(value(t), .25);
  });
  testWidgets('Vertical parent takes a held drag without seeking', (t) async {
    await mount(t, vertical: true);
    final g = await t.startGesture(t.getCenter(slider));
    await t.pump(const Duration(milliseconds: 150));
    await g.moveBy(const Offset(0, 60));
    await g.up();
    await t.pumpAndSettle();
    expect(seeks, isEmpty);
    expect(value(t), .25);
  });
  testWidgets('Keyboard works after pointer cancellation', (t) async {
    await mount(t);
    final g = await start(t);
    await g.cancel();
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(seconds: 1));
    expect(seeks.single, greaterThan(15000));
  });
  testWidgets('Reload and disconnect invalidate an active gesture', (t) async {
    await mount(t);
    final g = await start(t);
    await mount(t, load: 2);
    await g.up();
    await t.pump();
    final second = await start(t);
    await mount(t, load: 2, enabled: false);
    await second.up();
    await t.pumpAndSettle();
    expect(seeks, isEmpty);
    expect(t.widget<Slider>(slider).onChanged, isNull);
    await mount(t, duration: 0);
    expect(t.widget<Slider>(slider).onChanged, isNull);
  });
  testWidgets('Keyboard seeks without a pointer and respects reduced motion', (t) async {
    await mount(t, reduced: true);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(seeks.single, greaterThan(15000));
    await t.pump(const Duration(seconds: 1));
  });
  testWidgets('Duration refinement on the same load preserves an active drag', (t) async {
    await mount(t);
    final g = await start(t);
    expect(height(t), 10);
    final beforeRefine = value(t);
    expect(beforeRefine, greaterThan(.5));

    await mount(t, ms: 15500, duration: 90000);
    expect(find.byKey(const ValueKey('track')), findsOneWidget);
    expect(height(t), 10);
    expect(value(t), beforeRefine);
    expect(find.text('1:30'), findsOneWidget);
    expect(seeks, isEmpty);

    await g.moveBy(const Offset(24, 0));
    await t.pump();
    final afterMove = value(t);
    expect(afterMove, greaterThan(beforeRefine));

    await g.up();
    await t.pump();
    expect(seeks, [(afterMove * 90000).round()]);
    expect(clock.positionMs, closeTo(seeks.single, 0.5));
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
  });
  testWidgets('LoadId-less duration change invalidates an active drag', (t) async {
    await mount(t, load: null, ms: 2000, duration: 10000);
    final g = await start(t);
    await mount(t, load: null, ms: 0);
    await g.moveBy(const Offset(20, 0));
    await g.up();
    await t.pumpAndSettle();
    expect(seeks, isEmpty);
    expect(height(t), 5.8);

    await t.tap(slider);
    await t.pump();
    expect(seeks, [30000]);
    await t.pump(const Duration(seconds: 1));
  });
  testWidgets('Unkeyed timeline tears down active gestures when unavailable or load changes', (
    t,
  ) async {
    await mount(t, keyed: false);

    // Load change tears down active drag without committing a seek on release.
    final g1 = await start(t);
    await mount(t, keyed: false, load: 2, ms: 5000);
    await g1.moveBy(const Offset(20, 0));
    await g1.up();
    await t.pumpAndSettle();
    expect(seeks, isEmpty);
    expect(height(t), 5.8);

    // Disconnect then reconnect while finger stays down must not resurrect the stale drag.
    final g2 = await start(t);
    await mount(t, keyed: false, load: 2, ms: 5000, enabled: false);
    await g2.moveBy(const Offset(20, 0));
    await mount(t, keyed: false, load: 2, ms: 5000);
    await g2.moveBy(const Offset(20, 0));
    await g2.up();
    await t.pumpAndSettle();
    expect(seeks, isEmpty);
    expect(height(t), 5.8);

    // Becoming unavailable via zero duration or null sample tears down safely.
    final g3 = await start(t);
    await mount(t, keyed: false, load: 2, ms: 5000, duration: 0);
    await g3.up();
    await t.pumpAndSettle();
    expect(seeks, isEmpty);

    await mount(t, keyed: false, load: 2, ms: 5000);
    final g4 = await start(t);
    await mount(t, keyed: false, hasSample: false);
    await g4.up();
    await t.pumpAndSettle();
    expect(seeks, isEmpty);

    // A new tap after recovery still seeks normally.
    await mount(t, keyed: false, load: 2, ms: 5000);
    await t.tap(slider);
    await t.pump();
    expect(seeks, [30000]);
    await t.pump(const Duration(seconds: 1));
  });
}
