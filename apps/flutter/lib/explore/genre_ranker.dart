import 'dart:math';

import '../playback.g.dart';

class GenreRanker {
  static const recentWindow = 30;
  static const decay = 0.82;
  static const recentWeight = 3.0;
  static const habitWeight = 1.2;
  static const favoriteWeight = 1.5;
  static const tieBreakStep = 0.001;
  static const hysteresisMargin = 0.35;

  final _recent = <String>[];
  final _plays = <String, int>{};
  var _liked = <String, int>{};
  int _totalLiked = 0;
  String? _activeId;
  bool _pending = false;
  GenreRanker(List<String> defaultOrder) : _order = List.unmodifiable(defaultOrder.toSet()) {
    _ranked = _order;
  }

  List<String> _order;
  late List<String> _ranked;
  late Map<String, int> _positions = _indices(_order);
  bool _displayed = false;
  bool _resetOrder = false;

  static Map<String, int> _indices(List<String> ids) => {for (final (i, id) in ids.indexed) id: i};
  List<String> get ranked => _ranked;
  bool get hasPendingReorder => _pending;

  void setDisplayed(bool displayed) {
    _displayed = displayed;
    if (!displayed) commitIfDirty();
  }

  void _changed(bool frozen) {
    _pending = true;
    if (!frozen) commitIfDirty();
  }

  void syncCatalogOrder(List<String> nextDefaultOrder, {bool frozen = false}) {
    final next = nextDefaultOrder.toSet().toList();
    if (next.length == _order.length && next.indexed.every((e) => _order[e.$1] == e.$2)) return;
    _order = List.unmodifiable(next);
    _positions = _indices(next);
    _recent.removeWhere((id) => !_positions.containsKey(id));
    _plays.removeWhere((id, _) => !_positions.containsKey(id));
    _liked.removeWhere((id, _) => !_positions.containsKey(id));
    _totalLiked = _liked.values.fold(0, (sum, count) => sum + count);
    _resetOrder = true;
    _changed(frozen);
  }

  double scoreOf(String genre) {
    var recent = 0.0;
    for (final item in _recent.reversed) {
      recent = recent * decay + (item == genre ? 1 : 0);
    }
    final habit = log(1 + (_plays[genre] ?? 0));
    final favorite = (_liked[genre] ?? 0) / max(1, _totalLiked);
    return recentWeight * recent +
        habitWeight * habit +
        favoriteWeight * favorite +
        tieBreakStep * (_order.length - (_positions[genre] ?? _order.length));
  }

  /// Use for explicit plays when the caller is not also observing that event.
  void recordPlay(String categoryId, {bool frozen = false}) {
    if (!_positions.containsKey(categoryId)) return;
    if (_recent.length == recentWindow) _recent.removeLast();
    _recent.insert(0, categoryId);
    _plays[categoryId] = (_plays[categoryId] ?? 0) + 1;
    _changed(frozen);
  }

  /// Count the first playing observation of each active ID. Pausing the same
  /// track preserves its session. Clearing or replacing it ends that session.
  bool observePlayback({
    required Track? current,
    required bool playing,
    required String? Function(String trackId) genreOf,
  }) {
    if (current?.id != _activeId) _activeId = null;
    if (current == null || !playing || current.id == _activeId) return false;
    final genre = genreOf(current.id);
    if (genre == null || !_positions.containsKey(genre)) return false;
    _activeId = current.id;
    recordPlay(genre);
    return true;
  }

  void syncFavorites(Iterable<String> favoriteCategoryIds, {bool frozen = false}) {
    final counts = <String, int>{};
    var total = 0;
    for (final id in favoriteCategoryIds) {
      if (!_positions.containsKey(id)) continue;
      counts[id] = (counts[id] ?? 0) + 1;
      total++;
    }
    if (_order.every((id) => counts[id] == _liked[id])) return;
    _liked = counts;
    _totalLiked = total;
    _changed(frozen);
  }

  void commitIfDirty() {
    if (!_pending || _displayed) return;
    _applyPending();
  }

  /// Commits any pending reorder immediately without changing display state.
  void commitPending() {
    if (!_pending) return;
    _applyPending();
  }

  void _applyPending() {
    _pending = false;
    final scores = {for (final id in _order) id: scoreOf(id)};
    final next = (_resetOrder ? _order : _ranked).toList();
    var changed = _resetOrder;
    _resetOrder = false;
    // Each insertion leaves the prefix stable. A displaced neighbor only
    // moves down behind a strictly stronger item.
    for (var i = 1; i < next.length; i++) {
      final candidate = next[i];
      var j = i;
      while (j > 0 && scores[candidate]! > scores[next[j - 1]]! + hysteresisMargin) {
        next[j] = next[j - 1];
        j--;
        changed = true;
      }
      next[j] = candidate;
    }
    if (changed) _ranked = List.unmodifiable(next);
  }
}
