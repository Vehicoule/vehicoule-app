import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'search_models.dart';

/// Drives unified (Explore) and local-only (Library) search with debounced
/// queries, generation fencing against stale replies, and transient remote-hit
/// save state.
///
/// Every state-changing entry point bumps `_generation`; async completions
/// only apply when their generation is still current, so a slow reply can
/// never overwrite a newer query, kind, or cancellation. The spinner is
/// owned by the current generation and always resets cleanly.
final class UnifiedSearchController extends ChangeNotifier {
  UnifiedSearchController({
    required this.backend,
    this.debounce = const Duration(milliseconds: 200),
    this.unified = true,
    this.universe = SearchUniverse.music,
  });

  final SearchBackend backend;

  /// Debounce between the last keystroke and the backend round-trip.
  /// Injectable so tests run deterministically with `Duration.zero`.
  final Duration debounce;

  /// `true` for Explore unified search (local + remote + lyrics),
  /// `false` for Library local-only search.
  final bool unified;

  final SearchUniverse universe;

  String _query = '';
  SearchKind _kind = SearchKind.all;
  SearchResponse? _response;
  SearchProblem? _problem;
  SearchProblem? _saveProblem;
  bool _searching = false;
  int _generation = 0;
  Timer? _debounceTimer;
  bool _disposed = false;
  final Set<String> _savingHitKeys = {};
  final Map<String, String> _savedHitIds = {};

  String get query => _query;
  SearchKind get kind => _kind;
  SearchResponse? get response => _response;
  SearchProblem? get problem => _problem;
  SearchProblem? get saveProblem => _saveProblem;
  bool get searching => _searching;
  bool get hasQuery => _query.trim().isNotEmpty;

  List<SearchHitItem> get localHits => _response?.localHits ?? const [];
  List<SearchHitItem> get remoteHits => _response?.remoteHits ?? const [];
  List<SearchLyricMatch> get lyricMatches => _response?.lyricMatches ?? const [];
  List<String> get failedProviders => _response?.failedProviders ?? const [];

  /// Remote hit keys currently being saved: `$pluginId/$providerId`.
  Set<String> get savingHitKeys => Set.unmodifiable(_savingHitKeys);

  /// Remote hit key → newly saved library ID, once a save succeeded.
  Map<String, String> get savedHitIds => Map.unmodifiable(_savedHitIds);

  bool isSaving(SearchHitItem hit) => _savingHitKeys.contains(hit.hitKey);
  bool isSaved(SearchHitItem hit) => _savedHitIds.containsKey(hit.hitKey);
  String? savedIdFor(SearchHitItem hit) => _savedHitIds[hit.hitKey];

  bool get _includeLyrics => unified && (_kind == SearchKind.all || _kind == SearchKind.lyrics);

  void setQuery(String value) {
    if (_disposed || value == _query) return;
    _query = value;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _problem = null;
    _saveProblem = null;
    if (!hasQuery) {
      _response = null;
      _searching = false;
      notifyListeners();
      return;
    }
    _searching = true;
    notifyListeners();
    final gen = _generation;
    _debounceTimer = Timer(debounce, () => _runSearch(gen));
  }

  void setKind(SearchKind value) {
    if (_disposed || value == _kind) return;
    _kind = value;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _problem = null;
    if (!hasQuery) {
      notifyListeners();
      return;
    }
    _searching = true;
    notifyListeners();
    final gen = _generation;
    _debounceTimer = Timer(debounce, () => _runSearch(gen));
  }

  /// Re-runs the current query immediately, bypassing the debounce.
  void retry() {
    if (_disposed || !hasQuery) return;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _problem = null;
    _searching = true;
    notifyListeners();
    _runSearch(_generation);
  }

  /// Clears the query and all results, cancelling any pending search.
  void clear() {
    if (_disposed) return;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _query = '';
    _response = null;
    _problem = null;
    _saveProblem = null;
    _searching = false;
    notifyListeners();
  }

  /// Cancels any pending or in-flight search and resets the spinner.
  Future<void> cancel() async {
    if (_disposed) return;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _searching = false;
    notifyListeners();
    await backend.cancelSearch();
  }

  Future<void> _runSearch(int gen) async {
    SearchResponse? response;
    SearchProblem? caught;
    try {
      response = unified
          ? await backend.searchUnified(_query, universe, _kind, _includeLyrics)
          : await backend.searchLocal(_query, universe, _kind);
    } on PlatformException {
      caught = SearchProblem.disconnected;
    } catch (_) {
      caught = SearchProblem.failed;
    }
    if (_disposed) return;
    if (gen != _generation) {
      // Stale reply: discard entirely. The current generation owns the
      // spinner and result state; nothing leaks across generations.
      return;
    }
    _searching = false;
    final problem = caught ?? response?.problem;
    if (problem != null) {
      _problem = problem;
      _response = null;
    } else if (response != null) {
      _response = response;
      _problem = null;
    }
    notifyListeners();
  }

  /// Saves a transient remote hit into the library. Duplicate taps while a
  /// save is in flight or already succeeded are ignored.
  Future<void> saveHit(SearchHitItem hit) async {
    if (_disposed) return;
    final key = hit.hitKey;
    if (_savingHitKeys.contains(key) || _savedHitIds.containsKey(key)) return;
    _savingHitKeys.add(key);
    _saveProblem = null;
    notifyListeners();
    SaveSearchHitResult? result;
    SearchProblem? caught;
    try {
      result = await backend.saveSearchHit(hit);
    } on PlatformException {
      caught = SearchProblem.disconnected;
    } catch (_) {
      caught = SearchProblem.failed;
    }
    if (_disposed) return;
    _savingHitKeys.remove(key);
    final problem = caught ?? result?.problem;
    final savedId = result?.savedId;
    if (problem == null && savedId != null) {
      _savedHitIds[key] = savedId;
      _saveProblem = null;
    } else {
      _saveProblem = problem ?? SearchProblem.failed;
    }
    notifyListeners();
  }

  void dismissSaveProblem() {
    if (_disposed || _saveProblem == null) return;
    _saveProblem = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    unawaited(backend.cancelSearch());
    super.dispose();
  }
}
