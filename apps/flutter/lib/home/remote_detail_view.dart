import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../music/destination_detail.dart';
import '../music/destination_detail_strings.dart';
import '../music/track_actions.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../theme.dart';
import '../ui/press.dart';
import '../ui/top_bar.dart';
import 'home_models.dart';
import 'home_strings.dart';

/// Immutable navigation payload for opening a remote album, artist, or playlist
/// inside the shell's shared [DestinationDetail] surface.
@immutable
final class RemoteDetailRequest {
  const RemoteDetailRequest({
    required this.pluginId,
    required this.providerId,
    required this.kind,
    required this.title,
    this.subtitle,
    this.artworkAsset,
    this.providerName,
  });

  final String pluginId;
  final String providerId;
  final HomeItemKind kind;
  final String title;
  final String? subtitle;
  final String? artworkAsset;
  final String? providerName;

  bool sameTarget(RemoteDetailRequest? other) =>
      other != null &&
      pluginId == other.pluginId &&
      providerId == other.providerId &&
      kind == other.kind;
}

/// Shell-integrated flow for remote albums, playlists, and artists opened from
/// Home or Search.
///
/// Reuses [DestinationDetail] so the hero artwork, collapsing compact header,
/// translucent-to-solid top-bar capsules, grouped G2 track rows, and persistent
/// mini-player match the authentic M2 detail surface.
class RemoteDetailFlow extends StatefulWidget {
  const RemoteDetailFlow({
    super.key,
    required this.request,
    required this.gateway,
    required this.header,
    required this.current,
    this.playbackIdentity,
    required this.playing,
    required this.localTracks,
    required this.favoriteLocal,
    required this.onExit,
    required this.builder,
    this.showInlineTopBar = false,
  });

  final RemoteDetailRequest? request;
  final HomeCatalogGateway? gateway;
  final double header;
  final Track? current;
  final Object? playbackIdentity;
  final bool playing;
  final List<Track> localTracks;
  final VoidCallback? Function(Track) favoriteLocal;
  final VoidCallback onExit;
  final Widget Function(Widget? page, TopBarSpec? bar) builder;

  /// When true (desktop/expanded shell without a shared floating top bar),
  /// overlays a floating Back + Play/Shuffle bar inside the detail pane.
  final bool showInlineTopBar;

  @override
  State<RemoteDetailFlow> createState() => RemoteDetailFlowState();
}

class RemoteDetailFlowState extends State<RemoteDetailFlow> {
  final _scroll = ScrollController();
  final _solid = ValueNotifier<double>(0.0);
  final _alwaysSolid = ValueNotifier<double>(1.0);
  final _pointers = PagePointers();
  final _random = math.Random();
  final Set<(String, String)> _ingestingTracks = {};

  int _generation = 0;
  bool _loading = false;
  bool _failed = false;
  ShelfDetailData? _detail;

  void cancelPointers() => _pointers.cancel();

  @override
  void initState() {
    super.initState();
    final request = widget.request;
    if (request != null) {
      _startLoad(request);
    }
  }

  @override
  void didUpdateWidget(covariant RemoteDetailFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.request;
    final prev = oldWidget.request;
    if (next == null) {
      if (prev != null) {
        _generation++;
        _loading = false;
        _failed = false;
        _detail = null;
      }
      return;
    }
    if (!next.sameTarget(prev) || !identical(widget.gateway, oldWidget.gateway)) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _startLoad(next);
    }
  }

  void _startLoad(RemoteDetailRequest request) {
    final gateway = widget.gateway;
    final gen = ++_generation;
    final overPhoto = request.kind != HomeItemKind.artist && request.artworkAsset != null;
    _solid.value = overPhoto ? 0.0 : 1.0;
    _detail = null;
    if (gateway == null) {
      _loading = false;
      _failed = true;
      return;
    }
    _loading = true;
    _failed = false;
    unawaited(_fetch(gen, gateway, request));
  }

  Future<void> _fetch(int gen, HomeCatalogGateway gateway, RemoteDetailRequest request) async {
    ShelfDetailData? detail;
    var failed = false;
    try {
      detail = await gateway.loadShelfDetail(request.pluginId, request.providerId, request.kind);
      failed = detail == null;
    } catch (_) {
      failed = true;
    }
    if (!mounted || gen != _generation) return;
    setState(() {
      _loading = false;
      _failed = failed;
      if (!failed) _detail = detail;
    });
  }

  void _retry() {
    final request = widget.request;
    if (request == null) return;
    setState(() => _startLoad(request));
  }

  Future<void> _playItem(HomeShelfItem item, {List<HomeShelfItem>? orderedContext}) async {
    final gateway = widget.gateway;
    if (gateway == null) return;
    final key = (item.pluginId, item.providerId);
    if (!_ingestingTracks.add(key)) return;
    try {
      final problem = await ingestRemoteDetailTrack(gateway, item, orderedContext);
      if (!mounted || problem == null || problem.isEmpty) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(problem)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(Strings.of(context).failed)));
    } finally {
      _ingestingTracks.remove(key);
    }
  }

  Track? _findMatchingLocal(HomeShelfItem item) {
    final titleLower = item.title.trim().toLowerCase();
    final artistLower = (item.subtitle ?? '').trim().toLowerCase();
    for (final local in widget.localTracks) {
      if (local.title.trim().toLowerCase() == titleLower &&
          (artistLower.isEmpty || local.artist.trim().toLowerCase() == artistLower)) {
        return local;
      }
    }
    return null;
  }

  @override
  void dispose() {
    _scroll.dispose();
    _solid.dispose();
    _alwaysSolid.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    if (request == null) {
      return widget.builder(null, null);
    }
    final s = Strings.of(context);
    final hs = HomeStrings.of(context);
    final detail = _detail;
    final effectiveKind = detail?.kind ?? request.kind;
    final isArtist = effectiveKind == HomeItemKind.artist;
    final artworkAsset = detail?.artworkAsset ?? request.artworkAsset;
    final providerName = (detail?.providerName.isNotEmpty ?? false)
        ? detail!.providerName
        : request.providerName;
    final rawSubtitle = (detail?.subtitle?.trim().isNotEmpty ?? false)
        ? detail!.subtitle!.trim()
        : request.subtitle?.trim();

    final kindLabel = switch (effectiveKind) {
      HomeItemKind.artist => s.destinationArtist,
      HomeItemKind.playlist => hs.playlist,
      _ => s.kindAlbum,
    };
    final eyebrow = kindLabel;
    final cleanedSubtitle =
        (rawSubtitle != null &&
            rawSubtitle.isNotEmpty &&
            (providerName == null ||
                rawSubtitle.toLowerCase() != providerName.trim().toLowerCase()))
        ? rawSubtitle
        : null;

    final destination = MusicDestination(
      id: '${request.pluginId}:${request.providerId}',
      title: (detail?.title.trim().isNotEmpty ?? false) ? detail!.title.trim() : request.title,
      artist: isArtist,
      liked: false,
      subtitle: cleanedSubtitle,
      artworkAsset: artworkAsset,
    );

    final rawItems = detail?.tracks ?? const <HomeShelfItem>[];
    final itemsByTrackId = <String, HomeShelfItem>{};
    final localByTrackId = <String, Track>{};
    // Row occurrences keyed by Track identity so duplicate rows (same opaque
    // ID at distinct positions) keep their own ordered context.
    final rowIndexByTrack = Map<Track, int>.identity();
    final tracks = <Track>[];
    final numberTracks = effectiveKind == HomeItemKind.album;
    for (var i = 0; i < rawItems.length; i++) {
      final item = rawItems[i];
      final syntheticId = '${item.pluginId}:${item.providerId}';
      final local = _findMatchingLocal(item);
      final id = local?.id ?? syntheticId;
      itemsByTrackId[id] = item;
      if (local != null) localByTrackId[id] = local;
      final rawArtist = item.subtitle?.trim();
      final artist =
          (rawArtist != null &&
              rawArtist.isNotEmpty &&
              (providerName == null ||
                  rawArtist.toLowerCase() != providerName.trim().toLowerCase()))
          ? rawArtist
          : '';
      final track = Track(
        id: id,
        title: item.title,
        artist: artist,
        liked: local?.liked ?? false,
        artworkAsset: item.artworkAsset ?? artworkAsset,
        trackNumber: numberTracks ? i + 1 : null,
      );
      rowIndexByTrack[track] = i;
      tracks.add(track);
    }

    final actions = TrackActions(
      current: widget.current,
      playbackIdentity: widget.playbackIdentity,
      playing: widget.playing,
      play: (track) {
        final rowIndex = rowIndexByTrack[track];
        final item = rowIndex != null ? rawItems[rowIndex] : itemsByTrackId[track.id];
        if (item == null) return null;
        return () => unawaited(
          _playItem(
            item,
            orderedContext: rowIndex != null ? remoteDetailContextSuffix(rawItems, rowIndex) : null,
          ),
        );
      },
      favorite: (track) {
        final local = localByTrackId[track.id];
        if (local == null) return null;
        return widget.favoriteLocal(local);
      },
    );

    final lead = tracks.firstOrNull;
    final leadRowIndex = lead == null ? null : rowIndexByTrack[lead];
    final leadItem = leadRowIndex != null ? rawItems[leadRowIndex] : null;
    final leadContext = leadRowIndex != null
        ? remoteDetailContextSuffix(rawItems, leadRowIndex)
        : null;
    final leadActive = lead != null && widget.playing && widget.current?.id == lead.id;
    final excludedId = widget.playing ? widget.current?.id : null;
    final shuffleCandidates = [
      for (final track in tracks)
        if (track.id != excludedId) track,
    ];
    final overPhoto = !isArtist && artworkAsset != null;
    final bar = TopBarSpec.playable(
      s,
      onBack: widget.onExit,
      playbackIdentity: widget.playbackIdentity,
      scope: ('remote-detail', request.pluginId, request.providerId, effectiveKind),
      leadId: lead?.id,
      leadActive: leadActive,
      excludedId: excludedId,
      leadPlay: leadItem != null && leadContext != null
          ? () => unawaited(_playItem(leadItem, orderedContext: leadContext))
          : null,
      shuffleAction: shuffleCandidates.isNotEmpty
          ? () {
              final pick = shuffleCandidates[_random.nextInt(shuffleCandidates.length)];
              final item = itemsByTrackId[pick.id];
              if (item != null) unawaited(_playItem(item));
            }
          : null,
      solid: overPhoto ? _solid : _alwaysSolid,
    );

    final detailHeader = widget.showInlineTopBar ? math.max(widget.header, 72.0) : widget.header;
    Widget page = DestinationDetail(
      key: ValueKey(('remote-detail', request.pluginId, request.providerId, effectiveKind)),
      destination: destination,
      eyebrow: eyebrow,
      tracks: tracks,
      actions: actions,
      header: detailHeader,
      scroll: _scroll,
      topBarSolid: overPhoto ? _solid : null,
      onFavorite: null,
      onLoadMore: null,
      loading: _loading,
      failed: _failed,
      onRetry: _retry,
    );

    if (widget.showInlineTopBar) {
      page = _InlineDetailTopBarOverlay(bar: bar, child: page);
    }

    return widget.builder(_pointers.listen(page), bar);
  }
}

class _InlineDetailTopBarOverlay extends StatelessWidget {
  const _InlineDetailTopBarOverlay({required this.bar, required this.child});

  final TopBarSpec bar;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final chrome = shellChromeColors(colors);
    final solid = bar.solid;
    Widget capsule(Widget inner) => TopBarCapsule(
      chrome: chrome,
      solid: solid,
      color: solid == null ? chrome.capsuleFill(1.0) : null,
      child: inner,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned(
          top: 12,
          left: 16,
          right: 16,
          child: FloatingTopBar(
            leading: capsule(
              TopBarIconButton(
                key: const ValueKey('remote-detail-back'),
                chrome: chrome,
                tooltip: s.back,
                icon: Icons.arrow_back_rounded,
                actionIdentity: 'remote-detail-back',
                onPressed: bar.onBack,
              ),
            ),
            trailing: bar.trailingActions != null && bar.trailingActions!.isNotEmpty
                ? capsule(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final a in bar.trailingActions!)
                          TopBarIconButton(
                            key: a.key,
                            chrome: chrome,
                            tooltip: a.tooltip,
                            icon: a.icon,
                            actionIdentity: a.actionIdentity,
                            onPressed: a.onPressed,
                          ),
                      ],
                    ),
                  )
                : null,
          ),
        ),
      ],
    );
  }
}
