import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/player_sheet.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/shell.dart';
import 'package:vehicoule/theme.dart';

Position sample(int ms) => Position(positionMs: ms, durationMs: 45000, advancing: true);

Future<void> pumpPlayer(
  WidgetTester tester, {
  required ValueNotifier<Position?> progress,
  String title = 'Night Train',
  String artist = 'The Quartet',
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
  bool playing = false,
  bool settle = true,
  bool liked = false,
  VoidCallback? onToggle,
  VoidCallback? onLike,
  double textScale = 1,
}) async {
  final track = Track(id: 'night-train', title: title, artist: artist, liked: liked);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('fr')],
      locale: locale,
      theme: playerTheme(brightness),
      builder: (context, child) => MediaQuery.withClampedTextScaling(
        minScaleFactor: textScale,
        maxScaleFactor: textScale,
        child: child!,
      ),
      home: PlayerSheet(
        tracks: [track],
        current: track,
        playing: playing,
        play: (_) => null,
        favorite: (_) => null,
        progress: progress,
        onToggle: onToggle,
        onLike: onLike,
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

Future<void> pumpButton(
  WidgetTester tester, {
  required ValueNotifier<Position?> progress,
  required ValueNotifier<double> clock,
  bool playing = false,
  double transfer = 0,
  double diameter = 68,
}) => tester.pumpWidget(
  MaterialApp(
    debugShowCheckedModeBanner: false,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('en')],
    theme: playerTheme(Brightness.light),
    home: Scaffold(
      body: Center(
        child: PlayButton(
          playing: playing,
          clock: clock,
          diameter: diameter,
          transfer: transfer,
          progress: progress,
          onPressed: () {},
        ),
      ),
    ),
  ),
);

({Path path, double stroke, Size size}) paintedOutline(WidgetTester tester, Finder track) {
  final size = tester.getSize(track);
  final canvas = TestRecordingCanvas();
  tester.widget<CustomPaint>(track).painter!.paint(canvas, size);
  final draw = canvas.invocations.single;
  expect(draw.invocation.memberName, #drawPath);
  return (
    path: draw.invocation.positionalArguments[0] as Path,
    stroke: (draw.invocation.positionalArguments[1] as Paint).strokeWidth,
    size: size,
  );
}

({ValueNotifier<Position?> progress, ValueNotifier<double> clock}) _buttonNotifiers() {
  final progress = ValueNotifier<Position?>(sample(0));
  final clock = ValueNotifier<double>(0);
  addTearDown(progress.dispose);
  addTearDown(clock.dispose);
  return (progress: progress, clock: clock);
}

Rect _centerlineRect(Size size, double stroke) =>
    Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);

double _expectedOutlineLength(Size size, double stroke, double radius) =>
    (Path()..addRRect(
          RRect.fromRectAndRadius(_centerlineRect(size, stroke), Radius.circular(radius)),
        ))
        .computeMetrics()
        .first
        .length;

double _roundedRectDistance(Offset point, Rect rect, double radius) {
  final qx = (point.dx - rect.center.dx).abs() - (rect.width / 2 - radius);
  final qy = (point.dy - rect.center.dy).abs() - (rect.height / 2 - radius);
  final dx = math.max(qx, 0.0);
  final dy = math.max(qy, 0.0);
  final outside = math.sqrt(dx * dx + dy * dy);
  final inside = math.min(math.max(qx, qy), 0.0);
  return outside + inside - radius;
}

bool _outsideHome(Element element) => element.findAncestorWidgetOfExactType<CompactShell>() == null;

Finder _trackCanvasFinder() => find.descendant(
  of: find.descendant(of: find.byType(PlayButton), matching: find.byType(Opacity)),
  matching: find.byType(CustomPaint),
);

Finder _iconButtonFinder() =>
    find.descendant(of: find.byType(PlayButton), matching: find.byType(IconButton));

Finder button(String tooltip) => find.byElementPredicate(
  (element) =>
      _outsideHome(element) &&
      element.widget is IconButton &&
      (element.widget as IconButton).tooltip == tooltip,
  description: 'live player IconButton with tooltip "$tooltip"',
);

Finder sheetText(String data) => find.byElementPredicate(
  (element) =>
      _outsideHome(element) && element.widget is Text && (element.widget as Text).data == data,
  description: 'live player Text "$data"',
);

void main() {
  late ValueNotifier<Position?> progress;

  setUp(() {
    progress = ValueNotifier(sample(11250));
    addTearDown(progress.dispose);
  });

  for (final (language, play, add, remove, collapse, previous, next) in [
    ('en', 'Play', 'Add to favorites', 'Remove from favorites', 'Collapse', 'Previous', 'Next'),
    ('fr', 'Lire', 'Ajouter aux favoris', 'Retirer des favoris', 'Réduire', 'Précédent', 'Suivant'),
  ]) {
    testWidgets('localized actions follow playback and favorite state ($language)', (tester) async {
      final actions = <String>[];
      Future<void> showPlayer({bool playing = false, bool liked = false}) => pumpPlayer(
        tester,
        progress: progress,
        locale: Locale(language),
        playing: playing,
        liked: liked,
        onToggle: () => actions.add('toggle'),
        onLike: () => actions.add('like'),
      );

      await showPlayer();
      expect(sheetText('Night Train'), findsOneWidget);
      expect(sheetText('The Quartet'), findsOneWidget);
      await tester.tap(button(play));
      expect(actions, ['toggle']);

      await showPlayer(playing: true);
      await tester.tap(button(add));
      expect(actions, ['toggle', 'like']);

      await showPlayer(playing: true, liked: true);
      await tester.tap(button('Pause'));
      await tester.tap(button(remove));
      expect(actions, ['toggle', 'like', 'toggle', 'like']);

      // Expand the real sheet and use its live controls.
      await tester.tapAt(tester.getCenter(sheetText('Night Train')));
      await tester.pumpAndSettle();
      expect(find.byTooltip(collapse).hitTestable(), findsOneWidget);
      expect(find.byTooltip(previous).hitTestable(), findsOneWidget);
      expect(find.byTooltip(next).hitTestable(), findsOneWidget);
      expect(find.byType(Slider).hitTestable(), findsOneWidget);
      await tester.tap(button('Pause'));
      await tester.tap(button(remove));
      expect(actions, ['toggle', 'like', 'toggle', 'like', 'toggle', 'like']);
      await tester.tap(find.byTooltip(collapse));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNothing);
      expect(find.byTooltip(collapse).hitTestable(), findsNothing);
      expect(button('Pause').hitTestable(), findsOneWidget);
      expect(button(remove).hitTestable(), findsOneWidget);
    });
  }

  testWidgets('disconnecting during a press cancels the action', (tester) async {
    var count = 0;
    await pumpPlayer(tester, progress: progress, onToggle: () => count++);
    final press = await tester.startGesture(tester.getCenter(button('Play')));
    await tester.pump(const Duration(milliseconds: 140));
    await pumpPlayer(tester, progress: progress);
    await press.up();
    await tester.pumpAndSettle();
    expect(count, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each null callback disables only its own button', (tester) async {
    await pumpPlayer(tester, progress: progress, onLike: () {});
    expect(tester.widget<IconButton>(button('Play')).onPressed, isNull);
    expect(tester.widget<IconButton>(button('Add to favorites')).onPressed, isNotNull);

    await pumpPlayer(tester, progress: progress, onToggle: () {});
    expect(tester.widget<IconButton>(button('Play')).onPressed, isNotNull);
    expect(tester.widget<IconButton>(button('Add to favorites')).onPressed, isNull);
  });

  final ringSemantics = find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.label == 'Playback progress',
  );

  testWidgets('progress follows the notifier without repumping the app', (tester) async {
    await pumpPlayer(tester, progress: progress);
    expect(tester.widget<Semantics>(ringSemantics).properties.value, '25%');
    progress.value = sample(33750);
    await tester.pump();
    expect(tester.widget<Semantics>(ringSemantics).properties.value, '75%');
  });

  testWidgets(
    'the painted ring advances between samples through duplicate reports and stops on timeout',
    (tester) async {
      await pumpPlayer(tester, progress: progress, playing: true, onToggle: () {});
      double paintedLength([double size = 68]) {
        final canvas = TestRecordingCanvas();
        final ring = find.descendant(of: ringSemantics, matching: find.byType(CustomPaint));
        tester.widget<CustomPaint>(ring).painter!.paint(canvas, Size.square(size));
        final path = canvas.invocations.last.invocation.positionalArguments.first as Path;
        return path.computeMetrics().first.length;
      }

      var previous = paintedLength();
      expect(paintedLength(88), greaterThan(previous));
      expect(paintedLength(), closeTo(previous, .001));
      progress.value = sample(11500);
      await tester.pump();
      previous = paintedLength();
      // Two 250 ms clocks go out of phase. A repeated report does not
      // notify the listener, then the next report covers two intervals.
      for (final ms in [11500, 11500, 12000, 12250]) {
        progress.value = sample(ms);
        for (var frame = 0; frame < 31; frame++) {
          await tester.pump(const Duration(microseconds: 8333));
          final current = paintedLength();
          expect(current - previous, inInclusiveRange(.025, .055));
          previous = current;
        }
      }
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.transientCallbackCount, 0);
      final stopped = paintedLength();
      await tester.pump(const Duration(seconds: 1));
      expect(paintedLength(), stopped);
      progress.value = sample(2000);
      await tester.pump();
      expect(paintedLength(), lessThan(previous / 2));
      progress.value = sample(36000);
      await tester.pump();
      expect(paintedLength(), greaterThan(previous * 2));
      progress.value = null;
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets('intermediate transfer keeps the ring on the live button centerline', (tester) async {
    final (:progress, :clock) = _buttonNotifiers();

    for (final (playing, transfer, diameter) in [
      (false, .25, 68.0),
      (false, .5, 68.0),
      (false, .5, 98.0),
      (false, .75, 68.0),
      (true, .5, 68.0),
    ]) {
      await pumpButton(
        tester,
        progress: progress,
        clock: clock,
        playing: playing,
        transfer: transfer,
        diameter: diameter,
      );
      await tester.pumpAndSettle();

      final track = _trackCanvasFinder();
      final button = _iconButtonFinder();
      final outline = paintedOutline(tester, track);
      final buttonRect = tester.getRect(button).shift(-tester.getRect(track).topLeft);
      final shape =
          tester.widget<IconButton>(button).style!.shape!.resolve({})! as RoundedRectangleBorder;
      final buttonRadius = (shape.borderRadius as BorderRadius).topLeft.x;
      final gutter = (outline.size.width - buttonRect.width) / 2;
      final centerline = buttonRadius + gutter - outline.stroke / 2;
      final centerlineRect = _centerlineRect(outline.size, outline.stroke);
      final metric = outline.path.computeMetrics().first;
      final reason = 'playing=$playing transfer=$transfer diameter=$diameter';

      final origin = metric.getTangentForOffset(0)!.position;
      expect(
        (origin - centerlineRect.topCenter).distance,
        lessThan(.01),
        reason: 'metric origin $reason',
      );

      expect(
        metric.length,
        closeTo(_expectedOutlineLength(outline.size, outline.stroke, centerline), .05),
        reason: 'outline length $reason',
      );

      var maxDeviation = 0.0;
      for (var i = 0; i < 64; i++) {
        final point = metric.getTangentForOffset(metric.length * i / 64)!.position;
        maxDeviation = math.max(
          maxDeviation,
          _roundedRectDistance(point, centerlineRect, centerline).abs(),
        );
      }
      expect(maxDeviation, lessThan(.05), reason: 'centerline deviation $reason');
    }
  });

  testWidgets('transfer changes invalidate the cached track outline', (tester) async {
    final (:progress, :clock) = _buttonNotifiers();
    final track = _trackCanvasFinder();

    await pumpButton(tester, progress: progress, clock: clock, diameter: 68, transfer: 0);
    await tester.pumpAndSettle();
    final atRest = tester.widget<CustomPaint>(track).painter!;

    // Same button size and radius, different gutter across the transfer.
    await pumpButton(tester, progress: progress, clock: clock, diameter: 67, transfer: .5);
    await tester.pumpAndSettle();
    final transferred = tester.widget<CustomPaint>(track).painter!;
    expect(transferred.shouldRepaint(atRest), isTrue);

    final outline = paintedOutline(tester, track);
    final metric = outline.path.computeMetrics().first;
    final center = outline.size.center(Offset.zero);
    final expectedRadius = 67 / 2 - outline.stroke / 2;
    expect(
      metric.length,
      closeTo(_expectedOutlineLength(outline.size, outline.stroke, expectedRadius), .05),
    );
    for (var i = 0; i < 32; i++) {
      final point = metric.getTangentForOffset(metric.length * i / 32)!.position;
      expect((point - center).distance, closeTo(expectedRadius, .05));
    }
  });

  testWidgets('buffering and missing duration stop the clock even while pause is shown', (
    tester,
  ) async {
    await pumpPlayer(tester, progress: progress, playing: true, onToggle: () {});
    for (final stopped in [sample(12000)..advancing = false, sample(12000)..durationMs = 0]) {
      progress.value = sample(11750);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      progress.value = stopped;
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
    }
  });

  testWidgets('pause and reduced motion leave no ticker between position reports', (tester) async {
    await pumpPlayer(tester, progress: progress, onToggle: () {});
    progress.value = sample(11700);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    await pumpPlayer(tester, progress: progress, playing: true, onToggle: () {});
    progress.value = sample(12150);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('press and cancellation scale without admitting a command', (tester) async {
    var taps = 0;
    await pumpPlayer(tester, progress: progress, onToggle: () => taps++);
    double radius(String label) {
      final style = tester.widget<IconButton>(button(label)).style!;
      final shape = style.shape!.resolve({}) as RoundedRectangleBorder;
      return (shape.borderRadius as BorderRadius).topLeft.x;
    }

    double scale() {
      final live = tester.getRect(button('Play'));
      return live.width / (68 - 2 * 6);
    }

    expect(radius('Play'), 28);
    expect(scale(), closeTo(1, .001));
    final press = await tester.startGesture(tester.getCenter(button('Play')));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 120));
    expect(scale(), closeTo(.93, .004));
    await press.cancel();
    await tester.pumpAndSettle();
    expect(radius('Play'), 28);
    expect(scale(), closeTo(1, .001));
    expect(taps, 0);
    await pumpPlayer(tester, progress: progress, playing: true, onToggle: () => taps++);
    expect(radius('Pause'), 16);
  });

  for (final brightness in Brightness.values) {
    testWidgets('the morph keeps contrasting ink on every frame ($brightness)', (tester) async {
      await pumpPlayer(tester, progress: progress, brightness: brightness, onToggle: () {});
      final theme = playerTheme(brightness);
      await pumpPlayer(
        tester,
        progress: progress,
        brightness: brightness,
        playing: true,
        onToggle: () {},
        settle: false,
      );
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        final icon = find.descendant(
          of: find.byType(PlayButton),
          matching: find.byType(AnimatedIcon),
        );
        final ink =
            tester.widget<AnimatedIcon>(icon).color ?? IconTheme.of(tester.element(icon)).color;
        expect(ink?.toARGB32(), theme.colorScheme.onPrimary.toARGB32());
      }
    });

    testWidgets('long metadata leaves controls usable at 320 dp and 200% ($brightness)', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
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
      expect(sheetText(title), findsOneWidget);
      expect(sheetText(artist), findsOneWidget);
      expect(button('Lire').hitTestable(), findsOneWidget);
      expect(button('Ajouter aux favoris').hitTestable(), findsOneWidget);
    });
  }
}
