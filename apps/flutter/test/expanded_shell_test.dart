import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart' show PlaybackShell;
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/plugins/plugins_controller.dart';
import 'package:vehicoule/search/search_models.dart';
import 'package:vehicoule/search/search_page.dart';
import 'package:vehicoule/settings/settings_controller.dart';
import 'package:vehicoule/shell/compact_shell.dart';
import 'package:vehicoule/shell/expanded_shell.dart';
import 'package:vehicoule/theme.dart';
import 'package:vehicoule/ui/press.dart';

class _FakeSearchBackend implements SearchBackend {
  @override
  Future<SearchResponse> searchUnified(
    String query,
    SearchUniverse universe,
    SearchKind kind,
    bool includeLyrics,
  ) async => SearchResponse(query: query);

  @override
  Future<SearchResponse> searchLocal(
    String query,
    SearchUniverse universe,
    SearchKind kind,
  ) async => SearchResponse(query: query);

  @override
  Future<void> cancelSearch() async {}

  @override
  Future<SaveSearchHitResult> saveSearchHit(SearchHitItem hit) async =>
      const SaveSearchHitResult(savedId: 'saved-1');
}

PluginCatalogState _makePluginState({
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

void main() {
  final tracks = List.generate(
    10,
    (i) => Track(id: 'id$i', title: 'Track $i', artist: 'Artist $i', liked: i == 2),
  );

  final actions = <String>[];

  Future<void> mount(
    WidgetTester tester, {
    Size viewport = const Size(1280, 800),
    double scale = 1,
    bool dark = false,
    bool french = false,
    int count = 10,
    Track? current,
    bool playing = false,
    AppSettingsController? settings,
    PluginsController? plugins,
    SearchBackend? searchBackend,
    int pendingPluginUpdates = 0,
    ValueListenable<Position?>? progress,
    VoidCallback? onToggle,
    VoidCallback? onLike,
    ValueChanged<PlaybackSeek>? onSeek,
    VoidCallback? onNext,
    VoidCallback? onPrevious,
    QueueSnapshot? queue,
    VoidCallback? Function(QueueEntry)? jumpToEntry,
    LyricsResult? lyrics,
    bool lyricsLoading = false,
    VoidCallback? onRequestLyrics,
  }) async {
    actions.clear();
    await tester.binding.setSurfaceSize(viewport);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: playerTheme(dark ? Brightness.dark : Brightness.light),
        locale: Locale(french ? 'fr' : 'en'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('fr')],
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: child!,
        ),
        home: ExpandedShell(
          tracks: tracks.take(count).toList(),
          current: current,
          playing: playing,
          play: (item) =>
              () => actions.add('play ${item.id}'),
          favorite: (item) =>
              () => actions.add('like ${item.id}'),
          settings: settings,
          pluginsController: plugins,
          searchBackend: searchBackend,
          pendingPluginUpdates: pendingPluginUpdates,
          progress: progress,
          onToggle: onToggle,
          onLike: onLike,
          onSeek: onSeek,
          onNext: onNext,
          onPrevious: onPrevious,
          queue: queue,
          jumpToEntry: jumpToEntry,
          lyrics: lyrics,
          lyricsLoading: lyricsLoading,
          onRequestLyrics: onRequestLyrics,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Finds the persistent bottom player bar by its transport control key.
  // ── Layout: compact rail vs full sidebar ──

  testWidgets('renders compact rail at 700×760 with zero overflow', (tester) async {
    await mount(tester, viewport: const Size(700, 760));
    expect(tester.takeException(), isNull);

    // Compact rail: icons visible.
    expect(find.byKey(const ValueKey('shell-world-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('shell-dest-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('shell-settings')), findsOneWidget);

    // Rail tiles are narrower than full sidebar tiles.
    final railTile = tester.getSize(find.byKey(const ValueKey('shell-world-0')));
    expect(railTile.width, lessThan(72));

    // Bottom player bar is visible (idle state with disabled transport).
    expect(find.byKey(const ValueKey('player-toggle')), findsOneWidget);
  });

  testWidgets('renders full sidebar at 1280×800 with zero overflow', (tester) async {
    await mount(tester, viewport: const Size(1280, 800));
    expect(tester.takeException(), isNull);

    // Full sidebar: labels visible.
    expect(find.text('Music'), findsOneWidget);
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('Books'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Explore'), findsOneWidget);
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('Downloads'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);

    // Sidebar tiles are wide enough for labels.
    final sidebarTile = tester.getSize(find.byKey(const ValueKey('shell-world-0')));
    expect(sidebarTile.width, greaterThan(200));
    expect(sidebarTile.width, lessThanOrEqualTo(240));
  });

  testWidgets('sidebar labels hidden in compact rail at 700px', (tester) async {
    await mount(tester, viewport: const Size(700, 760));
    // Labels should not be rendered in compact mode.
    expect(find.text('Music'), findsNothing);
    expect(find.text('Home'), findsNothing);
    // But icons are present in the sidebar tiles.
    expect(find.byKey(const ValueKey('shell-world-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('shell-dest-0')), findsOneWidget);
  });

  // ── Universe switching ──

  testWidgets('switching universes updates content and preserves state', (tester) async {
    await mount(tester, viewport: const Size(1280, 800));

    // Switch to Video universe.
    await tester.tap(find.byKey(const ValueKey('shell-world-1')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('No content yet'), findsOneWidget);

    // Switch to Books universe.
    await tester.tap(find.byKey(const ValueKey('shell-world-2')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('No content yet'), findsOneWidget);

    // Switch back to Music — Home content returns.
    await tester.tap(find.byKey(const ValueKey('shell-world-0')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('No content yet'), findsNothing);
  });

  testWidgets('switching destinations works across all tabs', (tester) async {
    await mount(tester, viewport: const Size(1280, 800));

    // Home → Explore.
    await tester.tap(find.byKey(const ValueKey('shell-dest-1')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Explore → Library.
    await tester.tap(find.byKey(const ValueKey('shell-dest-2')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Library → Downloads.
    await tester.tap(find.byKey(const ValueKey('shell-dest-3')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Downloads → Home.
    await tester.tap(find.byKey(const ValueKey('shell-dest-0')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('universe switch preserves destination tab', (tester) async {
    await mount(tester, viewport: const Size(1280, 800));

    // Go to Library on Music.
    await tester.tap(find.byKey(const ValueKey('shell-dest-2')));
    await tester.pumpAndSettle();

    // Switch to Video — should land on Video Library.
    await tester.tap(find.byKey(const ValueKey('shell-world-1')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Video Library shows the downloads entry.
    expect(find.byKey(const ValueKey('video-library-open-downloads')), findsOneWidget);

    // Switch back to Music — should return to Music Library.
    await tester.tap(find.byKey(const ValueKey('shell-world-0')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // ── Settings & Sources & Plugins ──

  testWidgets('settings opens from sidebar and shows settings page', (tester) async {
    final settings = AppSettingsController();
    addTearDown(settings.dispose);
    await mount(tester, viewport: const Size(1280, 800), settings: settings);

    await tester.tap(find.byKey(const ValueKey('shell-settings')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Settings page is shown.
    expect(find.byKey(const ValueKey('settings-theme-system')), findsOneWidget);
  });

  testWidgets('settings → sources & plugins navigation works', (tester) async {
    final settings = AppSettingsController();
    addTearDown(settings.dispose);
    final plugins = PluginsController(initial: _makePluginState());
    addTearDown(plugins.dispose);
    await mount(tester, viewport: const Size(1280, 800), settings: settings, plugins: plugins);

    // Open Settings.
    await tester.tap(find.byKey(const ValueKey('shell-settings')));
    await tester.pumpAndSettle();

    // Tap Sources & Plugins row.
    await tester.tap(find.byKey(const ValueKey('settings-sources-plugins')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Sources & Plugins page is shown.
    expect(find.text('Sources & Plugins'), findsOneWidget);
  });

  testWidgets('settings badge dot reflects pendingPluginUpdates parameter', (tester) async {
    final settings = AppSettingsController();
    addTearDown(settings.dispose);

    // No badge when pendingPluginUpdates = 0.
    await mount(
      tester,
      viewport: const Size(1280, 800),
      settings: settings,
      pendingPluginUpdates: 0,
    );
    expect(find.byKey(const ValueKey('shell-settings-badge')), findsNothing);

    // Badge appears when pendingPluginUpdates > 0.
    await mount(
      tester,
      viewport: const Size(1280, 800),
      settings: settings,
      pendingPluginUpdates: 3,
    );
    expect(find.byKey(const ValueKey('shell-settings-badge')), findsOneWidget);
    expect(find.text('Settings (3)'), findsOneWidget);
  });

  testWidgets('settings badge dot reflects PluginsController.pendingUpdateCount', (tester) async {
    final settings = AppSettingsController();
    addTearDown(settings.dispose);
    final plugins = PluginsController(
      initial: _makePluginState(
        plugins: [_makePlugin(id: 'p1', updateAvailableVersion: '2.0.0')],
        pendingUpdateCount: 2,
      ),
    );
    addTearDown(plugins.dispose);

    await mount(tester, viewport: const Size(1280, 800), settings: settings, plugins: plugins);

    expect(find.byKey(const ValueKey('shell-settings-badge')), findsOneWidget);
    expect(find.text('Settings (2)'), findsOneWidget);
  });

  testWidgets('no badge when plugins controller has zero pending updates', (tester) async {
    final settings = AppSettingsController();
    addTearDown(settings.dispose);
    final plugins = PluginsController(initial: _makePluginState(pendingUpdateCount: 0));
    addTearDown(plugins.dispose);

    await mount(tester, viewport: const Size(1280, 800), settings: settings, plugins: plugins);

    expect(find.byKey(const ValueKey('shell-settings-badge')), findsNothing);
  });

  // ── Player bar ──

  testWidgets('player bar shows idle state when no track is selected', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), current: null);

    expect(find.text('No track selected'), findsOneWidget);
    // Transport buttons are present.
    expect(find.byKey(const ValueKey('player-toggle')), findsOneWidget);
  });

  testWidgets('player bar reflects current track metadata', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), current: tracks[3], playing: true);

    // Title appears in both MusicHome banner and player bar.
    expect(find.text('Track 3'), findsWidgets);
    expect(find.text('Artist 3'), findsWidgets);
    // Playing state shows pause icon in the player bar.
    expect(find.byKey(const ValueKey('player-toggle')), findsOneWidget);
    final toggle = tester.widget<ExpressiveIconButton>(find.byKey(const ValueKey('player-toggle')));
    expect(toggle.tooltip, 'Pause');
  });

  testWidgets('player bar calls play/pause callback', (tester) async {
    var toggled = 0;
    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      playing: false,
      onToggle: () => toggled++,
    );

    await tester.tap(find.byKey(const ValueKey('player-toggle')));
    await tester.pumpAndSettle();
    expect(toggled, 1);
  });

  testWidgets('player bar calls like callback', (tester) async {
    var liked = 0;
    await mount(tester, viewport: const Size(1280, 800), current: tracks[0], onLike: () => liked++);

    await tester.tap(find.byKey(const ValueKey('player-like')));
    await tester.pumpAndSettle();
    expect(liked, 1);
  });

  testWidgets('player bar calls next/previous callbacks', (tester) async {
    var next = 0, previous = 0;
    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      onNext: () => next++,
      onPrevious: () => previous++,
    );

    await tester.tap(find.byKey(const ValueKey('player-next')));
    await tester.pumpAndSettle();
    expect(next, 1);

    await tester.tap(find.byKey(const ValueKey('player-previous')));
    await tester.pumpAndSettle();
    expect(previous, 1);
  });

  testWidgets('player bar shows seek slider when progress is provided', (tester) async {
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 30000, durationMs: 180000, advancing: true),
    );
    addTearDown(progress.dispose);

    await mount(tester, viewport: const Size(1280, 800), current: tracks[0], progress: progress);

    expect(find.byKey(const ValueKey('player-seek')), findsOneWidget);
  });

  testWidgets('liked track shows filled heart tooltip in player bar', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), current: tracks[2] /* liked */);

    final like = tester.widget<ExpressiveIconButton>(find.byKey(const ValueKey('player-like')));
    expect(like.tooltip, 'Remove from favorites');
  });

  testWidgets('unliked track shows outline heart tooltip in player bar', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), current: tracks[0]);

    final like = tester.widget<ExpressiveIconButton>(find.byKey(const ValueKey('player-like')));
    expect(like.tooltip, 'Add to favorites');
  });

  // ── Side pane (Queue / Lyrics) at >= 1080dp ──

  testWidgets('queue toggle opens right-hand queue pane at 1280×800', (tester) async {
    final queue = QueueSnapshot(
      entries: [
        QueueEntry(entryId: 1, track: tracks[0]),
        QueueEntry(entryId: 2, track: tracks[1]),
        QueueEntry(entryId: 3, track: tracks[2]),
      ],
      currentIndex: 0,
      version: 1,
    );

    await mount(tester, viewport: const Size(1280, 800), current: tracks[0], queue: queue);

    // Queue toggle is visible at >= 1080dp.
    expect(find.byKey(const ValueKey('player-queue-toggle')), findsOneWidget);

    // Open queue pane.
    await tester.tap(find.byKey(const ValueKey('player-queue-toggle')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Queue pane is shown with upcoming tracks.
    expect(find.byKey(const ValueKey('queue-pane-list')), findsOneWidget);
    expect(find.text('Up next'), findsOneWidget);

    // Close queue pane.
    await tester.tap(find.byKey(const ValueKey('queue-pane-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queue-pane-list')), findsNothing);
  });

  testWidgets('lyrics toggle opens right-hand lyrics pane at 1280×800', (tester) async {
    var lyricsRequested = 0;
    final lyrics = LyricsResult(status: LyricsStatus.text, plain: 'Line one\nLine two\nLine three');

    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      lyrics: lyrics,
      onRequestLyrics: () => lyricsRequested++,
    );

    // Lyrics toggle is visible.
    expect(find.byKey(const ValueKey('player-lyrics-toggle')), findsOneWidget);

    // Open lyrics pane.
    await tester.tap(find.byKey(const ValueKey('player-lyrics-toggle')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(lyricsRequested, 1);

    // Lyrics pane is shown.
    expect(find.byKey(const ValueKey('lyrics-pane-list')), findsOneWidget);
    expect(find.text('Line one'), findsOneWidget);

    // Close lyrics pane.
    await tester.tap(find.byKey(const ValueKey('lyrics-pane-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lyrics-pane-list')), findsNothing);
  });

  testWidgets('side pane toggles hidden below 1080dp', (tester) async {
    final queue = QueueSnapshot(
      entries: [QueueEntry(entryId: 1, track: tracks[0])],
      currentIndex: 0,
      version: 1,
    );

    await mount(tester, viewport: const Size(900, 800), current: tracks[0], queue: queue);

    expect(find.byKey(const ValueKey('player-queue-toggle')), findsNothing);
    expect(find.byKey(const ValueKey('player-lyrics-toggle')), findsNothing);
  });

  testWidgets('lyrics pane shows loading state', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), current: tracks[0], lyricsLoading: true);

    await tester.tap(find.byKey(const ValueKey('player-lyrics-toggle')));
    // Use pump instead of pumpAndSettle — CircularProgressIndicator animates forever.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Loading lyrics…'), findsOneWidget);
  });

  testWidgets('lyrics pane shows unavailable state', (tester) async {
    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      lyrics: LyricsResult(status: LyricsStatus.unavailable),
    );

    await tester.tap(find.byKey(const ValueKey('player-lyrics-toggle')));
    await tester.pumpAndSettle();

    expect(find.text('No lyrics available'), findsOneWidget);
  });

  testWidgets('lyrics pane shows instrumental state', (tester) async {
    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      lyrics: LyricsResult(status: LyricsStatus.instrumental),
    );

    await tester.tap(find.byKey(const ValueKey('player-lyrics-toggle')));
    await tester.pumpAndSettle();

    expect(find.text('Instrumental'), findsOneWidget);
  });

  testWidgets('queue and lyrics panes are mutually exclusive', (tester) async {
    final queue = QueueSnapshot(
      entries: [QueueEntry(entryId: 1, track: tracks[0])],
      currentIndex: 0,
      version: 1,
    );

    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      queue: queue,
      lyrics: LyricsResult(status: LyricsStatus.text, plain: 'Hello'),
    );

    // Open queue.
    await tester.tap(find.byKey(const ValueKey('player-queue-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queue-pane-list')), findsOneWidget);

    // Switch to lyrics — queue closes.
    await tester.tap(find.byKey(const ValueKey('player-lyrics-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queue-pane-list')), findsNothing);
    expect(find.byKey(const ValueKey('lyrics-pane-list')), findsOneWidget);
  });

  // ── Localization ──

  testWidgets('French localization renders sidebar labels in French', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), french: true);

    expect(find.text('Musique'), findsOneWidget);
    expect(find.text('Vidéo'), findsOneWidget);
    expect(find.text('Livres'), findsOneWidget);
    expect(find.text('Accueil'), findsOneWidget);
    expect(find.text('Explorer'), findsOneWidget);
    expect(find.text('Bibliothèque'), findsOneWidget);
    expect(find.text('Téléchargements'), findsOneWidget);
    expect(find.text('Réglages'), findsOneWidget);
  });

  testWidgets('French localization renders player bar idle in French', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), french: true, current: null);

    expect(find.text('Aucune piste sélectionnée'), findsOneWidget);
  });

  testWidgets('French lyrics pane shows French strings', (tester) async {
    await mount(
      tester,
      viewport: const Size(1280, 800),
      french: true,
      current: tracks[0],
      lyrics: LyricsResult(status: LyricsStatus.unavailable),
    );

    await tester.tap(find.byKey(const ValueKey('player-lyrics-toggle')));
    await tester.pumpAndSettle();

    expect(find.text('Paroles'), findsOneWidget);
    expect(find.text('Aucune parole disponible'), findsOneWidget);
  });

  // ── Themes ──

  testWidgets('Graphite dark theme renders without overflow', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), dark: true, current: tracks[0]);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('player-toggle')), findsOneWidget);
  });

  testWidgets('Zinc light theme renders without overflow', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), dark: false, current: tracks[0]);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('player-toggle')), findsOneWidget);
  });

  // ── Text scale ──

  testWidgets('2.0× text scale renders without overflow at 1280×800', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), scale: 2.0, current: tracks[0]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2.0× text scale renders without overflow at 700×760', (tester) async {
    await mount(tester, viewport: const Size(700, 760), scale: 2.0, current: tracks[0]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2.0× text scale with French renders without overflow', (tester) async {
    await mount(
      tester,
      viewport: const Size(1280, 800),
      scale: 2.0,
      french: true,
      current: tracks[0],
    );
    expect(tester.takeException(), isNull);
  });

  // ── Touch targets ──

  testWidgets('all sidebar tiles have >= 48dp touch targets', (tester) async {
    await mount(tester, viewport: const Size(1280, 800));

    for (final key in [
      const ValueKey('shell-world-0'),
      const ValueKey('shell-world-1'),
      const ValueKey('shell-world-2'),
      const ValueKey('shell-dest-0'),
      const ValueKey('shell-dest-1'),
      const ValueKey('shell-dest-2'),
      const ValueKey('shell-dest-3'),
      const ValueKey('shell-settings'),
    ]) {
      final size = tester.getSize(find.byKey(key));
      expect(size.height, greaterThanOrEqualTo(48), reason: '$key height');
    }
  });

  testWidgets('all player bar controls have >= 48dp touch targets', (tester) async {
    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      queue: QueueSnapshot(
        entries: [QueueEntry(entryId: 1, track: tracks[0])],
        currentIndex: 0,
        version: 1,
      ),
      onToggle: () {},
      onLike: () {},
      onNext: () {},
      onPrevious: () {},
    );

    for (final key in [
      const ValueKey('player-like'),
      const ValueKey('player-previous'),
      const ValueKey('player-toggle'),
      const ValueKey('player-next'),
      const ValueKey('player-queue-toggle'),
      const ValueKey('player-lyrics-toggle'),
    ]) {
      final size = tester.getSize(find.byKey(key));
      expect(size.width, greaterThanOrEqualTo(48), reason: '$key width');
      expect(size.height, greaterThanOrEqualTo(48), reason: '$key height');
    }
  });

  // ── BackdropFilter check ──

  testWidgets('zero BackdropFilter widgets in the tree', (tester) async {
    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      queue: QueueSnapshot(
        entries: [QueueEntry(entryId: 1, track: tracks[0])],
        currentIndex: 0,
        version: 1,
      ),
      lyrics: LyricsResult(status: LyricsStatus.text, plain: 'Hello'),
    );

    expect(find.byType(BackdropFilter), findsNothing);

    // Open queue pane — still clean.
    await tester.tap(find.byKey(const ValueKey('player-queue-toggle')));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);

    // Switch to lyrics pane — still clean.
    await tester.tap(find.byKey(const ValueKey('player-lyrics-toggle')));
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
  });

  // ── State preservation across destination switches ──

  testWidgets('navigating away and back preserves visited destinations', (tester) async {
    await mount(tester, viewport: const Size(1280, 800));

    // Visit Explore.
    await tester.tap(find.byKey(const ValueKey('shell-dest-1')));
    await tester.pumpAndSettle();

    // Visit Library.
    await tester.tap(find.byKey(const ValueKey('shell-dest-2')));
    await tester.pumpAndSettle();

    // Go back Home.
    await tester.tap(find.byKey(const ValueKey('shell-dest-0')));
    await tester.pumpAndSettle();

    // Navigate to Explore again — should still work (state preserved).
    await tester.tap(find.byKey(const ValueKey('shell-dest-1')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Navigate to Library again.
    await tester.tap(find.byKey(const ValueKey('shell-dest-2')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // ── PopScope / Back behavior ──

  testWidgets('back button closes side pane first', (tester) async {
    final queue = QueueSnapshot(
      entries: [QueueEntry(entryId: 1, track: tracks[0])],
      currentIndex: 0,
      version: 1,
    );

    await mount(tester, viewport: const Size(1280, 800), current: tracks[0], queue: queue);

    // Open queue pane.
    await tester.tap(find.byKey(const ValueKey('player-queue-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queue-pane-list')), findsOneWidget);

    // Back should close the pane.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queue-pane-list')), findsNothing);
  });

  testWidgets('back button exits settings', (tester) async {
    final settings = AppSettingsController();
    addTearDown(settings.dispose);
    await mount(tester, viewport: const Size(1280, 800), settings: settings);

    // Open settings.
    await tester.tap(find.byKey(const ValueKey('shell-settings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-theme-system')), findsOneWidget);

    // Back should exit settings.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-theme-system')), findsNothing);
  });

  testWidgets('seek bar reacts to live progress updates and dispatches PlaybackSeek', (
    tester,
  ) async {
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 30000, durationMs: 120000, advancing: false),
    );
    addTearDown(progress.dispose);
    PlaybackSeek? sought;

    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      playing: false,
      progress: progress,
      onSeek: (seek) => sought = seek,
    );

    Slider slider() => tester.widget<Slider>(find.byKey(const ValueKey('player-seek')));
    expect(slider().value, closeTo(0.25, 0.01));

    // Updating the notifier updates the slider without needing a parent rebuild.
    progress.value = Position(positionMs: 60000, durationMs: 120000, advancing: false);
    await tester.pump();
    expect(slider().value, closeTo(0.5, 0.01));

    // Dragging the slider dispatches PlaybackSeek on release.
    final rect = tester.getRect(find.byKey(const ValueKey('player-seek')));
    await tester.dragFrom(rect.center, Offset(rect.width * 0.25, 0));
    await tester.pumpAndSettle();
    expect(sought, isNotNull);
    expect(sought!.positionMs, greaterThan(60000));
    expect(sought!.positionMs, lessThanOrEqualTo(120000));
  });

  testWidgets('sidebar search button opens SearchPage and back closes it', (tester) async {
    await mount(tester, viewport: const Size(1280, 800), searchBackend: _FakeSearchBackend());

    expect(find.byKey(const ValueKey('shell-search')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shell-search')));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsNothing);
  });

  testWidgets('queue side pane invokes jumpToEntry on upcoming track tap', (tester) async {
    final queue = QueueSnapshot(
      entries: [
        QueueEntry(entryId: 10, track: tracks[0]),
        QueueEntry(entryId: 20, track: tracks[1]),
      ],
      currentIndex: 0,
      version: 1,
    );
    int? jumpedEntryId;

    await mount(
      tester,
      viewport: const Size(1280, 800),
      current: tracks[0],
      queue: queue,
      jumpToEntry: (entry) =>
          () => jumpedEntryId = entry.entryId,
    );

    await tester.tap(find.byKey(const ValueKey('player-queue-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('queue-pane-list')),
        matching: find.text('Track 1'),
      ),
    );
    await tester.pumpAndSettle();
    expect(jumpedEntryId, 20);
  });

  testWidgets('PlaybackShell switches responsively between ExpandedShell and PlayerSheet', (
    tester,
  ) async {
    final events = StreamController<PlaybackEvent>.broadcast();
    addTearDown(events.close);

    Widget app() => MaterialApp(
      theme: playerTheme(Brightness.dark),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('fr')],
      home: PlaybackShell(events: events.stream, send: (_) async => null),
    );

    // Desktop-class viewport (>= 1080x480) -> ExpandedShell.
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.byType(ExpandedShell), findsOneWidget);
    expect(find.byType(PlayerSheet), findsNothing);

    // Mid-size Android tablet (900x760) stays on PlayerSheet + CompactShell.
    await tester.binding.setSurfaceSize(const Size(900, 760));
    await tester.pumpAndSettle();
    expect(find.byType(PlayerSheet), findsOneWidget);
    expect(find.byType(CompactShell), findsOneWidget);
    expect(find.byType(ExpandedShell), findsNothing);

    // Compact portrait phone -> PlayerSheet + CompactShell.
    await tester.binding.setSurfaceSize(const Size(412, 890));
    await tester.pumpAndSettle();
    expect(find.byType(PlayerSheet), findsOneWidget);
    expect(find.byType(CompactShell), findsOneWidget);
    expect(find.byType(ExpandedShell), findsNothing);

    // Landscape phone (800x360) stays on PlayerSheet.
    await tester.binding.setSurfaceSize(const Size(800, 360));
    await tester.pumpAndSettle();
    expect(find.byType(PlayerSheet), findsOneWidget);
    expect(find.byType(ExpandedShell), findsNothing);
  });

  testWidgets('PlaybackShell uses ExpandedShell on desktop platforms down to 600x480', (
    tester,
  ) async {
    final events = StreamController<PlaybackEvent>.broadcast();
    addTearDown(events.close);

    Widget app() => MaterialApp(
      theme: playerTheme(Brightness.dark),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('fr')],
      home: PlaybackShell(events: events.stream, send: (_) async => null),
    );

    await tester.binding.setSurfaceSize(const Size(700, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.byType(ExpandedShell), findsOneWidget);
    expect(find.byKey(const ValueKey('shell-world-0')), findsOneWidget);
    expect(find.text('Music'), findsNothing);
    expect(find.byType(PlayerSheet), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
