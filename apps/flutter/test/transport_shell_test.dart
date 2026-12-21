import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/transport.dart';
import 'package:vehicoule/timeline.dart';

import 'player_test_support.dart';

class _Fake {
  _Fake(this.current);
  Track current;
  bool playing = false;
  late StateSetter refresh;
  int plays = 0;
  int toggles = 0;
  int likes = 0;
  String? message;
  final progress = ValueNotifier<Position?>(
    Position(positionMs: 17400, durationMs: 45000, advancing: true),
  );
}

void main() {
  const size = Size(400, 890);
  final tracks = sheetTracks(count: 5);

  Future<void> mount(WidgetTester t, _Fake fake) async {
    await t.binding.setSurfaceSize(size);
    await loadPlayerFonts(t);
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: playerTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: const [Locale('en'), Locale('fr')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: MediaQuery(
          data: const MediaQueryData(
            disableAnimations: false,
            size: size,
            padding: EdgeInsets.only(top: 44, bottom: 24),
            devicePixelRatio: 3,
          ),
          child: StatefulBuilder(
            builder: (context, setState) {
              fake.refresh = setState;
              return PlayerSheet(
                tracks: tracks,
                message: fake.message,
                current: fake.current,
                playing: fake.playing,
                play: (track) =>
                    () => setState(() {
                      fake.plays++;
                      fake.current = track;
                    }),
                favorite: (_) => () {},
                progress: fake.progress,
                lyrics: testSyncedLyrics(),
                onToggle: () => setState(() {
                  fake.toggles++;
                  fake.playing = !fake.playing;
                }),
                onLike: () => setState(() => fake.likes++),
              );
            },
          ),
        ),
      ),
    );
    await t.pump();
  }

  Future<void> open(WidgetTester t) async {
    await t.tapAt(Offset(89, size.height - 114));
    await settleSheet(t);
    expect(find.byTooltip('Collapse'), findsOneWidget);
    expect(find.byTooltip('Previous'), findsOneWidget);
    expect(find.byTooltip('Next'), findsOneWidget);
    expect(t.getRect(find.byType(TransportGroup)), const Rect.fromLTWH(14, 519, 149, 62));
  }

  testWidgets('expanded player exposes one visible live status', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    fake.refresh(() => fake.message = 'Track unavailable');
    await t.pump();
    final status = find.text('Track unavailable').last;
    expect(t.getRect(status).bottom, lessThan(size.height));
    expect(t.getSemantics(status), isSemantics(label: 'Track unavailable', isLiveRegion: true));
  });

  testWidgets('A tap on the incoming lyrics slot does not interrupt opening', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    final lyricsButton = find.ancestor(
      of: find.text('Lyrics'),
      matching: find.byType(FilledButton),
    );
    await t.tap(lyricsButton);
    await t.pump();
    await t.pump(const Duration(milliseconds: 85));
    final slot = t.getCenter(lyricsButton);
    await t.tapAt(slot);
    await settleSheet(t);
    expect(find.text('When the evening falls'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Lyrics glides smoothly into the header and back without triggering controls', (
    t,
  ) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    final button = find.ancestor(of: find.text('Lyrics'), matching: find.byType(FilledButton));
    final restingRect = t.getRect(button);
    for (final opening in [true, false]) {
      await t.tap(button);
      await t.pump();
      double? midY;
      for (var frame = 0; frame < 38; frame++) {
        await t.pump(const Duration(milliseconds: 12));
        final chip = t.getRect(button);
        if (frame == 8) midY = chip.top;
      }
      await settleSheet(t);
      final settledRect = t.getRect(button);
      expect(midY, isNotNull);
      if (opening) {
        expect(settledRect.top, lessThan(restingRect.top - 200));
        expect(settledRect.right, greaterThan(restingRect.right + 100));
        expect(find.byIcon(Icons.lyrics_rounded), findsOneWidget);
        expect(find.byIcon(Icons.download_rounded), findsNothing);
      } else {
        expect(settledRect.top, closeTo(restingRect.top, 1));
        expect(settledRect.left, closeTo(restingRect.left, 1));
        expect(find.byIcon(Icons.lyrics_outlined), findsOneWidget);
        expect(find.byIcon(Icons.download_rounded), findsOneWidget);
      }
    }
    expect(fake.plays, 0);
    expect(fake.toggles, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Portrait queue omits Up next and keeps Lyrics alongside mode actions', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    final heading = find.text('Up next');
    final lyrics = find.byIcon(Icons.lyrics_outlined);
    final lyricsButton = find.ancestor(of: lyrics, matching: find.byType(FilledButton));
    expect(heading, findsNothing);
    final peek = find.byType(ListView).last;
    final row = find.descendant(of: peek, matching: find.byType(InkWell)).first;
    expect(t.getBottomLeft(row).dy, lessThanOrEqualTo(size.height - 24));
    final second = find.descendant(of: peek, matching: find.text(tracks[4].title));
    final edge = t.getBottomLeft(peek).dy;
    expect(edge, size.height - 24);
    expect(t.getBottomLeft(second).dy, lessThan(edge));
    expect(
      t.getBottomLeft(find.ancestor(of: second, matching: find.byType(InkWell)).first).dy,
      greaterThan(edge),
    );
    await t.tapAt(t.getCenter(second));
    await t.pump();
    for (var frame = 0; frame < 25; frame++) {
      await t.pump(const Duration(milliseconds: 16));
      expect(heading, findsNothing);
      final shuffle = find.byIcon(Icons.shuffle_rounded);
      expect(
        t
            .getRect(lyricsButton)
            .overlaps(Rect.fromCenter(center: t.getCenter(shuffle), width: 48, height: 48)),
        isFalse,
      );
    }
    await settleSheet(t);
    expect(heading, findsNothing);
    expect(lyrics, findsOneWidget);
    expect(t.getCenter(lyrics).dy, closeTo(t.getCenter(find.byIcon(Icons.shuffle_rounded)).dy, 1));
    await t.tap(find.byTooltip('Collapse'));
    await settleSheet(t);
    expect(heading, findsNothing);
    expect(lyrics, findsOneWidget);
    expect(fake.plays, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Tapping or dragging the partial row reveals the queue without playing', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    final list = find.byType(ListView).last;
    final second = find.descendant(of: list, matching: find.text(tracks[4].title));
    // The preview intercepts input above the row until the queue settles.
    for (final tap in [true, false]) {
      if (tap) {
        await t.tapAt(t.getCenter(second));
      } else {
        await t.dragFrom(t.getCenter(second), const Offset(0, -240));
      }
      await settleSheet(t);
      expect(t.widget<ListView>(list).childrenDelegate.estimatedChildCount, tracks.length - 1);
      expect(t.getBottomLeft(list).dy, size.height);
      expect(fake.plays, 0);
      await t.tap(find.byTooltip('Collapse'));
      await settleSheet(t);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('The preview cannot start playback during a queue transition', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    final second = find.descendant(
      of: find.byType(ListView).last,
      matching: find.text(tracks[4].title),
    );
    await t.tapAt(t.getCenter(second));
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    await t.tapAt(t.getCenter(second));
    await settleSheet(t);
    expect(fake.plays, 0);
    await t.tap(find.byTooltip('Collapse'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 180));
    await t.tapAt(t.getCenter(second));
    await settleSheet(t);
    expect(fake.plays, 0);
    await t.tap(second);
    await settleSheet(t);
    expect(fake.plays, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('position ticks reuse the timeline until its configuration changes', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    PlaybackTimeline timeline() => t.widget<PlaybackTimeline>(find.byType(PlaybackTimeline));
    final initial = timeline();
    for (var i = 1; i <= 4; i++) {
      fake.progress.value = Position(
        positionMs: 17400 + i * 250,
        durationMs: 45000,
        advancing: true,
      );
      await t.pump(const Duration(milliseconds: 250));
      expect(timeline(), same(initial));
    }
    fake.progress.value = Position(positionMs: 18400, durationMs: 46000, advancing: false);
    await t.pump();
    expect(timeline().sample?.durationMs, 46000);
    expect(timeline().sample?.advancing, isFalse);
  });

  testWidgets('Pause and unrelated updates preserve the shared slider and ring position', (
    t,
  ) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    fake.refresh(() => fake.playing = true);
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    fake.progress.value = Position(positionMs: 18000, durationMs: 45000, advancing: true);
    await t.pump(const Duration(milliseconds: 170));
    final ring = t.widget<PlayButton>(find.byType(PlayButton)).clock;
    final held = ring.value;
    expect(held, greaterThan(.4));
    fake.refresh(() => fake.playing = false);
    await t.pump();
    fake.refresh(() {});
    await t.pump(const Duration(milliseconds: 400));
    expect(ring.value, held);
    expect(t.widget<Slider>(find.byType(Slider)).value, held);
    await t.tap(find.byTooltip('Collapse'));
    await settleSheet(t);
    expect(ring.value, held);
    await open(t);
    expect(t.widget<Slider>(find.byType(Slider)).value, held);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Horizontal movement on artwork never moves the title or selects a track', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    expect(find.byType(Slider), findsNothing);
    await open(t);
    expect(find.byType(Slider), findsOneWidget);
    final title = find.byWidgetPredicate(
      (w) => w is Text && w.data == 'Mauve' && w.style?.fontSize == 42,
    );
    final origin = t.getTopLeft(title);
    final artist = find.byWidgetPredicate(
      (w) => w is Text && w.data == 'Artist' && w.style?.fontSize == 18,
    );
    final labelCenter = (origin.dy + t.getBottomLeft(artist).dy) / 2;
    expect(
      labelCenter,
      closeTo(t.getCenter(find.byTooltip('Add to favorites').hitTestable().first).dy, 1),
    );
    for (final direction in [-1, 1]) {
      final g = await t.startGesture(Offset(direction < 0 ? 310 : 90, 340));
      for (var i = 0; i < 8; i++) {
        await g.moveBy(Offset(direction * 24.0, 0));
        await t.pump(const Duration(milliseconds: 35));
        expect(t.getTopLeft(title), origin);
      }
      await g.up();
      await settleSheet(t);
      expect(fake.plays, 0);
      expect(fake.current, tracks[2]);
      expect(t.getTopLeft(title), origin);
    }
    await t.tap(find.byTooltip('Collapse'));
    await settleSheet(t);
    expect(find.byType(Slider), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Previous and next follow the fake selection and wrap', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    for (final (label, expected) in [
      ('Next', tracks[3]),
      ('Next', tracks[4]),
      ('Next', tracks[0]),
      ('Previous', tracks[4]),
      ('Previous', tracks[3]),
      ('Previous', tracks[2]),
    ]) {
      await t.tap(find.byTooltip(label));
      await settleSheet(t);
      expect(fake.current, expected);
    }
    expect(fake.plays, 6);
    expect(find.byTooltip('Collapse'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  BuildContext? focused() => FocusManager.instance.primaryFocus?.context;
  bool onBackground(BuildContext? context) =>
      context?.findAncestorWidgetOfExactType<CompactShell>() != null;
  String? focusedSheetTooltip() {
    final context = focused();
    if (context == null || onBackground(context)) return null;
    return context.findAncestorWidgetOfExactType<Tooltip>()?.message;
  }

  testWidgets('Collapsed traversal excludes hidden sheet actions in both directions', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    const hidden = {
      'Collapse',
      'Previous',
      'Next',
      'Add to playlist',
      'Download',
      'Shuffle',
      'Repeat',
    };
    Future<Set<String>> walk({required bool reverse}) async {
      final seen = <String>{};
      if (reverse) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      for (var i = 0; i < 40; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        final tooltip = focusedSheetTooltip();
        if (tooltip != null) seen.add(tooltip);
      }
      if (reverse) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      return seen;
    }

    final forward = await walk(reverse: false);
    expect(forward.intersection(hidden), isEmpty);
    expect(forward, containsAll(['Play', 'Add to favorites']));
    final backward = await walk(reverse: true);
    expect(backward.intersection(hidden), isEmpty);
    expect(backward, containsAll(['Play', 'Add to favorites']));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Keyboard users can expand the mini-player without starting playback', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    final openPlayer = find.bySemanticsLabel('Open player');
    expect(t.getSemantics(openPlayer).getSemanticsData().flagsCollection.isButton, isTrue);
    bool hasFocus() =>
        !onBackground(focused()) && focused()?.findAncestorWidgetOfExactType<TextButton>() != null;
    for (var i = 0; i < 40 && !hasFocus(); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
    }
    expect(hasFocus(), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleSheet(t);
    expect(find.byTooltip('Collapse'), findsOneWidget);
    expect(fake.toggles, 0);
    expect(fake.plays, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Keyboard Open player restores focus after closing via back or collapse', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    bool onOpenPlayer() =>
        !onBackground(focused()) && focused()?.findAncestorWidgetOfExactType<TextButton>() != null;
    for (var i = 0; i < 40 && !onOpenPlayer(); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
    }
    expect(onOpenPlayer(), isTrue);
    final openNode = FocusManager.instance.primaryFocus!;

    // Open with Enter, move focus inside the sheet, then close with Back.
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleSheet(t);
    expect(find.byTooltip('Collapse'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(onBackground(focused()), isFalse);
    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(FocusManager.instance.primaryFocus, same(openNode));
    expect(onOpenPlayer(), isTrue);

    // Re-open with Enter from the restored focus, then close via Collapse.
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleSheet(t);
    expect(find.byTooltip('Collapse'), findsOneWidget);
    await t.tap(find.byTooltip('Collapse'));
    await settleSheet(t);
    expect(FocusManager.instance.primaryFocus, same(openNode));
    expect(onOpenPlayer(), isTrue);
    expect(fake.toggles, 0);
    expect(fake.plays, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Open player keeps keyboard focus inside and restores it on close', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    FocusNode? background;
    for (var i = 0; i < 40 && background == null; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      final context = focused();
      if (context != null &&
          onBackground(context) &&
          context.findAncestorWidgetOfExactType<FilledButton>()?.onPressed != null) {
        background = FocusManager.instance.primaryFocus;
      }
    }
    expect(background, isNotNull);
    final anchor = background!;
    expect(onBackground(focused()), isTrue);

    await open(t);
    expect(onBackground(focused()), isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(fake.plays, 0);
    expect(fake.toggles, 0);
    expect(fake.current, tracks[2]);
    expect(find.text('No content yet'), findsNothing);

    final openSeen = <String>{};
    for (var i = 0; i < 40; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(onBackground(focused()), isFalse, reason: 'Tab $i left the open sheet');
      final tooltip = focusedSheetTooltip();
      if (tooltip != null) openSeen.add(tooltip);
    }
    expect(
      openSeen,
      containsAll([
        'Play',
        'Add to favorites',
        'Collapse',
        'Previous',
        'Next',
        'Shuffle',
        'Repeat',
      ]),
    );
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    for (var i = 0; i < 20; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(onBackground(focused()), isFalse, reason: 'Shift+Tab $i left the open sheet');
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);

    await t.binding.handlePopRoute();
    await t.pump();
    await t.pump(const Duration(milliseconds: 48));
    expect(anchor.canRequestFocus, isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(onBackground(focused()), isFalse);
    await settleSheet(t);
    expect(FocusManager.instance.primaryFocus, same(anchor));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Shuffle and repeat expose selected toggle semantics', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    final semantics = t.ensureSemantics();
    try {
      await mount(t, fake);
      await open(t);
      final shuffle = find.byTooltip('Shuffle');
      expect(
        t.getSemantics(shuffle),
        isSemantics(tooltip: 'Shuffle', isButton: true, isSelected: false, hasSelectedState: true),
      );
      await t.tap(shuffle);
      await t.pumpAndSettle();
      expect(
        t.getSemantics(shuffle),
        isSemantics(tooltip: 'Shuffle', isButton: true, isSelected: true, hasSelectedState: true),
      );
      await t.tap(shuffle);
      await t.pumpAndSettle();
      expect(
        t.getSemantics(shuffle),
        isSemantics(tooltip: 'Shuffle', isButton: true, isSelected: false, hasSelectedState: true),
      );

      expect(
        t.getSemantics(find.byTooltip('Repeat')),
        isSemantics(tooltip: 'Repeat', isButton: true, isSelected: false, hasSelectedState: true),
      );
      await t.tap(find.byTooltip('Repeat'));
      await t.pumpAndSettle();
      expect(
        t.getSemantics(find.byTooltip('Repeat all')),
        isSemantics(
          tooltip: 'Repeat all',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
        ),
      );
      await t.tap(find.byTooltip('Repeat all'));
      await t.pumpAndSettle();
      expect(
        t.getSemantics(find.byTooltip('Repeat one')),
        isSemantics(
          tooltip: 'Repeat one',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
        ),
      );
      await t.tap(find.byTooltip('Repeat one'));
      await t.pumpAndSettle();
      expect(
        t.getSemantics(find.byTooltip('Repeat')),
        isSemantics(tooltip: 'Repeat', isButton: true, isSelected: false, hasSelectedState: true),
      );
    } finally {
      semantics.dispose();
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Vertical drags from play, favorite and transport move the sheet', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    final collapse = find.byTooltip('Collapse');
    double top() => t.getTopLeft(collapse).dy;
    final closed = top();
    Future<void> drag(Offset start, double dy) async {
      final g = await t.startGesture(start);
      await g.moveBy(Offset(0, dy.sign * 24), timeStamp: const Duration(milliseconds: 20));
      await t.pump();
      for (var i = 1; i <= 6; i++) {
        await g.moveBy(Offset(0, dy / 6), timeStamp: Duration(milliseconds: 20 + i * 16));
        await t.pump(const Duration(milliseconds: 16));
      }
      await g.up(timeStamp: const Duration(milliseconds: 140));
      await settleSheet(t);
    }

    await drag(t.getCenter(find.byType(PlayButton)), -400);
    expect(top(), lessThan(closed - 400));
    expect(fake.toggles, 0);
    expect(fake.plays, 0);

    await t.binding.handlePopRoute();
    await settleSheet(t);
    expect(top(), closeTo(closed, .01));

    await open(t);
    await drag(t.getCenter(find.byTooltip('Add to favorites').hitTestable().first), 400);
    expect(top(), closeTo(closed, .01));
    expect(fake.toggles, 0);
    expect(fake.plays, 0);

    await open(t);
    await drag(t.getCenter(find.byTooltip('Next')), 400);
    expect(top(), closeTo(closed, .01));
    expect(fake.plays, 0);
    expect(fake.toggles, 0);
    expect(fake.current, tracks[2]);

    await open(t);
    await t.tap(find.byTooltip('Add to favorites').hitTestable().first);
    await settleSheet(t);
    expect(fake.likes, 1);
    expect(top(), lessThan(closed - 400));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('A second pointer cannot activate controls during a sheet drag', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    final before = t.getCenter(find.byType(PlayButton));
    final g = await t.startGesture(const Offset(180, 300), pointer: 11);
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(0, 20));
      await t.pump(const Duration(milliseconds: 16));
    }
    final movingPlay = t.getCenter(find.byType(PlayButton));
    final movingNext = t.getCenter(find.byTooltip('Next'));
    expect(movingPlay.dy, greaterThan(before.dy + 10));
    await t.tapAt(movingPlay, pointer: 12);
    await t.tapAt(movingNext, pointer: 13);
    await t.pump();
    expect(fake.toggles, 0);
    expect(fake.plays, 0);
    expect(fake.current, tracks[2]);
    await g.up();
    await settleSheet(t);
    expect(fake.toggles, 0);
    expect(fake.plays, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Vertical drags and pointer cancels do not trigger transport or play', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    await open(t);
    final panel = t.getTopLeft(find.byTooltip('Collapse')).dy;

    Future<void> dragVertical(Finder target, double dy) async {
      final g = await t.startGesture(t.getCenter(target));
      await t.pump();
      for (var i = 0; i < 3; i++) {
        await g.moveBy(Offset(0, dy / 3));
        await t.pump();
      }
      await g.up();
      await settleSheet(t);
      expect(t.getTopLeft(find.byTooltip('Collapse')).dy, closeTo(panel, .01));
      expect(fake.current, tracks[2]);
      expect(fake.plays, 0);
    }

    await dragVertical(find.byTooltip('Next'), -72);
    await dragVertical(find.byTooltip('Previous'), 72);
    await dragVertical(find.byType(PlayButton), -72);
    expect(fake.toggles, 0);
    expect(fake.playing, isFalse);

    for (final target in [find.byTooltip('Next'), find.byType(PlayButton)]) {
      final g = await t.startGesture(t.getCenter(target));
      await t.pump();
      await g.cancel();
      await settleSheet(t);
    }
    expect(fake.plays, 0);
    expect(fake.toggles, 0);
    expect(fake.current, tracks[2]);

    await t.tap(find.byTooltip('Next'));
    await settleSheet(t);
    expect(fake.current, tracks[3]);
    expect(fake.plays, 1);
    await t.tap(find.byTooltip('Play'));
    await settleSheet(t);
    expect(fake.toggles, 1);
    expect(fake.playing, isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Sheet opening reuses TransportGroup across animation frames', (t) async {
    final fake = _Fake(tracks[2]);
    addTearDown(fake.progress.dispose);
    await mount(t, fake);
    final transport = find.byType(TransportGroup);
    final closedY = t.getTopLeft(transport).dy;
    await t.tapAt(Offset(89, size.height - 114));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    final first = t.widget<TransportGroup>(transport);
    final firstY = t.getTopLeft(transport).dy;
    await t.pump(const Duration(milliseconds: 50));
    final secondY = t.getTopLeft(transport).dy;
    expect(firstY, lessThan(closedY));
    expect(secondY, lessThan(firstY));
    expect(t.widget<TransportGroup>(transport), same(first));
    await settleSheet(t);
    expect(t.getTopLeft(transport).dy, lessThan(secondY));
    expect(t.widget<TransportGroup>(transport), same(first));
    await t.tap(find.byTooltip('Next'));
    await settleSheet(t);
    expect(fake.current, tracks[3]);
    expect(fake.plays, 1);
    await t.tap(find.byTooltip('Collapse'));
    await settleSheet(t);
    expect(find.byType(Slider), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
