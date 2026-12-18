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

List<Track> _rotateIfSameLead(List<Track> candidate, String? avoidLeadId, int shift) {
  if (candidate.length <= 1 || avoidLeadId == null || candidate.first.id != avoidLeadId) {
    return candidate;
  }
  final offset = 1 + (shift % (candidate.length - 1));
  return [...candidate.sublist(offset), ...candidate.sublist(0, offset)];
}

// Playback exposes no album metadata. Represent each release as a single.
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

  @override
  ExploreCatalog build(List<Track> tracks) {
    final ordered = _editorialOrder(tracks);
    final primary = {for (final t in ordered) t.id: _genres[_stableHash(t.id) % _genres.length].$1};
    final byArtist = <String, List<Track>>{};
    for (final t in ordered) {
      (byArtist[t.artist] ??= []).add(t);
    }
    final artists = {
      for (final (i, entry) in byArtist.entries.indexed)
        entry.key: ExploreArtist(
          id: entry.key,
          name: entry.key,
          followed: i.isEven,
          tracks: entry.value,
          artworkAsset: entry.value.first.artworkAsset,
        ),
    };
    ExploreCategory category(
      String id,
      ExploreCategoryKind kind,
      String key,
      List<Track> members,
      List<String> related, {
      String? fallbackArtwork,
    }) {
      final albums = members.map((t) => _single(t, id)).toList();
      return ExploreCategory(
        id: id,
        kind: kind,
        labelKey: key,
        moodIcon: kind == ExploreCategoryKind.mood ? ExploreMoodIcon.forKey(key) : null,
        artworkAsset: members.firstOrNull?.artworkAsset ?? fallbackArtwork,
        tracks: members,
        highlights: _cards(albums.take(5)),
        albums: albums,
        artists: [for (final name in members.map((t) => t.artist).toSet()) artists[name]!],
        relatedCategoryIds: related,
      );
    }

    final categories = <ExploreCategory>[];
    for (final kind in ExploreCategoryKind.values) {
      final specs = kind == ExploreCategoryKind.mood ? _moods : _genres;
      final buckets = {for (final spec in specs) spec.$1: <Track>[]};
      for (final t in ordered) {
        final id = kind == ExploreCategoryKind.genre
            ? primary[t.id]!
            : specs[(_stableHash(t.id) >> 16) % specs.length].$1;
        buckets[id]!.add(t);
      }
      for (final (i, (id, key)) in specs.indexed) {
        final members = buckets[id]!;
        // Fill sparse shelves from the same playable library.
        final seen = members.map((t) => t.id).toSet();
        for (var j = 0; j < ordered.length && members.length < 6; j++) {
          final t = ordered[(i + j) % ordered.length];
          if (seen.add(t.id)) members.add(t);
        }
        categories.add(
          category(id, kind, key, members, [
            for (var j = 1; j <= 3; j++) specs[(i + j) % specs.length].$1,
          ]),
        );
      }
    }

    ExploreRegionalContent generate(int index, ExploreRegion region) {
      List<Track> arrange(List<Track> source, String salt) => region == ExploreRegion.france
          ? source
          : _rotateIfSameLead(_editorialOrder(source, salt: salt), source.firstOrNull?.id, index);

      final regional = arrange(ordered, region.code);
      final releases = [for (final track in regional) _single(track, primary[track.id]!)];
      final chart = releases.take(10).toList();
      return ExploreRegionalContent(
        discoverCarousel: _cards(releases.take(6)),
        newAlbums: releases,
        newSingles: regional.take(9).toList(),
        topAlbums: chart,
        topTracks: [
          for (final (i, album) in chart.indexed)
            ExploreChartEntry(
              rank: i + 1,
              delta: _stableHash('${region.code}:${album.id}') % 7 - 3,
              track: album.leadTrack!,
              categoryId: album.categoryId,
            ),
        ],
        categoriesById: region == ExploreRegion.france
            ? null
            : {
                for (final base in categories)
                  base.id: category(
                    base.id,
                    base.kind,
                    base.labelKey,
                    arrange(base.tracks, '${region.code}:${base.id}'),
                    base.relatedCategoryIds,
                    fallbackArtwork: base.artworkAsset,
                  ),
              },
      );
    }

    final content = {
      for (final (index, region) in defaultRegions.indexed) region: generate(index, region),
    };
    final base = content[ExploreRegion.france]!;
    return ExploreCatalog(
      tracks: tracks,
      categories: categories,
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

  List<ExploreCurrent> _cards(Iterable<ExploreAlbum> albums) => [
    for (final (i, a) in albums.indexed)
      _card(a, ExploreBadge.values[i % ExploreBadge.values.length]),
  ];

  ExploreCurrent _card(ExploreAlbum album, ExploreBadge badge) => ExploreCurrent.fromAlbum(
    album,
    badge: badge,
    cardId: '${badge.name}-${album.categoryId}-${album.id}',
  );
}
