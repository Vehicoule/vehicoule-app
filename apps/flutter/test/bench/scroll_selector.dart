import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/explore_hub.dart';
import 'package:vehicoule/home/music_home.dart';

const _icons = [Icons.music_note_rounded, Icons.smart_display_rounded, Icons.auto_stories_rounded];
const selectorLegs = [(0, 2), (2, 1), (1, 0), (0, 1), (1, 2), (2, 0)];

const _tabIcons = [
  (Icons.home_outlined, Icons.home_rounded),
  (Icons.explore_outlined, Icons.explore_rounded),
  (Icons.library_books_outlined, Icons.library_books_rounded),
];
const tabSwitchLegs = [(0, 1), (1, 0), (0, 1), (1, 0), (0, 1), (1, 0)];

/// Scope the profile probe to the vertical sliver feed, not to horizontal carousels or lyrics.
Finder musicHomeScroller() => find.descendant(
  of: find.byType(MusicHome),
  matching: find.byWidgetPredicate(
    (w) => w is CustomScrollView && w.scrollDirection == Axis.vertical,
  ),
);

/// Scope the Explore hub probe to its vertical sliver feed, not horizontal rails or carousels.
Finder exploreHubScroller() => find.descendant(
  of: find.byType(ExploreHub),
  matching: find.byWidgetPredicate(
    (w) => w is CustomScrollView && w.scrollDirection == Axis.vertical,
  ),
);

/// Locate the hero [WeightedCardCarousel]'s [Scrollable] on [ExploreHub].
Finder exploreDiscoverCarousel() => find.byKey(const ValueKey('explore-discover-carousel'));

int? selectedTab(WidgetTester tester) {
  final bar = find.byType(NavigationBar);
  if (bar.evaluate().length != 1) return null;
  return tester.widget<NavigationBar>(bar).selectedIndex;
}

/// Capture the live animation before the tap, outside the measured window.
Animation<double> tabIndicator(WidgetTester tester, int index) {
  final indicators = find.descendant(
    of: find.byType(NavigationBar),
    matching: find.byType(NavigationIndicator),
  );
  return tester.widget<NavigationIndicator>(indicators.at(index)).animation;
}

Finder tabDestination(int index) {
  final (idle, active) = _tabIcons[index];
  return find.descendant(
    of: find.byType(NavigationBar),
    matching: find.byWidgetPredicate((w) => w is Icon && (w.icon == idle || w.icon == active)),
  );
}

Future<void> tapTab(WidgetTester tester, int index) => tester.tap(tabDestination(index));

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
