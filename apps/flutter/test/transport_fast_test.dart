import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/transport.dart';

void main() {
  testWidgets('quick down and up returns to rest and taps once', (t) async {
    var previousCalls = 0;
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: playerTheme(Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 890)),
          child: Scaffold(
            body: Center(
              child: TransportGroup(
                previous: () => previousCalls++,
                next: () {},
                previousLabel: 'Previous',
                nextLabel: 'Next',
              ),
            ),
          ),
        ),
      ),
    );

    Rect buttonRect(String tooltip) => t.getRect(find.byTooltip(tooltip));
    final restPrevious = buttonRect('Previous').width;
    final restNext = buttonRect('Next').width;
    expect(restPrevious, closeTo(68.5, 0.01));
    expect(restNext, closeTo(68.5, 0.01));

    // Release before the first nonzero spring frame.
    final gesture = await t.startGesture(buttonRect('Previous').center);
    await gesture.up();
    expect(previousCalls, 1);

    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(buttonRect('Previous').width, closeTo(restPrevious, 0.01));
    expect(buttonRect('Next').width, closeTo(restNext, 0.01));
    expect(previousCalls, 1);
  });
}
