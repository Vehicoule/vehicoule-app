import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/media_collection.dart';
import 'package:vehicoule/music/weighted_card_carousel.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';

import 'scroll_selector.dart';

CompactShell _fixtureShell() => CompactShell(
  tracks: [
    for (var index = 0; index < 10; index++)
      Track(id: 'track-$index', title: 'Track $index', artist: 'Artist', liked: false),
  ],
  current: null,
  playing: false,
  play: (_) => null,
  favorite: (_) => null,
);

void main() {
  testWidgets('the benchmark distinguishes Video from Books even though both hide the feed', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(theme: playerTheme(Brightness.light), home: _fixtureShell()),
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

  testWidgets('tab switch, explore scroll and discover carousel probes exercise ExploreHub', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(theme: playerTheme(Brightness.light), home: _fixtureShell()),
    );
    await tester.pumpAndSettle();

    final homeScroller = musicHomeScroller();
    final exploreScroller = exploreHubScroller();
    expect(selectedTab(tester), 0);
    expect(homeScroller, findsOneWidget);
    expect(exploreScroller, findsNothing);

    for (final (from, to) in tabSwitchLegs) {
      expect(selectedTab(tester), from);
      final incoming = tabIndicator(tester, to);
      final outgoing = tabIndicator(tester, from);
      await tapTab(tester, to);
      await tester.pump();
      await tester.pump(Durations.medium2 ~/ 2);
      expect(selectedTab(tester), to);
      expect(to == 1 ? exploreScroller : homeScroller, findsOneWidget);
      expect(incoming.value, inExclusiveRange(0, 1));
      expect(outgoing.value, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(incoming.isCompleted, isTrue);
      expect(outgoing.isDismissed, isTrue);
      expect(selectedTab(tester), to);
      expect(homeScroller, to == 0 ? findsOneWidget : findsNothing);
      expect(exploreScroller, to == 1 ? findsOneWidget : findsNothing);
    }

    await tapTab(tester, 1);
    await tester.pumpAndSettle();
    expect(selectedTab(tester), 1);
    expect(exploreScroller, findsOneWidget);
    expect(find.byType(WeightedCardCarousel), findsOneWidget);
    expect(find.byType(MediaChipRail), findsOneWidget);
    expect(find.byType(MediaShelf), findsOneWidget);

    final exploreController = tester.widget<CustomScrollView>(exploreScroller).controller!;
    expect(exploreController.position.maxScrollExtent, greaterThan(200));

    // Horizontal fling across WeightedCardCarousel at top of ExploreHub.
    final carousel = exploreDiscoverCarousel();
    expect(carousel, findsOneWidget);
    final carouselController = tester.widget<Scrollable>(carousel).controller!;
    expect(carouselController.position.maxScrollExtent, greaterThan(0));
    await tester.fling(carousel, const Offset(-180, 0), 2400);
    await tester.pumpAndSettle();
    expect(carouselController.offset, greaterThan(0));
    await tester.fling(carousel, const Offset(180, 0), 2400);
    await tester.pumpAndSettle();
    expect(carouselController.offset, closeTo(0, 1));

    // Vertical fling down and back up on ExploreHub, reaching lower sections.
    await tester.fling(exploreScroller, const Offset(0, -220), 4200);
    await tester.pumpAndSettle();
    expect(exploreController.offset, greaterThan(200));
    expect(find.byType(MediaColumns), findsOneWidget);
    expect(find.byType(MediaTiles), findsOneWidget);

    await tester.fling(exploreScroller, const Offset(0, 220), 4200);
    await tester.pumpAndSettle();
    expect(exploreController.offset, closeTo(0, 1));
  });
}
