import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/home/music_home.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/media_row.dart';
import 'package:vehicoule/play_button.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/edge_tuck.dart';

import 'player_test_support.dart';

void main() {
  final tracks = sheetTracks();
  late StreamController<PlaybackEvent> events;
  late List<PlaybackCommand> calls;
  late ValueNotifier<bool> reduced;
  var currentDurationMs = 60000;

  void select(
    int? index, {
    bool seekable = true,
    int positionMs = 2000,
    int durationMs = 60000,
    List<Track>? choices,
  }) {
    currentDurationMs = durationMs;
    final track = index == null ? null : tracks[index];
    events.add(
      Player(
        selected: track != null,
        playing: false,
        seekable: track != null && seekable,
        track: track,
        choices: choices ?? tracks,
        loadId: index,
      ),
    );
    if (track != null) {
      events.add(
        Position(loadId: index, positionMs: positionMs, durationMs: durationMs, advancing: false),
      );
    }
  }

  Future<void> mount(
    WidgetTester t, {
    bool disableAnimations = false,
    bool french = false,
    double? textScale,
    double? lineHeight,
  }) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 890)
      ..padding = const FakeViewPadding(top: 44, bottom: 24);
    addTearDown(t.view.reset);
    await loadPlayerFonts(t);
    events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    calls = [];
    reduced = ValueNotifier(disableAnimations);
    addTearDown(reduced.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: playerTheme(french ? Brightness.dark : Brightness.light),
        locale: Locale(french ? 'fr' : 'en'),
        supportedLocales: const [Locale('en'), Locale('fr')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (context, child) => ValueListenableBuilder<bool>(
          valueListenable: reduced,
          child: child,
          builder: (context, value, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(
                  disableAnimations: value,
                  textScaler: TextScaler.linear(textScale ?? (french ? 1.6 : 1)),
                )
                .applyTextStyleOverrides(
                  lineHeightScaleFactorOverride: lineHeight,
                  letterSpacingOverride: null,
                  wordSpacingOverride: null,
                  paragraphSpacingOverride: null,
                ),
            child: child!,
          ),
        ),
        home: PlaybackShell(
          events: events.stream,
          send: (command) async {
            calls.add(command);
            return null;
          },
          readLyrics: (_) async => testSyncedLyrics(french: french, durationMs: currentDurationMs),
        ),
      ),
    );
    events.add(Connection(ready: true));
    select(null);
    await t.pumpAndSettle();
  }

  for (final disabled in [true, false]) {
    testWidgets('Mini-player selection and removal with reduced motion=$disabled', (t) async {
      await mount(t, disableAnimations: disabled);
      final open = find.bySemanticsLabel('Open player');
      final nav = find.byType(NavigationBar);
      final initial = t.getRect(nav);
      for (final index in [0, 3, null, 2, null]) {
        select(index);
        await t.pump();
        expect(t.takeException(), isNull);
        await t.pumpAndSettle();
        expect(open.hitTestable(), index == null ? findsNothing : findsOneWidget);
        expect(t.getRect(nav), initial);
      }
      expect(calls, isEmpty);
    });
  }

  testWidgets('Turning reduced motion on during entry preserves transport and navigation', (
    t,
  ) async {
    await mount(t, french: true);
    select(0);
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    reduced.value = true;
    await t.pump();
    expect(t.takeException(), isNull);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Lire'));
    expect(calls.single.mediaId, tracks[0].id);
    select(null);
    await t.pump();
    expect(t.takeException(), isNull);
    reduced.value = false;
    select(3);
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel('Ouvrir le lecteur').hitTestable(), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  final feedScroller = find.byWidgetPredicate(
    (w) => w is CustomScrollView && w.scrollDirection == Axis.vertical,
  );

  for (final explore in [false, true]) {
    testWidgets('opening player cancels a held play command on ${explore ? "Explore" : "Home"}', (
      t,
    ) async {
      await mount(t);
      select(2);
      await t.pumpAndSettle();
      if (explore) {
        await t.tap(find.byIcon(Icons.explore_outlined));
        await t.pumpAndSettle();
        final scroll = t.widget<CustomScrollView>(feedScroller).controller!;
        final trending = find.descendant(
          of: find.byKey(const ValueKey('explore-trending-carousel')),
          matching: find.byType(ListTile),
        );
        for (
          var offset = 0.0;
          offset <= scroll.position.maxScrollExtent + 160 && trending.evaluate().isEmpty;
          offset += 160
        ) {
          scroll.jumpTo(offset.clamp(0.0, scroll.position.maxScrollExtent));
          await t.pump();
        }
        scroll.jumpTo(
          (scroll.offset + t.getCenter(trending.first).dy - 400).clamp(
            0.0,
            scroll.position.maxScrollExtent,
          ),
        );
        await t.pumpAndSettle();
      }
      final target = explore
          ? find
                .descendant(
                  of: find.byKey(const ValueKey('explore-trending-carousel')),
                  matching: find.byType(ListTile),
                )
                .hitTestable()
                .first
          : find.text('Listen');
      final expectedTrackId = explore
          ? t
                .widget<TrackMediaRow>(
                  find.ancestor(of: target, matching: find.byType(TrackMediaRow)),
                )
                .track
                .id
          : tracks.first.id;
      final finger = await t.startGesture(t.getCenter(target));
      await t.tap(find.bySemanticsLabel('Open player'));
      await finger.up();
      await t.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.byTooltip('Collapse').hitTestable(), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pump();
      expect(calls, hasLength(1));
      expect(calls.single.action, anyOf(PlaybackAction.start, PlaybackAction.toggle));
      expect(calls.single.mediaId, expectedTrackId);
    });
  }

  for (final universe in [true, false]) {
    final destination = universe ? 'Books' : 'Explore';
    testWidgets('Music Home loses focus and semantics as soon as $destination opens', (t) async {
      await mount(t);
      final play = find.text('Listen');
      final spoken = find.semantics.byLabel('Listen');
      final node = Focus.of(t.element(play));
      node.requestFocus();
      await t.pump();
      expect(node.hasPrimaryFocus, isTrue);
      expect(spoken, findsOneWidget);
      await t.tap(find.byIcon(universe ? Icons.auto_stories_rounded : Icons.explore_outlined));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      expect(play, universe ? findsOneWidget : findsNothing);
      expect(find.text('Listen', skipOffstage: false), findsOneWidget);
      expect(play.hitTestable(), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(calls, isEmpty);
      expect(node.canRequestFocus, isFalse);
      expect(spoken, findsNothing);
      await t.pumpAndSettle();
      expect(spoken, findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(calls, isEmpty);

      await t.tap(find.byIcon(universe ? Icons.music_note_rounded : Icons.home_outlined));
      await t.pumpAndSettle();
      expect(spoken, findsOneWidget);
      node.requestFocus();
      await t.pump();
      expect(node.hasPrimaryFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(calls.single.mediaId, tracks.first.id);
    });
  }

  for (final french in [false, true]) {
    final language = french ? 'French' : 'English';
    testWidgets('The adjustable timeline itself speaks its $language name and elapsed value', (
      t,
    ) async {
      await mount(t, french: french);
      select(0);
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel(french ? 'Ouvrir le lecteur' : 'Open player'));
      await t.pumpAndSettle();
      final name = french ? 'Progression de la lecture' : 'Playback progress';
      final adjustable = find.semantics.byAction(SemanticsAction.increase).evaluate().single;
      expect(adjustable.label, name);
      expect(adjustable.value, '0:02');
      expect(adjustable.getSemanticsData().hasAction(SemanticsAction.decrease), isTrue);
      expect(find.semantics.byLabel(name), findsOneWidget);
      t.semantics.performAction(find.semantics.byLabel(name), SemanticsAction.increase);
      await t.pump();
      expect(calls.single.positionMs, greaterThan(2000));
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final french in [false, true]) {
    final language = french ? 'French' : 'English';
    testWidgets('Only a layout with room for $language lyrics can open them', (t) async {
      await mount(t, french: french, disableAnimations: french);
      const compact = Size(480, 320);
      const split = Size(600, 320);
      const portrait = Size(400, 890);
      final chip = find.ancestor(
        of: find.byIcon(Icons.lyrics_outlined),
        matching: find.byType(FilledButton),
      );
      final heading = find.text(french ? 'À suivre' : 'Up next');
      final line = find.text(french ? 'Quand la nuit descend' : 'When the evening falls');
      final play = find.byTooltip(french ? 'Lire' : 'Play');
      final open = find.bySemanticsLabel(french ? 'Ouvrir le lecteur' : 'Open player');
      t.view.physicalSize = compact;
      select(0);
      await t.pumpAndSettle();
      await t.tap(open);
      await t.pumpAndSettle();
      await t.tapAt(t.getCenter(chip));
      await t.pumpAndSettle();
      expect(heading.hitTestable(), findsOneWidget);
      expect(t.widget<FilledButton>(chip).onPressed, isNull);
      expect(find.byType(Slider), findsOneWidget);

      for (final size in [split, portrait]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(t.widget<FilledButton>(chip).onPressed, isNotNull);
        final closed = t.getSemantics(chip);
        expect(closed.label, french ? 'Paroles' : 'Lyrics');
        expect(closed.flagsCollection.isButton, isTrue);
        await t.tap(chip);
        await t.pumpAndSettle();
        final opened = t.getSemantics(find.byIcon(Icons.lyrics_rounded));
        expect(opened.label, french ? 'Fermer les paroles' : 'Close lyrics');
        expect(opened.flagsCollection.isButton, isTrue);
        expect(line, findsOneWidget);
        expect(heading, findsNothing);
        t.view.physicalSize = compact;
        await t.pumpAndSettle();
        expect(heading.hitTestable(), findsOneWidget);
        expect(play.hitTestable(), findsOneWidget);
        expect(line, findsNothing);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(t.widget<FilledButton>(chip).onPressed, isNull);
        expect(find.byType(Slider), findsOneWidget);
      }
      t.view.physicalSize = portrait;
      await t.pumpAndSettle();
      expect(t.widget<FilledButton>(chip).onPressed, isNotNull);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(open.hitTestable(), findsOneWidget);
      expect(calls, isEmpty);
    });
  }

  testWidgets('Lyrics requires a usable viewport in a very short split sheet', (t) async {
    await mount(t, french: true, textScale: 2);
    t.view.physicalSize = const Size(600, 270);
    select(0, positionMs: 44000, durationMs: 45000);
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('Ouvrir le lecteur'));
    await t.pumpAndSettle();
    final chip = find.ancestor(
      of: find.byIcon(Icons.lyrics_outlined),
      matching: find.byType(FilledButton),
    );
    final body = find.byKey(const ValueKey('lyrics-scroll'));
    await t.tapAt(t.getCenter(chip));
    await t.pumpAndSettle();
    expect(body, findsNothing);
    expect(t.widget<FilledButton>(chip).onPressed, isNull);

    t.view.physicalSize = const Size(600, 320);
    await t.pumpAndSettle();
    await t.tap(chip);
    await t.pumpAndSettle();
    expect(t.getSize(body).height, greaterThanOrEqualTo(48));
    expect(find.text('Il reste un peu de jour').hitTestable(), findsOneWidget);
    expect(calls, isEmpty);
  });

  testWidgets('A disabled lyric line cannot change the active line, clock or dispatch', (t) async {
    await mount(t);
    select(0, seekable: false);
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('Open player'));
    await t.pumpAndSettle();
    await t.tap(find.text('Lyrics'));
    await t.pumpAndSettle();
    final line = find.text('All the harbour lights');
    await t.tap(line);
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    final play = find.byType(PlayButton);
    expect(t.widget<PlayButton>(play).clock.value, closeTo(1 / 30, .001));
    expect(t.getSemantics(line).getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
    final style = find.ancestor(of: line, matching: find.byType(AnimatedDefaultTextStyle)).first;
    expect(t.widget<AnimatedDefaultTextStyle>(style).style.fontWeight, FontWeight.w600);

    select(0);
    await t.pumpAndSettle();
    expect(t.getSemantics(line).getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    await t.tap(line);
    await t.pumpAndSettle();
    expect(calls.single.positionMs, 7500);
    expect(t.widget<PlayButton>(play).clock.value, closeTo(1 / 8, .001));
    expect(t.widget<AnimatedDefaultTextStyle>(style).style.fontWeight, FontWeight.w800);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('A held lyric line cannot follow a reconnect across rebuild', (t) async {
    await mount(t);
    select(0);
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('Open player'));
    await t.pumpAndSettle();
    await t.tap(find.text('Lyrics'));
    await t.pumpAndSettle();
    final line = find.text('All the harbour lights');
    final finger = await t.startGesture(t.getCenter(line));
    events.add(Connection(ready: false));
    events.add(Connection(ready: true));
    await t.pump();
    await finger.up();
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    expect(t.widget<PlayButton>(find.byType(PlayButton)).clock.value, closeTo(1 / 30, .001));
    await t.tap(line);
    expect(calls.single.positionMs, 7500);
    await t.pumpWidget(const SizedBox());
  });

  Future<ScrollController> openScrollableLyrics(WidgetTester t, {required int positionMs}) async {
    await mount(t);
    t.view.physicalSize = const Size(370, 765);
    select(0, positionMs: positionMs, durationMs: 45000);
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('Open player'));
    await t.pumpAndSettle();
    await t.tap(find.text('Lyrics'));
    await t.pumpAndSettle();
    return t.widget<SingleChildScrollView>(find.byKey(const ValueKey('lyrics-scroll'))).controller!;
  }

  testWidgets('Opening lyrics near the end follows the active line at the settled detent', (
    t,
  ) async {
    final scroll = await openScrollableLyrics(t, positionMs: 44000);
    final last = find.text('A little daylight stays');
    expect(scroll.position.maxScrollExtent, greaterThan(150));
    expect(scroll.offset, greaterThan(150));
    expect(last.hitTestable(), findsOneWidget);
    final style = find.ancestor(of: last, matching: find.byType(AnimatedDefaultTextStyle)).first;
    expect(t.widget<AnimatedDefaultTextStyle>(style).style.fontWeight, FontWeight.w800);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(last, findsNothing);
    await t.tap(find.text('Lyrics'));
    await t.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
  });

  testWidgets('Lyrics never resume auto-follow until after a held drag has coasted to idle', (
    t,
  ) async {
    final scroll = await openScrollableLyrics(t, positionMs: 2000);
    final list = find.byKey(const ValueKey('lyrics-scroll'));
    final finger = await t.startGesture(t.getCenter(list));
    await finger.moveBy(const Offset(0, -56));
    await t.pump(const Duration(milliseconds: 100));
    await finger.moveBy(const Offset(0, -32));
    await t.pump(const Duration(milliseconds: 100));
    final manual = scroll.offset;
    expect(manual, inExclusiveRange(30, scroll.position.maxScrollExtent - 40));
    await t.pump(const Duration(milliseconds: 4250));
    events.add(Position(loadId: 0, positionMs: 44000, durationMs: 45000, advancing: false));
    await t.pump();
    await t.pump();
    await t.pump(const Duration(milliseconds: 380));
    expect(scroll.offset, closeTo(manual, .1));
    expect(calls, isEmpty);
    await finger.up();
    await t.pumpAndSettle();
    final released = scroll.offset;
    expect(released, lessThan(scroll.position.maxScrollExtent - 20));
    await t.pump(const Duration(milliseconds: 3500));
    expect(scroll.offset, closeTo(released, .1));
    await t.pump(const Duration(milliseconds: 550));
    await t.pumpAndSettle();
    expect(scroll.offset, greaterThan(released + 20));
    expect(find.text('A little daylight stays').hitTestable(), findsOneWidget);
  });

  for (final (count, french) in [(2, false), (10, false), (10, true)]) {
    testWidgets('One reachable queue opener for $count tracks, French large text=$french', (
      t,
    ) async {
      await mount(
        t,
        french: french,
        textScale: french ? 1.45 : 1,
        lineHeight: french ? 1.65 : null,
      );
      select(0, choices: tracks.take(count).toList());
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel(french ? 'Ouvrir le lecteur' : 'Open player'));
      await t.pumpAndSettle();

      final label = french ? 'À suivre' : 'Up next';
      final spoken = find.semantics.byLabel(label);
      final heading = find.text(label);
      final preview = heading.evaluate().isEmpty;
      final list = find.byType(ListView).last;
      final opener = preview
          ? find.bySemanticsLabel(label)
          : find.ancestor(of: heading, matching: find.byType(InkWell)).first;
      expect(spoken, findsOneWidget);
      final rect = t.getRect(opener);
      final insets = const Rect.fromLTRB(0, 44, 400, 866);
      final visible = rect.intersect(preview ? t.getRect(list).intersect(insets) : insets);
      expect(visible.height, greaterThanOrEqualTo(48));
      expect(opener.hitTestable(), findsOneWidget);
      expect(spoken.evaluate().single.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      bool focusesOpener() =>
          spoken.evaluate().single.getSemanticsData().flagsCollection.isFocused.toBoolOrNull() ==
          true;
      for (var i = 0; i < 20 && !focusesOpener(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(focusesOpener(), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(t.getBottomLeft(list).dy, 890);
      expect(calls, isEmpty);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(spoken, findsOneWidget);
      t.semantics.performAction(spoken, SemanticsAction.tap);
      await t.pumpAndSettle();
      expect(t.getBottomLeft(list).dy, 890);
      expect(calls, isEmpty);
    });
  }

  testWidgets('The backdrop is not a second, unlabeled close action', (t) async {
    await mount(t);
    select(0);
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('Open player'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Collapse').hitTestable(), findsOneWidget);
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    await t.tapAt(const Offset(200, 55));
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel('Open player').hitTestable(), findsOneWidget);
    expect(calls, isEmpty);
  });

  for (final top in [true, false]) {
    final edge = top ? 'header' : 'navigation';
    testWidgets('A Home row clipped by the $edge leaves focus and semantics until visible', (
      t,
    ) async {
      await mount(t);
      final scroll = t.widget<CustomScrollView>(feedScroller).controller!;
      final name = top ? 'Outside In' : 'Low Light';
      final title = find.descendant(of: find.byType(ListTile), matching: find.text(name));
      final row = find.ancestor(of: title, matching: find.byType(ListTile));
      final heart = find.descendant(of: row, matching: find.byIcon(Icons.favorite_border_rounded));
      // Quick Picks separately exposes "title, artist"; check the actual row.
      final spoken = find.semantics.byLabel(RegExp('^$name(?!,)'));
      final shown = top ? 0.0 : scroll.position.maxScrollExtent;
      scroll.jumpTo(shown);
      await t.pumpAndSettle();
      final rowFocus = Focus.of(t.element(title));
      final heartFocus = Focus.of(t.element(heart));
      expect(row.hitTestable(), findsOneWidget);
      expect(spoken, findsOneWidget);
      rowFocus.requestFocus();
      await t.pump();
      expect(rowFocus.hasPrimaryFocus, isTrue);
      final obscuredTop = top ? 16.0 : t.getBottomLeft(feedScroller).dy - 10;
      scroll.jumpTo(scroll.offset + t.getTopLeft(row).dy - obscuredTop);
      await t.pump();
      expect(row.hitTestable(), findsNothing);
      expect(spoken, findsNothing);
      expect(rowFocus.canRequestFocus, isFalse);
      expect(heartFocus.canRequestFocus, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(calls, isEmpty);
      for (final reverse in [false, true]) {
        if (reverse) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        expect(rowFocus.hasFocus, isFalse);
        if (reverse) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      scroll.jumpTo(shown);
      await t.pumpAndSettle();
      expect(spoken, findsOneWidget);
      expect(heartFocus.canRequestFocus, isTrue);
      rowFocus.requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(calls.single.mediaId, top ? 'outside' : 'lowlights');
    });
  }

  testWidgets('Jumping past a focused sliver clears it even when its paint is skipped', (t) async {
    await mount(t);
    final feed = t.widget<CustomScrollView>(feedScroller).controller!;
    final row = find.descendant(of: find.byType(ListTile), matching: find.text('Outside In'));
    final spoken = find.semantics.byLabel(RegExp('^Outside In(?!,)'));
    for (var pass = 0; pass < 2; pass++) {
      final focus = Focus.of(t.element(row));
      focus.requestFocus();
      await t.pump();
      expect(focus.hasPrimaryFocus, isTrue);
      feed.jumpTo(feed.position.maxScrollExtent);
      await t.pump();
      expect(row.hitTestable(), findsNothing);
      expect(spoken, findsNothing);
      expect(focus.hasFocus, isFalse);
      if (focus.context?.mounted == true) expect(focus.canRequestFocus, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(calls, isEmpty);
      feed.jumpTo(0);
      await t.pumpAndSettle();
      expect(spoken, findsOneWidget);
      expect(Focus.of(t.element(row)).canRequestFocus, isTrue);
    }
    await t.tap(row);
    expect(calls.single.mediaId, 'outside');
  });

  testWidgets('Clipped Home cards also lose both their action and their announcement', (t) async {
    await mount(t);
    t.view.physicalSize = const Size(400, 630);
    await t.pumpAndSettle();
    final scroll = t.widget<CustomScrollView>(feedScroller).controller!;
    const shown = 420.0;
    scroll.jumpTo(shown);
    await t.pumpAndSettle();
    final featured = MusicHome.partitionTracks(tracks).forYou.first;
    final label = '${featured.title}, ${featured.artist}';
    final card = find
        .byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == label,
          skipOffstage: false,
        )
        .first;
    final spoken = find.semantics.byLabel(label);
    final action = find.descendant(of: card, matching: find.byType(InkWell));
    final focus = Focus.of(
      t.element(find.descendant(of: action, matching: find.byType(GestureDetector)).last),
    );
    expect(spoken, findsOneWidget);
    expect(focus.canRequestFocus, isTrue);
    // The carousel's edge includes its indicator. Measure the clipped
    // surface so changes to the preceding feed do not affect this test.
    final surface = find.ancestor(of: action, matching: find.byType(EdgeActions)).first;
    const header = 44 + AppSpace.topChromeOffset + 65;
    scroll.jumpTo(scroll.offset + t.getBottomLeft(surface).dy - (header + 12));
    await t.pump();
    expect(t.getBottomLeft(surface).dy, closeTo(header + 12, .01));
    expect(t.getBottomLeft(action).dy, lessThan(header + 18));
    expect(action.hitTestable(), findsNothing);
    expect(spoken, findsNothing);
    expect(focus.canRequestFocus, isFalse);
    scroll.jumpTo(shown);
    await t.pumpAndSettle();
    expect(spoken, findsOneWidget);
    expect(focus.canRequestFocus, isTrue);
    await t.tap(action);
    expect(calls.single.mediaId, featured.id);
  });
}
