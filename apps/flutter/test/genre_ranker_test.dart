import 'dart:math';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/explore/explore_model.dart';
import 'package:vehicoule/explore/explore_repository.dart';
import 'package:vehicoule/explore/genre_ranker.dart';
import 'package:vehicoule/playback.g.dart';

List<Track> fixture(int count) => List.generate(
  count,
  (i) => Track(
    id: 'id-$i',
    title: 'Title $i',
    artist: 'Artist ${i % 7}',
    liked: false,
    artworkAsset: 'cover-$i',
  ),
);

void main() {
  const rock = 'genre-rock';
  const reggae = 'genre-reggae';
  const last = 'genre-soundtracks';
  final order = [rock, reggae, for (var i = 0; i < 9; i++) 'remote-$i', last];
  late GenreRanker ranker;
  setUp(() => ranker = GenreRanker(order));

  test('cold start preserves immutable editorial sections', () {
    expect(ranker.ranked, order);
    expect(ranker.ranked.take(6), order.take(6));
    expect(ranker.ranked.skip(6), order.skip(6));
    expect(() => ranker.ranked.clear(), throwsUnsupportedError);
    expect(ranker.scoreOf(rock), closeTo(.012, 1e-10));
    expect(ranker.hasPendingReorder, isFalse);
    ranker.commitIfDirty();
  });

  test('recent plays decay exponentially and expire without losing habit', () {
    ranker.recordPlay(rock);
    ranker.recordPlay(reggae);
    expect(ranker.scoreOf(reggae), greaterThan(ranker.scoreOf(rock)));
    expect(ranker.scoreOf(rock), closeTo(3 * .82 + 1.2 * log(2) + .012, 1e-10));
    for (var i = 0; i < 29; i++) {
      ranker.recordPlay(last);
    }
    expect(ranker.scoreOf(rock), closeTo(1.2 * log(2) + .012, 1e-10));
    expect(ranker.scoreOf(reggae), closeTo(3 * pow(.82, 29) + 1.2 * log(2) + .011, 1e-10));
    expect(
      ranker.scoreOf(last),
      closeTo(3 * (1 - pow(.82, 29)) / (1 - .82) + 1.2 * log(30) + .001, 1e-10),
    );
  });

  test('favorites contribute their share and only changes mark pending', () {
    const favorites = [rock, reggae, reggae];
    ranker.syncFavorites(favorites, frozen: true);
    expect(ranker.scoreOf(rock), closeTo(.512, 1e-10));
    expect(ranker.scoreOf(reggae), closeTo(1.011, 1e-10));
    expect(ranker.hasPendingReorder, isTrue);
    ranker.commitIfDirty();
    ranker.syncFavorites(favorites, frozen: true);
    expect(ranker.hasPendingReorder, isFalse);
    ranker.syncFavorites([reggae, reggae], frozen: true);
    expect(ranker.hasPendingReorder, isTrue);
    expect(ranker.scoreOf(reggae), closeTo(1.511, 1e-10));
  });

  test('playback counts ID changes once across rebuilds and pauses', () {
    final [a, b] = fixture(2);
    bool observe(Track? t, bool playing) =>
        ranker.observePlayback(current: t, playing: playing, genreOf: (_) => last);
    expect(observe(a, false), isFalse);
    expect(observe(a, true), isTrue);
    expect(observe(fixture(1).first, true), isFalse);
    expect(observe(a, false), isFalse);
    expect(observe(a, true), isFalse);
    expect(observe(b, true), isTrue);
    expect(ranker.scoreOf(last), closeTo(3 * 1.82 + 1.2 * log(3) + .001, 1e-10));
    expect(observe(null, false), isFalse);
    expect(observe(b, true), isTrue);
    expect(observe(a, false), isFalse);
    expect(observe(a, true), isTrue);
  });

  test('all updates freeze the order until commit and last can climb to first', () {
    ranker.setDisplayed(true);
    final original = ranker.ranked;
    final track = fixture(1).first..liked = true;
    ranker.recordPlay(last);
    expect(ranker.ranked, same(original));
    ranker.observePlayback(current: track, playing: true, genreOf: (_) => last);
    expect(ranker.ranked, same(original));
    ranker.syncFavorites([last]);
    expect(ranker.ranked, same(original));
    expect(ranker.hasPendingReorder, isTrue);
    ranker.commitIfDirty();
    expect(ranker.ranked, same(original));
    ranker.setDisplayed(false);
    expect(ranker.ranked.take(6).first, last);
    expect(original, order);
    expect(ranker.hasPendingReorder, isFalse);
    ranker.commitIfDirty();
  });

  test('neighbors only swap beyond the margin in either direction', () {
    bool update(int rockCount) {
      final before = ranker.ranked;
      ranker.syncFavorites(List.generate(10, (i) => i < rockCount ? rock : reggae));
      return !identical(before, ranker.ranked);
    }

    expect(update(4), isFalse); // 0.299
    expect(ranker.ranked.take(6).first, rock);
    expect(update(3), isTrue); // 0.599
    expect(ranker.ranked.take(6).first, reggae);
    expect(update(6), isFalse);
    expect(ranker.ranked.take(6).first, reggae);
    expect(update(7), isTrue);
    expect(ranker.ranked.take(6).first, rock);
  });

  test('release filters compare by value', () {
    final filters = {
      const ReleaseFilter.all(),
      const ReleaseFilter.subscriptions(),
      const ReleaseFilter.category(rock),
    };
    expect(filters.contains(ReleaseFilter.category(order.first)), isTrue);
    expect(filters.contains(const ReleaseFilter.category(reggae)), isFalse);
    expect(filters.length, 3);
  });

  test('catalog changes preserve plays and freeze visible IDs', () {
    ranker.recordPlay(last);
    final score = ranker.scoreOf(last);
    ranker.syncCatalogOrder(['new', last], frozen: true);
    expect(ranker.ranked, hasLength(order.length));
    ranker.commitIfDirty();
    expect(ranker.ranked, [last, 'new']);
    expect(ranker.scoreOf(last), score);
    ranker.syncCatalogOrder([]);
    expect(ranker.ranked, isEmpty);
  });

  test('syncCatalogOrder prunes removed IDs from recent window', () {
    ranker.recordPlay(last);
    for (var i = 0; i < GenreRanker.recentWindow - 1; i++) {
      ranker.recordPlay(rock);
    }
    ranker.syncCatalogOrder([last, 'new']);
    expect(ranker.scoreOf(rock), 0.0);
    expect(ranker.scoreOf(last), closeTo(3.0 + 1.2 * log(2) + 0.002, 1e-10));
    ranker.recordPlay('new');
    expect(ranker.scoreOf(last), closeTo(3.0 * 0.82 + 1.2 * log(2) + 0.002, 1e-10));
  });

  test('commitPending commits deferred order while keeping display frozen', () {
    ranker.setDisplayed(true);
    final initial = ranker.ranked;
    ranker.commitPending();
    expect(ranker.ranked, same(initial));

    ranker.recordPlay(last);
    ranker.recordPlay(last);
    expect(ranker.ranked, same(initial));
    expect(ranker.hasPendingReorder, isTrue);

    ranker.commitPending();
    expect(ranker.ranked.first, last);
    expect(ranker.hasPendingReorder, isFalse);

    final afterFirst = ranker.ranked;
    for (var i = 0; i < 4; i++) {
      ranker.recordPlay(reggae);
    }
    expect(ranker.ranked, same(afterFirst));
    expect(ranker.hasPendingReorder, isTrue);

    ranker.commitPending();
    expect(ranker.ranked.first, reggae);
    expect(ranker.hasPendingReorder, isFalse);
  });

  test('cache expires at TTL and supports invalidation', () {
    var now = DateTime.utc(2026);
    final repo = CachedExploreRepository(clock: () => now);
    final first = repo.getCatalog(fixture(2));
    now = now.add(const Duration(hours: 5));
    expect(repo.getCatalog(fixture(2)), same(first));
    now = now.add(const Duration(hours: 1));
    final next = repo.getCatalog(fixture(2));
    expect(next, isNot(same(first)));
    repo.invalidate();
    expect(repo.getCatalog(fixture(2)), isNot(same(next)));
  });

  test('favorite toggle does not invalidate cached catalog and keeps liked in sync', () {
    final repo = CachedExploreRepository();
    final tracks = fixture(2);
    final first = repo.getCatalog(tracks);

    tracks.first.liked = true;
    expect(repo.getCatalog(tracks), same(first));
    expect(first.tracks.first.liked, isTrue);

    final fresh = fixture(2)..first.liked = false;
    expect(repo.getCatalog(fresh), same(first));
    expect(first.tracks.first.liked, isFalse);
    expect(tracks.first.liked, isTrue);
  });

  test('cache snapshots mutable metadata, sequence and length', () {
    final repo = CachedExploreRepository();
    final tracks = fixture(2);
    var previous = repo.getCatalog(tracks);
    void refresh() {
      final next = repo.getCatalog(tracks);
      expect(next, isNot(same(previous)));
      previous = next;
    }

    tracks.first.title = 'updated';
    expect(previous.tracks.first.title, 'Title 0');
    refresh();
    tracks.first.artist = 'another';
    refresh();
    tracks.first.artworkAsset = null;
    refresh();
    tracks.first.id = 'remote';
    refresh();
    tracks.add(tracks.removeAt(0));
    refresh();
    tracks.clear();
    refresh();
  });

  test('shuffleFrom respects excludingTrackId and accepts injected Random', () {
    final catalog = ExploreCatalogSource.defaultSource.build(fixture(12));
    final category = catalog.forRegion(null).genres.firstWhere((c) => c.tracks.length >= 2);
    final excluded = category.tracks.first.id;

    final seqA = [
      for (var i = 0; i < 6; i++)
        catalog.shuffleFrom(category.tracks, excludingTrackId: excluded, random: Random(100 + i)),
    ];
    final seqB = [
      for (var i = 0; i < 6; i++)
        catalog.shuffleFrom(category.tracks, excludingTrackId: excluded, random: Random(100 + i)),
    ];
    expect(seqA.map((t) => t?.id), seqB.map((t) => t?.id));
    expect(seqA.every((t) => t != null && t.id != excluded), isTrue);
    expect(catalog.shuffleFrom(const [], random: Random(1)), isNull);

    final single = ExploreCatalogSource.defaultSource.build(fixture(1));
    final onlyId = single.tracks.single.id;
    final onlyCategory = single.forRegion(null).genres.firstWhere((c) => c.tracks.isNotEmpty);
    expect(
      single.shuffleFrom(onlyCategory.tracks, excludingTrackId: onlyId, random: Random(1)),
      isNull,
    );
    expect(single.shuffleFrom(onlyCategory.tracks, random: Random(1))?.id, onlyId);
  });

  for (final size in [0, 1, 2, 3, 4, 10, 25]) {
    test('catalog with $size tracks is deterministic and playable', () {
      final input = fixture(size);
      final c = ExploreCatalogSource.defaultSource.build(input);
      final again = ExploreCatalogSource.defaultSource.build(fixture(size));
      void real(Track? t) => expect(input.any((source) => identical(source, t)), isTrue);
      void checkTracks(Iterable<Track> tracks) => tracks.forEach(real);
      void albums(Iterable<ExploreAlbum> items) {
        for (final a in items) {
          real(a.leadTrack);
          checkTracks(a.tracks);
          expect(a.leadTrack, a.tracks.first);
        }
      }

      void cards(Iterable<ExploreCurrent> items) {
        for (final item in items) {
          real(item.leadTrack);
          checkTracks(item.tracks);
        }
      }

      void artists(Iterable<ExploreArtist> items) {
        for (final a in items) {
          real(a.leadTrack);
          checkTracks(a.tracks);
          expect(a.tracks.every((t) => t.artist == a.name), isTrue);
        }
      }

      expect(c.moods, hasLength(8));
      expect(c.genres, hasLength(16));
      expect(c.moods.map((e) => e.moodIcon).toSet(), ExploreMoodIcon.values.toSet());
      expect(c.genres.every((e) => e.moodIcon == null), isTrue);
      expect(c.categoryOrder, [...c.moodIds, ...c.genreIds]);
      expect(c.categoriesById, hasLength(24));
      expect(c.categories.map((e) => e.id).toSet(), hasLength(24));
      expect(c.categories.map((e) => e.labelKey).toSet(), hasLength(24));
      expect(c.primaryGenreIdForTrack('missing'), isNull);
      for (final t in input) {
        final id = c.primaryGenreIdForTrack(t.id);
        expect(c.genreIds, contains(id));
        expect(id, again.primaryGenreIdForTrack(t.id));
        expect(c.forRegion(null).categoriesById[id!]!.tracks, contains(t));
      }

      // Real genre membership: every track belongs to exactly one genre and
      // genres with zero real members stay empty.
      final genreMembers = [
        for (final g in c.genres)
          for (final t in g.tracks) t.id,
      ];
      expect(genreMembers, hasLength(size));
      expect(genreMembers.toSet(), input.map((t) => t.id).toSet());
      for (final g in c.genres) {
        for (final t in g.tracks) {
          expect(c.primaryGenreIdForTrack(t.id), g.id);
        }
      }
      final moodMembers = [
        for (final m in c.moods)
          for (final t in m.tracks) t.id,
      ];
      expect(moodMembers, hasLength(size));
      expect(moodMembers.toSet(), input.map((t) => t.id).toSet());

      // Genuine multi-track albums/EPs and disjoint singles.
      albums(c.newAlbums);
      expect(c.newAlbums.map((a) => a.id), again.newAlbums.map((a) => a.id));
      for (final album in c.newAlbums) {
        expect(album.kind, isNot(ExploreAlbumKind.single));
        expect(album.tracks.length, inInclusiveRange(2, 4));
        expect(album.tracks.map((t) => t.id).toSet().length, album.tracks.length);
      }
      final albumTrackIds = {
        for (final album in c.newAlbums)
          for (final t in album.tracks) t.id,
      };
      final singleIds = {for (final t in c.newSingles) t.id};
      expect(albumTrackIds.intersection(singleIds), isEmpty);
      expect({...albumTrackIds, ...singleIds}, input.map((t) => t.id).toSet());
      checkTracks(c.newSingles);
      expect(c.newSingles.map((t) => t.id), again.newSingles.map((t) => t.id));
      if (size == 0) {
        expect(c.newAlbums, isEmpty);
        expect(c.newSingles, isEmpty);
        expect(c.discoverCarousel, isEmpty);
      } else {
        expect(c.newAlbums.isNotEmpty, size != 1);
        if (size >= 4) expect(c.newSingles, isNotEmpty);
        expect(c.discoverCarousel, isNotEmpty);
        expect(c.discoverCarousel, hasLength(lessThanOrEqualTo(min(size, 6))));
      }
      expect(c.discoverCarousel.map((a) => a.id), again.discoverCarousel.map((a) => a.id));
      checkTracks(c.tracks);
      cards(c.discoverCarousel);

      const all = ReleaseFilter.all();
      expect(c.forRegion(null).filteredSingles(all), c.forRegion(null).singles);
      expect(c.forRegion(null).filteredAlbums(all), c.forRegion(null).albums);

      final followed = c.categories
          .expand((c) => c.artists)
          .where((a) => a.followed)
          .map((a) => a.name)
          .toSet();
      for (final filter in [
        all,
        const ReleaseFilter.subscriptions(),
        ...c.categoryOrder.map(ReleaseFilter.category),
      ]) {
        final view = c.forRegion(null);
        final singles = view.filteredSingles(filter);
        final releases = view.filteredAlbums(filter);

        checkTracks(singles);
        albums(releases);

        if (filter.kind == ReleaseFilterKind.subscriptions) {
          expect(singles.every((t) => followed.contains(t.artist)), isTrue);
          expect(releases.every((a) => followed.contains(a.artist)), isTrue);
        }
        if (filter.categoryId != null) {
          final category = view.categoriesById[filter.categoryId]!;
          expect(singles.every(category.tracks.contains), isTrue);
          expect(releases.every((a) => a.tracks.any(category.tracks.contains)), isTrue);
          if (category.kind == ExploreCategoryKind.genre) {
            expect(
              singles.every((t) => c.primaryGenreIdForTrack(t.id) == filter.categoryId),
              isTrue,
            );
          }
        }
      }
      for (final g in c.categoryOrder) {
        final d = c.forRegion(null).categoriesById[g]!;
        expect(d.displayTitle((key) => key), d.labelKey);
        expect(d.relatedCategoryIds.toSet(), hasLength(3));
        expect(d.relatedCategoryIds, isNot(contains(g)));
        expect(d.relatedCategoryIds.every(c.categoriesById.containsKey), isTrue);
        expect(d.tracks, again.forRegion(null).categoriesById[g]!.tracks);
        expect(d.artworkAsset, d.tracks.firstOrNull?.artworkAsset);
        expect(d.tracks.isEmpty, d.highlights.isEmpty);
        expect(d.tracks.isEmpty, d.artists.isEmpty);
        expect(d.albums.isEmpty || d.tracks.isNotEmpty, isTrue);
        checkTracks(d.tracks);
        cards(d.highlights);
        albums(d.albums);
        artists(d.artists);
        final first = d.tracks.firstOrNull;
        final pick = c.shuffleFrom(d.tracks, excludingTrackId: first?.id, random: Random(7));
        final againPick = again.shuffleFrom(
          again.forRegion(null).categoriesById[g]!.tracks,
          excludingTrackId: first?.id,
          random: Random(7),
        );
        expect(pick?.id, againPick?.id);
        if (size == 0) {
          expect(pick, isNull);
          expect(c.shuffleFrom(d.tracks, random: Random(7)), isNull);
          continue;
        }
        if (d.tracks.length <= 1) {
          expect(pick, isNull);
          if (first != null) {
            expect(c.shuffleFrom(d.tracks, random: Random(7))?.id, first.id);
          }
          continue;
        }
        expect(d.tracks, contains(pick));
        expect(pick!.id, isNot(first!.id));
      }
      for (final region in LocalDebugExploreSource.defaultRegions) {
        final view = c.forRegion(region);
        final chart = view.topTracks;
        expect(chart, hasLength(min(size, 10)));
        expect(
          chart.map((e) => e.track.id),
          again.forRegion(region).topTracks.map((e) => e.track.id),
        );
        expect(chart.map((e) => e.track.id).toSet().length, chart.length);
        final releases = view.topAlbums;
        expect(releases, hasLength(c.newAlbums.length));
        expect(releases.map((a) => a.id).toSet(), c.newAlbums.map((a) => a.id).toSet());
        albums(releases);
        for (final (i, e) in chart.indexed) {
          real(e.track);
          expect(e.rank, i + 1);
          expect(e.categoryId, c.primaryGenreIdForTrack(e.track.id));
        }
        expect(view.discover, hasLength(c.discoverCarousel.length));
        expect(view.albums, hasLength(c.newAlbums.length));
        expect(view.singles, hasLength(c.newSingles.length));
      }
      if (size >= 2) {
        final jp = const ExploreRegion.country('JP');
        expect(
          c.forRegion(ExploreRegion.france).topTracks.first.track.id,
          isNot(c.forRegion(ExploreRegion.world).topTracks.first.track.id),
        );
        expect(
          c.forRegion(ExploreRegion.france).topTracks.first.track.id,
          isNot(c.forRegion(jp).topTracks.first.track.id),
        );
        if (c.newAlbums.length >= 2) {
          expect(
            c.forRegion(ExploreRegion.france).topAlbums.first.id,
            isNot(c.forRegion(ExploreRegion.world).topAlbums.first.id),
          );
        }
        if (c.newSingles.length >= 2) {
          expect(
            c.forRegion(ExploreRegion.france).singles.first.id,
            isNot(c.forRegion(ExploreRegion.world).singles.first.id),
          );
          expect(
            c.forRegion(ExploreRegion.france).singles.first.id,
            isNot(c.forRegion(jp).singles.first.id),
          );
        }
        final multiGenre = c.genres.where((g) => g.tracks.length >= 2).firstOrNull;
        if (multiGenre != null) {
          expect(
            c.forRegion(ExploreRegion.france).categoriesById[multiGenre.id]!.tracks.first.id,
            isNot(c.forRegion(ExploreRegion.world).categoriesById[multiGenre.id]!.tracks.first.id),
          );
          expect(
            c.forRegion(ExploreRegion.france).categoriesById[multiGenre.id]!.tracks.first.id,
            isNot(c.forRegion(jp).categoriesById[multiGenre.id]!.tracks.first.id),
          );
        }
      }
    });
  }

  test('EmptyExploreCatalogSource produces zero fabricated data for non-empty tracks', () {
    final tracks = fixture(12)..first.liked = true;
    const source = EmptyExploreCatalogSource();
    final catalog = source.build(tracks);

    expect(catalog.tracks, isEmpty);
    expect(catalog.regions, isEmpty);
    expect(catalog.categories, isEmpty);
    expect(catalog.moods, isEmpty);
    expect(catalog.genres, isEmpty);
    expect(catalog.categoryOrder, isEmpty);
    expect(catalog.genreIds, isEmpty);
    expect(catalog.moodIds, isEmpty);
    expect(catalog.discoverCarousel, isEmpty);
    expect(catalog.newAlbums, isEmpty);
    expect(catalog.newSingles, isEmpty);
    for (final region in LocalDebugExploreSource.defaultRegions) {
      expect(catalog.forRegion(region).topTracks, isEmpty);
      expect(catalog.forRegion(region).topAlbums, isEmpty);
      expect(catalog.forRegion(region).discover, isEmpty);
      expect(catalog.forRegion(region).albums, isEmpty);
      expect(catalog.forRegion(region).singles, isEmpty);
    }
    for (final filter in const [
      ReleaseFilter.all(),
      ReleaseFilter.subscriptions(),
      ReleaseFilter.category('genre-rock'),
    ]) {
      expect(catalog.forRegion(null).filteredAlbums(filter), isEmpty);
      expect(catalog.forRegion(null).filteredSingles(filter), isEmpty);
    }
    for (final track in tracks) {
      expect(catalog.primaryGenreIdForTrack(track.id), isNull);
    }
    expect(catalog.shuffleFrom(const []), isNull);

    final repo = CachedExploreRepository(source: source);
    final first = repo.syncCatalog(tracks);
    expect(first.catalogChanged, isTrue);
    expect(first.catalog.tracks, isEmpty);
    expect(first.catalog.categories, isEmpty);

    final second = repo.syncCatalog(tracks);
    expect(second.catalog, same(first.catalog));
    expect(second.catalogChanged, isFalse);
    expect(second.likedChanged, isFalse);

    tracks[1].liked = true;
    final third = repo.syncCatalog(tracks);
    expect(third.catalog, same(first.catalog));
    expect(third.catalogChanged, isFalse);
    expect(third.likedChanged, isTrue);

    expect(catalog.defaultRegion, ExploreRegion.world);
    expect(catalog.resolveRegion(const ExploreRegion.country('JP')), ExploreRegion.world);
    expect(catalog.resolveRegion(null), ExploreRegion.world);
  });

  test('default region follows locale country or bare French, never hardcoded France', () {
    final catalog = ExploreCatalogSource.defaultSource.build(fixture(10));
    expect(catalog.defaultRegionFor(const Locale('fr')), ExploreRegion.france);
    expect(catalog.defaultRegionFor(const Locale('fr', 'FR')), ExploreRegion.france);
    expect(catalog.defaultRegionFor(const Locale('en', 'US')), ExploreRegion.country('US'));
    expect(catalog.defaultRegionFor(const Locale('en', 'GB')), ExploreRegion.country('GB'));
    expect(catalog.defaultRegionFor(const Locale('ja', 'JP')), ExploreRegion.country('JP'));
    expect(catalog.defaultRegionFor(const Locale('de', 'DE')), ExploreRegion.country('DE'));
    expect(catalog.defaultRegionFor(const Locale('en')), ExploreRegion.world);
    expect(catalog.defaultRegionFor(const Locale('es')), ExploreRegion.world);
    expect(catalog.defaultRegionFor(const Locale('fr', 'CA')), ExploreRegion.world);
    expect(catalog.defaultRegionFor(null), ExploreRegion.world);
  });

  test('genre membership stays authentic and unpopulated genres stay empty', () {
    final tracks = fixture(10);
    final catalog = ExploreCatalogSource.defaultSource.build(tracks);
    final view = catalog.forRegion(null);
    final seen = <String>[];
    for (final genre in view.genres) {
      if (genre.tracks.isEmpty) {
        expect(genre.highlights, isEmpty);
        expect(genre.albums, isEmpty);
        expect(genre.artists, isEmpty);
        continue;
      }
      for (final track in genre.tracks) {
        expect(catalog.primaryGenreIdForTrack(track.id), genre.id);
      }
      seen.addAll(genre.tracks.map((t) => t.id));
    }
    expect(seen, hasLength(tracks.length));
    expect(seen.toSet(), tracks.map((t) => t.id).toSet());
    expect(view.genres.any((g) => g.tracks.isEmpty), isTrue);

    final moodSeen = [
      for (final mood in view.moods)
        for (final track in mood.tracks) track.id,
    ];
    expect(moodSeen, hasLength(tracks.length));
    expect(moodSeen.toSet(), tracks.map((t) => t.id).toSet());
  });

  test('followed artists survive growing the library from 24 to 25 tracks', () {
    Track make(int i) => Track(
      id: 'lib-$i',
      title: 'Library $i',
      artist: 'Unique Artist $i',
      liked: false,
      artworkAsset: 'cover-$i',
    );
    final base = [for (var i = 0; i < 24; i++) make(i)];
    final grown = [...base, make(24)];
    final before = ExploreCatalogSource.defaultSource.build(base);
    final after = ExploreCatalogSource.defaultSource.build(grown);

    Map<String, bool> followedBy(ExploreCatalog catalog) => {
      for (final category in catalog.categories)
        for (final artist in category.artists) artist.id: artist.followed,
    };
    final oldFollowed = followedBy(before);
    final newFollowed = followedBy(after);
    expect(oldFollowed, isNotEmpty);
    expect(newFollowed.keys.toSet().containsAll(oldFollowed.keys), isTrue);
    for (final entry in oldFollowed.entries) {
      expect(newFollowed[entry.key], entry.value, reason: entry.key);
    }
  });

  test('regional category overrides update moodsFor, followedArtistsFor, and subscriptions', () {
    final tracks = fixture(4);
    const fr = ExploreRegion.france;
    const jp = ExploreRegion.country('JP');

    final baseMood = ExploreCategory(
      id: 'mood-chill',
      kind: ExploreCategoryKind.mood,
      labelKey: 'chill',
      title: 'Détente FR',
      artworkAsset: tracks[0].artworkAsset,
      tracks: [tracks[0]],
      highlights: const [],
      albums: const [],
      artists: [
        ExploreArtist(
          id: 'artist-fr',
          name: tracks[0].artist,
          artworkAsset: tracks[0].artworkAsset,
          followed: true,
          tracks: [tracks[0]],
        ),
      ],
      relatedCategoryIds: const [],
    );
    final jpMood = ExploreCategory(
      id: 'mood-chill',
      kind: ExploreCategoryKind.mood,
      labelKey: 'chill',
      title: 'Tokyo Chill',
      artworkAsset: tracks[1].artworkAsset,
      tracks: [tracks[1]],
      highlights: const [],
      albums: const [],
      artists: [
        ExploreArtist(
          id: 'artist-jp',
          name: tracks[1].artist,
          artworkAsset: tracks[1].artworkAsset,
          followed: true,
          tracks: [tracks[1]],
        ),
      ],
      relatedCategoryIds: const [],
    );
    final baseAlbum = ExploreAlbum(
      id: 'alb-fr',
      title: 'Album FR',
      artist: tracks[0].artist,
      artworkAsset: tracks[0].artworkAsset,
      kind: ExploreAlbumKind.album,
      categoryId: 'mood-chill',
      tracks: [tracks[0]],
    );
    final jpAlbum = ExploreAlbum(
      id: 'alb-jp',
      title: 'Album JP',
      artist: tracks[1].artist,
      artworkAsset: tracks[1].artworkAsset,
      kind: ExploreAlbumKind.album,
      categoryId: 'mood-chill',
      tracks: [tracks[1]],
    );

    final catalog = ExploreCatalog(
      tracks: tracks,
      categories: [baseMood],
      primaryGenreByTrackId: {tracks[0].id: baseMood.id},
      discoverCarousel: const [],
      newAlbums: [baseAlbum, jpAlbum],
      newSingles: [tracks[0], tracks[1]],
      topTracks: const {},
      topAlbums: const {},
      regions: const [fr, jp],
      regionalContent: {
        jp: ExploreRegionalContent(
          categoriesById: {'mood-chill': jpMood},
          newAlbums: [baseAlbum, jpAlbum],
          newSingles: [tracks[0], tracks[1]],
        ),
      },
    );

    expect(catalog.forRegion(fr).moods.single.title, 'Détente FR');
    expect(catalog.forRegion(jp).moods.single.title, 'Tokyo Chill');
    expect(catalog.forRegion(fr).followedArtists.single.id, 'artist-fr');
    expect(catalog.forRegion(jp).followedArtists.single.id, 'artist-jp');
    expect(
      catalog.forRegion(fr).filteredSingles(const ReleaseFilter.subscriptions()).map((t) => t.id),
      [tracks[0].id],
    );
    expect(
      catalog.forRegion(jp).filteredSingles(const ReleaseFilter.subscriptions()).map((t) => t.id),
      [tracks[1].id],
    );
    expect(
      catalog.forRegion(jp).filteredAlbums(const ReleaseFilter.subscriptions()).map((a) => a.id),
      ['alb-jp'],
    );
  });
}
