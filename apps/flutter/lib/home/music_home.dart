import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../music/media_collection.dart';
import '../music/track_actions.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'attributed_shelves.dart';
import 'banner_progress.dart';
import 'home_models.dart';
import 'home_strings.dart';

class MusicHome extends StatelessWidget {
  const MusicHome({
    super.key,
    required this.scroll,
    required this.progress,
    required this.header,
    required this.bannerHeight,
    required this.tracks,
    required this.current,
    this.playbackIdentity,
    required this.playing,
    required this.play,
    required this.favorite,
    this.remoteShelves = const [],
    this.onShelfItemTap,
    this.onManageSources,
    this.refreshing = false,
    this.hasCatalogSource = false,
    this.refreshFailed = false,
    this.onRetryRefresh,
    this.pullToRefresh = false,
  });

  final ScrollController scroll;
  final BannerProgress progress;
  final double header, bannerHeight;
  final List<Track> tracks;
  final Track? current;
  final Object? playbackIdentity;
  final bool playing;
  final VoidCallback? Function(Track) play, favorite;

  /// Attributed remote provider shelves appended after the local sections.
  /// Empty by default: existing callers see no remote section at all.
  final List<AttributedHomeShelf> remoteShelves;
  final ValueChanged<HomeShelfItem>? onShelfItemTap;
  final VoidCallback? onManageSources;
  final bool refreshing;
  final bool hasCatalogSource;
  final bool refreshFailed;
  final VoidCallback? onRetryRefresh;
  final bool pullToRefresh;

  bool get featured => tracks.length >= 5;

  static double _bannerBottom(TextScaler scaler) => 56 + math.max(0.0, scaler.scale(16) - 16);

  static List<(String, TextStyle, int)> _bannerLines(Strings s, TextTheme text, Track lead) => [
    (s.discovery.toUpperCase(), text.labelSmall!.copyWith(color: Colors.white), 2),
    (lead.title, text.displayMedium!.copyWith(color: Colors.white), 2),
    (
      lead.artist,
      text.titleMedium!.copyWith(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w500),
      1,
    ),
  ];

  /// Partitions the non-lead tracks into disjoint featured sections so no track
  /// is repeated across the banner, On repeat, For you, Quick picks, or Off the
  /// radar.
  @visibleForTesting
  static ({List<Track> onRepeat, List<Track> forYou, List<Track> quickPicks, List<Track> offRadar})
  partitionTracks(List<Track> tracks) {
    if (tracks.length < 5) {
      return (onRepeat: const [], forYou: const [], quickPicks: const [], offRadar: const []);
    }
    final rest = tracks.sublist(1);
    final repeatCount = rest.length <= 5 ? math.min(2, rest.length) : 3;
    final forYouCount = math.min(2, rest.length - repeatCount);
    final leftover = rest.length - repeatCount - forYouCount;
    final picksCount = math.min(leftover, rest.length >= 10 ? 3 : 2);
    var index = 0;
    List<Track> take(int count) {
      final slice = List<Track>.unmodifiable(rest.sublist(index, index + count));
      index += count;
      return slice;
    }

    return (
      onRepeat: take(repeatCount),
      forYou: take(forYouCount),
      quickPicks: take(picksCount),
      offRadar: List<Track>.unmodifiable(rest.sublist(index)),
    );
  }

  /// Reserves the measured banner text height while keeping a floor for short titles.
  static double bannerHeightFor(
    BuildContext context, {
    required double header,
    required double width,
    required Track lead,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final maxW = width - 2 * compactGutter(width) - 14;
    var needed = header + _bannerBottom(scaler) + 3;
    for (final (value, style, maxLines) in _bannerLines(
      Strings.of(context),
      Theme.of(context).textTheme,
      lead,
    )) {
      needed += measureText(context, value, style, maxWidth: maxW, maxLines: maxLines).height;
    }
    return math.max(math.max(320.0, header + 64 + 8 * scaler.scale(16)), needed.ceilToDouble());
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final actions = TrackActions(
      current: current,
      playbackIdentity: playbackIdentity,
      playing: playing,
      play: play,
      favorite: favorite,
    );

    final partition = featured
        ? partitionTracks(tracks)
        : (
            onRepeat: const <Track>[],
            forYou: const <Track>[],
            quickPicks: const <Track>[],
            offRadar: const <Track>[],
          );
    final onRepeat = partition.onRepeat;
    final forYouTracks = partition.forYou;
    final picks = partition.quickPicks;
    final offRadar = partition.offRadar;

    MediaCardItem playableCard(Track track, {bool artist = false}) => MediaCardItem(
      title: artist ? track.artist : track.title,
      subtitle: artist ? null : track.artist,
      artworkAsset: track.artworkAsset,
      pressIdentity: actions.playIdentity(track),
      onTap: actions.play(track),
      selected: actions.isSelected(track),
      active: actions.isActive(track),
      semanticLabel: artist ? track.artist : null,
    );

    final seenArtists = <String>{};
    final artists = tracks.length >= 6
        ? [
            for (final track in tracks)
              if (seenArtists.add(track.artist)) track,
          ]
        : const <Track>[];
    final isEmpty = tracks.isEmpty && remoteShelves.isEmpty;
    final showEmptyState =
        isEmpty &&
        (refreshing ||
            (refreshFailed && onRetryRefresh != null) ||
            onManageSources != null ||
            (hasCatalogSource && onRetryRefresh != null));
    final endsWithRows = remoteShelves.isEmpty && (!featured || offRadar.isNotEmpty);

    return Feed(
      scroll: scroll,
      header: header,
      top: featured ? 0 : header,
      // Grouped rows already include the final inter-row gap.
      bottom: isEmpty && !showEmptyState
          ? 0
          : AppSpace.feedBottom - (endsWithRows && !isEmpty ? AppSpace.groupGap : 0),
      onOffset: progress.update,
      physics: pullToRefresh ? const AlwaysScrollableScrollPhysics() : null,
      slivers: [
        if (featured) ...[
          SliverToBoxAdapter(
            child: _Banner(
              progress: progress,
              bannerHeight: bannerHeight,
              lead: tracks.first,
              actionIdentity: actions.playIdentity(tracks.first),
              active: actions.isActive(tracks.first),
              onPlay: actions.play(tracks.first),
            ),
          ),
          MediaCollection.heading(title: s.repeat, top: 0),
          MediaCollection.rows(tracks: onRepeat, actions: actions),
          if (forYouTracks.isNotEmpty) ...[
            MediaCollection.heading(title: s.forYou),
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                items: [for (final track in forYouTracks) playableCard(track)],
              ),
            ),
          ],
          if (artists.isNotEmpty) ...[
            MediaCollection.heading(title: s.artists),
            SliverToBoxAdapter(
              child: MediaCollection.shelf(
                artistCards: true,
                items: [for (final lead in artists) playableCard(lead, artist: true)],
              ),
            ),
          ],
          if (picks.isNotEmpty) ...[
            MediaCollection.heading(title: s.quickPicks),
            SliverToBoxAdapter(
              child: MediaCollection.shelf(
                listKey: const ValueKey('quick-picks-shelf'),
                items: [for (final track in picks) playableCard(track)],
              ),
            ),
          ],
          if (offRadar.isNotEmpty) ...[
            MediaCollection.heading(title: s.more),
            MediaCollection.rows(tracks: offRadar, actions: actions),
          ],
        ] else if (tracks.isNotEmpty)
          MediaCollection.rows(tracks: tracks, actions: actions),
        for (final shelf in remoteShelves)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.sectionGap),
              child: AttributedShelfSection(
                key: ValueKey('remote-shelf-${shelf.id}'),
                shelf: shelf,
                onItemTap: onShelfItemTap,
                onManageSources: onManageSources,
              ),
            ),
          ),
        if (showEmptyState)
          _HomeEmptyStateSliver(
            refreshing: refreshing,
            hasCatalogSource: hasCatalogSource,
            refreshFailed: refreshFailed,
            onRetryRefresh: onRetryRefresh,
            onManageSources: onManageSources,
          ),
      ],
    );
  }
}

class _HomeEmptyStateSliver extends StatelessWidget {
  const _HomeEmptyStateSliver({
    required this.refreshing,
    required this.hasCatalogSource,
    required this.refreshFailed,
    this.onRetryRefresh,
    this.onManageSources,
  });

  final bool refreshing;
  final bool hasCatalogSource;
  final bool refreshFailed;
  final VoidCallback? onRetryRefresh;
  final VoidCallback? onManageSources;

  @override
  Widget build(BuildContext context) {
    final hs = HomeStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final gutter = FeedScope.of(context).gutter;

    if (refreshing) {
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(gutter + 6, 48, gutter + 6, 48),
        sliver: SliverToBoxAdapter(
          child: Center(
            key: const ValueKey('home-loading-state'),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(
                  hs.loading,
                  textAlign: TextAlign.center,
                  style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final message = refreshFailed
        ? hs.refreshFailed
        : hasCatalogSource
        ? hs.pullToRefresh
        : hs.offlineEmptyHint;

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter + 6, 40, gutter + 6, 40),
      sliver: SliverToBoxAdapter(
        child: Center(
          key: ValueKey(refreshFailed ? 'home-error-state' : 'home-empty-state'),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: text.bodyLarge?.copyWith(color: colors.onSurfaceVariant),
                ),
                const SizedBox(height: 20),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    if (onRetryRefresh != null && (refreshFailed || hasCatalogSource))
                      HomeActionPill(
                        key: const ValueKey('home-empty-refresh'),
                        label: refreshFailed ? hs.retry : hs.refresh,
                        icon: Icons.refresh_rounded,
                        onTap: onRetryRefresh!,
                      ),
                    if (onManageSources != null)
                      HomeActionPill(
                        key: const ValueKey('home-empty-manage-sources'),
                        label: hs.manageSources,
                        onTap: onManageSources!,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.progress,
    required this.bannerHeight,
    required this.lead,
    required this.actionIdentity,
    required this.active,
    required this.onPlay,
  });

  final BannerProgress progress;
  final double bannerHeight;
  final Track lead;
  final Object actionIdentity;
  final bool active;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final feed = FeedScope.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;
    final s = Strings.of(context);
    final lines = MusicHome._bannerLines(s, theme.textTheme, lead);
    final bottom = MusicHome._bannerBottom(MediaQuery.textScalerOf(context));

    return SizedBox(
      height: bannerHeight,
      child: Stack(
        children: [
          Positioned.fill(
            bottom: 28,
            child: RepaintBoundary(
              child: ClipRSuperellipse(
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(AppRadius.banner),
                ),
                child: CoverBackdrop(
                  artworkAsset: lead.artworkAsset,
                  banner: true,
                  decodeWidth: feed.width,
                ),
              ),
            ),
          ),
          // Composite the scrim after clipping so the antialiased edge
          // also disappears when the artwork fades fully into the canvas.
          Positioned.fill(
            bottom: 28,
            child: IgnorePointer(
              child: CustomPaint(
                painter: _BannerScrimPainter(color: canvas, bannerAlpha: progress.artwork),
              ),
            ),
          ),
          Positioned(
            top: feed.header,
            left: feed.gutter + 8,
            right: feed.gutter + 6,
            bottom: bottom,
            child: FadeTransition(
              opacity: progress.copyFade,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  ellipsizedText(lines[0].$1, lines[0].$2, maxLines: lines[0].$3),
                  const SizedBox(height: 3),
                  Flexible(child: ellipsizedText(lines[1].$1, lines[1].$2, maxLines: lines[1].$3)),
                  ellipsizedText(lines[2].$1, lines[2].$2, maxLines: lines[2].$3),
                ],
              ),
            ),
          ),
          Positioned(
            right: math.max(0.0, feed.gutter - 4),
            bottom: 0,
            child: ValueListenableBuilder<bool>(
              valueListenable: progress.actionable,
              builder: (_, enabled, child) => ExcludeFocus(
                excluding: !enabled,
                child: IgnorePointer(ignoring: !enabled, child: child),
              ),
              child: FadeTransition(
                opacity: progress.actionFade,
                child: ExpressivePillButton(
                  onPressed: onPlay,
                  actionIdentity: actionIdentity,
                  minimumSize: const Size(128, 54),
                  padding: const EdgeInsets.symmetric(horizontal: 17),
                  textStyle: theme.textTheme.titleMedium,
                  background: colors.primary,
                  foreground: colors.onPrimary,
                  disabledBackground: colors.primary.withValues(alpha: .38),
                  disabledForeground: colors.onPrimary.withValues(alpha: .38),
                  haloColor: canvas,
                  haloInset: 4,
                  restingRadius: AppRadius.capsule,
                  pressedRadius: 14,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(active ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 24),
                      const SizedBox(width: 8),
                      Text(active ? s.pause : s.listen),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BannerScrimPainter extends CustomPainter {
  _BannerScrimPainter({required this.color, required this.bannerAlpha})
    : super(repaint: bannerAlpha);

  final Color color;
  final ValueListenable<double> bannerAlpha;
  final Paint _paint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final scrimAlpha = (1.0 - bannerAlpha.value).clamp(0.0, 1.0);
    if (scrimAlpha <= 0.0) return;
    _paint.color = color.withValues(alpha: scrimAlpha);
    canvas.drawRect(Offset.zero & size, _paint);
  }

  @override
  bool shouldRepaint(_BannerScrimPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.bannerAlpha != bannerAlpha;
}
