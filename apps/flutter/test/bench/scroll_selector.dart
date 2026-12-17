import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/home.dart';

const _icons = [Icons.music_note_rounded, Icons.smart_display_rounded, Icons.auto_stories_rounded];
const selectorLegs = [(0, 2), (2, 1), (1, 0), (0, 1), (1, 2), (2, 0)];

/// Scope the profile probe to the sliver feed, not to an open lyrics pane.
Finder musicHomeScroller() =>
    find.descendant(of: find.byType(MusicHome), matching: find.byType(CustomScrollView));

Finder _button(int index) => find.widgetWithIcon(TextButton, _icons[index]);

int? selectedUniverse(WidgetTester tester) {
  final selected = <int>[];
  for (var index = 0; index < _icons.length; index++) {
    final ancestors = find.ancestor(
      of: _button(index),
      matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.selected != null),
    );
    final flags = tester.widgetList<Semantics>(ancestors);
    if (flags.length != 1) return null;
    if (flags.single.properties.selected == true) selected.add(index);
  }
  return selected.length == 1 ? selected.single : null;
}

Future<void> dragUniverse(WidgetTester tester, int from, int to, double hz) => tester.timedDrag(
  _button(from),
  Offset((to - from) * 48.0, 0),
  const Duration(milliseconds: 600),
  frequency: hz,
);
