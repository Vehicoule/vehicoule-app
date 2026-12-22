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
