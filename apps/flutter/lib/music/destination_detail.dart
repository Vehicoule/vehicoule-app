import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../music_library.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/edge_tuck.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'destination_detail_strings.dart';
import 'media_card.dart';
import 'media_collection.dart';
import 'media_row.dart';
import 'track_actions.dart';

/// Shared album and artist detail body used by both Explore and Library.
///
/// Renders only the scrolling body (immersive hero, compact heading on scroll,
/// optional favorite toggle, multi-disc navigation across pages, track rows,
/// and pagination/error/empty states). Callers own the shared top bar, back
/// navigation, data loading, and actions.
class DestinationDetail extends StatefulWidget {
  const DestinationDetail({
    super.key,
    required this.destination,
    required this.tracks,
    required this.actions,
    this.onPlayWithContext,
    required this.header,
    required this.scroll,
    this.topBarSolid,
    required this.onFavorite,
    required this.onLoadMore,
    required this.loading,
    required this.failed,
    this.onRetry,
    this.discs,
    this.selectedDisc,
    this.onDiscChanged,
    this.eyebrow,
  });

  final MusicDestination destination;
  final List<Track> tracks;
  final TrackActions actions;

  /// Receives the tapped track and its bounded ordered suffix when supplied.
  final void Function(Track track, List<String> queueIds)? onPlayWithContext;

  final double header;
  final ScrollController scroll;

  /// Optional notifier updated with top-bar capsule solidity (`0` translucent
  /// over full-bleed album artwork -> `1` solid when leaving artwork).
  final ValueNotifier<double>? topBarSolid;
  final VoidCallback? onFavorite;
  final VoidCallback? onLoadMore;
  final bool loading;
  final bool failed;
  final VoidCallback? onRetry;

  /// Optional complete disc list (positive disc numbers sorted ascending, with
  /// `0` last for unnumbered tracks). When supplied, disc chips remain visible
  /// even before later discs load or when the selected disc's rows are absent.
  final List<int>? discs;

  /// Controlled disc selection used when [onDiscChanged] is provided.
  final int? selectedDisc;

  /// Optional controlled disc-selection callback. When non-null, the parent
  /// owns disc selection; when null, standalone internal selection is used.
  final ValueChanged<int?>? onDiscChanged;

  /// Optional eyebrow override rendered above the hero title (for example
  /// `PLAYLIST · YOUTUBE MUSIC` for remote catalog destinations).
  final String? eyebrow;

  @override
  State<DestinationDetail> createState() => _DestinationDetailState();
}

typedef _DiscGroup = ({int disc, List<Track> tracks});

class _DestinationDetailState extends State<DestinationDetail> {
  static const double _favoriteButtonSize = 48.0;
  static const double _favoriteGap = 12.0;
  static const double _favoriteSideSlot = _favoriteButtonSize + _favoriteGap;

  /// Selected disc filter for standalone mode: `null` means all discs, `> 0`
  /// means that disc number, and `0` means untagged tracks mixed into a
  /// multi-disc release.
  int? _selectedDisc;
  Object _discToken = Object();
  bool _discTapDispatched = false;
  bool? _overPhoto;
  double? _heroRange;
  bool? _reduced;
  bool _solidSyncScheduled = false;

  static int _trackDisc(Track track) {
    final raw = track.discNumber;
    return raw != null && raw > 0 ? raw : 0;
  }

  static List<int> _normalizeDiscs(List<int> raw) {
    if (raw.isEmpty) return const [];
    final positive = <int>{};
    var hasUntagged = false;
    for (final disc in raw) {
      if (disc > 0) {
        positive.add(disc);
      } else {
        hasUntagged = true;
      }
    }
    if (positive.length < 2) return const [];
    final sorted = positive.toList()..sort();
    return [...sorted, if (hasUntagged) 0];
  }

  static Map<int, List<Track>> _bucketTracks(List<Track> tracks) {
    final buckets = <int, List<Track>>{};
    for (final track in tracks) {
      final disc = _trackDisc(track);
      (buckets[disc] ??= <Track>[]).add(track);
    }
    return buckets;
  }

  static List<int> _resolveDiscs(DestinationDetail widget) {
    if (widget.destination.artist) return const [];
    final explicit = widget.discs;
    if (explicit != null) return _normalizeDiscs(explicit);
    return [for (final group in _partitionDiscs(widget.tracks, isArtist: false)) group.disc];
  }

  @override
  void didUpdateWidget(DestinationDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.topBarSolid != widget.topBarSolid || oldWidget.scroll != widget.scroll) {
      if (widget.topBarSolid != null) _scheduleTopBarSolidSync();
    }
    final oldControlled = oldWidget.onDiscChanged != null;
    final newControlled = widget.onDiscChanged != null;
    final oldDiscs = _resolveDiscs(oldWidget);
    final newDiscs = _resolveDiscs(widget);
    if (oldWidget.destination.id != widget.destination.id ||
        oldWidget.destination.artist != widget.destination.artist ||
        oldControlled != newControlled) {
      _selectedDisc = null;
      _discToken = Object();
      _discTapDispatched = false;
      return;
    }
    if (!newControlled && _selectedDisc != null && !newDiscs.contains(_selectedDisc)) {
      _selectedDisc = null;
      _discToken = Object();
      _discTapDispatched = false;
      return;
    }
    if (oldWidget.selectedDisc != widget.selectedDisc ||
        oldWidget.onDiscChanged != widget.onDiscChanged ||
        !listEquals(oldDiscs, newDiscs)) {
      _discToken = Object();
      _discTapDispatched = false;
    }
  }

  double _currentScrollOffset() {
    final positions = widget.scroll.positions;
    if (positions.isEmpty) return 0.0;
    final position = positions.first;
    return position.hasPixels ? position.pixels : 0.0;
  }

  void _scheduleTopBarSolidSync() {
    if (_solidSyncScheduled) return;
    _solidSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _solidSyncScheduled = false;
      if (!mounted) return;
      _publishTopBarSolid(_currentScrollOffset());
    });
  }

  void _publishTopBarSolid(double offset) {
    final notifier = widget.topBarSolid;
    final overPhoto = _overPhoto;
    final heroRange = _heroRange;
    final reduced = _reduced;
    if (notifier == null || overPhoto == null || heroRange == null || reduced == null) return;
    final next = _DestinationHeroDelegate.topBarSolidFor(
      overPhoto: overPhoto,
      shrinkOffset: offset,
      range: heroRange,
      reduced: reduced,
    );
    if (notifier.value != next) {
      notifier.value = next;
    }
  }

  static List<_DiscGroup> _partitionDiscs(List<Track> tracks, {required bool isArtist}) {
    if (isArtist || tracks.isEmpty) return const [];
    final buckets = _bucketTracks(tracks);
    final positive = buckets.keys.where((d) => d > 0).toList()..sort();
    if (positive.length < 2) return const [];
    return [
      for (final disc in positive) (disc: disc, tracks: buckets[disc]!),
      if (buckets.containsKey(0)) (disc: 0, tracks: buckets[0]!),
    ];
  }

  void _toggleDisc({
    required Object token,
    required String destinationId,
    required int disc,
    required int? expectedSelected,
    required bool expectedControlled,
  }) {
    if (!mounted) return;
    if (!identical(token, _discToken)) return;
    if (widget.destination.id != destinationId || widget.destination.artist) return;
    final controlled = widget.onDiscChanged != null;
    if (controlled != expectedControlled) return;
    final availableDiscs = _resolveDiscs(widget);
    if (availableDiscs.isEmpty || !availableDiscs.contains(disc)) return;
    final rawCurrent = controlled ? widget.selectedDisc : _selectedDisc;
    final current = availableDiscs.contains(rawCurrent) ? rawCurrent : null;
    if (current != expectedSelected) return;
    final next = current == disc ? null : disc;
    if (controlled) {
      if (_discTapDispatched) return;
      _discTapDispatched = true;
      try {
        widget.onDiscChanged!(next);
      } finally {
        final binding = WidgetsBinding.instance;
        if (binding.hasScheduledFrame) {
          binding.addPostFrameCallback((_) {
            _discTapDispatched = false;
          });
        } else {
          scheduleMicrotask(() {
            _discTapDispatched = false;
          });
        }
      }
      return;
    }
    if (_selectedDisc == next) return;
    setState(() => _selectedDisc = next);
  }

  String _discLabel(Strings s, int disc) =>
      disc > 0 ? s.destinationDisc(disc) : s.destinationOtherTracks;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final destination = widget.destination;
    final controlledDisc = widget.onDiscChanged != null;
    final availableDiscs = _resolveDiscs(widget);
    final multiDisc = availableDiscs.isNotEmpty;
    final rawSelected = controlledDisc ? widget.selectedDisc : _selectedDisc;
    final selectedDisc = multiDisc && availableDiscs.contains(rawSelected) ? rawSelected : null;
    final positiveDiscCount = availableDiscs.where((d) => d > 0).length;
    final discToken = _discToken;

    final metaParts = <String>[
      if (multiDisc) s.destinationDiscCount(positiveDiscCount),
      if (widget.onLoadMore == null &&
          widget.tracks.isNotEmpty &&
          (!controlledDisc || selectedDisc == null))
        s.trackCount(widget.tracks.length),
    ];
    final metaLine = metaParts.isEmpty ? null : metaParts.join(' · ');

    final subtitle = destination.subtitle?.trim();
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;
    final activeDiscLabel = selectedDisc == null ? null : _discLabel(s, selectedDisc);
    final compactSubtitle = switch ((hasSubtitle, activeDiscLabel)) {
      (true, final disc?) => '$subtitle · $disc',
      (false, final disc?) => disc,
      (true, null) => subtitle,
      (false, null) => null,
    };

    return LayoutBuilder(
      builder: (context, bounds) {
        final width = bounds.maxWidth;
        final viewportHeight = bounds.maxHeight;
        final gutter = compactGutter(width);
        final contentWidth = math.max(48.0, width - 2 * gutter);
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final reduced = AppMotion.isReduced(context);

        final compactTitleH = measureText(context, 'Ag', text.titleMedium!, maxLines: 1).height;
        final compactSubH = compactSubtitle != null
            ? measureText(context, 'Ag', text.bodyMedium!, maxLines: 1).height + 2
            : 0.0;
        final compactHeight = math.max(56.0, (compactTitleH + compactSubH + 16.0).ceilToDouble());
        final minExtent = widget.header + compactHeight;

        final heroHeight = _measureHeroHeight(
          context,
          s: s,
          text: text,
          destination: destination,
          eyebrowOverride: widget.eyebrow,
          subtitle: hasSubtitle ? subtitle : null,
          metaLine: metaLine,
          hasFavorite: widget.onFavorite != null,
          header: widget.header,
          width: width,
          viewportHeight: viewportHeight,
          contentWidth: contentWidth,
          scale: scale,
        );
        final maxExtent = math.max(minExtent, heroHeight);
        final overPhoto = !destination.artist && destination.artworkAsset != null;
        final heroRange = math.max(0.0, maxExtent - minExtent);
        if (_overPhoto != overPhoto || _heroRange != heroRange || _reduced != reduced) {
          _overPhoto = overPhoto;
          _heroRange = heroRange;
          _reduced = reduced;
          if (widget.topBarSolid != null) _scheduleTopBarSolidSync();
        }

        final slivers = <Widget>[
          SliverPersistentHeader(
            pinned: true,
            delegate: _DestinationHeroDelegate(
              destination: destination,
              eyebrowOverride: widget.eyebrow,
              subtitle: hasSubtitle ? subtitle : null,
              metaLine: metaLine,
              compactSubtitle: compactSubtitle,
              onFavorite: widget.onFavorite,
              header: widget.header,
              compactHeight: compactHeight,
              minExtentValue: minExtent,
              maxExtentValue: maxExtent,
              width: width,
              gutter: gutter,
              contentWidth: contentWidth,
              scale: scale,
              reduced: reduced,
              brightness: theme.brightness,
            ),
          ),
          if (multiDisc) ...[
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
            SliverToBoxAdapter(
              key: PageStorageKey(('destination-discs', destination.id)),
              child: MediaCollection.chips(
                listKey: const ValueKey('destination-disc-rail'),
                items: [
                  for (final disc in availableDiscs)
                    MediaCardItem(
                      key: ValueKey(disc > 0 ? 'destination-disc-$disc' : 'destination-disc-other'),
                      title: _discLabel(s, disc),
                      selected: selectedDisc == disc,
                      pressIdentity: (
                        'destination-disc',
                        destination.id,
                        disc,
                        selectedDisc,
                        controlledDisc,
                      ),
                      onTap: () => _toggleDisc(
                        token: discToken,
                        destinationId: destination.id,
                        disc: disc,
                        expectedSelected: selectedDisc,
                        expectedControlled: controlledDisc,
                      ),
                    ),
                ],
              ),
            ),
          ],
          ..._trackSlivers(
            context,
            s: s,
            availableDiscs: availableDiscs,
            selectedDisc: selectedDisc,
          ),
        ];

        return Feed(
          scroll: widget.scroll,
          header: minExtent,
          top: 0,
          bottom: AppSpace.feedBottom,
          onOffset: widget.topBarSolid != null ? _publishTopBarSolid : null,
          slivers: slivers,
        );
      },
    );
  }

  List<Widget> _emptyOrStatusSlivers(BuildContext context, {required Strings s}) {
    final theme = Theme.of(context);
    if (widget.loading) {
      return [
        FeedInset(
          top: 24,
          sliver: SliverToBoxAdapter(
            child: Center(
              child: Semantics(
                liveRegion: true,
                child: Text(s.destinationLoading, style: theme.textTheme.bodyMedium),
              ),
            ),
          ),
        ),
      ];
    }
    if (widget.failed) {
      return [
        FeedInset(
          top: 24,
          sliver: SliverToBoxAdapter(
            child: _ErrorFooter(message: s.destinationLoadFailed, onRetry: widget.onRetry),
          ),
        ),
      ];
    }
    if (widget.onLoadMore != null) {
      return [
        FeedInset(
          top: 24,
          sliver: SliverToBoxAdapter(
            child: Center(
              child: TextButton(
                key: const ValueKey('destination-load-more'),
                onPressed: widget.onLoadMore,
                child: Text(s.moreLikes),
              ),
            ),
          ),
        ),
      ];
    }
    return [MediaCollection.empty(message: s.destinationEmpty(artist: widget.destination.artist))];
  }

  List<Widget> _trackSlivers(
    BuildContext context, {
    required Strings s,
    required List<int> availableDiscs,
    required int? selectedDisc,
  }) {
    final destination = widget.destination;
    final tracks = widget.tracks;
    final theme = Theme.of(context);

    if (tracks.isEmpty) {
      return _emptyOrStatusSlivers(context, s: s);
    }

    final slivers = <Widget>[];
    if (availableDiscs.isNotEmpty) {
      final buckets = _bucketTracks(tracks);
      if (selectedDisc == null) {
        final loadedGroups = <_DiscGroup>[
          for (final disc in availableDiscs)
            if (buckets[disc] case final list?) (disc: disc, tracks: list),
          for (final entry in buckets.entries)
            if (!availableDiscs.contains(entry.key)) (disc: entry.key, tracks: entry.value),
        ];
        final contextTracks = [for (final group in loadedGroups) ...group.tracks];
        var contextOffset = 0;
        for (final (index, group) in loadedGroups.indexed) {
          final groupOffset = contextOffset;
          contextOffset += group.tracks.length;
          slivers.add(
            MediaCollection.heading(
              title: _discLabel(s, group.disc),
              top: index == 0 ? 16 : AppSpace.sectionGap,
              bottom: AppSpace.headingBottom,
            ),
          );
          slivers.add(
            _DestinationTrackGroup(
              tracks: group.tracks,
              contextTracks: contextTracks,
              contextOffset: groupOffset,
              actions: widget.actions,
              onPlayWithContext: widget.onPlayWithContext,
              destination: destination,
              discScope: group.disc,
            ),
          );
        }
      } else {
        final activeTracks = buckets[selectedDisc];
        if (activeTracks == null || activeTracks.isEmpty) {
          return _emptyOrStatusSlivers(context, s: s);
        }
        slivers.add(
          _DestinationTrackGroup(
            tracks: activeTracks,
            contextTracks: activeTracks,
            contextOffset: 0,
            actions: widget.actions,
            onPlayWithContext: widget.onPlayWithContext,
            destination: destination,
            discScope: selectedDisc,
            top: 14,
          ),
        );
      }
    } else {
      slivers.add(
        _DestinationTrackGroup(
          tracks: tracks,
          contextTracks: tracks,
          contextOffset: 0,
          actions: widget.actions,
          onPlayWithContext: widget.onPlayWithContext,
          destination: destination,
          discScope: null,
          top: 16,
        ),
      );
    }

    if (widget.loading) {
      slivers.add(
        FeedInset(
          top: 16,
          sliver: SliverToBoxAdapter(
            child: Center(
              child: Semantics(
                liveRegion: true,
                child: Text(s.destinationLoading, style: theme.textTheme.bodyMedium),
              ),
            ),
          ),
        ),
      );
    } else if (widget.failed) {
      slivers.add(
        FeedInset(
          top: 16,
          sliver: SliverToBoxAdapter(
            child: _ErrorFooter(message: s.destinationLoadFailed, onRetry: widget.onRetry),
          ),
        ),
      );
    } else if (widget.onLoadMore != null) {
      slivers.add(
        FeedInset(
          top: 16,
          sliver: SliverToBoxAdapter(
            child: Center(
              child: TextButton(
                key: const ValueKey('destination-load-more'),
                onPressed: widget.onLoadMore,
                child: Text(s.moreLikes),
              ),
            ),
          ),
        ),
      );
    }

    return slivers;
  }

  static double _artistPortraitDiameter(double contentWidth) =>
      math.min(144.0, math.max(88.0, contentWidth * 0.36));

  static TextStyle _heroTitleStyle(TextTheme text, double contentWidth, double scale) {
    if (contentWidth < 320 || scale > 1.35) {
      return text.headlineSmall!;
    }
    return text.headlineLarge!;
  }

  static double _measureHeroHeight(
    BuildContext context, {
    required Strings s,
    required TextTheme text,
    required MusicDestination destination,
    String? eyebrowOverride,
    required String? subtitle,
    required String? metaLine,
    required bool hasFavorite,
    required double header,
    required double width,
    required double viewportHeight,
    required double contentWidth,
    required double scale,
  }) {
    final stackFavorite = hasFavorite && (contentWidth < 320 || scale > 1.35);
    final sideReserve = !hasFavorite || stackFavorite
        ? 0.0
        : (destination.artist ? 2 * _favoriteSideSlot : _favoriteSideSlot);
    final textWidth = math.max(48.0, contentWidth - 16.0 - sideReserve);
    final eyebrow = (eyebrowOverride ?? (destination.artist ? s.destinationArtist : s.kindAlbum))
        .toUpperCase();
    final titleStyle = _heroTitleStyle(text, contentWidth, scale);
    final subStyle = text.bodyMedium!;

    final eyebrowH = measureText(context, eyebrow, text.labelSmall!, maxWidth: textWidth).height;
    final titleH = measureText(
      context,
      destination.title,
      titleStyle,
      maxWidth: textWidth,
      maxLines: 2,
    ).height;
    final subH = subtitle == null
        ? 0.0
        : measureText(context, subtitle, subStyle, maxWidth: textWidth, maxLines: 2).height + 4.0;
    final metaH = metaLine == null
        ? 0.0
        : measureText(context, metaLine, subStyle, maxWidth: textWidth, maxLines: 1).height + 4.0;

    final textBlockH = eyebrowH + 4.0 + titleH + subH + metaH + 4.0;
    final favBlockH = stackFavorite ? 58.0 : 0.0;
    final contentRowH = stackFavorite ? textBlockH + favBlockH : math.max(textBlockH, 48.0);

    if (destination.artist) {
      final portrait = _artistPortraitDiameter(contentWidth);
      final needed = header + 12.0 + portrait + 16.0 + contentRowH + 22.0;
      return needed.ceilToDouble();
    }

    final aestheticFloor = math.min(
      math.min(width * 0.84, 344.0),
      viewportHeight.isFinite && viewportHeight > 0
          ? math.max(240.0, viewportHeight * 0.54)
          : 344.0,
    );
    final needed = header + 24.0 + contentRowH + 24.0;
    return math.max(aestheticFloor, needed).ceilToDouble();
  }
}

class _ErrorFooter extends StatelessWidget {
  const _ErrorFooter({required this.message, required this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(height: 8),
            TextButton(
              key: const ValueKey('destination-retry'),
              onPressed: onRetry,
              child: Text(s.retry),
            ),
          ],
        ],
      ),
    );
  }
}

class _DestinationTrackGroup extends StatelessWidget {
  const _DestinationTrackGroup({
    required this.tracks,
    required this.contextTracks,
    required this.contextOffset,
    required this.actions,
    required this.onPlayWithContext,
    required this.destination,
    required this.discScope,
    this.top = 0,
  });

  final List<Track> tracks;
  final List<Track> contextTracks;
  final int contextOffset;
  final TrackActions actions;
  final void Function(Track track, List<String> queueIds)? onPlayWithContext;
  final MusicDestination destination;
  final int? discScope;
  final double top;

  @override
  Widget build(BuildContext context) {
    final gutter = FeedScope.of(context).gutter;
    final seen = <String, int>{};
    final keys = <Key>[
      for (final track in tracks)
        () {
          final count = seen[track.id] ?? 0;
          seen[track.id] = count + 1;
          return count == 0 ? ValueKey(track.id) : ValueKey((track.id, count));
        }(),
    ];
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(gutter, top, gutter, 0),
      sliver: SliverList.builder(
        itemCount: tracks.length,
        itemBuilder: (_, index) {
          final track = tracks[index];
          VoidCallback? playAction() {
            final play = actions.play(track);
            final contextual = onPlayWithContext;
            if (play == null || contextual == null) return play;
            final queueIds = queueContextSuffix(contextTracks, contextOffset + index);
            return () => contextual(track, queueIds);
          }

          final trackNumber =
              !destination.artist && track.trackNumber != null && track.trackNumber! > 0
              ? track.trackNumber
              : null;
          return Padding(
            key: keys[index],
            padding: EdgeInsets.only(bottom: index == tracks.length - 1 ? 0 : AppSpace.groupGap),
            child: TrackMediaRow(
              track: track,
              first: index == 0,
              last: index == tracks.length - 1,
              selected: actions.isSelected(track),
              active: actions.isActive(track),
              playIdentity: actions.playIdentity(track, (
                'destination',
                destination.id,
                destination.artist,
                discScope,
                index,
              )),
              onPlay: playAction(),
              onFavorite: actions.favorite(track),
              rank: trackNumber,
            ),
          );
        },
      ),
    );
  }
}

class _DestinationHeroDelegate extends SliverPersistentHeaderDelegate {
  const _DestinationHeroDelegate({
    required this.destination,
    this.eyebrowOverride,
    required this.subtitle,
    required this.metaLine,
    required this.compactSubtitle,
    required this.onFavorite,
    required this.header,
    required this.compactHeight,
    required this.minExtentValue,
    required this.maxExtentValue,
    required this.width,
    required this.gutter,
    required this.contentWidth,
    required this.scale,
    required this.reduced,
    required this.brightness,
  });

  final MusicDestination destination;
  final String? eyebrowOverride;
  final String? subtitle;
  final String? metaLine;
  final String? compactSubtitle;
  final VoidCallback? onFavorite;
  final double header;
  final double compactHeight;
  final double minExtentValue;
  final double maxExtentValue;
  final double width;
  final double gutter;
  final double contentWidth;
  final double scale;
  final bool reduced;
  final Brightness brightness;

  @override
  double get minExtent => minExtentValue;

  @override
  double get maxExtent => maxExtentValue;

  @override
  bool shouldRebuild(covariant _DestinationHeroDelegate old) =>
      destination != old.destination ||
      eyebrowOverride != old.eyebrowOverride ||
      subtitle != old.subtitle ||
      metaLine != old.metaLine ||
      compactSubtitle != old.compactSubtitle ||
      onFavorite != old.onFavorite ||
      header != old.header ||
      compactHeight != old.compactHeight ||
      minExtentValue != old.minExtentValue ||
      maxExtentValue != old.maxExtentValue ||
      width != old.width ||
      gutter != old.gutter ||
      contentWidth != old.contentWidth ||
      scale != old.scale ||
      reduced != old.reduced ||
      brightness != old.brightness;

  static double collapseProgress({
    required double shrinkOffset,
    required double range,
    required bool reduced,
  }) {
    final raw = range <= 0 ? 1.0 : (shrinkOffset / range).clamp(0.0, 1.0);
    return reduced ? (raw >= 0.5 ? 1.0 : 0.0) : raw;
  }

  static double topBarSolidFor({
    required bool overPhoto,
    required double shrinkOffset,
    required double range,
    required bool reduced,
  }) {
    if (!overPhoto) return 1.0;
    final t = collapseProgress(shrinkOffset: shrinkOffset, range: range, reduced: reduced);
    return ((t - 0.20) / 0.52).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final range = math.max(0.0, maxExtent - minExtent);
    final t = collapseProgress(shrinkOffset: shrinkOffset, range: range, reduced: reduced);
    final expandedActive = t < 0.55;
    final compactAlpha = ((t - 0.50) / 0.45).clamp(0.0, 1.0);
    final expandedAlpha = (1.0 - t / 0.72).clamp(0.0, 1.0);
    final canvas = Theme.of(context).scaffoldBackgroundColor;

    final showExpanded = expandedAlpha > 0.01;
    final showCompact = compactAlpha > 0.01;

    return ColoredBox(
      color: canvas,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (showExpanded)
            ExcludeFocus(
              excluding: !expandedActive,
              child: ExcludeSemantics(
                excluding: !expandedActive,
                child: IgnorePointer(
                  ignoring: !expandedActive,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.bottomCenter,
                      minHeight: maxExtent,
                      maxHeight: maxExtent,
                      child: _maybeFade(
                        expandedAlpha,
                        _ExpandedHero(
                          destination: destination,
                          eyebrowOverride: eyebrowOverride,
                          subtitle: subtitle,
                          metaLine: metaLine,
                          onFavorite: onFavorite,
                          header: header,
                          width: width,
                          height: maxExtent,
                          gutter: gutter,
                          contentWidth: contentWidth,
                          scale: scale,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (showCompact)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: minExtent,
              child: ExcludeFocus(
                excluding: expandedActive,
                child: ExcludeSemantics(
                  excluding: expandedActive,
                  child: IgnorePointer(
                    ignoring: expandedActive,
                    child: _maybeFade(
                      compactAlpha,
                      _CompactHeadingBar(
                        destination: destination,
                        subtitle: compactSubtitle,
                        onFavorite: onFavorite,
                        header: header,
                        compactHeight: compactHeight,
                        gutter: gutter,
                        overlapsContent: overlapsContent || t >= 0.99,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _maybeFade(double alpha, Widget child) {
    if (alpha >= 0.99) return child;
    if (alpha <= 0.01) return const SizedBox.shrink();
    return Opacity(opacity: alpha, child: child);
  }
}

class _ExpandedHero extends StatelessWidget {
  const _ExpandedHero({
    required this.destination,
    this.eyebrowOverride,
    required this.subtitle,
    required this.metaLine,
    required this.onFavorite,
    required this.header,
    required this.width,
    required this.height,
    required this.gutter,
    required this.contentWidth,
    required this.scale,
  });

  final MusicDestination destination;
  final String? eyebrowOverride;
  final String? subtitle;
  final String? metaLine;
  final VoidCallback? onFavorite;
  final double header;
  final double width;
  final double height;
  final double gutter;
  final double contentWidth;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final isArtist = destination.artist;
    final hasArtwork = destination.artworkAsset != null;
    final overPhoto = !isArtist && hasArtwork;
    final stackFavorite = onFavorite != null && (contentWidth < 320 || scale > 1.35);
    // Keep non-photo hero surfaces distinct from Graphite's solid top-bar
    // capsules (`colors.surface`) and fallback/button fills (`surfaceContainerHigh`).
    final heroFill = colors.brightness == Brightness.dark
        ? colors.surfaceContainerLow
        : colors.surface;

    final primaryInk = overPhoto ? Colors.white : colors.onSurface;
    final secondaryInk = overPhoto ? Colors.white.withValues(alpha: 0.86) : colors.onSurfaceVariant;
    final eyebrow = (eyebrowOverride ?? (isArtist ? s.destinationArtist : s.kindAlbum))
        .toUpperCase();
    final titleStyle = _DestinationDetailState._heroTitleStyle(
      text,
      contentWidth,
      scale,
    ).copyWith(color: primaryInk);
    final subStyle = text.bodyMedium!.copyWith(color: secondaryInk);

    final titleWidget = Semantics(
      header: true,
      child: destination.title.contains(RegExp(r'\s'))
          ? Text(
              destination.title,
              style: titleStyle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: isArtist ? TextAlign.center : TextAlign.start,
            )
          : FittedBox(
              fit: BoxFit.scaleDown,
              alignment: isArtist ? Alignment.center : AlignmentDirectional.centerStart,
              child: Text(destination.title, style: titleStyle, maxLines: 1),
            ),
    );

    final textBlock = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: isArtist ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        ellipsizedText(
          eyebrow,
          text.labelSmall?.copyWith(color: secondaryInk),
          textAlign: isArtist ? TextAlign.center : TextAlign.start,
        ),
        const SizedBox(height: 4),
        titleWidget,
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          ellipsizedText(
            subtitle!,
            subStyle,
            maxLines: 2,
            textAlign: isArtist ? TextAlign.center : TextAlign.start,
          ),
        ],
        if (metaLine != null) ...[
          const SizedBox(height: 4),
          ellipsizedText(
            metaLine!,
            subStyle,
            maxLines: 1,
            textAlign: isArtist ? TextAlign.center : TextAlign.start,
          ),
        ],
      ],
    );

    final favoriteButton = onFavorite == null
        ? null
        : _DestinationFavoriteButton(
            key: const ValueKey('destination-favorite'),
            destination: destination,
            onPressed: onFavorite!,
            overPhoto: overPhoto,
          );

    if (isArtist) {
      final diameter = _DestinationDetailState._artistPortraitDiameter(contentWidth);
      return ClipRSuperellipse(
        key: const ValueKey('destination-hero'),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(AppRadius.banner)),
        child: ColoredBox(
          color: heroFill,
          child: Padding(
            padding: EdgeInsets.fromLTRB(gutter + 8, header + 12, gutter + 8, 22),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SizedBox.square(
                  dimension: diameter,
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: colors.onSurface.withValues(
                          alpha: colors.brightness == Brightness.dark ? 0.10 : 0.07,
                        ),
                        width: 0.75,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(diameter / 2),
                      child: artworkThumbnail(
                        context,
                        artworkAsset: destination.artworkAsset,
                        size: diameter,
                        fallbackIcon: Icons.person_rounded,
                        fallbackIconSize: diameter * 0.42,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (favoriteButton == null)
                  textBlock
                else if (stackFavorite)
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [textBlock, const SizedBox(height: 10), favoriteButton],
                  )
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const SizedBox(width: _DestinationDetailState._favoriteSideSlot),
                      Expanded(child: textBlock),
                      const SizedBox(width: _DestinationDetailState._favoriteGap),
                      favoriteButton,
                    ],
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return ClipRSuperellipse(
      key: const ValueKey('destination-hero'),
      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(AppRadius.banner)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasArtwork)
            RepaintBoundary(
              child: CoverBackdrop(
                artworkAsset: destination.artworkAsset,
                banner: true,
                decodeWidth: width,
                decodeHeight: height,
              ),
            )
          else
            ColoredBox(
              color: heroFill,
              child: Align(
                alignment: AlignmentDirectional.topEnd,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(top: header, end: gutter + 8),
                  child: Icon(
                    Icons.album_rounded,
                    size: 136,
                    color: colors.onSurface.withValues(alpha: 0.08),
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(gutter + 8, header + 24, gutter + 8, 24),
            child: Align(
              alignment: AlignmentDirectional.bottomStart,
              child: favoriteButton == null
                  ? textBlock
                  : stackFavorite
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [textBlock, const SizedBox(height: 10), favoriteButton],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(child: textBlock),
                        const SizedBox(width: _DestinationDetailState._favoriteGap),
                        favoriteButton,
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompactHeadingBar extends StatelessWidget {
  const _CompactHeadingBar({
    required this.destination,
    required this.subtitle,
    required this.onFavorite,
    required this.header,
    required this.compactHeight,
    required this.gutter,
    required this.overlapsContent,
  });

  final MusicDestination destination;
  final String? subtitle;
  final VoidCallback? onFavorite;
  final double header;
  final double compactHeight;
  final double gutter;
  final bool overlapsContent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = theme.textTheme;
    final canvas = theme.scaffoldBackgroundColor;
    final isArtist = destination.artist;

    const thumbSize = 36.0;
    final thumbImage = artworkThumbnail(
      context,
      artworkAsset: destination.artworkAsset,
      size: thumbSize,
      fallbackIcon: isArtist ? Icons.person_rounded : Icons.album_rounded,
      fallbackIconSize: 20,
    );
    final thumb = SizedBox.square(
      dimension: thumbSize,
      child: isArtist
          ? ClipRRect(borderRadius: BorderRadius.circular(thumbSize / 2), child: thumbImage)
          : ClipRSuperellipse(
              borderRadius: BorderRadius.circular(AppRadius.thumbInner),
              child: thumbImage,
            ),
    );

    return DecoratedBox(
      key: const ValueKey('destination-compact-heading'),
      decoration: BoxDecoration(
        color: canvas,
        border: overlapsContent
            ? Border(bottom: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.45)))
            : null,
      ),
      child: Padding(
        padding: EdgeInsets.only(top: header, left: gutter, right: gutter),
        child: SizedBox(
          height: compactHeight,
          child: Row(
            children: [
              thumb,
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: ellipsizedText(destination.title, text.titleMedium),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      ellipsizedText(subtitle!, text.bodyMedium),
                    ],
                  ],
                ),
              ),
              if (onFavorite != null) ...[
                const SizedBox(width: 4),
                _DestinationFavoriteButton(
                  key: const ValueKey('destination-compact-favorite'),
                  destination: destination,
                  onPressed: onFavorite!,
                  overPhoto: false,
                  compact: true,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DestinationFavoriteButton extends StatelessWidget {
  const _DestinationFavoriteButton({
    super.key,
    required this.destination,
    required this.onPressed,
    required this.overPhoto,
    this.compact = false,
  });

  final MusicDestination destination;
  final VoidCallback onPressed;
  final bool overPhoto;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final colors = Theme.of(context).colorScheme;
    final liked = destination.liked;
    final tooltip = liked
        ? s.destinationRemoveFavorite(artist: destination.artist)
        : s.destinationAddFavorite(artist: destination.artist);

    final Color bg;
    final Color fg;
    if (compact) {
      bg = Colors.transparent;
      fg = liked ? colors.primary : colors.onSurfaceVariant;
    } else if (overPhoto) {
      if (liked) {
        // Over the dark album scrim, keep the selected pill crisp and bright in
        // both Zinc (`#FFFFFF`) and Graphite (`#F6F7FA`) with dark strong ink.
        final dark = colors.brightness == Brightness.dark;
        bg = dark ? colors.primary : colors.surface;
        fg = dark ? colors.onPrimary : colors.primary;
      } else {
        bg = Colors.white.withValues(alpha: 0.22);
        fg = Colors.white;
      }
    } else if (liked) {
      bg = colors.primary;
      fg = colors.onPrimary;
    } else {
      bg = colors.surfaceContainerHigh;
      fg = colors.onSurface;
    }

    return ExpressiveIconButton(
      itemScope: destination.id,
      actionIdentity: ('destination-favorite', destination.id, liked),
      tooltip: tooltip,
      selected: liked,
      onPressed: onPressed,
      size: const Size.square(_DestinationDetailState._favoriteButtonSize),
      iconSize: 22,
      background: bg,
      foreground: fg,
      icon: const Icon(Icons.favorite_border_rounded),
      selectedIcon: const Icon(Icons.favorite_rounded),
    );
  }
}
