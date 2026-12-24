import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/blood/blood_audio_bridge.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/blood_provider_client.dart';
import 'package:vehicoule/search/search_controller.dart';
import 'package:vehicoule/search/search_models.dart';
import 'package:vehicoule/search/search_page.dart';
import 'package:vehicoule/theme.dart';

// -----------------------------------------------------------------------------
// Focused behavioral tests for Blood-mode search failure feedback (M6).
//
// Covers the _BloodSearchBackend feedback paths the search-context suite does
// not exercise: lyrics kind gaps, the legacy lyrics fallback, typed
// offline/timeout derivation on the fallback path, provider-name dedup across
// the primary search and the optional lyrics enrichment, and the SearchPage
// rule that a failure or kind-gap banner replaces the contradictory
// "No results for …" prompt. Every provider is a synthetic offline fake; no
// network and no real music are involved.
// -----------------------------------------------------------------------------

BloodCoreHost _buildHost({BloodProviderAdapter? providers}) => BloodCoreHost(
  transport: CallbackBloodTransport((_) async => const <String>[]),
  sessionId: 101,
  providers: providers,
  audioBridge: NoopBloodAudioBridge(),
  positionTickInterval: null,
);

ProviderPluginStatus _plugin(
  String id,
  String name, {
  bool active = true,
  List<String> capabilities = const <String>['search'],
}) => ProviderPluginStatus(
  id: id,
  name: name,
  version: '1.0.0',
  installed: true,
  active: active,
  capabilities: capabilities,
  cooldownMs: 0,
);

/// `vcp_lyrics_search` missing from an older dylib: the backend must fall
/// back to the legacy per-track lyrics fetch for this plugin.
const ProviderHostException _lyricsSearchSymbolMissing = ProviderHostException(
  ProviderHostException.unsupported,
  'lyricsSearch',
  'vcp_lyrics_search is not exported by this provider host library',
);

/// Configurable fake [BloodProviderAdapter] with per-plugin search, lyrics
/// search and legacy lyrics behavior. All scenarios are synthetic and offline.
final class _FakeProviders implements BloodProviderAdapter {
  _FakeProviders(this.plugins);

  final List<ProviderPluginStatus> plugins;
  final Map<String, List<ProviderSearchItem>> searchItems = <String, List<ProviderSearchItem>>{};
  final Map<String, Object> searchThrows = <String, Object>{};
  final Map<String, Object> lyricsSearchThrows = <String, Object>{};
  final Map<String, List<ProviderLyricsSearchCandidate>> lyricsSearchCandidates =
      <String, List<ProviderLyricsSearchCandidate>>{};
  final Map<String, Object> lyricsThrows = <String, Object>{};
  final Map<String, ProviderLyricsResult> lyricsResults = <String, ProviderLyricsResult>{};

  @override
  int get nativeHandle => 0;

  @override
  String? get libraryPath => null;

  @override
  ProviderStatus status() => ProviderStatus(liveMode: false, plugins: plugins);

  @override
  void activate(String pluginId) {}

  @override
  void reactivate(String pluginId) {}

  @override
  void deactivate(String pluginId) {}

  @override
  ProviderSearchResult search(
    String pluginId, {
    required String query,
    String? kind = 'tracks',
    int limit = 20,
    String? universe,
    String? locale,
  }) {
    final error = searchThrows[pluginId];
    if (error != null) throw error;
    return ProviderSearchResult(
      query: query,
      pluginId: pluginId,
      items: searchItems[pluginId] ?? const <ProviderSearchItem>[],
    );
  }

  @override
  ProviderStreamResult resolve(String pluginId, {required String id, String? preferredClient}) =>
      ProviderStreamResult(id: id, pluginId: pluginId, streamCount: 1, mimeType: 'audio/mp4');

  @override
  ProviderLyricsResult lyrics(
    String pluginId, {
    required String title,
    required String artist,
    List<String>? artists,
    String? album,
    int? durationMs,
    String? isrc,
  }) {
    final error = lyricsThrows[pluginId];
    if (error != null) throw error;
    return lyricsResults[pluginId] ??
        const ProviderLyricsResult(
          providerId: 'none',
          trackName: '',
          artistName: '',
          instrumental: false,
        );
  }

  @override
  ProviderLyricsSearchResult lyricsSearch(
    String pluginId, {
    required String lyricQuery,
    int limit = 20,
  }) {
    final error = lyricsSearchThrows[pluginId];
    if (error != null) throw error;
    return ProviderLyricsSearchResult(
      query: lyricQuery,
      pluginId: pluginId,
      candidates: lyricsSearchCandidates[pluginId] ?? const <ProviderLyricsSearchCandidate>[],
    );
  }

  @override
  ProviderCatalogHomeResult? catalogHome(
    String pluginId, {
    String? universe,
    String? locale,
    String? continuation,
  }) => null;

  @override
  ProviderCatalogAlbumResult? catalogAlbum(
    String pluginId, {
    required String providerId,
    String? locale,
  }) => null;

  @override
  ProviderCatalogArtistResult? catalogArtist(
    String pluginId, {
    required String providerId,
    String? locale,
  }) => null;

  @override
  ProviderCatalogPlaylistResult? catalogPlaylist(
    String pluginId, {
    required String providerId,
    String? locale,
    String? continuation,
  }) => null;

  @override
  ProviderCatalogExploreResult catalogExplore(String pluginId, {String? hl, String? gl}) =>
      ProviderCatalogExploreResult(pluginId: pluginId, shelves: const []);

  @override
  ProviderCatalogMoodsGenresResult catalogMoodsGenres(String pluginId, {String? hl, String? gl}) =>
      ProviderCatalogMoodsGenresResult(pluginId: pluginId, shelves: const []);

  @override
  ProviderCatalogCategoryResult catalogCategory(
    String pluginId, {
    required String params,
    String? hl,
    String? gl,
    String? continuation,
  }) => ProviderCatalogCategoryResult(pluginId: pluginId, title: '', shelves: const []);

  @override
  ProviderArtworkBytes? fetchArtwork(String token) => null;

  @override
  bool close() => true;
}

void main() {
  group('lyrics kind gaps', () {
    test('a provider without the lyrics capability is surfaced as a kind gap', () async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.lyricsSearchThrows[ProviderHost.ytmPluginId] = _lyricsSearchSymbolMissing;
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'some words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, isNull);
      expect(res.kindGapProviders, <String>['YouTube Music']);
      expect(res.failedProviders, isEmpty);
      expect(res.lyricMatches, isEmpty);
    });

    test('every active plugin incapable of lyrics lists all gaps, never noProvider', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music'),
        _plugin('org.example.other', 'Other'),
      ]);
      providers.lyricsSearchThrows[ProviderHost.ytmPluginId] = _lyricsSearchSymbolMissing;
      providers.lyricsSearchThrows['org.example.other'] = _lyricsSearchSymbolMissing;
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'some words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, isNull);
      expect(res.kindGapProviders, <String>['YouTube Music', 'Other']);
      expect(res.failedProviders, isEmpty);
    });

    test('a kind gap does not hide a capable provider clean zero-hit answer', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music'),
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      providers.lyricsSearchThrows[ProviderHost.ytmPluginId] = _lyricsSearchSymbolMissing;
      // LRCLIB answers cleanly with zero candidates (fake default).
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'obscure words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, isNull);
      expect(res.kindGapProviders, <String>['YouTube Music']);
      expect(res.failedProviders, isEmpty);
      expect(res.lyricMatches, isEmpty);
    });

    test('a kind gap never converts a peer timeout into a typed problem', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music'),
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      providers.lyricsSearchThrows[ProviderHost.ytmPluginId] = _lyricsSearchSymbolMissing;
      providers.lyricsSearchThrows[ProviderHost.lrclibPluginId] = const ProviderHostException(
        ProviderHostException.timeout,
        'lyricsSearch',
      );
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'some words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, isNull);
      expect(res.kindGapProviders, <String>['YouTube Music']);
      expect(res.failedProviders, <String>['LRCLIB']);
    });
  });

  group('lyrics legacy fallback', () {
    test('falls back to the legacy fetch when the lyricsSearch symbol is missing', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      providers.lyricsSearchThrows[ProviderHost.lrclibPluginId] = _lyricsSearchSymbolMissing;
      providers.lyricsResults[ProviderHost.lrclibPluginId] = const ProviderLyricsResult(
        providerId: 'lrclib-1',
        trackName: 'Matched Track',
        artistName: 'Matched Artist',
        instrumental: false,
        plainLyrics: 'la la la',
      );
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'la la',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, isNull);
      expect(res.failedProviders, isEmpty);
      expect(res.kindGapProviders, isEmpty);
      expect(res.lyricMatches, hasLength(1));
      expect(res.lyricMatches.single.title, 'Matched Track');
      expect(res.lyricMatches.single.artists, 'Matched Artist');
    });

    test('legacy no_match stays a clean empty answer, not a failure', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      providers.lyricsSearchThrows[ProviderHost.lrclibPluginId] = _lyricsSearchSymbolMissing;
      providers.lyricsThrows[ProviderHost.lrclibPluginId] = const ProviderHostException(
        ProviderHostException.hostError,
        'lyrics',
        'no matching tracks found',
        'TrackNotFound',
        null,
        'no_match',
      );
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'obscure words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, isNull);
      expect(res.failedProviders, isEmpty);
      expect(res.kindGapProviders, isEmpty);
      expect(res.lyricMatches, isEmpty);
    });

    test('legacy timeout where all fail reports a typed timeout', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      providers.lyricsSearchThrows[ProviderHost.lrclibPluginId] = _lyricsSearchSymbolMissing;
      providers.lyricsThrows[ProviderHost.lrclibPluginId] = const ProviderHostException(
        ProviderHostException.timeout,
        'lyrics',
      );
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'some words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, SearchProblem.timeout);
      expect(res.failedProviders, <String>['LRCLIB']);
    });

    test('legacy offline where all fail reports a typed offline', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
      ]);
      providers.lyricsSearchThrows[ProviderHost.lrclibPluginId] = _lyricsSearchSymbolMissing;
      providers.lyricsThrows[ProviderHost.lrclibPluginId] = const ProviderHostException(
        ProviderHostException.offline,
        'lyrics',
      );
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'some words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, SearchProblem.offline);
      expect(res.failedProviders, <String>['LRCLIB']);
    });

    test(
      'an unexpected legacy lyrics error surfaces the provider name, not a typed problem',
      () async {
        final providers = _FakeProviders([
          _plugin(ProviderHost.lrclibPluginId, 'LRCLIB', capabilities: const <String>['lyrics']),
        ]);
        providers.lyricsSearchThrows[ProviderHost.lrclibPluginId] = _lyricsSearchSymbolMissing;
        providers.lyricsThrows[ProviderHost.lrclibPluginId] = StateError('boom');
        final host = _buildHost(providers: providers);

        final res = await host.searchBackend.searchUnified(
          'some words',
          SearchUniverse.music,
          SearchKind.lyrics,
          false,
        );

        expect(res.problem, isNull);
        expect(res.failedProviders, <String>['LRCLIB']);
        expect(res.kindGapProviders, isEmpty);
      },
    );
  });

  group('provider failure feedback', () {
    test('a provider failing both search and lyrics enrichment is listed once', () async {
      final providers = _FakeProviders([
        _plugin(
          ProviderHost.ytmPluginId,
          'YouTube Music',
          capabilities: const <String>['search', 'lyrics'],
        ),
      ]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.rateLimited,
        'search',
        'upstream rate limited',
        'HTTP_429',
        5000,
        'rate_limited',
      );
      providers.lyricsThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.offline,
        'lyrics',
      );
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        true,
      );

      expect(res.problem, isNull);
      expect(res.failedProviders, <String>['YouTube Music']);
    });

    test('an unexpected lyrics enrichment error surfaces the provider name', () async {
      final providers = _FakeProviders([
        _plugin(
          ProviderHost.ytmPluginId,
          'YouTube Music',
          capabilities: const <String>['search', 'lyrics'],
        ),
      ]);
      // Primary search answers cleanly empty; only the enrichment crashes.
      providers.lyricsThrows[ProviderHost.ytmPluginId] = StateError('boom');
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'nothing matches',
        SearchUniverse.music,
        SearchKind.tracks,
        true,
      );

      expect(res.problem, isNull);
      expect(res.failedProviders, <String>['YouTube Music']);
    });

    test('lyrics kind with no provider adapter reports noProvider', () async {
      final host = _buildHost();

      final res = await host.searchBackend.searchUnified(
        'some words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, SearchProblem.noProvider);
      expect(res.failedProviders, isEmpty);
      expect(res.kindGapProviders, isEmpty);
    });

    test('lyrics kind with no active plugin reports noProvider', () async {
      final providers = _FakeProviders([
        _plugin(ProviderHost.ytmPluginId, 'YouTube Music', active: false),
      ]);
      final host = _buildHost(providers: providers);

      final res = await host.searchBackend.searchUnified(
        'some words',
        SearchUniverse.music,
        SearchKind.lyrics,
        false,
      );

      expect(res.problem, SearchProblem.noProvider);
    });
  });

  group('SearchPage failure feedback end to end through the Blood backend', () {
    Widget wrapPage(UnifiedSearchController controller) => MaterialApp(
      theme: playerTheme(Brightness.light),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('fr')],
      home: SearchPage(controller: controller, onBack: () {}),
    );

    testWidgets('typed timeout banner replaces the no-results prompt when all providers time out', (
      tester,
    ) async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.timeout,
        'search',
      );
      final host = _buildHost(providers: providers);
      final controller = UnifiedSearchController(
        backend: host.searchBackend,
        debounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(wrapPage(controller));
      controller.setKind(SearchKind.tracks);
      controller.setQuery('nothing');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-error-banner')), findsOneWidget);
      expect(find.text('The request timed out. Try again.'), findsOneWidget);
      expect(find.byKey(const ValueKey('search-error-retry')), findsOneWidget);
      expect(find.textContaining('No results for'), findsNothing);
    });

    testWidgets('lyrics kind-gap banner explains the empty Lyrics screen without no-results', (
      tester,
    ) async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.lyricsSearchThrows[ProviderHost.ytmPluginId] = _lyricsSearchSymbolMissing;
      final host = _buildHost(providers: providers);
      final controller = UnifiedSearchController(
        backend: host.searchBackend,
        debounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(wrapPage(controller));
      controller.setKind(SearchKind.lyrics);
      controller.setQuery('some words');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-kind-gap-banner')), findsOneWidget);
      expect(find.textContaining('supported by: YouTube Music'), findsOneWidget);
      expect(find.byKey(const ValueKey('search-error-banner')), findsNothing);
      expect(find.byKey(const ValueKey('search-partial-failure-banner')), findsNothing);
      expect(find.textContaining('No results for'), findsNothing);
    });

    testWidgets('partial-failure banner co-renders with preserved local hits', (tester) async {
      final providers = _FakeProviders([_plugin(ProviderHost.ytmPluginId, 'YouTube Music')]);
      providers.searchThrows[ProviderHost.ytmPluginId] = const ProviderHostException(
        ProviderHostException.offline,
        'search',
      );
      final host = BloodCoreHost(
        transport: CallbackBloodTransport((_) async => const <String>[]),
        sessionId: 101,
        providers: providers,
        audioBridge: NoopBloodAudioBridge(),
        seedCatalog: const <BloodTrackMeta>[
          BloodTrackMeta(
            id: '1',
            title: 'Alpha One',
            artist: 'Artist A',
            album: 'Album A',
            albumId: 'album:a',
            artistId: 'artist:a',
            durationMs: 1000,
          ),
        ],
        positionTickInterval: null,
      );
      final controller = UnifiedSearchController(
        backend: host.searchBackend,
        debounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(wrapPage(controller));
      controller.setKind(SearchKind.tracks);
      controller.setQuery('Alpha');
      await tester.pumpAndSettle();

      // The local hit survives the total remote failure and renders next to
      // the banner; no typed problem and no contradictory no-results prompt.
      expect(find.byKey(const ValueKey('search-partial-failure-banner')), findsOneWidget);
      expect(find.text('Alpha One'), findsOneWidget);
      expect(find.byKey(const ValueKey('search-error-banner')), findsNothing);
      expect(find.textContaining('No results for'), findsNothing);
    });
  });
}
