import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/home/banner_progress.dart';
import 'package:vehicoule/ui/edge_tuck.dart';

void main() {
  testWidgets('a feed shares one subscription and detaches the previous controller', (
    tester,
  ) async {
    final first = _Controller();
    final second = _Controller();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    var builds = 0;
    final offsets = <double>[];
    final slivers = [
      for (var i = 0; i < 4; i++)
        SliverToBoxAdapter(
          child: Builder(
            builder: (context) {
              builds++;
              final feed = FeedScope.of(context);
              expect(feed.contentWidth, feed.width - 2 * feed.gutter);
              return const EdgeActions(kind: EdgeKind.card, child: SizedBox(height: 300));
            },
          ),
        ),
    ];
    Widget mount(ScrollController controller) => Directionality(
      textDirection: TextDirection.ltr,
      child: Feed(scroll: controller, header: 80, onOffset: offsets.add, slivers: slivers),
    );

    await tester.pumpWidget(mount(first));
    await tester.pumpAndSettle();
    expect(first.subscriptions, 1);
    final initial = builds;
    first.jumpTo(30);
    await tester.pumpAndSettle();
    expect(builds, initial);
    expect(offsets.last, 30);

    await tester.pumpWidget(mount(second));
    await tester.pumpAndSettle();
    expect(first.subscriptions, 0);
    expect(second.subscriptions, 1);
    expect(offsets.last, second.offset);
    second.jumpTo(80);
    await tester.pump();
    expect(offsets.last, 80);
    await tester.pumpWidget(const SizedBox());
    expect(second.subscriptions, 0);
  });

  testWidgets('banner curves share the chrome fade and exact action threshold', (tester) async {
    final home = AnimationController(vsync: tester, value: 1);
    final banner = BannerProgress(home, featured: true);
    addTearDown(home.dispose);
    addTearDown(banner.dispose);
    banner.resize(200);
    banner.update(38);
    expect(banner.copy.value, .5);
    banner.update(120);
    expect(banner.artwork.value, closeTo(56 / 96, 1e-10));
    expect(banner.action.value, closeTo(16 / 42 * 56 / 96, 1e-10));
    home.value = .5;
    expect(banner.solid.value, closeTo(1 - .5 * 56 / 96, 1e-10));
    banner.update(135);
    expect(banner.actionable.value, isTrue);
    expect(banner.actionFade.value, greaterThan(0));
    banner.update(135.1);
    expect(banner.actionable.value, isFalse);
    expect(banner.actionFade.value, 0);
    await tester.pump();
  });
}

class _Controller extends ScrollController {
  int subscriptions = 0;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    subscriptions++;
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    subscriptions--;
  }
}
