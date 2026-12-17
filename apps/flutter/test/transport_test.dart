import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/transport.dart';

void main() {
  Widget harness({
    VoidCallback? previous,
    VoidCallback? next,
    String previousLabel = 'Previous',
    String nextLabel = 'Next',
    Brightness brightness = Brightness.light,
    bool disableAnimations = false,
    double textScale = 1.0,
    TextDirection textDirection = TextDirection.ltr,
    double? touchSlop,
  }) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(brightness),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(400, 890),
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
          gestureSettings: DeviceGestureSettings(touchSlop: touchSlop ?? kTouchSlop),
        ),
        child: Directionality(
          textDirection: textDirection,
          child: Scaffold(
            body: Center(
              child: TransportGroup(
                previous: previous,
                next: next,
                previousLabel: previousLabel,
                nextLabel: nextLabel,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Rect buttonRect(WidgetTester t, String tooltip) => t.getRect(find.byTooltip(tooltip));

  RoundedSuperellipseBorder buttonShape(WidgetTester t, String tooltip) {
    final button = t.widget<IconButton>(
      find.ancestor(of: find.byTooltip(tooltip), matching: find.byType(IconButton)),
    );
    return button.style!.shape!.resolve({})! as RoundedSuperellipseBorder;
  }

  BorderRadius resolvedRadius(
    WidgetTester t,
    String tooltip, {
    TextDirection textDirection = TextDirection.ltr,
  }) => buttonShape(t, tooltip).borderRadius.resolve(textDirection);

  group('TransportGroup rest geometry and appearance', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets('preserves exact B geometry and colors (${brightness.name})', (t) async {
        await t.pumpWidget(harness(previous: () {}, next: () {}, brightness: brightness));

        final groupRect = t.getRect(find.byType(TransportGroup));
        expect(groupRect.size, const Size(149, 62));

        expect(find.byType(IconButton), findsNWidgets(2));
        expect(find.byIcon(Icons.skip_previous_rounded), findsOneWidget);
        expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);

        final prevRect = buttonRect(t, 'Previous');
        final nextRect = buttonRect(t, 'Next');

        expect(prevRect.width, closeTo(68.5, 0.01));
        expect(nextRect.width, closeTo(68.5, 0.01));
        expect(prevRect.height, closeTo(54.0, 0.01));
        expect(nextRect.height, closeTo(54.0, 0.01));
        expect(prevRect.left - groupRect.left, closeTo(4.0, 0.01));
        expect(groupRect.right - nextRect.right, closeTo(4.0, 0.01));
        expect(prevRect.top - groupRect.top, closeTo(4.0, 0.01));
        expect(groupRect.bottom - prevRect.bottom, closeTo(4.0, 0.01));
        expect(nextRect.left - prevRect.right, closeTo(4.0, 0.01));

        final prevRadius = resolvedRadius(t, 'Previous');
        final nextRadius = resolvedRadius(t, 'Next');
        expect(prevRadius.topLeft.x, closeTo(27.0, 0.01));
        expect(prevRadius.bottomLeft.x, closeTo(27.0, 0.01));
        expect(prevRadius.topRight.x, closeTo(8.0, 0.01));
        expect(prevRadius.bottomRight.x, closeTo(8.0, 0.01));
        expect(nextRadius.topLeft.x, closeTo(8.0, 0.01));
        expect(nextRadius.bottomLeft.x, closeTo(8.0, 0.01));
        expect(nextRadius.topRight.x, closeTo(27.0, 0.01));
        expect(nextRadius.bottomRight.x, closeTo(27.0, 0.01));

        final expectedSurface = brightness == Brightness.dark
            ? const Color(0xff3e414a)
            : Colors.white;
        final expectedInk = brightness == Brightness.dark
            ? const Color(0xfff6f7fa)
            : const Color(0xff101114);
        final prevButton = t.widget<IconButton>(
          find.ancestor(of: find.byTooltip('Previous'), matching: find.byType(IconButton)),
        );
        expect(prevButton.style!.backgroundColor!.resolve({}), expectedSurface);
        expect(prevButton.style!.foregroundColor!.resolve({}), expectedInk);
      });
    }
  });

  group('TransportGroup press expansion and spring release', () {
    testWidgets('expands immediately on pointer down without waiting for kPressTimeout', (t) async {
      await t.pumpWidget(harness(previous: () {}, next: () {}));
      final gesture = await t.startGesture(buttonRect(t, 'Previous').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));

      expect(buttonRect(t, 'Previous').width, greaterThan(71.0));
      expect(buttonRect(t, 'Next').width, lessThan(66.0));

      await gesture.cancel();
      await t.pumpAndSettle();
    });

    testWidgets(
      'pressing Previous expands ~10 px, compresses Next, morphs inner radii, and settles with subtle spring',
      (t) async {
        var previousCalls = 0;
        var nextCalls = 0;
        await t.pumpWidget(harness(previous: () => previousCalls++, next: () => nextCalls++));

        final restGroup = t.getRect(find.byType(TransportGroup));
        final restPrev = buttonRect(t, 'Previous');
        final restNext = buttonRect(t, 'Next');

        final gesture = await t.startGesture(restPrev.center);
        await t.pump();
        for (var i = 0; i < 14; i++) {
          await t.pump(const Duration(milliseconds: 16));
          final p = buttonRect(t, 'Previous');
          final n = buttonRect(t, 'Next');
          expect(p.left, closeTo(restPrev.left, 0.01));
          expect(n.right, closeTo(restNext.right, 0.01));
          expect(n.left - p.right, closeTo(4.0, 0.01));
          expect(p.width + n.width, closeTo(137.0, 0.01));
        }

        final pressedPrev = buttonRect(t, 'Previous');
        final pressedNext = buttonRect(t, 'Next');
        expect(pressedPrev.width - restPrev.width, closeTo(10.0, 0.25));
        expect(restNext.width - pressedNext.width, closeTo(10.0, 0.25));
        expect(pressedNext.width, greaterThanOrEqualTo(48.0));
        expect(t.getRect(find.byType(TransportGroup)), restGroup);

        final pressedPrevRadius = resolvedRadius(t, 'Previous');
        final pressedNextRadius = resolvedRadius(t, 'Next');
        expect(pressedPrevRadius.topRight.x, closeTo(4.5, 0.2));
        expect(pressedNextRadius.topLeft.x, closeTo(11.5, 0.2));
        expect(pressedPrevRadius.topLeft.x, closeTo(27.0, 0.01));
        expect(pressedNextRadius.topRight.x, closeTo(27.0, 0.01));

        // Release and sample frames to verify subtle spring overshoot & settle.
        await gesture.up();
        expect(previousCalls, 1);
        expect(nextCalls, 0);

        var minWidthDuringRelease = pressedPrev.width;
        for (var i = 0; i < 30; i++) {
          await t.pump(const Duration(milliseconds: 16));
          final w = buttonRect(t, 'Previous').width;
          if (w < minWidthDuringRelease) minWidthDuringRelease = w;
        }
        // Subtle spring overshoot across rest (68.5) by ~0.3..1.5 px.
        final overshootPx = restPrev.width - minWidthDuringRelease;
        expect(overshootPx, greaterThan(0.3));
        expect(overshootPx, lessThan(1.5));

        await t.pumpAndSettle();
        expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
        expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));
        expect(resolvedRadius(t, 'Previous').topRight.x, closeTo(8.0, 0.01));
        expect(resolvedRadius(t, 'Next').topLeft.x, closeTo(8.0, 0.01));
      },
    );

    testWidgets('pressing Next mirrors expansion and compression', (t) async {
      var nextCalls = 0;
      await t.pumpWidget(harness(previous: () {}, next: () => nextCalls++));

      final restNext = buttonRect(t, 'Next');
      final gesture = await t.startGesture(restNext.center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(buttonRect(t, 'Next').width, closeTo(78.5, 0.25));
      expect(buttonRect(t, 'Previous').width, closeTo(58.5, 0.25));
      expect(resolvedRadius(t, 'Next').topLeft.x, closeTo(4.5, 0.2));
      expect(resolvedRadius(t, 'Previous').topRight.x, closeTo(11.5, 0.2));

      await gesture.up();
      await t.pumpAndSettle();
      expect(nextCalls, 1);
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
    });

    testWidgets('rapid switch and simultaneous multi-touch remain balanced', (t) async {
      var previousCalls = 0;
      var nextCalls = 0;
      await t.pumpWidget(harness(previous: () => previousCalls++, next: () => nextCalls++));

      final gPrev = await t.startGesture(buttonRect(t, 'Previous').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 64));
      expect(buttonRect(t, 'Previous').width, greaterThan(73.0));

      // Simultaneous second pointer balances the group back to rest.
      final gNext = await t.startGesture(buttonRect(t, 'Next').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 240));
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.5));
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.5));

      // Releasing Previous while still holding Next expands Next.
      await gPrev.cancel();
      await t.pump();
      await t.pump(const Duration(milliseconds: 180));
      expect(buttonRect(t, 'Next').width, closeTo(78.5, 0.3));
      expect(buttonRect(t, 'Previous').width, closeTo(58.5, 0.3));

      await gNext.up();
      await t.pumpAndSettle();
      expect(previousCalls, 0);
      expect(nextCalls, 1);
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));
    });
  });

  group('TransportGroup cancellation', () {
    testWidgets('pointer cancel settles without firing callback', (t) async {
      var calls = 0;
      await t.pumpWidget(harness(previous: () => calls++, next: () {}));

      final gesture = await t.startGesture(buttonRect(t, 'Previous').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(buttonRect(t, 'Previous').width, closeTo(78.5, 0.25));

      await gesture.cancel();
      await t.pumpAndSettle();
      expect(calls, 0);
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));
      expect(resolvedRadius(t, 'Previous').topRight.x, closeTo(8.0, 0.01));
    });

    testWidgets('dragging past touch slop cancels press and allows later tap', (t) async {
      var calls = 0;
      await t.pumpWidget(harness(previous: () {}, next: () => calls++));

      final gesture = await t.startGesture(buttonRect(t, 'Next').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(buttonRect(t, 'Next').width, greaterThan(75.0));

      // Move 22 px (> kTouchSlop = 18) while still vertically inside the 54 px button.
      await gesture.moveBy(const Offset(0, -22));
      await t.pump();
      await t.pumpAndSettle();
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));

      await gesture.up();
      await t.pumpAndSettle();
      expect(calls, 0);

      await t.tap(find.byTooltip('Next'));
      await t.pumpAndSettle();
      expect(calls, 1);
    });

    testWidgets('keeps press feedback when drifting across seam within touch slop', (t) async {
      var previousCalls = 0;
      var nextCalls = 0;
      await t.pumpWidget(harness(previous: () => previousCalls++, next: () => nextCalls++));

      final prevRect = buttonRect(t, 'Previous');
      final prevGesture = await t.startGesture(Offset(prevRect.right - 1, prevRect.center.dy));
      // Drift 6 px across the 4 px seam immediately (exits Previous bounds,
      // stays well within kTouchSlop so native Material still accepts tap).
      await prevGesture.moveBy(const Offset(6, 0));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(buttonRect(t, 'Previous').width, greaterThan(71.0));
      expect(buttonRect(t, 'Next').width, lessThan(66.0));

      await prevGesture.up();
      await t.pumpAndSettle();
      expect(previousCalls, 1);
      expect(nextCalls, 0);
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));

      // Mirror on Next: 1 px from seam, drift 6 px left into gap/Previous.
      final nextRect = buttonRect(t, 'Next');
      final nextGesture = await t.startGesture(Offset(nextRect.left + 1, nextRect.center.dy));
      await nextGesture.moveBy(const Offset(-6, 0));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(buttonRect(t, 'Next').width, greaterThan(71.0));
      expect(buttonRect(t, 'Previous').width, lessThan(66.0));

      await nextGesture.up();
      await t.pumpAndSettle();
      expect(previousCalls, 1);
      expect(nextCalls, 1);
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));
    });

    testWidgets('aligns move cancellation with MediaQuery gestureSettings touchSlop', (t) async {
      var calls = 0;
      await t.pumpWidget(harness(previous: () => calls++, next: () {}, touchSlop: 8));

      final shrink = await t.startGesture(buttonRect(t, 'Previous').center);
      // Move 10 px immediately (before kPressTimeout): exceeds custom 8 px
      // slop while staying inside bounds and within default 18 px kTouchSlop.
      await shrink.moveBy(const Offset(0, -10));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
      await shrink.up();
      await t.pumpAndSettle();
      expect(calls, 0);

      await t.pumpWidget(harness(previous: () => calls++, next: () {}, touchSlop: 24));

      final expand = await t.startGesture(buttonRect(t, 'Previous').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(buttonRect(t, 'Previous').width, greaterThan(75.0));

      // 20 px exceeds default 18 px slop but stays within custom 24 px slop.
      await expand.moveBy(const Offset(0, -20));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(buttonRect(t, 'Previous').width, greaterThan(75.0));
      await expand.up();
      await t.pumpAndSettle();
      expect(calls, 1);
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
    });

    testWidgets('aligns mouse press feedback to primary button activation', (t) async {
      var calls = 0;
      await t.pumpWidget(harness(previous: () => calls++, next: () {}));
      final prevRect = buttonRect(t, 'Previous');

      // Non-primary and chorded mouse downs neither expand nor activate.
      for (final buttons in [
        kSecondaryMouseButton,
        kMiddleMouseButton,
        kPrimaryMouseButton | kSecondaryMouseButton,
      ]) {
        final g = await t.startGesture(
          prevRect.center,
          kind: PointerDeviceKind.mouse,
          buttons: buttons,
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 160));
        expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
        await g.up();
        await t.pumpAndSettle();
        expect(calls, 0);
      }

      // Primary mouse down near seam + 6 px drift keeps press and activates.
      final primary = await t.startGesture(
        Offset(prevRect.right - 1, prevRect.center.dy),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
      );
      await primary.moveBy(const Offset(6, 0));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(buttonRect(t, 'Previous').width, greaterThan(71.0));
      await primary.up();
      await t.pumpAndSettle();
      expect(calls, 1);
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));

      // Adding a secondary mouse button mid-press cancels like native Material.
      final pointer = TestPointer(10, PointerDeviceKind.mouse);
      await t.sendEventToBinding(pointer.down(prevRect.center, buttons: kPrimaryMouseButton));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(buttonRect(t, 'Previous').width, greaterThan(75.0));

      await t.sendEventToBinding(
        pointer.move(
          prevRect.center + const Offset(2, 0),
          buttons: kPrimaryMouseButton | kSecondaryMouseButton,
        ),
      );
      await t.pumpAndSettle();
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));

      await t.sendEventToBinding(pointer.up());
      await t.pumpAndSettle();
      expect(calls, 1);
    });
  });

  group('TransportGroup disabled states', () {
    testWidgets('disabled buttons do not expand or fire', (t) async {
      await t.pumpWidget(harness(previous: null, next: null));

      final g1 = await t.startGesture(buttonRect(t, 'Previous').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));
      await g1.up();
      await t.pumpAndSettle();
    });

    testWidgets('enabled sibling still expands when neighbor is disabled', (t) async {
      var nextCalls = 0;
      await t.pumpWidget(harness(previous: null, next: () => nextCalls++));

      final g = await t.startGesture(buttonRect(t, 'Next').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(buttonRect(t, 'Next').width, closeTo(78.5, 0.25));
      expect(buttonRect(t, 'Previous').width, closeTo(58.5, 0.25));

      await g.up();
      await t.pumpAndSettle();
      expect(nextCalls, 1);
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));
    });

    testWidgets('disabling a half mid-press settles cleanly without throwing', (t) async {
      var previousCalls = 0;
      await t.pumpWidget(harness(previous: () => previousCalls++, next: () {}));

      final g = await t.startGesture(buttonRect(t, 'Previous').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(buttonRect(t, 'Previous').width, closeTo(78.5, 0.25));

      // Disable Previous while the pointer is still down.
      await t.pumpWidget(harness(previous: null, next: () {}));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));

      await g.up();
      await t.pumpAndSettle();
      expect(previousCalls, 0);
    });
  });

  group('TransportGroup reduced motion', () {
    testWidgets('suppresses press expansion and spring while keeping taps', (t) async {
      var calls = 0;
      await t.pumpWidget(harness(previous: () => calls++, next: () {}, disableAnimations: true));

      final g = await t.startGesture(buttonRect(t, 'Previous').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));
      expect(resolvedRadius(t, 'Previous').topRight.x, closeTo(8.0, 0.01));

      await g.up();
      await t.pump();
      expect(calls, 1);
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
    });

    testWidgets('enabling reduced motion mid-press snaps safely to rest', (t) async {
      await t.pumpWidget(harness(previous: () {}, next: () {}));

      final g = await t.startGesture(buttonRect(t, 'Previous').center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 180));
      expect(buttonRect(t, 'Previous').width, greaterThan(75.0));

      await t.pumpWidget(harness(previous: () {}, next: () {}, disableAnimations: true));
      await t.pump();
      expect(t.takeException(), isNull);
      expect(buttonRect(t, 'Previous').width, closeTo(68.5, 0.01));
      expect(buttonRect(t, 'Next').width, closeTo(68.5, 0.01));

      await g.cancel();
      await t.pump();
    });
  });

  group('TransportGroup accessibility, localization, and text scale', () {
    testWidgets('exposes native button semantics and disabled state', (t) async {
      final semantics = t.ensureSemantics();
      try {
        await t.pumpWidget(
          harness(
            previous: () {},
            next: null,
            previousLabel: 'Précédent',
            nextLabel: 'Suivant',
            textScale: 2.0,
          ),
        );

        expect(t.getRect(find.byType(TransportGroup)).size, const Size(149, 62));

        final prevNode = t.getSemantics(find.byTooltip('Précédent'));
        expect(
          prevNode,
          matchesSemantics(
            tooltip: 'Précédent',
            isButton: true,
            isEnabled: true,
            hasEnabledState: true,
            isFocusable: true,
            hasTapAction: true,
            hasFocusAction: true,
          ),
        );

        final nextNode = t.getSemantics(find.byTooltip('Suivant'));
        expect(
          nextNode,
          matchesSemantics(
            tooltip: 'Suivant',
            isButton: true,
            isEnabled: false,
            hasEnabledState: true,
          ),
        );
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('supports keyboard focus and activation', (t) async {
      var previousCalls = 0;
      var nextCalls = 0;
      await t.pumpWidget(harness(previous: () => previousCalls++, next: () => nextCalls++));

      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(previousCalls, 1);

      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pumpAndSettle();
      expect(nextCalls, 1);
    });

    testWidgets('adapts directional geometry cleanly in RTL', (t) async {
      await t.pumpWidget(harness(previous: () {}, next: () {}, textDirection: TextDirection.rtl));

      final prevRect = buttonRect(t, 'Previous');
      final nextRect = buttonRect(t, 'Next');
      expect(prevRect.left, greaterThan(nextRect.right));

      final prevRadius = resolvedRadius(t, 'Previous', textDirection: TextDirection.rtl);
      expect(prevRadius.topRight.x, closeTo(27.0, 0.01));
      expect(prevRadius.topLeft.x, closeTo(8.0, 0.01));

      final g = await t.startGesture(prevRect.center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(buttonRect(t, 'Previous').width, closeTo(78.5, 0.25));
      expect(buttonRect(t, 'Next').width, closeTo(58.5, 0.25));
      await g.cancel();
      await t.pumpAndSettle();
    });
  });
}
