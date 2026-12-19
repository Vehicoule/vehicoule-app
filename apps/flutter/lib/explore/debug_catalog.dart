part of 'explore_repository.dart';

// FNV-1a over the two little-endian bytes of each UTF-16 code unit.
// Split the prime so intermediate products remain exact on the web.
int _stableHash(String id) {
  int mix(int hash, int byte) {
    final x = hash ^ byte;
    return (x * 0x193 + (x << 24)) & 0xffffffff;
  }

  var hash = 0x811c9dc5;
  for (final unit in id.codeUnits) {
    hash = mix(mix(hash, unit & 255), unit >> 8);
  }
  return hash;
}

List<Track> _editorialOrder(List<Track> tracks, {String salt = ''}) {
  final hashes = {for (final t in tracks) t.id: _stableHash(salt.isEmpty ? t.id : '$salt:${t.id}')};
  final sorted = tracks.toList()
    ..sort((a, b) {
      final byHash = hashes[a.id]!.compareTo(hashes[b.id]!);
      return byHash != 0 ? byHash : a.id.compareTo(b.id);
    });
  final covers = <String>{};
  final first = <Track>[];
  final rest = <Track>[];
  for (final t in sorted) {
    final cover = t.artworkAsset;
    (cover != null && covers.add(cover) ? first : rest).add(t);
  }
  return first..addAll(rest);
}

List<T> _stableOrder<T>(List<T> items, String salt, String Function(T) idOf) {
  final hashes = {for (final item in items) idOf(item): _stableHash('$salt:${idOf(item)}')};
  return items.toList()..sort((a, b) {
    final byHash = hashes[idOf(a)]!.compareTo(hashes[idOf(b)]!);
    return byHash != 0 ? byHash : idOf(a).compareTo(idOf(b));
  });
}

List<T> _rotateIfSame<T>(List<T> candidate, String? avoidId, int shift, String Function(T) idOf) {
  if (candidate.length <= 1 || avoidId == null || idOf(candidate.first) != avoidId) {
    return candidate;
  }
  final offset = 1 + (shift % (candidate.length - 1));
  return [...candidate.sublist(offset), ...candidate.sublist(0, offset)];
}

const _releasePattern = [3, 1, 2, 1];

List<int> _releaseSizes(int count) {
  final sizes = <int>[];
  var remaining = count;
  for (var i = 0; remaining > 0; i++) {
    final want = _releasePattern[i % _releasePattern.length];
    final size = want < remaining ? want : remaining;
    sizes.add(size);
    remaining -= size;
  }
  return sizes;
}

// Playback exposes no album metadata. Group editorial tracks into genuine
// multi-track albums/EPs and keep the remaining tracks as singles.
ExploreAlbum _single(Track t, String categoryId) => ExploreAlbum(
  id: 'single-${t.id}',
  title: t.title,
  artist: t.artist,
  kind: ExploreAlbumKind.single,
  categoryId: categoryId,
  tracks: [t],
  artworkAsset: t.artworkAsset,
);

final class LocalDebugExploreSource implements ExploreCatalogSource {
  const LocalDebugExploreSource();

  static const defaultRegions = <ExploreRegion>[
    ExploreRegion.world,
    ExploreRegion.france,
    ExploreRegion.country('US'),
    ExploreRegion.country('GB'),
    ExploreRegion.country('JP'),
    ExploreRegion.country('KR'),
    ExploreRegion.country('DE'),
    ExploreRegion.country('ES'),
    ExploreRegion.country('BR'),
  ];

  static final _moods = [
    for (final icon in ExploreMoodIcon.values)
      ('mood-${icon == ExploreMoodIcon.feelGood ? 'feel-good' : icon.name}', icon.name),
  ];
  static final _genres = [
    for (final key in const [
      'electro',
      'rock',
      'hiphop',
      'pop',
      'jazzSoul',
      'indie',
      'rnb',
      'classical',
      'metal',
      'reggae',
      'afrobeat',
      'folk',
      'funk',
      'latin',
      'soundtracks',
      'ambient',
    ])
      ('genre-${key == 'jazzSoul' ? 'jazz-soul' : key}', key),
  ];

  List<ExploreCurrent> _cards(Iterable<ExploreAlbum> albums) => [
    for (final (i, a) in albums.indexed)
      _card(a, ExploreBadge.values[i % ExploreBadge.values.length]),
  ];

  ExploreCurrent _card(ExploreAlbum album, ExploreBadge badge) => ExploreCurrent.fromAlbum(
    album,
    badge: badge,
    cardId: '${badge.name}-${album.categoryId}-${album.id}',
  );

  @override
  ExploreCatalog build(List<Track> tracks) {
    final ordered = _editorialOrder(tracks);
    final primary = {for (final t in ordered) t.id: _genres[_stableHash(t.id) % _genres.length].$1};
    final byArtist = <String, List<Track>>{};
    for (final t in ordered) {
      (byArtist[t.artist] ??= []).add(t);
    }
    final artists = {
      for (final entry in byArtist.entries)
        entry.key: ExploreArtist(
          id: entry.key,
          name: entry.key,
          followed: (_stableHash(entry.key) & 1) == 0,
          tracks: entry.value,
          artworkAsset: entry.value.first.artworkAsset,
        ),
    };

    // Authentic membership: every track belongs to exactly one primary genre
    // and one mood. Empty categories stay empty instead of backfilling.
    final genreMembers = {for (final spec in _genres) spec.$1: <Track>[]};
    for (final t in ordered) {
      genreMembers[primary[t.id]!]!.add(t);
    }
    final moodMembers = {for (final spec in _moods) spec.$1: <Track>[]};
    for (final t in ordered) {
      final moodId = _moods[(_stableHash(t.id) >> 16) % _moods.length].$1;
      moodMembers[moodId]!.add(t);
    }

    // Disjoint releases: multi-track albums/EPs versus standalone singles.
    final releaseAlbums = <ExploreAlbum>[];
    final singleTracks = <Track>[];
    var offset = 0;
    for (final size in _releaseSizes(ordered.length)) {
      final members = ordered.sublist(offset, offset + size);
      offset += size;
      final lead = members.first;
      if (size == 1) {
        singleTracks.add(lead);
        continue;
      }
      final kind = size == 2 ? ExploreAlbumKind.ep : ExploreAlbumKind.album;
      releaseAlbums.add(
        ExploreAlbum(
          id: '${kind.name}-${lead.id}',
          title: lead.title,
          artist: lead.artist,
          kind: kind,
          categoryId: primary[lead.id]!,
          tracks: members,
          artworkAsset: lead.artworkAsset,
        ),
      );
    }

    List<T> regionOrder<T>(
      List<T> items,
      int regionIndex,
      ExploreRegion region,
      String scope,
      String Function(T) idOf,
    ) {
      if (region == ExploreRegion.france) return List.unmodifiable(items);
      return List.unmodifiable(
        _rotateIfSame<T>(
          _stableOrder<T>(items, '${region.code}:$scope', idOf),
          items.isEmpty ? null : idOf(items.first),
          regionIndex,
          idOf,
        ),
      );
    }

    List<Track> arrangeTracks(int regionIndex, ExploreRegion region) =>
        region == ExploreRegion.france
        ? ordered
        : _rotateIfSame(
            _editorialOrder(ordered, salt: region.code),
            ordered.firstOrNull?.id,
            regionIndex,
            (t) => t.id,
          );

    List<ExploreCategory> buildCategories(
      int regionIndex,
      ExploreRegion region,
      List<ExploreAlbum> regionalAlbums,
      List<Track> regionalSingles,
    ) {
      List<Track> regionalMembers(List<Track> baseMembers, String categoryId) {
        if (region == ExploreRegion.france) return List.unmodifiable(baseMembers);
        return List.unmodifiable(
          _rotateIfSame(
            _editorialOrder(baseMembers, salt: '${region.code}:$categoryId'),
            baseMembers.firstOrNull?.id,
            regionIndex,
            (t) => t.id,
          ),
        );
      }

      ExploreCategory build(
        String id,
        ExploreCategoryKind kind,
        String key,
        List<Track> members,
        List<String> related,
      ) {
        final memberIds = {for (final t in members) t.id};
        final albums = List<ExploreAlbum>.unmodifiable([
          for (final album in regionalAlbums)
            if (album.tracks.any((t) => memberIds.contains(t.id))) album,
        ]);
        final singleEntries = <ExploreAlbum>[
          for (final t in regionalSingles)
            if (memberIds.contains(t.id)) _single(t, primary[t.id]!),
        ];
        final seenArtists = <String>{};
        final categoryArtists = <ExploreArtist>[];
        for (final track in members) {
          if (seenArtists.add(track.artist)) categoryArtists.add(artists[track.artist]!);
        }
        return ExploreCategory(
          id: id,
          kind: kind,
          labelKey: key,
          moodIcon: kind == ExploreCategoryKind.mood ? ExploreMoodIcon.forKey(key) : null,
          artworkAsset: members.firstOrNull?.artworkAsset,
          tracks: members,
          highlights: _cards([...albums, ...singleEntries].take(5)),
          albums: albums,
          artists: categoryArtists,
          relatedCategoryIds: related,
        );
      }

      final categories = <ExploreCategory>[];
      for (final kind in ExploreCategoryKind.values) {
        final specs = kind == ExploreCategoryKind.mood ? _moods : _genres;
        final buckets = kind == ExploreCategoryKind.mood ? moodMembers : genreMembers;
        for (final (i, (id, key)) in specs.indexed) {
          categories.add(
            build(id, kind, key, regionalMembers(buckets[id]!, id), [
              for (var j = 1; j <= 3; j++) specs[(i + j) % specs.length].$1,
            ]),
          );
        }
      }
      return categories;
    }

    ExploreRegionalContent generate(int regionIndex, ExploreRegion region) {
      final albums = regionOrder(releaseAlbums, regionIndex, region, 'albums', (a) => a.id);
      final singles = regionOrder(singleTracks, regionIndex, region, 'singles', (t) => t.id);
      final discoverEntries = singles.isNotEmpty
          ? [for (final t in singles) _single(t, primary[t.id]!)]
          : albums;
      final discover = _cards(discoverEntries.take(6));
      final topAlbums = region == ExploreRegion.france
          ? albums
          : List<ExploreAlbum>.unmodifiable(
              _rotateIfSame(
                _stableOrder(releaseAlbums, '${region.code}:top-albums', (a) => a.id),
                releaseAlbums.firstOrNull?.id,
                regionIndex,
                (a) => a.id,
              ),
            );
      final chartTracks = arrangeTracks(regionIndex, region).take(10);
      final categories = buildCategories(regionIndex, region, albums, singles);
      return ExploreRegionalContent(
        discoverCarousel: discover,
        newAlbums: albums,
        newSingles: singles,
        topAlbums: topAlbums,
        topTracks: [
          for (final (i, t) in chartTracks.indexed)
            ExploreChartEntry(
              rank: i + 1,
              delta: _stableHash('${region.code}:${t.id}') % 7 - 3,
              track: t,
              categoryId: primary[t.id]!,
            ),
        ],
        categoriesById: {for (final c in categories) c.id: c},
      );
    }

    final content = {
      for (final (index, region) in defaultRegions.indexed) region: generate(index, region),
    };
    final base = content[ExploreRegion.france]!;
    return ExploreCatalog(
      tracks: tracks,
      categories: base.categoriesById!.values.toList(growable: false),
      primaryGenreByTrackId: primary,
      discoverCarousel: base.discoverCarousel!,
      newAlbums: base.newAlbums!,
      newSingles: base.newSingles!,
      topAlbums: content.map((region, data) => MapEntry(region, data.topAlbums!)),
      topTracks: content.map((region, data) => MapEntry(region, data.topTracks!)),
      regions: defaultRegions,
      regionalContent: content,
    );
  }
}
