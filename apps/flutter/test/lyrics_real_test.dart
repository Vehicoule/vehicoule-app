import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/lyrics_pane.dart';
import 'package:vehicoule/player/lyrics_timing.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

void main() {
  group('LyricsTiming parser', () {
    test('sorts repeated timestamps, applies offset, and keeps inline brackets', () {
      final lines = parseTimedLyrics('''
[00:30.2]Coda
[00:01.50][00:14]Refrain
[ar:Artist]
[00:04.007]Words [01:00] in lyrics
[offset:-250]
''');
      expect(lines.map((l) => l.positionMs).toList(), [1250, 3757, 13750, 29950]);
      expect(lines.map((l) => l.text).toList(), [
        'Refrain',
        'Words [01:00] in lyrics',
        'Refrain',
        'Coda',
      ]);
      expect(activeLyricIndexAt(lines, 1249), -1);
      expect(activeLyricIndexAt(lines, 1250), 0);
      expect(activeLyricIndexAt(lines, 20000), 2);
      expect(activeLyricIndexAt(lines, 30000), 3);
      expect(activeLyricIndexAt(const [], 1000), -1);
    });

    test('skips invalid timestamps, keeps timed breaks, and preserves tie order', () {
      expect(parseTimedLyrics('No timestamp\n[00:60]Invalid'), isEmpty);
      final lines = parseTimedLyrics('[00:00.2]First\n[00:01]\n[offset:-500]');
      expect(lines, const [
        TimedLyric(positionMs: 0, text: 'First'),
        TimedLyric(positionMs: 500, text: ''),
      ]);

      final tied = parseTimedLyrics('[00:05:10]Alpha\n[00:05.10]Beta');
      expect(tied, const [
        TimedLyric(positionMs: 5100, text: 'Alpha'),
        TimedLyric(positionMs: 5100, text: 'Beta'),
      ]);
    });
  });

  group('SyncedLyricsView states and real LRC timestamps', () {
    Future<({ValueNotifier<Position?> progress, List<PlaybackSeek> seeks})> mountView(
      WidgetTester t, {
      required LyricsResult? lyrics,
      bool loading = false,
      VoidCallback? onRetry,
      int initialPositionMs = 0,
      int durationMs = 60000,
      Locale locale = const Locale('en'),
    }) async {
      await loadPlayerFonts(t);
      final progress = ValueNotifier<Position?>(
        Position(
          positionMs: initialPositionMs,
          durationMs: durationMs,
          advancing: false,
          loadId: 1,
        ),
      );
      addTearDown(progress.dispose);
      final clock = PlaybackClock(vsync: t, progress: progress, active: true, trackId: 't1');
      addTearDown(clock.dispose);
      final seeks = <PlaybackSeek>[];

      await t.pumpWidget(
        MaterialApp(
          theme: playerTheme(Brightness.dark),
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 320,
              child: SyncedLyricsView(
                lyrics: lyrics,
                loading: loading,
                onRetry: onRetry,
                seekEpoch: 0,
                progress: progress,
                clock: clock,
                words: 1,
                settled: true,
                dragging: false,
                short: false,
                reduced: true,
                baseStyle: const TextStyle(fontFamily: 'Google Sans Flex', fontSize: 24),
                onSeek: (seek) {
                  seeks.add(seek);
                  seek.admit();
                },
              ),
            ),
          ),
        ),
      );
      await t.pump();
      return (progress: progress, seeks: seeks);
    }

    testWidgets('tracks non-uniform LRC timestamps, intro before first line, and timed breaks', (
      t,
    ) async {
      final lrc = LyricsResult(
        status: LyricsStatus.text,
        synced: '[00:05.00]Intro verse\n[00:12.50]\n[00:42.25]Late chorus',
      );
      final state = await mountView(t, lyrics: lrc, initialPositionMs: 2000);

      AnimatedDefaultTextStyle styleOf(String text) => t.widget<AnimatedDefaultTextStyle>(
        find.ancestor(of: find.text(text), matching: find.byType(AnimatedDefaultTextStyle)).first,
      );

      // Before first timestamp (2000 < 5000): both lines are upcoming (w600).
      expect(styleOf('Intro verse').style.fontWeight, FontWeight.w600);
      expect(styleOf('Late chorus').style.fontWeight, FontWeight.w600);

      // Inside first line (6000 ms).
      state.progress.value = Position(
        positionMs: 6000,
        durationMs: 60000,
        advancing: false,
        loadId: 1,
      );
      await t.pump();
      expect(styleOf('Intro verse').style.fontWeight, FontWeight.w800);
      expect(styleOf('Late chorus').style.fontWeight, FontWeight.w600);

      // During empty timed break at 12.5s (20000 ms): Intro is past (w500), Chorus still upcoming (w600).
      state.progress.value = Position(
        positionMs: 20000,
        durationMs: 60000,
        advancing: false,
        loadId: 1,
      );
      await t.pump();
      expect(styleOf('Intro verse').style.fontWeight, FontWeight.w500);
      expect(styleOf('Late chorus').style.fontWeight, FontWeight.w600);

      // Tap Late chorus -> seeks to exact LRC timestamp 42250 ms.
      await t.tap(find.text('Late chorus'));
      await t.pump();
      expect(state.seeks.single.positionMs, 42250);
      expect(styleOf('Late chorus').style.fontWeight, FontWeight.w800);
    });

    testWidgets('falls back to plain lyrics without tap-to-seek when synced is invalid or absent', (
      t,
    ) async {
      final state = await mountView(
        t,
        lyrics: LyricsResult(
          status: LyricsStatus.text,
          plain: 'First plain line\n\nSecond plain line',
          synced: 'Not valid LRC',
        ),
      );
      expect(find.text('First plain line'), findsOneWidget);
      expect(find.text('Second plain line'), findsOneWidget);
      await t.tap(find.text('Second plain line'));
      await t.pump();
      expect(state.seeks, isEmpty);
    });

    testWidgets(
      'renders localized loading, instrumental, offline, unavailable, and failed states',
      (t) async {
        // Loading (FR)
        await mountView(t, lyrics: null, loading: true, locale: const Locale('fr'));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Chargement des paroles…'), findsOneWidget);

        // Instrumental (EN)
        await mountView(t, lyrics: LyricsResult(status: LyricsStatus.instrumental));
        expect(find.text('Instrumental'), findsOneWidget);
        expect(find.text('Try again'), findsNothing);

        // Unavailable (FR)
        await mountView(
          t,
          lyrics: LyricsResult(status: LyricsStatus.unavailable),
          locale: const Locale('fr'),
        );
        expect(find.text('Aucune parole disponible'), findsOneWidget);
        expect(find.text('Réessayer'), findsNothing);

        // Offline with retry (EN)
        var retries = 0;
        await mountView(
          t,
          lyrics: LyricsResult(status: LyricsStatus.offline),
          onRetry: () => retries++,
        );
        expect(find.text('Lyrics unavailable offline'), findsOneWidget);
        await t.tap(find.text('Try again'));
        await t.pump();
        expect(retries, 1);

        // Failed with retry (FR)
        await mountView(
          t,
          lyrics: LyricsResult(status: LyricsStatus.failed),
          onRetry: () => retries++,
          locale: const Locale('fr'),
        );
        expect(find.text('Impossible de charger les paroles'), findsOneWidget);
        await t.tap(find.text('Réessayer'));
        await t.pump();
        expect(retries, 2);
      },
    );
  });

  group('PlaybackShell real lyrics lifecycle', () {
    testWidgets('fetches on demand, caches per track, discards stale replies, and retries errors', (
      t,
    ) async {
      t.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(400, 890)
        ..padding = const FakeViewPadding(top: 44, bottom: 24);
      addTearDown(t.view.reset);
      await loadPlayerFonts(t);

      final tracks = sheetTracks(count: 3);
      final events = StreamController<PlaybackEvent>.broadcast(sync: true);
      addTearDown(events.close);

      final requested = <String>[];
      var pending = <String, Completer<LyricsResult?>>{};
      Future<LyricsResult?> readLyrics(String mediaId) {
        requested.add(mediaId);
        final completer = Completer<LyricsResult?>();
        pending[mediaId] = completer;
        return completer.future;
      }

      await t.pumpWidget(
        MaterialApp(
          theme: playerTheme(Brightness.light),
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('fr')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: PlaybackShell(
            events: events.stream,
            send: (_) async => null,
            readLyrics: readLyrics,
          ),
        ),
      );
      events.add(Connection(ready: true));
      events.add(
        Player(
          selected: true,
          playing: false,
          seekable: true,
          track: tracks[0],
          choices: tracks,
          loadId: 1,
        ),
      );
      events.add(Position(loadId: 1, positionMs: 1000, durationMs: 60000, advancing: false));
      await t.pumpAndSettle();

      // Not fetched before lyrics pane is opened.
      expect(requested, isEmpty);

      // Open player and open lyrics -> triggers on-demand fetch for track 0.
      await t.tap(find.bySemanticsLabel('Open player'));
      await settleSheet(t);
      await t.tap(find.text('Lyrics'));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(requested, [tracks[0].id]);
      expect(find.text('Loading lyrics…'), findsOneWidget);

      // Track switches to track 1 while track 0 lyrics fetch is still in flight.
      final staleCompleter = pending[tracks[0].id]!;
      events.add(
        Player(
          selected: true,
          playing: false,
          seekable: true,
          track: tracks[1],
          choices: tracks,
          loadId: 2,
        ),
      );
      events.add(Position(loadId: 2, positionMs: 1000, durationMs: 60000, advancing: false));
      await t.pump();
      await t.pump();
      expect(requested, [tracks[0].id, tracks[1].id]);

      // Complete stale track 0 response -> must be ignored.
      staleCompleter.complete(
        LyricsResult(status: LyricsStatus.text, synced: '[00:00.00]Stale track zero line'),
      );
      await t.pump();
      expect(find.text('Stale track zero line'), findsNothing);
      expect(find.text('Loading lyrics…'), findsOneWidget);

      // Complete track 1 with offline error -> shows offline + Retry.
      pending[tracks[1].id]!.complete(LyricsResult(status: LyricsStatus.offline));
      await t.pumpAndSettle();
      expect(find.text('Lyrics unavailable offline'), findsOneWidget);

      // Tap Retry -> re-fetches track 1 and completes with real synced lyrics.
      await t.tap(find.text('Try again'));
      await t.pump();
      expect(requested, [tracks[0].id, tracks[1].id, tracks[1].id]);
      pending[tracks[1].id]!.complete(
        LyricsResult(status: LyricsStatus.text, synced: '[00:00.00]Fresh track one line'),
      );
      await t.pumpAndSettle();
      expect(find.text('Fresh track one line'), findsOneWidget);

      // Close and re-open lyrics for same track 1 -> uses cache (no extra fetch).
      await t.tap(find.byTooltip('Close lyrics'));
      await settleSheet(t);
      await t.tap(find.text('Lyrics'));
      await settleSheet(t);
      expect(requested, [tracks[0].id, tracks[1].id, tracks[1].id]);
      expect(find.text('Fresh track one line'), findsOneWidget);

      // Switch to track 2 and throw PlatformException -> shows failed state.
      events.add(
        Player(
          selected: true,
          playing: false,
          seekable: true,
          track: tracks[2],
          choices: tracks,
          loadId: 3,
        ),
      );
      await t.pump();
      await t.pump();
      pending[tracks[2].id]!.completeError(PlatformException(code: 'err'));
      await t.pumpAndSettle();
      expect(find.text('Could not load lyrics'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);

      // Retry returns null (e.g. session fenced) -> shows retryable failed state, no refetch storm.
      await t.tap(find.text('Try again'));
      await t.pump();
      pending[tracks[2].id]!.complete(null);
      await t.pumpAndSettle();
      expect(find.text('Could not load lyrics'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      final countAfterNull = requested.length;
      events.add(Connection(ready: true));
      await t.pump();
      await t.pump();
      expect(requested.length, countAfterNull);

      // Retry returns unavailable -> no retry button while open, but closing & reopening re-checks.
      await t.tap(find.text('Try again'));
      await t.pump();
      pending[tracks[2].id]!.complete(LyricsResult(status: LyricsStatus.unavailable));
      await t.pumpAndSettle();
      expect(find.text('No lyrics available'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      final countAfterUnavailable = requested.length;
      await t.tap(find.byTooltip('Close lyrics'));
      await settleSheet(t);
      await t.tap(find.text('Lyrics'));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(requested.length, countAfterUnavailable + 1);
      pending[tracks[2].id]!.complete(
        LyricsResult(status: LyricsStatus.text, synced: '[00:00.00]Now available'),
      );
      await t.pumpAndSettle();
      expect(find.text('Now available'), findsOneWidget);
    });
  });
}
