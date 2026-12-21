import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/search/pigeon_search_backend.dart';
import 'package:vehicoule/search/search_models.dart';
import 'package:vehicoule/search/search_page.dart';
import 'package:vehicoule/shell/compact_shell.dart';

final class _FakeSearchApi extends SearchApi {
  final List<(String, HostSearchUniverse, HostSearchKind, bool)> unifiedCalls = [];
  final List<(String, HostSearchUniverse, HostSearchKind)> localCalls = [];
  final List<(String, String)> saveCalls = [];
  int cancelCalls = 0;

  @override
  Future<HostSearchResults> searchUnified(
    String query,
    HostSearchUniverse universe,
    HostSearchKind kind,
    bool includeLyrics,
  ) async {
    unifiedCalls.add((query, universe, kind, includeLyrics));
    return HostSearchResults(
      query: query,
      localHits: [
        HostSearchHit(
          id: 'local-1',
          providerId: '',
          pluginId: '',
          providerName: '',
          kind: HostSearchKind.tracks,
          title: 'Local Midnight',
          subtitle: null,
          artists: 'Artist A',
          album: 'Album X',
          durationMs: 180000,
          artworkAsset: 'media:local-1',
          explicit: false,
          isLocal: true,
        ),
      ],
      remoteHits: [
        HostSearchHit(
          id: '',
          providerId: 'vid-9',
          pluginId: 'org.vehicoule.ytm',
          providerName: 'YouTube Music',
          kind: HostSearchKind.tracks,
          title: 'Remote Midnight',
          subtitle: null,
          artists: 'Artist B',
          album: 'Album Y',
          durationMs: 200000,
          artworkAsset: null,
          explicit: true,
          isLocal: false,
        ),
      ],
      lyricMatches: [
        HostLyricMatch(
          pluginId: 'org.vehicoule.lrclib',
          providerName: 'LRCLIB',
          providerId: 'lyr-7',
          title: 'Midnight Lyrics',
          artists: 'Artist A',
          album: 'Album X',
          durationMs: 180000,
        ),
      ],
      failedProviders: ['Offline Radio'],
      problem: null,
    );
  }

  @override
  Future<HostSearchResults> searchLocal(
    String query,
    HostSearchUniverse universe,
    HostSearchKind kind,
  ) async {
    localCalls.add((query, universe, kind));
    return HostSearchResults(
      query: query,
      localHits: [
        HostSearchHit(
          id: 'local-1',
          providerId: '',
          pluginId: '',
          providerName: '',
          kind: HostSearchKind.tracks,
          title: 'Local Midnight',
          subtitle: null,
          artists: 'Artist A',
          album: 'Album X',
          durationMs: 180000,
          artworkAsset: 'media:local-1',
          explicit: false,
          isLocal: true,
        ),
      ],
      remoteHits: const [],
      lyricMatches: const [],
      failedProviders: const [],
      problem: null,
    );
  }

  @override
  Future<HostSearchProblem?> cancelSearch() async {
    cancelCalls++;
    return null;
  }

  @override
  Future<HostSaveHitResult> saveSearchHit(String pluginId, String providerId) async {
    saveCalls.add((pluginId, providerId));
    return HostSaveHitResult(savedId: 'saved-9', problem: null);
  }
}

void main() {
  test('PigeonSearchBackend maps results and forwards opaque saveSearchHit identity', () async {
    final api = _FakeSearchApi();
    final backend = PigeonSearchBackend(api);

    final unified = await backend.searchUnified(
      'midnight',
      SearchUniverse.music,
      SearchKind.tracks,
      false,
    );
    expect(api.unifiedCalls, [
      ('midnight', HostSearchUniverse.music, HostSearchKind.tracks, false),
    ]);
    expect(unified.localHits.single.artworkAsset, 'media:local-1');
    expect(unified.remoteHits.single.providerName, 'YouTube Music');
    expect(unified.remoteHits.single.artworkAsset, isNull);
    expect(unified.failedProviders, ['Offline Radio']);
    expect(unified.lyricMatches.single.providerName, 'LRCLIB');

    final saved = await backend.saveSearchHit(unified.remoteHits.single);
    expect(saved.savedId, 'saved-9');
    expect(saved.problem, isNull);
    expect(api.saveCalls, [('org.vehicoule.ytm', 'vid-9')]);

    await backend.cancelSearch();
    expect(api.cancelCalls, 1);
  });

  testWidgets(
    'CompactShell search button opens unified on Home, local on Library, and cancels on exit',
    (tester) async {
      final api = _FakeSearchApi();
      final played = <String>[];
      final tracks = [
        Track(
          id: 'local-1',
          title: 'Local Midnight',
          artist: 'Artist A',
          liked: false,
          artworkAsset: 'media:local-1',
        ),
      ];

      await tester.pumpWidget(
        VehicouleApp(
          searchApi: api,
          home: CompactShell(
            tracks: tracks,
            current: null,
            playing: false,
            play: (t) =>
                () => played.add(t.id),
            favorite: (_) => () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open search from Home -> unified mode (shows Lyrics filter pill).
      await tester.tap(find.byKey(const ValueKey('shell-search')));
      await tester.pumpAndSettle();
      expect(find.byType(SearchPage), findsOneWidget);
      expect(find.text('Lyrics'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'midnight');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(api.unifiedCalls, hasLength(1));
      expect(find.text('Local Midnight'), findsOneWidget);
      expect(find.text('Remote Midnight'), findsOneWidget);
      expect(find.text('YouTube Music'), findsOneWidget);

      // Tap local hit -> triggers play callback.
      await tester.tap(find.text('Local Midnight'));
      await tester.pump();
      expect(played, ['local-1']);

      // Exit via SearchPage back button -> calls cancelSearch().
      final cancelsBeforeExit = api.cancelCalls;
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(SearchPage), findsNothing);
      expect(api.cancelCalls, greaterThan(cancelsBeforeExit));

      // Switch to Library tab -> search button opens local-only search (no Lyrics pill).
      await tester.tap(find.byIcon(Icons.library_books_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shell-search')));
      await tester.pumpAndSettle();
      expect(find.byType(SearchPage), findsOneWidget);
      expect(find.text('Lyrics'), findsNothing);

      await tester.enterText(find.byType(TextField), 'midnight');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(api.localCalls, hasLength(1));

      // Switching tabs while Search is open closes Search and cancels in-flight host search.
      final cancelsBeforeTab = api.cancelCalls;
      await tester.tap(find.byIcon(Icons.home_outlined));
      await tester.pumpAndSettle();
      expect(find.byType(SearchPage), findsNothing);
      expect(api.cancelCalls, greaterThan(cancelsBeforeTab));
    },
  );
}
