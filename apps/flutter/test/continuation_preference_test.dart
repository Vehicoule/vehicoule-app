import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/blood/continuation_preference.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/settings/settings_controller.dart';
import 'package:vehicoule/settings/settings_page.dart';
import 'package:vehicoule/theme.dart';

void main() {
  group('ContinuationPreference', () {
    test('defaultEnabled follows the VEHICOULE_CONTINUE_SIMILAR build flag', () {
      final preference = ContinuationPreference(capabilityPresent: true);
      addTearDown(preference.dispose);

      expect(preference.defaultEnabled, const bool.fromEnvironment('VEHICOULE_CONTINUE_SIMILAR'));
      expect(preference.enabled, preference.defaultEnabled);
      expect(preference.hydrated, isTrue);
    });

    test('defaults to disabled when nothing is persisted and the flag is off', () async {
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () async => null,
        defaultEnabled: false,
      );
      addTearDown(preference.dispose);

      expect(preference.hydrated, isFalse);
      await preference.load();

      expect(preference.enabled, isFalse);
      expect(preference.hydrated, isTrue);
      expect(preference.canEdit, isTrue);
      expect(preference.loadFailed, isFalse);
    });

    test('build flag default enables the preference when nothing is persisted', () async {
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () async => null,
        defaultEnabled: true,
      );
      addTearDown(preference.dispose);

      await preference.load();

      expect(preference.enabled, isTrue);
    });

    test('persisted value wins over the default in both directions', () async {
      final enabledByDefault = ContinuationPreference(
        capabilityPresent: true,
        read: () async => false,
        defaultEnabled: true,
      );
      addTearDown(enabledByDefault.dispose);
      await enabledByDefault.load();
      expect(enabledByDefault.enabled, isFalse);

      final disabledByDefault = ContinuationPreference(
        capabilityPresent: true,
        read: () async => true,
        defaultEnabled: false,
      );
      addTearDown(disabledByDefault.dispose);
      await disabledByDefault.load();
      expect(disabledByDefault.enabled, isTrue);
    });

    test('blocks edits until the initial load hydrates', () async {
      final readCompleter = Completer<bool?>();
      final writes = <bool>[];
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () => readCompleter.future,
        write: (value) async {
          writes.add(value);
          return value;
        },
        defaultEnabled: false,
      );
      addTearDown(preference.dispose);

      expect(preference.canEdit, isFalse);

      final loadFuture = preference.load();
      await preference.setEnabled(true);
      expect(writes, isEmpty);
      expect(preference.enabled, isFalse);

      readCompleter.complete(true);
      await loadFuture;

      expect(preference.hydrated, isTrue);
      expect(preference.canEdit, isTrue);
      expect(preference.enabled, isTrue);

      await preference.setEnabled(false);
      expect(writes, <bool>[false]);
    });

    test('setEnabled persists through the writer and notifies listeners', () async {
      final writes = <bool>[];
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () async => null,
        write: (value) async {
          writes.add(value);
          return value;
        },
        defaultEnabled: false,
      );
      addTearDown(preference.dispose);
      await preference.load();

      var notifications = 0;
      preference.addListener(() => notifications++);

      await preference.setEnabled(true);

      expect(writes, <bool>[true]);
      expect(preference.enabled, isTrue);
      expect(preference.persisted, isTrue);
      expect(preference.saving, isFalse);
      expect(preference.saveFailed, isFalse);
      expect(notifications, greaterThan(0));
    });

    test('setEnabled with an unchanged value does not write', () async {
      final writes = <bool>[];
      final preference = ContinuationPreference(
        capabilityPresent: true,
        initial: false,
        write: (value) async {
          writes.add(value);
          return value;
        },
      );
      addTearDown(preference.dispose);

      await preference.setEnabled(false);

      expect(writes, isEmpty);
      expect(preference.saving, isFalse);
    });

    test('serializes concurrent writes and rolls back to the persisted value on failure', () async {
      final firstWrite = Completer<bool?>();
      final secondWrite = Completer<bool?>();
      var activeWrites = 0;
      var maxConcurrentWrites = 0;
      final calls = <bool>[];

      final preference = ContinuationPreference(
        capabilityPresent: true,
        initial: false,
        write: (value) {
          calls.add(value);
          activeWrites++;
          if (activeWrites > maxConcurrentWrites) maxConcurrentWrites = activeWrites;
          final future = calls.length == 1 ? firstWrite.future : secondWrite.future;
          return future.whenComplete(() => activeWrites--);
        },
      );
      addTearDown(preference.dispose);

      final first = preference.setEnabled(true);
      expect(preference.enabled, isTrue);
      expect(preference.saving, isTrue);
      expect(calls.length, 1);

      // Edit again while the first write is in flight: it must wait so IO
      // cannot reorder.
      final second = preference.setEnabled(false);
      expect(preference.enabled, isFalse);
      expect(calls.length, 1);

      firstWrite.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(calls.length, 2);
      expect(calls[1], isFalse);

      // Second write fails: roll back to true (last persisted), not false.
      secondWrite.complete(null);
      await Future.wait([first, second]);

      expect(maxConcurrentWrites, 1);
      expect(preference.saving, isFalse);
      expect(preference.enabled, isTrue);
      expect(preference.persisted, isTrue);
      expect(preference.saveFailed, isTrue);

      preference.dismissError();
      expect(preference.saveFailed, isFalse);
    });

    test('throwing writer rolls back and sets saveFailed', () async {
      final preference = ContinuationPreference(
        capabilityPresent: true,
        initial: false,
        write: (_) async => throw const FileSystemException('io'),
      );
      addTearDown(preference.dispose);

      await preference.setEnabled(true);

      expect(preference.enabled, isFalse);
      expect(preference.persisted, isFalse);
      expect(preference.saveFailed, isTrue);
      expect(preference.saving, isFalse);
    });

    test('stale load reply cannot overwrite a newer edit', () async {
      var readCount = 0;
      final secondRead = Completer<bool?>();
      final writes = <bool>[];
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () {
          readCount++;
          if (readCount == 1) return Future<bool?>.value(true);
          return secondRead.future;
        },
        write: (value) async {
          writes.add(value);
          return value;
        },
      );
      addTearDown(preference.dispose);

      await preference.load();
      expect(preference.enabled, isTrue);

      final refreshFuture = preference.load();
      expect(preference.loading, isTrue);

      await preference.setEnabled(false);
      expect(preference.enabled, isFalse);
      expect(preference.loading, isFalse);

      secondRead.complete(true);
      await refreshFuture;

      expect(preference.enabled, isFalse);
      expect(writes, <bool>[false]);
    });

    test('load awaits an in-flight write drain instead of racing it', () async {
      final writeCompleter = Completer<bool?>();
      var reads = 0;
      final preference = ContinuationPreference(
        capabilityPresent: true,
        initial: false,
        read: () async {
          reads++;
          return true;
        },
        write: (_) => writeCompleter.future,
      );
      addTearDown(preference.dispose);

      final writeFuture = preference.setEnabled(true);
      expect(preference.saving, isTrue);

      final loadFuture = preference.load();
      await Future<void>.delayed(Duration.zero);
      expect(reads, 0);

      writeCompleter.complete(true);
      await Future.wait([writeFuture, loadFuture]);

      expect(reads, 1);
      expect(preference.enabled, isTrue);
      expect(preference.saving, isFalse);
    });

    test('capability absent blocks edits but still exposes the value', () async {
      final writes = <bool>[];
      final preference = ContinuationPreference(
        capabilityPresent: false,
        initial: true,
        write: (value) async {
          writes.add(value);
          return value;
        },
      );
      addTearDown(preference.dispose);

      expect(preference.enabled, isTrue);
      expect(preference.canEdit, isFalse);

      await preference.setEnabled(false);

      expect(preference.enabled, isTrue);
      expect(writes, isEmpty);
    });

    test('read failure blocks edits, stays undismissable, and retry recovers', () async {
      var attempts = 0;
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () async {
          attempts++;
          if (attempts == 1) throw const FileSystemException('denied');
          return true;
        },
        defaultEnabled: false,
      );
      addTearDown(preference.dispose);

      await preference.load();
      expect(preference.loadFailed, isTrue);
      expect(preference.hydrated, isFalse);
      expect(preference.canEdit, isFalse);

      await preference.setEnabled(true);
      expect(preference.enabled, isFalse);

      preference.dismissError();
      expect(preference.loadFailed, isTrue);

      await preference.load();
      expect(preference.loadFailed, isFalse);
      expect(preference.hydrated, isTrue);
      expect(preference.enabled, isTrue);
    });

    test('no writer keeps changes in memory only', () async {
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () async => null,
        defaultEnabled: false,
      );
      addTearDown(preference.dispose);
      await preference.load();

      await preference.setEnabled(true);

      expect(preference.enabled, isTrue);
      expect(preference.persisted, isTrue);
      expect(preference.saving, isFalse);
      expect(preference.saveFailed, isFalse);
    });

    test('disposing during a pending load or write does not throw or notify', () async {
      final readCompleter = Completer<bool?>();
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () => readCompleter.future,
      );
      var notifications = 0;
      preference.addListener(() => notifications++);

      final pendingLoad = preference.load();
      final countBeforeDispose = notifications;
      preference.dispose();

      readCompleter.complete(true);
      await pendingLoad;
      expect(notifications, countBeforeDispose);

      final writeCompleter = Completer<bool?>();
      final writePreference = ContinuationPreference(
        capabilityPresent: true,
        initial: false,
        write: (_) => writeCompleter.future,
      );
      var writeNotifications = 0;
      writePreference.addListener(() => writeNotifications++);

      final pendingWrite = writePreference.setEnabled(true);
      final countBeforeWriteDispose = writeNotifications;
      writePreference.dispose();

      writeCompleter.complete(true);
      await pendingWrite;
      expect(writeNotifications, countBeforeWriteDispose);
    });
  });

  group('ContinuationPreferenceFileStore', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('continuation_preference_test');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('roundtrips values across store instances (restart)', () async {
      final store = ContinuationPreferenceFileStore(supportDirectory: tempDir.path);
      expect(await store.read(), isNull);

      expect(await store.write(true), isTrue);
      expect(await store.read(), isTrue);

      final reopened = ContinuationPreferenceFileStore(supportDirectory: tempDir.path);
      expect(await reopened.read(), isTrue);

      expect(await reopened.write(false), isFalse);
      expect(await reopened.read(), isFalse);
    });

    test('treats corrupt or wrong-shaped files as missing', () async {
      final store = ContinuationPreferenceFileStore(supportDirectory: tempDir.path);
      final file = store.file;

      file.writeAsStringSync('not json{');
      expect(await store.read(), isNull);

      file.writeAsStringSync(jsonEncode(<Object?>['array']));
      expect(await store.read(), isNull);

      file.writeAsStringSync(jsonEncode(<String, Object?>{'continueSimilar': 'yes'}));
      expect(await store.read(), isNull);

      file.writeAsStringSync(jsonEncode(<String, Object?>{'version': 1, 'continueSimilar': true}));
      expect(await store.read(), isTrue);
    });

    test('writes atomically without leaving a tmp sibling', () async {
      final store = ContinuationPreferenceFileStore(supportDirectory: tempDir.path);

      await store.write(true);

      expect(File('${store.file.path}.tmp').existsSync(), isFalse);
      expect(store.file.existsSync(), isTrue);
      final decoded = jsonDecode(store.file.readAsStringSync());
      expect(decoded, <String, Object?>{'version': 1, 'continueSimilar': true});
    });

    test('serializes concurrent writes in call order', () async {
      final store = ContinuationPreferenceFileStore(supportDirectory: tempDir.path);

      final results = await Future.wait([store.write(true), store.write(false), store.write(true)]);

      expect(results, <bool?>[true, false, true]);
      expect(await store.read(), isTrue);
    });

    test('failed write returns null and keeps the chain usable', () async {
      final blocker = File('${tempDir.path}${Platform.pathSeparator}blocker');
      blocker.writeAsStringSync('x');
      final brokenStore = ContinuationPreferenceFileStore(supportDirectory: blocker.path);

      expect(await brokenStore.write(true), isNull);
      expect(await brokenStore.write(false), isNull);
      expect(await brokenStore.read(), isNull);
    });

    test('notifier persists through the store across restarts', () async {
      final store = ContinuationPreferenceFileStore(supportDirectory: tempDir.path);

      final first = ContinuationPreference(
        capabilityPresent: true,
        read: store.read,
        write: store.write,
        defaultEnabled: false,
      );
      await first.load();
      expect(first.enabled, isFalse);
      await first.setEnabled(true);
      expect(first.saveFailed, isFalse);
      first.dispose();

      final second = ContinuationPreference(
        capabilityPresent: true,
        read: store.read,
        write: store.write,
        defaultEnabled: false,
      );
      addTearDown(second.dispose);
      await second.load();

      expect(second.enabled, isTrue);
      expect(second.persisted, isTrue);
    });
  });

  group('SettingsPage continuation switch', () {
    Widget settingsApp({
      ContinuationPreference? continuation,
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
      bool useScope = false,
    }) {
      final controller = AppSettingsController(
        initial: AppSettings(theme: AppThemeMode.system, language: AppLanguageMode.system),
      );
      final page = SettingsPage(
        scroll: ScrollController(),
        header: 0,
        controller: controller,
        continuationPreference: useScope ? null : continuation,
      );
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
          body: useScope && continuation != null
              ? ContinuationPreferenceScope(preference: continuation, child: page)
              : page,
        ),
      );
    }

    Switch switchWidget(WidgetTester tester) =>
        tester.widget<Switch>(find.byKey(const ValueKey('settings-continuation-similar-switch')));

    testWidgets('hides the Playback section when no preference is injected', (tester) async {
      await tester.pumpWidget(settingsApp());
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('settings-continuation-similar')), findsNothing);
      expect(find.text('Playback'), findsNothing);
      expect(find.byKey(const ValueKey('settings-theme-zinc')), findsOneWidget);
    });

    testWidgets('hides the switch when the capability is absent', (tester) async {
      final preference = ContinuationPreference(capabilityPresent: false, initial: true);
      addTearDown(preference.dispose);

      await tester.pumpWidget(settingsApp(continuation: preference));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('settings-continuation-similar')), findsNothing);
      expect(find.text('Playback'), findsNothing);
      expect(find.byKey(const ValueKey('settings-theme-zinc')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-sources-plugins')), findsOneWidget);
    });

    testWidgets('shows the English switch when the capability is present', (tester) async {
      final preference = ContinuationPreference(capabilityPresent: true, initial: false);
      addTearDown(preference.dispose);

      await tester.pumpWidget(settingsApp(continuation: preference));
      await tester.pumpAndSettle();

      expect(find.text('Playback'), findsOneWidget);
      expect(find.text('Continue with similar tracks'), findsOneWidget);
      expect(find.text('When the queue ends, automatically add similar tracks'), findsOneWidget);
      expect(switchWidget(tester).value, isFalse);
      expect(switchWidget(tester).onChanged, isNotNull);
    });

    testWidgets('renders French strings', (tester) async {
      final preference = ContinuationPreference(capabilityPresent: true, initial: true);
      addTearDown(preference.dispose);

      await tester.pumpWidget(settingsApp(continuation: preference, locale: const Locale('fr')));
      await tester.pumpAndSettle();

      expect(find.text('Lecture'), findsOneWidget);
      expect(find.text('Continuer avec des titres similaires'), findsOneWidget);
      expect(
        find.text('À la fin de la file, ajouter automatiquement des titres similaires'),
        findsOneWidget,
      );
      expect(switchWidget(tester).value, isTrue);
    });

    testWidgets('toggling the switch persists through the writer', (tester) async {
      final writes = <bool>[];
      final preference = ContinuationPreference(
        capabilityPresent: true,
        initial: false,
        write: (value) async {
          writes.add(value);
          return value;
        },
      );
      addTearDown(preference.dispose);

      await tester.pumpWidget(settingsApp(continuation: preference));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('settings-continuation-similar-switch')));
      await tester.pumpAndSettle();

      expect(writes, <bool>[true]);
      expect(preference.enabled, isTrue);
      expect(switchWidget(tester).value, isTrue);

      await tester.tap(find.byKey(const ValueKey('settings-continuation-similar-switch')));
      await tester.pumpAndSettle();

      expect(writes, <bool>[true, false]);
      expect(preference.enabled, isFalse);
      expect(switchWidget(tester).value, isFalse);
    });

    testWidgets('switch stays disabled until the preference hydrates', (tester) async {
      final readCompleter = Completer<bool?>();
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () => readCompleter.future,
        defaultEnabled: false,
      );
      addTearDown(preference.dispose);

      await tester.pumpWidget(settingsApp(continuation: preference));
      await tester.pumpAndSettle();

      expect(switchWidget(tester).onChanged, isNull);

      readCompleter.complete(true);
      await preference.load();
      await tester.pumpAndSettle();

      expect(switchWidget(tester).value, isTrue);
      expect(switchWidget(tester).onChanged, isNotNull);
    });

    testWidgets('save failure rolls the switch back with an inline message', (tester) async {
      final preference = ContinuationPreference(
        capabilityPresent: true,
        initial: false,
        write: (_) async => null,
      );
      addTearDown(preference.dispose);

      await tester.pumpWidget(settingsApp(continuation: preference));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('settings-continuation-similar-switch')));
      await tester.pumpAndSettle();

      expect(preference.enabled, isFalse);
      expect(preference.saveFailed, isTrue);
      expect(switchWidget(tester).value, isFalse);
      expect(find.text('Could not save setting.'), findsOneWidget);
    });

    testWidgets('load failure shows a retry that recovers', (tester) async {
      var attempts = 0;
      final preference = ContinuationPreference(
        capabilityPresent: true,
        read: () async {
          attempts++;
          if (attempts == 1) throw const FileSystemException('denied');
          return true;
        },
        defaultEnabled: false,
      );
      addTearDown(preference.dispose);

      await tester.pumpWidget(settingsApp(continuation: preference));
      await preference.load();
      await tester.pumpAndSettle();

      expect(find.text('Could not load settings.'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-continuation-retry')), findsOneWidget);
      expect(switchWidget(tester).onChanged, isNull);

      await tester.tap(find.byKey(const ValueKey('settings-continuation-retry')));
      await tester.pumpAndSettle();

      expect(find.text('Could not load settings.'), findsNothing);
      expect(switchWidget(tester).value, isTrue);
      expect(switchWidget(tester).onChanged, isNotNull);
    });

    testWidgets('reads the preference from ContinuationPreferenceScope', (tester) async {
      final preference = ContinuationPreference(capabilityPresent: true, initial: true);
      addTearDown(preference.dispose);

      await tester.pumpWidget(settingsApp(continuation: preference, useScope: true));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('settings-continuation-similar')), findsOneWidget);
      expect(switchWidget(tester).value, isTrue);
    });

    testWidgets('renders cleanly at 2.0x text scale on a narrow phone in both themes', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final (brightness, locale) in [
        (Brightness.light, const Locale('en')),
        (Brightness.dark, const Locale('fr')),
      ]) {
        final preference = ContinuationPreference(capabilityPresent: true, initial: true);
        addTearDown(preference.dispose);

        await tester.pumpWidget(
          KeyedSubtree(
            key: ValueKey((brightness, locale.languageCode)),
            child: settingsApp(
              continuation: preference,
              brightness: brightness,
              locale: locale,
              textScale: 2.0,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);

        final settingsScrollable = find.descendant(
          of: find.byType(SettingsPage),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('settings-continuation-similar')),
          200,
          scrollable: settingsScrollable,
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('settings-continuation-similar')), findsOneWidget);

        final targetSize = tester.getSize(
          find.byKey(const ValueKey('settings-continuation-similar-target')),
        );
        expect(targetSize.width, greaterThanOrEqualTo(48));
        expect(targetSize.height, greaterThanOrEqualTo(48));
      }
    });
  });
}
