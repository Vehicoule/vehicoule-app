import 'dart:async' show Timer;
import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'button_press.dart';
import 'cover.dart';
import 'home.dart' show measureText;
import 'play_button.dart';
import 'playback.g.dart';
import 'playback_clock.dart';
import 'player_sheet_controller.dart';
import 'player_sheet_layout.dart';
import 'shell.dart';
import 'strings.dart';
import 'theme.dart';
import 'timeline.dart';
import 'transport.dart';

const _forceDetails = bool.fromEnvironment('VEHICOULE_SHOW_DETAILS');
const _detailPhysics = ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
const _quietTapStyle = ButtonStyle(
  splashFactory: NoSplash.splashFactory,
  overlayColor: WidgetStateProperty.fromMap({WidgetState.pressed: Colors.transparent}),
);

enum _RepeatMode {
  off,
  all,
  one;

  _RepeatMode get next => switch (this) {
    off => all,
    all => one,
    one => off,
  };
}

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
    this.showDetails = kDebugMode || _forceDetails,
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

  ImageProvider? _upNext, _upNextPeek;
  _RepeatMode _repeat = _RepeatMode.off;
  bool _shuffle = false;
  final _saved = <String>{}, _listed = <String>{};

  Object get _selection => (widget.inputEpoch, widget.current?.id, widget.loadId);
  bool get _clockActive => widget.current != null && widget.playing && widget.onToggle != null;
  int get _currentIndex => widget.tracks.indexWhere((t) => t.id == widget.current?.id);

  @override
  void dispose() {
    _queueScroll.dispose();
    _controller.dispose();
    _clock.dispose();
    super.dispose();
  }

  void _prepareNextCover() {
    if (!widget.showDetails) return;
    final i = _currentIndex;
    ImageProvider? resolve(int offset, double size) {
      if (i < 0 || widget.tracks.length <= offset) return null;
      final asset = widget.tracks[(i + offset) % widget.tracks.length].artworkAsset;
      return asset == null ? null : Cover.thumbnail(context, asset, size);
    }

    final first = resolve(1, 56);
    if (_upNext != first) {
      _upNext = first;
      if (first != null) precacheImage(first, context);
    }
    final second = resolve(2, 50);
    if (_upNextPeek != second) {
      _upNextPeek = second;
      if (second != null) precacheImage(second, context);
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
    if (widget.seekEpoch != old.seekEpoch) _clock.cancelPendingSeek();
    _prepareNextCover();
    if (old.current == null && widget.current != null) _controller.playEntrance();
    if (widget.current == null) _controller.handleTrackCleared();
    _syncClock();
  }

  Widget _queueRow(
    Track track,
    int index,
    int count,
    ThemeData theme,
    Strings s,
    double bottomGap,
  ) {
    // A heading tap can move the detent before the next build gates the rows.
    final detent = _controller.target;
    VoidCallback? whenSettled(VoidCallback? command) => command == null
        ? null
        : () {
            if (_controller.rowsSettled && _controller.target == detent) command();
          };

    final first = index == 0;
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: Material(
        color: colors.surface,
        shape: g2Border(
          BorderRadius.vertical(
            top: Radius.circular(first ? 28 : (index == 1 ? 24 : 7)),
            bottom: Radius.circular(first ? 28 : (index == count - 1 ? 24 : 7)),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: PressGuard(
          identity: (_selection, track.id, track.liked, detent),
          child: InkWell(
            onTap: whenSettled(widget.play(track)),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                spacing: 12,
                children: [
                  ClipRSuperellipse(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(first ? 20 : (index == 1 ? 16 : 10)),
                      bottom: Radius.circular(first ? 20 : (index == count - 1 ? 16 : 10)),
                    ),
                    child: Cover(asset: track.artworkAsset, size: first ? 56 : 50),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _singleLine(track.title, first ? text.titleLarge : text.titleMedium),
                        _singleLine(track.artist, text.bodyMedium),
                      ],
                    ),
                  ),
                  ExpressiveIconButton(
                    tooltip: track.liked ? s.removeFavorite : s.addFavorite,
                    selected: track.liked,
                    onPressed: whenSettled(widget.favorite(track)),
                    background: Colors.transparent,
                    foreground: track.liked ? colors.primary : colors.onSurfaceVariant,
                    icon: const Icon(Icons.favorite_border_rounded),
                    selectedIcon: const Icon(Icons.favorite_rounded),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.current;
    final media = MediaQuery.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;
    final text = theme.textTheme;
    final bar = SheetMetrics.barHeight(media);

    final host = CompactShell(
      key: _homeKey,
      onPlayerBack: () {
        if (!_controller.isOpen) return false;
        _controller.handleBack();
        return true;
      },
      tracks: widget.tracks,
      playbackIdentity: _selection,
      current: track,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
      message: track == null ? widget.message : null,
      miniPlayer: track == null ? null : SizedBox(height: bar + 9),
    );
    if (track == null) return host;

    final s = Strings.of(context);
    final dark = theme.brightness == Brightness.dark;
    final reduced = media.disableAnimations;
    final surface = dark ? colors.surfaceContainerHigh : colors.surface;
    final headerBg = colors.primary.withValues(alpha: .77);
    final rows = widget.tracks;
    final index = _currentIndex;
    final remaining = index < 0 ? 0 : rows.length - 1;
    Track rel(int offset) => rows[(index + offset) % rows.length];

    final m = SheetMetrics.compute(
      media: media,
      text: text,
      showDetails: widget.showDetails,
      remaining: remaining,
      firstRowHeight: widget.showDetails && remaining > 1
          ? math.max(
              72,
              16 +
                  measureText(context, rel(1).title, text.titleLarge!).height +
                  measureText(context, rel(1).artist, text.bodyMedium!).height,
            )
          : 72,
    );
    _controller.updateMetrics(hasTrack: true, distance: m.distance, range: m.range);

    Widget trackChange(Widget child) => AnimatedSwitcher(
      duration: reduced ? Duration.zero : Durations.medium2,
      layoutBuilder: (cur, prev) => Stack(
        alignment: Alignment.center,
        children: [
          for (final c in prev) ExcludeSemantics(key: c.key, excluding: true, child: c),
          if (cur != null) ExcludeSemantics(key: cur.key, excluding: false, child: cur),
        ],
      ),
      child: KeyedSubtree(key: ValueKey(track.id), child: child),
    );

    Widget headerToggle(String tip, Set<String> set, IconData on, IconData off) {
      final active = set.contains(track.id);
      return ExpressiveIconButton(
        tooltip: tip,
        actionIdentity: (_selection, active),
        selected: active,
        onPressed: () => setState(() => set.remove(track.id) ? null : set.add(track.id)),
        background: active ? colors.onPrimary.withValues(alpha: .22) : Colors.transparent,
        foreground: colors.onPrimary,
        restingRadius: 24,
        selectedRadius: 15,
        pressedRadius: 11,
        icon: Icon(off),
        selectedIcon: Icon(on),
      );
    }

    // Keep artwork uncached by a resizing RepaintBoundary so sheet motion avoids
    // per-frame offscreen texture reallocations and composited RSuperellipse switches.
    final coverChild = trackChange(
      SizedBox.expand(
        child: track.artworkAsset == null
            ? ColoredBox(color: colors.outline)
            : Image.asset(
                track.artworkAsset!,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                excludeFromSemantics: true,
              ),
      ),
    );
    final headerCollapse = ExpressiveIconButton(
      tooltip: s.collapse,
      onPressed: _controller.handleBack,
      background: headerBg,
      foreground: colors.onPrimary,
      icon: const Icon(Icons.keyboard_arrow_down_rounded),
    );
    final headerToggles = m.showDetails
        ? DecoratedBox(
            decoration: ShapeDecoration(
              color: headerBg,
              shape: g2Border(BorderRadius.circular(27)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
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
              ),
            ),
          )
        : null;
    final transportChild = _controller.wrapSheetGesture(
      owner: .transport,
      child: TransportGroup(
        previousIdentity: remaining == 0 ? null : (_selection, rel(-1).id),
        nextIdentity: remaining == 0 ? null : (_selection, rel(1).id),
        previous: remaining == 0 ? null : widget.play(rel(-1)),
        next: remaining == 0 ? null : widget.play(rel(1)),
        previousLabel: s.previous,
        nextLabel: s.next,
      ),
    );
    Widget queueRow(int i, double gap) => _queueRow(rel(i + 1), i, remaining, theme, s, gap);
    final nextPreview = m.peek
        ? ExcludeSemantics(
            child: ExcludeFocus(child: IgnorePointer(child: queueRow(1, 3))),
          )
        : null;
    final repeatTooltip = switch (_repeat) {
      _RepeatMode.off => s.repeatMode,
      _RepeatMode.all => s.repeatAll,
      _RepeatMode.one => s.repeatOne,
    };
    final modeActions = m.showDetails
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExpressiveIconButton(
                tooltip: s.shuffle,
                selected: _shuffle,
                onPressed: () => setState(() => _shuffle = !_shuffle),
                background: _shuffle ? colors.primary : surface,
                foreground: _shuffle ? colors.onPrimary : colors.primary,
                restingRadius: 24,
                selectedRadius: 13,
                pressedRadius: 11,
                icon: const Icon(Icons.shuffle_rounded),
              ),
              const SizedBox(width: 6),
              ExpressiveIconButton(
                tooltip: repeatTooltip,
                selected: _repeat != _RepeatMode.off,
                popKey: _repeat,
                onPressed: () => setState(() => _repeat = _repeat.next),
                background: _repeat != _RepeatMode.off ? colors.primary : surface,
                foreground: _repeat != _RepeatMode.off ? colors.onPrimary : colors.primary,
                restingRadius: 14,
                selectedRadius: 24,
                pressedRadius: _repeat == _RepeatMode.off ? 24 : 14,
                icon: Icon(
                  _repeat == _RepeatMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                ),
              ),
            ],
          )
        : null;

    return AnimatedBuilder(
      animation: _controller.animation,
      child: RepaintBoundary(child: host),
      builder: (_, home) {
        final f = SheetFrame.evaluate(
          m,
          motion: _controller.motion.value,
          entrance: _controller.entrance.value,
          lyricsBlend: m.canShowLyrics ? _controller.lyricsBlend : 0,
          dragging: _controller.dragging,
          target: _controller.target,
        );
        final moving = (f.p > 0 && f.p < 1) || (f.q > 0 && f.q < 1) || (f.words > 0 && f.words < 1);
        final artRadius = f.frame
            .subtract(BorderRadius.circular(6 * (1 - f.spread)))
            .resolve(TextDirection.ltr);

        return PopScope(
          canPop: !_controller.isOpen,
          child: Material(
            color: canvas,
            child: AbsorbPointer(
              absorbing: _controller.dragging,
              child: Listener(
                onPointerMove: _controller.onBodyPointerMove,
                onPointerCancel: _controller.endBodyPull,
                onPointerUp: _controller.endBodyPull,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ..._backdropLayers(m, f, canvas, home!),
                    ..._surfaceLayers(
                      m,
                      f,
                      moving: moving,
                      artRadius: artRadius,
                      colors: colors,
                      text: text,
                      track: track,
                      coverChild: coverChild,
                      trackChange: trackChange,
                    ),
                    ..._dragLayers(m, f, s, colors, track),
                    ..._headerAndLyricsLayers(
                      m,
                      f,
                      s,
                      text,
                      reduced: reduced,
                      headerCollapse: headerCollapse,
                      headerToggles: headerToggles,
                    ),
                    ..._controlLayers(m, f, track: track, transportChild: transportChild),
                    ..._detailAndChromeLayers(
                      m,
                      f,
                      s,
                      text,
                      colors,
                      canvas,
                      dark: dark,
                      reduced: reduced,
                      remaining: remaining,
                      nextPreview: nextPreview,
                      queueRow: queueRow,
                      modeActions: modeActions,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _backdropLayers(SheetMetrics m, SheetFrame f, Color canvas, Widget home) => [
    Positioned(
      left: 0,
      right: 0,
      top: 0,
      height: f.backdropHeight.clamp(0.0, m.height),
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: m.height,
          maxHeight: m.height,
          child: ExcludeSemantics(
            excluding: f.p != 0,
            child: IgnorePointer(
              ignoring: f.p != 0,
              child: TickerMode(
                enabled: f.p < .95,
                child: ExcludeFocus(
                  excluding: _controller.isOpen,
                  child: RepaintBoundary(child: home),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    if (f.p > 0) ...[
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: f.backdropHeight.clamp(0.0, m.height),
        child: IgnorePointer(
          child: ColoredBox(color: Colors.black.withValues(alpha: .78 * f.phase(0, .88))),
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

  List<Widget> _surfaceLayers(
    SheetMetrics m,
    SheetFrame f, {
    required bool moving,
    required BorderRadius artRadius,
    required ColorScheme colors,
    required TextTheme text,
    required Track track,
    required Widget coverChild,
    required Widget Function(Widget) trackChange,
  }) => [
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
            if (f.words > .02)
              ImageFiltered(
                imageFilter: ImageFilter.blur(
                  sigmaX: 12 * f.words,
                  sigmaY: 12 * f.words,
                  tileMode: TileMode.clamp,
                ),
                child: coverChild,
              )
            else
              coverChild,
            if (f.p > 0)
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: .32 * f.phase(.46, 1) + f.words * .34),
                      Colors.black.withValues(
                        alpha:
                            .59 * f.phase(0, .045) * (1 - f.phase(.26, .65)) +
                            .57 * f.q +
                            f.words * .10,
                      ),
                      Colors.black.withValues(alpha: (.65 + .06 * f.q) * f.phase(0, .05)),
                      Colors.black.withValues(alpha: .78 * f.phase(0, .05)),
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
      child: trackChange(
        _SheetMetadata(m: m, f: f, moving: moving, track: track, text: text, colors: colors),
      ),
    ),
  ];

  List<Widget> _dragLayers(
    SheetMetrics m,
    SheetFrame f,
    Strings s,
    ColorScheme colors,
    Track track,
  ) => [
    Positioned(
      key: const ValueKey('sheet-drag'),
      left: 0,
      right: 0,
      top: f.top,
      height: f.p == 0 ? m.bar : m.height - f.top,
      child: _controller.wrapSheetGesture(
        owner: .sheet,
        tapToOpen: f.p == 0,
        child: f.p == 0
            ? Padding(
                padding: EdgeInsets.only(left: m.start + 14, right: m.width - f.favoriteX + 24),
                child: TextButton(
                  focusNode: _controller.openFocus,
                  style: _quietTapStyle,
                  onPressed: () => _controller.settle(1),
                  child: Semantics(label: s.openPlayer),
                ),
              )
            : null,
      ),
    ),
    Positioned(
      key: const ValueKey('favorite-drag'),
      left: f.favoriteX - 24,
      top: f.titleY - 24,
      child: _controller.wrapSheetGesture(
        owner: .favorite,
        child: ExpressiveIconButton(
          tooltip: track.liked ? s.removeFavorite : s.addFavorite,
          selected: track.liked,
          actionIdentity: (_selection, track.liked),
          onPressed: widget.onLike,
          background: colors.surface.withValues(alpha: f.phase(.07, .15)),
          foreground: colors.primary,
          icon: const Icon(Icons.favorite_border_rounded),
          selectedIcon: const Icon(Icons.favorite_rounded),
        ),
      ),
    ),
    if (f.p > 0)
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: f.top,
        child: GestureDetector(
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          onTap: _controller.handleBack,
        ),
      ),
  ];

  List<Widget> _headerAndLyricsLayers(
    SheetMetrics m,
    SheetFrame f,
    Strings s,
    TextTheme text, {
    required bool reduced,
    required Widget headerCollapse,
    required Widget? headerToggles,
  }) => [
    Positioned(
      key: const ValueKey('sheet-header'),
      left: m.start + 14,
      top: f.panelTop,
      child: _sheetGate(opacity: f.topActions, interactive: f.enabled, child: headerCollapse),
    ),
    if (m.showDetails && f.words < .45)
      Positioned(
        right: m.artPadding + 14,
        top: f.panelTop - 3,
        child: _sheetGate(
          opacity:
              f.topActions *
              (1 - f.words / .42).clamp(0.0, 1.0) *
              (1 - f.compactQueueLift / .4).clamp(0.0, 1.0),
          interactive: f.enabled && f.words <= 0 && f.compactQueueLift <= 0,
          child: headerToggles!,
        ),
      ),
    if (m.inset > 0 && f.topActions > 0 && f.q < 1)
      Positioned(
        top: f.top + 9,
        left: m.width / 2 - 18,
        child: IgnorePointer(
          child: Container(
            width: 36,
            height: 4,
            decoration: ShapeDecoration(
              color: Colors.white.withValues(alpha: .80 * f.topActions * (1 - f.q)),
              shape: g2Border(BorderRadius.circular(2)),
            ),
          ),
        ),
      ),
    if (m.showDetails && f.words > .05 && f.titleY >= f.panelTop + m.lyricsClearance)
      Positioned(
        key: const ValueKey('lyrics-layer'),
        top: f.panelTop + m.lyricsTopPadding,
        bottom: m.height - f.titleY + m.lyricsBottomPadding,
        left: m.start + 22,
        right: m.artPadding + 22,
        child: _controller.wrapDetailBody(
          active: f.q == 1 && f.words == 1,
          child: _SyncedLyricsView(
            lines: s.previewLyrics,
            seekEpoch: widget.seekEpoch,
            progress: widget.progress,
            clock: _clock,
            words: f.words,
            settled: f.q == 1 && f.words == 1,
            dragging: _controller.dragging,
            short: m.short,
            reduced: reduced,
            baseStyle: text.headlineSmall!,
            onSeek: widget.onSeek,
          ),
        ),
      ),
  ];

  List<Widget> _controlLayers(
    SheetMetrics m,
    SheetFrame f, {
    required Track track,
    required Widget transportChild,
  }) => [
    Positioned(
      key: const ValueKey('transport-drag'),
      left: f.controlLeft,
      top: f.controlY - TransportGroup.height / 2,
      width: TransportGroup.width,
      height: TransportGroup.height,
      child: _sheetGate(
        opacity: f.controls * (1 - f.compactQueueLift / .4).clamp(0, 1),
        interactive: f.enabled && f.compactQueueLift <= 0,
        child: transportChild,
      ),
    ),
    Positioned(
      key: const ValueKey('playback-control'),
      left: f.playX - f.playSize / 2,
      top: f.controlY - f.playSize / 2,
      child: Focus(
        focusNode: _controller.sheetFocus,
        skipTraversal: true,
        includeSemantics: false,
        child: _controller.wrapSheetGesture(
          owner: .play,
          child: PlayButton(
            clock: _clock,
            identity: _selection,
            diameter: f.playSize,
            transfer: f.transfer,
            playing: widget.playing,
            progress: widget.progress,
            onPressed: widget.onToggle,
          ),
        ),
      ),
    ),
    // Keep the arena owner mounted until a drag reverses, ends or cancels.
    if ((f.transfer > 0 && f.queueLift < .3) || _controller.draggingTimeline)
      Positioned(
        key: const ValueKey('timeline-layer'),
        top: f.controlY + f.mix(34, m.sliderOffset, f.transfer),
        left: f.controlLeft,
        right: m.trailing + 14,
        child: IgnorePointer(
          ignoring: !f.enabled,
          child: _controller.wrapSheetGesture(
            owner: .timeline,
            child: f.transfer <= 0 || f.queueLift >= .3
                ? const SizedBox.shrink()
                : ValueListenableBuilder<Position?>(
                    valueListenable: widget.progress,
                    builder: (_, sample, _) => PlaybackTimeline(
                      seekEpoch: widget.seekEpoch,
                      key: ValueKey(track.id),
                      sample: sample,
                      clock: _clock,
                      onSeek: widget.onSeek,
                      transfer: f.transfer * (1 - f.queueLift / .3),
                      labels: f.controls * (1 - f.queueLift / .3),
                      origin: f.playX - (m.width + f.controlLeft - 14 - m.trailing) / 2,
                    ),
                  ),
          ),
        ),
      ),
  ];

  List<Widget> _detailAndChromeLayers(
    SheetMetrics m,
    SheetFrame f,
    Strings s,
    TextTheme text,
    ColorScheme colors,
    Color canvas, {
    required bool dark,
    required bool reduced,
    required int remaining,
    required Widget? nextPreview,
    required Widget Function(int, double) queueRow,
    required Widget? modeActions,
  }) {
    final lyricsOpen = f.words >= .5;
    final lyrics = m.canShowLyrics && _controller.lyrics;
    final rowsReady = f.enabled && _controller.rowsSettled && f.words == 0;
    final lyricsFlight = f.lyricsFlight;
    final lyricsOpacity =
        f.controls *
        (lyrics
            ? 1.0
            : m.hideQueueHeading
            ? (1 - f.queueLift / .45).clamp(0.0, 1.0)
            : (1 - f.q / .25).clamp(0.0, 1.0));
    final showQueueHeading = remaining > 0 && !m.hideQueueHeading;
    final queueHeadingInteractive =
        showQueueHeading && f.enabled && f.words <= 0 && f.headingVisibility > 0;
    final lyricsMoving = (f.q > 0 && f.q < 1) || (f.words > 0 && f.words < 1);

    return [
      if (m.showDetails && (f.p > .32 || _controller.dragging) && f.words < .35)
        Positioned(
          key: const ValueKey('queue-layer'),
          left: f.controlLeft,
          right: m.trailing + 14,
          top: f.headingTop,
          height: math.max(0, m.height - f.headingTop),
          child: _sheetGate(
            opacity: f.headingVisibility * (1 - f.words / .35),
            interactive: f.enabled && f.words <= 0 && f.headingVisibility > 0,
            child: _controller.wrapSheetGesture(
              owner: .queue,
              child: Stack(
                children: [
                  if (showQueueHeading)
                    Positioned(
                      left: 56 * f.inlineClear,
                      right: m.inlineHeading ? 110 * f.inlineClear : (m.short ? 0 : 120),
                      top: 0,
                      height: 48,
                      child: _sheetGate(
                        opacity: 1,
                        interactive: queueHeadingInteractive,
                        child: Semantics(
                          container: true,
                          button: true,
                          expanded: f.q > .5,
                          child: InkWell(
                            onTap: () =>
                                f.q > .5 ? _controller.settle(1) : _controller.openDetail(false),
                            customBorder: g2Border(BorderRadius.circular(24)),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              child: Row(
                                children: [
                                  Flexible(child: _singleLine(s.coming, text.headlineSmall)),
                                  const SizedBox(width: 6),
                                  Transform.scale(
                                    scaleY: math.cos(math.pi * f.q),
                                    child: const Icon(Icons.keyboard_arrow_up_rounded),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: f.queueTop - f.headingTop,
                    height: math.max(0, f.mix(m.previewBottom, m.height, f.q) - f.queueTop),
                    left: 0,
                    right: 0,
                    child: _controller.wrapDetailBody(
                      active: f.q == 1 && f.words == 0,
                      child: ListView.builder(
                        controller: _queueScroll,
                        primary: false,
                        physics: f.q < 1 || f.words > 0 || _controller.dragging
                            ? const NeverScrollableScrollPhysics()
                            : _detailPhysics,
                        padding: EdgeInsets.only(bottom: m.bottomPadding + 24),
                        itemCount: f.q > 0 ? remaining : math.min(remaining, m.short ? 0 : 2),
                        itemBuilder: (_, i) {
                          if (i == 1 && f.q < 1 && nextPreview != null) {
                            void openQueue() => _controller.openDetail(false);
                            if (rowsReady && m.hideQueueHeading) {
                              return Semantics(
                                container: true,
                                button: true,
                                label: s.coming,
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: InkWell(onTap: openQueue, child: nextPreview),
                                ),
                              );
                            }
                            // The visual peek can still reopen during a reversal without
                            // offering transient keyboard or screen-reader actions.
                            return GestureDetector(
                              excludeFromSemantics: true,
                              behavior: HitTestBehavior.opaque,
                              onTap: openQueue,
                              child: nextPreview,
                            );
                          }
                          // Bind the current detent here, not in the static animation child.
                          final gap = i == 0 ? (m.peek && m.hideQueueHeading ? 8 * f.q : 8.0) : 3.0;
                          return _sheetGate(
                            opacity: 1,
                            interactive: rowsReady,
                            child: queueRow(i, gap),
                          );
                        },
                      ),
                    ),
                  ),
                  if (m.peek || f.q > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: m.peek ? m.bottomPadding * (1 - f.q) : 0,
                      height: m.peek ? f.mix(22, m.bottomPadding + 12, f.q) : m.bottomPadding + 12,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                canvas.withValues(alpha: 0),
                                m.peek
                                    ? canvas
                                    : canvas.withValues(
                                        alpha: Curves.easeOut.transform((f.q * 5).clamp(0, 1)),
                                      ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      if (m.showDetails)
        Positioned(
          right: m.trailing + 14,
          top: f.actionTop,
          child: _sheetGate(
            opacity: f.controls * (1 - math.max(f.words, f.queueLift) / .45).clamp(0, 1),
            interactive: f.enabled && f.words <= 0 && f.queueLift <= 0,
            child: modeActions!,
          ),
        ),
      if (f.p > .9)
        IgnorePointer(
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle.light.copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      if (m.showDetails && f.controls > 0 && (lyrics || m.hideQueueHeading || f.q < .25))
        Positioned(
          left: f.lyricsLeft,
          top: f.lyricsTop,
          child: _sheetGate(
            opacity: lyricsOpacity,
            interactive: f.enabled && !lyricsMoving && (!m.hideQueueHeading || f.queueLift <= 0),
            absorb: true,
            child: Transform.scale(
              scale: reduced ? 1.0 : 1.0 - .04 * math.sin(math.pi * lyricsFlight),
              child: Tooltip(
                message: lyricsOpen ? s.closeLyrics : (m.short ? s.lyrics : ''),
                child: ExpressivePillButton(
                  onPressed: !m.canShowLyrics
                      ? null
                      : () => _controller.lyricsDocked
                            ? _controller.settle(1)
                            : _controller.openDetail(true),
                  size: Size(m.short ? 48 : 120, 48),
                  background: Color.lerp(
                    colors.primary,
                    colors.surface.withValues(alpha: .94),
                    lyricsFlight,
                  ),
                  foreground: Color.lerp(colors.onPrimary, colors.primary, lyricsFlight),
                  restingRadius: lerpDouble(24, 16, lyricsFlight)!,
                  pressedRadius: 12,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(lyricsOpen ? Icons.lyrics_rounded : Icons.lyrics_outlined),
                      if (!m.short) ...[const SizedBox(width: 8), Text(s.lyrics)],
                    ],
                  ),
                ),
              ),
            ),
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

/// Synced lyrics overlay mounted only while lyrics are open or opening.
/// Tracks playback progress, supports tap-to-seek, soft alpha edge fades,
/// distinct past/active/upcoming hierarchy, and auto-follow suspended briefly
/// during manual scrolling.
class _SyncedLyricsView extends StatefulWidget {
  const _SyncedLyricsView({
    required this.lines,
    required this.seekEpoch,
    required this.progress,
    required this.clock,
    required this.words,
    required this.settled,
    required this.dragging,
    required this.short,
    required this.reduced,
    required this.baseStyle,
    required this.onSeek,
  });

  final List<String> lines;
  final int seekEpoch;
  final ValueListenable<Position?> progress;
  final PlaybackClock clock;
  final double words;
  final bool settled;
  final bool dragging;
  final bool short;
  final bool reduced;
  final TextStyle baseStyle;
  final ValueChanged<PlaybackSeek>? onSeek;

  @override
  State<_SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<_SyncedLyricsView> {
  final _scroll = ScrollController();
  late List<GlobalKey> _lineKeys = List.generate(widget.lines.length, (_) => GlobalKey());
  Timer? _resumeFollowTimer;
  bool _manualScroll = false, _followScheduled = false;
  late int _activeIndex = _computeActiveIndex();
  late bool _hasDuration = _durationMs > 0;
  int get _durationMs => widget.progress.value?.durationMs ?? 0;

  @override
  void initState() {
    super.initState();
    widget.clock.addListener(_syncActiveLine);
    widget.progress.addListener(_syncActiveLine);
    _scheduleFollow();
  }

  @override
  void didUpdateWidget(_SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clock != widget.clock) {
      oldWidget.clock.removeListener(_syncActiveLine);
      widget.clock.addListener(_syncActiveLine);
    }
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeListener(_syncActiveLine);
      widget.progress.addListener(_syncActiveLine);
    }

    if (oldWidget.lines.length != widget.lines.length) {
      _lineKeys = List.generate(widget.lines.length, (_) => GlobalKey());
    }
    if (oldWidget.clock != widget.clock ||
        oldWidget.progress != widget.progress ||
        oldWidget.lines != widget.lines) {
      _activeIndex = _computeActiveIndex();
      _hasDuration = _durationMs > 0;
      _scheduleFollow();
    }
    if (widget.settled && !oldWidget.settled) _scheduleFollow();
  }

  @override
  void dispose() {
    _resumeFollowTimer?.cancel();
    widget.clock.removeListener(_syncActiveLine);
    widget.progress.removeListener(_syncActiveLine);
    _scroll.dispose();
    super.dispose();
  }

  int _computeActiveIndex() {
    if (_durationMs <= 0 || widget.lines.isEmpty) return 0;
    final fraction = widget.clock.value.clamp(0.0, 1.0);
    return ((fraction * widget.lines.length) + 1e-6).floor().clamp(0, widget.lines.length - 1);
  }

  void _syncActiveLine() {
    final next = _computeActiveIndex();
    final moved = next != _activeIndex;
    final hasDuration = _durationMs > 0;
    if (!moved && hasDuration == _hasDuration) return;
    setState(() {
      _activeIndex = next;
      _hasDuration = hasDuration;
    });
    if (moved) _scheduleFollow();
  }

  void _scheduleFollow() {
    if (_followScheduled || _manualScroll || !widget.settled) return;
    _followScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _followScheduled = false;
      if (!mounted || _manualScroll || !widget.settled || widget.dragging || !_scroll.hasClients) {
        return;
      }
      if (_activeIndex < 0 || _activeIndex >= _lineKeys.length) return;
      final lineContext = _lineKeys[_activeIndex].currentContext;
      final render = lineContext?.findRenderObject();
      final viewport = render == null ? null : RenderAbstractViewport.maybeOf(render);
      if (lineContext == null || viewport == null || render == null) return;
      final leading = viewport.getOffsetToReveal(render, 0).offset;
      final trailing = viewport.getOffsetToReveal(render, 1).offset;
      if (_scroll.offset >= trailing && _scroll.offset <= leading) return;
      Scrollable.ensureVisible(
        lineContext,
        alignment: 0.32,
        duration: widget.reduced ? Duration.zero : Durations.medium2,
        curve: Curves.easeOutCubic,
      );
    });
    // When the idle timer expires there may be no pending frame.
    binding.ensureVisualUpdate();
  }

  void _seekToLine(int index) {
    final durationMs = _durationMs;
    if (durationMs <= 0 || widget.lines.isEmpty) return;
    final targetMs = ((index * durationMs) / widget.lines.length).ceil().clamp(0, durationMs);
    // The lines have demo timestamps. Only admission through the shell may
    // change the shared clock, which in turn determines the active line.
    widget.onSeek?.call(PlaybackSeek(widget.clock, targetMs));
  }

  bool _onUserScroll(UserScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification.direction != ScrollDirection.idle) {
      _manualScroll = true;
      _resumeFollowTimer?.cancel();
    } else if (_manualScroll) {
      // idle is emitted after both the finger drag and ballistic scroll.
      _resumeFollowTimer?.cancel();
      _resumeFollowTimer = Timer(const Duration(seconds: 4), () {
        if (!mounted) return;
        _manualScroll = false;
        _scheduleFollow();
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final styleDuration = widget.reduced ? Duration.zero : Durations.short4;
    final count = widget.lines.length;
    return NotificationListener<UserScrollNotification>(
      onNotification: _onUserScroll,
      child: ShaderMask(
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
          stops: [0.0, 0.14, 0.84, 1.0],
        ).createShader(bounds),
        blendMode: BlendMode.dstIn,
        // The eight fixed demo lines can all be laid out so the active one
        // is reachable even when it starts well outside a short viewport.
        child: SingleChildScrollView(
          key: const ValueKey('lyrics-scroll'),
          controller: _scroll,
          primary: false,
          physics: !widget.settled || widget.dragging
              ? const NeverScrollableScrollPhysics()
              : _detailPhysics,
          padding: const EdgeInsets.only(top: 28, bottom: 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, line) in widget.lines.indexed)
                _buildLine(i, line, count, styleDuration),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLine(int i, String line, int count, Duration styleDuration) {
    final canSeek = widget.settled && !widget.dragging && _hasDuration && widget.onSeek != null;
    final isActive = i == _activeIndex;
    final isPast = i < _activeIndex;
    final denom = math.max(1, count - 1);
    final reveal = Curves.easeInOut.transform(
      ((widget.words - .22 - .28 * i / denom) / .34).clamp(0.0, 1.0),
    );
    final alpha = (isActive ? 1.0 : (isPast ? 0.24 : 0.62)) * reveal;
    final scale = isActive ? 1.0 : (isPast ? 0.92 : 0.96);
    final weight = isActive ? FontWeight.w800 : (isPast ? FontWeight.w500 : FontWeight.w600);

    return KeyedSubtree(
      key: _lineKeys[i],
      child: Semantics(
        button: canSeek,
        selected: isActive,
        child: Material(
          type: MaterialType.transparency,
          child: PressGuard(
            identity: (widget.seekEpoch, canSeek),
            child: InkWell(
              onTap: canSeek ? () => _seekToLine(i) : null,
              customBorder: g2Border(BorderRadius.circular(14)),
              splashColor: Colors.white.withValues(alpha: .12),
              highlightColor: Colors.white.withValues(alpha: .08),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
                child: AnimatedScale(
                  alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
                  duration: styleDuration,
                  curve: Curves.easeOutCubic,
                  scale: scale,
                  child: AnimatedDefaultTextStyle(
                    duration: styleDuration,
                    curve: Curves.easeOutCubic,
                    style: widget.baseStyle.copyWith(
                      height: 1.24,
                      fontSize: widget.short ? 22 : 28,
                      fontWeight: weight,
                      color: Colors.white.withValues(alpha: alpha),
                    ),
                    child: Text(line),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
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
  });

  final SheetMetrics m;
  final SheetFrame f;
  final bool moving;
  final Track track;
  final TextTheme text;
  final ColorScheme colors;

  Widget _scaledLine(String data, TextStyle style, double scale, double maxWidth) {
    if ((scale - 1.0).abs() < 1e-3) return _singleLine(data, style);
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
            child: _singleLine(data, style),
          ),
        ),
      ),
    );
  }

  Widget _side(bool light, double fraction) {
    final liveTitleSize = f.mix(16, f.titleSize * m.factor / m.large, f.phase(.16, .97));
    final liveArtistSize = f.mix(13, f.mix(18, 13, f.headerMeta) * m.factor / m.large);
    final titleColor = light ? Colors.white : colors.primary;
    final artistColor = light ? Colors.white.withValues(alpha: .85) : colors.onSurfaceVariant;

    final TextStyle titleStyle, artistStyle;
    final double titleScale, artistScale;
    if (moving) {
      final baseTitleSize = (m.compactStack ? 22.0 : 42.0) * m.factor / m.large;
      final baseArtistSize = (m.compactStack ? 13.0 : 18.0) * m.factor / m.large;
      titleStyle = text.titleMedium!.copyWith(
        fontSize: baseTitleSize,
        letterSpacing: m.compactStack ? -.6 : -1.7,
        fontWeight: FontWeight.w700,
        color: titleColor,
      );
      artistStyle = text.bodyMedium!.copyWith(fontSize: baseArtistSize, color: artistColor);
      titleScale = (liveTitleSize / baseTitleSize).clamp(0.2, 1.5);
      artistScale = (liveArtistSize / baseArtistSize).clamp(0.2, 1.5);
    } else {
      titleStyle = text.titleMedium!.copyWith(
        fontSize: liveTitleSize,
        letterSpacing: f.mix(-.15, f.mix(-1.7, -.6, f.headerMeta)),
        fontWeight: FontWeight.lerp(FontWeight.w600, FontWeight.w700, f.p),
        color: titleColor,
      );
      artistStyle = text.bodyMedium!.copyWith(fontSize: liveArtistSize, color: artistColor);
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
                _scaledLine(track.title, titleStyle, titleScale, f.titleWidth),
                _scaledLine(track.artist, artistStyle, artistScale, f.titleWidth),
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

Widget _singleLine(String data, TextStyle? style) =>
    Text(data, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);

Widget _sheetGate({
  required double opacity,
  required bool interactive,
  bool absorb = false,
  required Widget child,
}) => Opacity(
  opacity: opacity,
  child: ExcludeSemantics(
    excluding: !interactive,
    child: ExcludeFocus(
      excluding: !interactive,
      child: absorb
          ? AbsorbPointer(absorbing: !interactive, child: child)
          : IgnorePointer(ignoring: !interactive, child: child),
    ),
  ),
);
