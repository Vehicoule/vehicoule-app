import 'package:flutter/widgets.dart';

import '../playback.g.dart';
import 'host_catalog_gateway.dart';

HostCatalogItemKind _mapKind(HostCatalogKind kind) => switch (kind) {
  HostCatalogKind.track => HostCatalogItemKind.track,
  HostCatalogKind.album => HostCatalogItemKind.album,
  HostCatalogKind.artist => HostCatalogItemKind.artist,
  HostCatalogKind.playlist => HostCatalogItemKind.playlist,
};

/// Pigeon-backed [HostExploreGateway] bridging Explore catalog browsing and
/// detail loads to [CatalogApi].
///
/// Security invariant: only opaque IDs and `media:<id>` artwork references
/// cross the boundary; raw provider URLs never reach Dart.
final class PigeonExploreGateway implements HostExploreGateway {
  PigeonExploreGateway(this._api, {this.locale});

  final CatalogApi _api;
  final String? Function()? locale;

  @override
  Future<List<HostCatalogShelf>> loadCatalogHome() async {
    final res = await _api.catalogHome(locale?.call());
    if (res.problem != null) {
      throw StateError('catalog home failed: ${res.problem}');
    }
    return List<HostCatalogShelf>.unmodifiable([
      for (final shelf in res.shelves)
        HostCatalogShelf(
          pluginId: shelf.pluginId,
          providerId: shelf.id,
          providerName: shelf.providerName,
          title: shelf.title,
          subtitle: shelf.subtitle,
          items: List<HostCatalogItem>.unmodifiable([
            for (final item in shelf.items)
              HostCatalogItem(
                pluginId: item.pluginId,
                providerId: item.providerId,
                providerName: shelf.providerName,
                title: item.title,
                kind: _mapKind(item.kind),
                subtitle: item.subtitle,
                artworkAsset: item.artworkAsset,
                explicit: item.explicit,
              ),
          ]),
        ),
    ]);
  }

  @override
  Future<HostCatalogDetail?> loadCatalogAlbum(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HostCatalogKind.album);

  @override
  Future<HostCatalogDetail?> loadCatalogArtist(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HostCatalogKind.artist);

  @override
  Future<HostCatalogDetail?> loadCatalogPlaylist(String pluginId, String providerId) =>
      _loadDetail(pluginId, providerId, HostCatalogKind.playlist);

  Future<HostCatalogDetail?> _loadDetail(
    String pluginId,
    String providerId,
    HostCatalogKind kind,
  ) async {
    try {
      final res = await _api.catalogDetail(pluginId, providerId, kind, locale?.call());
      if (res.problem != null || res.title == null) return null;
      final providerName = res.providerName ?? pluginId;
      return HostCatalogDetail(
        pluginId: res.pluginId ?? pluginId,
        providerId: res.providerId ?? providerId,
        providerName: providerName,
        title: res.title!,
        subtitle: res.subtitle,
        artworkAsset: res.artworkAsset,
        tracks: List<HostCatalogItem>.unmodifiable([
          for (final track in res.tracks)
            HostCatalogItem(
              pluginId: track.pluginId,
              providerId: track.providerId,
              providerName: providerName,
              title: track.title,
              subtitle: track.subtitle,
              artworkAsset: track.artworkAsset,
              explicit: track.explicit,
            ),
        ]),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Exposes an optional [HostExploreGateway] to [CompactShell] and [ExploreFlow].
class ExploreGatewayScope extends InheritedWidget {
  const ExploreGatewayScope({super.key, required this.gateway, required super.child});

  final HostExploreGateway gateway;

  static HostExploreGateway? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ExploreGatewayScope>()?.gateway;

  static HostExploreGateway? readMaybe(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ExploreGatewayScope>()?.gateway;

  @override
  bool updateShouldNotify(ExploreGatewayScope oldWidget) => !identical(gateway, oldWidget.gateway);
}
