import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/player_sheet.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

const _size = Size(400, 890);
const _closedPoint = Offset(89, 776);
const _message = 'Track unavailable';
const _title = 'Feedback Loop';
const _artist = 'Feedback Ensemble';

const _nextTitle = 'Second Signal';
const _nextArtist = 'Signal Quartet';

Track _track() => Track(id: 'feedback-loop', title: _title, artist: _artist, liked: false);
Track _nextTrack() =>
    Track(id: 'second-signal', title: _nextTitle, artist: _nextArtist, liked: false);

void _expectOnScreen(WidgetTester t, Finder finder, String state) {
  final rect = t.getRect(finder);
  expect(rect.left, greaterThanOrEqualTo(0), reason: state);
  expect(rect.top, greaterThanOrEqualTo(0), reason: state);
  expect(rect.right, lessThanOrEqualTo(_size.width), reason: state);
  expect(rect.bottom, lessThanOrEqualTo(_size.height), reason: state);
}

Future<void> _pumpOpeningFrames(WidgetTester t, void Function(int frame) onFrame) async {
  for (var frame = 0; frame < 60; frame++) {
    await t.pump(const Duration(milliseconds: 8));
    onFrame(frame);
  }
}

void main() {
  Future<ValueNotifier<Track>> mount(
    WidgetTester t, {
    String? message,
    List<Track>? tracks,
    Track? initialTrack,
  }) async {
    await t.binding.setSurfaceSize(_size);
    addTearDown(() => t.binding.setSurfaceSize(null));
    await loadPlayerFonts(t);
    final current = ValueNotifier<Track>(initialTrack ?? _track());
    addTearDown(current.dispose);
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 17400, durationMs: 45000, advancing: true),
    );
    addTearDown(progress.dispose);
    final catalog = tracks ?? sheetTracks();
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
            size: _size,
            padding: EdgeInsets.only(top: 44, bottom: 24),
            devicePixelRatio: 3,
          ),
          child: ValueListenableBuilder<Track>(
            valueListenable: current,
            builder: (_, track, _) => PlayerSheet(
              tracks: catalog,
              current: track,
              playing: false,
              play: (next) =>
                  () => current.value = next,
              favorite: (_) => null,
              message: message,
              progress: progress,
              onToggle: () {},
              onLike: () {},
            ),
          ),
        ),
      ),
    );
    await t.pump();
    return current;
  }

  Future<void> open(WidgetTester t) async {
    await t.tapAt(_closedPoint);
    await t.pump();
  }

  testWidgets('the status message blocks gestures on the covered feed', (t) async {
    await mount(t, message: _message);
    await settleSheet(t);
    final feed = t.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)).controller!;
    expect(feed.position.maxScrollExtent, greaterThan(0));
    await t.dragFrom(t.getCenter(find.text(_message)), const Offset(0, -140));
    await settleSheet(t);
    expect(feed.offset, 0);
  });

  testWidgets('one visible live status message through opening, expanded and mini', (t) async {
    final semantics = t.ensureSemantics();
    try {
      await mount(t, message: _message);
      final status = find.text(_message);

      void check(String state) {
        expect(status, findsOneWidget, reason: '$state: duplicate status message');
        _expectOnScreen(t, status, state);
        expect(
          t.getSemantics(status),
          isSemantics(label: _message, isLiveRegion: true),
          reason: '$state: status message must be live',
        );
        expect(find.semantics.byLabel(_message), findsOne, reason: state);
      }

      check('mini');
      await open(t);
      double? previousTop;
      var moved = false;
      await _pumpOpeningFrames(t, (frame) {
        check('opening frame $frame');
        final top = t.getRect(status).top;
        if (previousTop != null && top != previousTop) moved = true;
        previousTop = top;
      });
      expect(moved, isTrue, reason: 'status message should travel during opening');
      await settleSheet(t);
      check('expanded');
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('one title in semantics through metadata crossfade, expanded and mini', (t) async {
    final semantics = t.ensureSemantics();
    try {
      await mount(t);
      final title = find.text(_title);

      void check(String state) {
        expect(
          find.semantics.byLabel(_title),
          findsOne,
          reason: '$state: duplicate title semantics',
        );
      }

      void checkVisible(String state) {
        expect(title, findsOneWidget, reason: state);
        _expectOnScreen(t, title, state);
      }

      check('mini');
      checkVisible('mini');
      await open(t);
      var crossfade = false;
      await _pumpOpeningFrames(t, (frame) {
        final drawn = title.evaluate().length;
        if (drawn == 2) crossfade = true;
        expect(drawn, inInclusiveRange(1, 2), reason: 'opening frame $frame');
        check('opening frame $frame');
      });
      expect(crossfade, isTrue, reason: 'opening should crossfade both metadata sides');
      await settleSheet(t);
      check('expanded');
      checkVisible('expanded');
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('play, favorite and transport do not expose scroll semantics actions', (t) async {
    final semantics = t.ensureSemantics();
    try {
      final catalog = [_track(), _nextTrack(), ...sheetTracks()];
      await mount(t, tracks: catalog, initialTrack: catalog.first);

      Finder sheetFavorite() => find.byElementPredicate(
        (e) =>
            e.widget is Tooltip &&
            (e.widget as Tooltip).message == 'Add to favorites' &&
            e.findAncestorWidgetOfExactType<SingleChildScrollView>() == null &&
            e.findAncestorWidgetOfExactType<ListView>() == null,
      );

      void expectCleanButton(Finder finder, String label) {
        expect(finder, findsOneWidget, reason: label);
        final leaf = t.getSemantics(finder).getSemanticsData();
        expect(leaf.flagsCollection.isButton, isTrue, reason: '$label should remain a button');
        expect(
          leaf.hasAction(SemanticsAction.tap),
          isTrue,
          reason: '$label should remain tappable',
        );
        for (SemanticsNode? node = t.getSemantics(finder); node != null; node = node.parent) {
          final data = node.getSemanticsData();
          expect(
            data.hasAction(SemanticsAction.scrollUp),
            isFalse,
            reason: '$label exposed scrollUp on $node',
          );
          expect(
            data.hasAction(SemanticsAction.scrollDown),
            isFalse,
            reason: '$label exposed scrollDown on $node',
          );
        }
      }

      expectCleanButton(find.byTooltip('Play'), 'mini play');
      expectCleanButton(sheetFavorite(), 'mini favorite');
      expectCleanButton(find.bySemanticsLabel('Open player'), 'mini open player');

      await open(t);
      await settleSheet(t);

      expectCleanButton(find.byTooltip('Play'), 'expanded play');
      expectCleanButton(sheetFavorite(), 'expanded favorite');
      expectCleanButton(find.byTooltip('Previous'), 'expanded previous');
      expectCleanButton(find.byTooltip('Next'), 'expanded next');
      expectCleanButton(find.byTooltip('Collapse'), 'expanded collapse');
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('track change excludes outgoing title and artist from semantics during crossfade', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    try {
      final current = await mount(t);
      final third = Track(
        id: 'third-signal',
        title: 'Third Signal',
        artist: 'Third Ensemble',
        liked: false,
      );

      Future<void> checkSwitch(String state, Track from, Track to) async {
        expect(find.semantics.byLabel(from.title), findsOne, reason: '$state before title');
        expect(find.semantics.byLabel(from.artist), findsOne, reason: '$state before artist');

        current.value = to;
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));

        // Visual crossfade keeps both outgoing and incoming text mounted mid-transition.
        expect(find.text(from.title), findsOneWidget, reason: '$state outgoing drawn');
        expect(find.text(to.title), findsOneWidget, reason: '$state incoming drawn');

        expect(find.semantics.byLabel(from.title), findsNothing, reason: '$state outgoing title');
        expect(find.semantics.byLabel(from.artist), findsNothing, reason: '$state outgoing artist');
        expect(find.semantics.byLabel(to.title), findsOne, reason: '$state incoming title');
        expect(find.semantics.byLabel(to.artist), findsOne, reason: '$state incoming artist');

        await settleSheet(t);
        expect(find.semantics.byLabel(from.title), findsNothing, reason: '$state settled outgoing');
        expect(find.semantics.byLabel(to.title), findsOne, reason: '$state settled incoming');
      }

      await checkSwitch('mini', _track(), _nextTrack());
      await open(t);
      await settleSheet(t);
      await checkSwitch('expanded', _nextTrack(), _track());

      // Rapid double switch keeps only the newest track in semantics while both older tracks fade.
      current.value = _nextTrack();
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      current.value = third;
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));

      expect(find.semantics.byLabel(_track().title), findsNothing, reason: 'rapid first title');
      expect(find.semantics.byLabel(_track().artist), findsNothing, reason: 'rapid first artist');
      expect(
        find.semantics.byLabel(_nextTrack().title),
        findsNothing,
        reason: 'rapid second title',
      );
      expect(
        find.semantics.byLabel(_nextTrack().artist),
        findsNothing,
        reason: 'rapid second artist',
      );
      expect(find.semantics.byLabel(third.title), findsOne, reason: 'rapid third title');
      expect(find.semantics.byLabel(third.artist), findsOne, reason: 'rapid third artist');

      await settleSheet(t);
    } finally {
      semantics.dispose();
    }
  });
}
