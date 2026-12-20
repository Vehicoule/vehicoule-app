// Isolated Library profile workload over real Library widgets using deterministic
// in-memory test-only inputs (no SQLite/JNI I/O, artwork decoding, or playback).
//
// Free of `package:integration_test` so the exact workload runs both offline
// (`flutter test --no-pub test/bench/library_profile_smoke_test.dart`) and
// staged on a physical phone via `test/bench/library_profile.py`.
//
// Memory note: `process_rss_bytes` reports OS resident set size via
// `ProcessInfo.currentRss` when supported, NOT Dart retained heap.

import 'dart:async';
import 'dart:io' show OSError, ProcessInfo;
import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/foundation.dart' show kDebugMode, kProfileMode, kReleaseMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/music/album_directory.dart';
import 'package:vehicoule/music/library_flow.dart';
import 'package:vehicoule/music/track_actions.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/strings.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/top_bar.dart';

import 'scroll_window.dart';

const libraryProfileScenarios = <String>[
  'empty_hub',
  'sparse_collection',
  'large_scroll',
  'density_change',
  'refresh_during_scroll',
];

const _rssNote = 'OS process RSS (ProcessInfo.currentRss), not Dart retained heap.';

/// Reads OS process RSS in bytes when available, or returns null.
int? tryReadProcessRssBytes() {
  try {
    final rss = ProcessInfo.currentRss;
    return rss >= 0 ? rss : null;
  } on UnsupportedError {
    return null;
  } on OSError {
    return null;
  }
}

List<T> _slice<T>(List<T> src, int offset, int limit) =>
    offset < 0 || limit <= 0 || offset >= src.length
    ? <T>[]
    : src.sublist(offset, math.min(src.length, offset + limit));

List<Track> _tracks(int n) => List<Track>.generate(
  n,
  (i) => Track(
    id: 'track-$i',
    title: 'Track ${i.toString().padLeft(3, '0')}',
    artist: 'Artist ${i % 12}',
    liked: true,
    imported: true,
  ),
);

List<MusicDestination> _albums(int n, {String suffix = ''}) => List<MusicDestination>.generate(
  n,
  (i) => MusicDestination(
    id: 'album-$i',
    title: 'Album ${i.toString().padLeft(3, '0')}$suffix',
    artist: false,
    liked: i % 5 == 0,
    subtitle: 'Artist ${i % 12}',
  ),
);

List<MusicDestination> _artists(int n) => List<MusicDestination>.generate(
  n,
  (i) => MusicDestination(
    id: 'artist-$i',
    title: 'Artist ${i.toString().padLeft(2, '0')}',
    artist: true,
    liked: i % 4 == 0,
    subtitle: '${(i % 6) + 1} tracks',
  ),
);

class _InMemoryLibraryApi extends PlaybackApi {
  _InMemoryLibraryApi({required this.tracks, required this.albums, required this.artists});

  List<Track> tracks;
  List<MusicDestination> albums;
  List<MusicDestination> artists;
  int currentRevision = 1;
  int? lastDirectoryRevision;
  Duration pageDelay = Duration.zero;

  Future<void> _yield() =>
      pageDelay > Duration.zero ? Future<void>.delayed(pageDelay) : Future<void>.microtask(() {});

  @override
  Future<MusicPage?> musicPage(int revision, int offset, int limit) async {
    await _yield();
    if (revision != currentRevision) return null;
    return MusicPage(
      tracks: _slice(tracks, offset, limit),
      overview: offset == 0
          ? MusicOverview(
              savedTracks: tracks.length,
              likedTracks: tracks.length,
              hasHistory: false,
              hasAlbums: albums.isNotEmpty,
              hasArtists: artists.isNotEmpty,
            )
          : null,
    );
  }

  @override
  Future<DirectoryPage?> directoryPage(
    int revision,
    bool isArtists,
    bool favoritesOnly,
    int offset,
    int limit,
  ) async {
    await _yield();
    if (revision != currentRevision) return null;
    lastDirectoryRevision = revision;
    final base = isArtists ? artists : albums;
    final items = favoritesOnly ? base.where((d) => d.liked).toList() : base;
    return DirectoryPage(items: _slice(items, offset, limit));
  }
}

class _LibraryProfileApp extends StatelessWidget {
  const _LibraryProfileApp({required this.library, required this.flowKey});

  final MusicLibrary library;
  final Key flowKey;

  @override
  Widget build(BuildContext context) => MaterialApp(
    locale: const Locale('en'),
    supportedLocales: const [Locale('en'), Locale('fr')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: playerTheme(Brightness.light),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => MusicLibraryScope(
          notifier: library,
          command: (_, _, _) async => true,
          child: LibraryFlow(
            key: flowKey,
            header: 72,
            isActive: () => true,
            tracks: const [],
            actions: TrackActions(
              current: null,
              playing: false,
              playbackIdentity: ('library-profile', null, false),
              play: (_) => null,
              favorite: (_) => null,
            ),
            builder: (page, bar) {
              final chrome = shellChromeColors(Theme.of(ctx).colorScheme);
              return Stack(
                fit: StackFit.expand,
                children: [
                  page,
                  if (bar != null)
                    Positioned(
                      top: 8,
                      left: 14,
                      right: 14,
                      child: FloatingTopBar(
                        leading: TopBarCapsule(
                          color: chrome.capsuleSolid,
                          child: TopBarIconButton(
                            chrome: chrome,
                            tooltip: Strings.of(ctx).back,
                            icon: Icons.arrow_back_rounded,
                            onPressed: bar.onBack,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

/// Runs all five isolated Library scenarios against real [LibraryFlow] and
/// [AlbumDirectoryPage] widgets and returns a JSON-serializable report.
Future<Map<String, Object>> runLibraryProfileWorkload(
  WidgetTester tester, {
  required bool liveTimings,
  required double refreshHz,
  required List<FrameTiming> frames,
  required int Function() nowUs,
  required double Function() readRefreshHz,
}) async {
  final libraries = <MusicLibrary>[];

  Future<void> pauseMs(int ms) => liveTimings
      ? Future<void>.delayed(Duration(milliseconds: ms))
      : tester.pump(Duration(milliseconds: ms));

  Future<void> waitFor(bool Function() ready, {required String what, int seconds = 10}) async {
    final watch = Stopwatch()..start();
    var steps = 0;
    while (!ready()) {
      if (watch.elapsed.inSeconds >= seconds || (!liveTimings && steps > 200)) {
        fail('Timed out waiting for $what');
      }
      steps++;
      await pauseMs(liveTimings ? 16 : 25);
    }
  }

  Future<int> measureFirstContent(
    FutureOr<void> Function() trigger,
    bool Function() ready, {
    required String what,
  }) async {
    final watch = Stopwatch()..start();
    await trigger();
    if (ready()) return watch.elapsedMicroseconds;
    if (!liveTimings) {
      await waitFor(ready, what: what);
      return watch.elapsedMicroseconds;
    }
    final done = Completer<int>();
    void check(Duration _) {
      if (done.isCompleted) return;
      if (ready()) {
        done.complete(watch.elapsedMicroseconds);
      } else {
        WidgetsBinding.instance.addPostFrameCallback(check);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback(check);
    await waitFor(() {
      if (!done.isCompleted && ready()) done.complete(watch.elapsedMicroseconds);
      return done.isCompleted;
    }, what: what);
    return done.future;
  }

  Future<void> scrollTo(ScrollController controller, double target, Duration duration) async {
    if (liveTimings) {
      await controller.animateTo(target, duration: duration, curve: Curves.linear);
      return;
    }
    var done = false;
    final anim = controller
        .animateTo(target, duration: duration, curve: Curves.linear)
        .whenComplete(() => done = true);
    for (var steps = 0; !done && steps < 100; steps++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await anim.timeout(const Duration(seconds: 5));
    await tester.pump();
  }

  Future<MusicLibrary> mountDataset(String name, _InMemoryLibraryApi api) async {
    final library = MusicLibrary(api);
    libraries.add(library);
    await tester.pumpWidget(_LibraryProfileApp(library: library, flowKey: ValueKey(name)));
    return library;
  }

  AlbumDirectoryPage albumPage() =>
      tester.widget<AlbumDirectoryPage>(find.byType(AlbumDirectoryPage));

  int albumGridColumns() =>
      (tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate
              as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount;

  Future<int> ensureEndAfter(int startUs) async {
    var endUs = nowUs();
    if (endUs <= startUs) {
      await tester.pump(const Duration(milliseconds: 16));
      endUs = nowUs();
    }
    return math.max(endUs, startUs + 1);
  }

  Future<Map<String, Object>> recordScenario(
    String name,
    Future<Map<String, Object>> Function(List<(int, int)> windows) body,
  ) async {
    await tester.pump();
    frames.clear();
    final rssBefore = tryReadProcessRssBytes();
    final hzBefore = readRefreshHz();
    final windows = <(int, int)>[];
    final extra = await body(windows);
    if (liveTimings) await Future<void>.delayed(const Duration(milliseconds: 120));
    final hzAfter = readRefreshHz();
    final rssAfter = tryReadProcessRssBytes();
    final samples =
        selectWindowSamples(
              frames,
              windows,
              (f) => f.timestampInMicroseconds(FramePhase.vsyncStart),
            )
            .map(
              (f) => <int>[
                f.timestampInMicroseconds(FramePhase.vsyncStart),
                f.buildDuration.inMicroseconds,
                f.rasterDuration.inMicroseconds,
                f.totalSpan.inMicroseconds,
              ],
            )
            .toList();
    if (liveTimings) expect(samples, isNotEmpty, reason: '$name captured zero Flutter frames');
    return <String, Object>{
      'legs': windows.length,
      'windows_us': [
        for (final (s, e) in windows) [s, e],
      ],
      'frames': samples,
      'sample_count': samples.length,
      'refresh_hz': [hzBefore, hzAfter],
      'process_rss_bytes': <String, Object?>{'before': rssBefore, 'after': rssAfter},
      ...extra,
    };
  }

  final scenarios = <String, Object>{};
  try {
    scenarios['empty_hub'] = await recordScenario('empty_hub', (windows) async {
      final api = _InMemoryLibraryApi(tracks: const [], albums: const [], artists: const []);
      final startUs = nowUs();
      final library = await mountDataset('empty_hub', api);
      final firstUs = await measureFirstContent(
        () => library.attach(1),
        () => find.byKey(const ValueKey('audio-import-track-folder')).evaluate().isNotEmpty,
        what: 'empty library hub',
      );
      expect(find.byKey(const ValueKey('library-open-albums')), findsNothing);
      await pauseMs(60);
      windows.add((startUs, await ensureEndAfter(startUs)));
      return {'first_content_us': firstUs, 'items_rendered': 0};
    });

    scenarios['sparse_collection'] = await recordScenario('sparse_collection', (windows) async {
      final api = _InMemoryLibraryApi(tracks: _tracks(6), albums: _albums(4), artists: _artists(3));
      final startUs = nowUs();
      final library = await mountDataset('sparse_collection', api);
      final hubFirstUs = await measureFirstContent(
        () => library.attach(1),
        () => find.byKey(const ValueKey('library-open-albums')).evaluate().isNotEmpty,
        what: 'sparse library hub',
      );
      final dirFirstUs = await measureFirstContent(
        () => tester.tap(find.byKey(const ValueKey('library-open-albums'))),
        () =>
            find.byType(AlbumDirectoryPage).evaluate().isNotEmpty &&
            albumPage().albums.length == 4 &&
            !albumPage().busy,
        what: 'sparse albums directory',
      );
      await pauseMs(60);
      windows.add((startUs, await ensureEndAfter(startUs)));
      return {
        'first_content_us': hubFirstUs,
        'directory_first_content_us': dirFirstUs,
        'items_rendered': albumPage().albums.length,
      };
    });

    final largeApi = _InMemoryLibraryApi(
      tracks: _tracks(240),
      albums: _albums(240),
      artists: _artists(40),
    );
    late MusicLibrary largeLibrary;
    scenarios['large_scroll'] = await recordScenario('large_scroll', (windows) async {
      largeLibrary = await mountDataset('large_scroll', largeApi);
      largeLibrary.attach(1);
      await waitFor(
        () => find.byKey(const ValueKey('library-open-albums')).evaluate().isNotEmpty,
        what: 'large library hub',
      );
      final firstUs = await measureFirstContent(
        () => tester.tap(find.byKey(const ValueKey('library-open-albums'))),
        () =>
            find.byType(AlbumDirectoryPage).evaluate().isNotEmpty &&
            albumPage().albums.length >= 40 &&
            !albumPage().busy,
        what: 'large albums first page',
      );
      final controller = albumPage().scroll;
      expect(controller.position.maxScrollExtent, greaterThan(400));
      for (final target in [
        () => controller.position.maxScrollExtent,
        () => controller.position.maxScrollExtent,
        () => 0.0,
      ]) {
        final s = nowUs();
        await scrollTo(controller, target(), const Duration(milliseconds: 900));
        windows.add((s, await ensureEndAfter(s)));
        await waitFor(() => !albumPage().busy, what: 'large albums page settle');
        await pauseMs(80);
      }
      expect(albumPage().albums.length, greaterThanOrEqualTo(80));
      return {
        'first_content_us': firstUs,
        'items_total': largeApi.albums.length,
        'items_loaded': albumPage().albums.length,
      };
    });

    scenarios['density_change'] = await recordScenario('density_change', (windows) async {
      final visited = <int>[albumGridColumns()];
      // Standard and comfortable can both resolve to one column on narrow phones.
      for (final dir in const [1, -1, 1, -1]) {
        final key = dir > 0
            ? const ValueKey('album-density-zoom-out')
            : const ValueKey('album-density-zoom-in');
        final before = visited.last;
        final s = nowUs();
        await tester.tap(find.byKey(key));
        await waitFor(() => (albumGridColumns() - before) * dir > 0, what: 'album density change');
        await pauseMs(80);
        windows.add((s, await ensureEndAfter(s)));
        visited.add(albumGridColumns());
      }
      return {'columns_visited': visited};
    });

    scenarios['refresh_during_scroll'] = await recordScenario('refresh_during_scroll', (
      windows,
    ) async {
      final revisionBefore = largeApi.lastDirectoryRevision!;
      largeApi.pageDelay = Duration(milliseconds: liveTimings ? 40 : 20);
      final controller = albumPage().scroll;
      final start = controller.offset;
      final target = math.min(controller.position.maxScrollExtent, start + 900.0);
      final midpoint = start + (target - start) * 0.5;
      expect(target - start, greaterThan(200));

      var triggered = false;
      void onScroll() {
        if (!triggered && controller.offset >= midpoint) {
          triggered = true;
          largeApi.albums = _albums(241, suffix: ' [rev 2]');
          largeApi.currentRevision++;
          largeLibrary.attach(largeApi.currentRevision);
        }
      }

      controller.addListener(onScroll);
      try {
        final s = nowUs();
        await scrollTo(controller, target, const Duration(milliseconds: 900));
        await waitFor(
          () =>
              triggered &&
              !albumPage().busy &&
              albumPage().albums.isNotEmpty &&
              albumPage().albums.first.title.contains('[rev 2]'),
          what: 'concurrent refresh completion',
        );
        windows.add((s, await ensureEndAfter(s)));
      } finally {
        controller.removeListener(onScroll);
        largeApi.pageDelay = Duration.zero;
      }
      return {
        'revision_before': revisionBefore,
        'revision_after': largeApi.lastDirectoryRevision!,
        'items_loaded': albumPage().albums.length,
      };
    });
  } finally {
    for (final library in libraries) {
      library.dispose();
    }
  }

  final mode = kProfileMode
      ? 'profile'
      : kReleaseMode
      ? 'release'
      : kDebugMode
      ? 'debug'
      : 'unknown';
  return <String, Object>{
    'schema': 1,
    'workload': 'library_profile',
    'mode': mode,
    'recorded_at': DateTime.now().toUtc().toIso8601String(),
    'refresh_rate_hz': refreshHz,
    'budget_us': 1000000.0 / refreshHz,
    'columns': ['vsync_start_us', 'build_us', 'raster_us', 'total_span_us'],
    'rss_note': _rssNote,
    'scenarios': scenarios,
  };
}
