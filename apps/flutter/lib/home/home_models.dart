import 'package:flutter/foundation.dart';

import '../playback.g.dart';

/// Kind of a remote catalog item, mirroring the plugin contract kinds.
enum HomeItemKind {
  track,
  album,
  artist,
  playlist;

  /// Parses a contract kind name. Unknown kinds return null so callers can
  /// skip hits outside the requested universe (PLAN.md §2).
  static HomeItemKind? tryParse(String name) => switch (name) {
    'track' => HomeItemKind.track,
    'album' => HomeItemKind.album,
    'artist' => HomeItemKind.artist,
    'playlist' => HomeItemKind.playlist,
    _ => null,
  };
}

/// A single item on an attributed remote Home shelf.
///
/// [artworkAsset] is an opaque host-issued asset key rendered through `Cover`;
/// raw provider URLs and paths never reach Dart (PLAN.md §4).
@immutable
final class HomeShelfItem {
  const HomeShelfItem({
    required this.pluginId,
    required this.providerId,
    required this.kind,
    required this.title,
    this.subtitle,
    this.artworkAsset,
    this.explicit = false,
  });

  final String pluginId;
  final String providerId;
  final HomeItemKind kind;
  final String title;
  final String? subtitle;
  final String? artworkAsset;
  final bool explicit;
}

/// A remote catalog shelf that keeps its provider attribution
/// (PLAN.md §2: "Catalog shelves keep their provider attribution").
@immutable
final class AttributedHomeShelf {
  const AttributedHomeShelf({
    required this.id,
    required this.pluginId,
    required this.providerName,
    required this.title,
    this.subtitle,
    required this.items,
  });

  final String id;
  final String pluginId;
  final String providerName;
  final String title;
  final String? subtitle;
  final List<HomeShelfItem> items;
}

/// Immutable match of the Rust `HomeSnapshot`, scoped to what Home renders.
@immutable
final class HomeSnapshotData {
  const HomeSnapshotData({
    required this.version,
    this.resumeItems = const [],
    this.randomPick,
    this.shelves = const [],
  });

  final int version;
  final List<Track> resumeItems;
  final Track? randomPick;
  final List<AttributedHomeShelf> shelves;
}

/// Detail payload for one remote album, artist or playlist card opened from a
/// Home shelf.
@immutable
final class ShelfDetailData {
  const ShelfDetailData({
    required this.pluginId,
    required this.providerId,
    required this.providerName,
    required this.kind,
    required this.title,
    this.subtitle,
    this.artworkAsset,
    this.tracks = const [],
  });

  final String pluginId;
  final String providerId;
  final String providerName;
  final HomeItemKind kind;
  final String title;
  final String? subtitle;
  final String? artworkAsset;
  final List<HomeShelfItem> tracks;
}

/// Host bridge for Home catalog reads.
///
/// [readHomeSnapshot] must stay offline (local snapshot read only): the
/// controller never triggers network on its own, so an installation without
/// plugins stays network-idle by construction (PLAN.md §2). Only [refreshHome],
/// called from an explicit user pull, may reach remote sources.
abstract interface class HomeCatalogGateway {
  /// Reads the current Home snapshot without any network access. Returns null
  /// when the host has no snapshot (for example no active plugin).
  Future<HomeSnapshotData?> readHomeSnapshot();

  /// Re-reads the Home snapshot, refreshing remote shelves. Returns null when
  /// no remote source answered (offline-clean empty state).
  Future<HomeSnapshotData?> refreshHome();

  /// Loads the track listing for one remote album, artist or playlist card.
  /// Returns null when the host cannot resolve the shelf.
  Future<ShelfDetailData?> loadShelfDetail(String pluginId, String providerId, HomeItemKind kind);

  /// Ingests a remote track into the library and starts playback. Returns a
  /// user-visible problem message, or null on success.
  Future<String?> ingestAndPlayTrack(HomeShelfItem item);
}

/// Upper bound on how many tracks following a tapped remote detail row a
/// single tap may enqueue as ordered context.
const int remoteDetailContextFollowLimit = 50;

/// Returns the tapped occurrence and at most [remoteDetailContextFollowLimit]
/// following occurrences in display order, preserving duplicate rows.
///
/// The result starts at [tappedIndex] so the host resolves the tapped
/// occurrence unambiguously even when the same opaque ID appears several
/// times in one detail. Mirrors `queueContextSuffix` in music_library.dart
/// for remote [HomeShelfItem] rows.
List<HomeShelfItem> remoteDetailContextSuffix(List<HomeShelfItem> items, int tappedIndex) {
  if (tappedIndex < 0 || tappedIndex >= items.length) {
    throw ArgumentError.value(tappedIndex, 'tappedIndex', 'must identify an occurrence in items');
  }
  final remaining = items.length - tappedIndex;
  final count = remaining < remoteDetailContextFollowLimit + 1
      ? remaining
      : remoteDetailContextFollowLimit + 1;
  return [for (var i = 0; i < count; i++) items[tappedIndex + i]];
}

/// Optional ordered-context playback capability for [HomeCatalogGateway].
///
/// Remote album, playlist and artist detail surfaces hand gateways
/// implementing this interface the tapped row's ordered context — the tapped
/// item followed by up to [remoteDetailContextFollowLimit] following rows in
/// display order, duplicate occurrences preserved (see
/// [remoteDetailContextSuffix]). The host starts playback of the tapped item
/// and appends the following tracks after it without replacing or reordering
/// existing queue entries.
///
/// Gateways without this capability keep the single-track
/// [HomeCatalogGateway.ingestAndPlayTrack] behavior, so existing hosts and
/// test fakes are unaffected.
abstract interface class RemoteDetailContextGateway {
  /// Ingests [item] and starts playback, then appends the tracks following it
  /// in [orderedContext] to the queue in order.
  ///
  /// [orderedContext] starts at [item]: its first element is the tapped
  /// occurrence, bounded by [remoteDetailContextSuffix]. Returns a
  /// user-visible problem message, or null on success.
  Future<String?> ingestAndPlayTrackInContext(
    HomeShelfItem item,
    List<HomeShelfItem> orderedContext,
  );
}

/// Ingests [item] and starts playback through [gateway], handing the ordered
/// context to gateways implementing [RemoteDetailContextGateway] and falling
/// back to the single-track [HomeCatalogGateway.ingestAndPlayTrack] when the
/// gateway lacks the capability or [orderedContext] is null.
///
/// Returns a user-visible problem message, or null on success.
Future<String?> ingestRemoteDetailTrack(
  HomeCatalogGateway gateway,
  HomeShelfItem item,
  List<HomeShelfItem>? orderedContext,
) => switch ((gateway, orderedContext)) {
  (RemoteDetailContextGateway contextual, final context?) => contextual.ingestAndPlayTrackInContext(
    item,
    context,
  ),
  _ => gateway.ingestAndPlayTrack(item),
};
