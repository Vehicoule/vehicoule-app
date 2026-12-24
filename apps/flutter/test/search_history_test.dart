import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/search/search_controller.dart';
import 'package:vehicoule/search/search_history.dart';
import 'package:vehicoule/search/search_models.dart';
import 'package:vehicoule/search/search_page.dart';

final class _FakeSearchBackend implements SearchBackend {
  final List<String> queries = <String>[];

  @override
  Future<void> cancelSearch() async {}

  @override
  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit) async =>
      SaveSearchHitResult(savedId: hit.id);

  @override
  Future<SearchResponse> searchLocal(String query, SearchUniverse universe, SearchKind kind) async {
    queries.add(query);
    return SearchResponse(query: query);
  }

  @override
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  ) async {
    queries.add(query);
    return SearchResponse(query: query);
  }
}

void main() {
  group('SearchHistoryStore', () {
    test('records most-recent-first, deduplicates case-insensitively, and caps size', () async {
      final store = SearchHistoryStore(maxEntries: 3);
      await store.record('  Daft Punk  ');
      await store.record('Radiohead');
      await store.record('daft punk');
      await store.record('Air');
      await store.record('Justice');
      await store.record('   ');

      expect(store.items, <String>['Justice', 'Air', 'daft punk']);
    });

    test('persists and reloads across instances and handles corrupt files', () async {
      final dir = await Directory.systemTemp.createTemp('vehicoule-search-history-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/search_history.json');

      final store1 = SearchHistoryStore(file: file);
      await store1.record('Bohemian Rhapsody');
      await store1.record('Pink Floyd');
      await store1.remove('bohemian rhapsody');
      expect(store1.items, <String>['Pink Floyd']);

      final store2 = SearchHistoryStore(file: file);
      await store2.load();
      expect(store2.items, <String>['Pink Floyd']);

      await store2.clear();
      final store3 = SearchHistoryStore(file: file);
      await store3.load();
      expect(store3.items, isEmpty);

      await file.writeAsString('{not valid json');
      final store4 = SearchHistoryStore(file: file);
      await store4.load();
      expect(store4.items, isEmpty);
    });
  });

  group('SearchPage history UI', () {
    testWidgets('shows recent searches, taps to rerun, removes item, and clears all', (
      tester,
    ) async {
      final backend = _FakeSearchBackend();
      final history = SearchHistoryStore();
      await history.record('Daft Punk');
      await history.record('Queen');

      final controller = UnifiedSearchController(
        backend: backend,
        history: history,
        debounce: Duration.zero,
      );
      addTearDown(controller.dispose);
      addTearDown(history.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchPage(controller: controller, onBack: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Queen'), findsOneWidget);
      expect(find.text('Daft Punk'), findsOneWidget);

      // Remove one entry
      await tester.tap(find.byKey(const ValueKey('search-history-remove-0')));
      await tester.pumpAndSettle();
      expect(history.items, <String>['Daft Punk']);

      // Tap remaining entry to search immediately
      await tester.tap(find.byKey(const ValueKey('search-history-item-0')));
      await tester.pumpAndSettle();
      expect(backend.queries, contains('Daft Punk'));
      expect(controller.query, 'Daft Punk');

      // Submit a new query
      await tester.enterText(find.byKey(const ValueKey('search-field')), 'Air');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(history.items, <String>['Air', 'Daft Punk']);

      // Clear text field to show recent searches again and clear all
      await tester.tap(find.byKey(const ValueKey('search-clear')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('search-history-clear')));
      await tester.pumpAndSettle();
      expect(history.items, isEmpty);
    });
  });
}
