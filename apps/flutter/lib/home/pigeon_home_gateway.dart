import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../playback.g.dart';
import 'home_models.dart';

/// Maps a [HostCatalogKind] into [HomeItemKind].
HomeItemKind _fromHostKind(HostCatalogKind kind) => switch (kind) {
  HostCatalogKind.track => HomeItemKind.track,
  HostCatalogKind.album => HomeItemKind.album,
  HostCatalogKind.artist => HomeItemKind.artist,
  HostCatalogKind.playlist => HomeItemKind.playlist,
};

/// Maps a [HomeItemKind] into [HostCatalogKind].
HostCatalogKind _toHostKind(HomeItemKind kind) => switch (kind) {
  HomeItemKind.track => HostCatalogKind.track,
  HomeItemKind.album => HostCatalogKind.album,
  HomeItemKind.artist => HostCatalogKind.artist,
  HomeItemKind.playlist => HostCatalogKind.playlist,
};

/// Pigeon-backed [HomeCatalogGateway] bridging Home reads, explicit pull
/// refresh, shelf detail loads, and track ingest-and-play to [CatalogApi].
///
/// Security invariant: only opaque IDs and `media:<id>` artwork keys cross the
/// bridge. Raw provider URLs and file paths never enter Dart.
final class PigeonHomeGateway implements HomeCatalogGateway {
  PigeonHomeGateway(this._api, {this.locale, this.onPlayIngestedTrack, this.formatProblem});

  final CatalogApi _api;
  final String? Function()? locale;
  final Future<String?> Function(Track track)? onPlayIngestedTrack;
  final String Function(HostCatalogProblem problem)? formatProblem;

  @override
  Future<HomeSnapshotData?> readHomeSnapshot() async {
    final snap = await _api.homeSnapshot();
    _throwOnReadProblem(snap.problem);
    if (snap.version == 0 &&
        snap.shelves.isEmpty &&
        snap.resumeItems.isEmpty &&
        snap.randomPick == null) {
      return null;
    }
    return _mapSnapshot(snap);
  }

  @override
  Future<HomeSnapshotData?> refreshHome() async {
    final snap = await _api.refreshHome(locale?.call());
    switch (snap.problem) {
      case null:
        return _mapSnapshot(snap);
      case HostCatalogProblem.offline:
      case HostCatalogProblem.unavailable:
        return null;
      case HostCatalogProblem.disconnected:
        throw PlatformException(code: 'disconnected');
      case HostCatalogProblem.timeout:
      case HostCatalogProblem.failed:
        throw StateError('home refresh failed: ${snap.problem}');
    }
  }

  @override
  Future<ShelfDetailData?> loadShelfDetail(
    String pluginId,
    String providerId,
    HomeItemKind kind,
  ) async {
    final res = await _api.catalogDetail(pluginId, providerId, _toHostKind(kind), locale?.call());
    if (res.problem != null || res.title == null || res.kind == null) return null;
    return ShelfDetailData(
      pluginId: res.pluginId ?? pluginId,
      providerId: res.providerId ?? providerId,
      providerName: res.providerName ?? pluginId,
      kind: _fromHostKind(res.kind!),
      title: res.title!,
      subtitle: res.subtitle,
      artworkAsset: res.artworkAsset,
      tracks: [for (final item in res.tracks) _mapShelfItem(item)],
    );
  }

  @override
  Future<String?> ingestAndPlayTrack(HomeShelfItem item) async {
    final res = await _api.ingestCatalogTrack(item.pluginId, item.providerId);
    if (res.problem != null || res.track == null) {
      final problem = res.problem ?? HostCatalogProblem.failed;
      if (formatProblem != null) return formatProblem!(problem);
      throw StateError('ingest failed: $problem');
    }
    final play = onPlayIngestedTrack;
    if (play == null) return null;
    return play(res.track!);
  }

  static void _throwOnReadProblem(HostCatalogProblem? problem) {
    if (problem == null) return;
    if (problem == HostCatalogProblem.disconnected) {
      throw PlatformException(code: 'disconnected');
    }
    throw StateError('home snapshot read failed: $problem');
  }

  static HomeSnapshotData _mapSnapshot(HostHomeSnapshot snap) => HomeSnapshotData(
    version: snap.version,
    resumeItems: List<Track>.unmodifiable(snap.resumeItems),
    randomPick: snap.randomPick,
    shelves: List<AttributedHomeShelf>.unmodifiable([
      for (final shelf in snap.shelves)
        AttributedHomeShelf(
          id: shelf.id,
          pluginId: shelf.pluginId,
          providerName: shelf.providerName,
          title: shelf.title,
          subtitle: shelf.subtitle,
          items: List<HomeShelfItem>.unmodifiable([
            for (final item in shelf.items) _mapShelfItem(item),
          ]),
        ),
    ]),
  );

  static HomeShelfItem _mapShelfItem(HostHomeShelfItem item) => HomeShelfItem(
    pluginId: item.pluginId,
    providerId: item.providerId,
    kind: _fromHostKind(item.kind),
    title: item.title,
    subtitle: item.subtitle,
    artworkAsset: item.artworkAsset,
    explicit: item.explicit,
  );
}

/// Provides a [HomeCatalogGateway] alongside [HomeScope] when callers need to
/// open [ShelfDetailPage] or invoke [HomeCatalogGateway.ingestAndPlayTrack].
class HomeGatewayScope extends InheritedWidget {
  const HomeGatewayScope({super.key, required this.gateway, required super.child});

  final HomeCatalogGateway gateway;

  static HomeCatalogGateway? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HomeGatewayScope>()?.gateway;

  static HomeCatalogGateway? readMaybe(BuildContext context) =>
      context.getInheritedWidgetOfExactType<HomeGatewayScope>()?.gateway;

  @override
  bool updateShouldNotify(HomeGatewayScope oldWidget) => !identical(gateway, oldWidget.gateway);
}
