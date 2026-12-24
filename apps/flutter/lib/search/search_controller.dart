import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'search_history.dart';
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
    this.history,
    this.debounce = const Duration(milliseconds: 200),
    this.unified = true,
    this.universe = SearchUniverse.music,
  }) {
    final store = history;
    if (store != null) {
      unawaited(store.load());
    }
  }

  final SearchBackend backend;
  final SearchHistoryStore? history;

  /// Debounce between the last keystroke and the backend round-trip.
  /// Injectable so tests run deterministically with `Duration.zero`.
  final Duration debounce;

  /// `true` for Explore unified search (local + remote + lyrics),
  /// `false` for Library local-only search.
  final bool unified;

  final SearchUniverse universe;

  final ValueNotifier<SearchKind> _kindNotifier = ValueNotifier(SearchKind.all);
  final ValueNotifier<int> _bannersVersion = ValueNotifier(0);
  final ValueNotifier<int> _resultsVersion = ValueNotifier(0);
  final ValueNotifier<int> _saveStateVersion = ValueNotifier(0);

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

  /// Fine-grained listenables so `SearchPage` rebuilds only affected subtrees
  /// at 120 Hz rather than rebuilding the full page on every keystroke.
  ValueListenable<SearchKind> get kindListenable => _kindNotifier;
  ValueListenable<int> get bannersVersion => _bannersVersion;
  ValueListenable<int> get resultsVersion => _resultsVersion;
  ValueListenable<int> get saveStateVersion => _saveStateVersion;
  ValueListenable<List<String>>? get historyListenable => history?.entries;
  List<String> get historyEntries => history?.entries.value ?? const <String>[];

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
  List<String> get kindGapProviders => _response?.kindGapProviders ?? const [];

  /// Remote hit key → newly saved library ID, once a save succeeded.
  Map<String, String> get savedHitIds => Map.unmodifiable(_savedHitIds);

  bool isSaving(SearchHitItem hit) => _savingHitKeys.contains(hit.hitKey);
  bool isSaved(SearchHitItem hit) => _savedHitIds.containsKey(hit.hitKey);
  String? savedIdFor(SearchHitItem hit) => _savedHitIds[hit.hitKey];

  bool get _includeLyrics => unified && (_kind == SearchKind.all || _kind == SearchKind.lyrics);

  void _bumpBanners() => _bannersVersion.value++;
  void _bumpResults() => _resultsVersion.value++;
  void _bumpSaveState() => _saveStateVersion.value++;

  void setQuery(String value) {
    if (_disposed || value == _query) return;
    final hadQuery = hasQuery;
    final wasSearching = _searching;
    final hadBanner = _problem != null || _saveProblem != null;
    final hadResponse = _response != null;
    _query = value;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _problem = null;
    _saveProblem = null;
    if (!hasQuery) {
      final hadProviderNotices = failedProviders.isNotEmpty || kindGapProviders.isNotEmpty;
      _response = null;
      _searching = false;
      if (hadBanner || hadProviderNotices) _bumpBanners();
      if (hadQuery || wasSearching || hadResponse) _bumpResults();
      notifyListeners();
      return;
    }
    _searching = true;
    if (hadBanner) _bumpBanners();
    if (!hadQuery || !wasSearching || hadBanner) _bumpResults();
    notifyListeners();
    final gen = _generation;
    _debounceTimer = Timer(debounce, () => _runSearch(gen));
  }

  void setKind(SearchKind value) {
    if (_disposed || value == _kind) return;
    final hadBanner = _problem != null || _saveProblem != null;
    _kind = value;
    _kindNotifier.value = value;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _problem = null;
    _saveProblem = null;
    if (hadBanner) _bumpBanners();
    if (!hasQuery) {
      notifyListeners();
      return;
    }
    final wasSearching = _searching;
    _searching = true;
    if (!wasSearching || hadBanner) _bumpResults();
    notifyListeners();
    final gen = _generation;
    _debounceTimer = Timer(debounce, () => _runSearch(gen));
  }

  /// Records the current non-empty query in search history, if configured.
  void recordCurrentQuery() {
    if (_disposed || !hasQuery) return;
    final store = history;
    if (store != null) {
      unawaited(store.record(_query));
    }
  }

  /// Submits the current query: saves it to history and runs immediately.
  void submit() {
    if (_disposed || !hasQuery) return;
    recordCurrentQuery();
    retry();
  }

  /// Applies a query from search history, promotes it to the top, and searches immediately.
  void selectHistory(String value) {
    final trimmed = value.trim();
    if (_disposed || trimmed.isEmpty) return;
    _query = trimmed;
    final store = history;
    if (store != null) {
      unawaited(store.record(trimmed));
    }
    retry();
  }

  void removeHistory(String query) {
    if (_disposed) return;
    final store = history;
    if (store != null) {
      unawaited(store.remove(query));
    }
  }

  void clearHistory() {
    if (_disposed) return;
    final store = history;
    if (store != null) {
      unawaited(store.clear());
    }
  }

  /// Re-runs the current query immediately, bypassing the debounce.
  void retry() {
    if (_disposed || !hasQuery) return;
    final hadBanner = _problem != null || _saveProblem != null;
    final wasSearching = _searching;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _problem = null;
    _saveProblem = null;
    _searching = true;
    if (hadBanner) _bumpBanners();
    if (!wasSearching || hadBanner) _bumpResults();
    notifyListeners();
    _runSearch(_generation);
  }

  /// Clears the query and all results, cancelling any pending search.
  void clear() {
    if (_disposed) return;
    final hadQuery = hasQuery;
    final wasSearching = _searching;
    final hadBanner =
        _problem != null ||
        _saveProblem != null ||
        failedProviders.isNotEmpty ||
        kindGapProviders.isNotEmpty;
    final hadResponse = _response != null;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _query = '';
    _response = null;
    _problem = null;
    _saveProblem = null;
    _searching = false;
    if (hadBanner) _bumpBanners();
    if (hadQuery || wasSearching || hadResponse) _bumpResults();
    notifyListeners();
  }

  /// Cancels any pending or in-flight search and resets the spinner.
  Future<void> cancel() async {
    if (_disposed) return;
    final wasSearching = _searching;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _searching = false;
    if (wasSearching) _bumpResults();
    notifyListeners();
    await backend.cancelSearch().catchError((_) {});
  }

  Future<void> _runSearch(int gen) async {
    final activeKind = _kind;
    SearchResponse? response;
    SearchProblem? caught;
    try {
      response = unified
          ? await backend.searchUnified(_query, universe, activeKind, _includeLyrics)
          : await backend.searchLocal(_query, universe, activeKind);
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
      // Defense-in-depth: Lyrics pill scopes results exclusively to lyric
      // matches so unfiltered local/remote items never leak into the Lyrics view.
      _response = activeKind == SearchKind.lyrics
          ? SearchResponse(
              query: response.query,
              lyricMatches: response.lyricMatches,
              failedProviders: response.failedProviders,
              kindGapProviders: response.kindGapProviders,
            )
          : response;
      _problem = null;
    }
    _bumpBanners();
    _bumpResults();
    notifyListeners();
  }

  /// Saves a transient remote hit into the library. Duplicate taps while a
  /// save is in flight or already succeeded are ignored.
  Future<void> saveHit(SearchHitItem hit) async {
    if (_disposed) return;
    final key = hit.hitKey;
    if (_savingHitKeys.contains(key) || _savedHitIds.containsKey(key)) return;
    final gen = _generation;
    final hadSaveProblem = _saveProblem != null;
    _savingHitKeys.add(key);
    _saveProblem = null;
    if (hadSaveProblem) _bumpBanners();
    _bumpSaveState();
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
    var bannerChanged = false;
    if (problem == null && savedId != null) {
      _savedHitIds[key] = savedId;
      if (gen == _generation && _saveProblem != null) {
        _saveProblem = null;
        bannerChanged = true;
      }
    } else if (gen == _generation) {
      // Only surface save failure if still on the same search generation so
      // stale save errors do not leak into a subsequent query or kind filter.
      _saveProblem = problem ?? SearchProblem.failed;
      bannerChanged = true;
    }
    if (bannerChanged) _bumpBanners();
    _bumpSaveState();
    notifyListeners();
  }

  void dismissSaveProblem() {
    if (_disposed || _saveProblem == null) return;
    _saveProblem = null;
    _bumpBanners();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    unawaited(backend.cancelSearch().catchError((_) {}));
    _kindNotifier.dispose();
    _bannersVersion.dispose();
    _resultsVersion.dispose();
    _saveStateVersion.dispose();
    super.dispose();
  }
}
