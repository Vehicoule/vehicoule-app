import 'dart:async';

import 'artwork_source.dart';

class _CacheEntry {
  _CacheEntry(this.payload, this.bytes);

  /// Null payload marks a negatively cached miss.
  final ArtworkPayload? payload;

  /// Encoded byte size; zero for cached misses.
  final int bytes;
}

class _InFlight {
  _InFlight(this.completer);

  final Completer<ArtworkPayload?> completer;
  bool cancelled = false;

  /// Invalidates the load: waiters complete with null and the result is never
  /// committed to the cache.
  void cancel() {
    cancelled = true;
    if (!completer.isCompleted) completer.complete(null);
  }
}

/// Bounded LRU cache with singleflight deduplication for host artwork.
///
/// Concurrent [load] calls for the same media ID share one [ArtworkByteSource]
/// call, so a grid of tiles requesting the same artwork triggers a single
/// platform call. Both hits and misses (null) are cached: tracks and playlists
/// without art never re-hit the platform channel while scrolling.
///
/// [evict], [clear] and [dispose] invalidate in-flight work as well as cached
/// entries: a cancelled load completes its waiters with null and never commits
/// its result, following the cancellation rules in docs/ARCHITECTURE.md.
class ArtworkStore {
  ArtworkStore(this._source, {this.maxEntries = 96, this.maxBytes = 32 * 1024 * 1024})
    : assert(maxEntries > 0),
      assert(maxBytes > 0);

  final ArtworkByteSource _source;

  /// Maximum number of cached entries (hits and misses combined).
  final int maxEntries;

  /// Maximum total encoded bytes held by cached hits.
  final int maxBytes;

  /// Insertion-ordered map doubling as the LRU list: the first key is the
  /// least recently used entry, the last key the most recently used one.
  final Map<String, _CacheEntry> _cache = <String, _CacheEntry>{};
  final Map<String, _InFlight> _inFlight = <String, _InFlight>{};
  final Map<String, int> _mediaEpochs = <String, int>{};
  int _epoch = 0;
  int _nextEpoch = 0;
  int _cachedBytes = 0;
  bool _disposed = false;

  /// Monotonic invalidation counter for [mediaId], bumped by [clear] and
  /// [evict] so framework [ImageCache] keys rotate when library artwork updates.
  int epochFor(String mediaId) => _mediaEpochs[mediaId] ?? _epoch;

  /// Returns the cached or freshly loaded artwork for [mediaId].
  ///
  /// Returns null when [mediaId] is empty, after [dispose], and when the load
  /// was invalidated by [evict], [clear] or [dispose] while in flight. Source
  /// errors propagate to every waiter of the shared call and are not cached, so
  /// a later [load] retries the source.
  Future<ArtworkPayload?> load(String mediaId) {
    if (mediaId.isEmpty || _disposed) return Future<ArtworkPayload?>.value(null);
    final entry = _cache[mediaId];
    if (entry != null) {
      _touch(mediaId, entry);
      return Future<ArtworkPayload?>.value(entry.payload);
    }
    final pending = _inFlight[mediaId];
    if (pending != null) return pending.completer.future;
    final inFlight = _InFlight(Completer<ArtworkPayload?>());
    _inFlight[mediaId] = inFlight;
    _fetch(mediaId, inFlight);
    return inFlight.completer.future;
  }

  Future<void> _fetch(String mediaId, _InFlight inFlight) async {
    ArtworkPayload? payload;
    Object? error;
    StackTrace? stackTrace;
    try {
      payload = await _source.loadMediaArtwork(mediaId);
    } catch (e, s) {
      error = e;
      stackTrace = s;
    }
    if (inFlight.cancelled || _disposed) {
      // Invalidated while running: never commit the result.
      if (identical(_inFlight[mediaId], inFlight)) _inFlight.remove(mediaId);
      if (!inFlight.completer.isCompleted) inFlight.completer.complete(null);
      return;
    }
    _inFlight.remove(mediaId);
    if (error != null) {
      inFlight.completer.completeError(error, stackTrace);
      return;
    }
    _put(mediaId, payload);
    inFlight.completer.complete(payload);
  }

  /// Marks [mediaId] as most recently used.
  void _touch(String mediaId, _CacheEntry entry) {
    _cache.remove(mediaId);
    _cache[mediaId] = entry;
  }

  void _put(String mediaId, ArtworkPayload? payload) {
    final bytes = payload?.bytes.lengthInBytes ?? 0;
    // A payload over the whole byte budget is never cached: caching it would
    // evict every other entry and itself on the next insert anyway.
    if (bytes > maxBytes) return;
    final old = _cache.remove(mediaId);
    if (old != null) _cachedBytes -= old.bytes;
    _cache[mediaId] = _CacheEntry(payload, bytes);
    _cachedBytes += bytes;
    while (_cache.length > maxEntries || _cachedBytes > maxBytes) {
      final lru = _cache.keys.first;
      _cachedBytes -= _cache.remove(lru)!.bytes;
    }
  }

  /// Drops the cached entry for [mediaId] and invalidates any in-flight load,
  /// whose waiters complete with null and whose result is never cached.
  void evict(String mediaId) {
    final entry = _cache.remove(mediaId);
    if (entry != null) _cachedBytes -= entry.bytes;
    _mediaEpochs[mediaId] = ++_nextEpoch;
    _inFlight.remove(mediaId)?.cancel();
  }

  /// Drops every cached entry and invalidates all in-flight loads.
  void clear() {
    _cache.clear();
    _mediaEpochs.clear();
    _epoch = ++_nextEpoch;
    _cachedBytes = 0;
    final pending = _inFlight.values.toList(growable: false);
    _inFlight.clear();
    for (final inFlight in pending) {
      inFlight.cancel();
    }
  }

  /// Permanently stops the store: [load] returns null and nothing is cached.
  void dispose() {
    _disposed = true;
    clear();
  }
}
