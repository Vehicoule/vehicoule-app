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

/// A real navigation button tile on a catalog shelf (wire 1.2
/// `CatalogNavButton`, from YTM `musicNavigationButtonRenderer` with
/// `clickCommand.browseEndpoint` and `solid.leftStripeColor`).
///
/// Carries the authentic display label (EN/FR as served by the provider),
/// the real YTM ARGB stripe color, the target browse ID, and the Innertube
/// browse `params` token used for `catalogCategory` drill-down.
@immutable
final class HostCatalogNavButton {
  const HostCatalogNavButton({
    required this.label,
    this.colorArgb,
    required this.browseId,
    this.params,
  });

  final String label;

  /// ARGB color from `solid.leftStripeColor`, when the provider supplied one.
  final int? colorArgb;

  /// Target browse ID (e.g. `FEmusic_moods_and_genres_category`).
  final String browseId;

  /// Innertube browse params for the target page, when present.
  final String? params;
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
    this.buttons = const [],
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

  /// Real navigation buttons on this shelf (wire 1.2+). Empty when the
  /// gateway, plugin, or host library predates wire 1.2.
  final List<HostCatalogNavButton> buttons;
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

/// A wire-1.2 category page returned by
/// [HostExploreCatalogGateway.loadCatalogCategory]: the drill-down target of
/// a [HostCatalogNavButton] from `catalogMoodsGenres`.
@immutable
final class HostCatalogCategoryPage {
  const HostCatalogCategoryPage({
    required this.pluginId,
    required this.providerName,
    required this.title,
    required this.shelves,
    this.continuation,
  });

  final HostPluginId pluginId;
  final String providerName;

  /// Category display name (e.g. `"Chill"`, `"Pop"`).
  final String title;
  final List<HostCatalogShelf> shelves;

  /// Opaque token for fetching the next page, or `null` when exhausted.
  final String? continuation;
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

/// Optional wire-1.2 explore extension of [HostExploreGateway]: Browse the
/// YouTube Music Explore page, Moods & Genres page, and single category pages
/// (`catalogExplore`, `catalogMoodsGenres`, `catalogCategory`).
///
/// This is a separate sub-interface (rather than new members on
/// [HostExploreGateway]) so existing implementations — notably
/// `PigeonExploreGateway` and in-memory test fakes — keep compiling untouched:
/// Dart's `implements` does not inherit default method bodies, so "optional"
/// methods can only be added cleanly via a sub-interface. Gateways that do
/// not implement this interface simply yield empty explore/moods/category
/// results (graceful degradation for pre-1.2 hosts).
abstract interface class HostExploreCatalogGateway extends HostExploreGateway {
  /// Loads the Explore page shelves from all active provider plugins,
  /// including real navigation `buttons` on shelves. Returns an empty list
  /// when no active plugin supports wire 1.2.
  ///
  /// Throws when a supporting plugin fails with a surfaced domain error
  /// (e.g. `rate_limited`); `unsupported` / `unsupported_format` are
  /// absorbed by the implementation and yield empty results.
  Future<List<HostCatalogShelf>> loadCatalogExplore();

  /// Loads the Moods & Genres shelves (typically "Moods" and "Genres"),
  /// whose `buttons` carry the authentic category labels, ARGB colors,
  /// browse IDs, and drill-down `params`. Empty when unsupported.
  Future<List<HostCatalogShelf>> loadCatalogMoodsGenres();

  /// Loads a single category page by drill-down [params] from an originating
  /// [HostCatalogNavButton], or `null` when unsupported/unavailable.
  ///
  /// Throws when a supporting plugin fails with a surfaced domain error
  /// (e.g. `rate_limited` or `transient`/`BROWSE_TOO_LARGE`).
  Future<HostCatalogCategoryPage?> loadCatalogCategory(
    String pluginId,
    String params, {
    String? continuation,
  });
}
