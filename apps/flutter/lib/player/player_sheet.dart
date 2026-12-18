import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode, kReleaseMode;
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
import 'queue_pane.dart';
import 'sheet_controller.dart';
import 'sheet_layout.dart';

const _forceDetails = !kReleaseMode && bool.fromEnvironment('VEHICOULE_SHOW_DETAILS');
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
    bool showDetails = kDebugMode || _forceDetails,
  }) : showDetails = !kReleaseMode && showDetails;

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

  // Position ticks go straight to PlaybackClock. Only timeline configuration
  // changes need to rebuild the slider and its accessibility actions.
  final _timeline = ValueNotifier<(int?, int, bool)?>(null);

  void _syncTimeline() {
    final sample = widget.progress.value;
    _timeline.value = sample == null ? null : (sample.loadId, sample.durationMs, sample.advancing);
  }

  @override
  void initState() {
    super.initState();
    widget.progress.addListener(_syncTimeline);
    _syncTimeline();
  }

  bool _sheetOwnsBack = false;
  ImageProvider? _upNext, _upNextPeek;
  _RepeatMode _repeat = _RepeatMode.off;
  bool _shuffle = false;
  final _saved = <String>{}, _listed = <String>{};

  Object get _selection => (widget.inputEpoch, widget.current?.id, widget.loadId);
  bool get _clockActive => widget.current != null && widget.playing && widget.onToggle != null;
  int get _currentIndex => widget.tracks.indexWhere((t) => t.id == widget.current?.id);

  @override
  void dispose() {
    widget.progress.removeListener(_syncTimeline);
    _timeline.dispose();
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
    if (old.progress != widget.progress) {
      old.progress.removeListener(_syncTimeline);
      widget.progress.addListener(_syncTimeline);
      _syncTimeline();
    }
    if (widget.seekEpoch != old.seekEpoch) _clock.cancelPendingSeek();
    _prepareNextCover();
    if (old.current == null && widget.current != null) _controller.playEntrance();
    if (old.current != null && widget.current == null) _controller.handleTrackCleared();
    _syncClock();
  }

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
    _controller.updateMetrics(
      hasTrack: true,
      distance: m.distance,
      range: m.range,
      maxDetent: m.maxDetent,
      canShowLyrics: m.showDetails && m.canShowLyrics,
      hasQueue: remaining > 0,
    );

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

    // Keep artwork uncached by a resizing RepaintBoundary so sheet motion avoids
    // per-frame offscreen texture reallocations and composited RSuperellipse switches.
    final coverChild = trackChange(
      SizedBox.expand(
        child: track.artworkAsset == null
            ? ColoredBox(color: colors.outline)
            : Image(
                image: Cover.thumbnail(context, track.artworkAsset!, math.max(m.width, m.height)),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                excludeFromSemantics: true,
              ),
      ),
    );
    final headerCollapse = DecoratedBox(
      decoration: ShapeDecoration(
        color: chrome.capsuleOverHero,
        shape: g2Border(BorderRadius.circular(AppRadius.capsule)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: ExpressiveIconButton(
          tooltip: s.collapse,
          onPressed: _controller.admit(_controller.handleBack),
          background: Colors.transparent,
          foreground: chrome.capsuleInk,
          iconSize: 22,
          restingRadius: AppRadius.pillCompact,
          pressedRadius: AppRadius.pressed,
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
        ),
      ),
    );
    final headerToggles = m.showDetails
        ? DecoratedBox(
            decoration: ShapeDecoration(
              color: chrome.capsuleOverHero,
              shape: g2Border(BorderRadius.circular(AppRadius.capsule)),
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
        previous: remaining == 0 ? null : _controller.admit(widget.play(rel(-1))),
        next: remaining == 0 ? null : _controller.admit(widget.play(rel(1))),
        previousLabel: s.previous,
        nextLabel: s.next,
      ),
    );
    Widget queueRow(int i, bool rowsReady) => buildQueueRow(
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
    final nextPreview = m.peek
        ? ExcludeSemantics(
            child: ExcludeFocus(
              child: IgnorePointer(
                child: buildQueueRowContent(
                  track: rel(2),
                  index: 1,
                  count: remaining,
                  theme: theme,
                  strings: s,
                  interactive: false,
                  favoriteEnabled: widget.favorite(rel(2)) != null,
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
                onPressed: _controller.admit(() => setState(() => _shuffle = !_shuffle)),
                background: _shuffle ? colors.primary : surface,
                foreground: _shuffle ? colors.onPrimary : colors.primary,
                restingRadius: 24,
                selectedRadius: 14,
                pressedRadius: 11,
                icon: const Icon(Icons.shuffle_rounded),
              ),
              const SizedBox(width: 6),
              ExpressiveIconButton(
                tooltip: repeatTooltip,
                selected: _repeat != _RepeatMode.off,
                popKey: _repeat,
                onPressed: _controller.admit(() => setState(() => _repeat = _repeat.next)),
                background: _repeat != _RepeatMode.off ? colors.primary : surface,
                foreground: _repeat != _RepeatMode.off ? colors.onPrimary : colors.primary,
                restingRadius: 24,
                selectedRadius: 14,
                pressedRadius: 11,
                icon: Icon(
                  _repeat == _RepeatMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                ),
              ),
            ],
          )
        : null;

    return AnimatedBuilder(
      animation: _controller.animation,
      child: host,
      builder: (_, home) {
        final f = SheetFrame.evaluate(
          m,
          motion: math.min(_controller.motion.value, _controller.maxDetent.toDouble()),
          entrance: _controller.entrance.value,
          lyricsBlend: m.canShowLyrics ? _controller.lyricsBlend : 0,
          dragging: _controller.dragging,
          target: _controller.target,
        );
        final moving = (f.p > 0 && f.p < 1) || (f.q > 0 && f.q < 1) || (f.words > 0 && f.words < 1);
        final artRadius = f.frame
            .subtract(BorderRadius.circular(6 * (1 - f.spread)))
            .resolve(TextDirection.ltr);

        _controller.syncInteractionFrame();
        _sheetOwnsBack = _controller.isOpen;
        return PopScope(
          canPop: !_sheetOwnsBack,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && _controller.isOpen) _controller.handleBack();
          },
          child: Material(
            color: canvas,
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
                      queueList: queueList,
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
            excluding: _controller.isOpen,
            child: IgnorePointer(
              ignoring: _controller.isOpen,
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
            ImageFiltered(
              enabled: f.words > .02,
              imageFilter: ImageFilter.blur(
                sigmaX: 12 * f.words,
                sigmaY: 12 * f.words,
                tileMode: TileMode.clamp,
              ),
              child: coverChild,
            ),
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
                      Colors.black.withValues(
                        alpha: (.65 + .06 * f.q + .03 * f.words) * f.phase(0, .05),
                      ),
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
                  onPressed: _controller.admit(() => _controller.settle(1)),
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
          itemScope: track.id,
          actionIdentity: (_selection, track.liked, _controller.interactionGeneration),
          onPressed: _controller.admit(widget.onLike),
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
          onTap: _controller.admit(_controller.handleBack),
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
      top: f.panelTop - 3,
      child: sheetGate(opacity: f.topActions, interactive: f.enabled, child: headerCollapse),
    ),
    if (m.showDetails && f.words < .45)
      Positioned(
        key: const ValueKey('header-toggles'),
        right: m.artPadding + 14,
        top: f.panelTop - 3,
        child: sheetGate(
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
            key: const ValueKey('sheet-handle'),
            width: 36,
            height: 4,
            decoration: ShapeDecoration(
              color: Colors.white.withValues(alpha: .80 * f.topActions * (1 - f.q)),
              shape: g2Border(BorderRadius.circular(2)),
            ),
          ),
        ),
      ),
    // Keep the fixture getter unreachable to the release compiler.
    if (!kReleaseMode &&
        m.showDetails &&
        f.words > .05 &&
        f.titleY >= f.panelTop + m.lyricsClearance)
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
    required Track track,
    required Widget transportChild,
  }) => [
    Positioned(
      key: const ValueKey('transport-drag'),
      left: f.controlLeft,
      top: f.controlY - TransportGroup.height / 2,
      width: TransportGroup.width,
      height: TransportGroup.height,
      child: sheetGate(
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
            identity: (_selection, _controller.interactionGeneration),
            diameter: f.playSize,
            transfer: f.transfer,
            playing: widget.playing,
            progress: widget.progress,
            onPressed: _controller.admit(widget.onToggle),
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
                : ValueListenableBuilder<(int?, int, bool)?>(
                    valueListenable: _timeline,
                    builder: (_, _, _) => PlaybackTimeline(
                      seekEpoch: widget.seekEpoch,
                      key: ValueKey(track.id),
                      sample: widget.progress.value,
                      progress: widget.progress,
                      clock: _clock,
                      onSeek: widget.onSeek == null ? null : _seek,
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
    required Widget Function(SheetFrame) queueList,
    required Widget? modeActions,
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
          ),
        ),
      if (m.showDetails)
        Positioned(
          key: const ValueKey('mode-actions'),
          right: m.trailing + 14,
          top: f.actionTop,
          child: sheetGate(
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
          key: const ValueKey('lyrics-toggle'),
          left: f.lyricsLeft,
          top: f.lyricsTop,
          child: sheetGate(
            opacity: lyricsOpacity,
            interactive: f.enabled && !lyricsMoving && (!m.hideQueueHeading || f.queueLift <= 0),
            absorb: true,
            child: Transform.scale(
              scale: reduced ? 1.0 : 1.0 - .04 * math.sin(math.pi * lyricsFlight),
              child: ExpressivePillButton(
                onPressed: !m.canShowLyrics
                    ? null
                    : _controller.admit(
                        () => _controller.lyricsDocked
                            ? _controller.settle(1)
                            : _controller.openDetail(true),
                      ),
                size: Size(m.short ? 48 : 120, 48),
                // Swap both roles with the icon so the two never blend to grey.
                background: lyricsOpen ? colors.surface.withValues(alpha: .94) : colors.primary,
                foreground: lyricsOpen ? colors.primary : colors.onPrimary,
                restingRadius: lerpDouble(24, 16, lyricsFlight)!,
                pressedRadius: 12,
                child: Semantics(
                  label: lyricsOpen ? s.closeLyrics : s.lyrics,
                  excludeSemantics: true,
                  child: Tooltip(
                    message: lyricsOpen ? s.closeLyrics : (m.short ? s.lyrics : ''),
                    child: SizedBox.expand(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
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
    if ((scale - 1.0).abs() < 1e-3) return ellipsizedText(data, style);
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
            child: ellipsizedText(data, style),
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
