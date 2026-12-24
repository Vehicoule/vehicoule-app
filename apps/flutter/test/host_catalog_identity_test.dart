import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/host_catalog_gateway.dart';
import 'package:vehicoule/explore/host_catalog_source.dart';

// Regression tests for drill-down identity in HostExploreCatalogSource:
// real album/artist/playlist rows must keep their exact provider refs, track
// cards must stay playable, and no synthetic identity (track id or display
// name) may ever resolve as a parent collection browse ref.

const _ytm = 'org.vehicoule.ytm';

final class _FakeGateway implements HostExploreGateway {
  _FakeGateway({this.shelves = const []});

  List<HostCatalogShelf> shelves;

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async => shelves;

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) async => null;

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) async => null;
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

HostCatalogShelf _shelf(String title, List<HostCatalogItem> items) => HostCatalogShelf(
  pluginId: _ytm,
  providerId: 'shelf:$title',
  providerName: 'YouTube Music',
  title: title,
  items: items,
);

HostCatalogCategoryPage _categoryPage(List<HostCatalogShelf> shelves) => HostCatalogCategoryPage(
  pluginId: _ytm,
  providerName: 'YouTube Music',
  title: 'Chill',
  shelves: shelves,
);

void main() {
  group('drill-down ref identity', () {
    test('drilled track and collection refs survive catalog rebuilds', () async {
      final gateway = _FakeGateway(
        shelves: [
          _shelf('Quick picks', [_item('TR1', 'Home Song', subtitle: 'Home Artist')]),
          _shelf('Albums', [
            _item('AL1', 'Home Album', kind: HostCatalogItemKind.album, subtitle: 'Home Artist'),
          ]),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();
      source.build(const []);

      final page = _categoryPage([
        _shelf('Chill tracks', [_item('TR9', 'Drilled Song', subtitle: 'Drilled Artist')]),
        _shelf('Chill collections', [
          _item('AL9', 'Drilled Album', kind: HostCatalogItemKind.album),
          _item('PL9', 'Drilled Playlist', kind: HostCatalogItemKind.playlist),
          _item('AR9', 'Drilled Artist', kind: HostCatalogItemKind.artist),
        ]),
      ]);
      source.categoryFromPage(page, categoryId: 'c1', kind: ExploreCategoryKind.mood);

      // Sanity: drilled refs resolve before any rebuild.
      expect(source.remoteRefForTrack('$_ytm:TR9'), (pluginId: _ytm, providerId: 'TR9'));
      expect(source.remoteRefForCollection('$_ytm:AL9')?.kind, HostCatalogItemKind.album);

      // CachedExploreRepository re-runs build() whenever the track list
      // changes (e.g. after playing a drilled track ingests it into the
      // library). Drilled refs must survive that rebuild.
      source.build(const []);

      expect(source.remoteRefForTrack('$_ytm:TR9'), (pluginId: _ytm, providerId: 'TR9'));
      expect(source.remoteRefForCollection('$_ytm:AL9'), (
        pluginId: _ytm,
        providerId: 'AL9',
        kind: HostCatalogItemKind.album,
        providerName: 'YouTube Music',
      ));
      expect(source.remoteRefForCollection('$_ytm:PL9')?.kind, HostCatalogItemKind.playlist);
      expect(source.remoteRefForCollection('$_ytm:AR9')?.kind, HostCatalogItemKind.artist);
      expect(source.remoteRefForCollection('$_ytm:AR9')?.providerId, 'AR9');

      // Home refs stay exact across the same rebuild.
      expect(source.remoteRefForTrack('$_ytm:TR1'), (pluginId: _ytm, providerId: 'TR1'));
      expect(source.remoteRefForCollection('$_ytm:AL1')?.kind, HostCatalogItemKind.album);

      // Identity separation holds before and after rebuilds: a drilled track
      // is never a collection browse ref and a drilled collection is never a
      // track ref.
      expect(source.remoteRefForCollection('$_ytm:TR9'), isNull);
      expect(source.remoteRefForTrack('$_ytm:AL9'), isNull);
      expect(source.remoteRefForTrack('$_ytm:PL9'), isNull);
      expect(source.remoteRefForTrack('$_ytm:AR9'), isNull);
    });

    test('drilled refs also survive a home reload plus rebuild', () async {
      final gateway = _FakeGateway();
      final source = HostExploreCatalogSource(gateway);
      await source.load();
      source.build(const []);

      final page = _categoryPage([
        _shelf('Chill tracks', [_item('TR9', 'Drilled Song', subtitle: 'Drilled Artist')]),
        _shelf('Chill collections', [
          _item('AL9', 'Drilled Album', kind: HostCatalogItemKind.album),
        ]),
      ]);
      source.categoryFromPage(page, categoryId: 'c1', kind: ExploreCategoryKind.mood);

      // A forced home reload supersedes the shelves but the drilled page kept
      // on screen still shows the same content, so its refs must stay exact.
      gateway.shelves = [
        _shelf('Quick picks', [_item('TR2', 'Other Song', subtitle: 'Other Artist')]),
      ];
      await source.load();
      source.build(const []);

      expect(source.remoteRefForTrack('$_ytm:TR9'), (pluginId: _ytm, providerId: 'TR9'));
      expect(source.remoteRefForCollection('$_ytm:AL9')?.kind, HostCatalogItemKind.album);
      expect(source.remoteRefForTrack('$_ytm:TR2'), (pluginId: _ytm, providerId: 'TR2'));
    });

    test('drilled track cards remain playable after a catalog rebuild', () async {
      final source = HostExploreCatalogSource(_FakeGateway());
      await source.load();
      source.build(const []);

      final page = _categoryPage([
        _shelf('Chill tracks', [_item('TR9', 'Drilled Song', subtitle: 'Drilled Artist')]),
      ]);
      final category = source.categoryFromPage(
        page,
        categoryId: 'c1',
        kind: ExploreCategoryKind.mood,
      );

      // The track card keeps the real track id and a lead track.
      final card = category.albums.single;
      expect(card.id, '$_ytm:TR9');
      expect(card.leadTrack, isNotNull);

      source.build(const []);

      // The shells resolve playback through remoteRefForTrack; both the card
      // id and the embedded track id must still resolve to the exact ref.
      expect(source.remoteRefForTrack(card.id), (pluginId: _ytm, providerId: 'TR9'));
      expect(source.remoteRefForTrack(card.leadTrack!.id), (pluginId: _ytm, providerId: 'TR9'));
      // ...and the card must never resolve as a collection browse ref.
      expect(source.remoteRefForCollection(card.id), isNull);
    });
  });

  group('real artist rows keep provider refs', () {
    test('real artist row wins over a same-name track subtitle in drill-down pages', () async {
      final source = HostExploreCatalogSource(_FakeGateway());
      final page = _categoryPage([
        _shelf('Chill tracks', [_item('TR1', 'Song One', subtitle: 'Artist One')]),
        _shelf('Chill artists', [_item('AR1', 'Artist One', kind: HostCatalogItemKind.artist)]),
      ]);

      final category = source.categoryFromPage(
        page,
        categoryId: 'c1',
        kind: ExploreCategoryKind.mood,
      );

      // List completeness: exactly one 'Artist One' row survives...
      final named = category.artists.where((a) => a.name == 'Artist One').toList();
      expect(named, hasLength(1));
      // ...and it carries the real provider ref, not a synthetic display-name
      // identity. The real row must never be dropped by the synthetic dedup.
      expect(named.single.id, '$_ytm:AR1');
      expect(source.remoteRefForCollection(named.single.id), (
        pluginId: _ytm,
        providerId: 'AR1',
        kind: HostCatalogItemKind.artist,
        providerName: 'YouTube Music',
      ));
    });

    test('real artist row wins over a same-name track subtitle in home shelves', () async {
      final gateway = _FakeGateway(
        shelves: [
          _shelf('Chill mix', [
            _item('TR1', 'Song One', subtitle: 'Artist One'),
            _item('AR1', 'Artist One', kind: HostCatalogItemKind.artist),
          ]),
        ],
      );
      final source = HostExploreCatalogSource(gateway);
      await source.load();

      final catalog = source.build(const []);

      final category = catalog.categories.single;
      final named = category.artists.where((a) => a.name == 'Artist One').toList();
      expect(named, hasLength(1));
      expect(named.single.id, '$_ytm:AR1');
      expect(source.remoteRefForCollection('$_ytm:AR1')?.kind, HostCatalogItemKind.artist);
      // The track itself is still listed and playable.
      expect(category.tracks.map((t) => t.id), contains('$_ytm:TR1'));
      expect(source.remoteRefForTrack('$_ytm:TR1'), (pluginId: _ytm, providerId: 'TR1'));
    });

    test('real artist row is not duplicated when it precedes the track', () async {
      final source = HostExploreCatalogSource(_FakeGateway());
      final page = _categoryPage([
        _shelf('Chill artists', [_item('AR1', 'Artist One', kind: HostCatalogItemKind.artist)]),
        _shelf('Chill tracks', [_item('TR1', 'Song One', subtitle: 'Artist One')]),
      ]);

      final category = source.categoryFromPage(
        page,
        categoryId: 'c1',
        kind: ExploreCategoryKind.mood,
      );

      final named = category.artists.where((a) => a.name == 'Artist One').toList();
      expect(named, hasLength(1));
      expect(named.single.id, '$_ytm:AR1');
    });
  });

  group('synthetic identities never resolve as provider refs', () {
    test('synthetic artist rows use a namespaced identity outside the ref registries', () async {
      final source = HostExploreCatalogSource(_FakeGateway());
      final page = _categoryPage([
        _shelf('Chill tracks', [_item('TR1', 'Song One', subtitle: 'Artist One')]),
      ]);

      final category = source.categoryFromPage(
        page,
        categoryId: 'c1',
        kind: ExploreCategoryKind.mood,
      );

      final synthetic = category.artists.single;
      expect(synthetic.name, 'Artist One');
      // The identity is explicitly synthetic: not shaped like the real
      // pluginId:providerId ref of any row, so a display name can never be
      // mistaken for (or sent as) a parent collection browse id.
      expect(synthetic.id, startsWith('synthetic-artist:'));
      expect(synthetic.id, isNot('$_ytm:TR1'));
      expect(synthetic.id, isNot('$_ytm:Artist One'));
      expect(source.remoteRefForCollection(synthetic.id), isNull);
      expect(source.remoteRefForTrack(synthetic.id), isNull);

      // Only real collection rows resolve as collection refs.
      expect(source.remoteRefForCollection('$_ytm:TR1'), isNull);
      expect(source.remoteRefForTrack('$_ytm:TR1'), (pluginId: _ytm, providerId: 'TR1'));
    });

    test('every drilled row id resolves as a ref only when it is a real provider id', () async {
      final source = HostExploreCatalogSource(_FakeGateway());
      final page = _categoryPage([
        _shelf('Mixed', [
          _item('TR1', 'Song One', subtitle: 'Artist One'),
          _item('AL1', 'Album One', kind: HostCatalogItemKind.album, subtitle: 'Artist One'),
          _item('PL1', 'Playlist One', kind: HostCatalogItemKind.playlist),
          _item('AR1', 'Artist One', kind: HostCatalogItemKind.artist),
        ]),
      ]);

      final category = source.categoryFromPage(
        page,
        categoryId: 'c1',
        kind: ExploreCategoryKind.mood,
      );
      source.build(const []);

      const realCollectionIds = {'$_ytm:AL1', '$_ytm:PL1', '$_ytm:AR1'};
      for (final album in category.albums) {
        final ref = source.remoteRefForCollection(album.id);
        if (realCollectionIds.contains(album.id)) {
          expect(ref, isNotNull, reason: 'real row ${album.id} lost its provider ref');
          expect(ref!.providerId, album.id.substring('$_ytm:'.length));
        } else {
          // Track cards keep their track id for playback but must never
          // resolve as a collection browse ref.
          expect(ref, isNull, reason: 'synthetic card ${album.id} pretends a collection ref');
          expect(source.remoteRefForTrack(album.id), isNotNull);
        }
      }
      for (final artist in category.artists) {
        final ref = source.remoteRefForCollection(artist.id);
        if (realCollectionIds.contains(artist.id)) {
          expect(ref, isNotNull, reason: 'real row ${artist.id} lost its provider ref');
        } else {
          expect(ref, isNull, reason: 'synthetic artist ${artist.id} pretends a collection ref');
          expect(source.remoteRefForTrack(artist.id), isNull);
        }
      }
    });
  });
}
