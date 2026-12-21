import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/shell/compact_shell.dart';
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
  final (path, scale, pen) = _lastRingPath(canvas);
  return (path: path, stroke: pen.strokeWidth * scale, size: size);
}

// The painter caches a normalized outline and maps it into logical pixels.
(Path, double, Paint) _lastRingPath(TestRecordingCanvas canvas) {
  final transform = Matrix4.identity();
  var scale = 1.0;
  late Path path;
  late Paint paint;
  for (final call in canvas.invocations) {
    final args = call.invocation.positionalArguments;
    switch (call.invocation.memberName) {
      case #translate:
        transform.translateByDouble(args[0] as double, args[1] as double, 0, 1);
      case #scale:
        scale = args.first as double;
        transform.scaleByDouble(scale, scale, 1, 1);
      case #drawPath:
        path = (args.first as Path).transform(transform.storage);
        paint = args[1] as Paint;
    }
  }
  return (path, scale, paint);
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
    RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(radius))
        .getOuterPath(_centerlineRect(size, stroke))
        .computeMetrics()
        .first
        .length;

double _g2OutlineDeviation(Path actual, Size size, double stroke, double radius) {
  final expected = RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(radius))
      .getOuterPath(_centerlineRect(size, stroke))
      .computeMetrics()
      .first;
  final expectedPoints = [
    for (var i = 0; i < 128; i++) expected.getTangentForOffset(expected.length * i / 128)!.position,
  ];
  final metric = actual.computeMetrics().first;
  var maxDist = 0.0;
  for (var i = 0; i < 64; i++) {
    final p = metric.getTangentForOffset(metric.length * i / 64)!.position;
    var best = double.infinity;
    for (final q in expectedPoints) {
      final d = (p - q).distance;
      if (d < best) best = d;
    }
    maxDist = math.max(maxDist, best);
  }
  return maxDist;
}

bool _outsideHome(Element element) => element.findAncestorWidgetOfExactType<CompactShell>() == null;

Finder _trackCanvasFinder() => find.descendant(
  of: find.byType(PlayButton),
  matching: find.byKey(const ValueKey('play-progress-ring')),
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

  testWidgets('a fading progress ring batches ticks by visible pixel distance', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    final clock = ValueNotifier(.25);
    addTearDown(clock.dispose);
    await pumpButton(t, progress: progress, clock: clock, playing: true, transfer: .5);
    await t.pumpAndSettle();
    final boundary = t
        .element(_trackCanvasFinder())
        .findAncestorRenderObjectOfType<RenderRepaintBoundary>()!;
    boundary.debugResetMetrics();
    // About one physical pixel on a 68 dp ring, at half opacity.
    clock.value = .255;
    await t.pump();
    expect(boundary.debugAsymmetricPaintCount, 0);
    clock.value = .26;
    await t.pump();
    expect(boundary.debugAsymmetricPaintCount, 1);
    clock.value = .259;
    await t.pump();
    expect(boundary.debugAsymmetricPaintCount, 2);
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

  testWidgets('Pause becoming Play during a press cancels release and preserves icon morph', (
    tester,
  ) async {
    final actions = <String>[];
    double iconProgress() {
      final icon = find.descendant(
        of: find.byType(PlayButton),
        matching: find.byType(AnimatedIcon),
      );
      return tester.widget<AnimatedIcon>(icon).progress.value;
    }

    double buttonRadius(String label) {
      final style = tester.widget<IconButton>(button(label)).style!;
      final shape = style.shape!.resolve({}) as RoundedSuperellipseBorder;
      return (shape.borderRadius as BorderRadius).topLeft.x;
    }

    double scale(String label) => tester.getRect(button(label)).width / (68 - 2 * 6);

    await pumpPlayer(
      tester,
      progress: progress,
      playing: true,
      onToggle: () => actions.add('pause'),
    );
    expect(iconProgress(), closeTo(1.0, .001));
    expect(buttonRadius('Pause'), closeTo(16.0, .01));

    final press = await tester.startGesture(tester.getCenter(button('Pause')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    expect(scale('Pause'), lessThan(.96));

    // Playback pauses externally while the finger is still down.
    await pumpPlayer(
      tester,
      progress: progress,
      playing: false,
      onToggle: () => actions.add('play'),
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 80));
    // Both the play/pause icon morph and corner radius morph continue smoothly.
    expect(iconProgress(), greaterThan(.1));
    expect(iconProgress(), lessThan(.9));
    expect(buttonRadius('Play'), greaterThan(17.0));
    expect(buttonRadius('Play'), lessThan(27.0));

    await press.up();
    await tester.pumpAndSettle();
    expect(actions, isEmpty);
    expect(iconProgress(), closeTo(0.0, .001));
    expect(buttonRadius('Play'), closeTo(28.0, .01));
    expect(scale('Play'), closeTo(1.0, .001));
    expect(tester.takeException(), isNull);

    // A fresh tap on Play works normally after the canceled press.
    await tester.tap(button('Play'));
    await tester.pumpAndSettle();
    expect(actions, ['play']);
  });

  testWidgets('track, load, or action change during a press cancels stale shell commands', (
    tester,
  ) async {
    final events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    final commands = <PlaybackCommand>[];
    Player player({String id = 'a', int loadId = 1, bool playing = true, bool liked = false}) =>
        Player(
          track: Track(id: id, title: 'Track $id', artist: 'Artist', liked: liked),
          loadId: loadId,
          selected: true,
          seekable: true,
          playing: playing,
        );

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en')],
        theme: playerTheme(Brightness.light),
        home: PlaybackShell(
          events: events.stream,
          send: (command) async {
            commands.add(command);
            return null;
          },
        ),
      ),
    );
    events.add(Connection(ready: true));
    events.add(player(id: 'a', loadId: 1, playing: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 1. Same track, new loadId while finger is down on Pause.
    var press = await tester.startGesture(tester.getCenter(button('Pause')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    events.add(player(id: 'a', loadId: 2, playing: true));
    await tester.pump();
    await press.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(commands, isEmpty);

    // 2. Different track while finger is down on Pause.
    press = await tester.startGesture(tester.getCenter(button('Pause')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    events.add(player(id: 'b', loadId: 2, playing: true));
    await tester.pump();
    await press.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(commands, isEmpty);

    // 3. Action flips Pause -> Play while finger is down.
    press = await tester.startGesture(tester.getCenter(button('Pause')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    events.add(player(id: 'b', loadId: 2, playing: false));
    await tester.pump();
    await press.up();
    await tester.pumpAndSettle();
    expect(commands, isEmpty);

    // 4. Unrelated favorite state change keeps an active press valid.
    press = await tester.startGesture(tester.getCenter(button('Play')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    events.add(player(id: 'b', loadId: 2, playing: false, liked: true));
    await tester.pump();
    await press.up();
    await tester.pumpAndSettle();
    expect(commands, hasLength(1));
    expect(commands.single.action, PlaybackAction.toggle);
    expect(commands.single.mediaId, 'b');
    expect(commands.single.loadId, 2);
    expect(commands.single.playing, isFalse);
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
      // The collapsed sheet's ring is a coarse clock listener, so the clock
      // advances on a 50 ms timer rather than a per-vsync ticker. Attach a
      // continuous listener to exercise the VSYNC interpolation path that the
      // expanded timeline uses.
      final clock = tester.widget<PlayButton>(find.byType(PlayButton)).clock as PlaybackClock;
      void continuousListener() {}
      clock.addListener(continuousListener);
      addTearDown(() => clock.removeListener(continuousListener));
      double paintedLength([double size = 68]) {
        final canvas = TestRecordingCanvas();
        final ring = find.descendant(of: ringSemantics, matching: find.byType(CustomPaint));
        tester.widget<CustomPaint>(ring).painter!.paint(canvas, Size.square(size));
        final (path, _, _) = _lastRingPath(canvas);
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
          expect(current - previous, inInclusiveRange(.025, .065));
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
          tester.widget<IconButton>(button).style!.shape!.resolve({})! as RoundedSuperellipseBorder;
      final buttonRadius = (shape.borderRadius as BorderRadius).topLeft.x;
      final gutter = (outline.size.width - buttonRect.width) / 2;
      final centerline = buttonRadius + gutter - outline.stroke / 2;
      final centerlineRect = _centerlineRect(outline.size, outline.stroke);
      final metric = outline.path.computeMetrics().first;
      final reason = 'playing=$playing transfer=$transfer diameter=$diameter';

      final origin = metric.getTangentForOffset(0)!.position;
      expect(
        (origin - centerlineRect.topCenter).distance,
        lessThan(.05),
        reason: 'metric origin $reason',
      );

      // The normalized cache rounds the radius to 1/64 of the centerline
      // diameter. Check its perimeter and deviation from the live button separately.
      final step = centerlineRect.width / 64;
      final cachedRadius = (centerline / step).round() * step;
      expect(
        metric.length,
        closeTo(_expectedOutlineLength(outline.size, outline.stroke, cachedRadius), .1),
        reason: 'outline length $reason',
      );

      final maxDeviation = _g2OutlineDeviation(
        outline.path,
        outline.size,
        outline.stroke,
        centerline,
      );
      expect(maxDeviation, lessThan(.8), reason: 'centerline deviation $reason');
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
      closeTo(_expectedOutlineLength(outline.size, outline.stroke, expectedRadius), .1),
    );
    for (var i = 0; i < 32; i++) {
      final point = metric.getTangentForOffset(metric.length * i / 32)!.position;
      expect((point - center).distance, closeTo(expectedRadius, .15));
    }
  });

  testWidgets('buffering and missing duration stop the clock even while pause is shown', (
    tester,
  ) async {
    await pumpPlayer(tester, progress: progress, playing: true, onToggle: () {});
    // The collapsed sheet's ring is a coarse clock listener (50 ms timer, no
    // VSYNC ticker). Attach a continuous listener so transientCallbackCount
    // reflects the clock's VSYNC interpolation path.
    final clock = tester.widget<PlayButton>(find.byType(PlayButton)).clock as PlaybackClock;
    void continuousListener() {}
    clock.addListener(continuousListener);
    addTearDown(() => clock.removeListener(continuousListener));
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
      final shape = style.shape!.resolve({}) as RoundedSuperellipseBorder;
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
