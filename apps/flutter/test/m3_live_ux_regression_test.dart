import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/explore_hub.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/host_catalog_gateway.dart';
import 'package:vehicoule/explore/host_catalog_source.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/plugins/plugins_controller.dart';
import 'package:vehicoule/search/pigeon_search_backend.dart';

import 'player_test_support.dart';

final class _FakeCatalogApi extends CatalogApi {
  HostHomeSnapshot homeSnap = HostHomeSnapshot(
    version: 0,
    resumeItems: const [],
    shelves: const [],
  );
  Future<HostHomeSnapshot> Function()? refreshHandler;
  Future<HostExploreHomeResult> Function()? exploreHandler;
  Future<HostCatalogDetailResult> Function(
    String pluginId,
    String providerId,
    HostCatalogKind kind,
  )?
  detailHandler;
  HostIngestTrackResult Function(String pluginId, String providerId)? ingestHandler;

  int homeSnapshotCalls = 0;
  int refreshHomeCalls = 0;
  int catalogHomeCalls = 0;
  int catalogDetailCalls = 0;
  int ingestCalls = 0;

  @override
  Future<HostHomeSnapshot> homeSnapshot() async {
    homeSnapshotCalls++;
    return homeSnap;
  }

  @override
  Future<HostHomeSnapshot> refreshHome(String? locale) async {
    refreshHomeCalls++;
    if (refreshHandler != null) return refreshHandler!();
    return homeSnap;
  }

  @override
  Future<HostExploreHomeResult> catalogHome(String? locale) async {
    catalogHomeCalls++;
    if (exploreHandler != null) return exploreHandler!();
    return HostExploreHomeResult(shelves: const []);
  }

  @override
  Future<HostCatalogDetailResult> catalogDetail(
    String pluginId,
    String providerId,
    HostCatalogKind kind,
    String? locale,
  ) async {
    catalogDetailCalls++;
    if (detailHandler != null) return detailHandler!(pluginId, providerId, kind);
    return HostCatalogDetailResult(tracks: const [], problem: HostCatalogProblem.unavailable);
  }

  @override
  Future<HostIngestTrackResult> ingestCatalogTrack(String pluginId, String providerId) async {
    ingestCalls++;
    return ingestHandler?.call(pluginId, providerId) ??
        HostIngestTrackResult(problem: HostCatalogProblem.unavailable);
  }
}

final class _FakeSearchApi extends SearchApi {
  HostSearchResults unifiedResult = HostSearchResults(
    query: '',
    localHits: const [],
    remoteHits: const [],
    lyricMatches: const [],
    failedProviders: const [],
  );
  HostSaveHitResult Function(String pluginId, String providerId)? saveHandler;
  final List<(String, String)> saveCalls = [];

  @override
  Future<HostSearchResults> searchUnified(
    String query,
    HostSearchUniverse universe,
    HostSearchKind kind,
    bool includeLyrics,
  ) async => unifiedResult;

  @override
  Future<HostSearchResults> searchLocal(
    String query,
    HostSearchUniverse universe,
    HostSearchKind kind,
  ) async => unifiedResult;

  @override
  Future<HostSaveHitResult> saveSearchHit(String pluginId, String providerId) async {
    saveCalls.add((pluginId, providerId));
    return saveHandler?.call(pluginId, providerId) ??
        HostSaveHitResult(savedId: 'saved-$providerId');
  }

  @override
  Future<HostSearchProblem?> cancelSearch() async => null;
}

PluginInfo _ytmPlugin({bool active = true}) => PluginInfo(
  id: 'org.vehicoule.ytm',
  name: 'YouTube Music',
  version: '0.1.0',
  contractVersion: '1.1',
  universes: const ['music'],
  capabilities: const ['catalog', 'search', 'stream'],
  enabled: active,
  active: active,
);

void main() {
  group('Home auto-refresh & empty/loading/error UX', () {
    testWidgets(
      'clean install with no catalog plugin makes zero refresh calls and shows Manage sources',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);

        final events = StreamController<PlaybackEvent>();
        addTearDown(events.close);
        final catalogApi = _FakeCatalogApi();
        final plugins = PluginsController(
          initial: PluginCatalogState(
            firstRunComplete: true,
            defaultCatalogUrl: 'https://example.invalid/index.json',
            plugins: const [],
            pendingUpdateCount: 0,
          ),
        );
        addTearDown(plugins.dispose);

        await tester.pumpWidget(
          VehicouleApp(
            pluginsController: plugins,
            home: PlaybackShell(
              events: events.stream,
              send: (_) async => null,
              catalogApi: catalogApi,
            ),
          ),
        );
        events.add(Connection(ready: true));
        events.add(Player(selected: false, playing: false, seekable: false, choices: const []));
        await tester.pumpAndSettle();

        expect(catalogApi.homeSnapshotCalls, greaterThanOrEqualTo(1));
        expect(catalogApi.refreshHomeCalls, 0);
        expect(find.byKey(const ValueKey('home-empty-state')), findsOneWidget);
        final manageButton = find.byKey(const ValueKey('home-empty-manage-sources'));
        expect(manageButton, findsOneWidget);
        expect(tester.getSize(manageButton).height, greaterThanOrEqualTo(48));
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'active catalog plugin with empty offline snapshot auto-refreshes once with loading state',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 890));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);

        final events = StreamController<PlaybackEvent>();
        addTearDown(events.close);
        final refreshCompleter = Completer<HostHomeSnapshot>();
        final catalogApi = _FakeCatalogApi()..refreshHandler = () => refreshCompleter.future;
        final plugins = PluginsController(
          initial: PluginCatalogState(
            firstRunComplete: true,
            defaultCatalogUrl: 'https://example.invalid/index.json',
            plugins: [_ytmPlugin()],
            pendingUpdateCount: 0,
          ),
        );
        addTearDown(plugins.dispose);

        await tester.pumpWidget(
          VehicouleApp(
            pluginsController: plugins,
            home: PlaybackShell(
              events: events.stream,
              send: (_) async => null,
              catalogApi: catalogApi,
            ),
          ),
        );
        events.add(Connection(ready: true));
        events.add(Player(selected: false, playing: false, seekable: false, choices: const []));
        await tester.pump();
        await tester.pump();

        expect(catalogApi.refreshHomeCalls, 1);
        expect(find.byKey(const ValueKey('home-loading-state')), findsOneWidget);

        refreshCompleter.complete(
          HostHomeSnapshot(
            version: 1,
            resumeItems: const [],
            shelves: [
              HostHomeShelf(
                id: 'quick-picks',
                pluginId: 'org.vehicoule.ytm',
                providerName: 'YouTube Music',
                title: 'Quick picks',
                items: [
                  HostHomeShelfItem(
                    pluginId: 'org.vehicoule.ytm',
                    providerId: 'vid-1',
                    kind: HostCatalogKind.track,
                    title: 'Around the World',
                    subtitle: 'Daft Punk',
                    explicit: false,
                  ),
                ],
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(catalogApi.refreshHomeCalls, 1);
        expect(find.text('Quick picks'), findsOneWidget);
        expect(find.text('Around the World'), findsOneWidget);
        expect(find.textContaining('YouTube Music'), findsNothing);
        expect(find.byKey(const ValueKey('home-empty-state')), findsNothing);
      },
    );

    testWidgets(
      'activating a catalog plugin after launch triggers auto-refresh once; failure offers Retry',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);

        final events = StreamController<PlaybackEvent>();
        addTearDown(events.close);
        var attempt = 0;
        final catalogApi = _FakeCatalogApi()
          ..refreshHandler = () async {
            attempt++;
            if (attempt == 1) {
              return HostHomeSnapshot(
                version: 0,
                resumeItems: const [],
                shelves: const [],
                problem: HostCatalogProblem.offline,
              );
            }
            return HostHomeSnapshot(
              version: 2,
              resumeItems: const [],
              shelves: [
                HostHomeShelf(
                  id: 's1',
                  pluginId: 'org.vehicoule.ytm',
                  providerName: 'YouTube Music',
                  title: 'Fresh Picks',
                  items: [
                    HostHomeShelfItem(
                      pluginId: 'org.vehicoule.ytm',
                      providerId: 'vid-2',
                      kind: HostCatalogKind.track,
                      title: 'Digital Love',
                      subtitle: 'Daft Punk',
                      explicit: false,
                    ),
                  ],
                ),
              ],
            );
          };

        final plugins = PluginsController(
          initial: PluginCatalogState(
            firstRunComplete: true,
            defaultCatalogUrl: 'https://example.invalid/index.json',
            plugins: const [],
            pendingUpdateCount: 0,
          ),
          completeFirstRunCallback: (installAll) async => PluginStateResult(
            state: PluginCatalogState(
              firstRunComplete: true,
              defaultCatalogUrl: 'https://example.invalid/index.json',
              plugins: installAll ? [_ytmPlugin()] : const [],
              pendingUpdateCount: 0,
            ),
          ),
        );
        addTearDown(plugins.dispose);

        await tester.pumpWidget(
          VehicouleApp(
            pluginsController: plugins,
            home: Builder(
              builder: (context) => MediaQuery(
                data: const MediaQueryData(
                  size: Size(360, 640),
                  textScaler: TextScaler.linear(2.0),
                  devicePixelRatio: 3,
                ),
                child: Localizations.override(
                  context: context,
                  locale: const Locale('fr'),
                  child: PlaybackShell(
                    events: events.stream,
                    send: (_) async => null,
                    catalogApi: catalogApi,
                  ),
                ),
              ),
            ),
          ),
        );
        events.add(Connection(ready: true));
        events.add(Player(selected: false, playing: false, seekable: false, choices: const []));
        await tester.pumpAndSettle();

        expect(catalogApi.refreshHomeCalls, 0);

        // Simulate user installing & enabling YouTube Music.
        await plugins.completeFirstRun(true);
        await tester.pumpAndSettle();

        // Auto-refresh ran once and failed -> shows Retry button without looping.
        expect(catalogApi.refreshHomeCalls, 1);
        expect(find.byKey(const ValueKey('home-error-state')), findsOneWidget);
        final retryButton = find.byKey(const ValueKey('home-empty-refresh'));
        expect(retryButton, findsOneWidget);
        expect(tester.getSize(retryButton).height, greaterThanOrEqualTo(48));
        expect(tester.takeException(), isNull);

        await tester.tap(retryButton);
        await tester.pumpAndSettle();

        expect(catalogApi.refreshHomeCalls, 2);
        expect(find.text('Fresh Picks'), findsOneWidget);
        expect(find.text('Digital Love'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Explore loading state, item kinds, and remote collection detail', () {
    testWidgets(
      'Explore shows loading indicator while fetching (never flashes offline empty state) and loads real playlist tracks',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 890));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);

        final events = StreamController<PlaybackEvent>();
        addTearDown(events.close);
        final commands = <PlaybackCommand>[];
        final ingested = <(String, String)>[];
        final exploreCompleter = Completer<HostExploreHomeResult>();
        final detailCompleter = Completer<HostCatalogDetailResult>();

        final catalogApi = _FakeCatalogApi();
        catalogApi.homeSnap = HostHomeSnapshot(
          version: 1,
          resumeItems: const [],
          shelves: [
            HostHomeShelf(
              id: 'home-1',
              pluginId: 'org.vehicoule.ytm',
              providerName: 'YouTube Music',
              title: 'Cached Home',
              items: [
                HostHomeShelfItem(
                  pluginId: 'org.vehicoule.ytm',
                  providerId: 'h1',
                  kind: HostCatalogKind.track,
                  title: 'Cached Song',
                  subtitle: 'Artist',
                  explicit: false,
                ),
              ],
            ),
          ],
        );
        catalogApi.exploreHandler = () => exploreCompleter.future;
        catalogApi.detailHandler = (pluginId, providerId, kind) => detailCompleter.future;
        catalogApi.ingestHandler = (pluginId, providerId) {
          ingested.add((pluginId, providerId));
          return HostIngestTrackResult(
            track: Track(
              id: 'media-$providerId',
              title: 'Veridis Quo',
              artist: 'Daft Punk',
              liked: false,
            ),
          );
        };

        final plugins = PluginsController(
          initial: PluginCatalogState(
            firstRunComplete: true,
            defaultCatalogUrl: 'https://example.invalid/index.json',
            plugins: [_ytmPlugin()],
            pendingUpdateCount: 0,
          ),
        );
        addTearDown(plugins.dispose);

        await tester.pumpWidget(
          VehicouleApp(
            pluginsController: plugins,
            home: PlaybackShell(
              events: events.stream,
              send: (cmd) async {
                commands.add(cmd);
                return null;
              },
              catalogApi: catalogApi,
            ),
          ),
        );
        events.add(Connection(ready: true));
        events.add(Player(selected: false, playing: false, seekable: false, choices: const []));
        await tester.pumpAndSettle();

        // Switch to Explore while catalogHome is still pending.
        await tester.tap(find.byIcon(Icons.explore_outlined));
        await tester.pump();
        await tester.pump();

        expect(find.byType(ExploreLoadingState), findsOneWidget);
        expect(find.byType(ExploreOfflineEmptyState), findsNothing);

        // Complete Explore with a playlist-only shelf (verifies collection-only catalog works).
        exploreCompleter.complete(
          HostExploreHomeResult(
            shelves: [
              HostHomeShelf(
                id: 'featured-playlists',
                pluginId: 'org.vehicoule.ytm',
                providerName: 'YouTube Music',
                title: 'Featured Playlists',
                items: [
                  HostHomeShelfItem(
                    pluginId: 'org.vehicoule.ytm',
                    providerId: 'PL-french-touch',
                    kind: HostCatalogKind.playlist,
                    title: 'French Touch Essentials',
                    subtitle: 'YouTube Music',
                    explicit: false,
                  ),
                ],
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ExploreLoadingState), findsNothing);
        expect(find.byType(ExploreOfflineEmptyState), findsNothing);
        expect(find.text('French Touch Essentials'), findsWidgets);
        expect(find.byType(ExploreProviderBadge), findsNothing);
        expect(find.textContaining('YouTube Music'), findsNothing);

        // Tap the playlist card -> opens DestinationDetail and loads real tracks via catalogDetail.
        await tester.tap(find.text('French Touch Essentials').first, warnIfMissed: false);
        await tester.pump();
        await tester.pump();

        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(catalogApi.catalogDetailCalls, 1);
        expect(catalogApi.ingestCalls, 0);

        detailCompleter.complete(
          HostCatalogDetailResult(
            pluginId: 'org.vehicoule.ytm',
            providerId: 'PL-french-touch',
            providerName: 'YouTube Music',
            kind: HostCatalogKind.playlist,
            title: 'French Touch Essentials',
            subtitle: 'Curated mix',
            tracks: [
              HostHomeShelfItem(
                pluginId: 'org.vehicoule.ytm',
                providerId: 'trk-veridis',
                kind: HostCatalogKind.track,
                title: 'Veridis Quo',
                subtitle: 'Daft Punk',
                explicit: false,
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Veridis Quo'), findsOneWidget);
        expect(find.textContaining('YouTube Music'), findsNothing);

        // Tap the loaded track inside DestinationDetail -> ingests exact (pluginId, providerId) and plays.
        await tester.tap(find.text('Veridis Quo'));
        await tester.pumpAndSettle();

        expect(ingested, [('org.vehicoule.ytm', 'trk-veridis')]);
        expect(commands, hasLength(1));
        expect(commands.single.mediaId, 'media-trk-veridis');
        expect(commands.single.fromCatalog, isTrue);
      },
    );

    test('HostExploreCatalogSource separates track refs, collection refs, and topTracks', () async {
      final gateway = _MemoryExploreGateway([
        const HostCatalogShelf(
          pluginId: 'org.vehicoule.ytm',
          providerId: 's-tracks',
          providerName: 'YouTube Music',
          title: 'Quick picks',
          items: [
            HostCatalogItem(
              pluginId: 'org.vehicoule.ytm',
              providerId: 'tr-1',
              providerName: 'YouTube Music',
              title: 'One More Time',
              subtitle: 'Daft Punk',
              kind: HostCatalogItemKind.track,
            ),
          ],
        ),
        const HostCatalogShelf(
          pluginId: 'org.vehicoule.ytm',
          providerId: 's-albums',
          providerName: 'YouTube Music',
          title: 'Albums',
          items: [
            HostCatalogItem(
              pluginId: 'org.vehicoule.ytm',
              providerId: 'al-1',
              providerName: 'YouTube Music',
              title: 'Discovery',
              subtitle: 'Daft Punk',
              kind: HostCatalogItemKind.album,
            ),
          ],
        ),
      ]);
      final source = HostExploreCatalogSource(gateway);
      await source.load();
      final catalog = source.build(const []);

      expect(source.remoteRefForTrack('org.vehicoule.ytm:tr-1'), isNotNull);
      expect(source.remoteRefForCollection('org.vehicoule.ytm:tr-1'), isNull);
      expect(source.remoteRefForTrack('org.vehicoule.ytm:al-1'), isNull);
      expect(
        source.remoteRefForCollection('org.vehicoule.ytm:al-1')?.kind,
        HostCatalogItemKind.album,
      );
      expect(catalog.topTracks[ExploreRegion.world], hasLength(1));
      expect(catalog.newAlbums.map((a) => a.title), ['Discovery']);
    });
  });

  group('Search playback for local unliked tracks and remote hits', () {
    testWidgets(
      'local unliked track plays via fromCatalog, remote track saves+plays, remote album opens ShelfDetailPage',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 890));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);

        final events = StreamController<PlaybackEvent>();
        addTearDown(events.close);
        final commands = <PlaybackCommand>[];
        final searchApi = _FakeSearchApi();
        searchApi.unifiedResult = HostSearchResults(
          query: 'daft',
          localHits: [
            HostSearchHit(
              id: 'local-unliked-7',
              providerId: '',
              pluginId: '',
              providerName: '',
              kind: HostSearchKind.tracks,
              title: 'Saved Unliked Track',
              artists: 'Air',
              album: 'Moon Safari',
              explicit: false,
              isLocal: true,
            ),
          ],
          remoteHits: [
            HostSearchHit(
              id: '',
              pluginId: 'org.vehicoule.ytm',
              providerId: 'vid-42',
              providerName: 'YouTube Music',
              kind: HostSearchKind.tracks,
              title: 'Instant Crush',
              artists: 'Daft Punk',
              album: 'RAM',
              explicit: false,
              isLocal: false,
            ),
            HostSearchHit(
              id: '',
              pluginId: 'org.vehicoule.ytm',
              providerId: 'alb-99',
              providerName: 'YouTube Music',
              kind: HostSearchKind.albums,
              title: 'Random Access Memories',
              artists: 'Daft Punk',
              album: '',
              explicit: false,
              isLocal: false,
            ),
          ],
          lyricMatches: const [],
          failedProviders: const [],
        );

        final catalogApi = _FakeCatalogApi();
        catalogApi.detailHandler = (pluginId, providerId, kind) async => HostCatalogDetailResult(
          pluginId: pluginId,
          providerId: providerId,
          providerName: 'YouTube Music',
          kind: kind,
          title: 'Random Access Memories',
          subtitle: 'Daft Punk',
          tracks: [
            HostHomeShelfItem(
              pluginId: pluginId,
              providerId: 'trk-ram-1',
              kind: HostCatalogKind.track,
              title: 'Give Life Back to Music',
              subtitle: 'Daft Punk',
              explicit: false,
            ),
          ],
        );

        await tester.pumpWidget(
          VehicouleApp(
            searchBackend: PigeonSearchBackend(searchApi),
            home: PlaybackShell(
              events: events.stream,
              send: (cmd) async {
                commands.add(cmd);
                return null;
              },
              catalogApi: catalogApi,
            ),
          ),
        );
        events.add(Connection(ready: true));
        events.add(Player(selected: false, playing: false, seekable: false, choices: const []));
        await tester.pumpAndSettle();

        // Open Search and enter query.
        await tester.tap(find.byKey(const ValueKey('shell-search')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('search-field')), 'daft');
        await tester.pump(const Duration(milliseconds: 260));
        await tester.pumpAndSettle();

        // 1. Tap local unliked track -> must use fromCatalog: true, NOT fromLikedTracks.
        await tester.tap(find.byKey(const ValueKey('search-hit-local/local-unliked-7')));
        await tester.pumpAndSettle();
        expect(commands, hasLength(1));
        expect(commands.last.mediaId, 'local-unliked-7');
        expect(commands.last.fromCatalog, isTrue);
        expect(commands.last.fromLikedTracks, isNull);

        // Host acknowledges playback start with a selected Player snapshot.
        events.add(
          Player(
            selected: true,
            playing: true,
            seekable: true,
            track: Track(
              id: 'local-unliked-7',
              title: 'Saved Unliked Track',
              artist: 'Air',
              liked: false,
            ),
            choices: const [],
          ),
        );
        await tester.pumpAndSettle();

        // 2. Tap remote track row -> saves hit and starts playback via fromCatalog: true.
        await tester.tap(find.text('Instant Crush'));
        await tester.pumpAndSettle();
        expect(searchApi.saveCalls, [('org.vehicoule.ytm', 'vid-42')]);
        expect(commands, hasLength(2));
        expect(commands.last.mediaId, 'saved-vid-42');
        expect(commands.last.fromCatalog, isTrue);

        // 3. Tap remote album row -> opens in-shell DestinationDetail and loads catalogDetail.
        await tester.tap(find.text('Random Access Memories'));
        await tester.pumpAndSettle();
        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(catalogApi.catalogDetailCalls, 1);
        expect(find.text('Give Life Back to Music'), findsOneWidget);
        // Back returns cleanly to Search results without leaving the shell.
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.byType(DestinationDetail), findsNothing);
        expect(find.text('Random Access Memories'), findsOneWidget);
      },
    );

    testWidgets(
      'ExpandedShell wires home auto-refresh, Search remote playback, and Explore hostGateway detail',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);

        final events = StreamController<PlaybackEvent>();
        addTearDown(events.close);
        final commands = <PlaybackCommand>[];
        final searchApi = _FakeSearchApi();
        searchApi.unifiedResult = HostSearchResults(
          query: 'air',
          localHits: const [],
          remoteHits: [
            HostSearchHit(
              id: '',
              pluginId: 'org.vehicoule.ytm',
              providerId: 'vid-air',
              providerName: 'YouTube Music',
              kind: HostSearchKind.tracks,
              title: 'Sexy Boy',
              artists: 'Air',
              album: 'Moon Safari',
              explicit: false,
              isLocal: false,
            ),
          ],
          lyricMatches: const [],
          failedProviders: const [],
        );

        final catalogApi = _FakeCatalogApi();
        catalogApi.refreshHandler = () async => HostHomeSnapshot(
          version: 1,
          resumeItems: const [],
          shelves: [
            HostHomeShelf(
              id: 's1',
              pluginId: 'org.vehicoule.ytm',
              providerName: 'YouTube Music',
              title: 'Expanded Home Picks',
              items: [
                HostHomeShelfItem(
                  pluginId: 'org.vehicoule.ytm',
                  providerId: 'vid-home',
                  kind: HostCatalogKind.track,
                  title: 'La Femme d’Argent',
                  subtitle: 'Air',
                  explicit: false,
                ),
              ],
            ),
          ],
        );

        final plugins = PluginsController(
          initial: PluginCatalogState(
            firstRunComplete: true,
            defaultCatalogUrl: 'https://example.invalid/index.json',
            plugins: [_ytmPlugin()],
            pendingUpdateCount: 0,
          ),
        );
        addTearDown(plugins.dispose);

        await tester.pumpWidget(
          VehicouleApp(
            pluginsController: plugins,
            searchBackend: PigeonSearchBackend(searchApi),
            home: PlaybackShell(
              events: events.stream,
              send: (cmd) async {
                commands.add(cmd);
                return null;
              },
              catalogApi: catalogApi,
            ),
          ),
        );
        events.add(Connection(ready: true));
        events.add(Player(selected: false, playing: false, seekable: false, choices: const []));
        await tester.pumpAndSettle();

        expect(catalogApi.refreshHomeCalls, 1);
        expect(find.text('Expanded Home Picks'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('shell-search')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const ValueKey('search-field')), 'air');
        await tester.pump(const Duration(milliseconds: 260));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Sexy Boy'));
        await tester.pumpAndSettle();

        expect(searchApi.saveCalls, [('org.vehicoule.ytm', 'vid-air')]);
        expect(commands, hasLength(1));
        expect(commands.single.mediaId, 'saved-vid-air');
        expect(commands.single.fromCatalog, isTrue);
      },
    );
  });
}

final class _MemoryExploreGateway implements HostExploreGateway {
  _MemoryExploreGateway(this.shelves);

  final List<HostCatalogShelf> shelves;

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async => shelves;

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) async => null;
}
