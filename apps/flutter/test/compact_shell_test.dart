import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell.dart';
import 'package:vehicoule/theme.dart';

void main() {
  final tracks = List.generate(
    10,
    (i) => Track(id: 'id$i', title: 'Track $i', artist: 'Artist $i', liked: i == 2),
  );
  final actions = <String>[];
  Future<void> mount(
    WidgetTester tester, {
    double scale = 1,
    bool dark = false,
    int count = 10,
    bool ready = true,
  }) async {
    actions.clear();
    await tester.binding.setSurfaceSize(Size(scale > 1 ? 320 : 412, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(dark ? Brightness.dark : Brightness.light),
        locale: Locale(dark ? 'fr' : 'en'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: child!,
        ),
        home: CompactShell(
          tracks: tracks.take(count).toList(),
          current: tracks[count - 1],
          playing: true,
          play: (item) => ready ? () => actions.add(item.id) : null,
          favorite: (item) =>
              () => actions.add('like ${item.id}'),
          miniPlayer: const SizedBox(height: 78, child: Text('Transport')),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('banner scrolls away, transport stays fixed and each tab opens at its heading', (
    tester,
  ) async {
    await mount(tester);
    final transport = tester.getCenter(find.text('Transport'));
    await tester.tap(find.text('Listen'));
    await tester.tap(find.text('Track 1'));
    await tester.tap(find.bySemanticsLabel('Track 3, Artist 3'));
    expect(actions, ['id0', 'id1', 'id3']);
    await tester.drag(find.byType(ListView), const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(find.text('Listen').hitTestable(), findsNothing);
    expect(tester.getCenter(find.text('Transport')), transport);
    await tester.tap(find.byIcon(Icons.apps_rounded));
    await tester.pumpAndSettle();
    expect(find.text('All').hitTestable(), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Artist 1'));
    await tester.pumpAndSettle();
    expect(find.text('Track 0'), findsNothing);
    await tester.tap(find.byIcon(Icons.library_music_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Favorites'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.text('Track 2'), findsOneWidget);
    expect(tester.getCenter(find.text('Transport')), transport);
  });

  testWidgets('favorites filter stays in Library with a small catalog', (tester) async {
    await mount(tester, count: 3);
    await tester.tap(find.byIcon(Icons.library_music_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Favorites'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
    await tester.tap(find.byIcon(Icons.home_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNWidgets(3));
  });

  testWidgets('a disconnected selected cover exposes its state without an action', (tester) async {
    await mount(tester, count: 5, ready: false);
    final cover = tester.widget<Semantics>(
      find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Track 4, Artist 4'),
    );
    expect(cover.properties.selected, isTrue);
    expect(cover.properties.enabled, isFalse);
    expect(cover.properties.onTap, isNull);
  });

  testWidgets('search filters locally and Back returns to Home', (tester) async {
    await mount(tester);
    await tester.tap(find.byIcon(Icons.search_rounded));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'artist 8');
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.text('Track 8'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Listen'), findsOneWidget);
  });

  testWidgets('universe and appearance menus preserve the transport', (tester) async {
    await mount(tester);
    await tester.tap(find.text('Music'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Books'));
    await tester.pumpAndSettle();
    expect(find.text('No content yet'), findsOneWidget);
    expect(find.text('Track 1'), findsNothing);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Graphite'));
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(find.byType(Scaffold))).brightness, Brightness.dark);
    expect(find.text('Transport'), findsOneWidget);
    expect(actions, isEmpty);
  });

  for (final dark in [false, true]) {
    testWidgets('compact shell at 200% text and 320 dp, dark=$dark', (tester) async {
      await mount(tester, scale: 2, dark: dark);
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView), const Offset(0, -360));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(Icons.apps_rounded));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.binding.setSurfaceSize(const Size(460, 840));
      await tester.pumpAndSettle();
      await tester.binding.setSurfaceSize(const Size(320, 640));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
