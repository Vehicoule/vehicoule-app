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
/// [refreshing] when it lands, even when stale. The controller never calls
/// [HomeCatalogGateway.refreshHome] on its own — only an explicit [refresh]
/// (user pull) may hit the network, so an installation without plugins stays
/// offline-clean by construction. Safe against [dispose] during in-flight
/// reads: notifications are suppressed once disposed.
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
  Future<void> load() async {
    if (_disposed) return;
    final gen = ++_generation;
    HomeSnapshotData? result;
    HomeProblem? caught;
    try {
      result = await _gateway.readHomeSnapshot();
    } on PlatformException {
      caught = HomeProblem.disconnected;
    } catch (_) {
      caught = HomeProblem.failed;
    }
    if (_disposed || gen != _generation) return;
    _apply(result, caught, fromRefresh: false);
    notifyListeners();
  }

  /// Refreshes remote shelves after an explicit user pull. A superseded reply
  /// never overwrites newer state, but always releases [refreshing].
  Future<void> refresh() async {
    if (_disposed || _refreshing) return;
    final gen = ++_generation;
    _lastEventVersion = null;
    _refreshing = true;
    _problem = null;
    notifyListeners();
    HomeSnapshotData? result;
    HomeProblem? caught;
    try {
      result = await _gateway.refreshHome();
    } on PlatformException {
      caught = HomeProblem.disconnected;
    } catch (_) {
      caught = HomeProblem.failed;
    }
    // Release the spinner even when disposed or superseded by a newer generation.
    _refreshing = false;
    if (_disposed) return;
    if (gen == _generation) _apply(result, caught, fromRefresh: true);
    notifyListeners();
  }

  /// Re-reads the snapshot when the host reports a newer [version]
  /// (`SnapshotObserver`, PLAN.md §5). A version already on screen (or already
  /// handled while offline with a null snapshot) is ignored.
  Future<void> onHomeChanged(int version) async {
    if (_disposed) return;
    if (_snapshot?.version == version) return;
    if (_snapshot == null && _lastEventVersion == version) return;
    _lastEventVersion = version;
    await load();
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
    _lastEventVersion = result.version;
    _problem = null;
  }

  @override
  void dispose() {
    _disposed = true;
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
