import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/shell/universe_selector.dart';
import 'package:vehicoule/theme.dart';

void main() {
  var selected = 0;
  final selections = <int>[];

  Future<void> mount(
    WidgetTester tester, {
    double? touchSlop,
    bool disableAnimations = false,
  }) async {
    selected = 0;
    selections.clear();
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: disableAnimations,
            gestureSettings: touchSlop == null
                ? MediaQuery.of(context).gestureSettings
                : DeviceGestureSettings(touchSlop: touchSlop),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (context, setState) => UniverseSelector(
                capsule: (child) => child,
                chrome: shellChromeColors(Theme.of(context).colorScheme),
                names: const ['Music', 'Video', 'Books'],
                extra: 0,
                selected: selected,
                onSelected: (i) {
                  selections.add(i);
                  setState(() => selected = i);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder slot(IconData icon) => find.widgetWithIcon(TextButton, icon);
  final indicator = find.byKey(const ValueKey('universe-indicator'));

  testWidgets('tap drift below the ambient touch slop still selects', (tester) async {
    await mount(tester, touchSlop: 24);
    final rest = tester.getCenter(indicator).dx;

    // 20 px of finger drift stays under the injected 24 px slop, so the gesture
    // must remain a tap on the Video slot instead of starting a drag.
    final finger = await tester.startGesture(tester.getCenter(slot(Icons.smart_display_rounded)));
    await tester.pump();
    await finger.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(tester.getCenter(indicator).dx, closeTo(rest, .01));
    await finger.up();
    await tester.pumpAndSettle();

    expect(selections, [1]);
    expect(selected, 1);
    expect(tester.getCenter(indicator).dx, closeTo(rest + 48, .01));
  });

  testWidgets('intentional drag beyond the ambient touch slop tracks and commits', (tester) async {
    await mount(tester, touchSlop: 24);
    final rest = tester.getCenter(indicator).dx;

    final finger = await tester.startGesture(tester.getCenter(slot(Icons.music_note_rounded)));
    await tester.pump();
    await finger.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(
      tester.getCenter(indicator).dx,
      closeTo(rest, .01),
      reason: 'drift below the slop must not start a drag',
    );

    // Crossing the 24 px slop starts the drag from the pointer-down position,
    // so the pill jumps to the full 60 px travel.
    await finger.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(tester.getCenter(indicator).dx, closeTo(rest + 60, .01));

    // Let the velocity estimate decay so the commit rounds the dragged position.
    await tester.pump(const Duration(milliseconds: 200));
    await finger.up();
    await tester.pumpAndSettle();

    expect(selections, [1]);
    expect(selected, 1);
    expect(tester.getCenter(indicator).dx, closeTo(rest + 48, .01));
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('tap drift below the default system slop selects without overrides', (tester) async {
    await mount(tester);
    final rest = tester.getCenter(indicator).dx;

    // No gestureSettings override: the selector must inherit the same system
    // slop as every other control in the app.
    final finger = await tester.startGesture(tester.getCenter(slot(Icons.smart_display_rounded)));
    await tester.pump();
    await finger.moveBy(const Offset(12, 0));
    await tester.pump();
    expect(tester.getCenter(indicator).dx, closeTo(rest, .01));
    await finger.up();
    await tester.pumpAndSettle();

    expect(selections, [1]);
    expect(selected, 1);
  });

  testWidgets('reduced motion keeps below-slop tap drift instant', (tester) async {
    await mount(tester, touchSlop: 24, disableAnimations: true);
    final rest = tester.getCenter(indicator).dx;

    final finger = await tester.startGesture(tester.getCenter(slot(Icons.smart_display_rounded)));
    await tester.pump();
    await finger.moveBy(const Offset(20, 0));
    await tester.pump();
    await finger.up();
    await tester.pump();

    expect(selections, [1]);
    expect(selected, 1);
    expect(
      tester.getCenter(indicator).dx,
      closeTo(rest + 48, .01),
      reason: 'reduced motion snaps the indicator instead of springing',
    );
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });
}
