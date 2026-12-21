import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/plugins/first_run_sheet.dart';
import 'package:vehicoule/plugins/plugins_controller.dart';
import 'package:vehicoule/plugins/sources_plugins_page.dart';
import 'package:vehicoule/settings/settings_controller.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';

PluginCatalogState _makeState({
  bool firstRunComplete = true,
  String? catalogUrl,
  String defaultCatalogUrl = 'https://catalog.vehicoule.example/index.json',
  List<PluginInfo> plugins = const [],
  int pendingUpdateCount = 0,
}) => PluginCatalogState(
  firstRunComplete: firstRunComplete,
  catalogUrl: catalogUrl,
  defaultCatalogUrl: defaultCatalogUrl,
  plugins: plugins,
  pendingUpdateCount: pendingUpdateCount,
);

PluginInfo _makePlugin({
  required String id,
  String name = 'Test Plugin',
  String version = '1.0.0',
  String contractVersion = '1.1',
  List<String> universes = const ['music'],
  List<String> capabilities = const ['catalog'],
  bool enabled = true,
  bool active = true,
  String? updateAvailableVersion,
}) => PluginInfo(
  id: id,
  name: name,
  version: version,
  contractVersion: contractVersion,
  universes: universes,
  capabilities: capabilities,
  enabled: enabled,
  active: active,
  updateAvailableVersion: updateAvailableVersion,
);

CatalogEntry _makeCatalogEntry({
  required String id,
  String name = 'Catalog Plugin',
  String version = '2.0.0',
  String contractVersion = '1.1',
  List<String> universes = const ['music'],
  List<String> capabilities = const ['catalog', 'metadata'],
  String? installedVersion,
  bool updateAvailable = false,
}) => CatalogEntry(
  id: id,
  name: name,
  version: version,
  contractVersion: contractVersion,
  universes: universes,
  capabilities: capabilities,
  installedVersion: installedVersion,
  updateAvailable: updateAvailable,
);

void main() {
  group('PluginsController', () {
    test('initial state: hydrated without readState, no state, no problem', () {
      final controller = PluginsController();
      addTearDown(controller.dispose);
      expect(controller.hydrated, isTrue);
      expect(controller.state, isNull);
      expect(controller.loading, isFalse);
      expect(controller.busy, isFalse);
      expect(controller.checkingUpdates, isFalse);
      expect(controller.problem, isNull);
      expect(controller.pendingUpdateCount, 0);
      expect(controller.needsFirstRunPrompt, isFalse);
      expect(controller.catalogEntries, isEmpty);
    });

    test('controller with initial state is hydrated immediately', () {
      final controller = PluginsController(initial: _makeState(firstRunComplete: false));
      addTearDown(controller.dispose);
      expect(controller.hydrated, isTrue);
      expect(controller.needsFirstRunPrompt, isTrue);
      expect(controller.state?.firstRunComplete, isFalse);
    });

    test('load hydrates state from readState callback', () async {
      final controller = PluginsController(
        readState: () async => PluginStateResult(
          state: _makeState(
            firstRunComplete: false,
            catalogUrl: 'https://example.com/catalog.json',
            plugins: [_makePlugin(id: 'p1')],
            pendingUpdateCount: 1,
          ),
        ),
      );
      addTearDown(controller.dispose);
      expect(controller.hydrated, isFalse);
      await controller.load();
      expect(controller.hydrated, isTrue);
      expect(controller.loading, isFalse);
      expect(controller.state?.firstRunComplete, isFalse);
      expect(controller.state?.catalogUrl, 'https://example.com/catalog.json');
      expect(controller.plugins.length, 1);
      expect(controller.pendingUpdateCount, 1);
      expect(controller.needsFirstRunPrompt, isTrue);
      expect(controller.problem, isNull);
    });

    test('load maps PlatformException to disconnected', () async {
      final controller = PluginsController(
        readState: () => Future<PluginStateResult?>.error(
          PlatformException(code: 'channel-error', message: 'disconnected'),
        ),
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.hydrated, isFalse);
      expect(controller.problem, PluginProblem.disconnected);
      expect(controller.needsFirstRunPrompt, isFalse);
    });

    test('load with problem result does not hydrate', () async {
      final controller = PluginsController(
        readState: () async => PluginStateResult(problem: PluginProblem.storage),
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.hydrated, isFalse);
      expect(controller.problem, PluginProblem.storage);
    });

    test('load does NOT trigger checkUpdates (zero network on startup)', () async {
      var checkCalled = false;
      final controller = PluginsController(
        readState: () async =>
            PluginStateResult(state: _makeState(catalogUrl: 'https://example.com/catalog.json')),
        checkUpdatesCallback: () async {
          checkCalled = true;
          return CatalogCheckResult(entries: const [], state: _makeState());
        },
      );
      addTearDown(controller.dispose);
      await controller.load();
      expect(checkCalled, isFalse);
      expect(controller.catalogEntries, isEmpty);
    });

    test('completeFirstRun(false) dismisses prompt with zero network', () async {
      var writerCalled = false;
      var checkCalled = false;
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) async {
          writerCalled = true;
          return PluginStateResult(state: _makeState(firstRunComplete: true, catalogUrl: null));
        },
        checkUpdatesCallback: () async {
          checkCalled = true;
          return CatalogCheckResult(entries: const []);
        },
      );
      addTearDown(controller.dispose);
      expect(controller.needsFirstRunPrompt, isTrue);
      await controller.completeFirstRun(false);
      expect(writerCalled, isTrue);
      expect(checkCalled, isFalse);
      expect(controller.needsFirstRunPrompt, isFalse);
      expect(controller.state?.firstRunComplete, isTrue);
      expect(controller.busy, isFalse);
    });

    test('completeFirstRun(true) opts into catalog', () async {
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) async {
          return PluginStateResult(
            state: _makeState(
              firstRunComplete: true,
              catalogUrl: installAll ? 'https://catalog.vehicoule.example/index.json' : null,
            ),
          );
        },
      );
      addTearDown(controller.dispose);
      await controller.completeFirstRun(true);
      expect(controller.needsFirstRunPrompt, isFalse);
      expect(controller.state?.firstRunComplete, isTrue);
      expect(controller.catalogUrl, 'https://catalog.vehicoule.example/index.json');
    });

    test('completeFirstRun offline failure surfaces problem and preserves state', () async {
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) async {
          return PluginStateResult(problem: PluginProblem.offline);
        },
      );
      addTearDown(controller.dispose);
      await controller.completeFirstRun(true);
      expect(controller.problem, PluginProblem.offline);
      expect(controller.needsFirstRunPrompt, isTrue);
      expect(controller.state?.firstRunComplete, isFalse);
      expect(controller.busy, isFalse);
    });

    test('completeFirstRun retry after offline failure succeeds', () async {
      var attempts = 0;
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) async {
          attempts++;
          if (attempts == 1) return PluginStateResult(problem: PluginProblem.offline);
          return PluginStateResult(
            state: _makeState(firstRunComplete: true, catalogUrl: 'https://example.com/c.json'),
          );
        },
      );
      addTearDown(controller.dispose);
      await controller.completeFirstRun(true);
      expect(controller.problem, PluginProblem.offline);
      expect(controller.needsFirstRunPrompt, isTrue);
      await controller.completeFirstRun(true);
      expect(controller.problem, isNull);
      expect(controller.needsFirstRunPrompt, isFalse);
      expect(attempts, 2);
    });

    test('completeFirstRun maps PlatformException to disconnected', () async {
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) =>
            Future<PluginStateResult?>.error(PlatformException(code: 'channel-error')),
      );
      addTearDown(controller.dispose);
      await controller.completeFirstRun(true);
      expect(controller.problem, PluginProblem.disconnected);
    });

    test('completeFirstRun with no callback applies local state', () async {
      final controller = PluginsController(initial: _makeState(firstRunComplete: false));
      addTearDown(controller.dispose);
      await controller.completeFirstRun(false);
      expect(controller.needsFirstRunPrompt, isFalse);
      expect(controller.state?.firstRunComplete, isTrue);
    });

    test('setCatalogSource sets URL', () async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: null),
        setCatalogSourceCallback: (url) async =>
            PluginStateResult(state: _makeState(catalogUrl: url)),
      );
      addTearDown(controller.dispose);
      await controller.setCatalogSource('https://example.com/custom.json');
      expect(controller.catalogUrl, 'https://example.com/custom.json');
      expect(controller.problem, isNull);
    });

    test('setCatalogSource clears URL (turn off)', () async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        setCatalogSourceCallback: (url) async =>
            PluginStateResult(state: _makeState(catalogUrl: url)),
      );
      addTearDown(controller.dispose);
      await controller.setCatalogSource(null);
      expect(controller.catalogUrl, isNull);
    });

    test('setCatalogSource with no callback applies local state', () async {
      final controller = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(controller.dispose);
      await controller.setCatalogSource('https://example.com/custom.json');
      expect(controller.catalogUrl, 'https://example.com/custom.json');
      await controller.setCatalogSource(null);
      expect(controller.catalogUrl, isNull);
    });

    test('checkUpdates requires catalogUrl', () async {
      var checkCalled = false;
      final controller = PluginsController(
        initial: _makeState(catalogUrl: null),
        checkUpdatesCallback: () async {
          checkCalled = true;
          return CatalogCheckResult(entries: const []);
        },
      );
      addTearDown(controller.dispose);
      await controller.checkUpdates();
      expect(checkCalled, isFalse);
    });

    test('checkUpdates populates catalog entries and updates state', () async {
      final controller = PluginsController(
        initial: _makeState(
          catalogUrl: 'https://example.com/catalog.json',
          plugins: [_makePlugin(id: 'p1', version: '1.0.0')],
        ),
        checkUpdatesCallback: () async => CatalogCheckResult(
          entries: [
            _makeCatalogEntry(
              id: 'p1',
              installedVersion: '1.0.0',
              updateAvailable: true,
              version: '2.0.0',
            ),
            _makeCatalogEntry(id: 'p2', installedVersion: null),
          ],
          state: _makeState(
            catalogUrl: 'https://example.com/catalog.json',
            plugins: [_makePlugin(id: 'p1', version: '1.0.0', updateAvailableVersion: '2.0.0')],
            pendingUpdateCount: 1,
          ),
        ),
      );
      addTearDown(controller.dispose);
      await controller.checkUpdates();
      expect(controller.checkingUpdates, isFalse);
      expect(controller.catalogEntries.length, 2);
      expect(controller.pendingUpdateCount, 1);
      expect(controller.pendingUpdates.length, 1);
      expect(controller.pendingUpdates.first.id, 'p1');
      expect(controller.availableCatalogEntries.length, 1);
      expect(controller.availableCatalogEntries.first.id, 'p2');
    });

    test('checkUpdates offline failure surfaces problem', () async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        checkUpdatesCallback: () async => CatalogCheckResult(problem: PluginProblem.offline),
      );
      addTearDown(controller.dispose);
      await controller.checkUpdates();
      expect(controller.problem, PluginProblem.offline);
      expect(controller.checkingUpdates, isFalse);
    });

    test('checkUpdates maps PlatformException to disconnected', () async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        checkUpdatesCallback: () =>
            Future<CatalogCheckResult?>.error(PlatformException(code: 'channel-error')),
      );
      addTearDown(controller.dispose);
      await controller.checkUpdates();
      expect(controller.problem, PluginProblem.disconnected);
    });

    test('updatePlugin applies new state', () async {
      final controller = PluginsController(
        initial: _makeState(
          catalogUrl: 'https://example.com/catalog.json',
          plugins: [_makePlugin(id: 'p1', version: '1.0.0', updateAvailableVersion: '2.0.0')],
          pendingUpdateCount: 1,
        ),
        updatePluginCallback: (id) async => PluginActionResult(
          state: _makeState(
            catalogUrl: 'https://example.com/catalog.json',
            plugins: [_makePlugin(id: 'p1', version: '2.0.0')],
            pendingUpdateCount: 0,
          ),
        ),
      );
      addTearDown(controller.dispose);
      await controller.updatePlugin('p1');
      expect(controller.pendingUpdateCount, 0);
      expect(controller.plugins.first.version, '2.0.0');
      expect(controller.plugins.first.updateAvailableVersion, isNull);
      expect(controller.isPluginBusy('p1'), isFalse);
    });

    test('dismissUpdate clears pending update', () async {
      final controller = PluginsController(
        initial: _makeState(
          catalogUrl: 'https://example.com/catalog.json',
          plugins: [_makePlugin(id: 'p1', version: '1.0.0', updateAvailableVersion: '2.0.0')],
          pendingUpdateCount: 1,
        ),
        dismissUpdateCallback: (id) async => PluginStateResult(
          state: _makeState(
            catalogUrl: 'https://example.com/catalog.json',
            plugins: [_makePlugin(id: 'p1', version: '1.0.0')],
            pendingUpdateCount: 0,
          ),
        ),
      );
      addTearDown(controller.dispose);
      await controller.dismissUpdate('p1');
      expect(controller.pendingUpdateCount, 0);
      expect(controller.plugins.first.updateAvailableVersion, isNull);
    });

    test('dismissUpdate with no callback applies local state', () async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [_makePlugin(id: 'p1', updateAvailableVersion: '2.0.0')],
          pendingUpdateCount: 1,
        ),
      );
      addTearDown(controller.dispose);
      await controller.dismissUpdate('p1');
      expect(controller.pendingUpdateCount, 0);
      expect(controller.plugins.first.updateAvailableVersion, isNull);
    });

    test('setPluginEnabled toggles plugin', () async {
      final controller = PluginsController(
        initial: _makeState(plugins: [_makePlugin(id: 'p1', enabled: true, active: true)]),
        setPluginEnabledCallback: (id, enabled) async => PluginActionResult(
          state: _makeState(
            plugins: [_makePlugin(id: 'p1', enabled: enabled, active: enabled)],
          ),
        ),
      );
      addTearDown(controller.dispose);
      await controller.setPluginEnabled('p1', false);
      expect(controller.plugins.first.enabled, isFalse);
      expect(controller.plugins.first.active, isFalse);
    });

    test('setPluginEnabled with no callback applies local state', () async {
      final controller = PluginsController(
        initial: _makeState(plugins: [_makePlugin(id: 'p1', enabled: true, active: true)]),
      );
      addTearDown(controller.dispose);
      await controller.setPluginEnabled('p1', false);
      expect(controller.plugins.first.enabled, isFalse);
    });

    test('uninstallPlugin removes plugin', () async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [
            _makePlugin(id: 'p1'),
            _makePlugin(id: 'p2'),
          ],
        ),
        uninstallPluginCallback: (id) async => PluginStateResult(
          state: _makeState(plugins: [_makePlugin(id: 'p2')]),
        ),
      );
      addTearDown(controller.dispose);
      await controller.uninstallPlugin('p1');
      expect(controller.plugins.length, 1);
      expect(controller.plugins.first.id, 'p2');
    });

    test('uninstallPlugin with no callback applies local state', () async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [
            _makePlugin(id: 'p1'),
            _makePlugin(id: 'p2'),
          ],
        ),
      );
      addTearDown(controller.dispose);
      await controller.uninstallPlugin('p1');
      expect(controller.plugins.length, 1);
      expect(controller.plugins.first.id, 'p2');
    });

    test('installPlugin adds plugin from catalog', () async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        installPluginCallback: (id) async => PluginActionResult(
          state: _makeState(
            catalogUrl: 'https://example.com/catalog.json',
            plugins: [_makePlugin(id: id)],
          ),
        ),
      );
      addTearDown(controller.dispose);
      await controller.installPlugin('p1');
      expect(controller.plugins.length, 1);
      expect(controller.plugins.first.id, 'p1');
    });

    test('duplicate tap while action in flight is ignored', () async {
      final completer = Completer<PluginActionResult?>();
      var callCount = 0;
      final controller = PluginsController(
        initial: _makeState(plugins: [_makePlugin(id: 'p1', enabled: true)]),
        setPluginEnabledCallback: (id, enabled) {
          callCount++;
          return completer.future;
        },
      );
      addTearDown(controller.dispose);
      final first = controller.setPluginEnabled('p1', false);
      expect(controller.isPluginBusy('p1'), isTrue);
      final second = controller.setPluginEnabled('p1', false);
      expect(callCount, 1);
      completer.complete(
        PluginActionResult(
          state: _makeState(plugins: [_makePlugin(id: 'p1', enabled: false)]),
        ),
      );
      await Future.wait([first, second]);
      expect(callCount, 1);
      expect(controller.isPluginBusy('p1'), isFalse);
      expect(controller.plugins.first.enabled, isFalse);
    });

    test('busy guard blocks mutating operations while busy', () async {
      final completer = Completer<PluginStateResult?>();
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (_) => completer.future,
        setCatalogSourceCallback: (url) async =>
            PluginStateResult(state: _makeState(catalogUrl: url)),
      );
      addTearDown(controller.dispose);
      final firstRun = controller.completeFirstRun(true);
      expect(controller.busy, isTrue);
      await controller.setCatalogSource('https://example.com/x.json');
      expect(controller.catalogUrl, isNull);
      completer.complete(PluginStateResult(state: _makeState(firstRunComplete: true)));
      await firstRun;
      expect(controller.busy, isFalse);
      expect(controller.needsFirstRunPrompt, isFalse);
    });

    test('dismissProblem clears the problem', () async {
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (_) async => PluginStateResult(problem: PluginProblem.offline),
      );
      addTearDown(controller.dispose);
      await controller.completeFirstRun(true);
      expect(controller.problem, PluginProblem.offline);
      controller.dismissProblem();
      expect(controller.problem, isNull);
    });

    test('dispose during pending operation does not notify listeners', () async {
      final completer = Completer<PluginStateResult?>();
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (_) => completer.future,
      );
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = controller.completeFirstRun(true);
      final countBefore = notifications;
      controller.dispose();
      completer.complete(PluginStateResult(state: _makeState(firstRunComplete: true)));
      await pending;
      expect(notifications, countBefore);
    });

    test('dispose during pending load does not notify listeners', () async {
      final completer = Completer<PluginStateResult?>();
      final controller = PluginsController(readState: () => completer.future);
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = controller.load();
      final countBefore = notifications;
      controller.dispose();
      completer.complete(PluginStateResult(state: _makeState()));
      await pending;
      expect(notifications, countBefore);
    });

    test('load clears loading even when superseded by a newer mutation', () async {
      final completer = Completer<PluginStateResult?>();
      var reads = 0;
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        readState: () {
          reads++;
          return completer.future;
        },
      );
      addTearDown(controller.dispose);
      final pendingLoad = controller.load();
      expect(controller.loading, isTrue);
      // Concurrent load is ignored while already loading.
      await controller.load();
      expect(reads, 1);
      // Newer mutation advances generation before load completes.
      await controller.completeFirstRun(false);
      expect(controller.state?.firstRunComplete, isTrue);
      // Stale load resolves with old firstRunComplete: false — must not overwrite, must clear loading.
      completer.complete(PluginStateResult(state: _makeState(firstRunComplete: false)));
      await pendingLoad;
      expect(controller.loading, isFalse);
      expect(controller.state?.firstRunComplete, isTrue);
    });

    test('pendingUpdateCount reflects state', () {
      final controller = PluginsController(initial: _makeState(pendingUpdateCount: 3));
      addTearDown(controller.dispose);
      expect(controller.pendingUpdateCount, 3);
    });

    test('needsFirstRunPrompt is false when not hydrated', () {
      final controller = PluginsController(
        readState: () async => PluginStateResult(state: _makeState(firstRunComplete: false)),
      );
      addTearDown(controller.dispose);
      expect(controller.needsFirstRunPrompt, isFalse);
    });

    test('needsFirstRunPrompt is false when state is null', () {
      final controller = PluginsController();
      addTearDown(controller.dispose);
      expect(controller.hydrated, isTrue);
      expect(controller.state, isNull);
      expect(controller.needsFirstRunPrompt, isFalse);
    });
  });

  group('FirstRunConsentSheet', () {
    Widget wrapSheet(
      PluginsController controller, {
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
    }) {
      return MaterialApp(
        theme: playerTheme(brightness),
        locale: locale,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showFirstRunConsentSheet(context, controller: controller),
                child: const Text('Show'),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('renders title, explanation, Install all and Not now buttons', (tester) async {
      final controller = PluginsController(initial: _makeState(firstRunComplete: false));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapSheet(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(find.text('Plugins'), findsOneWidget);
      expect(
        find.text(
          'Local files need no provider. The network stays idle until you install a plugin.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('first-run-install-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('first-run-not-now')), findsOneWidget);
      expect(find.text('Install all'), findsOneWidget);
      expect(find.text('Not now'), findsOneWidget);
    });

    testWidgets('renders French localization', (tester) async {
      final controller = PluginsController(initial: _makeState(firstRunComplete: false));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapSheet(controller, locale: const Locale('fr')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(find.text('Tout installer'), findsOneWidget);
      expect(find.text('Pas maintenant'), findsOneWidget);
    });

    testWidgets('Not now triggers completeFirstRun(false) and dismisses', (tester) async {
      var calledWith = -1;
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) async {
          calledWith = installAll ? 1 : 0;
          return PluginStateResult(state: _makeState(firstRunComplete: true));
        },
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapSheet(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('first-run-not-now')));
      await tester.pumpAndSettle();
      expect(calledWith, 0);
      expect(controller.needsFirstRunPrompt, isFalse);
      expect(find.byKey(const ValueKey('first-run-install-all')), findsNothing);
    });

    testWidgets('Install all triggers completeFirstRun(true)', (tester) async {
      var calledWith = -1;
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) async {
          calledWith = installAll ? 1 : 0;
          return PluginStateResult(
            state: _makeState(firstRunComplete: true, catalogUrl: 'https://example.com/c.json'),
          );
        },
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapSheet(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('first-run-install-all')));
      await tester.pumpAndSettle();
      expect(calledWith, 1);
      expect(controller.needsFirstRunPrompt, isFalse);
    });

    testWidgets('Install all offline error shows banner with Retry', (tester) async {
      var attempts = 0;
      final controller = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) async {
          attempts++;
          if (attempts == 1) return PluginStateResult(problem: PluginProblem.offline);
          return PluginStateResult(state: _makeState(firstRunComplete: true));
        },
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapSheet(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('first-run-install-all')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-error-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('first-run-error-retry')), findsOneWidget);
      expect(find.text('You are offline. Connect to the internet and try again.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('first-run-error-retry')));
      await tester.pumpAndSettle();
      expect(controller.needsFirstRunPrompt, isFalse);
      expect(attempts, 2);
    });

    testWidgets('touch targets >= 48dp at 2.0x text scale on 360dp Zinc EN', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = PluginsController(initial: _makeState(firstRunComplete: false));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapSheet(controller, textScale: 2.0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final installSize = tester.getSize(find.byKey(const ValueKey('first-run-install-all')));
      expect(installSize.height, greaterThanOrEqualTo(48));
      expect(installSize.width, greaterThanOrEqualTo(48));
      final notNowSize = tester.getSize(find.byKey(const ValueKey('first-run-not-now')));
      expect(notNowSize.height, greaterThanOrEqualTo(48));
      expect(notNowSize.width, greaterThanOrEqualTo(48));
    });

    testWidgets('touch targets >= 48dp at 2.0x text scale on 360dp Graphite FR', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = PluginsController(initial: _makeState(firstRunComplete: false));
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        wrapSheet(
          controller,
          locale: const Locale('fr'),
          brightness: Brightness.dark,
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final installSize = tester.getSize(find.byKey(const ValueKey('first-run-install-all')));
      expect(installSize.height, greaterThanOrEqualTo(48));
      final notNowSize = tester.getSize(find.byKey(const ValueKey('first-run-not-now')));
      expect(notNowSize.height, greaterThanOrEqualTo(48));
    });

    testWidgets('system Back does not dismiss consent sheet before explicit choice', (
      tester,
    ) async {
      final controller = PluginsController(initial: _makeState(firstRunComplete: false));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapSheet(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-install-all')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-install-all')), findsOneWidget);
      expect(controller.needsFirstRunPrompt, isTrue);
    });
  });

  group('SourcesPluginsPage', () {
    Widget wrapPage(
      PluginsController controller, {
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
    }) {
      return MaterialApp(
        theme: playerTheme(brightness),
        locale: locale,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: _SourcesPageHarness(controller: controller),
      );
    }

    testWidgets('renders page title and catalog source section', (tester) async {
      final controller = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      expect(find.text('Sources & Plugins'), findsOneWidget);
      expect(find.text('Catalog Source'), findsOneWidget);
      expect(find.text('Off — local files only'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-source-official')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-source-edit')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-check-updates')), findsOneWidget);
    });

    testWidgets('renders French localization', (tester) async {
      final controller = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, locale: const Locale('fr')));
      await tester.pumpAndSettle();
      expect(find.text('Sources & Plugins'), findsOneWidget);
      expect(find.text('Source du catalogue'), findsOneWidget);
      expect(find.text('Désactivé — fichiers locaux uniquement'), findsOneWidget);
    });

    testWidgets('shows configured catalog URL', (tester) async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      expect(find.text('https://example.com/catalog.json'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-source-clear')), findsOneWidget);
    });

    testWidgets('Use official catalog sets default URL', (tester) async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: null),
        setCatalogSourceCallback: (url) async =>
            PluginStateResult(state: _makeState(catalogUrl: url)),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-source-official')));
      await tester.pumpAndSettle();
      expect(controller.catalogUrl, 'https://catalog.vehicoule.example/index.json');
    });

    testWidgets('Turn off source clears URL', (tester) async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        setCatalogSourceCallback: (url) async =>
            PluginStateResult(state: _makeState(catalogUrl: url)),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-source-clear')));
      await tester.pumpAndSettle();
      expect(controller.catalogUrl, isNull);
    });

    testWidgets('Edit URL dialog validates HTTPS and saves', (tester) async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: null),
        setCatalogSourceCallback: (url) async =>
            PluginStateResult(state: _makeState(catalogUrl: url)),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-source-edit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('plugins-source-url-input')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('plugins-source-url-input')),
        'http://insecure.com/x.json',
      );
      await tester.tap(find.byKey(const ValueKey('plugins-source-url-save')));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid HTTPS URL.'), findsOneWidget);
      expect(controller.catalogUrl, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('plugins-source-url-input')),
        'https://example.com/custom.json',
      );
      await tester.tap(find.byKey(const ValueKey('plugins-source-url-save')));
      await tester.pumpAndSettle();
      expect(controller.catalogUrl, 'https://example.com/custom.json');
    });

    testWidgets('Edit URL dialog cancel does not save', (tester) async {
      final controller = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-source-edit')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('plugins-source-url-input')),
        'https://example.com/custom.json',
      );
      await tester.tap(find.byKey(const ValueKey('plugins-source-url-cancel')));
      await tester.pumpAndSettle();
      expect(controller.catalogUrl, isNull);
    });

    testWidgets('Check for updates button triggers checkUpdates', (tester) async {
      var checkCalled = false;
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        checkUpdatesCallback: () async {
          checkCalled = true;
          return CatalogCheckResult(
            entries: [_makeCatalogEntry(id: 'p1')],
            state: _makeState(catalogUrl: 'https://example.com/catalog.json'),
          );
        },
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-check-updates')));
      await tester.pumpAndSettle();
      expect(checkCalled, isTrue);
    });

    testWidgets('Check for updates disabled when catalogUrl is null', (tester) async {
      final controller = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      final button = tester.widget<ExpressivePillButton>(
        find.byKey(const ValueKey('plugins-check-updates')),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('shows empty installed plugins state', (tester) async {
      final controller = PluginsController(initial: _makeState(plugins: const []));
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      expect(find.text('Installed plugins'), findsOneWidget);
      expect(find.text('No plugins installed. Local files work without plugins.'), findsOneWidget);
    });

    testWidgets('shows installed plugins with chips, status, toggle, uninstall', (tester) async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [
            _makePlugin(
              id: 'p1',
              name: 'Music Brainz',
              version: '1.2.0',
              universes: ['music'],
              capabilities: ['catalog', 'metadata'],
              enabled: true,
              active: true,
            ),
            _makePlugin(
              id: 'p2',
              name: 'Paused Source',
              version: '1.0.0',
              enabled: false,
              active: false,
            ),
            _makePlugin(
              id: 'p3',
              name: 'Evicted Source',
              version: '1.0.0',
              enabled: true,
              active: false,
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      expect(find.text('Music Brainz'), findsOneWidget);
      expect(find.text('v1.2.0'), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('Needs attention'), findsOneWidget);
      expect(find.text('Music'), findsWidgets);
      expect(find.text('Catalog'), findsWidgets);
      expect(find.text('Metadata'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-toggle-p1')), findsOneWidget);
      expect(find.bySemanticsLabel('Toggle Music Brainz'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-uninstall-p1')), findsOneWidget);
    });

    testWidgets('toggle switch calls setPluginEnabled', (tester) async {
      var toggledTo = true;
      final controller = PluginsController(
        initial: _makeState(plugins: [_makePlugin(id: 'p1', enabled: true, active: true)]),
        setPluginEnabledCallback: (id, enabled) async {
          toggledTo = enabled;
          return PluginActionResult(
            state: _makeState(
              plugins: [_makePlugin(id: 'p1', enabled: enabled, active: enabled)],
            ),
          );
        },
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-toggle-p1')));
      await tester.pumpAndSettle();
      expect(toggledTo, isFalse);
      expect(controller.plugins.first.enabled, isFalse);
    });

    testWidgets('uninstall opens confirmation dialog', (tester) async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [_makePlugin(id: 'p1', name: 'Test Plugin')],
        ),
        uninstallPluginCallback: (id) async =>
            PluginStateResult(state: _makeState(plugins: const [])),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-uninstall-p1')));
      await tester.pumpAndSettle();
      expect(find.text('Uninstall Test Plugin?'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-uninstall-cancel')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-uninstall-confirm-p1')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('plugins-uninstall-confirm-p1')));
      await tester.pumpAndSettle();
      expect(controller.plugins, isEmpty);
    });

    testWidgets('uninstall cancel keeps plugin', (tester) async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [_makePlugin(id: 'p1', name: 'Test Plugin')],
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-uninstall-p1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-uninstall-cancel')));
      await tester.pumpAndSettle();
      expect(controller.plugins.length, 1);
    });

    testWidgets('shows pending updates section with version diff', (tester) async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [
            _makePlugin(
              id: 'p1',
              name: 'Old Plugin',
              version: '1.0.0',
              updateAvailableVersion: '2.0.0',
            ),
          ],
          pendingUpdateCount: 1,
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      expect(find.text('Pending updates'), findsOneWidget);
      expect(find.text('Old Plugin'), findsWidgets); // appears in both pending + installed
      expect(find.text('v1.0.0 → v2.0.0'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-update-p1')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-dismiss-p1')), findsOneWidget);
    });

    testWidgets('Update button calls updatePlugin', (tester) async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [_makePlugin(id: 'p1', version: '1.0.0', updateAvailableVersion: '2.0.0')],
          pendingUpdateCount: 1,
        ),
        updatePluginCallback: (id) async => PluginActionResult(
          state: _makeState(
            plugins: [_makePlugin(id: 'p1', version: '2.0.0')],
            pendingUpdateCount: 0,
          ),
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-update-p1')));
      await tester.pumpAndSettle();
      expect(controller.pendingUpdateCount, 0);
      expect(controller.plugins.first.version, '2.0.0');
    });

    testWidgets('Dismiss button calls dismissUpdate', (tester) async {
      final controller = PluginsController(
        initial: _makeState(
          plugins: [_makePlugin(id: 'p1', version: '1.0.0', updateAvailableVersion: '2.0.0')],
          pendingUpdateCount: 1,
        ),
        dismissUpdateCallback: (id) async => PluginStateResult(
          state: _makeState(
            plugins: [_makePlugin(id: 'p1', version: '1.0.0')],
            pendingUpdateCount: 0,
          ),
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-dismiss-p1')));
      await tester.pumpAndSettle();
      expect(controller.pendingUpdateCount, 0);
    });

    testWidgets('shows available catalog plugins with Install button', (tester) async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        checkUpdatesCallback: () async => CatalogCheckResult(
          entries: [
            _makeCatalogEntry(
              id: 'p1',
              name: 'New Plugin',
              version: '3.0.0',
              installedVersion: null,
            ),
          ],
          state: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-check-updates')));
      await tester.pumpAndSettle();
      expect(find.text('Available from catalog'), findsOneWidget);
      expect(find.text('New Plugin'), findsOneWidget);
      expect(find.text('v3.0.0'), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-install-p1')), findsOneWidget);
    });

    testWidgets('Install button calls installPlugin', (tester) async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        checkUpdatesCallback: () async => CatalogCheckResult(
          entries: [_makeCatalogEntry(id: 'p1', installedVersion: null)],
          state: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        ),
        installPluginCallback: (id) async => PluginActionResult(
          state: _makeState(
            catalogUrl: 'https://example.com/catalog.json',
            plugins: [_makePlugin(id: id)],
          ),
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-check-updates')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-install-p1')));
      await tester.pumpAndSettle();
      expect(controller.plugins.length, 1);
      expect(controller.plugins.first.id, 'p1');
    });

    testWidgets('error banner shows with dismiss and retry', (tester) async {
      final controller = PluginsController(
        initial: _makeState(catalogUrl: 'https://example.com/catalog.json'),
        checkUpdatesCallback: () async => CatalogCheckResult(problem: PluginProblem.offline),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-check-updates')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('plugins-error-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-error-dismiss')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-error-retry')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('plugins-error-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('plugins-error-banner')), findsNothing);
      expect(controller.problem, isNull);
    });

    testWidgets('renders cleanly at 2.0x text scale on 360dp Zinc EN', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = PluginsController(
        initial: _makeState(
          catalogUrl: 'https://example.com/catalog.json',
          plugins: [
            _makePlugin(
              id: 'p1',
              name: 'Music Brainz',
              version: '1.0.0',
              updateAvailableVersion: '2.0.0',
            ),
          ],
          pendingUpdateCount: 1,
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(wrapPage(controller, textScale: 2.0));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final key in [
        'plugins-source-official',
        'plugins-source-edit',
        'plugins-source-clear',
        'plugins-check-updates',
        'plugins-update-p1',
        'plugins-dismiss-p1',
        'plugins-toggle-p1',
        'plugins-uninstall-p1',
      ]) {
        final finder = find.byKey(ValueKey(key));
        if (finder.evaluate().isNotEmpty) {
          final size = tester.getSize(finder);
          expect(size.height, greaterThanOrEqualTo(48), reason: '$key height');
          expect(size.width, greaterThanOrEqualTo(48), reason: '$key width');
        }
      }
    });

    testWidgets('renders cleanly at 2.0x text scale on 360dp Graphite FR', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = PluginsController(
        initial: _makeState(
          catalogUrl: 'https://example.com/catalog.json',
          plugins: [
            _makePlugin(
              id: 'p1',
              name: 'Music Brainz',
              version: '1.0.0',
              updateAvailableVersion: '2.0.0',
            ),
          ],
          pendingUpdateCount: 1,
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        wrapPage(
          controller,
          locale: const Locale('fr'),
          brightness: Brightness.dark,
          textScale: 2.0,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Sources & Plugins'), findsOneWidget);
      expect(find.text('Mises à jour en attente', skipOffstage: false), findsOneWidget);
      expect(find.text('Plugins installés', skipOffstage: false), findsOneWidget);
    });
  });

  group('CompactShell plugins integration', () {
    Widget shellApp({
      AppSettingsController? settings,
      PluginsController? plugins,
      int pendingPluginUpdates = 0,
      VoidCallback? onOpenSources,
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
    }) {
      return MaterialApp(
        theme: playerTheme(brightness),
        locale: locale,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: CompactShell(
          tracks: const [],
          current: null,
          playing: false,
          play: (_) => null,
          favorite: (_) => null,
          settings: settings,
          pluginsController: plugins,
          pendingPluginUpdates: pendingPluginUpdates,
          onOpenSources: onOpenSources,
        ),
      );
    }

    testWidgets(
      'no plugins controller: no badge, no first-run sheet, sources callback still works',
      (tester) async {
        final settings = AppSettingsController();
        addTearDown(settings.dispose);
        var sourcesOpened = 0;
        await tester.pumpWidget(shellApp(settings: settings, onOpenSources: () => sourcesOpened++));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('shell-settings-badge')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('shell-settings')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-sources-plugins')));
        await tester.pumpAndSettle();
        expect(sourcesOpened, 1);
        expect(find.byKey(const ValueKey('first-run-install-all')), findsNothing);
      },
    );

    testWidgets('plugins controller with pending updates shows badge', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(
        initial: _makeState(
          plugins: [_makePlugin(id: 'p1', updateAvailableVersion: '2.0.0')],
          pendingUpdateCount: 1,
        ),
      );
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('shell-settings-badge')), findsOneWidget);
    });

    testWidgets('explicit pendingPluginUpdates overrides plugins controller', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(initial: _makeState(pendingUpdateCount: 0));
      addTearDown(plugins.dispose);
      await tester.pumpWidget(
        shellApp(settings: settings, plugins: plugins, pendingPluginUpdates: 5),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('shell-settings-badge')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      expect(find.text('5 updates need consent'), findsOneWidget);
    });

    testWidgets('Settings > Sources & Plugins navigation opens SourcesPluginsPage', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-sources-plugins')));
      await tester.pumpAndSettle();
      expect(find.text('Sources & Plugins'), findsOneWidget);
      expect(find.text('Catalog Source'), findsOneWidget);
      expect(find.byType(SourcesPluginsPage), findsOneWidget);
    });

    testWidgets('Back from Sources & Plugins returns to Settings', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-sources-plugins')));
      await tester.pumpAndSettle();
      expect(find.byType(SourcesPluginsPage), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(SourcesPluginsPage), findsNothing);
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('system Back from Sources & Plugins returns to Settings', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-sources-plugins')));
      await tester.pumpAndSettle();
      expect(find.byType(SourcesPluginsPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SourcesPluginsPage), findsNothing);
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('system Back from Settings exits to main tab', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsNothing);
      expect(find.byKey(const ValueKey('shell-settings')), findsOneWidget);
    });

    testWidgets('bottom tab exit from Sources & Plugins', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(initial: _makeState(catalogUrl: null));
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-sources-plugins')));
      await tester.pumpAndSettle();
      expect(find.byType(SourcesPluginsPage), findsOneWidget);
      await tester.tap(find.byIcon(Icons.library_books_outlined));
      await tester.pumpAndSettle();
      expect(find.byType(SourcesPluginsPage), findsNothing);
      expect(find.byIcon(Icons.library_books_rounded), findsOneWidget);
    });

    testWidgets('first-run sheet appears when needsFirstRunPrompt is true', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(initial: _makeState(firstRunComplete: false));
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-install-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('first-run-not-now')), findsOneWidget);
    });

    testWidgets('first-run sheet does NOT appear when firstRunComplete is true', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(initial: _makeState(firstRunComplete: true));
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-install-all')), findsNothing);
    });

    testWidgets('first-run sheet does NOT appear when no plugins controller', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      await tester.pumpWidget(shellApp(settings: settings));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-install-all')), findsNothing);
    });

    testWidgets('first-run Not now dismisses sheet and does not re-open', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(
        initial: _makeState(firstRunComplete: false),
        completeFirstRunCallback: (installAll) async =>
            PluginStateResult(state: _makeState(firstRunComplete: true)),
      );
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-not-now')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('first-run-not-now')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-install-all')), findsNothing);
      expect(plugins.needsFirstRunPrompt, isFalse);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('first-run-install-all')), findsNothing);
    });

    testWidgets('update badge dot in Settings tile reflects pendingUpdateCount', (tester) async {
      final settings = AppSettingsController();
      addTearDown(settings.dispose);
      final plugins = PluginsController(
        initial: _makeState(
          plugins: [
            _makePlugin(id: 'p1', updateAvailableVersion: '2.0.0'),
            _makePlugin(id: 'p2', updateAvailableVersion: '3.0.0'),
          ],
          pendingUpdateCount: 2,
        ),
      );
      addTearDown(plugins.dispose);
      await tester.pumpWidget(shellApp(settings: settings, plugins: plugins));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      expect(find.text('2 updates need consent'), findsOneWidget);
    });
  });

  group('VehicouleApp plugins wiring', () {
    testWidgets('VehicouleApp without pluginsController does not break existing behavior', (
      tester,
    ) async {
      await tester.pumpWidget(
        VehicouleApp(
          home: CompactShell(
            tracks: const [],
            current: null,
            playing: false,
            play: (_) => null,
            favorite: (_) => null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('shell-settings')), findsOneWidget);
      expect(find.byKey(const ValueKey('first-run-install-all')), findsNothing);
    });

    testWidgets('VehicouleApp with pluginsController wraps home in PluginsScope', (tester) async {
      final plugins = PluginsController(
        initial: _makeState(firstRunComplete: true, pendingUpdateCount: 2),
      );
      addTearDown(plugins.dispose);
      await tester.pumpWidget(
        VehicouleApp(
          pluginsController: plugins,
          home: CompactShell(
            tracks: const [],
            current: null,
            playing: false,
            play: (_) => null,
            favorite: (_) => null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('shell-settings-badge')), findsOneWidget);
    });
  });
}

class _SourcesPageHarness extends StatefulWidget {
  const _SourcesPageHarness({required this.controller});

  final PluginsController controller;

  @override
  State<_SourcesPageHarness> createState() => _SourcesPageHarnessState();
}

class _SourcesPageHarnessState extends State<_SourcesPageHarness> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SourcesPluginsPage(scroll: _scroll, header: 0, controller: widget.controller),
  );
}
