import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/home/home_controller.dart';
import 'package:vehicoule/home/home_models.dart';

class _ControlledGateway implements HomeCatalogGateway {
  int reads = 0;
  int refreshes = 0;
  Future<HomeSnapshotData?> Function(int call)? onRead;
  Future<HomeSnapshotData?> Function(int call)? onRefresh;

  @override
  Future<HomeSnapshotData?> readHomeSnapshot() {
    final call = ++reads;
    return onRead?.call(call) ?? Future<HomeSnapshotData?>.value(null);
  }

  @override
  Future<HomeSnapshotData?> refreshHome() {
    final call = ++refreshes;
    return onRefresh?.call(call) ?? Future<HomeSnapshotData?>.value(null);
  }

  @override
  Future<ShelfDetailData?> loadShelfDetail(String pluginId, String providerId, HomeItemKind kind) =>
      Future<ShelfDetailData?>.value(null);

  @override
  Future<String?> ingestAndPlayTrack(HomeShelfItem item) => Future<String?>.value(null);
}

HomeSnapshotData _snapshot(int version) => HomeSnapshotData(version: version);

void main() {
  group('HomeController request coalescing', () {
    test('concurrent load callers share one local read', () async {
      final gateway = _ControlledGateway();
      final read = Completer<HomeSnapshotData?>();
      gateway.onRead = (_) => read.future;
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);

      final first = controller.load();
      final second = controller.load();

      expect(gateway.reads, 1);
      read.complete(_snapshot(1));
      await Future.wait([first, second]);
      expect(controller.snapshot?.version, 1);
    });

    test('HomeChanged during a read drains only the latest version', () async {
      final gateway = _ControlledGateway();
      final firstRead = Completer<HomeSnapshotData?>();
      final secondRead = Completer<HomeSnapshotData?>();
      final secondReadStarted = Completer<void>();
      gateway.onRead = (call) {
        if (call == 1) return firstRead.future;
        if (!secondReadStarted.isCompleted) secondReadStarted.complete();
        return secondRead.future;
      };
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);

      final initial = controller.load();
      final changed2 = controller.onHomeChanged(2);
      final changed3 = controller.onHomeChanged(3);
      expect(gateway.reads, 1);

      firstRead.complete(_snapshot(1));
      await secondReadStarted.future.timeout(const Duration(seconds: 1));
      expect(gateway.reads, 2);
      secondRead.complete(_snapshot(3));
      await Future.wait([initial, changed2, changed3]);

      expect(controller.snapshot?.version, 3);
      expect(gateway.reads, 2);
    });

    test('HomeChanged during refresh preserves refresh and drains the latest version', () async {
      final gateway = _ControlledGateway();
      gateway.onRead = (call) => Future.value(_snapshot(call == 1 ? 1 : 3));
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();

      final refresh = Completer<HomeSnapshotData?>();
      final followUpRead = Completer<HomeSnapshotData?>();
      final followUpStarted = Completer<void>();
      gateway.onRefresh = (_) => refresh.future;
      gateway.onRead = (call) {
        if (call == 1) return Future.value(_snapshot(1));
        if (!followUpStarted.isCompleted) followUpStarted.complete();
        return followUpRead.future;
      };

      final refreshing = controller.refresh();
      final changed2 = controller.onHomeChanged(2);
      final changed3 = controller.onHomeChanged(3);
      expect(gateway.reads, 1);
      expect(gateway.refreshes, 1);

      refresh.complete(_snapshot(2));
      await refreshing;
      await followUpStarted.future.timeout(const Duration(seconds: 1));
      expect(controller.snapshot?.version, 2);
      expect(gateway.reads, 2);

      followUpRead.complete(_snapshot(3));
      await Future.wait([changed2, changed3]);
      expect(controller.snapshot?.version, 3);
      expect(controller.refreshing, isFalse);
      expect(gateway.refreshes, 1);
      expect(gateway.reads, 2);
    });

    test('refresh satisfying the latest event does not cause a duplicate read', () async {
      final gateway = _ControlledGateway();
      gateway.onRead = (_) => Future.value(_snapshot(1));
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();

      final refresh = Completer<HomeSnapshotData?>();
      gateway.onRefresh = (_) => refresh.future;
      final refreshing = controller.refresh();
      final changed = controller.onHomeChanged(2);
      expect(gateway.reads, 1);

      refresh.complete(_snapshot(2));
      await Future.wait([refreshing, changed]);
      expect(controller.snapshot?.version, 2);
      expect(gateway.reads, 1);
      expect(gateway.refreshes, 1);
    });

    test('event from a stale read completion is not dropped', () async {
      final gateway = _ControlledGateway();
      gateway.onRead = (_) => Future.value(_snapshot(1));
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();

      final staleRead = Completer<HomeSnapshotData?>();
      final followUpRead = Completer<HomeSnapshotData?>();
      final followUpStarted = Completer<void>();
      gateway.onRead = (call) {
        if (call == 2) return staleRead.future;
        if (!followUpStarted.isCompleted) followUpStarted.complete();
        return followUpRead.future;
      };
      var reentered = false;
      controller.addListener(() {
        if (!reentered && gateway.reads == 2 && controller.snapshot?.version == 1) {
          reentered = true;
          unawaited(controller.onHomeChanged(2));
        }
      });

      final changed = controller.onHomeChanged(2);
      expect(gateway.reads, 2);
      staleRead.complete(_snapshot(1));
      await followUpStarted.future.timeout(const Duration(seconds: 1));
      expect(gateway.reads, 3);
      followUpRead.complete(_snapshot(2));
      await changed;

      expect(controller.snapshot?.version, 2);
      expect(gateway.reads, 3);
    });

    test('dispose during an active event read prevents follow-up work', () async {
      final gateway = _ControlledGateway();
      gateway.onRead = (_) => Future.value(_snapshot(1));
      final controller = HomeController(gateway: gateway);
      await controller.load();
      final pendingRead = Completer<HomeSnapshotData?>();
      gateway.onRead = (call) => call == 1 ? Future.value(_snapshot(1)) : pendingRead.future;
      var notifications = 0;
      controller.addListener(() => notifications++);

      final changed = controller.onHomeChanged(2);
      expect(gateway.reads, 2);
      final beforeDispose = notifications;
      controller.dispose();
      pendingRead.complete(_snapshot(2));
      await changed;

      expect(gateway.reads, 2);
      expect(notifications, beforeDispose);
      expect(controller.snapshot?.version, 1);
    });

    test('dispose cancels queued event work and suppresses callbacks', () async {
      final gateway = _ControlledGateway();
      gateway.onRead = (_) => Future.value(_snapshot(1));
      final controller = HomeController(gateway: gateway);
      await controller.load();
      var notifications = 0;
      controller.addListener(() => notifications++);

      final refresh = Completer<HomeSnapshotData?>();
      gateway.onRefresh = (_) => refresh.future;
      final refreshing = controller.refresh();
      final changed = controller.onHomeChanged(2);
      final beforeDispose = notifications;
      controller.dispose();
      refresh.complete(_snapshot(2));
      await Future.wait([refreshing, changed]);

      expect(gateway.reads, 1);
      expect(gateway.refreshes, 1);
      expect(notifications, beforeDispose);
      expect(controller.refreshing, isFalse);
      expect(controller.snapshot?.version, 1);
    });
  });
}
