import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/local_audio_import.dart';
import 'package:vehicoule/blood/local_folder_import.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';

// Focused wiring guard for the LocalFolderImportScope that BloodHostApp
// installs in lib/main.dart: the scope callbacks must reach the current
// BloodCoreHost folder methods through the injected folder client, map native
// failures onto FolderResult, and never nest duplicate scopes.

final class _Wire {
  _Wire(this.session);

  final String session;
  int _generation = 0;

  List<String> _applied(String id, {Map<String, Object?>? value}) => <String>[
    jsonEncode(<String, Object?>{
      'v': 1,
      'kind': 'result',
      'id': id,
      'session': session,
      'status': 'applied',
      'change': null,
      'value': ?value,
    }),
  ];

  List<String> _unknown(String id) => <String>[
    jsonEncode(<String, Object?>{
      'v': 1,
      'kind': 'error',
      'id': id,
      'session': session,
      'error': 'unknown_op',
    }),
  ];

  Future<List<String>> exchange(String raw) async {
    final cmd = (jsonDecode(raw) as Map).cast<String, Object?>();
    final id = cmd['id'] as String;
    final op = cmd['op'] as String;
    switch (op) {
      case 'hello':
        return _applied(id);
      case 'attach':
        _generation++;
        return _applied(
          id,
          value: <String, Object?>{
            'client': <String, Object?>{'session': session, 'generation': '$_generation'},
            'active': null,
            'playing': null,
            'favorite': false,
          },
        );
      case 'queue.list':
        return _applied(
          id,
          value: <String, Object?>{'entries': <Object?>[], 'selected': null, 'active': null},
        );
      case 'library.saved_page':
      case 'local_file.list':
        return _applied(
          id,
          value: <String, Object?>{
            'revision': '1',
            'total': '0',
            'has_more': false,
            'rows': <Object?>[],
          },
        );
      case 'settings.get':
        return _applied(
          id,
          value: <String, Object?>{
            'language': 'en',
            'theme': 'system',
            'region': 'world',
            'disabled_providers': <Object?>[],
          },
        );
      default:
        // queue.page and any other unhandled op decline so the client falls
        // back (queue.list) or surfaces a catchable BridgeErrorException.
        return _unknown(id);
    }
  }
}

final class _FolderDriver implements BloodLocalFolderChannelDriver {
  final StreamController<Object?> _events = StreamController<Object?>.broadcast(sync: true);
  final List<({String method, Map<String, Object?> args})> calls =
      <({String method, Map<String, Object?> args})>[];
  Object? Function(String method, Map<String, Object?> args)? onInvoke;

  Object? defaultReply(String method, Map<String, Object?> arguments) {
    switch (method) {
      case 'pickFolder':
        return <String, Object?>{
          'folderId': arguments['folderId'],
          'title': 'Folder',
          'state': 'granted',
        };
      case 'scanFolder':
        return <String, Object?>{
          'folderId': arguments['folderId'],
          'scanId': arguments['scanId'],
          'state': 'scanning',
        };
      case 'cancelScan':
        return <String, Object?>{
          'folderId': arguments['folderId'],
          'scanId': arguments['scanId'],
          'state': 'cancelled',
        };
      case 'stopFolder':
        return <String, Object?>{'folderId': arguments['folderId'], 'state': 'stopped'};
      case 'listFolders':
        return <String, Object?>{'folders': <Object?>[]};
    }
    throw UnimplementedError(method);
  }

  @override
  Future<Object?> invoke(String method, Map<String, Object?> arguments) async {
    calls.add((method: method, args: Map<String, Object?>.of(arguments)));
    final override = onInvoke;
    if (override != null) return override(method, arguments);
    return defaultReply(method, arguments);
  }

  @override
  Stream<Object?> get events => _events.stream;

  void emit(Map<String, Object?> event) => _events.add(event);

  List<({String method, Map<String, Object?> args})> callsTo(String method) =>
      calls.where((call) => call.method == method).toList();

  Future<void> close() => _events.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('BloodHostApp installs one LocalFolderImportScope wired to the host', (tester) async {
    final wire = _Wire('401');
    final driver = _FolderDriver();
    final picker = BloodLocalFolderPicker(driver: driver);
    final host = BloodCoreHost(
      transport: CallbackBloodTransport(wire.exchange),
      sessionId: 401,
      folderClient: picker,
      positionTickInterval: null,
      folderScanTimeout: const Duration(seconds: 10),
    );
    // Teardown is fire-and-forget: with this headless configuration
    // (injected folder client + NoopBloodAudioBridge) host.dispose() awaits a
    // zone-bound stream closure that never flushes under widget-test pumps,
    // in fake or real async. BloodHostApp disposal itself is covered by the
    // BloodHostApp widget integration tests in blood_host_test.dart; this
    // test only verifies the scope wiring, so teardown must never block it.
    addTearDown(() {
      unawaited(host.dispose());
      unawaited(picker.dispose());
      unawaited(driver.close());
    });

    tester.view.physicalSize = const Size(420, 840);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(BloodHostApp(host: host, ownsHost: false));

    // Wait for the host to start and the scoped tree to mount.
    for (var i = 0; i < 60 && find.byType(LocalFolderImportScope).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(PlaybackShell), findsOneWidget);
    expect(find.byType(LocalFolderImportScope), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(LocalFolderImportScope),
        matching: find.byType(LocalAudioImportScope),
      ),
      findsOneWidget,
    );
    final scope = tester.widget<LocalFolderImportScope>(find.byType(LocalFolderImportScope));

    // Everything below stays inside the fake-async zone: the host chains its
    // work through zone-bound futures and stream subscriptions, so real-async
    // runAsync would stall behind microtasks only a pump can flush.
    Future<void> spinUntil(bool Function() condition, String label) async {
      for (var i = 0; i < 120 && !condition(); i++) {
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(condition(), isTrue, reason: 'timed out waiting for $label');
    }

    // pickFolder -> host.pickAndScanFolder -> native pick + scan + terminal.
    FolderResult? pickResult;
    var pickDone = false;
    unawaited(
      scope.pickFolder().then((result) {
        pickResult = result;
        pickDone = true;
      }),
    );
    await spinUntil(() => driver.callsTo('scanFolder').isNotEmpty, 'scanFolder call');
    final scanCall = driver.callsTo('scanFolder').single;
    final folderId = scanCall.args['folderId'] as String;
    final scanId = scanCall.args['scanId'] as String;
    expect(driver.callsTo('pickFolder'), hasLength(1));
    driver.emit(<String, Object?>{
      'event': 'scanComplete',
      'folderId': folderId,
      'scanId': scanId,
      'state': 'completed',
      'seen': '0',
      'imported': '0',
      'skipped': '0',
    });
    await spinUntil(() => pickDone, 'pick result');
    expect(pickResult, FolderResult.completed);

    // rescanFolder -> host.rescanFolder with the same folder identity.
    FolderResult? rescanResult;
    var rescanDone = false;
    unawaited(
      scope.rescanFolder(folderId).then((result) {
        rescanResult = result;
        rescanDone = true;
      }),
    );
    await spinUntil(() => driver.callsTo('scanFolder').length == 2, 'second scanFolder call');
    final rescanCall = driver.callsTo('scanFolder').last;
    expect(rescanCall.args['folderId'], folderId);
    driver.emit(<String, Object?>{
      'event': 'scanComplete',
      'folderId': folderId,
      'scanId': rescanCall.args['scanId'] as String,
      'state': 'completed',
      'seen': '0',
      'imported': '0',
      'skipped': '0',
    });
    await spinUntil(() => rescanDone, 'rescan result');
    expect(rescanResult, FolderResult.completed);

    // stopFolder -> host.stopFolder -> native stop reply.
    FolderResult? stopResult;
    var stopDone = false;
    unawaited(
      scope.stopFolder(folderId).then((result) {
        stopResult = result;
        stopDone = true;
      }),
    );
    await spinUntil(() => stopDone, 'stop result');
    expect(stopResult, FolderResult.completed);
    expect(driver.callsTo('stopFolder'), hasLength(1));
    expect(driver.callsTo('stopFolder').single.args['folderId'], folderId);

    // A native revoked failure maps onto FolderResult.revoked.
    driver.onInvoke = (method, args) {
      if (method == 'pickFolder') {
        throw PlatformException(code: 'revoked', message: 'grant revoked');
      }
      return driver.defaultReply(method, args);
    };
    FolderResult? revokedResult;
    var revokedDone = false;
    unawaited(
      scope.pickFolder().then((result) {
        revokedResult = result;
        revokedDone = true;
      }),
    );
    await spinUntil(() => revokedDone, 'revoked pick result');
    expect(revokedResult, FolderResult.revoked);
    driver.onInvoke = null;

    // Rebuilds never accumulate duplicate scopes.
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(LocalFolderImportScope), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(seconds: 60)));
}
