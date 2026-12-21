import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';

typedef AppSettingsReader = Future<AppSettingsResult?> Function();
typedef AppSettingsWriter = Future<AppSettingsResult?> Function(AppSettings settings);

/// Owns persisted [AppSettings] state, coordinating initial load and monotonic
/// saves without interrupting playback or letting stale replies overwrite newer
/// user choices.
final class AppSettingsController extends ChangeNotifier {
  AppSettingsController({AppSettings? initial, this.read, this.write})
    : _current = _clone(initial ?? AppSettings(theme: .system, language: .system)),
      _persisted = _clone(initial ?? AppSettings(theme: .system, language: .system)),
      _hydrated = read == null || initial != null;

  final AppSettingsReader? read;
  final AppSettingsWriter? write;

  AppSettings _current;
  AppSettings _persisted;
  bool _hydrated;
  bool _loading = false;
  bool _saving = false;
  bool _writeInFlight = false;
  bool _writePending = false;
  Future<void>? _activeDrain;
  PlaybackProblem? _loadProblem;
  PlaybackProblem? _saveProblem;
  int _generation = 0;
  bool _disposed = false;

  AppSettings get settings => _clone(_current);
  AppThemeMode get theme => _current.theme;
  AppLanguageMode get language => _current.language;
  bool get hydrated => _hydrated;
  bool get canEdit => _hydrated;
  bool get loading => _loading;
  bool get saving => _saving;
  PlaybackProblem? get loadProblem => _loadProblem;
  PlaybackProblem? get saveProblem => _saveProblem;

  ThemeMode get themeMode => switch (_current.theme) {
    AppThemeMode.system => ThemeMode.system,
    AppThemeMode.zinc => ThemeMode.light,
    AppThemeMode.graphite => ThemeMode.dark,
  };

  Locale? get locale => switch (_current.language) {
    AppLanguageMode.system => null,
    AppLanguageMode.en => const Locale('en'),
    AppLanguageMode.fr => const Locale('fr'),
  };

  static AppSettings _clone(AppSettings value) =>
      AppSettings(theme: value.theme, language: value.language);

  static bool _equals(AppSettings a, AppSettings b) =>
      a.theme == b.theme && a.language == b.language;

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
    _loadProblem = null;
    notifyListeners();
    AppSettingsResult? result;
    PlaybackProblem? caught;
    try {
      result = await reader();
    } on PlatformException {
      caught = PlaybackProblem.disconnected;
    } catch (_) {
      caught = PlaybackProblem.failed;
    }
    if (_disposed || gen != _generation) return;
    _loading = false;
    final problem = caught ?? result?.problem;
    final loaded = result?.settings;
    if (problem != null || loaded == null) {
      _loadProblem = problem ?? PlaybackProblem.failed;
    } else {
      _hydrated = true;
      _persisted = _clone(loaded);
      _current = _clone(loaded);
      _loadProblem = null;
    }
    notifyListeners();
  }

  Future<void> setTheme(AppThemeMode mode) =>
      _update(AppSettings(theme: mode, language: _current.language));

  Future<void> setLanguage(AppLanguageMode mode) =>
      _update(AppSettings(theme: _current.theme, language: mode));

  Future<void> _update(AppSettings next) async {
    if (_disposed || !_hydrated || _equals(_current, next)) return;
    final writer = write;
    _generation++;
    _loading = false;
    _current = _clone(next);
    _saveProblem = null;
    if (writer == null) {
      _persisted = _clone(next);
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

  Future<void> _drainWrites(AppSettingsWriter writer) async {
    _writeInFlight = true;
    try {
      while (!_disposed && _writePending) {
        _writePending = false;
        final target = _clone(_current);
        final gen = _generation;
        if (_equals(target, _persisted)) {
          _saveProblem = null;
          continue;
        }
        AppSettingsResult? result;
        PlaybackProblem? caught;
        try {
          result = await writer(target);
        } on PlatformException {
          caught = PlaybackProblem.disconnected;
        } catch (_) {
          caught = PlaybackProblem.failed;
        }
        if (_disposed) return;
        final problem = caught ?? result?.problem;
        final saved = result?.settings;
        if (problem == null && saved != null) {
          _persisted = _clone(saved);
          if (gen == _generation) {
            _current = _clone(saved);
            _saveProblem = null;
          }
        } else if (gen == _generation) {
          _current = _clone(_persisted);
          _saveProblem = problem ?? PlaybackProblem.failed;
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

  void dismissError() {
    if (_disposed || (_loadProblem == null && _saveProblem == null)) return;
    if (_saveProblem != null) {
      _saveProblem = null;
    } else if (_hydrated) {
      _loadProblem = null;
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

/// Exposes the shared [AppSettingsController] to descendants without triggering
/// ancestor rebuilds on every preference change.
class AppSettingsScope extends InheritedWidget {
  const AppSettingsScope({super.key, required this.controller, required super.child});

  final AppSettingsController controller;

  static AppSettingsController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppSettingsScope>()?.controller;

  @override
  bool updateShouldNotify(AppSettingsScope oldWidget) => controller != oldWidget.controller;
}
