import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

void main() {
  final tracks = sheetTracks();
  late StreamController<PlaybackEvent> events;
  late List<PlaybackCommand> calls;
  late ValueNotifier<bool> reduced;

  void select(int? index) {
    final track = index == null ? null : tracks[index];
    events.add(
      Player(
        selected: track != null,
        playing: false,
        seekable: track != null,
        track: track,
        choices: tracks,
        loadId: index,
      ),
    );
    if (track != null) {
      events.add(Position(loadId: index, positionMs: 2000, durationMs: 60000, advancing: false));
    }
  }

  Future<void> mount(WidgetTester t, {bool disableAnimations = false, bool french = false}) async {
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
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: value, textScaler: TextScaler.linear(french ? 1.6 : 1)),
            child: child!,
          ),
        ),
        home: PlaybackShell(
          events: events.stream,
          send: (command) async {
            calls.add(command);
            return null;
          },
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
      expect(play, findsOneWidget);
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
}
