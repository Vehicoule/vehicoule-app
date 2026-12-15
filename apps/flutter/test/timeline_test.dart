import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/timeline.dart';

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
    int load = 1,
    int ms = 15000,
    int duration = 60000,
    bool enabled = true,
    bool reduced = false,
    bool moving = false,
    bool vertical = false,
  }) async {
    final sample = Position(loadId: load, positionMs: ms, durationMs: duration, advancing: moving);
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
                    key: ValueKey((load, enabled, duration)),
                    sample: sample,
                    clock: clock,
                    onSeek: enabled ? seeks.add : null,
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
  Future<TestGesture> start(WidgetTester t) async {
    final g = await t.startGesture(t.getCenter(slider));
    await t.pump();
    await t.pump(const Duration(milliseconds: 180));
    await g.moveBy(const Offset(30, 0));
    await g.moveBy(const Offset(55, 0));
    await t.pump();
    return g;
  }

  testWidgets('Drag previews locally, grows without reflow and commits once', (t) async {
    await mount(t);
    final rect = t.getRect(slider);
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(height(t), 10);
    final g = await start(t);
    expect(t.getRect(slider), rect);
    expect(height(t), 20);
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
    expect(height(t), 10);
  });
  testWidgets('Playback coasts through stale reports and delayed seek confirmation', (t) async {
    await mount(t, moving: true);
    final g = await start(t);
    await g.up();
    await t.pump();
    final target = seeks.single;
    double last = value(t);
    for (int i = 1; i <= 60; i++) {
      final ms = i * 16;
      await t.pump(const Duration(milliseconds: 16));
      if (i == 6) await mount(t, moving: true, ms: 15000 + ms);
      if (i == 15 || i == 31 || i == 47) await mount(t, moving: true, ms: target + ms - 100);
      final current = value(t);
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
}
