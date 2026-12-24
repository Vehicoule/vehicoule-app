import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'attributed_shelves.dart';
import 'home_models.dart';
import 'home_strings.dart';

/// Detail page for a remote album, artist or playlist card opened from a Home
/// shelf. Loads through [HomeCatalogGateway.loadShelfDetail] with loading,
/// error + Retry and empty states; a track tap runs
/// [HomeCatalogGateway.ingestAndPlayTrack].
///
/// Layout is a lazy [CustomScrollView], so it stays safe at 2.0× text scale on
/// small screens. Artwork is always an opaque asset key rendered via [Cover].
class ShelfDetailPage extends StatefulWidget {
  const ShelfDetailPage({
    super.key,
    required this.gateway,
    required this.pluginId,
    required this.providerId,
    required this.kind,
    required this.title,
    this.subtitle,
    this.artworkAsset,
    this.providerName,
  });

  final HomeCatalogGateway gateway;
  final String pluginId;
  final String providerId;
  final HomeItemKind kind;
  final String title;
  final String? subtitle;
  final String? artworkAsset;
  final String? providerName;

  @override
  State<ShelfDetailPage> createState() => _ShelfDetailPageState();
}

class _ShelfDetailPageState extends State<ShelfDetailPage> {
  int _generation = 0;
  int _playSeq = 0;
  final Set<(String, String)> _ingestingTracks = {};
  bool _loading = true;
  bool _failed = false;
  ShelfDetailData? _detail;
  String? _actionProblem;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final gen = ++_generation;
    // The initial load already starts in the loading state; only retries need
    // to reflect it immediately.
    if (!_loading) setState(() => _loading = true);
    ShelfDetailData? detail;
    var failed = false;
    try {
      detail = await widget.gateway.loadShelfDetail(
        widget.pluginId,
        widget.providerId,
        widget.kind,
      );
      failed = detail == null;
    } catch (_) {
      failed = true;
    }
    if (!mounted || gen != _generation) return;
    setState(() {
      _loading = false;
      _failed = failed;
      _actionProblem = null;
      if (!failed) _detail = detail;
    });
  }

  Future<void> _playTrack(HomeShelfItem item, {List<HomeShelfItem>? orderedContext}) async {
    final gateway = widget.gateway;
    final key = (item.pluginId, item.providerId);
    if (!_ingestingTracks.add(key)) return;
    final seq = ++_playSeq;
    final fallback = Strings.of(context).failed;
    String? problem;
    try {
      problem = await ingestRemoteDetailTrack(gateway, item, orderedContext);
    } catch (_) {
      problem = fallback;
    } finally {
      _ingestingTracks.remove(key);
    }
    if (!mounted || seq != _playSeq) return;
    if (problem != null && problem.isNotEmpty) {
      setState(() => _actionProblem = problem);
    } else if (_actionProblem != null) {
      setState(() => _actionProblem = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _DetailHeader(title: detail?.title ?? widget.title),
            Expanded(child: _buildBody(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final hs = HomeStrings.of(context);
    final gutter = compactGutter(MediaQuery.sizeOf(context).width);
    if (_loading) {
      return Center(
        key: const ValueKey('shelf-detail-loading'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(hs.loading),
          ],
        ),
      );
    }
    final detail = _detail;
    if (_failed || detail == null) {
      return Center(
        key: const ValueKey('shelf-detail-error'),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(hs.loadFailed, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              HomeActionPill(
                key: const ValueKey('shelf-detail-retry'),
                label: hs.retry,
                onTap: _load,
              ),
            ],
          ),
        ),
      );
    }
    if (detail.tracks.isEmpty) {
      return Center(
        key: const ValueKey('shelf-detail-empty'),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: Text(hs.empty, textAlign: TextAlign.center),
        ),
      );
    }
    final actionProblem = _actionProblem;
    return CustomScrollView(
      slivers: [
        if (actionProblem != null) ...[
          SliverToBoxAdapter(
            child: _ProblemBanner(message: actionProblem, gutter: gutter),
          ),
        ],
        SliverToBoxAdapter(
          child: _DetailHero(detail: detail, fallbackArtwork: widget.artworkAsset),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: HomeActionPill(
                key: const ValueKey('shelf-detail-play'),
                label: hs.play,
                icon: Icons.play_arrow_rounded,
                onTap: () => _playTrack(
                  detail.tracks.first,
                  orderedContext: remoteDetailContextSuffix(detail.tracks, 0),
                ),
              ),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: Text(hs.tracks, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 8)),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (_, index) => Padding(
                padding: EdgeInsets.only(
                  bottom: index == detail.tracks.length - 1 ? 0 : AppSpace.groupGap,
                ),
                child: _TrackRow(
                  item: detail.tracks[index],
                  providerName: detail.providerName.isNotEmpty
                      ? detail.providerName
                      : widget.providerName,
                  first: index == 0,
                  last: index == detail.tracks.length - 1,
                  onTap: (item) => _playTrack(
                    item,
                    orderedContext: remoteDetailContextSuffix(detail.tracks, index),
                  ),
                ),
              ),
              childCount: detail.tracks.length,
              addAutomaticKeepAlives: false,
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: AppSpace.feedBottom)),
      ],
    );
  }
}

String? _cleanDetailSubtitle(String? raw, String? providerName) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final provider = providerName?.trim();
  if (provider != null && provider.isNotEmpty && trimmed.toLowerCase() == provider.toLowerCase()) {
    return null;
  }
  return trimmed;
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final hs = HomeStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final gutter = compactGutter(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 8),
      child: Row(
        children: [
          Material(
            color: colors.surface,
            shape: g2Border(BorderRadius.circular(AppRadius.capsule)),
            child: IconButton(
              key: const ValueKey('shelf-detail-back'),
              onPressed: () => Navigator.maybePop(context),
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: hs.back,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: ellipsizedText(title, text.titleLarge, maxLines: 1)),
        ],
      ),
    );
  }
}

class _DetailHero extends StatelessWidget {
  const _DetailHero({required this.detail, required this.fallbackArtwork});

  final ShelfDetailData detail;
  final String? fallbackArtwork;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final gutter = compactGutter(MediaQuery.sizeOf(context).width);
    final subtitle = _cleanDetailSubtitle(detail.subtitle, detail.providerName);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Cover(asset: detail.artworkAsset ?? fallbackArtwork, size: 96, radius: AppRadius.cover),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ellipsizedText(detail.title, text.headlineSmall, maxLines: 3),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  ellipsizedText(subtitle, text.bodyMedium, maxLines: 2),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TrackRow extends StatelessWidget {
  const _TrackRow({
    required this.item,
    this.providerName,
    required this.first,
    required this.last,
    required this.onTap,
  });

  final HomeShelfItem item;
  final String? providerName;
  final bool first;
  final bool last;
  final ValueChanged<HomeShelfItem> onTap;

  @override
  Widget build(BuildContext context) {
    final hs = HomeStrings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final subtitle = _cleanDetailSubtitle(item.subtitle, providerName);
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;
    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final shape = g2Border(
      BorderRadius.vertical(top: first ? outer : inner, bottom: last ? outer : inner),
    );
    return Semantics(
      button: true,
      label: hs.playTrack(item.title),
      onTap: () => onTap(item),
      excludeSemantics: true,
      child: Material(
        color: colors.surface,
        shape: shape,
        child: PressGuard(
          identity: (item.pluginId, item.providerId),
          child: InkWell(
            key: ValueKey('shelf-track-${item.providerId}'),
            customBorder: shape,
            onTap: () => onTap(item),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                child: Row(
                  children: [
                    Cover(asset: item.artworkAsset, size: 48, radius: AppRadius.thumbInner),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ellipsizedText(item.title, text.titleMedium, maxLines: 2),
                          if (hasSubtitle) ...[
                            const SizedBox(height: 2),
                            ellipsizedText(subtitle, text.bodyMedium, maxLines: 1),
                          ],
                        ],
                      ),
                    ),
                    if (item.explicit) ...[
                      const SizedBox(width: 8),
                      ExplicitBadge(label: hs.explicit),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Monochrome inline banner for an ingest/playback problem message.
class _ProblemBanner extends StatelessWidget {
  const _ProblemBanner({required this.message, required this.gutter});

  final String message;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 8),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.surfaceContainerHigh,
          shape: g2Border(BorderRadius.circular(AppRadius.groupInner)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 20, color: colors.onSurface),
              const SizedBox(width: 8),
              Expanded(child: Text(message, style: theme.textTheme.bodyMedium)),
            ],
          ),
        ),
      ),
    );
  }
}
