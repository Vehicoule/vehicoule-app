import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';

void main() {
  Future<void> mount(WidgetTester tester, {bool reducedMotion = false}) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
      disableAnimations: reducedMotion,
    );
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.binding.setSurfaceSize(const Size(412, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: const [Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: CompactShell(
          tracks: const [],
          current: null,
          playing: false,
          play: (_) => null,
          favorite: (_) => null,
          miniPlayer: const SizedBox(height: 78),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('keyboard activation preserves focus through rapid rekeys', (tester) async {
    await mount(tester);
    final focus = Focus.of(tester.element(_destinationIcon(Icons.explore_outlined)));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(_selectedIndex(tester), 1);
    expect(focus.hasPrimaryFocus, isTrue);
    expect(
      Focus.of(tester.element(_destinationIcon(Icons.explore_rounded))).hasPrimaryFocus,
      isTrue,
    );

    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      if (i.isEven) await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pump();
    expect(_selectedIndex(tester), 1);
    expect(focus.hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);

    await tester.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
  });

  testWidgets('system reduced motion snaps keyboard destination indicators', (tester) async {
    await mount(tester, reducedMotion: true);
    final focus = Focus.of(tester.element(_destinationIcon(Icons.library_books_outlined)));
    focus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 16));

    expect(_selectedIndex(tester), 2);
    expect(
      Focus.of(tester.element(_destinationIcon(Icons.library_books_rounded))).hasPrimaryFocus,
      isTrue,
    );
    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.animationDuration, Duration.zero);
    expect(_indicatorOpacity(tester, 0), 0);
    expect(_indicatorOpacity(tester, 2), 1);

    await tester.pumpAndSettle();
    expect(_indicatorOpacity(tester, 0), 0);
    expect(_indicatorOpacity(tester, 2), 1);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced motion rapid rekeys keep the newest destination focus', (tester) async {
    await mount(tester, reducedMotion: true);
    Focus.of(tester.element(_destinationIcon(Icons.library_books_outlined))).requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    final exploreFocus = Focus.of(tester.element(_destinationIcon(Icons.explore_outlined)));
    exploreFocus.requestFocus();
    FocusManager.instance.applyFocusChangesIfNeeded();
    expect(exploreFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 16));

    expect(_selectedIndex(tester), 1);
    expect(
      Focus.of(tester.element(_destinationIcon(Icons.explore_rounded))).hasPrimaryFocus,
      isTrue,
    );
    expect(_indicatorOpacity(tester, 1), 1);
    expect(_indicatorOpacity(tester, 2), 0);

    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    }
    await tester.pump(const Duration(milliseconds: 16));
    expect(_selectedIndex(tester), 1);
    expect(
      Focus.of(tester.element(_destinationIcon(Icons.explore_rounded))).hasPrimaryFocus,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  for (final reduced in [false, true]) {
    testWidgets('touch selection works without acquiring keyboard focus, reduced=$reduced', (
      tester,
    ) async {
      await mount(tester, reducedMotion: reduced);
      final initialFocus = FocusManager.instance.primaryFocus;

      await tester.tap(_destinationIcon(Icons.library_books_outlined));
      await tester.pumpAndSettle();
      expect(_selectedIndex(tester), 2);
      expect(_destinationIcon(Icons.library_books_rounded), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, same(initialFocus));

      await tester.tap(_destinationIcon(Icons.home_outlined));
      await tester.pumpAndSettle();
      expect(_selectedIndex(tester), 0);
      expect(_destinationIcon(Icons.home_rounded), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, same(initialFocus));
      expect(tester.takeException(), isNull);
    });
  }
}

Finder _destinationIcon(IconData icon) =>
    find.descendant(of: find.byType(NavigationBar), matching: find.byIcon(icon));

int _selectedIndex(WidgetTester tester) =>
    tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;

double _indicatorOpacity(WidgetTester tester, int index) {
  final indicator = find
      .descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationIndicator))
      .at(index);
  final fade = find.descendant(of: indicator, matching: find.byType(FadeTransition));
  expect(fade, findsOneWidget);
  return tester.widget<FadeTransition>(fade).opacity.value;
}
