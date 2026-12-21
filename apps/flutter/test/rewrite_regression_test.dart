import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

const _portrait = Size(400, 890);
const _closedPoint = Offset(89, 776);

Future<({ValueNotifier<Position?> progress, List<PlaybackSeek> seeks})> _mountSheet(
  WidgetTester t, {
  Size size = _portrait,
  EdgeInsets padding = const EdgeInsets.only(top: 44, bottom: 24),
  List<Track>? tracks,
  Position? initialPosition,
  bool Function(PlaybackSeek seek)? admitSeek,
}) async {
  await t.binding.setSurfaceSize(size);
  addTearDown(() => t.binding.setSurfaceSize(null));
  await loadPlayerFonts(t);
  final catalog = tracks ?? sheetTracks();
  final current = ValueNotifier<Track>(catalog.first);
  addTearDown(current.dispose);
  final progress = ValueNotifier<Position?>(
    initialPosition ?? Position(positionMs: 17400, durationMs: 45000, advancing: false, loadId: 1),
  );
  addTearDown(progress.dispose);
  final seeks = <PlaybackSeek>[];
  await t.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.light),
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: MediaQueryData(
          disableAnimations: false,
          size: size,
          padding: padding,
          devicePixelRatio: 3,
        ),
        child: ValueListenableBuilder<Track>(
          valueListenable: current,
          builder: (_, track, _) => PlayerSheet(
            tracks: catalog,
            showDetails: true,
            current: track,
            playing: false,
            play: (next) =>
                () => current.value = next,
            favorite: (_) => null,
            progress: progress,
            lyrics: testSyncedLyrics(),
            onToggle: () {},
            onLike: () {},
            onSeek: (seek) {
              seeks.add(seek);
              if (admitSeek?.call(seek) ?? true) {
                seek.admit();
              }
            },
          ),
        ),
      ),
    ),
  );
  await t.pump();
  return (progress: progress, seeks: seeks);
}

void main() {
  testWidgets('PlaybackClock confirms late sample after timeout even for out-of-range seek', (
    t,
  ) async {
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 10000, durationMs: 45000, advancing: false, loadId: 7),
    );
    addTearDown(progress.dispose);
    final clock = PlaybackClock(vsync: t, progress: progress, active: true, trackId: 't-1');
    addTearDown(clock.dispose);

    // Request a seek beyond durationMs so _pending.targetMs clamps to 45000 while
    // seek.positionMs stays 999999.
    final seek = PlaybackSeek(clock, 999999);
    seek.admit();
    expect(clock.positionMs, 45000);

    // Wait past the 900 ms optimistic timeout so _pending clears while _unconfirmed stays.
    await t.pump(const Duration(milliseconds: 950));
    expect(clock.hasPendingSeek, isFalse);

    // Host confirms at clamped durationMs (45000). _unconfirmed must confirm and clear.
    progress.value = Position(positionMs: 45000, durationMs: 45000, advancing: false, loadId: 7);
    await t.pump();
    expect(
      seek.reject(),
      isFalse,
      reason: 'Confirmed seek at clamped duration must not remain rejectable after timeout',
    );
  });

  testWidgets('Lyrics tap within 4s resumes auto-follow only when seek is admitted', (t) async {
    var shouldAdmit = false;
    final state = await _mountSheet(
      t,
      size: const Size(400, 660),
      initialPosition: Position(positionMs: 1000, durationMs: 45000, advancing: false, loadId: 1),
      admitSeek: (_) => shouldAdmit,
    );

    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);
    await t.tap(find.byIcon(Icons.lyrics_outlined));
    await settleSheet(t);

    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    final scroll = t.widget<SingleChildScrollView>(scrollFinder).controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(80));

    // User manually scrolls down, suspending auto-follow for 4 s.
    await t.drag(scrollFinder, const Offset(0, -140));
    await t.pumpAndSettle();
    final manualOffset = scroll.offset;
    expect(manualOffset, greaterThan(40));

    // Within 4 s, tap a lyric line while the shell REJECTS the seek (stale gesture).
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(find.text('At the end of the pier'));
    await t.pumpAndSettle();
    expect(state.seeks, hasLength(1));
    expect(scroll.offset, closeTo(manualOffset, 0.5));

    // Subsequent progress update still must not yank manual scroll while rejected.
    state.progress.value = Position(
      positionMs: 43000,
      durationMs: 45000,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();
    expect(scroll.offset, closeTo(manualOffset, 0.5));

    // Now tap an earlier line while the shell ADMITS the seek (< 4 s after manual scroll).
    shouldAdmit = true;
    await t.pump(const Duration(milliseconds: 200));
    final firstVisible = find.text('An upside-down town');
    expect(firstVisible.hitTestable(), findsOneWidget);
    await t.tap(firstVisible);
    await t.pumpAndSettle();
    expect(state.seeks, hasLength(2));

    // Confirm the admitted seek so PlaybackClock leaves its confirmation window,
    // then verify auto-follow immediately tracks a new host sample to the top line.
    state.progress.value = Position(
      positionMs: state.seeks.last.positionMs,
      durationMs: 45000,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();
    final afterTapOffset = scroll.offset;

    state.progress.value = Position(
      positionMs: 1000,
      durationMs: 45000,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();
    expect(
      scroll.offset,
      lessThan(afterTapOffset - 20),
      reason: 'An admitted lyric tap within 4 s must resume auto-follow immediately',
    );
  });

  testWidgets('Active lyric line scrolls clear of ShaderMask edge fade bands', (t) async {
    final state = await _mountSheet(
      t,
      size: const Size(400, 680),
      initialPosition: Position(positionMs: 1000, durationMs: 45000, advancing: false, loadId: 1),
    );

    await t.tap(find.bySemanticsLabel('Open player'));
    await settleSheet(t);
    await t.tap(find.byIcon(Icons.lyrics_outlined));
    await settleSheet(t);

    final scrollFinder = find.byKey(const ValueKey('lyrics-scroll'));
    final viewportRect = t.getRect(scrollFinder);
    final clearTop = viewportRect.top + viewportRect.height * 0.14;
    final clearBottom = viewportRect.top + viewportRect.height * 0.84;

    const lines = [
      'When the evening falls',
      'All the harbour lights',
      'Draw across the water',
      'An upside-down town',
      'We walk up the quay',
      'Losing track of time',
      'At the end of the pier',
      'A little daylight stays',
    ];
    int? fadeBandIndex;
    for (var i = 1; i < lines.length - 1; i++) {
      final rect = t.getRect(find.text(lines[i]));
      if (rect.top < viewportRect.bottom && rect.bottom > clearBottom) {
        fadeBandIndex = i;
        break;
      }
    }
    expect(
      fadeBandIndex,
      isNotNull,
      reason: 'Expected a lyric line intersecting the bottom 16% ShaderMask fade band',
    );

    final targetMs = ((fadeBandIndex! * 45000) / lines.length).ceil() + 500;
    state.progress.value = Position(
      positionMs: targetMs,
      durationMs: 45000,
      advancing: false,
      loadId: 1,
    );
    await t.pumpAndSettle();

    final settledRect = t.getRect(find.text(lines[fadeBandIndex]));
    expect(
      settledRect.top,
      greaterThanOrEqualTo(clearTop - 1),
      reason: 'Active lyric line must settle below the top 14% fade band',
    );
    expect(
      settledRect.bottom,
      lessThanOrEqualTo(clearBottom + 1),
      reason: 'Active lyric line must settle above the bottom 16% fade band',
    );
  });

  testWidgets(
    'Resting portrait queue preserves 2 dp grouped card gap and stable G2 opener wrapper',
    (t) async {
      final catalog = sheetTracks();
      await _mountSheet(t, tracks: catalog);
      await t.tapAt(_closedPoint);
      await settleSheet(t);

      final list = find.byType(ListView).last;
      final firstTitle = find.descendant(of: list, matching: find.text(catalog[1].title));
      final secondTitle = find.descendant(of: list, matching: find.text(catalog[2].title));
      final firstCard = find.ancestor(of: firstTitle, matching: find.byType(Material)).first;
      final secondCard = find.ancestor(of: secondTitle, matching: find.byType(Material)).first;
      final gap = t.getRect(secondCard).top - t.getRect(firstCard).bottom;
      expect(
        gap,
        closeTo(AppSpace.groupGap, 0.5),
        reason: 'Resting portrait queue preview must keep the 2 dp grouped gap between cards',
      );

      // The peeking opener must use a G2 RoundedSuperellipseBorder, not a sharp rectangle.
      final openerInkWell = find.ancestor(of: secondTitle, matching: find.byType(InkWell)).first;
      expect(
        t.widget<InkWell>(openerInkWell).customBorder,
        isA<RoundedSuperellipseBorder>(),
        reason: 'Peeking queue opener InkWell must clip ripples to a G2 superellipse',
      );

      // Starting a small upward drag (leaving rowsSettled) must NOT unmount the InkWell
      // by swapping it out for a raw GestureDetector mid-interaction.
      final openerElement = t.element(openerInkWell);
      final drag = await t.startGesture(t.getCenter(find.byKey(const ValueKey('sheet-artwork'))));
      await drag.moveBy(const Offset(0, -16));
      await t.pump();
      expect(
        openerElement.mounted,
        isTrue,
        reason: 'Peeking queue opener InkWell must stay mounted when rowsSettled toggles',
      );
      await drag.cancel();
      await settleSheet(t);
    },
  );

  testWidgets('Option 1 preserves Up next opener when remaining == 1 and in compact/landscape', (
    t,
  ) async {
    final twoTracks = sheetTracks().take(2).toList();
    await _mountSheet(t, tracks: twoTracks);
    await t.tapAt(_closedPoint);
    await settleSheet(t);
    expect(
      find.text('Up next'),
      findsOneWidget,
      reason: 'When remaining == 1, Up next must remain visible as the accessible 48 dp opener',
    );

    await _mountSheet(
      t,
      size: const Size(800, 360),
      padding: const EdgeInsets.only(left: 24, right: 24, bottom: 16),
    );
    await t.tapAt(Offset(89, 360 - 16 - 56 - 34));
    await settleSheet(t);
    expect(
      find.text('Up next'),
      findsOneWidget,
      reason: 'Landscape split layout must preserve the Up next heading',
    );
  });

  testWidgets(
    'Edge tuck interior rows skip paint and semantics ticks on fractional viewport height',
    (t) async {
      // 2671 / 3 = 890.3333333333334 triggers IEEE-754 1-ULP drift in (window.height + header)
      // on fractional scroll offsets (such as any real touch drag/fling).
      const fractionalSize = Size(400, 2671 / 3);
      await t.binding.setSurfaceSize(fractionalSize);
      addTearDown(() => t.binding.setSurfaceSize(null));
      await loadPlayerFonts(t);
      final semantics = t.ensureSemantics();
      try {
        final tracks = playerTracks();
        await t.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: playerTheme(Brightness.light),
            locale: const Locale('en'),
            supportedLocales: const [Locale('en'), Locale('fr')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: MediaQuery(
              data: const MediaQueryData(
                disableAnimations: true,
                size: fractionalSize,
                padding: EdgeInsets.only(top: 44.3, bottom: 24),
                devicePixelRatio: 3,
              ),
              child: DefaultAssetBundle(
                bundle: ArtworkBundle(),
                child: CompactShell(
                  tracks: tracks,
                  current: tracks[5],
                  playing: false,
                  play: (_) => () {},
                  favorite: (_) => () {},
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();

        final scroll = t
            .widget<CustomScrollView>(
              find.byWidgetPredicate(
                (w) => w is CustomScrollView && w.scrollDirection == Axis.vertical,
              ),
            )
            .controller!;
        // Sweep fractional scroll offsets across a 1 dp drag so y hits IEEE-754 1-ULP
        // rounding in `(viewport.height - y) - (header - y) + header != viewport.height`.
        var paintTicks = 0;
        var semanticsTicks = 0;
        for (var step = 0; step < 8; step++) {
          final base = 180.0 + step * 0.13;
          scroll.jumpTo(base);
          await t.pumpAndSettle();

          final interiorBoundaries = <RenderObject>[];
          for (final track in tracks) {
            final tileFinder = find.ancestor(
              of: find.text(track.title),
              matching: find.byType(ListTile),
            );
            if (tileFinder.evaluate().isEmpty) continue;
            final rect = t.getRect(tileFinder.first);
            if (rect.top > 280 && rect.bottom < fractionalSize.height - 220) {
              RenderObject? ro = t.renderObject(tileFinder.first);
              while (ro != null && !ro.runtimeType.toString().contains('Edge')) {
                ro = ro.parent;
              }
              while (ro != null && !ro.isRepaintBoundary) {
                ro = ro.parent;
              }
              if (ro != null) interiorBoundaries.add(ro);
            }
          }
          expect(
            interiorBoundaries,
            isNotEmpty,
            reason: 'Expected interior rows inside per-item RepaintBoundary',
          );

          scroll.jumpTo(base + 1.0);
          for (final boundary in interiorBoundaries) {
            if (boundary.debugNeedsPaint) paintTicks++;
            if (boundary.debugNeedsSemanticsUpdate) semanticsTicks++;
          }
        }
        expect(
          paintTicks,
          0,
          reason: 'Interior edge tuck rows must not dirty their RepaintBoundary on fractional viewport height scroll',
        );
        expect(
          semanticsTicks,
          0,
          reason: 'Interior edge tuck rows must not markNeedsSemanticsUpdate on fractional viewport height scroll',
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Lyrics layer excludes semantics and focus during mid-open and mid-close transitions',
    (t) async {
      await _mountSheet(t, size: const Size(400, 890));
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);

      FocusNode lyricsLayerFocus() =>
          Focus.of(t.element(find.byKey(const ValueKey('lyrics-scroll'))));
      FocusNode firstLyricFocus() => Focus.of(t.element(find.text('When the evening falls')));

      // Start opening lyrics and inspect mid-transition while mounted (f.words > 0.05 && < 1.0).
      await t.tap(find.text('Lyrics'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const ValueKey('lyrics-layer')), findsOneWidget);
      expect(find.semantics.byLabel('When the evening falls'), findsNothing);
      expect(lyricsLayerFocus().descendantsAreFocusable, isFalse);
      firstLyricFocus().requestFocus();
      await t.pump();
      expect(firstLyricFocus().hasPrimaryFocus, isFalse);

      // Once settled open, lyrics are exposed to both assistive tech and keyboard focus.
      await settleSheet(t);
      expect(find.semantics.byLabel('When the evening falls'), findsOneWidget);
      expect(lyricsLayerFocus().descendantsAreFocusable, isTrue);
      firstLyricFocus().requestFocus();
      await t.pump();
      expect(firstLyricFocus().hasPrimaryFocus, isTrue);

      // Start closing lyrics and verify semantics and focus are immediately excluded mid-transition.
      await t.tap(find.byTooltip('Collapse'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const ValueKey('lyrics-layer')), findsOneWidget);
      expect(find.semantics.byLabel('When the evening falls'), findsNothing);
      expect(lyricsLayerFocus().descendantsAreFocusable, isFalse);
      expect(firstLyricFocus().hasPrimaryFocus, isFalse);
      firstLyricFocus().requestFocus();
      await t.pump();
      expect(firstLyricFocus().hasPrimaryFocus, isFalse);
      await settleSheet(t);
    },
  );
}
