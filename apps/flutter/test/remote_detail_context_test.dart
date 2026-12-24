import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/home/home_models.dart';
import 'package:vehicoule/home/remote_detail_view.dart';
import 'package:vehicoule/home/shelf_detail_page.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

class _ContextGateway implements HomeCatalogGateway, RemoteDetailContextGateway {
  _ContextGateway(this.detail);

  ShelfDetailData? detail;
  final List<HomeShelfItem> singlePlays = [];
  final List<({HomeShelfItem item, List<HomeShelfItem> context})> contextPlays = [];

  @override
  Future<HomeSnapshotData?> readHomeSnapshot() async => null;

  @override
  Future<HomeSnapshotData?> refreshHome() async => null;

  @override
  Future<ShelfDetailData?> loadShelfDetail(
    String pluginId,
    String providerId,
    HomeItemKind kind,
  ) async => detail;

  @override
  Future<String?> ingestAndPlayTrack(HomeShelfItem item) async {
    singlePlays.add(item);
    return null;
  }

  @override
  Future<String?> ingestAndPlayTrackInContext(
    HomeShelfItem item,
    List<HomeShelfItem> orderedContext,
  ) async {
    contextPlays.add((item: item, context: List<HomeShelfItem>.of(orderedContext)));
    return null;
  }
}

class _PlainGateway implements HomeCatalogGateway {
  _PlainGateway(this.detail);

  ShelfDetailData? detail;
  final List<HomeShelfItem> singlePlays = [];

  @override
  Future<HomeSnapshotData?> readHomeSnapshot() async => null;

  @override
  Future<HomeSnapshotData?> refreshHome() async => null;

  @override
  Future<ShelfDetailData?> loadShelfDetail(
    String pluginId,
    String providerId,
    HomeItemKind kind,
  ) async => detail;

  @override
  Future<String?> ingestAndPlayTrack(HomeShelfItem item) async {
    singlePlays.add(item);
    return null;
  }
}

HomeShelfItem _item(String providerId, String title) => HomeShelfItem(
  pluginId: 'plug-soundwave',
  providerId: providerId,
  kind: HomeItemKind.track,
  title: title,
  subtitle: 'Lina Mora',
);

ShelfDetailData _detail(List<HomeShelfItem> tracks) => ShelfDetailData(
  pluginId: 'plug-soundwave',
  providerId: 'alb-1',
  providerName: 'Soundwave',
  kind: HomeItemKind.album,
  title: 'Neon palms',
  subtitle: 'Lina Mora',
  tracks: tracks,
);

Widget _app(Widget child, {Size size = const Size(360, 640)}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: playerTheme(Brightness.light),
  locale: const Locale('en'),
  supportedLocales: const [Locale('en'), Locale('fr')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  home: MediaQuery(
    data: MediaQueryData(
      size: size,
      padding: const EdgeInsets.only(top: 44, bottom: 24),
      devicePixelRatio: 3,
    ),
    child: DefaultAssetBundle(
      bundle: ArtworkBundle(),
      child: Scaffold(body: child),
    ),
  ),
);

Future<void> _pumpRemoteDetail(
  WidgetTester tester,
  HomeCatalogGateway gateway, {
  bool inlineTopBar = false,
  Size size = const Size(360, 640),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  await tester.pumpWidget(
    _app(
      RemoteDetailFlow(
        request: const RemoteDetailRequest(
          pluginId: 'plug-soundwave',
          providerId: 'alb-1',
          kind: HomeItemKind.album,
          title: 'Neon palms',
          subtitle: 'Lina Mora',
          providerName: 'Soundwave',
        ),
        gateway: gateway,
        header: 64,
        current: null,
        playing: false,
        localTracks: const [],
        favoriteLocal: (_) => null,
        onExit: () {},
        showInlineTopBar: inlineTopBar,
        builder: (page, _) => page ?? const SizedBox.shrink(),
      ),
      size: size,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpShelfDetail(WidgetTester tester, HomeCatalogGateway gateway) async {
  await tester.binding.setSurfaceSize(const Size(360, 640));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  await tester.pumpWidget(
    _app(
      ShelfDetailPage(
        gateway: gateway,
        pluginId: 'plug-soundwave',
        providerId: 'alb-1',
        kind: HomeItemKind.album,
        title: 'Neon palms',
        subtitle: 'Lina Mora',
        providerName: 'Soundwave',
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  group('remoteDetailContextSuffix', () {
    test('returns the tapped occurrence and following rows in display order', () {
      final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta'), _item('t3', 'Gamma')];
      final suffix = remoteDetailContextSuffix(rows, 1);
      expect(suffix, hasLength(2));
      expect(identical(suffix[0], rows[1]), isTrue);
      expect(identical(suffix[1], rows[2]), isTrue);
    });

    test('preserves duplicate occurrences as distinct entries', () {
      final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta'), _item('t1', 'Alpha')];
      final suffix = remoteDetailContextSuffix(rows, 0);
      expect(suffix, hasLength(3));
      expect(identical(suffix[0], rows[0]), isTrue);
      expect(identical(suffix[1], rows[1]), isTrue);
      expect(identical(suffix[2], rows[2]), isTrue);
    });

    test('bounds the context to the tapped row plus fifty following rows', () {
      final rows = [for (var i = 0; i < 120; i++) _item('t$i', 'Track $i')];
      expect(remoteDetailContextSuffix(rows, 0), hasLength(51));
      expect(remoteDetailContextSuffix(rows, 69), hasLength(51));
      expect(remoteDetailContextSuffix(rows, 100), hasLength(20));
      expect(remoteDetailContextSuffix(rows, 119), hasLength(1));
    });

    test('rejects an out-of-range tapped index', () {
      final rows = [_item('t1', 'Alpha')];
      expect(() => remoteDetailContextSuffix(rows, -1), throwsArgumentError);
      expect(() => remoteDetailContextSuffix(rows, 1), throwsArgumentError);
    });
  });

  group('ingestRemoteDetailTrack', () {
    test('hands the ordered context to capable gateways', () async {
      final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta')];
      final gateway = _ContextGateway(null);
      final problem = await ingestRemoteDetailTrack(gateway, rows[0], rows);
      expect(problem, isNull);
      expect(gateway.contextPlays, hasLength(1));
      expect(identical(gateway.contextPlays.single.item, rows[0]), isTrue);
      expect(gateway.contextPlays.single.context, hasLength(2));
      expect(identical(gateway.contextPlays.single.context[0], rows[0]), isTrue);
      expect(identical(gateway.contextPlays.single.context[1], rows[1]), isTrue);
      expect(gateway.singlePlays, isEmpty);
    });

    test('falls back to single-track play when the context is null', () async {
      final rows = [_item('t1', 'Alpha')];
      final gateway = _ContextGateway(null);
      await ingestRemoteDetailTrack(gateway, rows[0], null);
      expect(gateway.singlePlays, hasLength(1));
      expect(identical(gateway.singlePlays.single, rows[0]), isTrue);
      expect(gateway.contextPlays, isEmpty);
    });

    test('falls back to single-track play when the gateway lacks the capability', () async {
      final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta')];
      final gateway = _PlainGateway(null);
      await ingestRemoteDetailTrack(gateway, rows[0], rows);
      expect(gateway.singlePlays, hasLength(1));
      expect(identical(gateway.singlePlays.single, rows[0]), isTrue);
    });
  });

  group('RemoteDetailFlow ordered context', () {
    testWidgets('row tap hands the occurrence-accurate context with duplicates', (tester) async {
      final rows = [
        _item('t1', 'Alpha'),
        _item('t2', 'Beta'),
        _item('t1', 'Alpha'),
        _item('t3', 'Gamma'),
      ];
      final gateway = _ContextGateway(_detail(rows));
      await _pumpRemoteDetail(tester, gateway, size: const Size(360, 1200));

      // Tap the SECOND occurrence of the duplicated track (row index 2).
      await tester.tap(find.text('Alpha').at(1));
      await tester.pumpAndSettle();

      expect(gateway.contextPlays, hasLength(1));
      final call = gateway.contextPlays.single;
      expect(identical(call.item, rows[2]), isTrue);
      expect(call.context, hasLength(2));
      expect(identical(call.context[0], rows[2]), isTrue);
      expect(identical(call.context[1], rows[3]), isTrue);
      expect(gateway.singlePlays, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('row tap keeps later duplicate occurrences in the context', (tester) async {
      final rows = [
        _item('t1', 'Alpha'),
        _item('t2', 'Beta'),
        _item('t1', 'Alpha'),
        _item('t3', 'Gamma'),
      ];
      final gateway = _ContextGateway(_detail(rows));
      await _pumpRemoteDetail(tester, gateway, size: const Size(360, 1200));

      await tester.tap(find.text('Beta'));
      await tester.pumpAndSettle();

      expect(gateway.contextPlays, hasLength(1));
      final call = gateway.contextPlays.single;
      expect(identical(call.item, rows[1]), isTrue);
      expect(call.context, hasLength(3));
      expect(identical(call.context[0], rows[1]), isTrue);
      expect(identical(call.context[1], rows[2]), isTrue);
      expect(identical(call.context[2], rows[3]), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('row tap bounds the context to fifty following rows', (tester) async {
      final rows = [for (var i = 0; i < 55; i++) _item('t$i', 'Track $i')];
      final gateway = _ContextGateway(_detail(rows));
      await _pumpRemoteDetail(tester, gateway);

      await tester.tap(find.text('Track 0'));
      await tester.pumpAndSettle();

      expect(gateway.contextPlays, hasLength(1));
      final call = gateway.contextPlays.single;
      expect(identical(call.item, rows[0]), isTrue);
      expect(call.context, hasLength(51));
      expect(identical(call.context.first, rows[0]), isTrue);
      expect(identical(call.context.last, rows[50]), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('top-bar play hands the context from the first row', (tester) async {
      final rows = [for (var i = 0; i < 4; i++) _item('t$i', 'Track $i')];
      final gateway = _ContextGateway(_detail(rows));
      await _pumpRemoteDetail(tester, gateway, inlineTopBar: true);

      await tester.tap(find.byKey(const ValueKey('top-bar-play')));
      await tester.pumpAndSettle();

      expect(gateway.contextPlays, hasLength(1));
      final call = gateway.contextPlays.single;
      expect(identical(call.item, rows[0]), isTrue);
      expect(call.context, hasLength(4));
      expect(identical(call.context.first, rows[0]), isTrue);
      expect(identical(call.context.last, rows[3]), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('gateways without the capability keep single-track play', (tester) async {
      final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta')];
      final gateway = _PlainGateway(_detail(rows));
      await _pumpRemoteDetail(tester, gateway, size: const Size(360, 1200));

      await tester.tap(find.text('Beta'));
      await tester.pumpAndSettle();

      expect(gateway.singlePlays, hasLength(1));
      expect(identical(gateway.singlePlays.single, rows[1]), isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('ShelfDetailPage ordered context', () {
    testWidgets('row tap hands the suffix from the tapped row', (tester) async {
      final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta'), _item('t3', 'Gamma')];
      final gateway = _ContextGateway(_detail(rows));
      await _pumpShelfDetail(tester, gateway);

      await tester.tap(find.byKey(const ValueKey('shelf-track-t2')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(gateway.contextPlays, hasLength(1));
      final call = gateway.contextPlays.single;
      expect(identical(call.item, rows[1]), isTrue);
      expect(call.context, hasLength(2));
      expect(identical(call.context[0], rows[1]), isTrue);
      expect(identical(call.context[1], rows[2]), isTrue);
      expect(gateway.singlePlays, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('play pill hands the context from the first row', (tester) async {
      final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta'), _item('t3', 'Gamma')];
      final gateway = _ContextGateway(_detail(rows));
      await _pumpShelfDetail(tester, gateway);

      await tester.tap(find.byKey(const ValueKey('shelf-detail-play')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(gateway.contextPlays, hasLength(1));
      final call = gateway.contextPlays.single;
      expect(identical(call.item, rows[0]), isTrue);
      expect(call.context, hasLength(3));
      expect(identical(call.context.first, rows[0]), isTrue);
      expect(identical(call.context.last, rows[2]), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('row tap bounds the context to fifty following rows', (tester) async {
      final rows = [for (var i = 0; i < 55; i++) _item('t$i', 'Track $i')];
      final gateway = _ContextGateway(_detail(rows));
      await _pumpShelfDetail(tester, gateway);

      await tester.tap(find.byKey(const ValueKey('shelf-track-t0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(gateway.contextPlays, hasLength(1));
      final call = gateway.contextPlays.single;
      expect(call.context, hasLength(51));
      expect(identical(call.context.first, rows[0]), isTrue);
      expect(identical(call.context.last, rows[50]), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('gateways without the capability keep single-track play', (tester) async {
      final rows = [_item('t1', 'Alpha'), _item('t2', 'Beta')];
      final gateway = _PlainGateway(_detail(rows));
      await _pumpShelfDetail(tester, gateway);

      await tester.tap(find.byKey(const ValueKey('shelf-track-t2')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(gateway.singlePlays, hasLength(1));
      expect(identical(gateway.singlePlays.single, rows[1]), isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
