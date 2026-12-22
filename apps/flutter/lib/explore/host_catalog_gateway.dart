import 'package:flutter/foundation.dart';

/// Opaque identifier for the plugin that supplied a catalog entry. Never
/// exposes raw URLs, file paths, or network locations in Dart models.
typedef HostPluginId = String;

/// Opaque identifier for the provider within a plugin (e.g. a specific
/// streaming service account or catalog endpoint).
typedef HostProviderId = String;

/// Kind of catalog item supplied by a remote provider plugin.
enum HostCatalogItemKind { track, album, artist, playlist }

/// A single playable or browsable entry within a [HostCatalogShelf].
///
/// All fields are opaque: `artworkAsset` is an asset key resolved through
/// [Cover]/[CoverBackdrop], never a raw URL or filesystem path.
@immutable
final class HostCatalogItem {
  const HostCatalogItem({
    required this.pluginId,
    required this.providerId,
    required this.providerName,
    required this.title,
    this.kind = HostCatalogItemKind.track,
    this.subtitle,
    this.artworkAsset,
    this.explicit = false,
    this.continuation,
  });

  final HostPluginId pluginId;
  final HostProviderId providerId;
  final String providerName;
  final String title;
  final HostCatalogItemKind kind;
  final String? subtitle;
  final String? artworkAsset;
  final bool explicit;

  /// Opaque token for paging: pass back to the gateway to fetch the next page.
  final String? continuation;
}

/// A horizontally-scrolling shelf of catalog items supplied by a remote
/// provider plugin. Maps to an [ExploreCategory] section in the catalog.
@immutable
final class HostCatalogShelf {
  const HostCatalogShelf({
    required this.pluginId,
    required this.providerId,
    required this.providerName,
    required this.title,
    this.subtitle,
    required this.items,
    this.regionCode,
  });

  final HostPluginId pluginId;

  /// Provider-assigned opaque identifier for this shelf.
  final HostProviderId providerId;
  final String providerName;
  final String title;
  final String? subtitle;
  final List<HostCatalogItem> items;

  /// Optional ISO-3166-1 alpha-2 region code, or `null`/`'world'` when the
  /// plugin does not supply region taxonomy. Shelves without a region code
  /// are collapsed into the global region.
  final String? regionCode;
}

/// A paged result from [HostExploreGateway.loadCatalogHome].
@immutable
final class HostCatalogPage {
  const HostCatalogPage({required this.shelves, this.continuation});

  final List<HostCatalogShelf> shelves;

  /// Opaque token for fetching the next page, or `null` when exhausted.
  final String? continuation;
}

/// Detailed metadata for a single album, artist, or playlist.
@immutable
final class HostCatalogDetail {
  const HostCatalogDetail({
    required this.pluginId,
    required this.providerId,
    required this.providerName,
    required this.title,
    this.subtitle,
    this.artworkAsset,
    required this.tracks,
    this.explicit = false,
  });

  final HostPluginId pluginId;
  final HostProviderId providerId;
  final String providerName;
  final String title;
  final String? subtitle;
  final String? artworkAsset;
  final List<HostCatalogItem> tracks;
  final bool explicit;
}

/// Abstract gateway between the Flutter Explore UI and the host plugin
/// runtime. Implementations bridge to the Rust plugin host; tests provide
/// in-memory fakes.
///
/// All methods are asynchronous and return `null` when the requested entity
/// is unavailable (offline, removed, or unknown), allowing the UI to surface
/// a clean retry state without crashing.
abstract interface class HostExploreGateway {
  /// Loads the home catalog shelves from all active provider plugins.
  Future<List<HostCatalogShelf>> loadCatalogHome();

  /// Loads detailed metadata for a single album, or `null` if unavailable.
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId);

  /// Loads detailed metadata for a single artist, or `null` if unavailable.
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId);

  /// Loads detailed metadata for a single playlist, or `null` if unavailable.
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId);
}
