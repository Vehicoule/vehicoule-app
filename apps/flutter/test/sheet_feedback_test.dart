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

Track _track() => Track(id: 'feedback-loop', title: _title, artist: _artist, liked: false);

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
  Future<void> mount(WidgetTester t, {String? message}) async {
    await t.binding.setSurfaceSize(_size);
    addTearDown(() => t.binding.setSurfaceSize(null));
    await loadPlayerFonts(t);
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 17400, durationMs: 45000, advancing: true),
    );
    addTearDown(progress.dispose);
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
          child: PlayerSheet(
            tracks: sheetTracks(),
            current: _track(),
            playing: false,
            play: (_) => null,
            favorite: (_) => null,
            message: message,
            progress: progress,
            onToggle: () {},
            onLike: () {},
          ),
        ),
      ),
    );
    await t.pump();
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
}
