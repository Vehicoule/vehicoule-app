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
          tracks: [Track(id: 'a', title: 'A', artist: 'Artist', liked: false)],
          current: null,
          playing: false,
          play: (_) => null,
          favorite: (_) => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(selectedUniverse(tester), 0);
    for (final (from, to) in selectorLegs) {
      expect(selectedUniverse(tester), from);
      await dragUniverse(tester, from, to, 120);
      await tester.pumpAndSettle();
      expect(selectedUniverse(tester), to);
      expect(find.byType(SingleChildScrollView), to == 0 ? findsOneWidget : findsNothing);
    }
    expect(selectedUniverse(tester), 0);
  });
}
