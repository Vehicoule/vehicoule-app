import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

/// Reads the persisted continue-similar preference.
///
/// Returns the persisted value, or null when no value was persisted (missing
/// or corrupt store) so the caller falls back to its default. Throws on
/// storage failures so the caller can surface a load problem and block edits
/// instead of clobbering an unreadable persisted value.
typedef ContinuationPreferenceReader = Future<bool?> Function();

/// Persists the continue-similar preference.
///
/// Returns the value that was actually persisted, or null when the write
/// failed. Throwing also signals failure. The returned echo lets the caller
/// adopt the durable value as the new persisted baseline.
typedef ContinuationPreferenceWriter = Future<bool?> Function(bool enabled);

/// Owns the user preference for continuing playback with similar tracks when
/// the queue ends, coordinating initial load and monotonic saves without
/// letting stale replies overwrite newer user choices.
///
/// The preference is opt-in: it defaults to disabled unless the
/// `VEHICOULE_CONTINUE_SIMILAR` build flag is set ([defaultEnabled]). A
/// persisted value always wins over the default. The setting only makes
/// sense when the host supports queue-end continuation, so
/// [capabilityPresent] gates [canEdit] and lets the settings UI hide the
/// switch entirely when the capability is absent.
///
/// Durability is injected through [read] and [write]; pair them with
/// [ContinuationPreferenceFileStore] for an app-private JSON file, or leave
/// them null for a purely in-memory preference (tests, ephemeral hosts).
/// Editing stays blocked until [load] hydrates so a default never clobbers a
/// persisted value. Writes serialize through one drain loop; a failed write
/// rolls the value back to the last persisted baseline and sets
/// [saveFailed].
final class ContinuationPreference extends ChangeNotifier {
  ContinuationPreference({
    required this.capabilityPresent,
    this.read,
    this.write,
    bool? initial,
    this.defaultEnabled = const bool.fromEnvironment('VEHICOULE_CONTINUE_SIMILAR'),
  }) : _current = initial ?? defaultEnabled,
       _persisted = initial ?? defaultEnabled,
       _hydrated = read == null || initial != null;

  /// Whether the host can continue with similar tracks at queue end. When
  /// false, [canEdit] is false and the settings UI must hide the switch.
  final bool capabilityPresent;

  final ContinuationPreferenceReader? read;
  final ContinuationPreferenceWriter? write;

  /// Value used when no preference was persisted. Defaults to the
  /// `VEHICOULE_CONTINUE_SIMILAR` build flag, so the preference is disabled
  /// unless that flag is set.
  final bool defaultEnabled;

  bool _current;
  bool _persisted;
  bool _hydrated;
  bool _loading = false;
  bool _saving = false;
  bool _writeInFlight = false;
  bool _writePending = false;
  Future<void>? _activeDrain;
  bool _loadFailed = false;
  bool _saveFailed = false;
  int _generation = 0;
  bool _disposed = false;

  /// The current preference value, including unsaved optimistic edits.
  bool get enabled => _current;

  /// The last value confirmed by [read] or [write].
  bool get persisted => _persisted;

  bool get hydrated => _hydrated;

  /// Whether the user can edit the preference: hydrated and capability
  /// present. Blocking edits before hydration prevents the default from
  /// clobbering a persisted value.
  bool get canEdit => _hydrated && capabilityPresent;

  bool get loading => _loading;
  bool get saving => _saving;

  /// Whether the last [load] failed at the storage layer. Edits stay blocked
  /// until a retry succeeds.
  bool get loadFailed => _loadFailed;

  /// Whether the last save failed and the value rolled back to [persisted].
  bool get saveFailed => _saveFailed;

  Future<void> load() async {
    final reader = read;
    if (reader == null || _disposed) return;
    while (_writeInFlight) {
      final drain = _activeDrain;
      if (drain == null) break;
      await drain;
      if (_disposed) return;
    }
    final gen = ++_generation;
    _loading = true;
    _loadFailed = false;
    notifyListeners();
    bool? loaded;
    var failed = false;
    try {
      loaded = await reader();
    } catch (_) {
      failed = true;
    }
    if (_disposed || gen != _generation) return;
    _loading = false;
    if (failed) {
      _loadFailed = true;
    } else {
      _hydrated = true;
      _persisted = loaded ?? defaultEnabled;
      _current = _persisted;
      _loadFailed = false;
    }
    notifyListeners();
  }

  /// Updates the preference and persists it through [write] when present.
  ///
  /// No-ops when disposed, when [canEdit] is false, or when the value is
  /// unchanged. Without a [write] the change lives in memory only. Concurrent
  /// edits coalesce into one serialized drain; a failed write rolls back to
  /// [persisted] unless a newer edit already superseded it.
  Future<void> setEnabled(bool value) async {
    if (_disposed || !canEdit || value == _current) return;
    final writer = write;
    _generation++;
    _loading = false;
    _current = value;
    _saveFailed = false;
    if (writer == null) {
      _persisted = value;
      notifyListeners();
      return;
    }
    _saving = true;
    _writePending = true;
    notifyListeners();
    if (_writeInFlight) {
      await _activeDrain;
      return;
    }
    final drain = _drainWrites(writer);
    _activeDrain = drain;
    await drain;
  }

  Future<void> _drainWrites(ContinuationPreferenceWriter writer) async {
    _writeInFlight = true;
    try {
      while (!_disposed && _writePending) {
        _writePending = false;
        final target = _current;
        final gen = _generation;
        if (target == _persisted) {
          _saveFailed = false;
          continue;
        }
        bool? saved;
        try {
          saved = await writer(target);
        } catch (_) {
          saved = null;
        }
        if (_disposed) return;
        if (saved != null) {
          _persisted = saved;
          if (gen == _generation) {
            _current = saved;
            _saveFailed = false;
          }
        } else if (gen == _generation) {
          _current = _persisted;
          _saveFailed = true;
        }
      }
    } finally {
      _writeInFlight = false;
      _activeDrain = null;
      if (!_disposed) {
        _saving = false;
        notifyListeners();
      }
    }
  }

  /// Clears [loadFailed] or [saveFailed] so the UI can dismiss the problem.
  void dismissError() {
    if (_disposed || (!_loadFailed && !_saveFailed)) return;
    if (_saveFailed) {
      _saveFailed = false;
    } else if (_hydrated) {
      _loadFailed = false;
    } else {
      return;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}

/// Durable app-private backing store for [ContinuationPreference].
///
/// Persists one JSON document (`{"version": 1, "continueSimilar": bool}`) in
/// the application support directory, which is private to the app on both
/// Android and macOS. Writes go through a temporary sibling file renamed over
/// the target so a crash mid-write never leaves a torn preference file.
///
/// Missing or corrupt files read as null so the preference falls back to its
/// default; storage-level failures (permissions, IO) propagate so the
/// notifier can block edits and offer a retry instead of clobbering an
/// unreadable value. Writes are best-effort and serialized: a failed write
/// returns null and never breaks the chain for later writes.
///
/// Wire it into the notifier as:
/// ```dart
/// final store = ContinuationPreferenceFileStore(supportDirectory: dir);
/// final preference = ContinuationPreference(
///   capabilityPresent: hostSupportsContinuation,
///   read: store.read,
///   write: store.write,
/// );
/// ```
final class ContinuationPreferenceFileStore {
  ContinuationPreferenceFileStore({
    required String supportDirectory,
    this.fileName = 'continuation_preference.json',
  }) : _file = File('$supportDirectory${Platform.pathSeparator}$fileName');

  /// Name of the JSON document inside the support directory.
  final String fileName;

  final File _file;
  Future<bool?> _writeChain = Future<bool?>.value(null);

  /// The backing document, exposed for diagnostics and tests.
  File get file => _file;

  /// Reads the persisted value, or null when the file is missing or corrupt.
  /// Storage failures propagate to the caller.
  Future<bool?> read() async {
    if (!await _file.exists()) return null;
    final String raw;
    try {
      raw = await _file.readAsString();
    } on FormatException {
      return null; // Undecodable bytes: treat as corrupt.
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null; // Malformed JSON: treat as corrupt.
    }
    if (decoded is Map<String, Object?>) {
      final value = decoded['continueSimilar'];
      if (value is bool) return value;
    }
    return null;
  }

  /// Persists [enabled] atomically, serialized against earlier writes.
  /// Returns the persisted value, or null when the write failed.
  Future<bool?> write(bool enabled) {
    _writeChain = _writeChain.then((_) async {
      try {
        await _file.parent.create(recursive: true);
        final tmp = File('${_file.path}.tmp');
        await tmp.writeAsString(
          jsonEncode(<String, Object?>{'version': 1, 'continueSimilar': enabled}),
          flush: true,
        );
        await tmp.rename(_file.path);
        return enabled;
      } catch (_) {
        return null;
      }
    });
    return _writeChain;
  }
}

/// Exposes a shared [ContinuationPreference] to descendants without triggering
/// ancestor rebuilds on every preference change.
///
/// The settings page reads the preference from its constructor parameter
/// first and falls back to this scope, so the host app can inject the
/// preference high in the widget tree.
class ContinuationPreferenceScope extends InheritedWidget {
  const ContinuationPreferenceScope({super.key, required this.preference, required super.child});

  final ContinuationPreference preference;

  static ContinuationPreference? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ContinuationPreferenceScope>()?.preference;

  @override
  bool updateShouldNotify(ContinuationPreferenceScope oldWidget) =>
      preference != oldWidget.preference;
}
