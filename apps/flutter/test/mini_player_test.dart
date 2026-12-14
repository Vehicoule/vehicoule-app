import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/mini_player.dart';

Future<void> pumpPlayer(
  WidgetTester tester, {
  required ValueNotifier<double> progress,
  String title = 'Night Train',
  String artist = 'The Quartet',
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
  bool playing = false,
  bool liked = false,
  VoidCallback? onToggle,
  VoidCallback? onLike,
  double textScale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('fr')],
      locale: locale,
      theme: ThemeData(brightness: brightness),
      builder: (context, child) => MediaQuery.withClampedTextScaling(
        minScaleFactor: textScale,
        maxScaleFactor: textScale,
        child: child!,
      ),
      home: Scaffold(
        bottomNavigationBar: SafeArea(
          child: MiniPlayer(
            title: title,
            artist: artist,
            playing: playing,
            liked: liked,
            progress: progress,
            onToggle: onToggle,
            onLike: onLike,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder button(String tooltip) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == tooltip,
  description: 'IconButton with tooltip "$tooltip"',
);

void main() {
  late ValueNotifier<double> progress;

  setUp(() {
    progress = ValueNotifier(0.25);
    addTearDown(progress.dispose);
  });

  for (final (language, play, add, remove) in [
    ('en', 'Play', 'Add to favorites', 'Remove from favorites'),
    ('fr', 'Lire', 'Ajouter aux favoris', 'Retirer des favoris'),
  ]) {
    testWidgets(
      'localized actions follow playback and favorite state ($language)',
      (tester) async {
        final actions = <String>[];
        Future<void> showPlayer({bool playing = false, bool liked = false}) =>
            pumpPlayer(
              tester,
              progress: progress,
              locale: Locale(language),
              playing: playing,
              liked: liked,
              onToggle: () => actions.add('toggle'),
              onLike: () => actions.add('like'),
            );

        await showPlayer();
        expect(find.text('Night Train'), findsOneWidget);
        expect(find.text('The Quartet'), findsOneWidget);
        await tester.tap(button(play));
        expect(actions, ['toggle']);

        await showPlayer(playing: true);
        await tester.tap(button(add));
        expect(actions, ['toggle', 'like']);

        await showPlayer(playing: true, liked: true);
        await tester.tap(button('Pause'));
        await tester.tap(button(remove));
        expect(actions, ['toggle', 'like', 'toggle', 'like']);
      },
    );
  }

  testWidgets('each null callback disables only its own button', (
    tester,
  ) async {
    await pumpPlayer(tester, progress: progress, onLike: () {});
    expect(tester.widget<IconButton>(button('Play')).onPressed, isNull);
    expect(
      tester.widget<IconButton>(button('Add to favorites')).onPressed,
      isNotNull,
    );

    await pumpPlayer(tester, progress: progress, onToggle: () {});
    expect(tester.widget<IconButton>(button('Play')).onPressed, isNotNull);
    expect(
      tester.widget<IconButton>(button('Add to favorites')).onPressed,
      isNull,
    );
  });

  testWidgets('progress follows the notifier without repumping the app', (
    tester,
  ) async {
    await pumpPlayer(tester, progress: progress);
    double? value() => tester
        .widget<CircularProgressIndicator>(
          find.byType(CircularProgressIndicator),
        )
        .value;

    expect(value(), 0.25);
    progress.value = 0.75;
    await tester.pumpAndSettle();
    expect(value(), 0.75);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'long metadata leaves controls usable at 320 dp and 200% ($brightness)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        const title = 'Le dernier train de nuit vers la mer Méditerranée';
        const artist = 'Le grand orchestre symphonique de la côte Atlantique';
        await pumpPlayer(
          tester,
          progress: progress,
          title: title,
          artist: artist,
          locale: const Locale('fr'),
          brightness: brightness,
          textScale: 2,
          onToggle: () {},
          onLike: () {},
        );

        expect(tester.takeException(), isNull);
        expect(find.text(title), findsOneWidget);
        expect(find.text(artist), findsOneWidget);
        expect(button('Lire').hitTestable(), findsOneWidget);
        expect(button('Ajouter aux favoris').hitTestable(), findsOneWidget);
      },
    );
  }
}
