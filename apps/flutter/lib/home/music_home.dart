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

/// Resolved lead item powering the HomeStudy D full-bleed hero banner.
@immutable
final class HomeBannerLead {
  const HomeBannerLead({
    required this.id,
    required this.title,
    required this.subtitle,
    this.artworkAsset,
    this.providerName,
    this.localTrack,
    this.remoteItem,
  });

  final String id;
  final String title;
  final String subtitle;
  final String? artworkAsset;
  final String? providerName;
  final Track? localTrack;
  final HomeShelfItem? remoteItem;
}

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

  /// Resolves the HomeStudy D hero lead from either a populated local library
  /// (>= 5 tracks) or a rich multi-shelf live remote catalog (>= 2 shelves).
  static HomeBannerLead? resolveBannerLead(
    List<Track> tracks,
    List<AttributedHomeShelf> remoteShelves,
  ) {
    if (tracks.length >= 5) {
      final lead = tracks.first;
      return HomeBannerLead(
        id: lead.id,
        title: lead.title,
        subtitle: lead.artist,
        artworkAsset: lead.artworkAsset,
        localTrack: lead,
      );
    }
    if (remoteShelves.length < 2) return null;
    final localTitles = tracks
        .map((t) => t.title.trim().toLowerCase())
        .where((t) => t.isNotEmpty)
        .toSet();
    (AttributedHomeShelf, HomeShelfItem)? pickFrom({required bool skipLocalDuplicates}) {
      // Prefer a non-artist item with artwork from a shelf that has >= 2 items
      // so removing the hero from its shelf never leaves that shelf empty.
      for (final shelf in remoteShelves) {
        if (shelf.items.length < 2) continue;
        for (final item in shelf.items) {
          if (skipLocalDuplicates && localTitles.contains(item.title.trim().toLowerCase())) {
            continue;
          }
          if (item.kind != HomeItemKind.artist &&
              item.artworkAsset != null &&
              item.artworkAsset!.isNotEmpty) {
            return (shelf, item);
          }
        }
      }
      for (final shelf in remoteShelves) {
        for (final item in shelf.items) {
          if (skipLocalDuplicates && localTitles.contains(item.title.trim().toLowerCase())) {
            continue;
          }
          if (item.artworkAsset != null && item.artworkAsset!.isNotEmpty) {
            return (shelf, item);
          }
        }
      }
      return null;
    }

    (AttributedHomeShelf, HomeShelfItem)? pick =
        pickFrom(skipLocalDuplicates: true) ?? pickFrom(skipLocalDuplicates: false);
    if (pick == null) {
      for (final shelf in remoteShelves) {
        if (shelf.items.isNotEmpty) {
          pick = (shelf, shelf.items.first);
          break;
        }
      }
    }
    if (pick == null) return null;
    final (shelf, item) = pick;
    final sub = _cleanSubtitle(item.subtitle, shelf.providerName);
    return HomeBannerLead(
      id: '${item.pluginId}:${item.providerId}',
      title: item.title,
      subtitle: sub,
      artworkAsset: item.artworkAsset,
      providerName: shelf.providerName,
      remoteItem: item,
    );
  }

  static String _cleanSubtitle(String? subtitle, String providerName) {
    final trimmed = subtitle?.trim();
    if (trimmed == null || trimmed.isEmpty) return '';
    if (trimmed.toLowerCase() == providerName.trim().toLowerCase()) return '';
    return trimmed;
  }

  static AttributedHomeShelf _sanitizeShelf(AttributedHomeShelf shelf) {
    final provider = shelf.providerName.trim().toLowerCase();
    if (provider.isEmpty) return shelf;
    final cleanShelfSub = _cleanSubtitle(shelf.subtitle, shelf.providerName);
    final shelfSubChanged = (shelf.subtitle?.trim().isNotEmpty ?? false) && cleanShelfSub.isEmpty;
    final anyItemChanged = shelf.items.any(
      (item) => (item.subtitle?.trim().toLowerCase() ?? '') == provider,
    );
    if (!shelfSubChanged && !anyItemChanged) return shelf;
    return AttributedHomeShelf(
      id: shelf.id,
      pluginId: shelf.pluginId,
      providerName: shelf.providerName,
      title: shelf.title,
      subtitle: shelfSubChanged ? null : shelf.subtitle,
      items: [
        for (final item in shelf.items)
          if ((item.subtitle?.trim().toLowerCase() ?? '') == provider)
            HomeShelfItem(
              pluginId: item.pluginId,
              providerId: item.providerId,
              kind: item.kind,
              title: item.title,
              subtitle: null,
              artworkAsset: item.artworkAsset,
              explicit: item.explicit,
            )
          else
            item,
      ],
    );
  }

  bool get featured => resolveBannerLead(tracks, remoteShelves) != null;

  static double _bannerBottom(TextScaler scaler) => 56 + math.max(0.0, scaler.scale(16) - 16);

  static List<(String, TextStyle, int)> _bannerLines(
    Strings s,
    TextTheme text,
    HomeBannerLead lead,
  ) => [
    (s.discovery.toUpperCase(), text.labelSmall!.copyWith(color: Colors.white), 2),
    (lead.title, text.displayMedium!.copyWith(color: Colors.white), 2),
    (
      lead.subtitle,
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
  }) => bannerHeightForLead(
    context,
    header: header,
    width: width,
    lead: HomeBannerLead(
      id: lead.id,
      title: lead.title,
      subtitle: lead.artist,
      artworkAsset: lead.artworkAsset,
      localTrack: lead,
    ),
  );

  /// Reserves the measured banner text height for either a local or remote lead.
  static double bannerHeightForLead(
    BuildContext context, {
    required double header,
    required double width,
    required HomeBannerLead lead,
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
    final hs = HomeStrings.of(context);
    final actions = TrackActions(
      current: current,
      playbackIdentity: playbackIdentity,
      playing: playing,
      play: play,
      favorite: favorite,
    );

    final bannerLead = resolveBannerLead(tracks, remoteShelves);
    final localFeatured = tracks.length >= 5;
    final remoteFeatured = !localFeatured && bannerLead?.remoteItem != null;
    final isFeatured = localFeatured || remoteFeatured;

    final partition = localFeatured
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

    MediaCardItem remoteCard(
      AttributedHomeShelf shelf,
      HomeShelfItem item, {
      bool artist = false,
      int? index,
    }) {
      final cleanSub = _cleanSubtitle(item.subtitle, shelf.providerName);
      return MediaCardItem(
        key: index != null ? ValueKey('shelf-card-${shelf.id}-$index') : null,
        title: item.title,
        subtitle: artist || cleanSub.isEmpty ? null : cleanSub,
        artworkAsset: item.artworkAsset,
        pressIdentity: ('remote', shelf.id, item.pluginId, item.providerId),
        onTap: onShelfItemTap == null ? null : () => onShelfItemTap!(item),
        onTapHint: item.kind == HomeItemKind.track
            ? hs.playTrack(item.title)
            : hs.openShelf(item.title),
        semanticLabel: artist ? item.title : null,
      );
    }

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

    final slivers = <Widget>[];
    var endsWithRows = false;

    if (localFeatured) {
      final lead = bannerLead!;
      slivers.addAll([
        SliverToBoxAdapter(
          child: _Banner(
            progress: progress,
            bannerHeight: bannerHeight,
            lead: lead,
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
              items: [for (final artistLead in artists) playableCard(artistLead, artist: true)],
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
        for (final shelf in remoteShelves)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.sectionGap),
              child: AttributedShelfSection(
                key: ValueKey('remote-shelf-${shelf.id}'),
                shelf: _sanitizeShelf(shelf),
                onItemTap: onShelfItemTap,
                onManageSources: onManageSources,
              ),
            ),
          ),
      ]);
      endsWithRows = remoteShelves.isEmpty && offRadar.isNotEmpty;
    } else if (remoteFeatured) {
      final lead = bannerLead!;
      final leadItem = lead.remoteItem!;
      slivers.add(
        SliverToBoxAdapter(
          child: _Banner(
            progress: progress,
            bannerHeight: bannerHeight,
            lead: lead,
            actionIdentity: ('banner-remote', leadItem.pluginId, leadItem.providerId),
            active: false,
            onPlay: onShelfItemTap == null ? null : () => onShelfItemTap!(leadItem),
          ),
        ),
      );
      final seenTrackTitles = <String>{};
      if (leadItem.kind == HomeItemKind.track) {
        final leadTitle = leadItem.title.trim().toLowerCase();
        if (leadTitle.isNotEmpty) seenTrackTitles.add(leadTitle);
      }

      var isFirstSection = true;
      if (tracks.isNotEmpty) {
        final repeatTracks = tracks.take(3).toList();
        slivers.add(MediaCollection.heading(title: s.repeat, top: 0));
        slivers.add(MediaCollection.rows(tracks: repeatTracks, actions: actions));
        for (final track in repeatTracks) {
          final title = track.title.trim().toLowerCase();
          if (title.isNotEmpty) seenTrackTitles.add(title);
        }
        isFirstSection = false;
        endsWithRows = true;
      }

      final prepared =
          <
            ({
              AttributedHomeShelf shelf,
              List<HomeShelfItem> items,
              bool predominantlyTracks,
              bool predominantlyArtists,
            })
          >[];
      for (final shelf in remoteShelves) {
        if (shelf.items.isEmpty) {
          prepared.add((
            shelf: shelf,
            items: const [],
            predominantlyTracks: false,
            predominantlyArtists: false,
          ));
          continue;
        }
        final filtered = [
          for (final item in shelf.items)
            if (!(item.pluginId == leadItem.pluginId &&
                item.providerId == leadItem.providerId &&
                item.kind == leadItem.kind))
              item,
        ];
        if (filtered.isEmpty) continue;
        final trackCount = filtered.where((item) => item.kind == HomeItemKind.track).length;
        final artistCount = filtered.where((item) => item.kind == HomeItemKind.artist).length;
        prepared.add((
          shelf: shelf,
          items: filtered,
          predominantlyTracks: trackCount * 2 >= filtered.length,
          predominantlyArtists: artistCount * 2 >= filtered.length,
        ));
      }

      final consumed = <int>{};

      void emitTrackShelf(int index) {
        consumed.add(index);
        final entry = prepared[index];
        final shelf = entry.shelf;
        final byId = <String, HomeShelfItem>{};
        final shelfTracks = <Track>[];
        for (final item in entry.items) {
          final titleKey = item.title.trim().toLowerCase();
          if (titleKey.isNotEmpty && !seenTrackTitles.add(titleKey)) continue;
          final id = '${item.pluginId}:${item.providerId}';
          byId[id] = item;
          shelfTracks.add(
            Track(
              id: id,
              title: item.title,
              artist: _cleanSubtitle(item.subtitle, shelf.providerName),
              liked: false,
              artworkAsset: item.artworkAsset,
            ),
          );
        }
        if (shelfTracks.isEmpty) return;

        final topGap = isFirstSection ? 0.0 : AppSpace.sectionGap;
        slivers.add(MediaCollection.heading(title: shelf.title, top: topGap));
        final remoteTrackActions = TrackActions(
          current: current,
          playbackIdentity: playbackIdentity,
          playing: playing,
          play: (track) {
            final item = byId[track.id];
            if (item == null || onShelfItemTap == null) return null;
            return () => onShelfItemTap!(item);
          },
          favorite: (_) => null,
        );
        if (shelfTracks.length <= 4) {
          slivers.add(
            MediaCollection.rows(
              tracks: shelfTracks,
              actions: remoteTrackActions,
              scope: ('remote-shelf', shelf.id),
            ),
          );
          endsWithRows = true;
        } else {
          slivers.add(
            SliverToBoxAdapter(
              child: MediaCollection.columns(
                listKey: ValueKey('remote-columns-${shelf.id}'),
                tracks: shelfTracks,
                actions: remoteTrackActions,
                scope: ('remote-shelf', shelf.id),
                rowsPerColumn: 3,
              ),
            ),
          );
          endsWithRows = false;
        }
        isFirstSection = false;
      }

      // M2 HomeStudy D rhythm:
      // 1. On repeat (local tracks above, or first remote track shelf when local is empty)
      if (tracks.isEmpty) {
        for (var i = 0; i < prepared.length; i++) {
          if (prepared[i].predominantlyTracks && prepared[i].items.isNotEmpty) {
            emitTrackShelf(i);
            break;
          }
        }
      }

      // 2. For you / first collection shelf as WeightedCardCarousel (7:3 hero pair)
      for (var i = 0; i < prepared.length; i++) {
        if (consumed.contains(i)) continue;
        final entry = prepared[i];
        if (!entry.predominantlyTracks && !entry.predominantlyArtists && entry.items.length >= 2) {
          consumed.add(i);
          final shelf = entry.shelf;
          final carouselItems = entry.items.length > 6 ? entry.items.sublist(0, 6) : entry.items;
          final topGap = isFirstSection ? 0.0 : AppSpace.sectionGap;
          slivers.add(MediaCollection.heading(title: shelf.title, top: topGap));
          slivers.add(
            SliverToBoxAdapter(
              child: WeightedCardCarousel(
                carouselKey: ValueKey('remote-carousel-${shelf.id}'),
                items: [
                  for (var j = 0; j < carouselItems.length; j++)
                    remoteCard(shelf, carouselItems[j], index: j),
                ],
              ),
            ),
          );
          endsWithRows = false;
          isFirstSection = false;
          break;
        }
      }

      // 3. Predominantly-track shelves as deduplicated grouped rows / 3-row columns
      for (var i = 0; i < prepared.length; i++) {
        if (consumed.contains(i)) continue;
        if (prepared[i].predominantlyTracks && prepared[i].items.isNotEmpty) {
          emitTrackShelf(i);
        }
      }

      // 4. Artist shelves (circular portraits), then square album/playlist shelves
      for (final artistsPass in const [true, false]) {
        for (var i = 0; i < prepared.length; i++) {
          if (consumed.contains(i)) continue;
          final entry = prepared[i];
          if (entry.items.isEmpty) continue;
          if (entry.predominantlyArtists != artistsPass) continue;
          consumed.add(i);
          final shelf = entry.shelf;
          final topGap = isFirstSection ? 0.0 : AppSpace.sectionGap;
          slivers.add(MediaCollection.heading(title: shelf.title, top: topGap));
          slivers.add(
            SliverToBoxAdapter(
              child: MediaCollection.shelf(
                listKey: ValueKey('remote-shelf-${shelf.id}'),
                artistCards: artistsPass,
                items: [
                  for (var j = 0; j < entry.items.length; j++)
                    remoteCard(shelf, entry.items[j], artist: artistsPass, index: j),
                ],
              ),
            ),
          );
          endsWithRows = false;
          isFirstSection = false;
        }
      }

      // 5. Any explicitly empty shelves (offline/manage-sources hint)
      for (var i = 0; i < prepared.length; i++) {
        if (consumed.contains(i)) continue;
        final shelf = prepared[i].shelf;
        final topGap = isFirstSection ? 0.0 : AppSpace.sectionGap;
        slivers.add(
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: topGap),
              child: AttributedShelfSection(
                key: ValueKey('remote-shelf-${shelf.id}'),
                shelf: _sanitizeShelf(shelf),
                onItemTap: onShelfItemTap,
                onManageSources: onManageSources,
              ),
            ),
          ),
        );
        endsWithRows = false;
        isFirstSection = false;
      }
    } else {
      if (tracks.isNotEmpty) {
        slivers.add(MediaCollection.rows(tracks: tracks, actions: actions));
      }
      for (final shelf in remoteShelves) {
        slivers.add(
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.sectionGap),
              child: AttributedShelfSection(
                key: ValueKey('remote-shelf-${shelf.id}'),
                shelf: _sanitizeShelf(shelf),
                onItemTap: onShelfItemTap,
                onManageSources: onManageSources,
              ),
            ),
          ),
        );
      }
      endsWithRows = remoteShelves.isEmpty && tracks.isNotEmpty;
    }

    if (showEmptyState) {
      slivers.add(
        _HomeEmptyStateSliver(
          refreshing: refreshing,
          hasCatalogSource: hasCatalogSource,
          refreshFailed: refreshFailed,
          onRetryRefresh: onRetryRefresh,
          onManageSources: onManageSources,
        ),
      );
    }

    return Feed(
      scroll: scroll,
      header: header,
      top: isFeatured ? 0 : header,
      // Grouped rows already include the final inter-row gap.
      bottom: isEmpty && !showEmptyState
          ? 0
          : AppSpace.feedBottom - (endsWithRows && !isEmpty ? AppSpace.groupGap : 0),
      onOffset: progress.update,
      physics: pullToRefresh ? const AlwaysScrollableScrollPhysics() : null,
      slivers: slivers,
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
  final HomeBannerLead lead;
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
    final scaler = MediaQuery.textScalerOf(context);
    final bottom = MusicHome._bannerBottom(scaler);
    final copyWidth = math.max(0.0, feed.width - (feed.gutter + 8) - (feed.gutter + 6));
    // Reserve horizontal clearance for the bottom-right Listen pill + halo so
    // long subtitles ellipsize cleanly without colliding with the pill.
    final pillClearance = math.max(144.0, 68.0 + scaler.scale(76.0));
    final subtitleEndInset = math.max(0.0, math.min(pillClearance, copyWidth - 88.0));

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
                  decodeHeight: bannerHeight - 28,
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
                  if (lines[2].$1.isNotEmpty)
                    Padding(
                      padding: EdgeInsetsDirectional.only(end: subtitleEndInset),
                      child: ellipsizedText(lines[2].$1, lines[2].$2, maxLines: lines[2].$3),
                    ),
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
