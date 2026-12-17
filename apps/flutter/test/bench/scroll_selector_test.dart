import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell.dart';
import 'package:vehicoule/theme.dart';

import 'scroll_selector.dart';

void main() {
  testWidgets('the benchmark distinguishes Video from Books even though both hide the feed', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: CompactShell(
          tracks: [
            for (var index = 0; index < 10; index++)
              Track(id: 'track-$index', title: 'Track $index', artist: 'Artist', liked: false),
          ],
          current: null,
          playing: false,
          play: (_) => null,
          favorite: (_) => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(selectedUniverse(tester), 0);
    final homeScroller = musicHomeScroller();
    expect(homeScroller, findsOneWidget);
    final controller = tester.widget<CustomScrollView>(homeScroller).controller!;
    expect(controller.position.maxScrollExtent, greaterThan(0));
    await tester.drag(homeScroller, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    for (final (from, to) in selectorLegs) {
      expect(selectedUniverse(tester), from);
      await dragUniverse(tester, from, to, 120);
      await tester.pumpAndSettle();
      expect(selectedUniverse(tester), to);
      expect(homeScroller, to == 0 ? findsOneWidget : findsNothing);
      expect(controller.hasClients, isTrue);
      expect(controller.offset, closeTo(0, 1));
      if (to == 0) {
        expect(tester.widget<CustomScrollView>(homeScroller).controller, same(controller));
      }
    }
    expect(selectedUniverse(tester), 0);
  });
}
