import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/explore_repository.dart';
import 'package:vehicoule/playback.g.dart';

List<Track> _fixture(int count) => List.generate(
  count,
  (i) => Track(
    id: 'id-$i',
    title: 'Title $i',
    artist: 'Artist ${i % 3}',
    liked: false,
    artworkAsset: 'cover-$i',
  ),
);

void main() {
  test('default source follows the local Explore compile-time gate', () {
    expect(ExploreCatalogSource.defaultSource, isA<LocalDebugExploreSource>());
  });

  test('CachedExploreRepository caches metadata and tracks liked updates in place', () {
    var now = DateTime.utc(2026, 1, 1);
    final repository = CachedExploreRepository(clock: () => now);
    final tracks = _fixture(4);

    final first = repository.syncCatalog(tracks);
    expect(first.catalogChanged, isTrue);
    expect(first.likedChanged, isTrue);
    expect(first.catalog.tracks, hasLength(4));

    // A liked toggle reuses the cached catalog and mirrors the flag.
    tracks.first.liked = true;
    final second = repository.syncCatalog(tracks);
    expect(second.catalogChanged, isFalse);
    expect(second.likedChanged, isTrue);
    expect(second.catalog, same(first.catalog));
    expect(second.catalog.tracks.first.liked, isTrue);

    // Repeating the same state is a no-op hit.
    final third = repository.syncCatalog(tracks);
    expect(third.catalogChanged, isFalse);
    expect(third.likedChanged, isFalse);

    // Metadata changes rebuild the catalog without aliasing caller tracks.
    tracks.first.title = 'Updated';
    final fourth = repository.syncCatalog(tracks);
    expect(fourth.catalogChanged, isTrue);
    expect(fourth.catalog, isNot(same(first.catalog)));
    expect(first.catalog.tracks.first.title, 'Title 0');

    // TTL expiry rebuilds; invalidation forces a fresh build.
    now = now.add(const Duration(hours: 7));
    final fifth = repository.syncCatalog(tracks);
    expect(fifth.catalogChanged, isTrue);
    repository.invalidate();
    final sixth = repository.syncCatalog(tracks);
    expect(sixth.catalogChanged, isTrue);
    expect(sixth.catalog, isNot(same(fifth.catalog)));
  });

  test('EmptyExploreCatalogSource never fabricates catalog content', () {
    const source = EmptyExploreCatalogSource();
    final tracks = _fixture(6)..first.liked = true;
    final catalog = source.build(tracks);

    expect(catalog.tracks, isEmpty);
    expect(catalog.categories, isEmpty);
    expect(catalog.regions, isEmpty);
    expect(catalog.discoverCarousel, isEmpty);
    expect(catalog.newAlbums, isEmpty);
    expect(catalog.newSingles, isEmpty);
    expect(catalog.primaryGenreIdForTrack(tracks.first.id), isNull);
    expect(catalog.forRegion(null).topTracks, isEmpty);
    expect(catalog.forRegion(null).topAlbums, isEmpty);
    expect(catalog.forRegion(null).filteredSingles(const ReleaseFilter.all()), isEmpty);
    expect(catalog.forRegion(null).filteredAlbums(const ReleaseFilter.all()), isEmpty);
    expect(catalog.defaultRegion, ExploreRegion.world);

    final repository = CachedExploreRepository(source: source);
    final first = repository.syncCatalog(tracks);
    expect(first.catalogChanged, isTrue);
    expect(first.catalog.categories, isEmpty);
    tracks.last.liked = true;
    final second = repository.syncCatalog(tracks);
    expect(second.catalogChanged, isFalse);
    expect(second.likedChanged, isTrue);
  });
}
