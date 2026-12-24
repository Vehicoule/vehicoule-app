import 'dart:math';
import 'dart:ui' show Locale;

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
    this.providerName,
  }) : tracks = List.unmodifiable(tracks);

  final String id;
  final String title;
  final String artist;
  final ExploreAlbumKind kind;
  final String categoryId;
  final List<Track> tracks;
  final String? artworkAsset;

  /// Display name of the remote provider plugin that supplied this album,
  /// or `null` for local/debug content. Rendered as a monochrome attribution
  /// badge per docs/PLAN.md §2 ("Catalog shelves keep their provider attribution").
  final String? providerName;

  Track? get leadTrack => tracks.firstOrNull;
}

final class ExploreArtist {
  ExploreArtist({
    required this.id,
    required this.name,
    required this.followed,
    required List<Track> tracks,
    this.artworkAsset,
    this.providerName,
  }) : tracks = List.unmodifiable(tracks);

  final String id;
  final String name;
  final bool followed;
  final List<Track> tracks;
  final String? artworkAsset;

  /// Display name of the remote provider plugin that supplied this artist,
  /// or `null` for local/debug content.
  final String? providerName;

  Track? get leadTrack => tracks.firstOrNull;
}

final class ExploreCurrent {
  ExploreCurrent.fromAlbum(
    ExploreAlbum album, {
    this.badge = ExploreBadge.newRelease,
    String? cardId,
    this.providerName,
  }) : id = cardId ?? album.id,
       albumId = album.id,
       title = album.title,
       subtitle = album.artist,
       categoryId = album.categoryId,
       leadTrack = album.leadTrack,
       tracks = album.tracks,
       artworkAsset = album.artworkAsset;

  final String id;
  final String albumId;
  final String title;
  final String subtitle;
  final ExploreBadge badge;
  final String categoryId;
  final Track? leadTrack;
  final List<Track> tracks;
  final String? artworkAsset;

  /// Display name of the remote provider plugin that supplied this card,
  /// or `null` for local/debug content.
  final String? providerName;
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
    this.providerName,
    this.colorArgb,
    this.browseId,
    this.params,
    this.pluginId,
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

  /// Display name of the remote provider plugin that supplied this shelf,
  /// or `null` for local/debug content. Rendered as a monochrome attribution
  /// badge on the shelf heading per docs/PLAN.md §2.
  final String? providerName;

  /// Real YTM ARGB stripe color from the originating `musicNavigationButtonRenderer`
  /// (wire 1.2 `CatalogNavButton.colorArgb`), or `null` for categories that
  /// were not built from a provider navigation button.
  final int? colorArgb;

  /// Target browse ID of the originating navigation button (wire 1.2+),
  /// preserved for drill-down navigation.
  final String? browseId;

  /// Innertube browse params token of the originating navigation button
  /// (wire 1.2+), preserved for `catalogCategory` drill-down.
  final String? params;

  /// Opaque id of the provider plugin that supplied the navigation button,
  /// required to route a `catalogCategory` drill-down call.
  final String? pluginId;

  /// Whether this category can load content on demand through a wire-1.2
  /// `catalogCategory` drill-down (a real provider navigation button).
  bool get hasDrillDown => params != null && params!.isNotEmpty;

  bool get hasContent =>
      tracks.isNotEmpty || albums.isNotEmpty || artists.isNotEmpty || hasDrillDown;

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
  ExploreRegion get defaultRegion => regions.contains(ExploreRegion.world)
      ? ExploreRegion.world
      : (regions.firstOrNull ?? ExploreRegion.world);

  /// Picks the default region from the active locale: an explicit country code
  /// that exists in [regions] wins, bare French maps to France, and everything
  /// else falls back to the global region.
  ExploreRegion defaultRegionFor(Locale? locale) {
    final country = locale?.countryCode;
    if (country != null && country.isNotEmpty) {
      final match = ExploreRegion.country(country.toUpperCase());
      if (regions.contains(match)) return match;
    } else if (locale?.languageCode == 'fr' && regions.contains(ExploreRegion.france)) {
      return ExploreRegion.france;
    }
    return defaultRegion;
  }

  ExploreRegion resolveRegion(ExploreRegion? region) {
    if (region == null || regions.isEmpty) return defaultRegion;
    if (regions.contains(region)) return region;
    return defaultRegion;
  }

  final _views = <ExploreRegion, ExploreView>{};

  ExploreView forRegion(ExploreRegion? requested) {
    final region = resolveRegion(requested);
    return _views.putIfAbsent(region, () => ExploreView._(this, region, _regional[region]));
  }

  String? primaryGenreIdForTrack(String trackId) => _primary[trackId];

  Track? shuffleFrom(Iterable<Track> tracks, {String? excludingTrackId, Random? random}) {
    final seen = <String>{};
    final choices = <Track>[
      for (final track in tracks)
        if (track.id != excludingTrackId && seen.add(track.id)) track,
    ];
    if (choices.isEmpty) return null;
    return choices[(random ?? _shuffle).nextInt(choices.length)];
  }
}

final class ExploreView {
  ExploreView._(ExploreCatalog catalog, this.region, ExploreRegionalContent? overrides)
    : discover = overrides?.discoverCarousel ?? catalog.discoverCarousel,
      albums = overrides?.newAlbums ?? catalog.newAlbums,
      singles = overrides?.newSingles ?? catalog.newSingles,
      topTracks = overrides?.topTracks ?? catalog.topTracks[region] ?? const [],
      topAlbums = overrides?.topAlbums ?? catalog.topAlbums[region] ?? const [],
      categoriesById = overrides?.categoriesById == null
          ? catalog.categoriesById
          : Map.unmodifiable({...catalog.categoriesById, ...?overrides?.categoriesById});

  final ExploreRegion region;
  final List<ExploreCurrent> discover;
  final List<ExploreAlbum> albums, topAlbums;
  final List<Track> singles;
  final List<ExploreChartEntry> topTracks;
  final Map<String, ExploreCategory> categoriesById;
  late final List<ExploreCategory> moods = List.unmodifiable(
    categoriesById.values.where((c) => c.kind == ExploreCategoryKind.mood),
  );
  late final List<ExploreCategory> genres = List.unmodifiable(
    categoriesById.values.where((c) => c.kind == ExploreCategoryKind.genre),
  );

  Iterable<ExploreCategory> orderedGenres(Iterable<String> ranking) sync* {
    final seen = <String>{};
    for (final id in ranking.followedBy(genres.map((c) => c.id))) {
      final category = categoriesById[id];
      if (category != null && category.kind == ExploreCategoryKind.genre && seen.add(id)) {
        yield category;
      }
    }
  }

  late final List<ExploreArtist> followedArtists = _followedArtists();
  List<ExploreArtist> _followedArtists() {
    final seen = <String>{};
    return List.unmodifiable([
      for (final category in categoriesById.values)
        for (final artist in category.artists)
          if (artist.followed && seen.add(artist.id)) artist,
    ]);
  }

  late final Map<String, ExploreAlbum> albumsById = _albumsById();
  Map<String, ExploreAlbum> _albumsById() {
    final map = <String, ExploreAlbum>{};
    for (final album in albums) {
      map.putIfAbsent(album.id, () => album);
    }
    for (final album in topAlbums) {
      map.putIfAbsent(album.id, () => album);
    }
    for (final category in categoriesById.values) {
      for (final album in category.albums) {
        map.putIfAbsent(album.id, () => album);
      }
    }
    return Map.unmodifiable(map);
  }

  late final Map<String, ExploreArtist> artistsById = _artistsById();
  Map<String, ExploreArtist> _artistsById() {
    final map = <String, ExploreArtist>{};
    for (final category in categoriesById.values) {
      for (final artist in category.artists) {
        map.putIfAbsent(artist.id, () => artist);
      }
    }
    return Map.unmodifiable(map);
  }

  late final _followed = followedArtists.map((artist) => artist.name).toSet();

  ReleaseFilter resolveFilter(ReleaseFilter filter) =>
      filter.categoryId != null && !categoriesById.containsKey(filter.categoryId)
      ? const ReleaseFilter.all()
      : filter;

  List<ExploreAlbum> filteredAlbums(ReleaseFilter filter) => switch (filter.kind) {
    ReleaseFilterKind.all => albums,
    ReleaseFilterKind.subscriptions => List.unmodifiable(
      albums.where((a) => _followed.contains(a.artist)),
    ),
    ReleaseFilterKind.category => categoriesById[filter.categoryId]?.albums ?? const [],
  };

  List<Track> filteredSingles(ReleaseFilter filter) => switch (filter.kind) {
    ReleaseFilterKind.all => singles,
    ReleaseFilterKind.subscriptions => List.unmodifiable(
      singles.where((t) => _followed.contains(t.artist)),
    ),
    ReleaseFilterKind.category => List.unmodifiable(
      singles.where((t) => categoriesById[filter.categoryId]?.tracks.contains(t) ?? false),
    ),
  };
}
