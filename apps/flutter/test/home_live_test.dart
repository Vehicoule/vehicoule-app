import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/home/attributed_shelves.dart';
import 'package:vehicoule/home/banner_progress.dart';
import 'package:vehicoule/home/home_controller.dart';
import 'package:vehicoule/home/home_models.dart';
import 'package:vehicoule/home/music_home.dart';
import 'package:vehicoule/home/remote_detail_view.dart';
import 'package:vehicoule/home/shelf_detail_page.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/weighted_card_carousel.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

class FakeGateway implements HomeCatalogGateway {
  Future<HomeSnapshotData?> Function()? onRead;
  Future<HomeSnapshotData?> Function()? onRefresh;
  Future<ShelfDetailData?> Function(String pluginId, String providerId, HomeItemKind kind)?
  onDetail;
  Future<String?> Function(HomeShelfItem item)? onIngest;

  int reads = 0;
  int refreshes = 0;
  int detailLoads = 0;
  final List<HomeShelfItem> ingested = [];

  @override
  Future<HomeSnapshotData?> readHomeSnapshot() {
    reads++;
    final handler = onRead;
    return handler == null ? Future.value(null) : handler();
  }

  @override
  Future<HomeSnapshotData?> refreshHome() {
    refreshes++;
    final handler = onRefresh;
    return handler == null ? Future.value(null) : handler();
  }

  @override
  Future<ShelfDetailData?> loadShelfDetail(String pluginId, String providerId, HomeItemKind kind) {
    detailLoads++;
    final handler = onDetail;
    return handler == null ? Future.value(null) : handler(pluginId, providerId, kind);
  }

  @override
  Future<String?> ingestAndPlayTrack(HomeShelfItem item) {
    ingested.add(item);
    final handler = onIngest;
    return handler == null ? Future.value(null) : handler(item);
  }
}

HomeShelfItem _item(
  String id, {
  HomeItemKind kind = HomeItemKind.track,
  String title = 'Neon palms',
  String? subtitle = 'Lina Mora',
  bool explicit = false,
  String? artworkAsset,
}) => HomeShelfItem(
  pluginId: 'plugin-soundwave',
  providerId: id,
  kind: kind,
  title: title,
  subtitle: subtitle,
  explicit: explicit,
  artworkAsset: artworkAsset,
);

AttributedHomeShelf _shelf({
  String id = 'shelf-late-night',
  String title = 'Late night drives',
  List<HomeShelfItem>? items,
}) => AttributedHomeShelf(
  id: id,
  pluginId: 'plugin-soundwave',
  providerName: 'Soundwave',
  title: title,
  subtitle: 'Synthwave picks',
  items:
      items ??
      [
        _item('t1'),
        _item('t2', title: 'Chrome sunset'),
        _item('t3', title: 'Midnight drive', explicit: true),
      ],
);

HomeSnapshotData _snapshot(int version, {List<AttributedHomeShelf> shelves = const []}) =>
    HomeSnapshotData(version: version, shelves: shelves);

ShelfDetailData _detail({List<HomeShelfItem>? tracks}) => ShelfDetailData(
  pluginId: 'plugin-soundwave',
  providerId: 'album-1',
  providerName: 'Soundwave',
  kind: HomeItemKind.album,
  title: 'Neon palms',
  subtitle: 'Lina Mora',
  tracks: tracks ?? [_item('t1', title: 'Midnight drive'), _item('t2', title: 'Chrome sunset')],
);

Widget _app(
  Widget child, {
  Brightness brightness = Brightness.light,
  String language = 'en',
  double scale = 1.0,
  Size size = const Size(360, 640),
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: playerTheme(brightness),
  locale: Locale(language),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  home: MediaQuery(
    data: MediaQueryData(
      size: size,
      padding: const EdgeInsets.only(top: 44, bottom: 24),
      devicePixelRatio: 3,
      textScaler: TextScaler.linear(scale),
    ),
    child: DefaultAssetBundle(
      bundle: ArtworkBundle(),
      child: Scaffold(body: child),
    ),
  ),
);

Future<void> _pumpHome(
  WidgetTester tester, {
  List<AttributedHomeShelf> shelves = const [],
  ValueChanged<HomeShelfItem>? onShelfItemTap,
  VoidCallback? onManageSources,
  Brightness brightness = Brightness.light,
  String language = 'en',
  double scale = 1.0,
  Size size = const Size(360, 640),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  final scroll = ScrollController();
  final progress = BannerProgress(const AlwaysStoppedAnimation(0.0), featured: false);
  addTearDown(() {
    scroll.dispose();
    progress.dispose();
  });
  await tester.pumpWidget(
    _app(
      MusicHome(
        scroll: scroll,
        progress: progress,
        header: 64,
        bannerHeight: 320,
        tracks: const [],
        current: null,
        playing: false,
        play: (_) => () {},
        favorite: (_) => () {},
        remoteShelves: shelves,
        onShelfItemTap: onShelfItemTap,
        onManageSources: onManageSources,
      ),
      brightness: brightness,
      language: language,
      scale: scale,
      size: size,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpDetail(
  WidgetTester tester,
  FakeGateway gateway, {
  Brightness brightness = Brightness.light,
  String language = 'en',
  double scale = 1.0,
  Size size = const Size(360, 640),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  await tester.pumpWidget(
    _app(
      ShelfDetailPage(
        gateway: gateway,
        pluginId: 'plugin-soundwave',
        providerId: 'album-1',
        kind: HomeItemKind.album,
        title: 'Neon palms',
        subtitle: 'Lina Mora',
        providerName: 'Soundwave',
      ),
      brightness: brightness,
      language: language,
      scale: scale,
      size: size,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  group('HomeController', () {
    test('load reads the snapshot without any refresh (zero automatic network)', () async {
      final gateway = FakeGateway()..onRead = () => Future.value(_snapshot(1, shelves: [_shelf()]));
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();
      expect(gateway.reads, 1);
      expect(gateway.refreshes, 0);
      expect(controller.snapshot?.version, 1);
      expect(controller.shelves.length, 1);
      expect(controller.problem, isNull);
      expect(controller.refreshing, isFalse);
    });

    test('stale load reply never overwrites a newer refresh', () async {
      final gateway = FakeGateway();
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      final slowRead = Completer<HomeSnapshotData?>();
      gateway.onRead = () => slowRead.future;
      final load = controller.load();
      gateway.onRefresh = () => Future.value(_snapshot(2));
      await controller.refresh();
      expect(controller.snapshot?.version, 2);
      slowRead.complete(_snapshot(1));
      await load;
      expect(controller.snapshot?.version, 2);
      expect(controller.refreshing, isFalse);
    });

    test('superseded refresh reply still clears refreshing and keeps newer state', () async {
      final gateway = FakeGateway();
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      final slowRefresh = Completer<HomeSnapshotData?>();
      gateway.onRefresh = () => slowRefresh.future;
      final refresh = controller.refresh();
      expect(controller.refreshing, isTrue);
      gateway.onRead = () => Future.value(_snapshot(3));
      await controller.load();
      expect(controller.snapshot?.version, 3);
      expect(controller.refreshing, isTrue);
      slowRefresh.complete(_snapshot(1));
      await refresh;
      expect(controller.refreshing, isFalse);
      expect(controller.snapshot?.version, 3);
    });

    test('a second refresh while one is in flight is ignored', () async {
      final gateway = FakeGateway();
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      final slowRefresh = Completer<HomeSnapshotData?>();
      gateway.onRefresh = () => slowRefresh.future;
      final first = controller.refresh();
      await controller.refresh();
      expect(gateway.refreshes, 1);
      slowRefresh.complete(_snapshot(1));
      await first;
      expect(controller.refreshing, isFalse);
      expect(controller.snapshot?.version, 1);
    });

    test('onHomeChanged re-reads only when the version moved', () async {
      final gateway = FakeGateway()..onRead = () => Future.value(_snapshot(1));
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();
      expect(gateway.reads, 1);
      await controller.onHomeChanged(1);
      expect(gateway.reads, 1);
      gateway.onRead = () => Future.value(_snapshot(2));
      await controller.onHomeChanged(2);
      expect(gateway.reads, 2);
      expect(controller.snapshot?.version, 2);
    });

    test('dispose during an in-flight load suppresses notifications', () async {
      final gateway = FakeGateway();
      final controller = HomeController(gateway: gateway);
      var notifications = 0;
      controller.addListener(() => notifications++);
      final pending = Completer<HomeSnapshotData?>();
      gateway.onRead = () => pending.future;
      final load = controller.load();
      controller.dispose();
      pending.complete(_snapshot(1));
      await load;
      expect(notifications, 0);
      expect(controller.snapshot, isNull);
    });

    test('onHomeChanged deduplicates identical versions while snapshot is null', () async {
      final gateway = FakeGateway()..onRead = () => Future.value(null);
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();
      expect(gateway.reads, 1);
      await controller.onHomeChanged(5);
      expect(gateway.reads, 2);
      await controller.onHomeChanged(5);
      expect(gateway.reads, 2);
      await controller.onHomeChanged(6);
      expect(gateway.reads, 3);
    });

    test(
      'dispose during an in-flight refresh suppresses notifications and clears refreshing',
      () async {
        final gateway = FakeGateway();
        final controller = HomeController(gateway: gateway);
        var notifications = 0;
        controller.addListener(() => notifications++);
        final pending = Completer<HomeSnapshotData?>();
        gateway.onRefresh = () => pending.future;
        final refresh = controller.refresh();
        expect(controller.refreshing, isTrue);
        final countBefore = notifications;
        controller.dispose();
        pending.complete(_snapshot(1));
        await refresh;
        expect(notifications, countBefore);
        expect(controller.refreshing, isFalse);
      },
    );

    test('offline zero-shelf snapshot stays clean', () async {
      final gateway = FakeGateway()..onRead = () => Future.value(_snapshot(0));
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.snapshot?.version, 0);
      expect(controller.shelves, isEmpty);
      expect(controller.resumeItems, isEmpty);
      expect(controller.randomPick, isNull);
      expect(controller.problem, isNull);
      expect(controller.refreshing, isFalse);
    });

    test('null snapshot read is offline-clean, not an error', () async {
      final gateway = FakeGateway();
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.snapshot, isNull);
      expect(controller.shelves, isEmpty);
      expect(controller.problem, isNull);
    });

    test('null refresh result flags offline and keeps the snapshot', () async {
      final gateway = FakeGateway()..onRead = () => Future.value(_snapshot(4));
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();
      await controller.refresh();
      expect(controller.problem, HomeProblem.offline);
      expect(controller.snapshot?.version, 4);
      expect(controller.refreshing, isFalse);
    });

    test('gateway errors map to failed and PlatformException to disconnected', () async {
      final gateway = FakeGateway()..onRead = () => Future.error(StateError('boom'));
      final controller = HomeController(gateway: gateway);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.problem, HomeProblem.failed);
      gateway.onRead = () => Future.error(PlatformException(code: 'bridge'));
      await controller.load();
      expect(controller.problem, HomeProblem.disconnected);
    });
  });

  group('HomeScope', () {
    testWidgets('provides the controller to descendants', (tester) async {
      final controller = HomeController(gateway: FakeGateway());
      addTearDown(controller.dispose);
      late HomeController found;
      await tester.pumpWidget(
        _app(
          HomeScope(
            controller: controller,
            child: Builder(
              builder: (context) {
                found = HomeScope.of(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(found, same(controller));
    });
  });

  group('MusicHome remote shelves', () {
    testWidgets('renders remote shelves cleanly without provider badge and handles tap', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      HomeShelfItem? tapped;
      await _pumpHome(tester, shelves: [_shelf()], onShelfItemTap: (item) => tapped = item);
      expect(find.byType(AttributedShelfSection), findsOneWidget);
      expect(find.text('Late night drives'), findsOneWidget);
      expect(find.byType(ProviderBadge), findsNothing);
      expect(find.text('Soundwave'), findsNothing);
      expect(find.bySemanticsLabel('Provided by Soundwave'), findsNothing);
      expect(find.text('Neon palms'), findsOneWidget);
      await tester.tap(find.text('Neon palms'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tapped?.providerId, 't1');
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('hides the remote section when remoteShelves is empty', (tester) async {
      await _pumpHome(tester);
      expect(find.byType(AttributedShelfSection), findsNothing);
      expect(find.text('Soundwave'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('empty shelf shows offline hint and Manage sources shortcut', (tester) async {
      var manageTaps = 0;
      await _pumpHome(
        tester,
        shelves: [_shelf(id: 'shelf-empty', items: const [])],
        onManageSources: () => manageTaps++,
      );
      expect(find.textContaining('No catalog to show'), findsOneWidget);
      expect(find.text('Pull to refresh'), findsOneWidget);
      expect(find.text('Manage sources'), findsOneWidget);
      await tester.tap(find.text('Manage sources'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(manageTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('French copy renders on remote shelves without provider badge', (tester) async {
      final semantics = tester.ensureSemantics();
      await _pumpHome(
        tester,
        shelves: [_shelf(id: 'shelf-empty', items: const [])],
        onManageSources: () {},
        language: 'fr',
      );
      expect(find.text('Gérer les sources'), findsOneWidget);
      expect(find.text('Tirez pour actualiser'), findsOneWidget);
      expect(find.textContaining('Aucun catalogue'), findsOneWidget);
      expect(find.byType(ProviderBadge), findsNothing);
      expect(find.text('Soundwave'), findsNothing);
      expect(find.bySemanticsLabel('Fourni par Soundwave'), findsNothing);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  });

  group('ShelfDetailPage', () {
    testWidgets('loads and displays tracks without provider header, track tap ingests and plays', (
      tester,
    ) async {
      final gateway = FakeGateway()..onDetail = (_, _, _) => Future.value(_detail());
      await _pumpDetail(tester, gateway);
      expect(gateway.detailLoads, 1);
      expect(find.text('Tracks'), findsOneWidget);
      expect(find.text('Midnight drive'), findsOneWidget);
      expect(find.text('Chrome sunset'), findsOneWidget);
      expect(find.text('Provided by Soundwave'), findsNothing);
      expect(find.text('Soundwave'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('shelf-track-t1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.ingested.length, 1);
      expect(gateway.ingested.first.providerId, 't1');
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows a loading state while the detail is in flight', (tester) async {
      final gateway = FakeGateway();
      final pending = Completer<ShelfDetailData?>();
      gateway.onDetail = (_, _, _) => pending.future;
      await _pumpDetail(tester, gateway);
      expect(find.text('Loading…'), findsOneWidget);
      pending.complete(_detail());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Midnight drive'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('error state offers Retry which reloads the detail', (tester) async {
      final gateway = FakeGateway()..onDetail = (_, _, _) => Future.value(null);
      await _pumpDetail(tester, gateway);
      expect(find.text('Could not load this selection.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      gateway.onDetail = (_, _, _) => Future.value(_detail());
      await tester.tap(find.byKey(const ValueKey('shelf-detail-retry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(gateway.detailLoads, 2);
      expect(find.text('Midnight drive'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('empty detail shows the empty state', (tester) async {
      final gateway = FakeGateway()
        ..onDetail = (_, _, _) => Future.value(_detail(tracks: const []));
      await _pumpDetail(tester, gateway);
      expect(find.text('No tracks in this selection.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ingest problem surfaces an inline banner', (tester) async {
      final gateway = FakeGateway();
      gateway.onDetail = (_, _, _) => Future.value(_detail());
      gateway.onIngest = (_) => Future.value('Stream unavailable');
      await _pumpDetail(tester, gateway);
      await tester.tap(find.byKey(const ValueKey('shelf-track-t1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Stream unavailable'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('French copy renders on the detail page without provider header', (tester) async {
      final gateway = FakeGateway()..onDetail = (_, _, _) => Future.value(null);
      await _pumpDetail(tester, gateway, language: 'fr');
      expect(find.text('Impossible de charger cette sélection.'), findsOneWidget);
      expect(find.text('Réessayer'), findsOneWidget);
      gateway.onDetail = (_, _, _) => Future.value(_detail());
      await tester.tap(find.byKey(const ValueKey('shelf-detail-retry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Titres'), findsOneWidget);
      expect(find.text('Lire'), findsOneWidget);
      expect(find.text('Fourni par Soundwave'), findsNothing);
      expect(find.text('Soundwave'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('Layout guards at 2.0x text scale on 360x640', () {
    for (final (brightness, language) in [(Brightness.light, 'en'), (Brightness.dark, 'fr')]) {
      final theme = brightness == Brightness.light ? 'Zinc' : 'Graphite';

      testWidgets('Home remote shelves: $theme $language, no overflow, 48 dp targets', (
        tester,
      ) async {
        await _pumpHome(
          tester,
          shelves: [_shelf()],
          brightness: brightness,
          language: language,
          scale: 2.0,
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(BackdropFilter), findsNothing);
        final card = tester.getSize(find.byKey(const ValueKey('shelf-card-shelf-late-night-0')));
        expect(card.width >= 48, isTrue);
        expect(card.height >= 48, isTrue);
      });

      testWidgets('Home empty shelf: $theme $language, no overflow, 48 dp targets', (tester) async {
        await _pumpHome(
          tester,
          shelves: [_shelf(id: 'shelf-empty', items: const [])],
          onManageSources: () {},
          brightness: brightness,
          language: language,
          scale: 2.0,
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(BackdropFilter), findsNothing);
        final pill = tester.getSize(find.byKey(const ValueKey('manage-sources')));
        expect(pill.width >= 48, isTrue);
        expect(pill.height >= 48, isTrue);
      });

      testWidgets('ShelfDetailPage: $theme $language, no overflow, 48 dp targets', (tester) async {
        final gateway = FakeGateway()..onDetail = (_, _, _) => Future.value(_detail());
        await _pumpDetail(tester, gateway, brightness: brightness, language: language, scale: 2.0);
        expect(tester.takeException(), isNull);
        expect(find.byType(BackdropFilter), findsNothing);
        final back = tester.getSize(find.byKey(const ValueKey('shelf-detail-back')));
        expect(back.width >= 48, isTrue);
        expect(back.height >= 48, isTrue);
        final play = tester.getSize(find.byKey(const ValueKey('shelf-detail-play')));
        expect(play.width >= 48, isTrue);
        expect(play.height >= 48, isTrue);
        final row = tester.getSize(find.byKey(const ValueKey('shelf-track-t1')));
        expect(row.width >= 48, isTrue);
        expect(row.height >= 48, isTrue);
      });

      testWidgets('ShelfDetailPage error: $theme $language, Retry stays 48 dp', (tester) async {
        final gateway = FakeGateway()..onDetail = (_, _, _) => Future.value(null);
        await _pumpDetail(tester, gateway, brightness: brightness, language: language, scale: 2.0);
        expect(tester.takeException(), isNull);
        expect(find.byType(BackdropFilter), findsNothing);
        final retry = tester.getSize(find.byKey(const ValueKey('shelf-detail-retry')));
        expect(retry.width >= 48, isTrue);
        expect(retry.height >= 48, isTrue);
      });

      testWidgets('HomeStudy D multi-shelf live catalog: $theme $language, 2.0x scale', (
        tester,
      ) async {
        final shelves = [
          _shelf(
            id: 'shelf-playlists',
            title: 'Featured Playlists',
            items: [
              _item(
                'pl-1',
                kind: HomeItemKind.playlist,
                title: 'Midnight Pulse',
                subtitle: '42 tracks',
              ),
              _item(
                'pl-2',
                kind: HomeItemKind.playlist,
                title: 'Concrete Jazz',
                subtitle: '18 tracks',
              ),
              _item(
                'pl-3',
                kind: HomeItemKind.playlist,
                title: 'Night Drive',
                subtitle: '24 tracks',
              ),
            ],
          ),
          _shelf(
            id: 'shelf-tracks',
            title: 'Quick Picks',
            items: [
              _item(
                'tr-1',
                kind: HomeItemKind.track,
                title: 'Chrome Horizon',
                subtitle: 'Kavinsky',
              ),
              _item('tr-2', kind: HomeItemKind.track, title: 'Solstice', subtitle: 'Rone'),
            ],
          ),
          _shelf(
            id: 'shelf-artists',
            title: 'Artists for You',
            items: [_item('ar-1', kind: HomeItemKind.artist, title: 'Air', subtitle: 'Electronic')],
          ),
        ];
        final lead = MusicHome.resolveBannerLead(const [], shelves);
        expect(lead, isNotNull);
        expect(lead!.title, 'Midnight Pulse');
        expect(lead.providerName, 'Soundwave');

        await _pumpHome(
          tester,
          shelves: shelves,
          brightness: brightness,
          language: language,
          scale: 2.0,
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.byType(ProviderBadge), findsNothing);
        expect(find.textContaining('Soundwave'), findsNothing);
        expect(find.textContaining('SOUNDWAVE'), findsNothing);
        expect(find.text('Quick Picks'), findsOneWidget);

        // Scroll past the 2.0x banner + Quick Picks track rows to reveal the carousel.
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -450));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(ProviderBadge), findsNothing);
        expect(find.textContaining('Soundwave'), findsNothing);
        expect(find.byType(WeightedCardCarousel), findsOneWidget);
        expect(find.text('Featured Playlists'), findsOneWidget);
      });

      testWidgets('RemoteDetailFlow: $theme $language, inline top bar and 2.0x scale', (
        tester,
      ) async {
        final gateway = FakeGateway()..onDetail = (_, _, _) => Future.value(_detail());
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);
        var exited = false;
        await tester.pumpWidget(
          _app(
            RemoteDetailFlow(
              request: const RemoteDetailRequest(
                pluginId: 'plug.soundwave',
                providerId: 'alb-1',
                kind: HomeItemKind.album,
                title: 'City Lights',
                subtitle: 'Solstice',
                providerName: 'Soundwave',
              ),
              gateway: gateway,
              header: 64,
              current: null,
              playing: false,
              localTracks: const [],
              favoriteLocal: (_) => null,
              onExit: () => exited = true,
              showInlineTopBar: true,
              builder: (page, _) => page ?? const SizedBox.shrink(),
            ),
            brightness: brightness,
            language: language,
            scale: 2.0,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.textContaining('Soundwave'), findsNothing);
        expect(find.textContaining('SOUNDWAVE'), findsNothing);
        expect(find.byType(DestinationDetail), findsOneWidget);
        expect(find.text('Midnight drive'), findsOneWidget);
        await tester.tap(find.text('Midnight drive'));
        await tester.pumpAndSettle();
        expect(gateway.ingested.length, 1);
        expect(gateway.ingested.first.providerId, 't1');
        expect(exited, isFalse);
      });
    }

    test('resolveBannerLead skips remote items already present in local On repeat tracks', () {
      final shelves = [
        _shelf(
          id: 'shelf-picks',
          title: 'Quick picks',
          items: [
            _item(
              'tr-1',
              kind: HomeItemKind.track,
              title: 'Midnight Pulse',
              subtitle: 'Kavinsky',
              artworkAsset: 'media:remote:0123456789abcdef0123456789abcdef',
            ),
            _item(
              'tr-2',
              kind: HomeItemKind.track,
              title: 'Solstice',
              subtitle: 'Rone',
              artworkAsset: 'media:remote:fedcba9876543210fedcba9876543210',
            ),
          ],
        ),
        _shelf(
          id: 'shelf-albums',
          title: 'Albums',
          items: [
            _item(
              'alb-1',
              kind: HomeItemKind.album,
              title: 'Neon Nights',
              subtitle: 'Lina Mora',
              artworkAsset: 'media:remote:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            ),
          ],
        ),
      ];
      final local = [
        Track(id: 'local-1', title: 'Midnight Pulse', artist: 'Kavinsky', liked: false),
      ];
      final lead = MusicHome.resolveBannerLead(local, shelves);
      expect(lead, isNotNull);
      expect(lead!.title, 'Solstice');
    });

    test('resolveBannerLead never falls back to providerName for subtitle', () {
      final shelves = [
        AttributedHomeShelf(
          id: 'shelf-1',
          pluginId: 'org.vehicoule.ytm',
          providerName: 'YouTube Music',
          title: 'Featured Playlists',
          items: [
            const HomeShelfItem(
              pluginId: 'org.vehicoule.ytm',
              providerId: 'pl-1',
              kind: HomeItemKind.playlist,
              title: 'Winter Mix',
              subtitle: 'YouTube Music',
            ),
            const HomeShelfItem(
              pluginId: 'org.vehicoule.ytm',
              providerId: 'pl-2',
              kind: HomeItemKind.playlist,
              title: 'Summer Mix',
              subtitle: null,
            ),
          ],
        ),
        AttributedHomeShelf(
          id: 'shelf-2',
          pluginId: 'org.vehicoule.ytm',
          providerName: 'YouTube Music',
          title: 'Quick Picks',
          items: [
            const HomeShelfItem(
              pluginId: 'org.vehicoule.ytm',
              providerId: 'tr-1',
              kind: HomeItemKind.track,
              title: 'Song A',
              subtitle: null,
            ),
          ],
        ),
      ];
      final lead = MusicHome.resolveBannerLead(const [], shelves);
      expect(lead, isNotNull);
      expect(lead!.subtitle, isEmpty);
      expect(lead.providerName, 'YouTube Music');
    });

    testWidgets(
      'remoteFeatured deduplicates local On repeat tracks, hides provider mentions, and clears Listen pill',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await loadPlayerFonts(tester);

        const longSubtitle =
            'Daft Punk, Pharrell Williams, Nile Rodgers · Random Access Memories Deluxe';
        final shelves = [
          AttributedHomeShelf(
            id: 'shelf-playlists',
            pluginId: 'org.vehicoule.ytm',
            providerName: 'YouTube Music',
            title: 'For You Mixes',
            items: const [
              HomeShelfItem(
                pluginId: 'org.vehicoule.ytm',
                providerId: 'pl-hero',
                kind: HomeItemKind.playlist,
                title: 'Late Night Synth',
                subtitle: longSubtitle,
              ),
              HomeShelfItem(
                pluginId: 'org.vehicoule.ytm',
                providerId: 'pl-2',
                kind: HomeItemKind.playlist,
                title: 'Concrete Jazz',
                subtitle: 'YouTube Music',
              ),
              HomeShelfItem(
                pluginId: 'org.vehicoule.ytm',
                providerId: 'pl-3',
                kind: HomeItemKind.playlist,
                title: 'Velvet Mornings',
                subtitle: 'Curated',
              ),
            ],
          ),
          AttributedHomeShelf(
            id: 'shelf-tracks',
            pluginId: 'org.vehicoule.ytm',
            providerName: 'YouTube Music',
            title: 'Quick Picks',
            items: const [
              HomeShelfItem(
                pluginId: 'org.vehicoule.ytm',
                providerId: 'tr-dup',
                kind: HomeItemKind.track,
                title: 'Midnight Pulse',
                subtitle: 'Kavinsky',
              ),
              HomeShelfItem(
                pluginId: 'org.vehicoule.ytm',
                providerId: 'tr-fresh',
                kind: HomeItemKind.track,
                title: 'Solstice',
                subtitle: null,
              ),
            ],
          ),
        ];

        final localTracks = [
          Track(id: 'local-1', title: 'Midnight Pulse', artist: 'Kavinsky', liked: false),
        ];

        final scroll = ScrollController();
        final progress = BannerProgress(const AlwaysStoppedAnimation(0.0), featured: true);
        addTearDown(() {
          scroll.dispose();
          progress.dispose();
        });

        await tester.pumpWidget(
          _app(
            MusicHome(
              scroll: scroll,
              progress: progress,
              header: 64,
              bannerHeight: 320,
              tracks: localTracks,
              current: null,
              playing: false,
              play: (_) => () {},
              favorite: (_) => () {},
              remoteShelves: shelves,
              onShelfItemTap: (_) {},
            ),
            size: const Size(400, 1200),
          ),
        );
        await tester.pumpAndSettle();

        // Zero provider mentions or badges anywhere on Home.
        expect(find.byType(ProviderBadge), findsNothing);
        expect(find.textContaining('YouTube Music'), findsNothing);
        expect(find.textContaining('YOUTUBE MUSIC'), findsNothing);
        expect(find.text('A NEW FIND'), findsOneWidget);

        // Local track in On repeat is NOT duplicated in Quick Picks below.
        expect(find.text('Midnight Pulse'), findsOneWidget);
        expect(find.text('Solstice'), findsOneWidget);

        // Long banner subtitle stays strictly left of the floating Listen pill.
        final subtitleRect = tester.getRect(find.text(longSubtitle));
        final listenRect = tester.getRect(find.text('Listen'));
        expect(subtitleRect.right, lessThan(listenRect.left));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
