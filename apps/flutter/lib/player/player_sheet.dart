import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable, kReleaseMode;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../play_button.dart';
import '../playback.g.dart';
import '../playback_clock.dart';
import '../shell/compact_shell.dart';
import '../strings.dart';
import '../theme.dart';
import '../timeline.dart';
import '../transport.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import 'lyrics_pane.dart';
import 'player_actions.dart';
import 'player_actions_strings.dart';
import 'playlist_picker_sheet.dart';
import 'queue_pane.dart';
import 'sheet_controller.dart';
import 'sheet_layout.dart';

const _quietTapStyle = ButtonStyle(
  splashFactory: NoSplash.splashFactory,
  overlayColor: WidgetStateProperty.fromMap({WidgetState.pressed: Colors.transparent}),
);

PlaybackRepeatMode _nextPlaybackRepeatMode(PlaybackRepeatMode mode) => switch (mode) {
  PlaybackRepeatMode.off => PlaybackRepeatMode.all,
  PlaybackRepeatMode.all => PlaybackRepeatMode.one,
  PlaybackRepeatMode.one => PlaybackRepeatMode.off,
};

class PlayerSheet extends StatefulWidget {
  const PlayerSheet({
    super.key,
    required this.tracks,
    required this.current,
    this.loadId,
    this.inputEpoch = 0,
    this.seekEpoch = 0,
    required this.playing,
    required this.play,
    required this.favorite,
    required this.progress,
    required this.onToggle,
    required this.onLike,
    this.message,
    this.onSeek,
    this.queue,
    this.repeatMode,
    this.shuffle,
    this.onNext,
    this.onPrevious,
    this.onToggleShuffle,
    this.onCycleRepeat,
    this.jumpToEntry,
    this.removeEntry,
    this.moveEntry,
    this.onClearQueue,
    this.favoriteQueueEntry,
    this.lyrics,
    this.lyricsLoading = false,
    this.onRequestLyrics,
    this.onRetryLyrics,
    this.showDetails = true,
    this.actionsController,
  });

  final List<Track> tracks;
  final Track? current;
  final int? loadId;
  final int inputEpoch, seekEpoch;
  final bool playing, showDetails;
  final VoidCallback? Function(Track) play, favorite;
  final String? message;
  final ValueListenable<Position?> progress;
  final VoidCallback? onToggle, onLike;
  final ValueChanged<PlaybackSeek>? onSeek;
  final QueueSnapshot? queue;
  final PlaybackRepeatMode? repeatMode;
  final bool? shuffle;
  final VoidCallback? onNext, onPrevious, onToggleShuffle, onCycleRepeat, onClearQueue;
  final VoidCallback? Function(QueueEntry)? jumpToEntry, removeEntry, favoriteQueueEntry;
  final VoidCallback? Function(QueueEntry, int toIndex)? moveEntry;
  final LyricsResult? lyrics;
  final bool lyricsLoading;
  final VoidCallback? onRequestLyrics, onRetryLyrics;
  final PlayerActionsController? actionsController;

  @override
  State<PlayerSheet> createState() => _PlayerSheetState();
}

class _PlayerSheetState extends State<PlayerSheet> with TickerProviderStateMixin {
  final _homeKey = GlobalKey();
  final _queueScroll = ScrollController();
  late final _controller = PlayerSheetController(
    vsync: this,
    maxDetent: widget.showDetails ? 2 : 1,
    queueScroll: _queueScroll,
    isMounted: () => mounted,
    isReduced: () => MediaQuery.disableAnimationsOf(context),
  );
  late final _clock = PlaybackClock(
    vsync: this,
    progress: widget.progress,
    active: _clockActive,
    trackId: widget.current?.id,
  );

  // Position ticks go straight to PlaybackClock. Only timeline configuration
  // changes need to rebuild the slider and its accessibility actions.
  final _timeline = ValueNotifier<(int?, int, bool)?>(null);

  // Per-frame motion values (transfer, labels, origin) for the timeline.
  // Mutated on each open_close frame instead of rebuilding PlaybackTimeline.
  final _timelineMotion = ValueNotifier<({double transfer, double labels, double origin})>((
    transfer: 0.0,
    labels: 0.0,
    origin: 0.0,
  ));

  void _syncTimeline() {
    final sample = widget.progress.value;
    _timeline.value = sample == null ? null : (sample.loadId, sample.durationMs, sample.advancing);
  }

  @override
  void initState() {
    super.initState();
    widget.progress.addListener(_syncTimeline);
    _syncTimeline();
    widget.actionsController?.addListener(_onActionsChanged);
    widget.actionsController?.setTrack(widget.current?.id);
  }

  void _onActionsChanged() {
    if (mounted) setState(() {});
  }

  bool _sheetOwnsBack = false;
  ImageProvider? _upNext, _upNextPeek;
  PlaybackRepeatMode _repeat = PlaybackRepeatMode.off;
  bool _shuffle = false;
  final _saved = <String>{}, _listed = <String>{};

  Object get _selection => (widget.inputEpoch, widget.current?.id, widget.loadId);
  bool get _clockActive => widget.current != null && widget.playing && widget.onToggle != null;
  int get _currentIndex => widget.tracks.indexWhere((t) => t.id == widget.current?.id);
  bool get _usesRealQueue =>
      widget.queue != null ||
      widget.repeatMode != null ||
      widget.shuffle != null ||
      widget.onNext != null ||
      widget.onPrevious != null ||
      widget.onToggleShuffle != null ||
      widget.onCycleRepeat != null;

  ({int currentIndex, List<QueueEntry> upcoming}) _resolveRealQueue() {
    final q = widget.queue;
    if (q == null || q.entries.isEmpty) {
      return (currentIndex: -1, upcoming: const []);
    }
    var idx = q.currentIndex ?? -1;
    if (idx < 0 || idx >= q.entries.length) {
      final eid = q.currentEntryId;
      idx = eid == null ? -1 : q.entries.indexWhere((e) => e.entryId == eid);
    }
    if (idx < 0) return (currentIndex: -1, upcoming: const []);
    final upcoming = idx + 1 < q.entries.length ? q.entries.sublist(idx + 1) : const <QueueEntry>[];
    return (currentIndex: idx, upcoming: upcoming);
  }

  @override
  void dispose() {
    widget.progress.removeListener(_syncTimeline);
    widget.actionsController?.removeListener(_onActionsChanged);
    _timeline.dispose();
    _timelineMotion.dispose();
    _queueScroll.dispose();
    _controller.dispose();
    _clock.dispose();
    super.dispose();
  }

  void _seek(PlaybackSeek seek) {
    if (_controller.canInteract) widget.onSeek?.call(seek);
  }

  void _prepareNextCover() {
    if (!widget.showDetails) return;
    ImageProvider? resolve(int offset, double size) {
      String? asset;
      if (_usesRealQueue) {
        final upcoming = _resolveRealQueue().upcoming;
        if (offset - 1 < 0 || offset - 1 >= upcoming.length) return null;
        asset = upcoming[offset - 1].track.artworkAsset;
      } else {
        final i = _currentIndex;
        if (i < 0 || widget.tracks.length <= offset) return null;
        asset = widget.tracks[(i + offset) % widget.tracks.length].artworkAsset;
      }
      return asset == null ? null : Cover.resolveImage(context, asset, size);
    }

    final first = resolve(1, 56);
    if (_upNext != first) {
      _upNext = first;
      if (first != null) precacheImage(first, context, onError: (_, _) {});
    }
    final second = resolve(2, 50);
    if (_upNextPeek != second) {
      _upNextPeek = second;
      if (second != null) precacheImage(second, context, onError: (_, _) {});
    }
  }

  void _syncClock() => _clock.update(
    progress: widget.progress,
    active: _clockActive,
    reduced: MediaQuery.disableAnimationsOf(context),
    trackId: widget.current?.id,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prepareNextCover();
    _syncClock();
    _controller.syncReducedMotion();
  }

  @override
  void didUpdateWidget(PlayerSheet old) {
    super.didUpdateWidget(old);
    if (old.progress != widget.progress) {
      old.progress.removeListener(_syncTimeline);
      widget.progress.addListener(_syncTimeline);
      _syncTimeline();
    }
    if (old.actionsController != widget.actionsController) {
      old.actionsController?.removeListener(_onActionsChanged);
      widget.actionsController?.addListener(_onActionsChanged);
    }
    if (old.current?.id != widget.current?.id) {
      widget.actionsController?.setTrack(widget.current?.id);
    }
    if (widget.seekEpoch != old.seekEpoch) _clock.cancelPendingSeek();
    _prepareNextCover();
    if (old.current == null && widget.current != null) _controller.playEntrance();
    if (old.current != null && widget.current == null) _controller.handleTrackCleared();
    if (_controller.lyrics &&
        widget.current != null &&
        widget.onRequestLyrics != null &&
        (old.current?.id != widget.current?.id ||
            (old.inputEpoch != widget.inputEpoch &&
                widget.lyrics == null &&
                !widget.lyricsLoading))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controller.lyrics && widget.current != null) {
          widget.onRequestLyrics?.call();
        }
      });
    }
    _syncClock();
  }

  static final _noBlur = ImageFilter.blur(sigmaX: 0, sigmaY: 0, tileMode: TileMode.clamp);

  @override
  Widget build(BuildContext context) {
    final track = widget.current;
    final media = MediaQueryData(
      size: MediaQuery.sizeOf(context),
      padding: MediaQuery.paddingOf(context),
      textScaler: MediaQuery.textScalerOf(context),
      disableAnimations: MediaQuery.disableAnimationsOf(context),
    );
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;
    final text = theme.textTheme;
    final bar = SheetMetrics.barHeight(media);

    final host = CompactShell(
      key: _homeKey,
      // Both PopScopes are notified for the same Back. Keep the shell gated
      // for that dispatch even if reduced motion closes the sheet immediately.
      onPlayerBack: () => track != null && (_sheetOwnsBack || _controller.isOpen),
      tracks: widget.tracks,
      playbackIdentity: _selection,
      current: track,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
      message: track == null ? widget.message : null,
      miniPlayer: track == null ? null : SizedBox(height: bar + 9),
    );
    if (track == null) {
      // A held shell tap may span the arrival and opening of the first track.
      return Listener(
        onPointerDown: _controller.onPointerDown,
        onPointerCancel: _controller.endBodyPull,
        onPointerUp: _controller.endBodyPull,
        child: host,
      );
    }

    final s = Strings.of(context);
    final dark = theme.brightness == Brightness.dark;
    final reduced = media.disableAnimations;
    final surface = dark ? colors.surfaceContainerHigh : colors.surface;
    final chrome = shellChromeColors(colors);
    // The sheet header floats over the artwork top and the opaque top scrim:
    // keep its capsules near-opaque so no underlying UI bleeds through them.
    // (The compact shell keeps the shared translucent capsuleOverHero token
    // for its scroll-driven solidify-over-artwork effect.)
    final headerCapsule = chrome.capsuleOverHero.withValues(alpha: .92);
    final rows = widget.tracks;
    final index = _currentIndex;
    final realQueue = _usesRealQueue;
    final resolvedQueue = realQueue ? _resolveRealQueue() : null;
    final upcoming = resolvedQueue?.upcoming ?? const <QueueEntry>[];
    final remaining = realQueue ? upcoming.length : (index < 0 ? 0 : rows.length - 1);
    Track rel(int offset) => rows[(index + offset) % rows.length];
    Track upcomingTrack(int i) => realQueue ? upcoming[i].track : rel(i + 1);
    final effectiveShuffle = realQueue ? (widget.shuffle ?? false) : _shuffle;
    final effectiveRepeat = realQueue ? (widget.repeatMode ?? PlaybackRepeatMode.off) : _repeat;

    final m = SheetMetrics.compute(
      media: media,
      text: text,
      showDetails: widget.showDetails,
      remaining: remaining,
      firstRowHeight: widget.showDetails && remaining > 1
          ? math.max(
              72,
              16 +
                  measureText(context, upcomingTrack(0).title, text.titleLarge!).height +
                  measureText(context, upcomingTrack(0).artist, text.bodyMedium!).height,
            )
          : 72,
    );
    final lyricsAvailable = m.showDetails && m.canShowLyrics;
    _controller.updateMetrics(
      hasTrack: true,
      distance: m.distance,
      range: m.range,
      maxDetent: m.maxDetent,
      canShowLyrics: lyricsAvailable,
      hasQueue: remaining > 0,
    );

    final onToggle = _controller.admit(widget.onToggle);
    final onLike = _controller.admit(widget.onLike);
    final onCollapse = _controller.admit(_controller.handleBack);
    final onOpenSheet = _controller.admit(() => _controller.settle(1));
    final onLyricsTap = !lyricsAvailable
        ? null
        : _controller.admit(() {
            if (_controller.lyricsDocked) {
              _controller.settle(1);
            } else {
              widget.onRequestLyrics?.call();
              _controller.openDetail(true);
            }
          });

    Widget trackChange(Widget child) => AnimatedSwitcher(
      duration: reduced ? Duration.zero : Durations.medium2,
      layoutBuilder: (cur, prev) => Stack(
        alignment: Alignment.center,
        children: [
          for (final c in prev) ExcludeSemantics(key: c.key, excluding: true, child: c),
          if (cur != null) ExcludeSemantics(key: cur.key, excluding: false, child: cur),
        ],
      ),
      child: KeyedSubtree(key: ValueKey((track.id, widget.loadId)), child: child),
    );

    Widget headerToggle(String tip, Set<String> set, IconData on, IconData off) {
      final active = set.contains(track.id);
      return ExpressiveIconButton(
        tooltip: tip,
        itemScope: track.id,
        actionIdentity: (_selection, active),
        selected: active,
        onPressed: _controller.admit(
          () => setState(() => set.remove(track.id) ? null : set.add(track.id)),
        ),
        background: active ? chrome.capsuleInk.withValues(alpha: .22) : Colors.transparent,
        foreground: chrome.capsuleInk,
        iconSize: 22,
        restingRadius: AppRadius.pillCompact,
        selectedRadius: 15,
        pressedRadius: 11,
        icon: Icon(off),
        selectedIcon: Icon(on),
      );
    }

    Widget actionHeaderToggle({
      required String tip,
      required bool selected,
      required IconData on,
      required IconData off,
      required VoidCallback? onPressed,
    }) {
      return ExpressiveIconButton(
        tooltip: tip,
        itemScope: track.id,
        actionIdentity: (_selection, tip, selected),
        selected: selected,
        onPressed: onPressed == null ? null : _controller.admit(onPressed),
        background: selected ? chrome.capsuleInk.withValues(alpha: .22) : Colors.transparent,
        foreground: chrome.capsuleInk,
        iconSize: 22,
        restingRadius: AppRadius.pillCompact,
        selectedRadius: 15,
        pressedRadius: 11,
        icon: Icon(off),
        selectedIcon: Icon(on),
      );
    }

    final actionsController = widget.actionsController;
    final downloadState = actionsController?.downloadState ?? PlayerDownloadState.none;
    final downloadBusy = actionsController?.busyDownload ?? false;

    void onAddToPlaylist() {
      final controller = actionsController;
      if (controller == null) return;
      showPlayerPlaylistPicker(
        context: context,
        controller: controller,
        trackTitle: track.title,
        onAdded: (name) {
          final messenger = ScaffoldMessenger.maybeOf(context);
          if (messenger != null) {
            final s = Strings.of(context);
            messenger.showSnackBar(SnackBar(content: Text(s.playerAddedToPlaylist(name))));
          }
        },
      );
    }

    void onDownloadToggle() {
      final controller = actionsController;
      if (controller == null) return;
      final state = controller.downloadState;
      if (state.phase == PlayerDownloadPhase.completed) {
        showRemoveOfflineCopyDialog(
          context: context,
          trackTitle: track.title,
          reclaimableBytes: state.reclaimableBytes,
        ).then((confirmed) {
          if (confirmed) controller.confirmRemoveOfflineCopy();
        });
      } else {
        controller.toggleDownload();
      }
    }

    final headerToggles = m.showDetails && (actionsController != null || !kReleaseMode)
        ? DecoratedBox(
            decoration: ShapeDecoration(
              color: headerCapsule,
              shape: g2Border(BorderRadius.circular(AppRadius.capsule)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (actionsController != null) ...[
                    actionHeaderToggle(
                      tip: s.addToPlaylist,
                      selected: false,
                      on: Icons.playlist_add_check_rounded,
                      off: Icons.playlist_add_rounded,
                      onPressed: onAddToPlaylist,
                    ),
                    actionHeaderToggle(
                      tip: switch (downloadState.phase) {
                        PlayerDownloadPhase.none || PlayerDownloadPhase.failed => s.download,
                        PlayerDownloadPhase.queued ||
                        PlayerDownloadPhase.downloading => s.playerCancelDownload,
                        PlayerDownloadPhase.completed => s.playerRemoveOfflineCopy,
                      },
                      selected: downloadState.phase == PlayerDownloadPhase.completed,
                      on: Icons.download_done_rounded,
                      off: switch (downloadState.phase) {
                        PlayerDownloadPhase.none ||
                        PlayerDownloadPhase.failed => Icons.download_rounded,
                        PlayerDownloadPhase.queued ||
                        PlayerDownloadPhase.downloading => Icons.downloading_rounded,
                        PlayerDownloadPhase.completed => Icons.download_done_rounded,
                      },
                      onPressed: downloadBusy ? null : onDownloadToggle,
                    ),
                  ] else ...[
                    headerToggle(
                      s.addToPlaylist,
                      _listed,
                      Icons.playlist_add_check_rounded,
                      Icons.playlist_add_rounded,
                    ),
                    headerToggle(
                      s.download,
                      _saved,
                      Icons.download_done_rounded,
                      Icons.download_rounded,
                    ),
                  ],
                ],
              ),
            ),
          )
        : null;

    // Keep artwork uncached by a resizing RepaintBoundary so sheet motion avoids
    // per-frame offscreen texture reallocations and composited RSuperellipse switches.
    final coverFallback = ColoredBox(color: colors.outline);
    final coverImage = track.artworkAsset == null
        ? null
        : Cover.resolveImage(context, track.artworkAsset!, m.width, height: m.height);
    final coverChild = trackChange(
      SizedBox.expand(
        child: coverImage == null
            ? coverFallback
            : Image(
                image: coverImage,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
                gaplessPlayback: true,
                excludeFromSemantics: true,
                errorBuilder: (context, error, stackTrace) => coverFallback,
              ),
      ),
    );
    final unblurredCover = ImageFiltered(enabled: false, imageFilter: _noBlur, child: coverChild);
    final motionTitleSize = (m.compactStack ? 22.0 : 42.0) * m.factor / m.large;
    final motionArtistSize = (m.compactStack ? 13.0 : 18.0) * m.factor / m.large;
    final motionTitleBase = text.titleMedium!.copyWith(
      fontSize: motionTitleSize,
      letterSpacing: m.compactStack ? -.6 : -1.7,
      fontWeight: FontWeight.w700,
    );
    final motionArtistBase = text.bodyMedium!.copyWith(fontSize: motionArtistSize);
    final motionMetadata = _MotionMetadataTexts(
      baseTitleSize: motionTitleSize,
      baseArtistSize: motionArtistSize,
      lightTitle: ellipsizedText(
        track.title,
        motionTitleBase.copyWith(color: Colors.white),
        maxLines: 2,
      ),
      lightArtist: ellipsizedText(
        track.artist,
        motionArtistBase.copyWith(color: Colors.white.withValues(alpha: .92)),
      ),
      darkTitle: ellipsizedText(
        track.title,
        motionTitleBase.copyWith(color: colors.primary),
        maxLines: 2,
      ),
      darkArtist: ellipsizedText(
        track.artist,
        motionArtistBase.copyWith(color: colors.onSurfaceVariant),
      ),
    );
    final headerCollapse = DecoratedBox(
      decoration: ShapeDecoration(
        color: headerCapsule,
        shape: g2Border(BorderRadius.circular(AppRadius.capsule)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: ExpressiveIconButton(
          tooltip: s.collapse,
          onPressed: onCollapse,
          background: Colors.transparent,
          foreground: chrome.capsuleInk,
          iconSize: 22,
          restingRadius: AppRadius.pillCompact,
          pressedRadius: AppRadius.pressed,
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
        ),
      ),
    );
    final queueEntries = widget.queue?.entries ?? const <QueueEntry>[];
    final queueCurrentIndex = resolvedQueue?.currentIndex ?? -1;
    // Matches Rust coordinator semantics: Previous restarts track 0 at 0:00 (or wraps on repeat-all);
    // Next advances when another slot follows or wraps on repeat-all even for a 1-track queue.
    final canPrevious = realQueue
        ? queueCurrentIndex >= 0 && queueEntries.isNotEmpty
        : remaining > 0;
    final canNext = realQueue
        ? queueCurrentIndex >= 0 &&
              (queueCurrentIndex + 1 < queueEntries.length ||
                  (effectiveRepeat == PlaybackRepeatMode.all && queueEntries.isNotEmpty))
        : remaining > 0;
    final transportChild = _controller.wrapSheetGesture(
      owner: .transport,
      child: TransportGroup(
        previousIdentity: !canPrevious
            ? null
            : (realQueue ? (_selection, 'previous') : (_selection, rel(-1).id)),
        nextIdentity: !canNext
            ? null
            : (realQueue ? (_selection, 'next') : (_selection, rel(1).id)),
        previous: !canPrevious
            ? null
            : _controller.admit(realQueue ? widget.onPrevious : widget.play(rel(-1))),
        next: !canNext ? null : _controller.admit(realQueue ? widget.onNext : widget.play(rel(1))),
        previousLabel: s.previous,
        nextLabel: s.next,
      ),
    );
    final openSheetDrag = _controller.wrapSheetGesture(owner: .sheet, tapToOpen: false);
    final topDismissTap = GestureDetector(
      excludeFromSemantics: true,
      behavior: HitTestBehavior.opaque,
      onTap: onCollapse,
    );
    final overlayRegion = IgnorePointer(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        ),
        child: const SizedBox.expand(),
      ),
    );
    Widget queueRow(int i, bool rowsReady, bool expanded) {
      if (realQueue) {
        final entry = upcoming[i];
        final absIndex = queueCurrentIndex + 1 + i;
        return buildQueueRow(
          interactive: rowsReady,
          expanded: expanded,
          entryKey: entry.entryId,
          track: entry.track,
          index: i,
          count: remaining,
          controller: _controller,
          selection: _selection,
          play: (_) => widget.jumpToEntry?.call(entry),
          favorite: (_) => widget.favoriteQueueEntry?.call(entry),
          onMoveUp: i > 0 ? widget.moveEntry?.call(entry, absIndex - 1) : null,
          onMoveDown: i + 1 < remaining ? widget.moveEntry?.call(entry, absIndex + 1) : null,
          onRemove: widget.removeEntry?.call(entry),
          theme: theme,
          strings: s,
        );
      }
      return buildQueueRow(
        interactive: rowsReady,
        track: rel(i + 1),
        index: i,
        count: remaining,
        controller: _controller,
        selection: _selection,
        play: widget.play,
        favorite: widget.favorite,
        theme: theme,
        strings: s,
      );
    }

    final nextPreview = m.peek
        ? ExcludeSemantics(
            child: ExcludeFocus(
              child: IgnorePointer(
                child: buildQueueRowContent(
                  track: upcomingTrack(1),
                  index: 1,
                  count: remaining,
                  theme: theme,
                  strings: s,
                  interactive: false,
                  favoriteEnabled: realQueue
                      ? widget.favoriteQueueEntry?.call(upcoming[1]) != null
                      : widget.favorite(rel(2)) != null,
                ),
              ),
            ),
          )
        : null;
    final queueList = queueListBuilder(
      m: m,
      controller: _controller,
      strings: s,
      surface: colors.surface,
      remaining: remaining,
      nextPreview: nextPreview,
      queueRow: queueRow,
    );
    final repeatTooltip = switch (effectiveRepeat) {
      PlaybackRepeatMode.off => s.repeatMode,
      PlaybackRepeatMode.all => s.repeatAll,
      PlaybackRepeatMode.one => s.repeatOne,
    };
    final modeActions = m.showDetails
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExpressiveIconButton(
                tooltip: s.shuffle,
                selected: effectiveShuffle,
                onPressed: _controller.admit(
                  realQueue ? widget.onToggleShuffle : () => setState(() => _shuffle = !_shuffle),
                ),
                background: effectiveShuffle ? colors.primary : surface,
                foreground: effectiveShuffle ? colors.onPrimary : colors.primary,
                restingRadius: 24,
                selectedRadius: 14,
                pressedRadius: 11,
                icon: const Icon(Icons.shuffle_rounded),
              ),
              const SizedBox(width: 6),
              ExpressiveIconButton(
                tooltip: repeatTooltip,
                selected: effectiveRepeat != PlaybackRepeatMode.off,
                popKey: effectiveRepeat,
                onPressed: _controller.admit(
                  realQueue
                      ? widget.onCycleRepeat
                      : () => setState(() => _repeat = _nextPlaybackRepeatMode(_repeat)),
                ),
                background: effectiveRepeat != PlaybackRepeatMode.off ? colors.primary : surface,
                foreground: effectiveRepeat != PlaybackRepeatMode.off
                    ? colors.onPrimary
                    : colors.primary,
                restingRadius: 24,
                selectedRadius: 14,
                pressedRadius: 11,
                icon: Icon(
                  effectiveRepeat == PlaybackRepeatMode.one
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded,
                ),
              ),
            ],
          )
        : null;
    Widget lyricsLabelChild(bool open) => Semantics(
      label: open ? s.closeLyrics : s.lyrics,
      excludeSemantics: true,
      child: Tooltip(
        message: open ? s.closeLyrics : (m.short ? s.lyrics : ''),
        child: SizedBox.expand(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(open ? Icons.lyrics_rounded : Icons.lyrics_outlined),
              if (!m.short) ...[const SizedBox(width: 8), Text(s.lyrics)],
            ],
          ),
        ),
      ),
    );
    final lyricsClosedChild = m.showDetails ? lyricsLabelChild(false) : null;
    final lyricsOpenChild = m.showDetails ? lyricsLabelChild(true) : null;

    // Share one SheetFrame evaluation per animation frame across outer and inner builders.
    Object? cachedFrameKey;
    SheetFrame? cachedFrame;
    SheetFrame? cachedArtRadiusFrame;
    BorderRadius? cachedArtRadius;
    SheetFrame currentFrame() {
      final motion = math.min(_controller.motion.value, _controller.maxDetent.toDouble());
      final entrance = _controller.entrance.value;
      final lyricsBlend = lyricsAvailable ? _controller.lyricsBlend : 0.0;
      final dragging = _controller.dragging;
      final target = _controller.target;
      final key = (motion, entrance, lyricsBlend, dragging, target);
      if (cachedFrameKey == key && cachedFrame != null) return cachedFrame!;
      cachedFrameKey = key;
      return cachedFrame = SheetFrame.evaluate(
        m,
        motion: motion,
        entrance: entrance,
        lyricsBlend: lyricsBlend,
        dragging: dragging,
        target: target,
      );
    }

    BorderRadius artRadiusFor(SheetFrame f) {
      if (identical(cachedArtRadiusFrame, f) && cachedArtRadius != null) {
        return cachedArtRadius!;
      }
      cachedArtRadiusFrame = f;
      return cachedArtRadius = f.frame
          .subtract(BorderRadius.circular(6 * (1 - f.spread)))
          .resolve(TextDirection.ltr);
    }

    // Per-build memoized slots avoid rebuilding unchanged controls across 120 Hz frames.
    Object? cachedBackdropKey;
    Widget? cachedBackdrop;
    Widget backdropChild(Widget home, {required bool isOpen, required bool tickerEnabled}) {
      final key = (isOpen, tickerEnabled);
      if (cachedBackdropKey == key && cachedBackdrop != null) return cachedBackdrop!;
      cachedBackdropKey = key;
      return cachedBackdrop = ExcludeSemantics(
        excluding: isOpen,
        child: IgnorePointer(
          ignoring: isOpen,
          child: TickerMode(
            enabled: tickerEnabled,
            child: ExcludeFocus(
              excluding: isOpen,
              child: RepaintBoundary(child: home),
            ),
          ),
        ),
      );
    }

    double? cachedClosedDragX;
    Widget? cachedClosedDrag;
    Widget closedSheetDrag(double favoriteX) {
      if (cachedClosedDragX == favoriteX && cachedClosedDrag != null) return cachedClosedDrag!;
      cachedClosedDragX = favoriteX;
      return cachedClosedDrag = _controller.wrapSheetGesture(
        owner: .sheet,
        tapToOpen: true,
        child: Padding(
          padding: EdgeInsets.only(left: m.start + 14, right: m.width - favoriteX + 24),
          child: TextButton(
            focusNode: _controller.openFocus,
            style: _quietTapStyle,
            onPressed: onOpenSheet,
            child: Semantics(label: s.openPlayer),
          ),
        ),
      );
    }

    // Decouple the favorite button's background alpha from the button subtree.
    // The ExpressiveIconButton is built once per interaction generation with a
    // transparent background; a FrameOpacity-driven FadeTransition paints the
    // G2 squircle backdrop behind it, and an outer PressSpring morphs the
    // backdrop radius in sync with the button's internal press spring.
    final favoriteBgOpacity = FrameOpacity(0);
    Object? cachedFavoriteKey;
    Widget? cachedFavorite;
    Widget favoriteChild(double bgAlpha) {
      final key = _controller.interactionGeneration;
      if (cachedFavoriteKey == key && cachedFavorite != null) {
        favoriteBgOpacity.value = bgAlpha;
        return cachedFavorite!;
      }
      cachedFavoriteKey = key;
      favoriteBgOpacity.value = bgAlpha;
      const size = 48.0;
      const pressedRadius = 11.0;
      const maxRadius = size / 2;
      final button = ExpressiveIconButton(
        tooltip: track.liked ? s.removeFavorite : s.addFavorite,
        selected: track.liked,
        itemScope: track.id,
        actionIdentity: (_selection, track.liked, _controller.interactionGeneration),
        onPressed: onLike,
        background: Colors.transparent,
        foreground: colors.primary,
        icon: const Icon(Icons.favorite_border_rounded),
        selectedIcon: const Icon(Icons.favorite_rounded),
      );
      return cachedFavorite = _controller.wrapSheetGesture(
        owner: .favorite,
        child: TweenAnimationBuilder<double>(
          key: ValueKey(track.id),
          tween: Tween(end: track.liked ? 15.0 : 24.0),
          duration: reduced ? Duration.zero : AppMotion.short,
          curve: AppMotion.shapeCurve,
          child: button,
          builder: (context, rest, child) => PressSpring(
            weights: [onLike == null ? 0 : 1],
            identities: [(track.id, _selection, track.liked, _controller.interactionGeneration)],
            childBuilder: (_, _) => child!,
            builder: (_, press, scope, buttonChild) {
              final lo = math.min(rest, pressedRadius);
              final hi = math.max(rest, pressedRadius);
              final pad = (hi - lo) * .15;
              final raw = rest + (pressedRadius - rest) * press;
              final radius = raw
                  .clamp(math.max(0.0, lo - pad), math.min(maxRadius, hi + pad))
                  .toDouble();
              return Stack(
                alignment: Alignment.center,
                children: [
                  FadeTransition(
                    opacity: favoriteBgOpacity,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: colors.surface,
                        shape: g2Border(BorderRadius.circular(radius)),
                      ),
                      child: const SizedBox.square(dimension: size),
                    ),
                  ),
                  scope.trackPointer(0, enabled: onLike != null, child: buttonChild!),
                ],
              );
            },
          ),
        ),
      );
    }

    // Split opacity from interactive gating so 120 Hz fades do not rebuild
    // ExcludeSemantics, ExcludeFocus/Focus, or IgnorePointer/AbsorbPointer.
    // A single FrameOpacity drives the FadeTransition's RenderAnimatedOpacity
    // directly; the FadeTransition widget is built once per inner change and
    // returned as the same cached instance on every frame.
    Widget Function(double opacity, bool interactive) memoizedGate(
      Widget child, {
      bool absorb = false,
    }) {
      bool? lastInteractive;
      Widget? cachedInner;
      final proxy = FrameOpacity(0);
      Widget? cachedOuter;
      Widget? cachedOuterInner;
      return (double opacity, bool interactive) {
        final Widget inner;
        if (lastInteractive == interactive && cachedInner != null) {
          inner = cachedInner!;
        } else {
          lastInteractive = interactive;
          inner = cachedInner = ExcludeSemantics(
            excluding: !interactive,
            child: ExcludeFocus(
              excluding: !interactive,
              child: absorb
                  ? AbsorbPointer(absorbing: !interactive, child: child)
                  : IgnorePointer(ignoring: !interactive, child: child),
            ),
          );
        }
        if (cachedOuter == null || !identical(cachedOuterInner, inner)) {
          cachedOuterInner = inner;
          cachedOuter = FadeTransition(opacity: proxy, child: inner);
        }
        proxy.value = opacity;
        return cachedOuter!;
      };
    }

    final gatedHeaderCollapse = memoizedGate(headerCollapse);
    final gatedHeaderToggles = headerToggles == null ? null : memoizedGate(headerToggles);
    final gatedTransport = memoizedGate(transportChild);
    final gatedModeActions = modeActions == null ? null : memoizedGate(modeActions);

    final metadataChild = trackChange(
      AnimatedBuilder(
        animation: _controller.animation,
        builder: (_, _) {
          final f = currentFrame();
          final isMoving =
              (f.p > 0 && f.p < 1) || (f.q > 0 && f.q < 1) || (f.words > 0 && f.words < 1);
          return _SheetMetadata(
            m: m,
            f: f,
            moving: isMoving,
            track: track,
            text: text,
            colors: colors,
            motionTexts: motionMetadata,
          );
        },
      ),
    );

    final handleOpacity = FrameOpacity(0);
    Widget? cachedHandle;
    Widget sheetHandle(double alpha) {
      cachedHandle ??= IgnorePointer(
        child: FadeTransition(
          opacity: handleOpacity,
          child: Container(
            key: const ValueKey('sheet-handle'),
            width: 36,
            height: 4,
            decoration: ShapeDecoration(
              color: Colors.white,
              shape: g2Border(BorderRadius.circular(2)),
            ),
          ),
        ),
      );
      handleOpacity.value = alpha;
      return cachedHandle!;
    }

    Object? cachedPlayKey;
    Widget? cachedPlay;
    final playbackControlChild = Focus(
      focusNode: _controller.sheetFocus,
      skipTraversal: true,
      includeSemantics: false,
      child: _controller.wrapSheetGesture(
        owner: .play,
        child: AnimatedBuilder(
          animation: _controller.animation,
          builder: (_, _) {
            final f = currentFrame();
            final isMoving =
                (f.p > 0 && f.p < 1) || (f.q > 0 && f.q < 1) || (f.words > 0 && f.words < 1);
            final key = (f.playSize, f.transfer, isMoving, _controller.interactionGeneration);
            if (cachedPlayKey == key && cachedPlay != null) return cachedPlay!;
            cachedPlayKey = key;
            return cachedPlay = PlayButton(
              clock: _clock,
              identity: (_selection, _controller.interactionGeneration),
              diameter: f.playSize,
              transfer: f.transfer,
              moving: isMoving,
              playing: widget.playing,
              progress: widget.progress,
              onPressed: onToggle,
            );
          },
        ),
      ),
    );

    Widget? cachedTimeline;
    final timelineGestureChild = _controller.wrapSheetGesture(
      owner: .timeline,
      child: AnimatedBuilder(
        animation: _controller.animation,
        builder: (_, _) {
          final f = currentFrame();
          if (f.transfer <= 0 || f.queueLift >= .3) return const SizedBox.shrink();
          final transfer = f.transfer * (1 - f.queueLift / .3);
          final labels = f.controls * (1 - f.queueLift / .3);
          final origin = transfer < 1.0
              ? f.playX - (m.width + f.controlLeft - 14 - m.trailing) / 2
              : 0.0;
          _timelineMotion.value = (transfer: transfer, labels: labels, origin: origin);
          if (cachedTimeline != null) return cachedTimeline!;
          return cachedTimeline = ValueListenableBuilder<(int?, int, bool)?>(
            valueListenable: _timeline,
            builder: (_, _, _) => PlaybackTimeline(
              seekEpoch: widget.seekEpoch,
              key: ValueKey(track.id),
              sample: widget.progress.value,
              progress: widget.progress,
              clock: _clock,
              onSeek: widget.onSeek == null ? null : _seek,
              transfer: transfer,
              labels: labels,
              origin: origin,
              motion: _timelineMotion,
            ),
          );
        },
      ),
    );

    bool? cachedTimelineEnabled;
    Widget? cachedTimelineIgnore;
    Widget timelineChild(bool enabled) {
      if (cachedTimelineEnabled == enabled && cachedTimelineIgnore != null) {
        return cachedTimelineIgnore!;
      }
      cachedTimelineEnabled = enabled;
      return cachedTimelineIgnore = IgnorePointer(ignoring: !enabled, child: timelineGestureChild);
    }

    Object? cachedLyricsBtnKey;
    Widget? cachedLyricsBtn;
    Object? cachedLyricsInnerKey;
    Widget? cachedLyricsInner;
    final lyricsGateProxy = FrameOpacity(0);
    Widget? cachedLyricsGate;
    Widget? cachedLyricsGateInner;
    Widget gatedLyricsToggle({
      required bool open,
      required double flight,
      required double opacity,
      required bool interactive,
    }) {
      final btnKey = (open, flight);
      final Widget button;
      if (cachedLyricsBtnKey == btnKey && cachedLyricsBtn != null) {
        button = cachedLyricsBtn!;
      } else {
        cachedLyricsBtnKey = btnKey;
        button = cachedLyricsBtn = Transform.scale(
          scale: reduced ? 1.0 : 1.0 - .04 * math.sin(math.pi * flight),
          child: ExpressivePillButton(
            onPressed: onLyricsTap,
            size: Size(m.short ? 48 : 120, 48),
            // Swap both roles with the icon so the two never blend to grey.
            background: open ? colors.surface.withValues(alpha: .94) : colors.primary,
            foreground: open ? colors.primary : colors.onPrimary,
            restingRadius: lerpDouble(24, 16, flight)!,
            pressedRadius: 12,
            child: open ? lyricsOpenChild! : lyricsClosedChild!,
          ),
        );
      }
      final innerKey = (interactive, button);
      final Widget inner;
      if (cachedLyricsInnerKey == innerKey && cachedLyricsInner != null) {
        inner = cachedLyricsInner!;
      } else {
        cachedLyricsInnerKey = innerKey;
        inner = cachedLyricsInner = ExcludeSemantics(
          excluding: !interactive,
          child: ExcludeFocus(
            excluding: !interactive,
            child: AbsorbPointer(absorbing: !interactive, child: button),
          ),
        );
      }
      if (cachedLyricsGate == null || !identical(cachedLyricsGateInner, inner)) {
        cachedLyricsGateInner = inner;
        cachedLyricsGate = FadeTransition(opacity: lyricsGateProxy, child: inner);
      }
      lyricsGateProxy.value = opacity;
      return cachedLyricsGate!;
    }

    return Material(
      color: canvas,
      child: AnimatedBuilder(
        animation: _controller.animation,
        child: host,
        builder: (_, home) {
          final f = currentFrame();
          final artRadius = artRadiusFor(f);

          _controller.syncInteractionFrame();
          _sheetOwnsBack = _controller.isOpen;
          return PopScope(
            canPop: !_sheetOwnsBack,
            onPopInvokedWithResult: (popped, _) {
              if (!popped && _controller.isOpen) _controller.handleBack();
            },
            child: AbsorbPointer(
              absorbing: _controller.dragging,
              child: Listener(
                onPointerDown: _controller.onPointerDown,
                onPointerMove: _controller.onBodyPointerMove,
                onPointerCancel: _controller.endBodyPull,
                onPointerUp: _controller.endBodyPull,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ..._backdropLayers(
                      m,
                      f,
                      canvas,
                      backdropChild(home!, isOpen: _controller.isOpen, tickerEnabled: f.p < .95),
                    ),
                    ..._surfaceLayers(
                      f,
                      artRadius: artRadius,
                      colors: colors,
                      coverChild: coverChild,
                      unblurredCover: unblurredCover,
                      metadataChild: metadataChild,
                    ),
                    ..._dragLayers(
                      m,
                      f,
                      openSheetDrag: openSheetDrag,
                      closedSheetDrag: closedSheetDrag,
                      favoriteChild: favoriteChild,
                      topDismissTap: topDismissTap,
                    ),
                    ..._headerAndLyricsLayers(
                      m,
                      f,
                      s,
                      text,
                      reduced: reduced,
                      gatedHeaderCollapse: gatedHeaderCollapse,
                      gatedHeaderToggles: gatedHeaderToggles,
                      sheetHandle: sheetHandle,
                    ),
                    ..._controlLayers(
                      m,
                      f,
                      gatedTransport: gatedTransport,
                      playbackControlChild: playbackControlChild,
                      timelineChild: timelineChild,
                    ),
                    ..._detailAndChromeLayers(
                      m,
                      f,
                      s,
                      text,
                      colors,
                      canvas,
                      remaining: remaining,
                      queueList: queueList,
                      overlayRegion: overlayRegion,
                      gatedModeActions: gatedModeActions,
                      gatedLyricsToggle: gatedLyricsToggle,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  List<Widget> _backdropLayers(SheetMetrics m, SheetFrame f, Color canvas, Widget backdropHost) {
    final backdropH = f.backdropHeight.clamp(0.0, m.height);
    return [
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: backdropH,
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.topCenter,
            minHeight: m.height,
            maxHeight: m.height,
            child: backdropHost,
          ),
        ),
      ),
      if (f.p > 0) ...[
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: backdropH,
          child: IgnorePointer(
            // Ramp to fully opaque so the host screen never bleeds through the
            // top region once the sheet settles expanded (p == 1).
            child: ColoredBox(color: Colors.black.withValues(alpha: f.phase(0, .88))),
          ),
        ),
        Positioned(
          top: m.split ? f.top : f.bottom - 36,
          bottom: 0,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: ColoredBox(color: canvas.withValues(alpha: f.phase(.01, .16))),
          ),
        ),
      ],
    ];
  }

  List<Widget> _surfaceLayers(
    SheetFrame f, {
    required BorderRadius artRadius,
    required ColorScheme colors,
    required Widget coverChild,
    required Widget unblurredCover,
    required Widget metadataChild,
  }) {
    final edgeFade = f.phase(0, .05);
    return [
      if (f.p < .27)
        Positioned(
          key: const ValueKey('sheet-surface'),
          left: f.left,
          top: f.top,
          width: f.right - f.left,
          height: f.bottom - f.top,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: g2Border(f.frame, side: playerEdge(colors, 1 - f.spread)),
              color: colors.surfaceContainer.withValues(alpha: 1 - f.phase(.24, .27)),
            ),
          ),
        ),
      Positioned.fromRect(
        key: const ValueKey('sheet-artwork'),
        rect: f.art,
        child: ClipRSuperellipse(
          borderRadius: artRadius,
          child: Stack(
            fit: StackFit.expand,
            children: [
              f.words > .02
                  ? ImageFiltered(
                      enabled: true,
                      imageFilter: ImageFilter.blur(
                        sigmaX: 12 * f.words,
                        sigmaY: 12 * f.words,
                        tileMode: TileMode.clamp,
                      ),
                      child: coverChild,
                    )
                  : unblurredCover,
              if (f.p > 0)
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: .56 * f.phase(.46, 1) + f.words * .18),
                        Colors.black.withValues(
                          alpha:
                              .59 * f.phase(0, .045) * (1 - f.phase(.26, .65)) +
                              .57 * f.q +
                              f.words * .17,
                        ),
                        // Stops .74 and 1.0 sit behind the settled title/artist
                        // block: keep them strong (.74-.80) so white metadata
                        // keeps WCAG contrast even on bright artwork.
                        Colors.black.withValues(
                          alpha: (.74 + .06 * f.q + .03 * f.words) * edgeFade,
                        ),
                        Colors.black.withValues(alpha: .80 * edgeFade),
                      ],
                      stops: [0, f.mix(.26, .48, f.phase(.25, .85)), .74, 1],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      Positioned(
        key: const ValueKey('sheet-metadata'),
        left: f.titleX,
        top: f.titleY - 92,
        width: f.titleWidth,
        height: 184,
        child: metadataChild,
      ),
    ];
  }

  List<Widget> _dragLayers(
    SheetMetrics m,
    SheetFrame f, {
    required Widget openSheetDrag,
    required Widget Function(double favoriteX) closedSheetDrag,
    required Widget Function(double bgAlpha) favoriteChild,
    required Widget topDismissTap,
  }) => [
    Positioned(
      key: const ValueKey('sheet-drag'),
      left: 0,
      right: 0,
      top: f.top,
      height: f.p == 0 ? m.bar : m.height - f.top,
      child: f.p == 0 ? closedSheetDrag(f.favoriteX) : openSheetDrag,
    ),
    Positioned(
      key: const ValueKey('favorite-drag'),
      left: f.favoriteX - 24,
      top: f.titleY - 24,
      child: favoriteChild(f.phase(.07, .15)),
    ),
    if (f.p > 0) Positioned(left: 0, right: 0, top: 0, height: f.top, child: topDismissTap),
  ];

  List<Widget> _headerAndLyricsLayers(
    SheetMetrics m,
    SheetFrame f,
    Strings s,
    TextTheme text, {
    required bool reduced,
    required Widget Function(double opacity, bool interactive) gatedHeaderCollapse,
    required Widget Function(double opacity, bool interactive)? gatedHeaderToggles,
    required Widget Function(double alpha) sheetHandle,
  }) => [
    Positioned(
      key: const ValueKey('sheet-header'),
      left: m.start + 14,
      top: f.panelTop - 3,
      child: gatedHeaderCollapse(f.topActions, f.enabled),
    ),
    if (gatedHeaderToggles != null && f.words < .45)
      Positioned(
        key: const ValueKey('header-toggles'),
        right: m.artPadding + 14,
        top: f.panelTop - 3,
        child: gatedHeaderToggles(
          f.topActions *
              (1 - f.words / .42).clamp(0.0, 1.0) *
              (1 - f.compactQueueLift / .4).clamp(0.0, 1.0),
          f.enabled && f.words <= 0 && f.compactQueueLift <= 0,
        ),
      ),
    if (m.inset > 0 && f.topActions > 0 && f.q < 1)
      Positioned(
        top: f.top + 9,
        left: m.width / 2 - 18,
        child: sheetHandle(.92 * f.topActions * (1 - f.q)),
      ),
    if (m.showDetails && f.words > .05 && f.titleY >= f.panelTop + m.lyricsClearance)
      Positioned(
        key: const ValueKey('lyrics-layer'),
        top: f.panelTop + m.lyricsTopPadding,
        bottom: m.height - f.titleY + m.lyricsBottomPadding,
        left: m.start + 22,
        right: m.artPadding + 22,
        child: ExcludeSemantics(
          excluding: !(f.q == 1 && f.words == 1),
          child: ExcludeFocus(
            excluding: !(f.q == 1 && f.words == 1),
            child: _controller.wrapDetailBody(
              active: f.q == 1 && f.words == 1,
              child: SyncedLyricsView(
                key: ValueKey(widget.current!.id),
                lyrics: widget.lyrics,
                loading: widget.lyricsLoading,
                onRetry: widget.onRetryLyrics,
                seekEpoch: widget.seekEpoch,
                progress: widget.progress,
                clock: _clock,
                words: f.words,
                settled: f.q == 1 && f.words == 1,
                dragging: _controller.dragging,
                short: m.short,
                reduced: reduced,
                baseStyle: text.headlineSmall!,
                onSeek: widget.onSeek == null ? null : _seek,
              ),
            ),
          ),
        ),
      ),
  ];

  List<Widget> _controlLayers(
    SheetMetrics m,
    SheetFrame f, {
    required Widget Function(double opacity, bool interactive) gatedTransport,
    required Widget playbackControlChild,
    required Widget Function(bool enabled) timelineChild,
  }) => [
    Positioned(
      key: const ValueKey('transport-drag'),
      left: f.controlLeft,
      top: f.controlY - TransportGroup.height / 2,
      width: TransportGroup.width,
      height: TransportGroup.height,
      child: gatedTransport(
        f.controls * (1 - f.compactQueueLift / .4).clamp(0, 1),
        f.enabled && f.compactQueueLift <= 0,
      ),
    ),
    Positioned(
      key: const ValueKey('playback-control'),
      left: f.playX - f.playSize / 2,
      top: f.controlY - f.playSize / 2,
      child: playbackControlChild,
    ),
    // Keep the arena owner mounted until a drag reverses, ends or cancels.
    if ((f.transfer > 0 && f.queueLift < .3) || _controller.draggingTimeline)
      Positioned(
        key: const ValueKey('timeline-layer'),
        top: f.controlY + f.mix(34, m.sliderOffset, f.transfer),
        left: f.controlLeft,
        right: m.trailing + 14,
        child: timelineChild(f.enabled),
      ),
  ];

  List<Widget> _detailAndChromeLayers(
    SheetMetrics m,
    SheetFrame f,
    Strings s,
    TextTheme text,
    ColorScheme colors,
    Color canvas, {
    required int remaining,
    required Widget Function(SheetFrame) queueList,
    required Widget overlayRegion,
    required Widget Function(double opacity, bool interactive)? gatedModeActions,
    required Widget Function({
      required bool open,
      required double flight,
      required double opacity,
      required bool interactive,
    })
    gatedLyricsToggle,
  }) {
    final lyricsOpen = f.words >= .5;
    final lyrics = m.canShowLyrics && _controller.lyrics;
    final lyricsFlight = f.lyricsFlight;
    final lyricsOpacity =
        f.controls *
        (lyrics
            ? 1.0
            : m.hideQueueHeading
            ? (1 - f.queueLift / .45).clamp(0.0, 1.0)
            : (1 - f.q / .25).clamp(0.0, 1.0));
    final lyricsMoving = (f.q > 0 && f.q < 1) || (f.words > 0 && f.words < 1);

    return [
      if (m.showDetails &&
          remaining > 0 &&
          (f.p > .32 || _controller.draggingQueue) &&
          f.words < .35)
        Positioned(
          key: const ValueKey('queue-layer'),
          left: f.controlLeft,
          right: m.trailing + 14,
          top: f.headingTop,
          height: math.max(0, m.height - f.headingTop),
          child: QueuePane(
            m: m,
            f: f,
            controller: _controller,
            strings: s,
            text: text,
            canvas: canvas,
            remaining: remaining,
            queueList: queueList,
            onClearQueue: _usesRealQueue ? widget.onClearQueue : null,
          ),
        ),
      if (gatedModeActions != null)
        Positioned(
          key: const ValueKey('mode-actions'),
          right: m.trailing + 14,
          top: f.actionTop,
          child: gatedModeActions(
            f.controls * (1 - math.max(f.words, f.queueLift) / .45).clamp(0, 1),
            f.enabled && f.words <= 0 && f.queueLift <= 0,
          ),
        ),
      if (f.p > .9) overlayRegion,
      if (m.showDetails && f.controls > 0 && (lyrics || m.hideQueueHeading || f.q < .25))
        Positioned(
          key: const ValueKey('lyrics-toggle'),
          left: f.lyricsLeft,
          top: f.lyricsTop,
          child: gatedLyricsToggle(
            open: lyricsOpen,
            flight: lyricsFlight,
            opacity: lyricsOpacity,
            interactive: f.enabled && !lyricsMoving && (!m.hideQueueHeading || f.queueLift <= 0),
          ),
        ),
      if (widget.message != null)
        Positioned(
          top: f.mix(m.restingTop - 9, math.max(m.inset * (1 - f.q), m.safe) + 60),
          left: m.start + 16,
          right: m.trailing + 16,
          child: FractionalTranslation(
            translation: Offset(0, f.p - 1),
            child: AbsorbPointer(
              child: Semantics(
                liveRegion: true,
                child: Material(
                  color: colors.errorContainer,
                  shape: g2Border(BorderRadius.circular(16)),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      widget.message!,
                      textAlign: TextAlign.center,
                      style: text.bodyMedium!.copyWith(color: colors.onErrorContainer),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
  }
}

final class _MotionMetadataTexts {
  const _MotionMetadataTexts({
    required this.baseTitleSize,
    required this.baseArtistSize,
    required this.lightTitle,
    required this.lightArtist,
    required this.darkTitle,
    required this.darkArtist,
  });

  final double baseTitleSize;
  final double baseArtistSize;
  final Widget lightTitle;
  final Widget lightArtist;
  final Widget darkTitle;
  final Widget darkArtist;
}

/// Sheet title/artist block that renders native resting [TextStyle] at detents
/// and GPU-scales a fixed expanded font style during sheet motion to avoid
/// 120 Hz variable-font glyph-atlas thrashing.
class _SheetMetadata extends StatelessWidget {
  const _SheetMetadata({
    required this.m,
    required this.f,
    required this.moving,
    required this.track,
    required this.text,
    required this.colors,
    required this.motionTexts,
  });

  final SheetMetrics m;
  final SheetFrame f;
  final bool moving;
  final Track track;
  final TextTheme text;
  final ColorScheme colors;
  final _MotionMetadataTexts motionTexts;

  Widget _scaledLine(Widget line, double scale, double maxWidth) {
    if ((scale - 1.0).abs() < 1e-3) return line;
    final unscaledWidth = maxWidth / scale;
    return SizedBox(
      width: maxWidth,
      child: Align(
        alignment: Alignment.centerLeft,
        heightFactor: scale,
        child: Transform.scale(
          alignment: Alignment.centerLeft,
          scale: scale,
          child: OverflowBox(
            alignment: Alignment.centerLeft,
            fit: OverflowBoxFit.deferToChild,
            minWidth: 0,
            maxWidth: unscaledWidth,
            child: line,
          ),
        ),
      ),
    );
  }

  Widget _side(bool light, double fraction) {
    final liveTitleSize = f.mix(16, f.titleSize * m.factor / m.large, f.phase(.16, .97));
    final liveArtistSize = f.mix(13, f.mix(18, 13, f.headerMeta) * m.factor / m.large);

    final Widget titleWidget, artistWidget;
    final double titleScale, artistScale;
    if (moving) {
      titleWidget = light ? motionTexts.lightTitle : motionTexts.darkTitle;
      artistWidget = light ? motionTexts.lightArtist : motionTexts.darkArtist;
      titleScale = (liveTitleSize / motionTexts.baseTitleSize).clamp(0.2, 1.5);
      artistScale = (liveArtistSize / motionTexts.baseArtistSize).clamp(0.2, 1.5);
    } else {
      final titleColor = light ? Colors.white : colors.primary;
      final artistColor = light ? Colors.white.withValues(alpha: .92) : colors.onSurfaceVariant;
      final titleStyle = text.titleMedium!.copyWith(
        fontSize: liveTitleSize,
        letterSpacing: f.mix(-.15, f.mix(-1.7, -.6, f.headerMeta)),
        fontWeight: FontWeight.lerp(FontWeight.w600, FontWeight.w700, f.p),
        color: titleColor,
      );
      final artistStyle = text.bodyMedium!.copyWith(fontSize: liveArtistSize, color: artistColor);
      titleWidget = ellipsizedText(track.title, titleStyle, maxLines: 2);
      artistWidget = ellipsizedText(track.artist, artistStyle);
      titleScale = 1.0;
      artistScale = 1.0;
    }

    return ClipRect(
      child: Align(
        alignment: light ? Alignment.centerLeft : Alignment.centerRight,
        widthFactor: fraction,
        child: SizedBox(
          width: f.titleWidth,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: f.mix(2, f.mix(4, 2, f.headerMeta)),
              children: [
                _scaledLine(titleWidget, titleScale, f.titleWidth),
                _scaledLine(artistWidget, artistScale, f.titleWidth),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (f.artEdge > 0) ExcludeSemantics(excluding: f.artEdge < .5, child: _side(true, f.artEdge)),
      if (f.artEdge < 1)
        ExcludeSemantics(excluding: f.artEdge >= .5, child: _side(false, 1 - f.artEdge)),
    ],
  );
}
