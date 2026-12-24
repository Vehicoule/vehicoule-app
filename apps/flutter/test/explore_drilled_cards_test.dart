import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/explore/explore_flow.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/host_catalog_gateway.dart';
import 'package:vehicoule/explore/host_catalog_source.dart';
import 'package:vehicoule/music/destination_detail.dart';
import 'package:vehicoule/music/media_card.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

const _ytm = 'org.vehicoule.ytm';
const _categoryId = 'host-nav-1-0';
const _categoryParams = 'agIQBA_chill';

typedef _ProviderCall = ({String pluginId, String providerId});

final class _FakeGateway implements HostExploreCatalogGateway {
  List<HostCatalogShelf> home = const [];
  List<HostCatalogShelf> moodsGenres = const [];
  HostCatalogCategoryPage? categoryPage;
  final List<String> categoryParams = [];
  final List<_ProviderCall> albumCalls = [];
  final List<_ProviderCall> artistCalls = [];
  final List<_ProviderCall> playlistCalls = [];
  final albumCompleter = Completer<HostCatalogDetail?>();
  final artistCompleter = Completer<HostCatalogDetail?>();

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async => home;

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) {
    albumCalls.add((pluginId: pluginId, providerId: providerId));
    return albumCompleter.future;
  }

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) {
    artistCalls.add((pluginId: pluginId, providerId: providerId));
    return artistCompleter.future;
  }

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) {
    playlistCalls.add((pluginId: pluginId, providerId: providerId));
    return Future.value(null);
  }

  @override
  Future<List<HostCatalogShelf>> loadCatalogExplore() async => const [];

  @override
  Future<List<HostCatalogShelf>> loadCatalogMoodsGenres() async => moodsGenres;

  @override
  Future<HostCatalogCategoryPage?> loadCatalogCategory(
    String pluginId,
    String params, {
    String? continuation,
  }) async {
    categoryParams.add(params);
    return categoryPage;
  }
}

HostCatalogItem _item(
  String providerId,
  String title, {
  HostCatalogItemKind kind = HostCatalogItemKind.track,
  String? subtitle,
}) => HostCatalogItem(
  pluginId: _ytm,
  providerId: providerId,
  providerName: 'YouTube Music',
  title: title,
  kind: kind,
  subtitle: subtitle,
);

HostCatalogShelf _shelf(
  String title,
  List<HostCatalogItem> items, {
  List<HostCatalogNavButton> buttons = const [],
}) => HostCatalogShelf(
  pluginId: _ytm,
  providerId: 'shelf:$title',
  providerName: 'YouTube Music',
  title: title,
  items: items,
  buttons: buttons,
);

_FakeGateway _gateway() => _FakeGateway()
  ..home = [
    _shelf('Quick picks', [_item('HOME1', 'Home Song', subtitle: 'Home Artist')]),
  ]
  ..moodsGenres = [
    _shelf(
      'Moods',
      const [],
      buttons: const [
        HostCatalogNavButton(
          label: 'Chill',
          browseId: 'FEmusic_moods_and_genres_category',
          params: _categoryParams,
        ),
      ],
    ),
  ]
  ..categoryPage = HostCatalogCategoryPage(
    pluginId: _ytm,
    providerName: 'YouTube Music',
    title: 'Chill',
    shelves: [
      _shelf('Chill tracks', [_item('TR9', 'Drilled Song', subtitle: 'Track Artist')]),
      _shelf('Chill collections', [
        _item('AL9', 'Drilled Album', kind: HostCatalogItemKind.album, subtitle: 'Album Artist'),
        _item('AR9', 'Drilled Artist', kind: HostCatalogItemKind.artist),
      ]),
    ],
  );

Future<void> _mountFlow(
  WidgetTester tester,
  HostExploreCatalogSource source,
  _FakeGateway gateway,
  List<String> played,
) async {
  await tester.binding.setSurfaceSize(const Size(412, 890));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.light),
      locale: const Locale('en'),
      supportedLocales: const [Locale('fr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: DefaultAssetBundle(
        bundle: ArtworkBundle(),
        child: Scaffold(
          body: ExploreFlow(
            builder: (navigator, bar) => Column(
              children: [
                if (bar != null) const Text('topbar'),
                Expanded(child: navigator),
              ],
            ),
            header: 0,
            isActive: () => true,
            tracks: const [],
            current: null,
            playing: false,
            play: (track) =>
                () => played.add(track.id),
            favorite: (_) => () {},
            catalogSource: source,
            hostGateway: gateway,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 40; attempt++) {
    if (finder.hitTestable().evaluate().isNotEmpty) return;
    final scrollView = tester.widget<CustomScrollView>(find.byType(CustomScrollView).last);
    final position = scrollView.controller!.position;
    if (position.pixels >= position.maxScrollExtent) break;
    scrollView.controller!.jumpTo(
      (position.pixels + 220).clamp(position.minScrollExtent, position.maxScrollExtent),
    );
    await tester.pump();
  }
  expect(finder.hitTestable(), findsOneWidget);
}

Future<void> _openCategory(WidgetTester tester, _FakeGateway gateway) async {
  final chip = find.byKey(const ValueKey('explore-category-$_categoryId'));
  await _scrollTo(tester, chip);
  await tester.tap(chip.hitTestable());
  await tester.pumpAndSettle();
  expect(gateway.categoryParams, [_categoryParams]);
}

Finder _cardTapTarget(String shelf, String providerId) {
  final id = '$_ytm:$providerId';
  final card = find.byWidgetPredicate(
    (widget) =>
        widget is MediaCard &&
        widget.item.pressIdentity == (shelf, _categoryId, ExploreRegion.world, id),
  );
  return find.descendant(of: card, matching: find.byType(InkWell));
}

Future<void> _tapCard(WidgetTester tester, String shelf, String providerId) async {
  final target = _cardTapTarget(shelf, providerId);
  await _scrollTo(tester, target);
  await tester.tap(target.hitTestable());
  await tester.pump();
}

HostCatalogDetail _detail(String providerId, String title, String trackId, String trackTitle) =>
    HostCatalogDetail(
      pluginId: _ytm,
      providerId: providerId,
      providerName: 'YouTube Music',
      title: title,
      tracks: [_item(trackId, trackTitle, subtitle: 'Detail Artist')],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('drilled track card plays its track without opening a parent collection', (
    tester,
  ) async {
    final gateway = _gateway();
    final source = HostExploreCatalogSource(gateway);
    await source.load();
    final played = <String>[];
    await _mountFlow(tester, source, gateway, played);
    await _openCategory(tester, gateway);

    await _tapCard(tester, 'category-album', 'TR9');
    await tester.pumpAndSettle();

    expect(played, ['$_ytm:TR9']);
    expect(find.byType(DestinationDetail), findsNothing);
    expect(gateway.albumCalls, isEmpty);
    expect(gateway.artistCalls, isEmpty);
    expect(gateway.playlistCalls, isEmpty);
  });

  testWidgets('drilled album card keeps its entity and exact provider ref', (tester) async {
    final gateway = _gateway();
    final source = HostExploreCatalogSource(gateway);
    await source.load();
    await _mountFlow(tester, source, gateway, <String>[]);
    await _openCategory(tester, gateway);

    await _tapCard(tester, 'category-album', 'AL9');

    expect(gateway.albumCalls, [(pluginId: _ytm, providerId: 'AL9')]);
    expect(gateway.artistCalls, isEmpty);
    var detail = tester.widget<DestinationDetail>(find.byType(DestinationDetail));
    expect(detail.destination.id, '$_ytm:AL9');
    expect(detail.destination.title, 'Drilled Album');

    gateway.albumCompleter.complete(_detail('AL9', 'Drilled Album Detail', 'AL9-TR', 'Album Song'));
    await tester.pumpAndSettle();

    detail = tester.widget<DestinationDetail>(find.byType(DestinationDetail));
    expect(detail.destination.title, 'Drilled Album Detail');
    expect(detail.tracks.map((track) => track.id), ['$_ytm:AL9-TR']);
    expect(source.remoteRefForTrack('$_ytm:AL9-TR'), (pluginId: _ytm, providerId: 'AL9-TR'));
  });

  testWidgets('drilled artist card keeps its entity and exact provider ref', (tester) async {
    final gateway = _gateway();
    final source = HostExploreCatalogSource(gateway);
    await source.load();
    await _mountFlow(tester, source, gateway, <String>[]);
    await _openCategory(tester, gateway);

    await _tapCard(tester, 'category-artist', 'AR9');

    expect(gateway.artistCalls, [(pluginId: _ytm, providerId: 'AR9')]);
    expect(gateway.albumCalls, isEmpty);
    var detail = tester.widget<DestinationDetail>(find.byType(DestinationDetail));
    expect(detail.destination.id, '$_ytm:AR9');
    expect(detail.destination.title, 'Drilled Artist');

    gateway.artistCompleter.complete(
      _detail('AR9', 'Drilled Artist Detail', 'AR9-TR', 'Artist Song'),
    );
    await tester.pumpAndSettle();

    detail = tester.widget<DestinationDetail>(find.byType(DestinationDetail));
    expect(detail.destination.title, 'Drilled Artist Detail');
    expect(detail.tracks.map((track) => track.id), ['$_ytm:AR9-TR']);
    expect(source.remoteRefForTrack('$_ytm:AR9-TR'), (pluginId: _ytm, providerId: 'AR9-TR'));
  });
}
