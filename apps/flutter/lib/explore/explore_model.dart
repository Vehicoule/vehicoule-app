import 'dart:math';

import 'package:flutter/foundation.dart' show kDebugMode, kReleaseMode;

import '../playback.g.dart';

enum ExploreCategoryKind { mood, genre }

enum ExploreMoodIcon {
  focus,
  chill,
  workout,
  commute,
  party,
  energy,
  sleep,
  feelGood;

  static final _byKey = values.asNameMap();
  static ExploreMoodIcon? forKey(String key) => _byKey[key];
}

final class ExploreRegion {
  const ExploreRegion({required this.code, this.isGlobal = false, this.label});

  const ExploreRegion.global({this.label}) : code = 'world', isGlobal = true;

  const ExploreRegion.country(this.code, {this.label}) : isGlobal = false;

  static const ExploreRegion world = ExploreRegion.global();
  static const ExploreRegion france = ExploreRegion.country('FR');

  /// Stable identifier (`'world'` for global or ISO-3166-1 alpha-2 country code).
  final String code;
  final bool isGlobal;
  final String? label;

  /// Lowercase key suitable for widget keys and serialization (`'world'`, `'fr'`, `'jp'`, ...).
  String get key => isGlobal ? 'world' : code.toLowerCase();

  String displayName(String Function(String code) localize) =>
      label != null && label!.isNotEmpty ? label! : localize(isGlobal ? 'world' : code);

  @override
  bool operator ==(Object other) =>
      other is ExploreRegion && code == other.code && isGlobal == other.isGlobal;

  @override
  int get hashCode => Object.hash(code, isGlobal);
}

enum ChartKind { tracks, albums }

enum ExploreAlbumKind { album, ep, single }

enum ExploreBadge { newRelease, essential, curated, trending }

enum ReleaseFilterKind { all, subscriptions, category }

final class ReleaseFilter {
  const ReleaseFilter.all() : kind = ReleaseFilterKind.all, categoryId = null;
  const ReleaseFilter.subscriptions() : kind = ReleaseFilterKind.subscriptions, categoryId = null;
  const ReleaseFilter.category(String this.categoryId) : kind = ReleaseFilterKind.category;
  final ReleaseFilterKind kind;
  final String? categoryId;

  @override
  bool operator ==(Object other) =>
      other is ReleaseFilter && kind == other.kind && categoryId == other.categoryId;
  @override
  int get hashCode => Object.hash(kind, categoryId);
}

final class ExploreAlbum {
  ExploreAlbum({
    required this.id,
    required this.title,
    required this.artist,
    required this.kind,
    required this.categoryId,
    required List<Track> tracks,
    this.artworkAsset,
  }) : tracks = List.unmodifiable(tracks);

  final String id;
  final String title;
  final String artist;
  final ExploreAlbumKind kind;
  final String categoryId;
  final List<Track> tracks;
  final String? artworkAsset;
  Track? get leadTrack => tracks.firstOrNull;
}

final class ExploreArtist {
  ExploreArtist({
    required this.id,
    required this.name,
    required this.followed,
    required List<Track> tracks,
    this.artworkAsset,
  }) : tracks = List.unmodifiable(tracks);

  final String id;
  final String name;
  final bool followed;
  final List<Track> tracks;
  final String? artworkAsset;
  Track? get leadTrack => tracks.firstOrNull;
}

final class ExploreCurrent {
  ExploreCurrent.fromAlbum(
    ExploreAlbum album, {
    this.badge = ExploreBadge.newRelease,
    String? cardId,
  }) : id = cardId ?? album.id,
       title = album.title,
       subtitle = album.artist,
       categoryId = album.categoryId,
       leadTrack = album.leadTrack,
       tracks = album.tracks,
       artworkAsset = album.artworkAsset;

  ExploreCurrent({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.badge,
    required this.categoryId,
    this.leadTrack,
    required List<Track> tracks,
    this.artworkAsset,
  }) : tracks = List.unmodifiable(tracks);

  final String id;
  final String title;
  final String subtitle;
  final ExploreBadge badge;
  final String categoryId;
  final Track? leadTrack;
  final List<Track> tracks;
  final String? artworkAsset;
}

final class ExploreChartEntry {
  const ExploreChartEntry({
    required this.rank,
    required this.delta,
    required this.track,
    required this.categoryId,
  }) : assert(rank >= 1);

  final int rank;
  final int delta;
  final Track track;
  final String categoryId;
}

final class ExploreCategory {
  ExploreCategory({
    required this.id,
    required this.kind,
    required this.labelKey,
    this.title,
    this.moodIcon,
    this.artworkAsset,
    required List<Track> tracks,
    required List<ExploreCurrent> highlights,
    required List<ExploreAlbum> albums,
    required List<ExploreArtist> artists,
    required List<String> relatedCategoryIds,
  }) : tracks = List.unmodifiable(tracks),
       highlights = List.unmodifiable(highlights),
       albums = List.unmodifiable(albums),
       artists = List.unmodifiable(artists),
       relatedCategoryIds = List.unmodifiable(relatedCategoryIds);

  final String id;
  final ExploreCategoryKind kind;
  final String labelKey;
  final String? title;
  final ExploreMoodIcon? moodIcon;
  final String? artworkAsset;
  final List<Track> tracks;
  final List<ExploreCurrent> highlights;
  final List<ExploreAlbum> albums;
  final List<ExploreArtist> artists;
  final List<String> relatedCategoryIds;

  String displayTitle(String Function(String key) localize) =>
      title != null && title!.isNotEmpty ? title! : localize(labelKey);
}

final class ExploreRegionalContent {
  ExploreRegionalContent({
    List<ExploreCurrent>? discoverCarousel,
    List<ExploreAlbum>? newAlbums,
    List<Track>? newSingles,
    List<ExploreChartEntry>? topTracks,
    List<ExploreAlbum>? topAlbums,
    Map<String, ExploreCategory>? categoriesById,
  }) : discoverCarousel = discoverCarousel != null ? List.unmodifiable(discoverCarousel) : null,
       newAlbums = newAlbums != null ? List.unmodifiable(newAlbums) : null,
       newSingles = newSingles != null ? List.unmodifiable(newSingles) : null,
       topTracks = topTracks != null ? List.unmodifiable(topTracks) : null,
       topAlbums = topAlbums != null ? List.unmodifiable(topAlbums) : null,
       categoriesById = categoriesById != null ? Map.unmodifiable(categoriesById) : null;

  final List<ExploreCurrent>? discoverCarousel;
  final List<ExploreAlbum>? newAlbums;
  final List<Track>? newSingles;
  final List<ExploreChartEntry>? topTracks;
  final List<ExploreAlbum>? topAlbums;
  final Map<String, ExploreCategory>? categoriesById;
}

final Random _sessionShuffle = Random();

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

Map<ExploreRegion, List<T>> _charts<T>(
  List<ExploreRegion> regions,
  Map<ExploreRegion, List<T>> charts,
) => Map.unmodifiable({
  for (final region in {...regions, ...charts.keys})
    region: List<T>.unmodifiable(charts[region] ?? <T>[]),
});

final class ExploreCatalog {
  ExploreCatalog({
    required List<Track> tracks,
    required List<ExploreCategory> categories,
    required Map<String, String> primaryGenreByTrackId,
    required List<ExploreCurrent> discoverCarousel,
    required List<ExploreAlbum> newAlbums,
    required List<Track> newSingles,
    required Map<ExploreRegion, List<ExploreChartEntry>> topTracks,
    required Map<ExploreRegion, List<ExploreAlbum>> topAlbums,
    List<ExploreRegion>? regions,
    Map<ExploreRegion, ExploreRegionalContent> regionalContent = const {},
    Random? shuffleRandom,
  }) : tracks = List.unmodifiable(tracks),
       categories = List.unmodifiable(categories),
       _primary = Map.unmodifiable(primaryGenreByTrackId),
       discoverCarousel = List.unmodifiable(discoverCarousel),
       newAlbums = List.unmodifiable(newAlbums),
       newSingles = List.unmodifiable(newSingles),
       _regional = Map.unmodifiable(regionalContent),
       _shuffle = shuffleRandom ?? _sessionShuffle {
    this.regions = List.unmodifiable(
      regions ?? {...topTracks.keys, ...topAlbums.keys, ...regionalContent.keys},
    );
    this.topTracks = _charts(this.regions, topTracks);
    this.topAlbums = _charts(this.regions, topAlbums);
  }

  factory ExploreCatalog.fromTracks(List<Track> tracks) =>
      ExploreCatalogSource.defaultSource.build(tracks);

  final List<Track> tracks;
  final List<ExploreCategory> categories;
  final Map<String, String> _primary;
  final List<ExploreCurrent> discoverCarousel;
  final List<ExploreAlbum> newAlbums;
  final List<Track> newSingles;
  late final List<ExploreRegion> regions;
  late final Map<ExploreRegion, List<ExploreChartEntry>> topTracks;
  late final Map<ExploreRegion, List<ExploreAlbum>> topAlbums;
  final Map<ExploreRegion, ExploreRegionalContent> _regional;
  final Random _shuffle;
  late final Map<String, ExploreCategory> categoriesById = Map.unmodifiable({
    for (final c in categories) c.id: c,
  });
  late final List<ExploreCategory> moods = List.unmodifiable(
    categories.where((c) => c.kind == ExploreCategoryKind.mood),
  );
  late final List<ExploreCategory> genres = List.unmodifiable(
    categories.where((c) => c.kind == ExploreCategoryKind.genre),
  );
  late final List<String> categoryOrder = List.unmodifiable(categories.map((c) => c.id));
  late final List<String> genreIds = List.unmodifiable(genres.map((c) => c.id));
  late final List<String> moodIds = List.unmodifiable(moods.map((c) => c.id));
  late final _followed = {
    for (final c in categories)
      for (final a in c.artists)
        if (a.followed) a.name,
  };

  ExploreRegion get defaultRegion => regions.contains(ExploreRegion.france)
      ? ExploreRegion.france
      : (regions.firstOrNull ?? ExploreRegion.world);

  ExploreRegion resolveRegion(ExploreRegion? region) {
    if (region == null || regions.isEmpty) return defaultRegion;
    if (regions.contains(region)) return region;
    return defaultRegion;
  }

  ExploreCategory? categoryFor(String id, {ExploreRegion? region}) =>
      _regional[region]?.categoriesById?[id] ?? categoriesById[id];

  ReleaseFilter resolveFilter(ReleaseFilter filter, ExploreRegion region) =>
      filter.categoryId != null && categoryFor(filter.categoryId!, region: region) == null
      ? const ReleaseFilter.all()
      : filter;

  List<ExploreCategory> moodsFor(ExploreRegion? region) =>
      List.unmodifiable([for (final c in moods) categoryFor(c.id, region: region) ?? c]);

  List<ExploreArtist> followedArtistsFor(ExploreRegion? region) {
    final seen = <String>{};
    return List.unmodifiable([
      for (final base in categories)
        for (final artist in (categoryFor(base.id, region: region) ?? base).artists)
          if (artist.followed && seen.add(artist.id)) artist,
    ]);
  }

  Set<String> _followedNamesFor(ExploreRegion? region) {
    if (region == null || _regional[region]?.categoriesById == null) return _followed;
    return {for (final a in followedArtistsFor(region)) a.name};
  }

  String? primaryGenreIdForTrack(String trackId) => _primary[trackId];

  List<ExploreCurrent> discoverCarouselFor(ExploreRegion? region) =>
      _regional[region]?.discoverCarousel ?? discoverCarousel;

  List<ExploreAlbum> newAlbumsFor(ExploreRegion? region) =>
      _regional[region]?.newAlbums ?? newAlbums;

  List<Track> newSinglesFor(ExploreRegion? region) => _regional[region]?.newSingles ?? newSingles;

  List<ExploreChartEntry> topTracksFor(ExploreRegion region) =>
      _regional[region]?.topTracks ?? topTracks[region] ?? const <ExploreChartEntry>[];

  List<ExploreAlbum> topAlbumsFor(ExploreRegion region) =>
      _regional[region]?.topAlbums ?? topAlbums[region] ?? const <ExploreAlbum>[];

  List<ExploreAlbum> filteredAlbums(ReleaseFilter filter, {ExploreRegion? region}) {
    switch (filter.kind) {
      case ReleaseFilterKind.all:
        return newAlbumsFor(region);
      case ReleaseFilterKind.subscriptions:
        final followed = _followedNamesFor(region);
        return List.unmodifiable(
          newAlbumsFor(region).where((item) => followed.contains(item.artist)),
        );
      case ReleaseFilterKind.category:
        return categoryFor(filter.categoryId!, region: region)?.albums ?? const [];
    }
  }

  List<Track> filteredSingles(ReleaseFilter filter, {ExploreRegion? region}) {
    switch (filter.kind) {
      case ReleaseFilterKind.all:
        return newSinglesFor(region);
      case ReleaseFilterKind.subscriptions:
        final followed = _followedNamesFor(region);
        return List.unmodifiable(
          newSinglesFor(region).where((item) => followed.contains(item.artist)),
        );
      case ReleaseFilterKind.category:
        return categoryFor(filter.categoryId!, region: region)?.tracks ?? const [];
    }
  }

  Track? shuffleFrom(Iterable<Track> tracks, {String? excludingTrackId, Random? random}) {
    final seen = <String>{};
    final choices = <Track>[
      for (final track in tracks)
        if (track.id != excludingTrackId && seen.add(track.id)) track,
    ];
    if (choices.isEmpty) return null;
    return choices[(random ?? _shuffle).nextInt(choices.length)];
  }

  Track? shuffleTrackFor(
    String categoryId, {
    ExploreRegion? region,
    String? excludingTrackId,
    Random? random,
  }) => shuffleFrom(
    categoryFor(categoryId, region: region)?.tracks ?? const [],
    excludingTrackId: excludingTrackId,
    random: random,
  );
}

const _forceLocalExplore = !kReleaseMode && bool.fromEnvironment('VEHICOULE_LOCAL_EXPLORE');

abstract interface class ExploreCatalogSource {
  static const ExploreCatalogSource defaultSource = (kDebugMode || _forceLocalExplore)
      ? LocalDebugExploreSource()
      : EmptyExploreCatalogSource();

  ExploreCatalog build(List<Track> tracks);
}

/// Release-safe catalog source that never fabricates local editorial shelves,
/// categories, charts, releases, regions, or followed artists.
final class EmptyExploreCatalogSource implements ExploreCatalogSource {
  const EmptyExploreCatalogSource();

  @override
  ExploreCatalog build(List<Track> tracks) => ExploreCatalog(
    tracks: const [],
    categories: const [],
    primaryGenreByTrackId: const {},
    discoverCarousel: const [],
    newAlbums: const [],
    newSingles: const [],
    topTracks: const {},
    topAlbums: const {},
    regions: const [],
  );
}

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

    final baseReleases = ordered.map((t) => _single(t, primary[t.id]!)).toList();
    final topAlbums = <ExploreRegion, List<ExploreAlbum>>{};
    final topTracks = <ExploreRegion, List<ExploreChartEntry>>{};
    final regionalContent = <ExploreRegion, ExploreRegionalContent>{};

    for (final (regionIndex, region) in defaultRegions.indexed) {
      final regionOrdered = region == ExploreRegion.france
          ? ordered
          : _rotateIfSameLead(
              _editorialOrder(ordered, salt: region.code),
              ordered.firstOrNull?.id,
              regionIndex,
            );
      final regionReleases = region == ExploreRegion.france
          ? baseReleases
          : regionOrdered.map((t) => _single(t, primary[t.id]!)).toList();
      final regionChartAlbums = regionReleases.take(10).toList();
      final regionChartTracks = [
        for (final (i, a) in regionChartAlbums.indexed)
          ExploreChartEntry(
            rank: i + 1,
            delta: _stableHash('${region.code}:${a.id}') % 7 - 3,
            track: a.leadTrack!,
            categoryId: a.categoryId,
          ),
      ];
      topAlbums[region] = regionChartAlbums;
      topTracks[region] = regionChartTracks;

      if (region == ExploreRegion.france) continue;
      final regionCategories = <String, ExploreCategory>{};
      for (final base in categories) {
        final members = _rotateIfSameLead(
          _editorialOrder(base.tracks, salt: '${region.code}:${base.id}'),
          base.tracks.firstOrNull?.id,
          regionIndex,
        );
        regionCategories[base.id] = category(
          base.id,
          base.kind,
          base.labelKey,
          members,
          base.relatedCategoryIds,
          fallbackArtwork: base.artworkAsset,
        );
      }

      regionalContent[region] = ExploreRegionalContent(
        discoverCarousel: _cards(regionReleases.take(6)),
        newAlbums: regionReleases,
        newSingles: regionOrdered.take(9).toList(),
        categoriesById: regionCategories,
      );
    }

    return ExploreCatalog(
      tracks: tracks,
      categories: categories,
      primaryGenreByTrackId: primary,
      discoverCarousel: _cards(baseReleases.take(6)),
      newAlbums: baseReleases,
      newSingles: ordered.take(9).toList(),
      topAlbums: topAlbums,
      topTracks: topTracks,
      regions: defaultRegions,
      regionalContent: regionalContent,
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

Track _cloneTrack(Track t) =>
    Track(id: t.id, title: t.title, artist: t.artist, liked: t.liked, artworkAsset: t.artworkAsset);

// Excludes `liked` so favorite toggles do not rebuild the catalog or reset cache state.
bool _metadataMatches(List<Track> incoming, List<Track> cached) {
  if (incoming.length != cached.length) return false;
  for (var i = 0; i < incoming.length; i++) {
    final a = incoming[i];
    final b = cached[i];
    if (a.id != b.id ||
        a.title != b.title ||
        a.artist != b.artist ||
        a.artworkAsset != b.artworkAsset) {
      return false;
    }
  }
  return true;
}

typedef ExploreSyncResult = ({ExploreCatalog catalog, bool catalogChanged, bool likedChanged});

final class CachedExploreRepository {
  CachedExploreRepository({
    ExploreCatalogSource? source,
    this._ttl = const Duration(hours: 6),
    DateTime Function()? clock,
  }) : _source = source ?? ExploreCatalogSource.defaultSource,
       _clock = clock ?? DateTime.now;
  final ExploreCatalogSource _source;
  final Duration _ttl;
  final DateTime Function() _clock;
  ({ExploreCatalog catalog, DateTime timestamp, List<Track> tracks})? _cache;

  ExploreCatalog getCatalog(List<Track> tracks) => syncCatalog(tracks).catalog;

  ExploreSyncResult syncCatalog(List<Track> tracks) {
    final now = _clock();
    final cache = _cache;
    if (cache != null &&
        !now.isBefore(cache.timestamp) &&
        now.difference(cache.timestamp) < _ttl &&
        _metadataMatches(tracks, cache.tracks)) {
      var likedChanged = false;
      for (var i = 0; i < tracks.length; i++) {
        final liked = tracks[i].liked;
        if (cache.tracks[i].liked != liked) {
          cache.tracks[i].liked = liked;
          likedChanged = true;
        }
      }
      return (catalog: cache.catalog, catalogChanged: false, likedChanged: likedChanged);
    }
    // Clone mutable Pigeon Track instances so external mutations never silently
    // alias cached track metadata before the next metadata check.
    final owned = [for (final t in tracks) _cloneTrack(t)];
    final catalog = _source.build(owned);
    _cache = (catalog: catalog, timestamp: now, tracks: owned);
    return (catalog: catalog, catalogChanged: true, likedChanged: true);
  }

  void invalidate() => _cache = null;
}
