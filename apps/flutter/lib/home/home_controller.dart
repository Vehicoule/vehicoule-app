import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../playback.g.dart';
import 'home_models.dart';

/// Problems surfaced by [HomeController] reads.
enum HomeProblem {
  /// The host bridge is unreachable.
  disconnected,

  /// The read or refresh failed.
  failed,

  /// The refresh found no active remote source: offline-clean empty state.
  offline,
}

/// Standalone live Home controller.
///
/// Reads are generation-fenced: a reply from a superseded generation never
/// overwrites newer state, but an in-flight refresh always releases
/// [refreshing] when it lands, even when stale. Local reads share one
/// in-flight future. Host-change versions coalesce into a pending drain that
/// waits for an explicit refresh instead of superseding it. The controller
/// never calls [HomeCatalogGateway.refreshHome] on its own — only an explicit
/// [refresh] (user pull) may hit the network, so an installation without
/// plugins stays offline-clean by construction. Safe against [dispose] during
/// in-flight reads: notifications are suppressed once disposed.
class HomeController extends ChangeNotifier {
  // ignore: prefer_initializing_formals — the public parameter name stays `gateway`.
  HomeController({required HomeCatalogGateway gateway}) : _gateway = gateway;

  final HomeCatalogGateway _gateway;

  HomeSnapshotData? _snapshot;
  bool _loaded = false;
  bool _refreshing = false;
  HomeProblem? _problem;
  int _generation = 0;
  int? _lastEventVersion;
  Future<void>? _loadFuture;
  Future<void>? _refreshFuture;
  Future<void>? _eventDrain;
  int? _pendingEventVersion;
  int? _activeEventVersion;
  bool _disposed = false;

  HomeSnapshotData? get snapshot => _snapshot;
  bool get loaded => _loaded;
  List<AttributedHomeShelf> get shelves => _snapshot?.shelves ?? const [];
  List<Track> get resumeItems => _snapshot?.resumeItems ?? const [];
  Track? get randomPick => _snapshot?.randomPick;
  bool get refreshing => _refreshing;
  HomeProblem? get problem => _problem;

  /// Reads the local Home snapshot. Never touches the network: with no plugin
  /// installed the gateway returns null and the state stays offline-clean.
  Future<void> load() {
    if (_disposed) return Future<void>.value();
    final active = _loadFuture;
    if (active != null) return active;
    final gen = ++_generation;
    final completer = Completer<void>();
    _loadFuture = completer.future;
    unawaited(_read(gen, completer));
    return completer.future;
  }

  Future<void> _read(int gen, Completer<void> completer) async {
    HomeSnapshotData? result;
    HomeProblem? caught;
    try {
      result = await _gateway.readHomeSnapshot();
    } on PlatformException {
      caught = HomeProblem.disconnected;
    } catch (_) {
      caught = HomeProblem.failed;
    }
    try {
      if (identical(_loadFuture, completer.future)) _loadFuture = null;
      if (!_disposed && gen == _generation) {
        _apply(result, caught, fromRefresh: false);
        notifyListeners();
      }
    } finally {
      if (identical(_loadFuture, completer.future)) _loadFuture = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  /// Refreshes remote shelves after an explicit user pull. A superseded reply
  /// never overwrites newer state, but always releases [refreshing].
  Future<void> refresh() {
    if (_disposed || _refreshFuture != null) return Future<void>.value();
    final gen = ++_generation;
    final completer = Completer<void>();
    _refreshFuture = completer.future;
    _refreshing = true;
    _problem = null;
    notifyListeners();
    if (_disposed) {
      if (identical(_refreshFuture, completer.future)) {
        _refreshFuture = null;
        _refreshing = false;
      }
      completer.complete();
      return completer.future;
    }
    unawaited(_refresh(gen, completer));
    return completer.future;
  }

  Future<void> _refresh(int gen, Completer<void> completer) async {
    HomeSnapshotData? result;
    HomeProblem? caught;
    try {
      result = await _gateway.refreshHome();
    } on PlatformException {
      caught = HomeProblem.disconnected;
    } catch (_) {
      caught = HomeProblem.failed;
    }
    try {
      if (identical(_refreshFuture, completer.future)) {
        _refreshFuture = null;
        _refreshing = false;
      }
      if (!_disposed) {
        if (gen == _generation) _apply(result, caught, fromRefresh: true);
        notifyListeners();
      }
    } finally {
      if (identical(_refreshFuture, completer.future)) {
        _refreshFuture = null;
        _refreshing = false;
      }
      if (!completer.isCompleted) completer.complete();
    }
  }

  /// Re-reads the snapshot when the host reports a newer [version]
  /// (`SnapshotObserver`, PLAN.md §5). A version already on screen (or already
  /// handled while offline with a null snapshot) is ignored. Events received
  /// during a read or refresh share one drain for the latest pending version.
  Future<void> onHomeChanged(int version) {
    if (_disposed) return Future<void>.value();
    final current = _snapshot?.version;
    if (current != null && version <= current) return Future<void>.value();
    final pending = _pendingEventVersion;
    final active = _activeEventVersion;
    if (pending != null && version <= pending) {
      return _eventDrain ?? _ensureEventDrain();
    }
    if (pending == null && active != null && version <= active) {
      if (_loadFuture == null && !_isSatisfied(active)) {
        _pendingEventVersion = active;
      }
      return _eventDrain ?? _ensureEventDrain();
    }
    final last = _lastEventVersion;
    if (pending == null && active == null && _snapshot == null && last != null && version <= last) {
      return Future<void>.value();
    }
    _recordEventVersion(version);
    _pendingEventVersion = version;
    return _ensureEventDrain();
  }

  Future<void> _ensureEventDrain() {
    final active = _eventDrain;
    if (active != null) return active;
    final completer = Completer<void>();
    _eventDrain = completer.future;
    unawaited(_drainEvents(completer));
    return completer.future;
  }

  Future<void> _drainEvents(Completer<void> completer) async {
    try {
      while (!_disposed) {
        final pending = _pendingEventVersion;
        if (pending == null) break;
        if (_isSatisfied(pending)) {
          _pendingEventVersion = null;
          continue;
        }
        final refresh = _refreshFuture;
        if (refresh != null) {
          await refresh;
          continue;
        }
        final activeLoad = _loadFuture;
        if (activeLoad != null) {
          await activeLoad;
          continue;
        }

        _pendingEventVersion = null;
        _activeEventVersion = pending;
        final requested = load();
        final generation = _generation;
        await requested;
        _activeEventVersion = null;
        if (_disposed) break;
        if (generation != _generation && !_isSatisfied(pending)) {
          _pendingEventVersion = _latestVersion(_pendingEventVersion, pending);
        }
      }
    } finally {
      _activeEventVersion = null;
      if (identical(_eventDrain, completer.future)) _eventDrain = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  bool _isSatisfied(int version) {
    final current = _snapshot?.version;
    return current != null && current >= version;
  }

  static int _latestVersion(int? current, int candidate) =>
      current == null || candidate > current ? candidate : current;

  void _recordEventVersion(int version) {
    _lastEventVersion = _latestVersion(_lastEventVersion, version);
  }

  void _apply(HomeSnapshotData? result, HomeProblem? caught, {required bool fromRefresh}) {
    _loaded = true;
    if (caught != null) {
      _problem = caught;
      return;
    }
    if (result == null) {
      if (fromRefresh) {
        // No remote source answered: keep the current snapshot, flag offline.
        _problem = HomeProblem.offline;
        return;
      }
      _snapshot = null;
      _problem = null;
      return;
    }
    _snapshot = result;
    _recordEventVersion(result.version);
    _problem = null;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _pendingEventVersion = null;
    _activeEventVersion = null;
    _refreshing = false;
    super.dispose();
  }
}

/// Provides the [HomeController] to the Home subtree.
class HomeScope extends InheritedWidget {
  const HomeScope({super.key, required this.controller, required super.child});

  final HomeController controller;

  static HomeController of(BuildContext context) {
    final controller = maybeOf(context);
    if (controller == null) throw StateError('No HomeScope found in context');
    return controller;
  }

  static HomeController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HomeScope>()?.controller;

  @override
  bool updateShouldNotify(HomeScope oldWidget) => controller != oldWidget.controller;
}
