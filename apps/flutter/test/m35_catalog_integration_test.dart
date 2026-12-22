import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/pigeon_explore_gateway.dart';
import 'package:vehicoule/home/attributed_shelves.dart';
import 'package:vehicoule/home/pigeon_home_gateway.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/pigeon_player_actions_gateway.dart';
import 'package:vehicoule/player/player_actions.dart';
import 'package:vehicoule/plugins/plugins_controller.dart';

final class _FakeCatalogApi extends CatalogApi {
  HostHomeSnapshot homeSnap = HostHomeSnapshot(
    version: 0,
    resumeItems: const [],
    shelves: const [],
  );
  HostHomeSnapshot? refreshSnap;
  HostExploreHomeResult exploreResult = HostExploreHomeResult(shelves: const []);
  HostCatalogDetailResult Function(String pluginId, String providerId, HostCatalogKind kind)?
  detailHandler;
  HostIngestTrackResult Function(String pluginId, String providerId)? ingestHandler;
  HostDownloadState downloadState = HostDownloadState(
    phase: HostDownloadPhase.none,
    bytesDownloaded: 0,
    reclaimableBytes: 0,
  );
  HostDownloadState Function(String mediaId)? startDownloadHandler;
  HostDownloadState Function(String mediaId, String downloadId, String version)?
  cancelDownloadHandler;
  HostDownloadState Function(String mediaId, String downloadId, String version)?
  removeOfflineHandler;

  int homeSnapshotCalls = 0;
  int refreshHomeCalls = 0;
  int catalogHomeCalls = 0;
  int catalogDetailCalls = 0;
  int ingestCalls = 0;
  int trackDownloadStateCalls = 0;

  @override
  Future<HostHomeSnapshot> homeSnapshot() async {
    homeSnapshotCalls++;
    return homeSnap;
  }

  @override
  Future<HostHomeSnapshot> refreshHome(String? locale) async {
    refreshHomeCalls++;
    return refreshSnap ?? homeSnap;
  }

  @override
  Future<HostExploreHomeResult> catalogHome(String? locale) async {
    catalogHomeCalls++;
    return exploreResult;
  }

  @override
  Future<HostCatalogDetailResult> catalogDetail(
    String pluginId,
    String providerId,
    HostCatalogKind kind,
    String? locale,
  ) async {
    catalogDetailCalls++;
    return detailHandler?.call(pluginId, providerId, kind) ??
        HostCatalogDetailResult(tracks: const [], problem: HostCatalogProblem.unavailable);
  }

  @override
  Future<HostIngestTrackResult> ingestCatalogTrack(String pluginId, String providerId) async {
    ingestCalls++;
    return ingestHandler?.call(pluginId, providerId) ??
        HostIngestTrackResult(problem: HostCatalogProblem.unavailable);
  }

  @override
  Future<HostDownloadState> trackDownloadState(String mediaId) async {
    trackDownloadStateCalls++;
    return downloadState;
  }

  @override
  Future<HostDownloadState> startTrackDownload(String mediaId) async =>
      startDownloadHandler?.call(mediaId) ?? downloadState;

  @override
  Future<HostDownloadState> cancelTrackDownload(
    String mediaId,
    String downloadId,
    String version,
  ) async => cancelDownloadHandler?.call(mediaId, downloadId, version) ?? downloadState;

  @override
  Future<HostDownloadState> removeTrackOfflineCopy(
    String mediaId,
    String downloadId,
    String version,
  ) async => removeOfflineHandler?.call(mediaId, downloadId, version) ?? downloadState;
}

final class _FakePlaybackApi extends PlaybackApi {
  PlaylistDirectory? playlistsPage;
  final List<PlaylistEdit> edits = [];
  int editAttempt = 0;
  bool staleFirstEdit = false;

  @override
  Future<PlaylistDirectory?> playlists(int revision, int offset, int limit) async => playlistsPage;

  @override
  Future<PlaylistResult?> editPlaylist(int revision, PlaylistEdit edit) async {
    edits.add(edit);
    editAttempt++;
    if (staleFirstEdit && editAttempt == 1) {
      playlistsPage = PlaylistDirectory(
        items: [
          MusicPlaylist(
            id: 'pl-1',
            title: 'Roadtrip',
            version: 'v2',
            count: 3,
            artworkAsset: 'media:t1',
          ),
        ],
      );
      return PlaylistResult(stale: true);
    }
    return PlaylistResult(stale: false);
  }
}

void main() {
  group('PigeonHomeGateway', () {
    test(
      'maps empty snapshot to null, maps populated snapshot, and maps refresh offline',
      () async {
        final api = _FakeCatalogApi();
        final played = <Track>[];
        final gateway = PigeonHomeGateway(
          api,
          locale: () => 'en',
          onPlayIngestedTrack: (track) async {
            played.add(track);
            return null;
          },
          formatProblem: (problem) => 'problem:${problem.name}',
        );

        expect(await gateway.readHomeSnapshot(), isNull);

        api.homeSnap = HostHomeSnapshot(
          version: 4,
          resumeItems: [Track(id: 'local-1', title: 'Local', artist: 'A', liked: false)],
          shelves: [
            HostHomeShelf(
              id: 'featured',
              pluginId: 'plug-a',
              providerName: 'Bandcamp',
              title: 'Fresh Picks',
              items: [
                HostHomeShelfItem(
                  pluginId: 'plug-a',
                  providerId: 'prov-1',
                  kind: HostCatalogKind.track,
                  title: 'Remote Song',
                  subtitle: 'Remote Artist',
                  explicit: true,
                ),
              ],
            ),
          ],
        );

        final snap = await gateway.readHomeSnapshot();
        expect(snap, isNotNull);
        expect(snap!.version, 4);
        expect(snap.shelves.single.providerName, 'Bandcamp');
        expect(snap.shelves.single.items.single.artworkAsset, isNull);

        api.refreshSnap = HostHomeSnapshot(
          version: 0,
          resumeItems: const [],
          shelves: const [],
          problem: HostCatalogProblem.offline,
        );
        expect(await gateway.refreshHome(), isNull);

        api.refreshSnap = HostHomeSnapshot(
          version: 0,
          resumeItems: const [],
          shelves: const [],
          problem: HostCatalogProblem.disconnected,
        );
        await expectLater(gateway.refreshHome(), throwsA(isA<PlatformException>()));

        api.ingestHandler = (pluginId, providerId) => HostIngestTrackResult(
          track: Track(
            id: 'saved-$providerId',
            title: 'Remote Song',
            artist: 'Remote Artist',
            liked: false,
            artworkAsset: 'media:saved-$providerId',
          ),
        );
        final err = await gateway.ingestAndPlayTrack(snap.shelves.single.items.single);
        expect(err, isNull);
        expect(played.single.id, 'saved-prov-1');
      },
    );
  });

  group('PigeonExploreGateway', () {
    test('loads shelves and details while returning null cleanly on detail problems', () async {
      final api = _FakeCatalogApi()
        ..exploreResult = HostExploreHomeResult(
          shelves: [
            HostHomeShelf(
              id: 's1',
              pluginId: 'plug-a',
              providerName: 'Source A',
              title: 'Trending',
              items: [
                HostHomeShelfItem(
                  pluginId: 'plug-a',
                  providerId: 'tr-1',
                  kind: HostCatalogKind.track,
                  title: 'Wave',
                  subtitle: 'Synth',
                  explicit: false,
                ),
              ],
            ),
          ],
        )
        ..detailHandler = (pluginId, providerId, kind) => HostCatalogDetailResult(
          pluginId: pluginId,
          providerId: providerId,
          providerName: 'Source A',
          kind: kind,
          title: 'Album One',
          artworkAsset: 'media:tr-1',
          tracks: [
            HostHomeShelfItem(
              pluginId: pluginId,
              providerId: 'tr-1',
              kind: HostCatalogKind.track,
              title: 'Wave',
              subtitle: 'Synth',
              artworkAsset: 'media:tr-1',
              explicit: false,
            ),
          ],
        );

      final gateway = PigeonExploreGateway(api, locale: () => 'fr');
      final shelves = await gateway.loadCatalogHome();
      expect(shelves.single.providerName, 'Source A');
      expect(shelves.single.items.single.title, 'Wave');

      final album = await gateway.loadCatalogAlbum('plug-a', 'alb-1');
      expect(album, isNotNull);
      expect(album!.artworkAsset, 'media:tr-1');

      api.detailHandler = (_, _, _) =>
          HostCatalogDetailResult(tracks: const [], problem: HostCatalogProblem.offline);
      expect(await gateway.loadCatalogArtist('plug-a', 'art-1'), isNull);
    });
  });

  group('PigeonPlayerActionsGateway', () {
    test('retries stale playlist append once with refreshed opaque version', () async {
      final playbackApi = _FakePlaybackApi()
        ..playlistsPage = PlaylistDirectory(
          items: [
            MusicPlaylist(
              id: 'pl-1',
              title: 'Roadtrip',
              version: 'v1',
              count: 2,
              artworkAsset: 'media:t1',
            ),
          ],
        )
        ..staleFirstEdit = true;
      final catalogApi = _FakeCatalogApi();
      final gateway = PigeonPlayerActionsGateway(
        playbackApi: playbackApi,
        catalogApi: catalogApi,
        libraryRevision: () => 5,
      );

      final playlists = await gateway.listPlaylists();
      expect(playlists.single.name, 'Roadtrip');
      final ok = await gateway.appendToPlaylist(
        playlistId: 'pl-1',
        version: playlists.single.version,
        trackId: 'track-9',
      );
      expect(ok, isTrue);
      expect(playbackApi.edits.map((e) => e.version).toList(), ['v1', 'v2']);
    });

    test('bridges download state start, cancel, and remove with opaque versions', () async {
      final catalogApi = _FakeCatalogApi();
      catalogApi.downloadState = HostDownloadState(
        phase: HostDownloadPhase.none,
        bytesDownloaded: 0,
        reclaimableBytes: 0,
      );
      catalogApi.startDownloadHandler = (mediaId) => HostDownloadState(
        phase: HostDownloadPhase.completed,
        downloadId: 'dl-1',
        version: 'rv-1',
        bytesDownloaded: 2048,
        totalBytes: 2048,
        reclaimableBytes: 2048,
      );
      catalogApi.removeOfflineHandler = (mediaId, downloadId, version) {
        expect(mediaId, 'm1');
        expect(downloadId, 'dl-1');
        expect(version, 'rv-1');
        return HostDownloadState(
          phase: HostDownloadPhase.none,
          bytesDownloaded: 0,
          reclaimableBytes: 0,
        );
      };

      final gateway = PigeonPlayerActionsGateway(
        playbackApi: _FakePlaybackApi(),
        catalogApi: catalogApi,
        libraryRevision: () => 1,
      );

      final initial = await gateway.readDownloadState('m1');
      expect(initial.phase, PlayerDownloadPhase.none);

      final done = await gateway.startDownload('m1');
      expect(done.phase, PlayerDownloadPhase.completed);
      expect(done.reclaimableBytes, 2048);

      final removed = await gateway.removeOfflineCopy(done.downloadId!, done.version);
      expect(removed.phase, PlayerDownloadPhase.none);
    });
  });

  group('PlaybackShell M3.5 wiring', () {
    testWidgets('HomeChanged reloads shelves offline and track tap plays via fromCatalog', (
      tester,
    ) async {
      final events = StreamController<PlaybackEvent>();
      addTearDown(events.close);
      final commands = <PlaybackCommand>[];
      final catalogApi = _FakeCatalogApi();
      catalogApi.homeSnap = HostHomeSnapshot(
        version: 1,
        resumeItems: const [],
        shelves: [
          HostHomeShelf(
            id: 'fresh',
            pluginId: 'plug-a',
            providerName: 'Bandcamp',
            title: 'New Releases',
            items: [
              HostHomeShelfItem(
                pluginId: 'plug-a',
                providerId: 'tr-7',
                kind: HostCatalogKind.track,
                title: 'Horizon',
                subtitle: 'Luna',
                explicit: false,
              ),
              HostHomeShelfItem(
                pluginId: 'plug-a',
                providerId: 'alb-9',
                kind: HostCatalogKind.album,
                title: 'Night Drive',
                subtitle: 'Luna',
                explicit: false,
              ),
            ],
          ),
        ],
      );
      catalogApi.ingestHandler = (pluginId, providerId) => HostIngestTrackResult(
        track: Track(
          id: 'saved-$providerId',
          title: 'Horizon',
          artist: 'Luna',
          liked: false,
          artworkAsset: 'media:saved-$providerId',
        ),
      );
      catalogApi.detailHandler = (pluginId, providerId, kind) => HostCatalogDetailResult(
        pluginId: pluginId,
        providerId: providerId,
        providerName: 'Bandcamp',
        kind: kind,
        title: 'Night Drive',
        subtitle: 'Luna',
        tracks: [
          HostHomeShelfItem(
            pluginId: pluginId,
            providerId: 'tr-7',
            kind: HostCatalogKind.track,
            title: 'Horizon',
            subtitle: 'Luna',
            explicit: false,
          ),
        ],
      );

      final plugins = PluginsController(
        initial: PluginCatalogState(
          firstRunComplete: true,
          defaultCatalogUrl: 'https://example.invalid/index.json',
          plugins: [
            PluginInfo(
              id: 'plug-a',
              name: 'Bandcamp',
              version: '1.0.0',
              contractVersion: '1.1',
              universes: const ['music'],
              capabilities: const ['catalog', 'stream'],
              enabled: true,
              active: true,
            ),
          ],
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

      // Offline load ran without any network refresh.
      expect(catalogApi.homeSnapshotCalls, greaterThanOrEqualTo(1));
      expect(catalogApi.refreshHomeCalls, 0);
      expect(find.text('New Releases'), findsOneWidget);
      expect(find.byType(ProviderBadge), findsNothing);
      expect(find.text('Bandcamp'), findsNothing);

      // HomeChanged event triggers a snapshot re-read when version advances.
      catalogApi.homeSnap = HostHomeSnapshot(
        version: 2,
        resumeItems: const [],
        shelves: catalogApi.homeSnap.shelves,
      );
      final before = catalogApi.homeSnapshotCalls;
      events.add(HomeChanged(version: 2));
      await tester.pumpAndSettle();
      expect(catalogApi.homeSnapshotCalls, greaterThan(before));

      // Tap remote track -> ingests and sends PlaybackCommand with fromCatalog: true.
      await tester.tap(find.byKey(const ValueKey('shelf-card-fresh-0')));
      await tester.pumpAndSettle();
      expect(catalogApi.ingestCalls, 1);
      expect(commands, hasLength(1));
      expect(commands.single.action, PlaybackAction.start);
      expect(commands.single.mediaId, 'saved-tr-7');
      expect(commands.single.fromCatalog, isTrue);

      // Tap remote album -> opens in-shell DestinationDetail and loads catalogDetail.
      await tester.tap(find.byKey(const ValueKey('shelf-card-fresh-1')));
      await tester.pumpAndSettle();
      expect(find.byType(DestinationDetail), findsOneWidget);
      expect(catalogApi.catalogDetailCalls, 1);
      expect(find.text('Night Drive'), findsWidgets);
    });

    testWidgets('Explore loads HostExploreCatalogSource asynchronously when plugin active', (
      tester,
    ) async {
      final events = StreamController<PlaybackEvent>();
      addTearDown(events.close);
      final catalogApi = _FakeCatalogApi()
        ..exploreResult = HostExploreHomeResult(
          shelves: [
            HostHomeShelf(
              id: 'discover',
              pluginId: 'plug-a',
              providerName: 'Bandcamp',
              title: 'Synthwave Radio',
              items: [
                HostHomeShelfItem(
                  pluginId: 'plug-a',
                  providerId: 'tr-10',
                  kind: HostCatalogKind.track,
                  title: 'Neon Highway',
                  subtitle: 'Midnight',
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
          plugins: [
            PluginInfo(
              id: 'plug-a',
              name: 'Bandcamp',
              version: '1.0.0',
              contractVersion: '1.1',
              universes: const ['music'],
              capabilities: const ['catalog', 'stream'],
              enabled: true,
              active: true,
            ),
          ],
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

      // Navigate to Explore tab.
      await tester.tap(find.byIcon(Icons.explore_outlined));
      await tester.pumpAndSettle();

      expect(catalogApi.catalogHomeCalls, 1);
      expect(find.text('Neon Highway'), findsWidgets);
      expect(find.text('Bandcamp'), findsNothing);
    });

    testWidgets(
      'Explore remote track with colon in pluginId ingests with exact IDs and recovers from catalog error via Retry',
      (tester) async {
        final events = StreamController<PlaybackEvent>();
        addTearDown(events.close);
        final commands = <PlaybackCommand>[];
        final ingestedPairs = <(String, String)>[];
        final catalogApi = _FakeCatalogApi()
          ..exploreResult = HostExploreHomeResult(
            shelves: const [],
            problem: HostCatalogProblem.offline,
          )
          ..ingestHandler = (pluginId, providerId) {
            ingestedPairs.add((pluginId, providerId));
            return HostIngestTrackResult(
              track: Track(
                id: 'saved-$providerId',
                title: 'Colon Song',
                artist: 'Artist',
                liked: false,
              ),
            );
          };

        final plugins = PluginsController(
          initial: PluginCatalogState(
            firstRunComplete: true,
            defaultCatalogUrl: 'https://example.invalid/index.json',
            plugins: [
              PluginInfo(
                id: 'org:vendor:music',
                name: 'Vendor',
                version: '1.0.0',
                contractVersion: '1.1',
                universes: const ['music'],
                capabilities: const ['catalog', 'stream'],
                enabled: true,
                active: true,
              ),
            ],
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

        // Navigate to Explore -> initial load fails and shows Retry CTA instead of no-plugins state.
        await tester.tap(find.byIcon(Icons.explore_outlined));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('explore-retry')), findsOneWidget);
        expect(find.byKey(const ValueKey('explore-open-sources')), findsNothing);

        // Retry succeeds with a pluginId containing ':' and a providerId containing ':'.
        catalogApi.exploreResult = HostExploreHomeResult(
          shelves: [
            HostHomeShelf(
              id: 'discover',
              pluginId: 'org:vendor:music',
              providerName: 'Vendor',
              title: 'Fresh',
              items: [
                HostHomeShelfItem(
                  pluginId: 'org:vendor:music',
                  providerId: 'trk:99',
                  kind: HostCatalogKind.track,
                  title: 'Colon Song',
                  subtitle: 'Artist',
                  explicit: false,
                ),
              ],
            ),
          ],
        );
        await tester.tap(find.byKey(const ValueKey('explore-retry')));
        await tester.pumpAndSettle();
        expect(catalogApi.catalogHomeCalls, 2);
        expect(find.text('Colon Song'), findsWidgets);

        // Tap the discover card -> ingests with exact unsplit (pluginId, providerId).
        await tester.tap(find.text('Colon Song').first, warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(ingestedPairs, [('org:vendor:music', 'trk:99')]);
        expect(commands, hasLength(1));
        expect(commands.single.fromCatalog, isTrue);
      },
    );

    test(
      'PigeonPlayerActionsGateway recovers mediaId and rawVersion on cache miss via currentMediaId',
      () async {
        final catalogApi = _FakeCatalogApi();
        catalogApi.downloadState = HostDownloadState(
          phase: HostDownloadPhase.completed,
          downloadId: 'dl-42',
          version: 'rv-42',
          bytesDownloaded: 1024,
          totalBytes: 1024,
          reclaimableBytes: 1024,
        );
        String? removedMediaId;
        String? removedVersion;
        catalogApi.removeOfflineHandler = (mediaId, downloadId, version) {
          removedMediaId = mediaId;
          removedVersion = version;
          return HostDownloadState(
            phase: HostDownloadPhase.none,
            bytesDownloaded: 0,
            reclaimableBytes: 0,
          );
        };

        // Simulate freshly recreated gateway with empty download cache.
        final gateway = PigeonPlayerActionsGateway(
          playbackApi: _FakePlaybackApi(),
          catalogApi: catalogApi,
          libraryRevision: () => 1,
          currentMediaId: () => 'media-42',
        );
        final removed = await gateway.removeOfflineCopy('dl-42', 99);
        expect(removed.phase, PlayerDownloadPhase.none);
        expect(removedMediaId, 'media-42');
        expect(removedVersion, 'rv-42');
      },
    );

    testWidgets('Home pull-to-refresh failure surfaces localized SnackBar', (tester) async {
      final events = StreamController<PlaybackEvent>();
      addTearDown(events.close);
      final catalogApi = _FakeCatalogApi()
        ..homeSnap = HostHomeSnapshot(
          version: 1,
          resumeItems: const [],
          shelves: [
            HostHomeShelf(
              id: 's1',
              pluginId: 'plug-a',
              providerName: 'Bandcamp',
              title: 'Featured',
              items: [
                HostHomeShelfItem(
                  pluginId: 'plug-a',
                  providerId: 'tr-1',
                  kind: HostCatalogKind.track,
                  title: 'Track One',
                  subtitle: 'Artist',
                  explicit: false,
                ),
              ],
            ),
          ],
        )
        ..refreshSnap = HostHomeSnapshot(
          version: 0,
          resumeItems: const [],
          shelves: const [],
          problem: HostCatalogProblem.offline,
        );

      await tester.pumpWidget(
        VehicouleApp(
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

      // Trigger RefreshIndicator directly via its onRefresh callback.
      final indicator = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
      await indicator.onRefresh();
      await tester.pumpAndSettle();

      expect(catalogApi.refreshHomeCalls, 1);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Offline'), findsOneWidget);
    });
  });
}
