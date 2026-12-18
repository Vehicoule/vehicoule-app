import 'package:flutter/foundation.dart' show kDebugMode, kReleaseMode;

import '../playback.g.dart';
import 'explore_model.dart';

part 'debug_catalog.dart';

const useLocalExplore =
    !kReleaseMode && (kDebugMode || bool.fromEnvironment('VEHICOULE_LOCAL_EXPLORE'));

bool resolveUseLocalExplore({
  required bool isDebug,
  required bool isRelease,
  required bool localExploreDefine,
}) => !isRelease && (isDebug || localExploreDefine);

abstract interface class ExploreCatalogSource {
  static const ExploreCatalogSource defaultSource = useLocalExplore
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
