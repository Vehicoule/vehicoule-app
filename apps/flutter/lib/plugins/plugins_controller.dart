import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';

typedef PluginStateReader = Future<PluginStateResult?> Function();
typedef PluginFirstRunWriter = Future<PluginStateResult?> Function(bool installAll);
typedef PluginCatalogSourceWriter = Future<PluginStateResult?> Function(String? url);
typedef PluginCatalogChecker = Future<CatalogCheckResult?> Function();
typedef PluginInstaller = Future<PluginActionResult?> Function(String pluginId);
typedef PluginUpdater = Future<PluginActionResult?> Function(String pluginId);
typedef PluginUpdateDismisser = Future<PluginStateResult?> Function(String pluginId);
typedef PluginEnabler = Future<PluginActionResult?> Function(String pluginId, bool enabled);
typedef PluginUninstaller = Future<PluginStateResult?> Function(String pluginId);

/// Owns persistent plugin catalog state, coordinating initial hydration and
/// serialized mutating operations without letting stale replies overwrite
/// newer user choices or fire network requests before explicit opt-in.
final class PluginsController extends ChangeNotifier {
  PluginsController({
    PluginCatalogState? initial,
    this.readState,
    this.completeFirstRunCallback,
    this.setCatalogSourceCallback,
    this.checkUpdatesCallback,
    this.installPluginCallback,
    this.updatePluginCallback,
    this.dismissUpdateCallback,
    this.setPluginEnabledCallback,
    this.uninstallPluginCallback,
  }) : _state = initial,
       _hydrated = readState == null || initial != null;

  /// Creates a controller backed by a live [PluginApi] Pigeon channel.
  factory PluginsController.fromApi(PluginApi api) => PluginsController(
    readState: api.pluginState,
    completeFirstRunCallback: api.completeFirstRun,
    setCatalogSourceCallback: api.setCatalogSource,
    checkUpdatesCallback: api.checkCatalogUpdates,
    installPluginCallback: api.installPlugin,
    updatePluginCallback: api.updatePlugin,
    dismissUpdateCallback: api.dismissPluginUpdate,
    setPluginEnabledCallback: api.setPluginEnabled,
    uninstallPluginCallback: api.uninstallPlugin,
  );

  final PluginStateReader? readState;
  final PluginFirstRunWriter? completeFirstRunCallback;
  final PluginCatalogSourceWriter? setCatalogSourceCallback;
  final PluginCatalogChecker? checkUpdatesCallback;
  final PluginInstaller? installPluginCallback;
  final PluginUpdater? updatePluginCallback;
  final PluginUpdateDismisser? dismissUpdateCallback;
  final PluginEnabler? setPluginEnabledCallback;
  final PluginUninstaller? uninstallPluginCallback;

  PluginCatalogState? _state;
  List<CatalogEntry> _catalogEntries = const [];
  bool _hydrated;
  bool _loading = false;
  bool _busy = false;
  bool _checkingUpdates = false;
  final Set<String> _busyPluginIds = {};
  PluginProblem? _problem;
  int _generation = 0;
  bool _disposed = false;

  PluginCatalogState? get state => _state;
  List<CatalogEntry> get catalogEntries => List.unmodifiable(_catalogEntries);
  bool get hydrated => _hydrated;
  bool get loading => _loading;
  bool get busy => _busy;
  bool get checkingUpdates => _checkingUpdates;
  Set<String> get busyPluginIds => Set.unmodifiable(_busyPluginIds);
  PluginProblem? get problem => _problem;

  int get pendingUpdateCount => _state?.pendingUpdateCount ?? 0;

  bool get needsFirstRunPrompt => _hydrated && _state != null && !_state!.firstRunComplete;

  String? get catalogUrl => _state?.catalogUrl;
  String? get defaultCatalogUrl => _state?.defaultCatalogUrl;
  List<PluginInfo> get plugins => _state?.plugins ?? const [];

  List<PluginInfo> get pendingUpdates =>
      plugins.where((p) => p.updateAvailableVersion != null).toList();

  List<CatalogEntry> get availableCatalogEntries {
    final installedIds = {for (final p in plugins) p.id};
    return _catalogEntries
        .where((e) => e.installedVersion == null && !installedIds.contains(e.id))
        .toList();
  }

  bool isPluginBusy(String pluginId) => _busyPluginIds.contains(pluginId);

  /// Hydrates persisted plugin state. Never triggers a catalog network check.
  Future<void> load() async {
    final reader = readState;
    if (reader == null || _disposed || _loading) return;
    final gen = ++_generation;
    _loading = true;
    _problem = null;
    notifyListeners();
    PluginStateResult? result;
    PluginProblem? caught;
    try {
      result = await reader();
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _loading = false;
    if (gen != _generation) {
      notifyListeners();
      return;
    }
    final problem = caught ?? result?.problem;
    final loaded = result?.state;
    if (problem != null || loaded == null) {
      _problem = problem ?? PluginProblem.failed;
    } else {
      _hydrated = true;
      _state = loaded;
      _problem = null;
    }
    notifyListeners();
  }

  /// Completes the first-run consent flow. `installAll: true` opts into the
  /// official catalog and installs every available plugin; `false` stays offline.
  Future<void> completeFirstRun(bool installAll) async {
    if (_disposed || !_hydrated || _busy) return;
    final writer = completeFirstRunCallback;
    final gen = ++_generation;
    _busy = true;
    _problem = null;
    notifyListeners();
    if (writer == null) {
      _applyLocalFirstRun(installAll);
      _busy = false;
      notifyListeners();
      return;
    }
    PluginStateResult? result;
    PluginProblem? caught;
    try {
      result = await writer(installAll);
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _busy = false;
    if (gen == _generation) _applyStateResult(result, caught);
    notifyListeners();
  }

  void _applyLocalFirstRun(bool installAll) {
    final current = _state;
    if (current == null) return;
    _state = PluginCatalogState(
      firstRunComplete: true,
      catalogUrl: installAll ? current.defaultCatalogUrl : current.catalogUrl,
      defaultCatalogUrl: current.defaultCatalogUrl,
      plugins: current.plugins,
      pendingUpdateCount: current.pendingUpdateCount,
    );
  }

  /// Sets or clears the catalog source URL. Pass null to turn the source off.
  Future<void> setCatalogSource(String? url) async {
    if (_disposed || !_hydrated || _busy) return;
    final writer = setCatalogSourceCallback;
    final gen = ++_generation;
    _busy = true;
    _problem = null;
    notifyListeners();
    if (writer == null) {
      _applyLocalCatalogSource(url);
      _busy = false;
      notifyListeners();
      return;
    }
    PluginStateResult? result;
    PluginProblem? caught;
    try {
      result = await writer(url);
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _busy = false;
    if (gen == _generation) {
      final prevUrl = _state?.catalogUrl;
      _applyStateResult(result, caught);
      if (_problem == null && _state?.catalogUrl != prevUrl) {
        _catalogEntries = const [];
      }
    }
    notifyListeners();
  }

  void _applyLocalCatalogSource(String? url) {
    final current = _state;
    if (current == null) return;
    _state = PluginCatalogState(
      firstRunComplete: current.firstRunComplete,
      catalogUrl: url,
      defaultCatalogUrl: current.defaultCatalogUrl,
      plugins: current.plugins,
      pendingUpdateCount: current.pendingUpdateCount,
    );
    if (url != current.catalogUrl) _catalogEntries = const [];
  }

  /// Manually checks the catalog for updates. Must only be called from an
  /// explicit user tap (never automatically on startup).
  Future<void> checkUpdates() async {
    if (_disposed || !_hydrated || _checkingUpdates || _busy) return;
    final checker = checkUpdatesCallback;
    final current = _state;
    if (current == null || current.catalogUrl == null) return;
    final gen = ++_generation;
    _checkingUpdates = true;
    _problem = null;
    notifyListeners();
    if (checker == null) {
      _checkingUpdates = false;
      notifyListeners();
      return;
    }
    CatalogCheckResult? result;
    PluginProblem? caught;
    try {
      result = await checker();
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _checkingUpdates = false;
    if (gen == _generation) {
      final problem = caught ?? result?.problem;
      if (problem != null) {
        _problem = problem;
      } else {
        if (result?.state != null) _state = result!.state;
        _catalogEntries = result?.entries ?? const [];
        _problem = null;
      }
    }
    notifyListeners();
  }

  Future<void> installPlugin(String pluginId) async {
    if (_disposed || !_hydrated || _busy || _busyPluginIds.contains(pluginId)) return;
    final callback = installPluginCallback;
    final gen = ++_generation;
    _busyPluginIds.add(pluginId);
    _problem = null;
    notifyListeners();
    if (callback == null) {
      _busyPluginIds.remove(pluginId);
      notifyListeners();
      return;
    }
    PluginActionResult? result;
    PluginProblem? caught;
    try {
      result = await callback(pluginId);
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _busyPluginIds.remove(pluginId);
    if (gen == _generation) _applyActionResult(result, caught);
    notifyListeners();
  }

  Future<void> updatePlugin(String pluginId) async {
    if (_disposed || !_hydrated || _busy || _busyPluginIds.contains(pluginId)) return;
    final callback = updatePluginCallback;
    final gen = ++_generation;
    _busyPluginIds.add(pluginId);
    _problem = null;
    notifyListeners();
    if (callback == null) {
      _busyPluginIds.remove(pluginId);
      notifyListeners();
      return;
    }
    PluginActionResult? result;
    PluginProblem? caught;
    try {
      result = await callback(pluginId);
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _busyPluginIds.remove(pluginId);
    if (gen == _generation) _applyActionResult(result, caught);
    notifyListeners();
  }

  Future<void> dismissUpdate(String pluginId) async {
    if (_disposed || !_hydrated || _busy || _busyPluginIds.contains(pluginId)) return;
    final callback = dismissUpdateCallback;
    final gen = ++_generation;
    _busyPluginIds.add(pluginId);
    _problem = null;
    notifyListeners();
    if (callback == null) {
      _applyLocalDismiss(pluginId);
      _busyPluginIds.remove(pluginId);
      notifyListeners();
      return;
    }
    PluginStateResult? result;
    PluginProblem? caught;
    try {
      result = await callback(pluginId);
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _busyPluginIds.remove(pluginId);
    if (gen == _generation) _applyStateResult(result, caught);
    notifyListeners();
  }

  void _applyLocalDismiss(String pluginId) {
    final current = _state;
    if (current == null) return;
    final nextPlugins = current.plugins.map((p) {
      if (p.id != pluginId) return p;
      return PluginInfo(
        id: p.id,
        name: p.name,
        version: p.version,
        contractVersion: p.contractVersion,
        universes: p.universes,
        capabilities: p.capabilities,
        enabled: p.enabled,
        active: p.active,
        updateAvailableVersion: null,
      );
    }).toList();
    final pendingCount = nextPlugins.where((p) => p.updateAvailableVersion != null).length;
    _state = PluginCatalogState(
      firstRunComplete: current.firstRunComplete,
      catalogUrl: current.catalogUrl,
      defaultCatalogUrl: current.defaultCatalogUrl,
      plugins: nextPlugins,
      pendingUpdateCount: pendingCount,
    );
  }

  Future<void> setPluginEnabled(String pluginId, bool enabled) async {
    if (_disposed || !_hydrated || _busy || _busyPluginIds.contains(pluginId)) return;
    final callback = setPluginEnabledCallback;
    final gen = ++_generation;
    _busyPluginIds.add(pluginId);
    _problem = null;
    notifyListeners();
    if (callback == null) {
      _applyLocalEnabled(pluginId, enabled);
      _busyPluginIds.remove(pluginId);
      notifyListeners();
      return;
    }
    PluginActionResult? result;
    PluginProblem? caught;
    try {
      result = await callback(pluginId, enabled);
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _busyPluginIds.remove(pluginId);
    if (gen == _generation) _applyActionResult(result, caught);
    notifyListeners();
  }

  void _applyLocalEnabled(String pluginId, bool enabled) {
    final current = _state;
    if (current == null) return;
    final nextPlugins = current.plugins.map((p) {
      if (p.id != pluginId) return p;
      return PluginInfo(
        id: p.id,
        name: p.name,
        version: p.version,
        contractVersion: p.contractVersion,
        universes: p.universes,
        capabilities: p.capabilities,
        enabled: enabled,
        active: enabled && p.active,
        updateAvailableVersion: p.updateAvailableVersion,
      );
    }).toList();
    _state = PluginCatalogState(
      firstRunComplete: current.firstRunComplete,
      catalogUrl: current.catalogUrl,
      defaultCatalogUrl: current.defaultCatalogUrl,
      plugins: nextPlugins,
      pendingUpdateCount: current.pendingUpdateCount,
    );
  }

  Future<void> uninstallPlugin(String pluginId) async {
    if (_disposed || !_hydrated || _busy || _busyPluginIds.contains(pluginId)) return;
    final callback = uninstallPluginCallback;
    final gen = ++_generation;
    _busyPluginIds.add(pluginId);
    _problem = null;
    notifyListeners();
    if (callback == null) {
      _applyLocalUninstall(pluginId);
      _busyPluginIds.remove(pluginId);
      notifyListeners();
      return;
    }
    PluginStateResult? result;
    PluginProblem? caught;
    try {
      result = await callback(pluginId);
    } on PlatformException {
      caught = PluginProblem.disconnected;
    } catch (_) {
      caught = PluginProblem.failed;
    }
    if (_disposed) return;
    _busyPluginIds.remove(pluginId);
    if (gen == _generation) _applyStateResult(result, caught);
    notifyListeners();
  }

  void _applyLocalUninstall(String pluginId) {
    final current = _state;
    if (current == null) return;
    final nextPlugins = current.plugins.where((p) => p.id != pluginId).toList();
    final pendingCount = nextPlugins.where((p) => p.updateAvailableVersion != null).length;
    _state = PluginCatalogState(
      firstRunComplete: current.firstRunComplete,
      catalogUrl: current.catalogUrl,
      defaultCatalogUrl: current.defaultCatalogUrl,
      plugins: nextPlugins,
      pendingUpdateCount: pendingCount,
    );
    _catalogEntries = _catalogEntries.where((e) => e.id != pluginId).toList();
  }

  void _applyStateResult(PluginStateResult? result, PluginProblem? caught) {
    final problem = caught ?? result?.problem;
    final loaded = result?.state;
    if (problem != null || loaded == null) {
      _problem = problem ?? PluginProblem.failed;
    } else {
      _state = loaded;
      _problem = null;
    }
  }

  void _applyActionResult(PluginActionResult? result, PluginProblem? caught) {
    final problem = caught ?? result?.problem;
    final loaded = result?.state;
    if (problem != null) {
      _problem = problem;
    } else {
      if (loaded != null) _state = loaded;
      _problem = null;
    }
  }

  void dismissProblem() {
    if (_disposed || _problem == null) return;
    _problem = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}

/// Exposes the shared [PluginsController] to descendants without triggering
/// ancestor rebuilds on every state change.
class PluginsScope extends InheritedWidget {
  const PluginsScope({super.key, required this.controller, required super.child});

  final PluginsController controller;

  static PluginsController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PluginsScope>()?.controller;

  @override
  bool updateShouldNotify(PluginsScope oldWidget) => controller != oldWidget.controller;
}
