import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/search/search_controller.dart';
import 'package:vehicoule/search/search_hit_tile.dart';
import 'package:vehicoule/search/search_models.dart';
import 'package:vehicoule/search/search_page.dart';
import 'package:vehicoule/theme.dart';

// ─── Fake backend ───

class FakeSearchBackend implements SearchBackend {
  final List<String> calls = [];
  int cancelCount = 0;
  Completer<SearchResponse>? pendingUnified;
  Completer<SearchResponse>? pendingLocal;
  SearchResponse Function(String query, SearchKind kind)? unifiedResponder;
  Future<SearchResponse> Function(String query, SearchKind kind)? unifiedAsyncResponder;
  SearchResponse Function(String query, SearchKind kind)? localResponder;
  Future<SaveSearchHitResult> Function(SearchHitItem hit)? saveResponder;
  Object? unifiedError;
  Object? localError;
  Object? saveError;

  @override
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  ) {
    calls.add('unified:$query:${kind.name}:$includeLyrics');
    if (unifiedError != null) return Future.error(unifiedError!);
    final asyncResponder = unifiedAsyncResponder;
    if (asyncResponder != null) return asyncResponder(query, kind);
    final pending = pendingUnified;
    if (pending != null) return pending.future;
    final responder = unifiedResponder;
    if (responder != null) return Future.value(responder(query, kind));
    return Future.value(SearchResponse(query: query));
  }

  @override
  Future<SearchResponse> searchLocal(String query, SearchUniverse universe, SearchKind kind) {
    calls.add('local:$query:${kind.name}');
    if (localError != null) return Future.error(localError!);
    final pending = pendingLocal;
    if (pending != null) return pending.future;
    final responder = localResponder;
    if (responder != null) return Future.value(responder(query, kind));
    return Future.value(SearchResponse(query: query));
  }

  @override
  Future<void> cancelSearch() async {
    cancelCount++;
  }

  @override
  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit) {
    calls.add('save:${hit.hitKey}');
    if (saveError != null) return Future.error(saveError!);
    final responder = saveResponder;
    if (responder != null) return responder(hit);
    return Future.value(SaveSearchHitResult(savedId: 'saved-${hit.id}'));
  }
}

// ─── Test fixtures ───

SearchHitItem _localHit({
  String id = 'local-1',
  String title = 'Local Track',
  SearchKind kind = SearchKind.tracks,
}) => SearchHitItem(
  id: id,
  providerId: 'local-$id',
  pluginId: 'local',
  providerName: 'Library',
  kind: kind,
  title: title,
  artists: 'Local Artist',
  album: 'Local Album',
  durationMs: 213000,
  isLocal: true,
);

SearchHitItem _remoteHit({
  String id = 'remote-1',
  String pluginId = 'plugin-a',
  String providerId = 'prov-1',
  String providerName = 'StreamCo',
  String title = 'Remote Track',
  SearchKind kind = SearchKind.tracks,
}) => SearchHitItem(
  id: id,
  providerId: providerId,
  pluginId: pluginId,
  providerName: providerName,
  kind: kind,
  title: title,
  artists: 'Remote Artist',
  album: 'Remote Album',
  durationMs: 180000,
);

SearchLyricMatch _lyricMatch({
  String pluginId = 'plugin-a',
  String providerId = 'lyric-1',
  String providerName = 'LyricFind',
  String title = 'Remote Track',
}) => SearchLyricMatch(
  pluginId: pluginId,
  providerName: providerName,
  providerId: providerId,
  title: title,
  artists: 'Remote Artist',
  album: 'Remote Album',
  durationMs: 180000,
);

SearchResponse _fullResponse(String query) => SearchResponse(
  query: query,
  localHits: [_localHit()],
  remoteHits: [_remoteHit()],
  lyricMatches: [_lyricMatch()],
);

// ─── Tests ───

void main() {
  group('UnifiedSearchController', () {
    test('initial state is idle with no query', () {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend);
      addTearDown(controller.dispose);
      expect(controller.query, isEmpty);
      expect(controller.searching, isFalse);
      expect(controller.response, isNull);
      expect(controller.problem, isNull);
      expect(controller.hasQuery, isFalse);
      expect(controller.kind, SearchKind.all);
    });

    test('debounce coalesces rapid keystrokes into one backend call', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(
        backend: backend,
        debounce: const Duration(milliseconds: 200),
      );
      addTearDown(controller.dispose);
      controller.setQuery('a');
      controller.setQuery('ab');
      controller.setQuery('abc');
      expect(controller.searching, isTrue);
      expect(backend.calls, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(backend.calls.length, 1);
      expect(backend.calls.first, 'unified:abc:all:true');
      expect(controller.searching, isFalse);
    });

    test('zero debounce runs search on next microtask', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('hello');
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls.length, 1);
      expect(controller.searching, isFalse);
    });

    test('generation fencing: stale slow reply is discarded', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);

      // First search: slow, never completes until we say so.
      final slowCompleter = Completer<SearchResponse>();
      backend.pendingUnified = slowCompleter;
      controller.setQuery('slow');
      await Future<void>.delayed(Duration.zero); // let debounce fire
      expect(controller.searching, isTrue);

      // Second search: fast responder.
      backend.pendingUnified = null;
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        remoteHits: [_remoteHit(title: 'Fast Result')],
      );
      controller.setQuery('fast');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.response?.remoteHits.first.title, 'Fast Result');
      expect(controller.searching, isFalse);

      // Now the stale slow reply arrives — must be discarded.
      slowCompleter.complete(
        SearchResponse(
          query: 'slow',
          remoteHits: [_remoteHit(title: 'Stale Result')],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.response?.remoteHits.first.title, 'Fast Result');
      expect(controller.query, 'fast');
    });

    test('generation fencing: searching resets cleanly after clear during flight', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);

      backend.pendingUnified = Completer<SearchResponse>();
      controller.setQuery('pending');
      await Future<void>.delayed(Duration.zero);
      expect(controller.searching, isTrue);

      controller.clear();
      expect(controller.searching, isFalse);
      expect(controller.response, isNull);
      expect(controller.hasQuery, isFalse);

      // Stale completion must not resurrect state.
      backend.pendingUnified!.complete(SearchResponse(query: 'pending'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.searching, isFalse);
      expect(controller.response, isNull);
    });

    test('kind switch re-queries with the new kind', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('jazz');
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls.last, 'unified:jazz:all:true');

      controller.setKind(SearchKind.albums);
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls.last, 'unified:jazz:albums:false');
      expect(controller.kind, SearchKind.albums);
    });

    test('lyrics kind includes lyrics in unified mode', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('love');
      controller.setKind(SearchKind.lyrics);
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls.last, 'unified:love:lyrics:true');
    });

    test('cancel() bumps generation, calls cancelSearch, suppresses stale reply', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);

      backend.pendingUnified = Completer<SearchResponse>();
      controller.setQuery('cancelme');
      await Future<void>.delayed(Duration.zero);
      expect(controller.searching, isTrue);

      await controller.cancel();
      expect(backend.cancelCount, 1);
      expect(controller.searching, isFalse);

      backend.pendingUnified!.complete(SearchResponse(query: 'cancelme'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.response, isNull);
      expect(controller.searching, isFalse);
    });

    test('dispose() calls cancelSearch and suppresses notifications', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      var notifications = 0;
      controller.addListener(() => notifications++);

      backend.pendingUnified = Completer<SearchResponse>();
      controller.setQuery('disposeme');
      await Future<void>.delayed(Duration.zero);
      final before = notifications;

      controller.dispose();
      expect(backend.cancelCount, 1);

      backend.pendingUnified!.complete(SearchResponse(query: 'disposeme'));
      await Future<void>.delayed(Duration.zero);
      expect(notifications, before); // no notifications after dispose
    });

    test('saveHit() dedups in-flight taps and tracks saved ID', () async {
      final backend = FakeSearchBackend();
      final saveCompleter = Completer<SaveSearchHitResult>();
      backend.saveResponder = (_) => saveCompleter.future;
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);

      final hit = _remoteHit();
      final future1 = controller.saveHit(hit);
      final future2 = controller.saveHit(hit); // duplicate tap — must be ignored
      expect(controller.isSaving(hit), isTrue);
      expect(backend.calls.where((c) => c.startsWith('save:')).length, 1);

      saveCompleter.complete(const SaveSearchHitResult(savedId: 'media-42'));
      await future1;
      await future2;

      expect(controller.isSaving(hit), isFalse);
      expect(controller.isSaved(hit), isTrue);
      expect(controller.savedIdFor(hit), 'media-42');
      expect(controller.savedHitIds[hit.hitKey], 'media-42');

      // Third tap after save — must be ignored.
      await controller.saveHit(hit);
      expect(backend.calls.where((c) => c.startsWith('save:')).length, 1);
    });

    test('saveHit() surfaces problem on failure', () async {
      final backend = FakeSearchBackend();
      backend.saveResponder = (_) async =>
          const SaveSearchHitResult(problem: SearchProblem.storage);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);

      final hit = _remoteHit();
      await controller.saveHit(hit);
      expect(controller.isSaved(hit), isFalse);
      expect(controller.isSaving(hit), isFalse);
      expect(controller.saveProblem, SearchProblem.storage);
    });

    test('PlatformException on search maps to disconnected', () async {
      final backend = FakeSearchBackend();
      backend.unifiedError = PlatformException(code: 'channel-error');
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('boom');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.problem, SearchProblem.disconnected);
      expect(controller.searching, isFalse);
      expect(controller.response, isNull);
    });

    test('generic error on search maps to failed', () async {
      final backend = FakeSearchBackend();
      backend.unifiedError = StateError('boom');
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('boom');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.problem, SearchProblem.failed);
    });

    test('PlatformException on save maps to disconnected', () async {
      final backend = FakeSearchBackend();
      backend.saveError = PlatformException(code: 'channel-error');
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await controller.saveHit(_remoteHit());
      expect(controller.saveProblem, SearchProblem.disconnected);
    });

    test('response-level problem surfaces as controller problem', () async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, problem: SearchProblem.offline);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('offline');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.problem, SearchProblem.offline);
      expect(controller.response, isNull);
    });

    test('partial failure: failedProviders exposed without blocking results', () async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, remoteHits: [_remoteHit()], failedProviders: ['BrokenSrc']);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('partial');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.problem, isNull);
      expect(controller.remoteHits.length, 1);
      expect(controller.failedProviders, ['BrokenSrc']);
    });

    test('kind gap: kindGapProviders exposed without blocking results or failing', () async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, kindGapProviders: ['YouTube Music']);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('gappy');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.problem, isNull);
      expect(controller.failedProviders, isEmpty);
      expect(controller.kindGapProviders, ['YouTube Music']);
      // Clearing the query drops the hint along with the response.
      controller.clear();
      expect(controller.kindGapProviders, isEmpty);
    });

    test('local-only mode calls searchLocal, never searchUnified', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(
        backend: backend,
        debounce: Duration.zero,
        unified: false,
      );
      addTearDown(controller.dispose);
      controller.setQuery('local query');
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls.length, 1);
      expect(backend.calls.first, 'local:local query:all');
      expect(backend.calls.any((c) => c.startsWith('unified:')), isFalse);
    });

    test('local-only mode with lyrics kind still calls searchLocal', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(
        backend: backend,
        debounce: Duration.zero,
        unified: false,
      );
      addTearDown(controller.dispose);
      controller.setQuery('words');
      controller.setKind(SearchKind.lyrics);
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls.last, 'local:words:lyrics');
    });

    test('retry() re-runs current query immediately', () async {
      final backend = FakeSearchBackend();
      var attempts = 0;
      backend.unifiedResponder = (query, kind) {
        attempts++;
        if (attempts == 1) {
          return SearchResponse(query: query, problem: SearchProblem.timeout);
        }
        return SearchResponse(query: query, remoteHits: [_remoteHit()]);
      };
      final controller = UnifiedSearchController(
        backend: backend,
        debounce: const Duration(hours: 1), // long debounce — retry bypasses it
      );
      addTearDown(controller.dispose);
      controller.setQuery('retry me');
      // Debounce hasn't fired; force the first attempt via retry.
      controller.retry();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.problem, SearchProblem.timeout);

      controller.retry();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.problem, isNull);
      expect(controller.remoteHits.length, 1);
      expect(attempts, 2);
    });

    test('empty query clears results and stops searching', () async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => _fullResponse(query);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('something');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.response, isNotNull);

      controller.setQuery('');
      expect(controller.response, isNull);
      expect(controller.searching, isFalse);
      expect(controller.hasQuery, isFalse);
    });

    test('setQuery with same value is a no-op', () async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      controller.setQuery('same');
      await Future<void>.delayed(Duration.zero);
      final callCount = backend.calls.length;
      controller.setQuery('same');
      await Future<void>.delayed(Duration.zero);
      expect(backend.calls.length, callCount);
    });
  });

  // ─── Widget tests ───

  group('SearchPage', () {
    Widget wrapPage(
      UnifiedSearchController controller, {
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
      ValueChanged<SearchHitItem>? onPlayLocal,
      ValueChanged<String>? onHitSaved,
      VoidCallback? onBack,
    }) {
      return MaterialApp(
        theme: playerTheme(brightness),
        locale: locale,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: SearchPage(
          controller: controller,
          onBack: onBack ?? () {},
          onPlayLocal: onPlayLocal,
          onHitSaved: onHitSaved,
        ),
      );
    }

    testWidgets('renders empty prompt on first launch (EN)', (tester) async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      expect(
        find.text('Find tracks, albums, artists and lyrics across all your sources.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('search-field')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-back')), findsOneWidget);
    });

    testWidgets('renders French empty prompt', (tester) async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, locale: const Locale('fr')));
      await tester.pumpAndSettle();
      expect(
        find.text('Trouve des titres, albums, artistes et paroles dans toutes tes sources.'),
        findsOneWidget,
      );
    });

    testWidgets('unified mode shows all 6 filter pills including Lyrics', (tester) async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(
        backend: backend,
        debounce: Duration.zero,
        unified: true,
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-pill-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-tracks')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-albums')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-artists')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-playlists')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-lyrics')), findsOneWidget);
    });

    testWidgets('local-only mode hides the Lyrics pill', (tester) async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(
        backend: backend,
        debounce: Duration.zero,
        unified: false,
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('search-pill-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-tracks')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-albums')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-artists')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-playlists')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-pill-lyrics')), findsNothing);
    });

    testWidgets('kind filter pills toggle and re-query', (tester) async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('search-pill-albums')));
      await tester.pumpAndSettle();
      expect(controller.kind, SearchKind.albums);

      await tester.tap(find.byKey(const ValueKey('search-pill-lyrics')));
      await tester.pumpAndSettle();
      expect(controller.kind, SearchKind.lyrics);
    });

    testWidgets('renders unified sections: local, online, lyrics', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => _fullResponse(query);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.text('In your library'), findsOneWidget);
      expect(find.text('Online'), findsOneWidget);
      expect(find.text('Lyrics'), findsWidgets); // pill + section header
      expect(find.text('Local Track'), findsOneWidget);
      expect(find.text('Remote Track'), findsWidgets);
    });

    testWidgets('renders French section headers', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => _fullResponse(query);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, locale: const Locale('fr')));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.text('Dans votre bibliothèque'), findsOneWidget);
      expect(find.text('En ligne'), findsOneWidget);
      expect(find.text('Paroles'), findsWidgets);
    });

    testWidgets('local-only mode shows only local section', (tester) async {
      final backend = FakeSearchBackend();
      backend.localResponder = (query, kind) =>
          SearchResponse(query: query, localHits: [_localHit()]);
      final controller = UnifiedSearchController(
        backend: backend,
        debounce: Duration.zero,
        unified: false,
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.text('In your library'), findsOneWidget);
      expect(find.text('Online'), findsNothing);
      expect(find.text('Local Track'), findsOneWidget);
    });

    testWidgets('provider badges are not rendered on remote hits or lyric matches', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        remoteHits: [_remoteHit(providerName: 'StreamCo')],
        lyricMatches: [_lyricMatch(providerName: 'LyricFind')],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(controller.remoteHits.single.providerName, 'StreamCo');
      expect(controller.lyricMatches.single.providerName, 'LyricFind');
      expect(find.byType(ProviderBadge), findsNothing);
      expect(find.text('StreamCo'), findsNothing);
      expect(find.text('LyricFind'), findsNothing);
    });

    testWidgets('Save button calls saveSearchHit and flips to Saved', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, remoteHits: [_remoteHit()]);
      String? savedId;
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, onHitSaved: (id) => savedId = id));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.byTooltip('Save'), findsOneWidget);
      final hit = controller.remoteHits.first;
      await tester.tap(find.byKey(ValueKey('search-save-${hit.hitKey}')));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Saved'), findsOneWidget);
      expect(controller.isSaved(hit), isTrue);
      expect(savedId, 'saved-${hit.id}');
    });

    testWidgets('local hit tap triggers onPlayLocal', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, localHits: [_localHit()]);
      SearchHitItem? played;
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, onPlayLocal: (hit) => played = hit));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Track'));
      await tester.pumpAndSettle();
      expect(played, isNotNull);
      expect(played!.title, 'Local Track');
    });

    testWidgets('partial-failure banner displays failed provider names', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        remoteHits: [_remoteHit()],
        failedProviders: ['BrokenSrc', 'DownProvider'],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-partial-failure-banner')), findsOneWidget);
      expect(find.text('Some sources are unavailable: BrokenSrc, DownProvider'), findsOneWidget);
      // Results still render alongside the banner.
      expect(find.text('Remote Track'), findsOneWidget);
    });

    testWidgets('partial-failure banner in French', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, failedProviders: ['BrokenSrc']);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, locale: const Locale('fr')));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.text('Certaines sources sont indisponibles : BrokenSrc'), findsOneWidget);
    });

    testWidgets('kind-gap hint banner displays unsupported kind providers', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        remoteHits: [_remoteHit()],
        kindGapProviders: ['YouTube Music'],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      controller.setKind(SearchKind.albums);
      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-kind-gap-banner')), findsOneWidget);
      expect(find.text('Albums search isn’t supported by: YouTube Music'), findsOneWidget);
      // Results still render alongside the hint, and no failure banner shows.
      expect(find.text('Remote Track'), findsOneWidget);
      expect(find.byKey(const ValueKey('search-partial-failure-banner')), findsNothing);
    });

    testWidgets('kind-gap hint banner in French', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, kindGapProviders: ['YouTube Music']);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, locale: const Locale('fr')));
      await tester.pumpAndSettle();

      controller.setKind(SearchKind.albums);
      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(
        find.text('La recherche « Albums » n’est pas prise en charge par : YouTube Music'),
        findsOneWidget,
      );
    });

    testWidgets('error banner shows typed message and Retry works', (tester) async {
      final backend = FakeSearchBackend();
      var attempts = 0;
      backend.unifiedResponder = (query, kind) {
        attempts++;
        if (attempts == 1) {
          return SearchResponse(query: query, problem: SearchProblem.offline);
        }
        return SearchResponse(query: query, remoteHits: [_remoteHit()]);
      };
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-error-banner')), findsOneWidget);
      expect(find.text('You are offline. Connect to the internet and try again.'), findsOneWidget);
      expect(find.byKey(const ValueKey('search-error-retry')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('search-error-retry')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-error-banner')), findsNothing);
      expect(find.text('Remote Track'), findsOneWidget);
      expect(attempts, 2);
    });

    testWidgets('error banner shows French typed message', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, problem: SearchProblem.offline);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, locale: const Locale('fr')));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(find.text('Hors connexion. Connecte-toi à Internet et réessaie.'), findsOneWidget);
      expect(find.text('Réessayer'), findsOneWidget);
    });

    testWidgets('no results state shows query', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(query: query);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      controller.setQuery('zzzznothing');
      await tester.pumpAndSettle();

      expect(find.text('No results for “zzzznothing”'), findsOneWidget);
    });

    testWidgets('clear button clears the query and results', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => _fullResponse(query);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();

      // Type into the field.
      await tester.enterText(find.byKey(const ValueKey('search-field')), 'test');
      await tester.pumpAndSettle();
      expect(controller.query, 'test');
      expect(find.text('Local Track'), findsOneWidget);

      // Clear button appears and works.
      expect(find.byKey(const ValueKey('search-clear')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('search-clear')));
      await tester.pumpAndSettle();
      expect(controller.query, isEmpty);
      expect(controller.response, isNull);
    });

    testWidgets('back button fires onBack', (tester) async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      var backCount = 0;
      await tester.pumpWidget(wrapPage(controller, onBack: () => backCount++));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search-back')));
      await tester.pumpAndSettle();
      expect(backCount, 1);
    });

    testWidgets('zero BackdropFilter in tree', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => _fullResponse(query);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      controller.setQuery('test');
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('FR filter pill labels', (tester) async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, locale: const Locale('fr')));
      await tester.pumpAndSettle();
      expect(find.text('Tout'), findsOneWidget);
      expect(find.text('Titres'), findsOneWidget);
      expect(find.text('Albums'), findsOneWidget);
      expect(find.text('Artistes'), findsOneWidget);
      expect(find.text('Playlists'), findsOneWidget);
      expect(find.text('Paroles'), findsOneWidget);
    });

    // ─── Accessibility: 2.0x text scale on 360x640 ───

    testWidgets('touch targets >= 48dp, no overflow: 2.0x Zinc EN 360x640', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => _fullResponse(query);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, textScale: 2.0));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      // Back button.
      final backSize = tester.getSize(find.byKey(const ValueKey('search-back')));
      expect(backSize.width, greaterThanOrEqualTo(48));
      expect(backSize.height, greaterThanOrEqualTo(48));

      // Filter pills must expand past 48dp at 2.0x text scale instead of clipping labels.
      for (final kind in ['all', 'tracks', 'albums', 'artists', 'playlists', 'lyrics']) {
        final pill = find.byKey(ValueKey('search-pill-$kind'));
        if (pill.evaluate().isEmpty) continue; // scrolled out of horizontal view
        final size = tester.getSize(pill);
        expect(size.height, greaterThan(48), reason: 'pill $kind should expand at 2.0x');
      }

      // Save button on remote hit.
      final hit = controller.remoteHits.first;
      final saveSize = tester.getSize(find.byKey(ValueKey('search-save-${hit.hitKey}')));
      expect(saveSize.height, greaterThanOrEqualTo(48));
      expect(saveSize.width, greaterThanOrEqualTo(48));
    });

    testWidgets('touch targets >= 48dp, no overflow: 2.0x Graphite FR 360x640', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => _fullResponse(query);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        wrapPage(
          controller,
          locale: const Locale('fr'),
          brightness: Brightness.dark,
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      final backSize = tester.getSize(find.byKey(const ValueKey('search-back')));
      expect(backSize.width, greaterThanOrEqualTo(48));
      expect(backSize.height, greaterThanOrEqualTo(48));

      final hit = controller.remoteHits.first;
      final saveSize = tester.getSize(find.byKey(ValueKey('search-save-${hit.hitKey}')));
      expect(saveSize.height, greaterThanOrEqualTo(48));
      expect(saveSize.width, greaterThanOrEqualTo(48));

      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('touch targets >= 48dp with error banner: 2.0x Zinc EN 360x640', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, problem: SearchProblem.timeout);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, textScale: 2.0));
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      final retrySize = tester.getSize(find.byKey(const ValueKey('search-error-retry')));
      expect(retrySize.height, greaterThanOrEqualTo(48));
    });

    testWidgets('touch targets >= 48dp with partial-failure banner: 2.0x Graphite FR', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, remoteHits: [_remoteHit()], failedProviders: ['BrokenSrc']);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        wrapPage(
          controller,
          locale: const Locale('fr'),
          brightness: Brightness.dark,
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();

      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('search-partial-failure-banner')), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('multiple local hits with empty pluginId/providerId render with distinct keys', (
      tester,
    ) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        localHits: const [
          SearchHitItem(
            id: 'media-1',
            providerId: '',
            pluginId: '',
            providerName: '',
            kind: SearchKind.tracks,
            title: 'Local Track One',
            isLocal: true,
          ),
          SearchHitItem(
            id: 'media-2',
            providerId: '',
            pluginId: '',
            providerName: '',
            kind: SearchKind.tracks,
            title: 'Local Track Two',
            isLocal: true,
          ),
        ],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      controller.setQuery('local');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('search-hit-local/media-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-hit-local/media-2')), findsOneWidget);
    });

    testWidgets('local non-track hits (album/artist/playlist) do not trigger playback on tap', (
      tester,
    ) async {
      final played = <SearchHitItem>[];
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => const SearchResponse(
        query: 'kind',
        localHits: [
          SearchHitItem(
            id: 'album-1',
            providerId: '',
            pluginId: '',
            providerName: '',
            kind: SearchKind.albums,
            title: 'Local Album',
            isLocal: true,
          ),
          SearchHitItem(
            id: 'track-1',
            providerId: '',
            pluginId: '',
            providerName: '',
            kind: SearchKind.tracks,
            title: 'Playable Track',
            isLocal: true,
          ),
        ],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, onPlayLocal: played.add));
      controller.setQuery('kind');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Local Album'));
      await tester.pump();
      expect(played, isEmpty);

      await tester.tap(find.text('Playable Track'));
      await tester.pump();
      expect(played.map((h) => h.id), ['track-1']);
    });

    testWidgets('Lyrics filter pill shows only lyric matches and hides local/remote hits', (
      tester,
    ) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) => SearchResponse(
        query: query,
        localHits: [_localHit()],
        remoteHits: [_remoteHit()],
        lyricMatches: [_lyricMatch(title: 'Lyric Only Match')],
      );
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      controller.setKind(SearchKind.lyrics);
      controller.setQuery('test');
      await tester.pumpAndSettle();

      expect(controller.localHits, isEmpty);
      expect(controller.remoteHits, isEmpty);
      expect(controller.lyricMatches, hasLength(1));
      expect(find.text('Local Track'), findsNothing);
      expect(find.text('Remote Track'), findsNothing);
      expect(find.text('Lyric Only Match'), findsOneWidget);
    });

    testWidgets('failedProviders banner replaces the contradictory no-results prompt', (
      tester,
    ) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, failedProviders: const ['BrokenProvider']);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      controller.setQuery('missing');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-partial-failure-banner')), findsOneWidget);
      // The banner explains the emptiness; "No results for …" must not
      // contradict it.
      expect(find.textContaining('No results for'), findsNothing);
    });

    testWidgets('kind-gap banner replaces the contradictory no-results prompt', (tester) async {
      final backend = FakeSearchBackend();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, kindGapProviders: const ['YouTube Music']);
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      controller.setKind(SearchKind.albums);
      controller.setQuery('missing');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search-kind-gap-banner')), findsOneWidget);
      expect(find.textContaining('No results for'), findsNothing);
    });

    testWidgets('widget double-tap on Save deduplicates backend saveSearchHit calls', (
      tester,
    ) async {
      final backend = FakeSearchBackend();
      final saveCompleter = Completer<SaveSearchHitResult>();
      backend.unifiedResponder = (query, kind) =>
          SearchResponse(query: query, remoteHits: [_remoteHit()]);
      backend.saveResponder = (_) => saveCompleter.future;
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      controller.setQuery('test');
      await tester.pumpAndSettle();

      final saveBtn = find.byKey(ValueKey('search-save-${_remoteHit().hitKey}'));
      await tester.tap(saveBtn);
      await tester.pump();
      await tester.tap(saveBtn);
      await tester.pump();

      expect(backend.calls.where((c) => c.startsWith('save:')), hasLength(1));
      saveCompleter.complete(const SaveSearchHitResult(savedId: 'saved-1'));
      await tester.pumpAndSettle();
      expect(controller.isSaved(_remoteHit()), isTrue);
    });

    testWidgets('rapid typing during debounce does not bump resultsVersion or kindListenable', (
      tester,
    ) async {
      final backend = FakeSearchBackend();
      final controller = UnifiedSearchController(
        backend: backend,
        debounce: const Duration(milliseconds: 200),
      );
      addTearDown(controller.dispose);

      var resultsRebuilds = 0;
      var kindRebuilds = 0;
      controller.resultsVersion.addListener(() => resultsRebuilds++);
      controller.kindListenable.addListener(() => kindRebuilds++);

      controller.setQuery('b');
      controller.setQuery('bo');
      controller.setQuery('boh');
      controller.setQuery('bohe');
      controller.setQuery('bohemian');

      // Only the initial empty->non-empty transition bumps resultsVersion.
      expect(resultsRebuilds, 1);
      expect(kindRebuilds, 0);

      // Whitespace-only query returns cleanly to idle without dispatching search.
      controller.setQuery('   ');
      expect(controller.hasQuery, isFalse);
      expect(controller.searching, isFalse);
      expect(backend.calls, isEmpty);
    });

    test('save error from prior query generation does not leak into a new query', () async {
      final backend = FakeSearchBackend();
      final saveCompleter = Completer<SaveSearchHitResult>();
      backend.saveResponder = (_) => saveCompleter.future;
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);

      final saveFuture = controller.saveHit(_remoteHit());
      controller.setQuery('new query');
      saveCompleter.complete(const SaveSearchHitResult(problem: SearchProblem.offline));
      await saveFuture;

      expect(controller.saveProblem, isNull);
    });

    test('setKind during in-flight search discards stale reply from prior kind', () async {
      final backend = FakeSearchBackend();
      final firstReply = Completer<SearchResponse>();
      final secondReply = Completer<SearchResponse>();
      var callCount = 0;
      backend.unifiedAsyncResponder = (query, kind) {
        callCount++;
        return callCount == 1 ? firstReply.future : secondReply.future;
      };
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      addTearDown(controller.dispose);

      controller.setQuery('miles');
      await Future<void>.delayed(Duration.zero);
      controller.setKind(SearchKind.albums);
      await Future<void>.delayed(Duration.zero);

      firstReply.complete(
        SearchResponse(
          query: 'miles',
          remoteHits: [_remoteHit(title: 'Stale')],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.remoteHits, isEmpty);
      expect(controller.searching, isTrue);

      secondReply.complete(
        SearchResponse(
          query: 'miles',
          remoteHits: [_remoteHit(title: 'Fresh Album', kind: SearchKind.albums)],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.searching, isFalse);
      expect(controller.remoteHits.single.title, 'Fresh Album');
    });

    test('dispose swallows PlatformException from cancelSearch cleanly', () async {
      final backend = _ThrowingCancelBackend();
      final controller = UnifiedSearchController(backend: backend, debounce: Duration.zero);
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(backend.cancelAttempts, 1);
    });
  });
}

final class _ThrowingCancelBackend implements SearchBackend {
  int cancelAttempts = 0;

  @override
  Future<void> cancelSearch() async {
    cancelAttempts++;
    throw PlatformException(code: 'detached');
  }

  @override
  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit) async => const SaveSearchHitResult();

  @override
  Future<SearchResponse> searchLocal(
    String query,
    SearchUniverse universe,
    SearchKind kind,
  ) async => SearchResponse(query: query);

  @override
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  ) async => SearchResponse(query: query);
}
