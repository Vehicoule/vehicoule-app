import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/settings/settings_controller.dart';
import 'package:vehicoule/settings/settings_page.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/theme.dart';

void main() {
  group('AppSettingsController', () {
    test('defaults to system theme and system language', () {
      final controller = AppSettingsController();
      addTearDown(controller.dispose);

      expect(controller.theme, AppThemeMode.system);
      expect(controller.language, AppLanguageMode.system);
      expect(controller.themeMode, ThemeMode.system);
      expect(controller.locale, isNull);
      expect(controller.loading, isFalse);
      expect(controller.saving, isFalse);
      expect(controller.loadProblem, isNull);
      expect(controller.saveProblem, isNull);
    });

    test('load hydrates persisted values and maps themeMode and locale', () async {
      final controller = AppSettingsController(
        read: () async => AppSettingsResult(
          settings: AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
        ),
      );
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.theme, AppThemeMode.graphite);
      expect(controller.language, AppLanguageMode.fr);
      expect(controller.themeMode, ThemeMode.dark);
      expect(controller.locale, const Locale('fr'));
      expect(controller.loading, isFalse);
      expect(controller.loadProblem, isNull);
    });

    test(
      'blocks edits until initial load hydrates so persisted values are never clobbered',
      () async {
        final readCompleter = Completer<AppSettingsResult?>();
        final writes = <AppSettings>[];
        final controller = AppSettingsController(
          read: () => readCompleter.future,
          write: (settings) async {
            writes.add(settings);
            return AppSettingsResult(settings: settings);
          },
        );
        addTearDown(controller.dispose);

        expect(controller.hydrated, isFalse);
        expect(controller.canEdit, isFalse);

        final loadFuture = controller.load();
        expect(controller.loading, isTrue);

        // An edit before hydration completes must be ignored so language=fr is not overwritten.
        await controller.setTheme(AppThemeMode.zinc);
        expect(writes, isEmpty);
        expect(controller.theme, AppThemeMode.system);
        expect(controller.loading, isTrue);

        readCompleter.complete(
          AppSettingsResult(
            settings: AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
          ),
        );
        await loadFuture;

        expect(controller.hydrated, isTrue);
        expect(controller.canEdit, isTrue);
        expect(controller.theme, AppThemeMode.graphite);
        expect(controller.language, AppLanguageMode.fr);

        // Once hydrated, edits preserve the other persisted dimension.
        await controller.setTheme(AppThemeMode.zinc);
        expect(writes.length, 1);
        expect(writes.single.theme, AppThemeMode.zinc);
        expect(writes.single.language, AppLanguageMode.fr);
      },
    );

    test('stale refresh load reply cannot overwrite a newer hydrated user edit', () async {
      var readCount = 0;
      final secondRead = Completer<AppSettingsResult?>();
      final writes = <AppSettings>[];
      final controller = AppSettingsController(
        read: () {
          readCount++;
          if (readCount == 1) {
            return Future.value(
              AppSettingsResult(
                settings: AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
              ),
            );
          }
          return secondRead.future;
        },
        write: (settings) async {
          writes.add(settings);
          return AppSettingsResult(settings: settings);
        },
      );
      addTearDown(controller.dispose);

      await controller.load();
      expect(controller.hydrated, isTrue);

      final refreshFuture = controller.load();
      expect(controller.loading, isTrue);

      await controller.setTheme(AppThemeMode.zinc);
      expect(controller.theme, AppThemeMode.zinc);
      expect(controller.language, AppLanguageMode.fr);
      expect(controller.loading, isFalse);

      secondRead.complete(
        AppSettingsResult(
          settings: AppSettings(theme: AppThemeMode.system, language: AppLanguageMode.en),
        ),
      );
      await refreshFuture;

      expect(controller.theme, AppThemeMode.zinc);
      expect(controller.language, AppLanguageMode.fr);
      expect(writes.length, 1);
      expect(writes.single.theme, AppThemeMode.zinc);
      expect(writes.single.language, AppLanguageMode.fr);
    });

    test('load awaits an in-flight write drain instead of silently no-oping', () async {
      final writeCompleter = Completer<AppSettingsResult?>();
      var reads = 0;
      final controller = AppSettingsController(
        initial: AppSettings(theme: AppThemeMode.system, language: AppLanguageMode.system),
        read: () async {
          reads++;
          return AppSettingsResult(
            settings: AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
          );
        },
        write: (_) => writeCompleter.future,
      );
      addTearDown(controller.dispose);

      final writeFuture = controller.setTheme(AppThemeMode.zinc);
      expect(controller.saving, isTrue);

      final loadFuture = controller.load();
      await Future<void>.delayed(Duration.zero);
      expect(reads, 0);

      writeCompleter.complete(
        AppSettingsResult(
          settings: AppSettings(theme: AppThemeMode.zinc, language: AppLanguageMode.system),
        ),
      );
      await Future.wait([writeFuture, loadFuture]);

      expect(reads, 1);
      expect(controller.theme, AppThemeMode.graphite);
      expect(controller.language, AppLanguageMode.fr);
    });

    test('concurrent load calls discard the older stale response', () async {
      final first = Completer<AppSettingsResult?>();
      final second = Completer<AppSettingsResult?>();
      var call = 0;
      final controller = AppSettingsController(read: () => (++call == 1 ? first : second).future);
      addTearDown(controller.dispose);

      final firstLoad = controller.load();
      final secondLoad = controller.load();

      second.complete(
        AppSettingsResult(
          settings: AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
        ),
      );
      await secondLoad;
      expect(controller.theme, AppThemeMode.graphite);
      expect(controller.language, AppLanguageMode.fr);

      first.complete(
        AppSettingsResult(
          settings: AppSettings(theme: AppThemeMode.zinc, language: AppLanguageMode.en),
        ),
      );
      await firstLoad;

      expect(controller.theme, AppThemeMode.graphite);
      expect(controller.language, AppLanguageMode.fr);
    });

    test(
      'failed initial load keeps edits blocked and cannot be dismissed until hydrated',
      () async {
        final controller = AppSettingsController(
          read: () async => AppSettingsResult(problem: PlaybackProblem.disconnected),
        );
        addTearDown(controller.dispose);

        await controller.load();
        expect(controller.hydrated, isFalse);
        expect(controller.canEdit, isFalse);
        expect(controller.loadProblem, PlaybackProblem.disconnected);

        controller.dismissError();
        expect(controller.loadProblem, PlaybackProblem.disconnected);

        await controller.setTheme(AppThemeMode.zinc);
        expect(controller.theme, AppThemeMode.system);
      },
    );

    test('serializes concurrent writes and rolls back to latest persisted value', () async {
      final firstWrite = Completer<AppSettingsResult?>();
      final secondWrite = Completer<AppSettingsResult?>();
      var activeWrites = 0;
      var maxConcurrentWrites = 0;
      final calls = <AppSettings>[];

      final controller = AppSettingsController(
        write: (settings) {
          calls.add(settings);
          activeWrites++;
          if (activeWrites > maxConcurrentWrites) maxConcurrentWrites = activeWrites;
          final future = calls.length == 1 ? firstWrite.future : secondWrite.future;
          return future.whenComplete(() => activeWrites--);
        },
      );
      addTearDown(controller.dispose);

      final first = controller.setTheme(AppThemeMode.zinc);
      expect(controller.theme, AppThemeMode.zinc);
      expect(controller.saving, isTrue);
      expect(calls.length, 1);

      // Edit again while the first write is still in flight.
      final second = controller.setTheme(AppThemeMode.graphite);
      expect(controller.theme, AppThemeMode.graphite);
      // Second write must wait for the first write to complete so IO cannot reorder.
      expect(calls.length, 1);

      firstWrite.complete(
        AppSettingsResult(
          settings: AppSettings(theme: AppThemeMode.zinc, language: AppLanguageMode.system),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(calls.length, 2);
      expect(calls[1].theme, AppThemeMode.graphite);

      // Second write fails: should roll back to zinc (last persisted), not system.
      secondWrite.complete(AppSettingsResult(problem: PlaybackProblem.failed));
      await Future.wait([first, second]);

      expect(maxConcurrentWrites, 1);
      expect(controller.saving, isFalse);
      expect(controller.theme, AppThemeMode.zinc);
      expect(controller.saveProblem, PlaybackProblem.failed);
    });

    test('maps PlatformException to disconnected and supports dismissError', () async {
      final controller = AppSettingsController(
        write: (_) => Future<AppSettingsResult?>.error(
          PlatformException(code: 'channel-error', message: 'disconnected'),
        ),
      );
      addTearDown(controller.dispose);

      await controller.setLanguage(AppLanguageMode.en);

      expect(controller.language, AppLanguageMode.system);
      expect(controller.saveProblem, PlaybackProblem.disconnected);

      controller.dismissError();
      expect(controller.saveProblem, isNull);
    });

    test('disposing during pending load or write does not throw', () async {
      final readCompleter = Completer<AppSettingsResult?>();
      final controller = AppSettingsController(read: () => readCompleter.future);
      var notifications = 0;
      controller.addListener(() => notifications++);

      final pending = controller.load();
      final countBeforeDispose = notifications;
      controller.dispose();

      readCompleter.complete(
        AppSettingsResult(
          settings: AppSettings(theme: AppThemeMode.zinc, language: AppLanguageMode.en),
        ),
      );
      await pending;
      expect(notifications, countBeforeDispose);

      final writeCompleter = Completer<AppSettingsResult?>();
      final writeController = AppSettingsController(write: (_) => writeCompleter.future);
      var writeNotifications = 0;
      writeController.addListener(() => writeNotifications++);

      final pendingWrite = writeController.setTheme(AppThemeMode.graphite);
      final countBeforeWriteDispose = writeNotifications;
      writeController.dispose();

      writeCompleter.complete(
        AppSettingsResult(
          settings: AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.system),
        ),
      );
      await pendingWrite;
      expect(writeNotifications, countBeforeWriteDispose);
    });
  });

  group('CompactShell Settings integration', () {
    Widget shellApp({
      AppSettingsController? settings,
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
          pendingPluginUpdates: pendingPluginUpdates,
          onOpenSources: onOpenSources,
        ),
      );
    }

    testWidgets('opens Settings from top bar, hides trailing utilities, and exits via Back', (
      tester,
    ) async {
      final controller = AppSettingsController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(shellApp(settings: controller));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();

      expect(find.text('Settings'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-theme-zinc')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-language-fr')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-sources-plugins')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-licenses')), findsOneWidget);
      // Trailing utilities capsule is hidden while Settings is open.
      expect(find.byKey(const ValueKey('shell-settings')), findsNothing);

      // Top-bar Back closes Settings.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-theme-zinc')), findsNothing);
      expect(find.byKey(const ValueKey('shell-settings')), findsOneWidget);

      // System back also closes Settings.
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-theme-zinc')), findsNothing);
    });

    testWidgets('tapping a bottom navigation tab closes Settings and navigates', (tester) async {
      final controller = AppSettingsController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(shellApp(settings: controller));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.library_books_outlined));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('settings-theme-zinc')), findsNothing);
      expect(find.byIcon(Icons.library_books_rounded), findsOneWidget);
    });

    testWidgets('shows plugin update badge and invokes sources callback', (tester) async {
      final controller = AppSettingsController();
      addTearDown(controller.dispose);
      var sourcesOpened = 0;

      await tester.pumpWidget(
        shellApp(
          settings: controller,
          pendingPluginUpdates: 2,
          onOpenSources: () => sourcesOpened++,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('shell-settings-badge')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();

      expect(find.text('2 updates need consent'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-sources-plugins')));
      await tester.pumpAndSettle();
      expect(sourcesOpened, 1);
    });

    testWidgets('shows load error with retry and save error with rollback', (tester) async {
      var readAttempts = 0;
      final controller = AppSettingsController(
        read: () async {
          readAttempts++;
          if (readAttempts == 1) {
            return AppSettingsResult(problem: PlaybackProblem.failed);
          }
          return AppSettingsResult(
            settings: AppSettings(theme: AppThemeMode.zinc, language: AppLanguageMode.en),
          );
        },
        write: (_) async => AppSettingsResult(problem: PlaybackProblem.failed),
      );
      addTearDown(controller.dispose);
      await controller.load();

      await tester.pumpWidget(shellApp(settings: controller));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('settings-error-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-error-retry')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-error-retry')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('settings-error-banner')), findsNothing);
      expect(controller.theme, AppThemeMode.zinc);

      // Failed save rolls back and shows banner without Retry.
      await tester.tap(find.byKey(const ValueKey('settings-theme-graphite')));
      await tester.pumpAndSettle();

      expect(controller.theme, AppThemeMode.zinc);
      expect(find.byKey(const ValueKey('settings-error-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-error-retry')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('settings-error-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-error-banner')), findsNothing);
    });

    testWidgets('opens Licenses page from About section', (tester) async {
      final controller = AppSettingsController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(shellApp(settings: controller));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();

      final settingsScrollable = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings-licenses')),
        200,
        scrollable: settingsScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-licenses')));
      await tester.pumpAndSettle();

      expect(find.byType(LicensePage), findsOneWidget);
    });

    testWidgets('renders cleanly at 2.0x text scale on narrow 360dp phone in Zinc and Graphite', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final (brightness, locale) in [
        (Brightness.light, const Locale('en')),
        (Brightness.dark, const Locale('fr')),
      ]) {
        final controller = AppSettingsController(
          read: () async => AppSettingsResult(problem: PlaybackProblem.disconnected),
        );
        addTearDown(controller.dispose);
        await controller.load();

        await tester.pumpWidget(
          KeyedSubtree(
            key: ValueKey((brightness, locale.languageCode)),
            child: shellApp(
              settings: controller,
              brightness: brightness,
              locale: locale,
              textScale: 2.0,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('shell-settings')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('settings-error-banner')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-error-dismiss')), findsNothing);

        // Verify Retry touch target remains >= 48 dp.
        final retrySize = tester.getSize(find.byKey(const ValueKey('settings-error-retry')));
        expect(retrySize.width, greaterThanOrEqualTo(48));
        expect(retrySize.height, greaterThanOrEqualTo(48));
      }

      // Also verify Dismiss touch target >= 48 dp on a save error at 2.0x scale.
      final saveErrorController = AppSettingsController(
        write: (_) async => AppSettingsResult(problem: PlaybackProblem.failed),
      );
      addTearDown(saveErrorController.dispose);
      await saveErrorController.setTheme(AppThemeMode.zinc);

      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('save-error-2x'),
          child: shellApp(settings: saveErrorController, textScale: 2.0),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final dismissSize = tester.getSize(find.byKey(const ValueKey('settings-error-dismiss')));
      expect(dismissSize.width, greaterThanOrEqualTo(48));
      expect(dismissSize.height, greaterThanOrEqualTo(48));
    });
  });

  group('VehicouleApp live theme and language switching', () {
    testWidgets('applies preloaded initialSettings on the first frame without flash', (
      tester,
    ) async {
      await tester.pumpWidget(
        VehicouleApp(
          initialSettings: AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
          settingsRead: () async => AppSettingsResult(
            settings: AppSettings(theme: AppThemeMode.graphite, language: AppLanguageMode.fr),
          ),
          home: CompactShell(
            tracks: const [],
            current: null,
            playing: false,
            play: (_) => null,
            favorite: (_) => null,
          ),
        ),
      );

      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
      expect(app.locale, const Locale('fr'));
      await tester.pumpAndSettle();
    });

    testWidgets('switches theme and EN/FR locale live without resetting home state', (
      tester,
    ) async {
      final saved = <AppSettings>[];
      final controller = AppSettingsController(
        write: (settings) async {
          saved.add(settings);
          return AppSettingsResult(settings: settings);
        },
      );
      addTearDown(controller.dispose);

      var homeInits = 0;
      await tester.pumpWidget(
        VehicouleApp(
          settingsController: controller,
          home: _StatefulHomeProbe(
            onInit: () => homeInits++,
            child: CompactShell(
              tracks: const [],
              current: null,
              playing: false,
              play: (_) => null,
              favorite: (_) => null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(homeInits, 1);

      await tester.tap(find.byKey(const ValueKey('shell-settings')));
      await tester.pumpAndSettle();

      // Switch to Graphite (dark).
      await tester.tap(find.byKey(const ValueKey('settings-theme-graphite')));
      await tester.pumpAndSettle();

      var app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
      expect(homeInits, 1);

      // Switch to French.
      await tester.tap(find.byKey(const ValueKey('settings-language-fr')));
      await tester.pumpAndSettle();

      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.locale, const Locale('fr'));
      expect(find.text('Réglages'), findsOneWidget);
      expect(find.text('Apparence'), findsOneWidget);
      expect(find.text('Langue'), findsOneWidget);
      expect(find.text('Sources & Plugins'), findsWidgets);
      expect(find.byTooltip('Retour'), findsOneWidget);
      expect(homeInits, 1);

      // Switch to Zinc (light) and English.
      await tester.tap(find.byKey(const ValueKey('settings-theme-zinc')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-language-en')));
      await tester.pumpAndSettle();

      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.light);
      expect(app.locale, const Locale('en'));
      expect(find.text('Settings'), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(homeInits, 1);
      expect(saved.length, 4);
      expect(saved.last.theme, AppThemeMode.zinc);
      expect(saved.last.language, AppLanguageMode.en);
    });
  });

  group('SettingsPage Sources & Plugins subtitle', () {
    Widget settingsApp({
      int pendingPluginUpdates = 0,
      int installedPluginCount = 0,
      int activePluginCount = 0,
      Locale locale = const Locale('en'),
    }) {
      final controller = AppSettingsController(
        initial: AppSettings(
          theme: AppThemeMode.system,
          language: locale.languageCode == 'fr' ? AppLanguageMode.fr : AppLanguageMode.en,
        ),
      );
      return MaterialApp(
        theme: playerTheme(Brightness.light),
        locale: locale,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        home: Scaffold(
          body: SettingsPage(
            scroll: ScrollController(),
            header: 0,
            controller: controller,
            pendingPluginUpdates: pendingPluginUpdates,
            installedPluginCount: installedPluginCount,
            activePluginCount: activePluginCount,
          ),
        ),
      );
    }

    testWidgets('shows default offline subtitle when no plugins are installed', (tester) async {
      await tester.pumpWidget(settingsApp());
      await tester.pumpAndSettle();
      expect(find.text('No plugins installed · Offline mode'), findsOneWidget);
    });

    testWidgets('shows active source count when plugins are active', (tester) async {
      await tester.pumpWidget(settingsApp(installedPluginCount: 1, activePluginCount: 1));
      await tester.pumpAndSettle();
      expect(find.text('1 active source'), findsOneWidget);

      await tester.pumpWidget(settingsApp(installedPluginCount: 3, activePluginCount: 2));
      await tester.pumpAndSettle();
      expect(find.text('2 active sources'), findsOneWidget);
    });

    testWidgets('shows installed-but-inactive count when plugins exist but none active', (
      tester,
    ) async {
      await tester.pumpWidget(settingsApp(installedPluginCount: 1));
      await tester.pumpAndSettle();
      expect(find.text('1 plugin installed · Inactive'), findsOneWidget);

      await tester.pumpWidget(settingsApp(installedPluginCount: 3));
      await tester.pumpAndSettle();
      expect(find.text('3 plugins installed · Inactive'), findsOneWidget);
    });

    testWidgets('pending updates take priority over active and installed counts', (tester) async {
      await tester.pumpWidget(
        settingsApp(pendingPluginUpdates: 2, installedPluginCount: 3, activePluginCount: 1),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 updates need consent'), findsOneWidget);
    });

    testWidgets('renders French subtitles for all states', (tester) async {
      await tester.pumpWidget(settingsApp(locale: const Locale('fr')));
      await tester.pumpAndSettle();
      expect(find.text('Aucun plugin installé · Mode hors ligne'), findsOneWidget);

      await tester.pumpWidget(
        settingsApp(locale: const Locale('fr'), installedPluginCount: 1, activePluginCount: 1),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 source active'), findsOneWidget);

      await tester.pumpWidget(
        settingsApp(locale: const Locale('fr'), installedPluginCount: 2, activePluginCount: 2),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 sources actives'), findsOneWidget);

      await tester.pumpWidget(settingsApp(locale: const Locale('fr'), installedPluginCount: 1));
      await tester.pumpAndSettle();
      expect(find.text('1 plugin installé · Inactif'), findsOneWidget);

      await tester.pumpWidget(settingsApp(locale: const Locale('fr'), installedPluginCount: 3));
      await tester.pumpAndSettle();
      expect(find.text('3 plugins installés · Inactifs'), findsOneWidget);
    });
  });
}

class _StatefulHomeProbe extends StatefulWidget {
  const _StatefulHomeProbe({required this.onInit, required this.child});

  final VoidCallback onInit;
  final Widget child;

  @override
  State<_StatefulHomeProbe> createState() => _StatefulHomeProbeState();
}

class _StatefulHomeProbeState extends State<_StatefulHomeProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
