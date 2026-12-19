import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';

void main() {
  testWidgets('press slots grow and shrink during a press', (t) async {
    Widget slots(int count) => MaterialApp(
      home: PressSpring(
        weights: List.filled(count, 1.0),
        identities: List.generate(count, (i) => i),
        builder: (_, value, scope, child) => Row(
          children: [
            for (var i = 0; i < count; i++)
              scope.trackPointer(
                i,
                enabled: true,
                child: SizedBox.square(key: ValueKey(i), dimension: 48),
              ),
          ],
        ),
      ),
    );
    await t.pumpWidget(slots(1));
    await t.pumpWidget(slots(2));
    final gesture = await t.startGesture(t.getCenter(find.byKey(const ValueKey(1))));
    await t.pump();
    await t.pumpWidget(slots(1));
    await gesture.up();
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey(1)), findsNothing);
    expect(t.takeException(), isNull);
  });

  Widget harness({
    required ValueNotifier<Position?> progress,
    bool playing = false,
    VoidCallback? onPressed,
    PlaybackClock? clock,
    double diameter = 68,
    double transfer = 0,
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('en'),
    bool disableAnimations = false,
    double textScale = 1.0,
    double? touchSlop,
    Widget Function(Widget child)? wrap,
  }) {
    clock?.update(
      progress: progress,
      active: playing && onPressed != null,
      reduced: disableAnimations,
    );
    final button = PlayButton(
      playing: playing,
      clock: clock ?? AlwaysStoppedAnimation(progress.value.fraction),
      diameter: diameter,
      transfer: transfer,
      progress: progress,
      onPressed: onPressed,
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(brightness),
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(400, 890),
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
          gestureSettings: DeviceGestureSettings(touchSlop: touchSlop ?? kTouchSlop),
        ),
        child: Scaffold(body: Center(child: wrap == null ? button : wrap(button))),
      ),
    );
  }

  Finder buttonFinder() =>
      find.descendant(of: find.byType(PlayButton), matching: find.byType(IconButton));

  Finder trackFinder() => find.descendant(
    of: find.byType(PlayButton),
    matching: find.byKey(const ValueKey('play-progress-ring')),
  );

  Finder haloFinder() =>
      find.descendant(of: find.byType(PlayButton), matching: find.byType(DecoratedBox));

  double liveScale(WidgetTester t, {double diameter = 68, double transfer = 0}) {
    final restSize = diameter - 2 * (6 - transfer);
    return t.getRect(buttonFinder()).width / restSize;
  }

  double buttonRadius(WidgetTester t, {Set<WidgetState> states = const {}}) {
    final button = t.widget<IconButton>(buttonFinder());
    final shape = button.style!.shape!.resolve(states)! as RoundedSuperellipseBorder;
    return shape.borderRadius.resolve(TextDirection.ltr).topLeft.x;
  }

  double haloRadius(WidgetTester t) {
    final box = t.widget<DecoratedBox>(haloFinder().first);
    final decoration = box.decoration as ShapeDecoration;
    final shape = decoration.shape as RoundedSuperellipseBorder;
    return shape.borderRadius.resolve(TextDirection.ltr).topLeft.x;
  }

  group('PlayButton immediate pointer down and M3E spring release', () {
    testWidgets(
      'compresses immediately on pointer down before kPressTimeout, even inside a competing drag',
      (t) async {
        final progress = ValueNotifier<Position?>(
          Position(positionMs: 12000, durationMs: 45000, advancing: false),
        );
        addTearDown(progress.dispose);

        await t.pumpWidget(
          harness(
            progress: progress,
            onPressed: () {},
            wrap: (child) => GestureDetector(
              behavior: HitTestBehavior.translucent,
              onVerticalDragUpdate: (_) {},
              child: child,
            ),
          ),
        );

        expect(find.byType(AnimatedScale), findsNothing);
        expect(liveScale(t), closeTo(1.0, 0.001));

        final g = await t.startGesture(t.getCenter(buttonFinder()));
        await t.pump();
        await t.pump(const Duration(milliseconds: 32));
        expect(liveScale(t), lessThan(0.985));

        await g.cancel();
        await t.pumpAndSettle();
        expect(liveScale(t), closeTo(1.0, 0.001));
      },
    );

    testWidgets('reaches 0.93 pressed scale and springs past 1.0 cleanly on release', (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 12000, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      var calls = 0;

      await t.pumpWidget(harness(progress: progress, onPressed: () => calls++));

      final g = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(liveScale(t), closeTo(0.93, 0.004));

      await g.up();
      expect(calls, 1);

      var maxScale = 0.0;
      for (var i = 0; i < 30; i++) {
        await t.pump(const Duration(milliseconds: 16));
        final s = liveScale(t);
        if (s > maxScale) maxScale = s;
      }
      // Subtle M3E expressiveFastSpatial overshoot past 1.0 (~1.0067).
      expect(maxScale, greaterThan(1.003));
      expect(maxScale, lessThan(1.015));

      await t.pumpAndSettle();
      expect(liveScale(t), closeTo(1.0, 0.001));
      expect(calls, 1);
    });
  });

  group('PlayButton short taps do not stick', () {
    testWidgets('zero-frame down and up taps once and stays at rest', (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 12000, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      var calls = 0;

      await t.pumpWidget(harness(progress: progress, onPressed: () => calls++));

      final g = await t.startGesture(t.getCenter(buttonFinder()));
      await g.up();
      expect(calls, 1);

      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(liveScale(t), closeTo(1.0, 0.001));
      await t.pump(const Duration(milliseconds: 500));
      expect(liveScale(t), closeTo(1.0, 0.001));
      expect(calls, 1);
    });

    testWidgets('1-frame tap and rapid double tap settle cleanly to rest', (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 12000, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      var calls = 0;

      await t.pumpWidget(harness(progress: progress, onPressed: () => calls++));

      final g1 = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      expect(liveScale(t), lessThan(0.995));
      await g1.up();
      expect(calls, 1);

      await t.pump(const Duration(milliseconds: 32));
      final g2 = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      await g2.up();
      expect(calls, 2);

      await t.pumpAndSettle();
      expect(liveScale(t), closeTo(1.0, 0.001));
    });
  });

  testWidgets('collapsed ring batches subpixel ticks and unchanged semantic percentages', (
    t,
  ) async {
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 15000, durationMs: 60000, advancing: true),
    );
    final clock = PlaybackClock(vsync: t, progress: progress);
    addTearDown(progress.dispose);
    addTearDown(clock.dispose);
    await t.pumpWidget(harness(progress: progress, playing: true, onPressed: () {}, clock: clock));
    await t.pump();
    final ring = trackFinder();
    final boundary = t.element(ring).findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
    Semantics semantics() => t.element(ring).findAncestorWidgetOfExactType<Semantics>()!;
    final initial = semantics();
    expect(initial.properties.value, '25%');
    boundary.debugResetMetrics();
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 8));
    }
    expect(boundary.debugAsymmetricPaintCount, 0);
    progress.value = Position(positionMs: 15250, durationMs: 60000, advancing: true);
    await t.pump(const Duration(milliseconds: 200));
    expect(semantics(), same(initial));
    expect(boundary.debugAsymmetricPaintCount, 1);
    progress.value = Position(positionMs: 30000, durationMs: 60000, advancing: true);
    await t.pump();
    expect(semantics().properties.value, '50%');
    expect(boundary.debugAsymmetricPaintCount, 2);
    await t.pumpWidget(const SizedBox());
  });

  group('PlayButton preserves progress tracking real shape and tap hitbox', () {
    testWidgets(
      'progress ring, halo, and button stay concentric across press and play/pause morph',
      (t) async {
        final progress = ValueNotifier<Position?>(
          Position(positionMs: 15000, durationMs: 60000, advancing: false),
        );
        final clock = PlaybackClock(vsync: const TestVSync(), progress: progress);
        addTearDown(() {
          progress.dispose();
          clock.dispose();
        });
        var playing = false;

        await t.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) => harness(
              progress: progress,
              clock: clock,
              playing: playing,
              onPressed: () {
                setState(() => playing = !playing);
                progress.value = Position(positionMs: 15000, durationMs: 60000, advancing: playing);
              },
            ),
          ),
        );

        void verifyGeometry() {
          final rRest = buttonRadius(t);
          final rPressed = buttonRadius(t, states: const {WidgetState.pressed});
          // M3E pressed corner morph must not diverge IconButton from the track.
          expect(rPressed, closeTo(rRest, 0.001));
          expect(haloRadius(t), closeTo(rRest + 6.0, 0.001));
          final btnScale = t.getRect(buttonFinder()).width / 56.0;
          final trackScale = t.getRect(trackFinder()).width / 68.0;
          expect(trackScale, closeTo(btnScale, 0.001));
        }

        expect(buttonRadius(t), closeTo(28.0, 0.01));
        verifyGeometry();

        final g = await t.startGesture(t.getCenter(buttonFinder()));
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(milliseconds: 24));
          verifyGeometry();
        }

        await g.up();
        expect(playing, isTrue);
        await t.pump(const Duration(milliseconds: 20));
        verifyGeometry();
        progress.value = Position(positionMs: 15250, durationMs: 60000, advancing: true);

        // Verify progress ring stays locked to button shape throughout morph & spring.
        for (var i = 0; i < 20; i++) {
          await t.pump(const Duration(milliseconds: 20));
          verifyGeometry();
        }
        expect(buttonRadius(t), closeTo(16.0, 0.05));
        expect(clock.value, greaterThan(15250 / 60000));

        // Stop advancing so pumpAndSettle completes deterministically.
        progress.value = Position(positionMs: 16000, durationMs: 60000, advancing: false);
        await t.pumpAndSettle();
        expect(liveScale(t), closeTo(1.0, 0.001));
        expect(buttonRadius(t), closeTo(16.0, 0.01));
      },
    );

    testWidgets(
      'preserves exact IconButton tap hitbox (excludes outer gutter, stable while scaled)',
      (t) async {
        final progress = ValueNotifier<Position?>(
          Position(positionMs: 0, durationMs: 45000, advancing: false),
        );
        addTearDown(progress.dispose);
        var calls = 0;

        for (final (diameter, transfer, expectedSize) in [(68.0, 0.0, 56.0), (98.0, 1.0, 88.0)]) {
          calls = 0;
          await t.pumpWidget(
            harness(
              progress: progress,
              diameter: diameter,
              transfer: transfer,
              onPressed: () => calls++,
            ),
          );

          final outer = t.getRect(find.byType(PlayButton));
          final btn = t.getRect(buttonFinder());
          expect(outer.size, Size.square(diameter));
          expect(btn.size, Size.square(expectedSize));

          // Tapping in the outer gutter does not press or activate.
          final gutterTap = await t.startGesture(Offset(outer.left + 2, outer.center.dy));
          await t.pump();
          await t.pump(const Duration(milliseconds: 60));
          expect(liveScale(t, diameter: diameter, transfer: transfer), closeTo(1.0, 0.001));
          await gutterTap.up();
          await t.pumpAndSettle();
          expect(calls, 0);

          // Tapping 1 px inside IconButton edge presses and activates.
          final edgePoint = Offset(btn.right - 1, btn.center.dy);
          final edgeTap = await t.startGesture(edgePoint);
          await t.pump();
          await t.pump(const Duration(milliseconds: 32));
          expect(liveScale(t, diameter: diameter, transfer: transfer), lessThan(0.985));
          await edgeTap.up();
          expect(calls, 1);

          // Immediately re-tapping the same resting edge while still scaled
          // still hits the unshrunk logical hitbox.
          await t.pump(const Duration(milliseconds: 16));
          final rapidEdge = await t.startGesture(edgePoint);
          await rapidEdge.up();
          expect(calls, 2);
          await t.pumpAndSettle();
        }
      },
    );
  });

  group('PlayButton drag cancellation, slop, and mouse parity', () {
    testWidgets('dragging past touchSlop cancels press before up and allows later tap', (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 0, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      var calls = 0;
      var dragUpdates = 0;

      await t.pumpWidget(
        harness(
          progress: progress,
          diameter: 98,
          transfer: 1,
          onPressed: () => calls++,
          wrap: (child) => GestureDetector(
            behavior: HitTestBehavior.translucent,
            onVerticalDragUpdate: (_) => dragUpdates++,
            child: child,
          ),
        ),
      );

      final g = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(liveScale(t, diameter: 98, transfer: 1), lessThan(0.945));

      // 24 px vertical drag stays inside the 88 px button but exceeds kTouchSlop.
      await g.moveBy(const Offset(0, -24));
      await t.pump();
      await g.moveBy(const Offset(0, -8));
      await t.pump();
      await t.pumpAndSettle();
      expect(liveScale(t, diameter: 98, transfer: 1), closeTo(1.0, 0.001));
      expect(dragUpdates, greaterThan(0));

      await g.up();
      await t.pumpAndSettle();
      expect(calls, 0);

      await t.tap(buttonFinder());
      await t.pumpAndSettle();
      expect(calls, 1);
    });

    testWidgets('aligns move cancellation with MediaQuery gestureSettings touchSlop', (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 0, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      var calls = 0;

      await t.pumpWidget(harness(progress: progress, onPressed: () => calls++, touchSlop: 8));

      final shrink = await t.startGesture(t.getCenter(buttonFinder()));
      await shrink.moveBy(const Offset(0, -10));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(liveScale(t), closeTo(1.0, 0.001));
      await shrink.up();
      await t.pumpAndSettle();
      expect(calls, 0);

      await t.pumpWidget(harness(progress: progress, onPressed: () => calls++, touchSlop: 24));

      final expand = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(liveScale(t), lessThan(0.945));

      // 20 px exceeds default 18 px slop but stays within custom 24 px slop.
      await expand.moveBy(const Offset(0, -20));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(liveScale(t), lessThan(0.945));
      await expand.up();
      await t.pumpAndSettle();
      expect(calls, 1);
      expect(liveScale(t), closeTo(1.0, 0.001));
    });

    testWidgets('aligns mouse press feedback to primary button activation', (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 0, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      var calls = 0;

      await t.pumpWidget(harness(progress: progress, onPressed: () => calls++));
      final center = t.getCenter(buttonFinder());

      for (final buttons in [
        kSecondaryMouseButton,
        kMiddleMouseButton,
        kPrimaryMouseButton | kSecondaryMouseButton,
      ]) {
        final g = await t.startGesture(center, kind: PointerDeviceKind.mouse, buttons: buttons);
        await t.pump();
        await t.pump(const Duration(milliseconds: 160));
        expect(liveScale(t), closeTo(1.0, 0.001));
        await g.up();
        await t.pumpAndSettle();
        expect(calls, 0);
      }

      // Primary mouse down compresses immediately and activates on up.
      final primary = await t.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
      );
      await primary.moveBy(const Offset(6, 0));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(liveScale(t), lessThan(0.985));
      await primary.up();
      await t.pumpAndSettle();
      expect(calls, 1);
      expect(liveScale(t), closeTo(1.0, 0.001));

      // Adding secondary mouse button mid-press cancels press feedback cleanly.
      final pointer = TestPointer(10, PointerDeviceKind.mouse);
      await t.sendEventToBinding(pointer.down(center, buttons: kPrimaryMouseButton));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(liveScale(t), lessThan(0.945));

      await t.sendEventToBinding(
        pointer.move(
          center + const Offset(2, 0),
          buttons: kPrimaryMouseButton | kSecondaryMouseButton,
        ),
      );
      await t.pumpAndSettle();
      expect(liveScale(t), closeTo(1.0, 0.001));

      await t.sendEventToBinding(pointer.up());
      await t.pumpAndSettle();
      expect(calls, 1);
    });
  });

  group('PlayButton disabled, reduced motion, themes, and accessibility', () {
    testWidgets('disabled button does not scale or fire, and disables cleanly mid-press', (
      t,
    ) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 0, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      var calls = 0;

      await t.pumpWidget(harness(progress: progress, onPressed: null));
      final g1 = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(liveScale(t), closeTo(1.0, 0.001));
      await g1.up();
      await t.pumpAndSettle();
      expect(calls, 0);

      // Enable, hold mid-press, then disable while pointer is down.
      await t.pumpWidget(harness(progress: progress, onPressed: () => calls++));
      final g2 = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(liveScale(t), lessThan(0.945));

      await t.pumpWidget(harness(progress: progress, onPressed: null));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(liveScale(t), closeTo(1.0, 0.001));

      await g2.up();
      await t.pumpAndSettle();
      expect(calls, 0);
    });

    testWidgets('reduced motion suppresses scale while keeping taps and snaps safely mid-press', (
      t,
    ) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 12000, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      var calls = 0;

      await t.pumpWidget(
        harness(progress: progress, onPressed: () => calls++, disableAnimations: true),
      );

      final g1 = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(liveScale(t), closeTo(1.0, 0.001));
      await g1.up();
      await t.pump();
      expect(calls, 1);
      expect(liveScale(t), closeTo(1.0, 0.001));

      // Enable reduced motion mid-press without throwing.
      await t.pumpWidget(
        harness(progress: progress, onPressed: () => calls++, disableAnimations: false),
      );
      final g2 = await t.startGesture(t.getCenter(buttonFinder()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(liveScale(t), lessThan(0.945));

      await t.pumpWidget(
        harness(progress: progress, onPressed: () => calls++, disableAnimations: true),
      );
      await t.pump();
      expect(t.takeException(), isNull);
      expect(liveScale(t), closeTo(1.0, 0.001));

      await g2.cancel();
      await t.pump();
      expect(calls, 1);
    });

    testWidgets(
      'supports keyboard activation, both themes, and localized semantics at 2x text scale',
      (t) async {
        final progress = ValueNotifier<Position?>(
          Position(positionMs: 18000, durationMs: 45000, advancing: false),
        );
        addTearDown(progress.dispose);
        var calls = 0;

        final semantics = t.ensureSemantics();
        try {
          for (final (brightness, locale, expectedLabel) in [
            (Brightness.light, const Locale('en'), 'Play'),
            (Brightness.dark, const Locale('fr'), 'Lire'),
          ]) {
            await t.pumpWidget(
              harness(
                progress: progress,
                onPressed: () => calls++,
                brightness: brightness,
                locale: locale,
                textScale: 2.0,
              ),
            );
            expect(
              t.getSemantics(find.byTooltip(expectedLabel)),
              matchesSemantics(
                tooltip: expectedLabel,
                isButton: true,
                isEnabled: true,
                hasEnabledState: true,
                isFocusable: true,
                hasTapAction: true,
                hasFocusAction: true,
              ),
            );
          }

          await t.sendKeyEvent(LogicalKeyboardKey.tab);
          await t.pump();
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(calls, 1);

          await t.sendKeyEvent(LogicalKeyboardKey.space);
          await t.pumpAndSettle();
          expect(calls, 2);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets('fades progress ring directly in painter without spawning an Opacity layer', (
      t,
    ) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 18000, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);

      await t.pumpWidget(harness(progress: progress, transfer: 0.45, onPressed: () {}));
      expect(
        find.descendant(of: find.byType(PlayButton), matching: find.byType(Opacity)),
        findsNothing,
      );
      expect(trackFinder(), findsOneWidget);
    });
  });
}
