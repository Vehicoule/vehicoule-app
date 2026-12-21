import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'playback_clock_test_support.dart';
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
    ValueNotifier<Position?>? progressNotifier,
    ValueChanged<int>? onSeek,
    bool showDetails = true,
  }) async {
    await t.binding.setSurfaceSize(_size);
    addTearDown(() => t.binding.setSurfaceSize(null));
    await loadPlayerFonts(t);
    final current = ValueNotifier<Track>(initialTrack ?? _track());
    addTearDown(current.dispose);
    final progress =
        progressNotifier ??
        ValueNotifier<Position?>(Position(positionMs: 17400, durationMs: 45000, advancing: true));
    if (progressNotifier == null) addTearDown(progress.dispose);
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
              showDetails: showDetails,
              current: track,
              playing: false,
              play: (next) =>
                  () => current.value = next,
              favorite: (_) => null,
              message: message,
              progress: progress,
              lyrics: testSyncedLyrics(),
              onToggle: () {},
              onLike: () {},
              onSeek: onSeek == null ? null : acceptSeeks(onSeek),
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
    final feed = t
        .widget<CustomScrollView>(
          find.byWidgetPredicate(
            (w) => w is CustomScrollView && w.scrollDirection == Axis.vertical,
          ),
        )
        .controller!;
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

  for (final details in [true, false]) {
    testWidgets('Mini player omits invisible controls from semantics, details=$details', (t) async {
      final catalog = [_track(), _nextTrack(), ...sheetTracks()];
      await mount(t, tracks: catalog, initialTrack: catalog.first, showDetails: details);
      const transport = ['Collapse', 'Previous', 'Next'];
      const extras = ['Add to playlist', 'Download'];
      void verify(bool expanded) {
        for (final name in [...transport, ...extras]) {
          final spoken = find.semantics.byPredicate((node) {
            final data = node.getSemanticsData();
            return data.label == name || data.tooltip == name;
          });
          if (expanded && (details || transport.contains(name))) {
            expect(spoken, findsOneWidget, reason: name);
            expect(
              spoken.evaluate().single.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
              reason: name,
            );
          } else {
            expect(spoken, findsNothing, reason: name);
          }
        }
      }

      verify(false);
      await open(t);
      await t.pump(const Duration(milliseconds: 16));
      verify(false);
      await settleSheet(t);
      verify(true);
      await t.tap(find.byTooltip('Collapse'));
      await settleSheet(t);
      verify(false);
    });
  }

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
            e.findAncestorWidgetOfExactType<CustomScrollView>() == null &&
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

  testWidgets('Repeat and Shuffle share circular rest and active squircle shapes', (t) async {
    final semantics = t.ensureSemantics();
    try {
      await mount(t);
      await open(t);
      await settleSheet(t);

      double buttonRadius(Finder button) {
        final shape =
            t.widget<IconButton>(button).style!.shape!.resolve(const {})
                as RoundedSuperellipseBorder;
        return shape.borderRadius.resolve(TextDirection.ltr).topLeft.x;
      }

      final shuffleFinder = find.ancestor(
        of: find.byIcon(Icons.shuffle_rounded),
        matching: find.byType(IconButton),
      );
      final repeatOffFinder = find.ancestor(
        of: find.byIcon(Icons.repeat_rounded),
        matching: find.byType(IconButton),
      );

      // Both mode actions start circular.
      expect(buttonRadius(shuffleFinder), closeTo(24, 0.1));
      expect(buttonRadius(repeatOffFinder), closeTo(24, 0.1));

      // Both presses tighten the resting radius.
      final holdRepeat = await t.startGesture(t.getCenter(repeatOffFinder));
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(buttonRadius(repeatOffFinder), lessThan(19));
      await holdRepeat.cancel();
      await settleSheet(t);

      final holdShuffle = await t.startGesture(t.getCenter(shuffleFinder));
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(buttonRadius(shuffleFinder), lessThan(19));
      await holdShuffle.cancel();
      await settleSheet(t);

      // Cycle Repeat: off -> all -> one -> off.
      expect(
        t.getSemantics(find.byTooltip('Repeat')),
        isSemantics(tooltip: 'Repeat', isButton: true, isSelected: false, hasSelectedState: true),
      );
      await t.tap(find.byTooltip('Repeat'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Repeat all'), findsOneWidget);
      expect(find.byIcon(Icons.repeat_rounded), findsOneWidget);
      expect(
        t.getSemantics(find.byTooltip('Repeat all')),
        isSemantics(
          tooltip: 'Repeat all',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
        ),
      );
      expect(buttonRadius(repeatOffFinder), closeTo(14, 0.1));

      await t.tap(find.byTooltip('Repeat all'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Repeat one'), findsOneWidget);
      expect(find.byIcon(Icons.repeat_one_rounded), findsOneWidget);
      final repeatOneFinder = find.ancestor(
        of: find.byIcon(Icons.repeat_one_rounded),
        matching: find.byType(IconButton),
      );
      expect(
        t.getSemantics(find.byTooltip('Repeat one')),
        isSemantics(
          tooltip: 'Repeat one',
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
        ),
      );
      expect(buttonRadius(repeatOneFinder), closeTo(14, 0.1));

      await t.tap(find.byTooltip('Repeat one'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Repeat'), findsOneWidget);
      expect(find.byIcon(Icons.repeat_rounded), findsOneWidget);
      expect(buttonRadius(repeatOffFinder), closeTo(24, 0.1));

      // Toggle Shuffle to selected rounded square (14).
      await t.tap(find.byTooltip('Shuffle'));
      await t.pumpAndSettle();
      expect(buttonRadius(shuffleFinder), closeTo(14, 0.1));
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Lyrics button flies continuously without fading out and morphs into active toggle', (
    t,
  ) async {
    await mount(t);
    await open(t);
    await settleSheet(t);

    final button = find.ancestor(of: find.text('Lyrics'), matching: find.byType(FilledButton));
    final startCenter = t.getCenter(button);
    expect(find.byIcon(Icons.lyrics_outlined), findsOneWidget);
    expect(find.byIcon(Icons.lyrics_rounded), findsNothing);

    await t.tap(button);
    await t.pump();

    var sawMidFlight = false;
    for (var frame = 0; frame < 36; frame++) {
      await t.pump(const Duration(milliseconds: 12));
      final opacities = t.widgetList<FadeTransition>(
        find.ancestor(of: button, matching: find.byType(FadeTransition)),
      );
      expect(opacities, isNotEmpty);
      expect(
        opacities.every((o) => o.opacity.value > 0.99),
        isTrue,
        reason: 'Lyrics chip faded out at frame $frame',
      );
      final center = t.getCenter(button);
      if (center.dx > startCenter.dx + 20 &&
          center.dx < _size.width - 100 &&
          center.dy < startCenter.dy - 40) {
        sawMidFlight = true;
      }
    }
    expect(sawMidFlight, isTrue, reason: 'Lyrics button should fly continuously across frames');

    await settleSheet(t);
    final endCenter = t.getCenter(button);
    expect(endCenter.dx, greaterThan(startCenter.dx + 150));
    expect(endCenter.dy, lessThan(110));
    expect(find.byIcon(Icons.lyrics_rounded), findsOneWidget);
    expect(find.byTooltip('Close lyrics'), findsOneWidget);

    await t.tap(find.byTooltip('Close lyrics'));
    await settleSheet(t);
    expect(t.getCenter(button).dy, closeTo(startCenter.dy, 0.5));
    expect(find.byIcon(Icons.lyrics_outlined), findsOneWidget);
  });

  testWidgets(
    'Synced lyrics view fades edges, seeks on tap, suspends follow on scroll, and blurs artwork only when open',
    (t) async {
      final progress = ValueNotifier<Position?>(
        Position(positionMs: 17400, durationMs: 45000, advancing: false),
      );
      addTearDown(progress.dispose);
      final seeks = <int>[];
      await mount(t, progressNotifier: progress, onSeek: seeks.add);
      await open(t);
      await settleSheet(t);

      // Zero blur cost when lyrics are closed.
      expect(t.widget<ImageFiltered>(find.byType(ImageFiltered)).enabled, isFalse);

      await t.tap(find.text('Lyrics'));
      await settleSheet(t);

      expect(t.widget<ImageFiltered>(find.byType(ImageFiltered)).enabled, isTrue);
      final mask = t.widget<ShaderMask>(
        find.ancestor(
          of: find.byKey(const ValueKey('lyrics-scroll')),
          matching: find.byType(ShaderMask),
        ),
      );
      expect(mask.blendMode, BlendMode.dstIn);

      AnimatedDefaultTextStyle lineStyle(String text) => t.widget<AnimatedDefaultTextStyle>(
        find.ancestor(of: find.text(text), matching: find.byType(AnimatedDefaultTextStyle)).first,
      );

      // 17400 / 45000 * 8 = 3.09 -> line 3 ("An upside-down town") is active;
      // line 0 ("When the evening falls") is past; line 6 ("At the end of the pier") is upcoming.
      final activeLine = lineStyle('An upside-down town').style;
      final pastLine = lineStyle('When the evening falls').style;
      final upcomingLine = lineStyle('At the end of the pier').style;
      expect(activeLine.fontWeight, FontWeight.w800);
      expect(pastLine.fontWeight, FontWeight.w500);
      expect(upcomingLine.fontWeight, FontWeight.w600);
      expect(activeLine.color!.a, closeTo(1.0, 0.02));
      expect(upcomingLine.color!.a, greaterThan(pastLine.color!.a + 0.25));

      // Tapping a lyric line seeks to its timestamp and activates it.
      await t.tap(find.text('At the end of the pier'));
      await t.pumpAndSettle();
      expect(seeks, [33750]);
      expect(lineStyle('At the end of the pier').style.fontWeight, FontWeight.w800);
      expect(lineStyle('An upside-down town').style.fontWeight, FontWeight.w500);

      // Progress updates move the active line automatically.
      progress.value = Position(positionMs: 1000, durationMs: 45000, advancing: false);
      await t.pumpAndSettle();
      expect(lineStyle('When the evening falls').style.fontWeight, FontWeight.w800);

      // Manual scroll suspends auto-follow without crashing or fighting the user.
      final list = find.byKey(const ValueKey('lyrics-scroll'));
      await t.drag(list, const Offset(0, -80));
      await t.pump();
      final manualOffset = t.widget<SingleChildScrollView>(list).controller!.offset;
      progress.value = Position(positionMs: 42000, durationMs: 45000, advancing: false);
      await t.pumpAndSettle();
      expect(lineStyle('A little daylight stays').style.fontWeight, FontWeight.w800);
      expect(t.widget<SingleChildScrollView>(list).controller!.offset, closeTo(manualOffset, 0.5));

      // Closing lyrics unmounts blur and listeners cleanly.
      await t.tap(find.byTooltip('Close lyrics'));
      await settleSheet(t);
      expect(t.widget<ImageFiltered>(find.byType(ImageFiltered)).enabled, isFalse);
      expect(find.text('When the evening falls'), findsNothing);
    },
  );

  testWidgets('Portrait queue keeps Up next hidden and transitions cleanly into lyrics', (t) async {
    final catalog = [_track(), _nextTrack(), ...sheetTracks()];
    await mount(t, tracks: catalog, initialTrack: catalog.first);
    await open(t);
    await settleSheet(t);

    // Up next header is hidden at rest; queue preview starts right below the action row.
    expect(find.text('Up next'), findsNothing);
    final lyricsButton = find.ancestor(
      of: find.text('Lyrics'),
      matching: find.byType(FilledButton),
    );
    final restingLyricsRect = t.getRect(lyricsButton);
    final listTop = t.getRect(find.byType(ListView).last).top;
    expect(listTop - restingLyricsRect.bottom, closeTo(12, 1));

    // Tapping the peeking second track opens the queue while keeping Up next absent and Lyrics in place.
    final list = find.byType(ListView).last;
    await t.tapAt(t.getCenter(find.descendant(of: list, matching: find.text(catalog[2].title))));
    await settleSheet(t);
    expect(find.text('Up next'), findsNothing);
    expect(lyricsButton, findsOneWidget);
    final queueLyricsRect = t.getRect(lyricsButton);
    expect(queueLyricsRect.top, lessThan(restingLyricsRect.top - 100));
    expect(
      queueLyricsRect.center.dy,
      closeTo(t.getCenter(find.byIcon(Icons.shuffle_rounded)).dy, 1),
    );
    expect(t.getRect(list).top - queueLyricsRect.bottom, closeTo(12, 1));

    // Scroll queue, then tap Lyrics directly from expanded queue: button must glide up without dipping.
    await t.drag(list, const Offset(0, -160));
    await settleSheet(t);
    expect(t.widget<ListView>(list).controller!.offset, greaterThan(0));

    await t.tap(lyricsButton);
    await t.pump();
    var prevTop = queueLyricsRect.top;
    var sawMidFlight = false;
    for (var frame = 0; frame < 12; frame++) {
      await t.pump(const Duration(milliseconds: 16));
      final top = t.getRect(lyricsButton).top;
      expect(top, lessThanOrEqualTo(prevTop + 0.5));
      if (top < queueLyricsRect.top - 20 && top > 100) sawMidFlight = true;
      prevTop = top;
    }
    expect(sawMidFlight, isTrue);
    await settleSheet(t);
    expect(find.text('When the evening falls'), findsOneWidget);
    expect(find.byIcon(Icons.lyrics_rounded), findsOneWidget);
    expect(find.text('Up next'), findsNothing);

    // Closing lyrics returns to the resting player; re-opening queue and tapping collapse also returns to rest.
    await t.tap(find.byTooltip('Close lyrics'));
    await settleSheet(t);
    expect(find.text('Up next'), findsNothing);
    await t.tapAt(t.getCenter(find.descendant(of: list, matching: find.text(catalog[2].title))));
    await settleSheet(t);
    expect(t.widget<ListView>(list).controller!.offset, 0);
    await t.tap(find.byTooltip('Collapse'));
    await settleSheet(t);
    expect(find.text('Up next'), findsNothing);
    expect(t.getRect(lyricsButton).top, closeTo(restingLyricsRect.top, 1));
  });

  testWidgets('sheet surface, artwork, and header toggles stay continuously G2 and concentric', (
    t,
  ) async {
    await mount(t);

    // Mid-opening motion keeps G2 superellipse on both sheet-surface and sheet-artwork.
    final drag = await t.startGesture(t.getCenter(find.byKey(const ValueKey('sheet-surface'))));
    await drag.moveBy(const Offset(0, -40));
    await t.pump();
    final surfaceBox = t.widget<DecoratedBox>(
      find.descendant(
        of: find.byKey(const ValueKey('sheet-surface')),
        matching: find.byType(DecoratedBox),
      ),
    );
    expect((surfaceBox.decoration as ShapeDecoration).shape, isA<RoundedSuperellipseBorder>());
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('sheet-artwork')),
        matching: find.byType(ClipRSuperellipse),
      ),
      findsOneWidget,
    );
    await drag.cancel();
    await settleSheet(t);

    // Expanded headerToggles capsule uses G2 radius 27 with 3 dp padding around 24 dp buttons.
    await open(t);
    await settleSheet(t);
    final playlistButton = find.ancestor(
      of: find.byTooltip('Add to playlist'),
      matching: find.byType(IconButton),
    );
    final capsuleBox = t.widget<DecoratedBox>(
      find.ancestor(of: playlistButton, matching: find.byType(DecoratedBox)).first,
    );
    final capsuleShape =
        (capsuleBox.decoration as ShapeDecoration).shape as RoundedSuperellipseBorder;
    final innerShape =
        t.widget<IconButton>(playlistButton).style!.shape!.resolve(const {})
            as RoundedSuperellipseBorder;
    expect(capsuleShape.borderRadius.resolve(TextDirection.ltr).topLeft.x, closeTo(27, 0.01));
    expect(innerShape.borderRadius.resolve(TextDirection.ltr).topLeft.x, closeTo(24, 0.01));
  });
}
