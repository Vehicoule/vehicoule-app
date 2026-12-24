import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/category_accent.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

ExploreCategory _category(
  String id,
  String title, {
  ExploreCategoryKind kind = ExploreCategoryKind.mood,
  int? colorArgb,
  ExploreMoodIcon? moodIcon,
}) => ExploreCategory(
  id: id,
  kind: kind,
  labelKey: title,
  title: title,
  moodIcon: moodIcon,
  tracks: const [],
  highlights: const [],
  albums: const [],
  artists: const [],
  relatedCategoryIds: const [],
  colorArgb: colorArgb,
);

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('exploreAccentColor', () {
    test('converts ARGB int to Color', () {
      final color = exploreAccentColor(4278190286); // 0xFF448AFF
      expect(color, isNotNull);
      expect(color!.toARGB32(), 4278190286);
      expect((color.a * 255.0).round(), 255);
    });

    test('returns null for null colorArgb', () {
      expect(exploreAccentColor(null), isNull);
    });

    test('preserves alpha channel', () {
      final color = exploreAccentColor(0x80FF0000); // semi-transparent red
      expect(color, isNotNull);
      expect((color!.a * 255.0).round(), 0x80);
    });
  });

  group('exploreAccentForeground', () {
    test('returns dark foreground for light backgrounds', () {
      final fg = exploreAccentForeground(const Color(0xFFFFFFFF)); // white
      expect(fg.computeLuminance(), lessThan(0.5));
    });

    test('returns light foreground for dark backgrounds', () {
      final fg = exploreAccentForeground(const Color(0xFF000000)); // black
      expect(fg.computeLuminance(), greaterThan(0.5));
    });

    test('returns dark foreground for mid-light backgrounds', () {
      final fg = exploreAccentForeground(const Color(0xFFCCCCCC));
      expect(fg.toARGB32(), 0xFF1A1A1A);
    });

    test('returns light foreground for mid-dark backgrounds', () {
      final fg = exploreAccentForeground(const Color(0xFF333333));
      expect(fg.toARGB32(), 0xFFFFFFFF);
    });
  });

  group('exploreHasAnyAccent', () {
    test('returns true when any category has colorArgb', () {
      final categories = [
        _category('a', 'A'),
        _category('b', 'B', colorArgb: 4278190286),
        _category('c', 'C'),
      ];
      expect(exploreHasAnyAccent(categories), isTrue);
    });

    test('returns false when no category has colorArgb', () {
      final categories = [_category('a', 'A'), _category('b', 'B')];
      expect(exploreHasAnyAccent(categories), isFalse);
    });

    test('returns false for empty list', () {
      expect(exploreHasAnyAccent(const []), isFalse);
    });
  });

  group('ExploreAccentCategoryTile', () {
    Future<void> pumpTile(
      WidgetTester tester,
      ExploreCategory category, {
      ExploreAccentTileVariant variant = ExploreAccentTileVariant.tile,
      Brightness brightness = Brightness.light,
    }) async {
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: playerTheme(brightness),
          locale: const Locale('en'),
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: DefaultAssetBundle(
            bundle: ArtworkBundle(),
            child: Scaffold(
              body: Center(
                child: ExploreAccentCategoryTile(
                  category: category,
                  title: category.title!,
                  onTap: () {},
                  pressIdentity: ('test', category.id),
                  variant: variant,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('renders accent background when colorArgb is set', (tester) async {
      const argb = 4278190286; // 0xFF448AFF (light blue)
      final category = _category('chill', 'Chill', colorArgb: argb);
      await pumpTile(tester, category);

      final tile = find.byType(ExploreAccentCategoryTile);
      final material = find.descendant(of: tile, matching: find.byType(Material)).first;
      expect(tester.widget<Material>(material).color, Color(argb));
    });

    testWidgets('falls back to theme surface when colorArgb is null', (tester) async {
      final category = _category('chill', 'Chill');
      await pumpTile(tester, category);

      final tile = find.byType(ExploreAccentCategoryTile);
      final material = find.descendant(of: tile, matching: find.byType(Material)).first;
      final colors = playerTheme(Brightness.light).colorScheme;
      expect(tester.widget<Material>(material).color, colors.surfaceContainerHigh);
    });

    testWidgets('renders readable foreground on accent background', (tester) async {
      // Dark background → light foreground
      const darkArgb = 0xFF1A1A2E;
      final darkCategory = _category('dark', 'Dark', colorArgb: darkArgb);
      await pumpTile(tester, darkCategory);

      final tile = find.byType(ExploreAccentCategoryTile);
      final text = find.descendant(of: tile, matching: find.byType(Text)).first;
      expect(
        tester.widget<Text>(text).style?.color?.computeLuminance(),
        greaterThan(0.5),
      );
    });

    testWidgets('renders dark foreground on light accent background', (tester) async {
      // Light background → dark foreground
      const lightArgb = 0xFFE8E8E8;
      final lightCategory = _category('light', 'Light', colorArgb: lightArgb);
      await pumpTile(tester, lightCategory);

      final tile = find.byType(ExploreAccentCategoryTile);
      final text = find.descendant(of: tile, matching: find.byType(Text)).first;
      expect(
        tester.widget<Text>(text).style?.color?.computeLuminance(),
        lessThan(0.5),
      );
    });

    testWidgets('chip variant renders icon + label', (tester) async {
      final category = _category(
        'focus',
        'Focus',
        colorArgb: 4278190286,
        moodIcon: ExploreMoodIcon.focus,
      );
      await pumpTile(tester, category, variant: ExploreAccentTileVariant.chip);

      expect(find.byType(Icon), findsOneWidget);
      expect(find.text('Focus'), findsOneWidget);
    });

    testWidgets('icon variant renders icon badge + label', (tester) async {
      final category = _category(
        'chill',
        'Chill',
        colorArgb: 4278190286,
        moodIcon: ExploreMoodIcon.chill,
      );
      await pumpTile(tester, category, variant: ExploreAccentTileVariant.icon);

      expect(find.byType(Icon), findsOneWidget);
      expect(find.text('Chill'), findsOneWidget);
    });

    testWidgets('tile variant renders thumbnail + label', (tester) async {
      final category = _category('pop', 'Pop', kind: ExploreCategoryKind.genre, colorArgb: 4278190286);
      await pumpTile(tester, category, variant: ExploreAccentTileVariant.tile);

      expect(find.text('Pop'), findsOneWidget);
    });

    testWidgets('tile is tappable', (tester) async {
      var tapped = false;
      final category = _category('chill', 'Chill', colorArgb: 4278190286);

      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: playerTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: DefaultAssetBundle(
            bundle: ArtworkBundle(),
            child: Scaffold(
              body: Center(
                child: ExploreAccentCategoryTile(
                  category: category,
                  title: 'Chill',
                  onTap: () => tapped = true,
                  pressIdentity: ('test', 'chill'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(ExploreAccentCategoryTile));
      await tester.pumpAndSettle();
      expect(tapped, isTrue);
    });

    testWidgets('renders cleanly in dark mode', (tester) async {
      final category = _category('chill', 'Chill', colorArgb: 4278190286);
      await pumpTile(tester, category, brightness: Brightness.dark);
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders cleanly in French', (tester) async {
      final category = _category('chill', 'Détente', colorArgb: 4278190286);
      await tester.binding.setSurfaceSize(const Size(412, 890));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await loadPlayerFonts(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: playerTheme(Brightness.light),
          locale: const Locale('fr'),
          supportedLocales: const [Locale('fr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: DefaultAssetBundle(
            bundle: ArtworkBundle(),
            child: Scaffold(
              body: Center(
                child: ExploreAccentCategoryTile(
                  category: category,
                  title: 'Détente',
                  onTap: () {},
                  pressIdentity: ('test', 'chill'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Détente'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
