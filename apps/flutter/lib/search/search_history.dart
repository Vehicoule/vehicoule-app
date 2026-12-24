import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Persists recent search queries (most-recent-first, case-insensitive dedupe,
/// bounded length) with an optional JSON backing file.
///
/// When [file] is `null`, the store operates purely in memory so widget tests
/// and callers without a writable directory work without extra setup.
final class SearchHistoryStore {
  SearchHistoryStore({this.file, this.maxEntries = 20}) : assert(maxEntries > 0);

  final File? file;
  final int maxEntries;

  final ValueNotifier<List<String>> _entries = ValueNotifier<List<String>>(const <String>[]);
  Future<void>? _loadFuture;
  bool _loaded = false;
  Future<void> _writeChain = Future<void>.value();

  ValueListenable<List<String>> get entries => _entries;
  List<String> get items => _entries.value;

  /// Loads persisted entries once. Missing or corrupt files are ignored cleanly.
  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loadFuture ??= _loadInternal();
  }

  Future<void> _loadInternal() async {
    final target = file;
    if (target == null) {
      _loaded = true;
      return;
    }
    try {
      if (await target.exists()) {
        final raw = await target.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final parsed = <String>[];
          final seen = <String>{};
          for (final entry in decoded) {
            if (entry is! String) continue;
            final trimmed = entry.trim();
            if (trimmed.isEmpty) continue;
            if (seen.add(trimmed.toLowerCase())) {
              parsed.add(trimmed);
              if (parsed.length >= maxEntries) break;
            }
          }
          // Merge any queries recorded while load() was in flight ahead of disk state.
          final merged = <String>[];
          final mergedSeen = <String>{};
          for (final item in <String>[..._entries.value, ...parsed]) {
            if (mergedSeen.add(item.toLowerCase())) {
              merged.add(item);
              if (merged.length >= maxEntries) break;
            }
          }
          _entries.value = List<String>.unmodifiable(merged);
        }
      }
    } catch (_) {
      // Corrupt or unreadable history file must never break search.
    } finally {
      _loaded = true;
    }
  }

  /// Adds [query] to the front of the history list, deduplicating case-insensitively.
  Future<void> record(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    await load();
    final key = trimmed.toLowerCase();
    final next = <String>[
      trimmed,
      for (final item in _entries.value)
        if (item.toLowerCase() != key) item,
    ];
    if (next.length > maxEntries) {
      next.removeRange(maxEntries, next.length);
    }
    _entries.value = List<String>.unmodifiable(next);
    await _persist();
  }

  /// Removes all entries matching [query] case-insensitively.
  Future<void> remove(String query) async {
    await load();
    final key = query.trim().toLowerCase();
    final next = <String>[
      for (final item in _entries.value)
        if (item.toLowerCase() != key) item,
    ];
    if (next.length == _entries.value.length) return;
    _entries.value = List<String>.unmodifiable(next);
    await _persist();
  }

  /// Clears all saved search queries.
  Future<void> clear() async {
    await load();
    if (_entries.value.isEmpty) return;
    _entries.value = const <String>[];
    await _persist();
  }

  Future<void> _persist() {
    final target = file;
    if (target == null) return Future<void>.value();
    final snapshot = List<String>.of(_entries.value);
    _writeChain = _writeChain.then((_) async {
      try {
        await target.parent.create(recursive: true);
        final tmp = File('${target.path}.tmp');
        await tmp.writeAsString(jsonEncode(snapshot), flush: true);
        await tmp.rename(target.path);
      } catch (_) {
        // History persistence is best-effort; never interrupt search UX.
      }
    });
    return _writeChain;
  }

  void dispose() {
    _entries.dispose();
  }
}
