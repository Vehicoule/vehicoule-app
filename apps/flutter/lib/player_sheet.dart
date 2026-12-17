import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode;
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'button_press.dart';
import 'cover.dart';
import 'play_button.dart';
import 'playback.g.dart';
import 'playback_clock.dart';
import 'shell.dart';
import 'strings.dart';
import 'theme.dart';
import 'timeline.dart';
import 'transport.dart';

const _maxDetent = kDebugMode ? 2 : 1;
const _sheetSpring = SpringDescription(mass: 1, stiffness: 252, damping: 31);
const _detailScrollPhysics = ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());

class PlayerSheet extends StatefulWidget {
  const PlayerSheet({
    super.key,
    required this.tracks,
    required this.current,
    this.loadId,
    this.inputEpoch = 0,
    required this.playing,
    required this.play,
    required this.favorite,
    required this.progress,
    required this.onToggle,
    required this.onLike,
    this.message,
    this.onSeek,
    this.seekEpoch = 0,
  });

  final List<Track> tracks;
  final Track? current;
  final int? loadId;
  final int inputEpoch;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;
  final String? message;
  final ValueListenable<Position?> progress;
  final VoidCallback? onToggle;
  final VoidCallback? onLike;
  final ValueChanged<PlaybackSeek>? onSeek;
  final int seekEpoch;

  @override
  State<PlayerSheet> createState() => _PlayerSheetState();
}

enum _DragSurface { sheet, favorite, transport, play, timeline, queue }

class _PlayerSheetState extends State<PlayerSheet> with TickerProviderStateMixin {
  late final motion = AnimationController(vsync: this, upperBound: _maxDetent.toDouble());
  late final entrance = AnimationController(vsync: this, value: 1, duration: Durations.medium2);
  late final animation = Listenable.merge([motion, entrance]);
  final frozen = SnapshotController();
  final homeKey = GlobalKey();
  final queue = ScrollController();
  final _sheetFocus = FocusNode(debugLabel: 'PlayerSheet', skipTraversal: true);
  final _openFocus = FocusNode(debugLabel: 'OpenPlayer');
  late final clock = PlaybackClock(
    vsync: this,
    progress: widget.progress,
    active: _clockActive,
    trackId: widget.current?.id,
  );

  FocusNode? _returnFocus;
  ImageProvider? _upNext;
  double _distance = 1;
  double _range = 180;

  int target = 0;
  final _bodyPointers = <int, VelocityTracker>{};
  PointerMoveEvent? _bodyMove;
  int? _pullPointer;
  int? _holdPointer;
  int? _sheetPointer;
  _DragSurface? _sheetDragOwner;
  bool get dragging => _pullPointer != null || _sheetDragOwner != null;

  bool lyricsRequested = false;
  bool repeat = false;
  bool shuffle = false;
  final saved = <String>{};
  final listed = <String>{};

  Object get _selection => (widget.inputEpoch, widget.current?.id, widget.loadId);

  bool get _clockActive => widget.current != null && widget.playing && widget.onToggle != null;

  int get _currentIndex => widget.tracks.indexWhere((track) => track.id == widget.current?.id);

  bool get _rowsSettled => !dragging && motion.value == target && !motion.isAnimating;
  bool get _playerOpen => widget.current != null && (motion.value > 0 || target > 0 || dragging);

  void _clearPointers() {
    _bodyPointers.clear();
    _bodyMove = null;
    _pullPointer = null;
    _holdPointer = null;
    _sheetPointer = null;
    _sheetDragOwner = null;
  }

  @override
  void initState() {
    super.initState();
    motion.addListener(() {
      frozen.allowSnapshotting = motion.value > 0;
    });
  }

  @override
  void dispose() {
    queue.dispose();
    _sheetFocus.dispose();
    _openFocus.dispose();
    frozen.dispose();
    entrance.dispose();
    motion.dispose();
    clock.dispose();
    super.dispose();
  }

  // The first queue row can be visible on the very first frame when
  // animations are disabled. Warm only its thumbnail at the actual size.
  void _prepareNextCover() {
    if (!kDebugMode) return;
    final tracks = widget.tracks;
    final index = _currentIndex;
    final asset = index >= 0 && tracks.length > 1
        ? tracks[(index + 1) % tracks.length].artworkAsset
        : null;
    final image = asset == null ? null : Cover.thumbnail(context, asset, 56);
    if (_upNext == image) return;
    _upNext = image;
    if (image != null) precacheImage(image, context);
  }

  void _syncClock() {
    clock.update(
      progress: widget.progress,
      active: _clockActive,
      reduced: MediaQuery.disableAnimationsOf(context),
      trackId: widget.current?.id,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prepareNextCover();
    _syncClock();
    if (MediaQuery.disableAnimationsOf(context)) {
      if (entrance.isAnimating || entrance.value != 1) entrance.value = 1;
      if (!dragging && _holdPointer == null && (motion.isAnimating || motion.value != target)) {
        motion.value = target.toDouble();
        if (target < 2 && queue.hasClients) queue.jumpTo(0);
        if (target == 0) _restoreFocus();
      }
    }
  }

  @override
  void didUpdateWidget(PlayerSheet old) {
    super.didUpdateWidget(old);
    if (widget.seekEpoch != old.seekEpoch) clock.cancelPendingSeek();
    _prepareNextCover();
    if (old.current == null && widget.current != null && !MediaQuery.disableAnimationsOf(context)) {
      entrance.forward(from: 0);
    }
    if (widget.current == null) {
      target = 0;
      _clearPointers();
      motion.reset();
      _restoreFocus();
    }
    _syncClock();
  }

  void _focusSheet() {
    if (_returnFocus == null) {
      final current = FocusManager.instance.primaryFocus;
      if (current != null && current != _sheetFocus && current.context != null) {
        _returnFocus = current;
      }
    }
    _sheetFocus.requestFocus();
  }

  void _restoreFocus() {
    final node = _returnFocus;
    if (node == null) {
      if (_sheetFocus.hasPrimaryFocus) _sheetFocus.unfocus();
      return;
    }
    void restore() {
      if (!mounted || _playerOpen || _returnFocus != node) return;
      if (node.context != null && node.canRequestFocus) {
        _returnFocus = null;
        node.requestFocus();
      } else {
        _returnFocus = null;
        if (_sheetFocus.hasPrimaryFocus) _sheetFocus.unfocus();
      }
    }

    if (node.context != null && node.canRequestFocus) {
      restore();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => restore());
    }
  }

  void _settle(int open, [double velocity = 0]) {
    if (open > 0 && target == 0) _focusSheet();
    _clearPointers();
    setState(() => target = open);
    final end = open.toDouble();
    void finish() {
      if (!mounted || target != open) return;
      if (open < 2 && queue.hasClients) queue.jumpTo(0);
      if (open == 0) _restoreFocus();
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      motion.value = end;
      finish();
      return;
    }
    motion
        .animateWith(SpringSimulation(_sheetSpring, motion.value, end, velocity, snapToEnd: true))
        .then((_) => finish());
  }

  void _openDetail(bool words) {
    setState(() => lyricsRequested = words);
    _settle(2);
  }

  void _handleBack() => _settle(target == 2 || (dragging && motion.value > 1) ? 1 : 0);

  void _dragUpdate(double dy) {
    final px =
        _distance * motion.value.clamp(0.0, 1.0) + _range * math.max(0, motion.value - 1) - dy;
    motion.value = px <= _distance ? px / _distance : 1 + (px - _distance) / _range;
  }

  void _dragRelease(double velocity) {
    final pos = motion.value;
    final fling = velocity.abs() > 460;
    // A stationary catch resumes its spring. A short flick still has velocity.
    if (_holdPointer != null && !fling) return _settle(target);
    // A short flick from rest crosses the nearest detent. A long drag
    // arriving just shy of a detent should not skip it.
    final from = (pos - target).abs() < .065 ? target.toDouble() : pos;
    final stop = fling ? (velocity < 0 ? from.floor() + 1 : from.ceil() - 1) : pos.round();
    _settle(stop.clamp(0, _maxDetent), (-velocity / (pos > 1 ? _range : _distance)).clamp(-3, 3));
  }

  void _onBodyPointerMove(PointerMoveEvent event) {
    final tracker = _bodyPointers[event.pointer];
    if (tracker == null) return;
    tracker.addPosition(event.timeStamp, event.position);
    _bodyMove = event;
    if (_pullPointer == event.pointer) _dragUpdate(event.delta.dy);
  }

  void _endBodyPull(PointerEvent event) {
    final tracker = _bodyPointers.remove(event.pointer);
    if (_bodyMove?.pointer == event.pointer) _bodyMove = null;
    if (_pullPointer != event.pointer) return;
    _pullPointer = null;
    final velocity = tracker?.getVelocity().pixelsPerSecond.dy ?? 0;
    if (event is PointerCancelEvent) {
      _settle(target);
    } else {
      _dragRelease(velocity);
    }
  }

  // The scrollable owns the gesture until a real finger pulls past
  // its leading edge. Keep tracking above the lists as they disappear.
  Widget _wrapDetailBody({required bool active, required Widget child}) => Listener(
    onPointerDown: (event) {
      if (!active || dragging) return;
      _bodyPointers[event.pointer] = VelocityTracker.withKind(event.kind)
        ..addPosition(event.timeStamp, event.position);
    },
    child: NotificationListener<OverscrollNotification>(
      onNotification: (notification) {
        final details = notification.dragDetails;
        final move = _bodyMove;
        if (details != null &&
            notification.overscroll < 0 &&
            move != null &&
            move.position == details.globalPosition &&
            !dragging) {
          _holdPointer = null;
          setState(() => _pullPointer = move.pointer);
          motion.stop();
          _dragUpdate(-notification.overscroll);
        }
        return false;
      },
      child: child,
    ),
  );

  Widget _wrapSheetGesture({required _DragSurface owner, bool tapToOpen = false, Widget? child}) =>
      Listener(
        onPointerDown: (event) {
          if (!dragging) _sheetPointer = event.pointer;
          if (motion.isAnimating && _bodyPointers.isEmpty && _holdPointer == null && !dragging) {
            _holdPointer = event.pointer;
            motion.stop();
          }
        },
        onPointerMove: (event) {
          if (!dragging) _sheetPointer = event.pointer;
        },
        onPointerCancel: (event) {
          if ((_sheetDragOwner == owner && _sheetPointer == event.pointer) ||
              _holdPointer == event.pointer) {
            _settle(target);
          }
        },
        onPointerUp: (event) {
          if (!dragging && _holdPointer == event.pointer) {
            _holdPointer = null;
            if (motion.value != target) _settle(target);
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: tapToOpen ? () => _settle(1) : null,
          onVerticalDragStart: (_) {
            if (_bodyPointers.isNotEmpty || dragging) return;
            if (_holdPointer != _sheetPointer) _holdPointer = null;
            if (target == 0) _focusSheet();
            setState(() => _sheetDragOwner = owner);
            motion.stop();
            if (motion.value <= 1 && target != 2) lyricsRequested = false;
          },
          onVerticalDragUpdate: (details) {
            if (_sheetDragOwner == owner) {
              _holdPointer = null;
              _dragUpdate(details.delta.dy);
            }
          },
          onVerticalDragCancel: () {
            if (_sheetDragOwner == owner) _settle(target);
          },
          onVerticalDragEnd: (details) {
            if (_sheetDragOwner == owner) _dragRelease(details.velocity.pixelsPerSecond.dy);
          },
          child: child,
        ),
      );

  Widget _buildHomeLayer(Widget home, double height, double fullHeight, double p) => Positioned(
    left: 0,
    right: 0,
    top: 0,
    height: height,
    child: ClipRect(
      child: OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: fullHeight,
        maxHeight: fullHeight,
        child: ExcludeSemantics(
          excluding: p != 0,
          child: IgnorePointer(
            ignoring: p != 0,
            child: TickerMode(
              enabled: p == 0,
              child: SnapshotWidget(
                mode: SnapshotMode.permissive,
                controller: frozen,
                child: ExcludeFocus(
                  excluding: _playerOpen,
                  child: RepaintBoundary(child: home),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _buildLyricsList(
    List<String> lines,
    TextTheme text,
    double words, {
    required bool short,
    required bool active,
  }) => _wrapDetailBody(
    active: active,
    child: ListView(
      primary: false,
      physics: !active || dragging ? const NeverScrollableScrollPhysics() : _detailScrollPhysics,
      padding: EdgeInsets.zero,
      children: [
        for (final (i, line) in lines.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Text(
              line,
              style: text.headlineSmall!.copyWith(
                height: 1.08,
                fontSize: short ? 24 : (i == 2 ? 34 : 29),
                fontWeight: i == 2 ? FontWeight.w800 : FontWeight.w600,
                color: Colors.white.withValues(
                  alpha:
                      (i == 2 ? 1.0 : .75) *
                      Curves.easeInOut.transform(
                        ((words - .55 - .24 * i / (lines.length - 1)) / .21).clamp(0, 1),
                      ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _buildQueueRow(Track track, int index, int count, ThemeData theme, Strings strings) {
    // A heading tap can move the detent before the next build gates the rows.
    final detent = target;
    VoidCallback? whenSettled(VoidCallback? command) => command == null
        ? null
        : () {
            if (_rowsSettled && target == detent) command();
          };

    final first = index == 0;
    final text = theme.textTheme;
    return Padding(
      padding: EdgeInsets.only(bottom: first ? 8 : 3),
      child: Material(
        color: theme.colorScheme.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(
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
                    borderRadius: BorderRadius.circular(first ? 20 : 16),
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
                  IconButton(
                    tooltip: _favoriteTooltip(track.liked, strings),
                    onPressed: whenSettled(widget.favorite(track)),
                    icon: Icon(_favoriteIcon(track.liked)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQueueHeading(Strings strings, TextTheme text, double q) => Semantics(
    container: true,
    button: true,
    expanded: q > .5,
    child: InkWell(
      onTap: () => q > .5 ? _settle(1) : _openDetail(false),
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            Flexible(child: _singleLine(strings.coming, text.headlineSmall)),
            const SizedBox(width: 6),
            Transform.scale(
              scaleY: math.cos(math.pi * q),
              child: const Icon(Icons.keyboard_arrow_up_rounded),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final track = widget.current;
    final media = MediaQuery.of(context);
    final Size(width: w, height: h) = media.size;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;
    final text = theme.textTheme;
    final large = media.textScaler.scale(16) / 16;
    final bar = math.max(68.0, 12 + 29 * 1.16 * large + 2);
    final host = CompactShell(
      key: homeKey,
      onPlayerBack: () {
        if (!_playerOpen) return false;
        _handleBack();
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

    final strings = Strings.of(context);
    final dark = theme.brightness == Brightness.dark;
    final reduced = media.disableAnimations;
    final surface = dark ? colors.surfaceContainerHigh : colors.surface;
    final headerBg = colors.primary.withValues(alpha: .77);
    final rows = widget.tracks;
    final index = _currentIndex;
    final remaining = index < 0 ? 0 : rows.length - 1;
    Track relativeTrack(int offset) => rows[(index + offset) % rows.length];
    final cover = track.artworkAsset == null
        ? ColoredBox(color: colors.outline)
        : Image.asset(track.artworkAsset!, fit: BoxFit.cover, excludeFromSemantics: true);

    final EdgeInsets(left: start, top: topInset, right: trailing, bottom: bottomPadding) =
        media.padding;
    final safe = topInset + 6;
    final end = h - bottomPadding;
    final restingTop = end - 56 - bar;
    final available = w - start - trailing;
    // Keep artwork and transport side by side when stacking would obscure the queue.
    final split = available >= 520 && h - media.padding.vertical < 520;
    final divide = split ? start + math.min(available * .48, available - 282) : start;
    final artEnd = split ? divide : w;
    final artPadding = split ? w - divide : trailing;
    final short = h - media.padding.vertical < 690 || large > 1.45;
    final inset = split ? 0.0 : math.min(safe + 76, math.max(0.0, end - 600));
    final factor = math.min(large, 1.22);
    final stampStyle = text.bodyMedium!;
    final stampHeight = media.textScaler.scale(stampStyle.fontSize!) * stampStyle.height!;
    final baseSliderOffset = short ? 38.0 : 51.0;
    // Preserve the gap below the 48 dp Material slider at large text sizes.
    final baseActionOffset = math.max(
      short ? 117.0 : 128.0,
      baseSliderOffset + 48 + stampHeight.ceil() + 8,
    );
    // Let the next title peek through the bottom fade when there is room.
    final headingOffset = split ? 50.0 : (short ? 58.0 : 56.0);
    const rowOffset = 54.0;
    final peek = kDebugMode && !short && remaining > 1;
    final previewHeight = peek ? 72.0 + 8 + 40 : 72.0;
    final previewBottom = peek ? end : end - 12;
    final stackedRest = !kDebugMode
        ? end - baseActionOffset - 10
        : previewBottom -
              baseActionOffset -
              headingOffset -
              (short ? 48 : rowOffset + previewHeight);
    // Compact vertical layout when stacking cannot separate artwork, controls and queue.
    final compactStack = !split && kDebugMode && stackedRest < safe + 72 + 88 * factor;
    // At the lyrics detent a compact title sits only 24 dp below the panel.
    // Keep the queue available if a resize leaves no room for any lines.
    final splitTitleY = end - 62 * factor;
    final lyricsClearance = split ? 116.0 : 152.0;
    final canShowLyrics = !compactStack && (!split || splitTitleY > safe + lyricsClearance);
    final lyrics = canShowLyrics && lyricsRequested;
    bool lyricsDocked() => lyrics && motion.value - 1 >= .36;
    final compactMinRest = safe + 48 + 32.0;
    final compactSliderOffset = math.max(
      20.0,
      math.min(32.0, end - compactMinRest - 48 - stampHeight.ceil() - 4 - 50),
    );
    final sliderOffset = compactStack ? compactSliderOffset : baseSliderOffset;
    final actionOffset = compactStack
        ? math.max(104.0, sliderOffset + 48 + stampHeight.ceil() + 4)
        : baseActionOffset;
    final splitRest = !kDebugMode
        ? (safe + end - actionOffset) / 2
        : math.max(safe + 40, (safe + end - actionOffset - headingOffset - 10) / 2);
    final compactMaxRest = end - actionOffset - 50.0;
    final rest = split
        ? splitRest
        : compactStack
        ? (compactMaxRest >= compactMinRest
              ? math.min(compactMaxRest, (compactMinRest + compactMaxRest) / 2)
              : math.min(compactMaxRest, compactMinRest))
        : stackedRest;
    final inlineHeading =
        kDebugMode && (compactStack || (split && rest + actionOffset + headingOffset + 48 > end));
    final normalQueueTop =
        safe + 202 + actionOffset + (short ? headingOffset : 0) + rowOffset + (short ? 0 : 6);
    final compactQueue = !split && kDebugMode && (compactStack || end - normalQueueTop < 140);
    _distance = math.max(1.0, restingTop - inset);
    _range = math.max(180.0, rest - safe - 202);

    Widget trackChange(Widget child) => AnimatedSwitcher(
      duration: reduced ? Duration.zero : Durations.medium2,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.center,
        children: [
          for (final child in previousChildren)
            ExcludeSemantics(key: child.key, excluding: true, child: child),
          if (currentChild != null)
            ExcludeSemantics(key: currentChild.key, excluding: false, child: currentChild),
        ],
      ),
      child: KeyedSubtree(key: ValueKey(track.id), child: child),
    );

    Widget trackToggle(String tooltip, Set<String> set, IconData on, IconData off) => IconButton(
      tooltip: tooltip,
      color: colors.onPrimary,
      onPressed: () => setState(() {
        if (!set.remove(track.id)) set.add(track.id);
      }),
      icon: Icon(set.contains(track.id) ? on : off),
    );

    Widget action(
      String label,
      IconData icon,
      VoidCallback onPressed, {
      bool? active,
      bool header = false,
      double corner = 24,
    }) {
      final selected = active == true;
      return IconButton.filled(
        tooltip: label,
        isSelected: active,
        onPressed: onPressed,
        style: _pressShapeStyle(
          IconButton.styleFrom(
            fixedSize: const Size.square(48),
            backgroundColor: selected
                ? colors.primary
                : header
                ? headerBg
                : surface,
            foregroundColor: selected || header ? colors.onPrimary : colors.primary,
          ),
          reduced: reduced,
          duration: const Duration(milliseconds: 150),
          restingRadius: selected ? 17 : corner,
          pressedRadius: 11,
        ),
        icon: Icon(icon),
      );
    }

    final coverChild = trackChange(SizedBox.expand(child: cover));
    final headerCollapse = action(
      strings.collapse,
      Icons.keyboard_arrow_down_rounded,
      _handleBack,
      header: true,
    );
    final headerTrackToggles = kDebugMode
        ? DecoratedBox(
            decoration: BoxDecoration(color: headerBg, borderRadius: BorderRadius.circular(26)),
            child: Row(
              children: [
                trackToggle(
                  strings.addToPlaylist,
                  listed,
                  Icons.playlist_add_check_rounded,
                  Icons.playlist_add_rounded,
                ),
                trackToggle(
                  strings.download,
                  saved,
                  Icons.download_done_rounded,
                  Icons.download_rounded,
                ),
              ],
            ),
          )
        : null;
    final transportChild = _wrapSheetGesture(
      owner: .transport,
      child: TransportGroup(
        previousIdentity: remaining == 0 ? null : (_selection, relativeTrack(-1).id),
        nextIdentity: remaining == 0 ? null : (_selection, relativeTrack(1).id),
        previous: remaining == 0 ? null : widget.play(relativeTrack(-1)),
        next: remaining == 0 ? null : widget.play(relativeTrack(1)),
        previousLabel: strings.previous,
        nextLabel: strings.next,
      ),
    );
    Widget queueRow(int i) => _buildQueueRow(relativeTrack(i + 1), i, remaining, theme, strings);
    final firstQueueRow = kDebugMode && remaining > 0 ? queueRow(0) : null;
    final nextPreview = peek
        ? ExcludeSemantics(
            child: ExcludeFocus(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _openDetail(false),
                child: IgnorePointer(child: queueRow(1)),
              ),
            ),
          )
        : null;
    final modeActionsChild = kDebugMode
        ? Row(
            children: [
              const Spacer(),
              action(
                strings.shuffle,
                Icons.shuffle_rounded,
                () => setState(() => shuffle = !shuffle),
                active: shuffle,
              ),
              const SizedBox(width: 6),
              action(
                strings.repeatMode,
                Icons.repeat_rounded,
                () => setState(() => repeat = !repeat),
                active: repeat,
                corner: 15,
              ),
            ],
          )
        : null;
    final lyricsChipChild = kDebugMode
        ? FilledButton(
            onPressed: canShowLyrics ? () => lyricsDocked() ? _settle(1) : _openDetail(true) : null,
            style: _pressShapeStyle(
              FilledButton.styleFrom(
                minimumSize: Size.zero,
                fixedSize: Size(short ? 48 : 120, 48),
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
                padding: EdgeInsets.zero,
              ),
              reduced: reduced,
              duration: const Duration(milliseconds: 140),
              restingRadius: 24,
              pressedRadius: 12,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lyrics_outlined, semanticLabel: short ? strings.lyrics : null),
                if (!short) ...[const SizedBox(width: 8), Text(strings.lyrics)],
              ],
            ),
          )
        : null;

    return AnimatedBuilder(
      animation: animation,
      child: host,
      builder: (context, home) {
        final p = motion.value.clamp(0.0, 1.0);
        final q = (motion.value - 1).clamp(0.0, 1.0);
        double mix(double a, double b, [double? t]) => lerpDouble(a, b, t ?? p)!;
        double phase(double a, double b) =>
            Curves.easeInOut.transform(((p - a) / (b - a)).clamp(0, 1));

        final spread = phase(0, .27);
        final transfer = phase(.12, .36);
        final controls = phase(.29, .55);
        final topActions = phase(.52, .92);
        final origin = restingTop + 12 * (1 - Curves.easeOutCubic.transform(entrance.value));
        final top = mix(origin, inset) - inset * q;
        final words = lyrics ? q : 0.0;
        final compactQueueLift = compactQueue && !lyrics ? Curves.easeInOut.transform(q) : 0.0;
        final queueLift = split && !lyrics ? Curves.easeInOut.transform(q) : compactQueueLift;
        final headerMeta = compactStack ? 1.0 : compactQueueLift;
        final controlY = mix(
          mix(origin + bar / 2, rest),
          split
              ? rest
              : lyrics
              ? end - (short ? 126 : 144)
              : compactQueue
              ? safe + 29
              : safe + 202,
          q,
        );
        final right = mix(w - trailing - 92, artEnd, spread);
        final left = mix(start + 14, 0, spread);
        final controlLeft = mix(start, divide, spread) + 14;
        final bottom =
            (split ? mix(origin + bar / 2, h) : mix(controlY, safe + 58, compactQueueLift)) +
            bar / 2 * (1 - spread);
        final panelTop = top + mix(inset > 0 ? 18 : safe, safe, q);
        final radius = mix(24, 38, spread) * (1 - (inset > 0 ? q : phase(.82, 1)));
        final art = Rect.fromLTRB(
          mix(start + 20, 0, spread),
          top + (bar - 56) / 2 * (1 - spread),
          mix(start + 76, right, phase(0, .24)),
          bottom - (bar - 56) / 2 * (1 - spread),
        );
        final titleX = start + mix(86, mix(22, 70, headerMeta), phase(.08, .38));
        final titleY = mix(
          (top + bottom) / 2,
          split
              ? splitTitleY
              : mix(
                  controlY -
                      mix(65, (short ? 88 : 106) * factor, phase(.26, .94)) +
                      q * (short ? 7 : 14),
                  safe + 24,
                  headerMeta,
                ),
          phase(.19, .52),
        );
        final compactFavorite = kDebugMode
            ? mix(w - trailing - 138, w - trailing - 102, compactQueueLift)
            : w - trailing - 42;
        final favoriteX = mix(
          w - trailing - 125,
          mix(w - artPadding - 42, compactFavorite, headerMeta),
          phase(.085, .35),
        );
        final playSize =
            mix(68, compactStack ? 64 : (short ? 84 : 98), phase(.25, .94)) -
            (compactQueue && !lyrics
                ? (compactStack ? 6 : 26) * compactQueueLift
                : q * (compactStack ? 6 : 14));
        final playX = mix(
          w - trailing - 48,
          mix(w - trailing - 64, w - trailing - 43, compactQueueLift),
          phase(.29, .80),
        );
        final titleSize = mix(mix(42, 30, q), 22, headerMeta);
        final frame = BorderRadius.vertical(
          top: Radius.circular(radius),
          bottom: Radius.circular(mix(24, 36, spread)),
        );
        final enabled = !dragging && (p == 1 || (target == 1 && top - inset < .5));
        final actionTop = controlY + actionOffset;
        // Exchange the two action slots through a fade. Keep the controls
        // and metadata clear, even during a slow reversal.
        final docked = lyricsDocked();
        final emphasis = Curves.easeOut.transform(
          (docked ? (words - .36) / .64 : 1 - words / .36).clamp(0, 1),
        );
        final lyricsTop = docked ? panelTop : actionTop;
        final lift = lyrics || short ? 0.0 : Curves.easeInOut.transform(q);
        final restingHeadingTop = actionTop + (inlineHeading ? 0.0 : headingOffset * (1 - lift));
        final liftedHeadingTop = compactQueue ? safe + 60.0 : controlY + 46.0;
        final headingTop = mix(restingHeadingTop, liftedHeadingTop, queueLift);
        final headingRamp = inlineHeading
            ? math.min(6.0, math.max(1.0, end - rest - actionOffset - 48))
            : (split ? 6.0 : (short ? 12.0 : 24.0));
        final headingVisibility = Curves.easeInOut.transform(
          ((end - headingTop - 48) / headingRamp).clamp(0, 1),
        );
        final queueTop = headingTop + mix(rowOffset, 50.0, compactQueueLift) + 6 * lift;
        final inlineClear = inlineHeading
            ? 1 - Curves.easeOut.transform(((queueLift - .45) / .55).clamp(0, 1))
            : 0.0;
        final showTimeline = transfer > 0 && queueLift < .3;
        final rowsReady = enabled && _rowsSettled;
        final titleWidth = math.max(1.0, favoriteX - 32 - titleX);
        final artEdge = ((art.right - titleX) / titleWidth).clamp(0.0, 1.0);
        final backdropHeight = p < .27 ? h : top + radius;

        Widget metadataSide(bool light, double fraction) => ClipRect(
          child: Align(
            alignment: light ? Alignment.centerLeft : Alignment.centerRight,
            widthFactor: fraction,
            child: SizedBox(
              width: titleWidth,
              child: trackChange(
                Align(
                  alignment: Alignment.centerLeft,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: mix(2, mix(4, 2, headerMeta)),
                    children: [
                      _singleLine(
                        track.title,
                        text.titleMedium!.copyWith(
                          fontSize: mix(16, titleSize * factor / large, phase(.16, .97)),
                          letterSpacing: mix(-.15, mix(-1.7, -.6, headerMeta)),
                          fontWeight: FontWeight.lerp(FontWeight.w600, FontWeight.w700, p),
                          color: light ? Colors.white : colors.primary,
                        ),
                      ),
                      _singleLine(
                        track.artist,
                        text.bodyMedium!.copyWith(
                          fontSize: mix(13, mix(18, 13, headerMeta) * factor / large),
                          color: light
                              ? Colors.white.withValues(alpha: .85)
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        final layers = <Widget>[
          // 1. Background home shell and scrims.
          _buildHomeLayer(home!, backdropHeight, h, p),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: backdropHeight,
            child: IgnorePointer(
              child: ColoredBox(color: Colors.black.withValues(alpha: .78 * phase(0, .88))),
            ),
          ),
          Positioned(
            top: split ? top : bottom - 36,
            bottom: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: ColoredBox(color: canvas.withValues(alpha: phase(.01, .16))),
            ),
          ),

          // 2. Sheet surface, artwork, and dual-tone metadata.
          Positioned(
            left: left,
            top: top,
            width: right - left,
            height: bottom - top,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(
                  borderRadius: frame,
                  side: playerEdge(colors, 1 - spread),
                ),
                color: colors.surfaceContainer.withValues(alpha: 1 - phase(.24, .27)),
              ),
            ),
          ),
          Positioned.fromRect(
            rect: art,
            child: ClipRSuperellipse(
              borderRadius: frame
                  .subtract(BorderRadius.circular(6 * (1 - spread)))
                  .resolve(TextDirection.ltr),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  coverChild,
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: .32 * phase(.46, 1) + words * .34),
                          Colors.black.withValues(
                            alpha:
                                .59 * phase(0, .045) * (1 - phase(.26, .65)) +
                                .57 * q +
                                words * .10,
                          ),
                          Colors.black.withValues(alpha: (.65 + .06 * q) * phase(0, .05)),
                          Colors.black.withValues(alpha: .78 * phase(0, .05)),
                        ],
                        stops: [0, mix(.26, .48, phase(.25, .85)), .74, 1],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: titleX,
            top: titleY - 92,
            width: titleWidth,
            height: 184,
            child: Row(
              children: [
                if (artEdge > 0)
                  ExcludeSemantics(excluding: artEdge < .5, child: metadataSide(true, artEdge)),
                if (artEdge < 1)
                  ExcludeSemantics(
                    excluding: artEdge >= .5,
                    child: metadataSide(false, 1 - artEdge),
                  ),
              ],
            ),
          ),

          // 3. Sheet drag surface, favorite button, and top tap-to-dismiss.
          Positioned(
            left: 0,
            right: 0,
            top: top,
            height: p == 0 ? bar : h - top,
            child: _wrapSheetGesture(
              owner: .sheet,
              tapToOpen: p == 0,
              child: p == 0
                  ? Padding(
                      padding: EdgeInsets.only(left: start + 14, right: w - favoriteX + 24),
                      child: TextButton(
                        focusNode: _openFocus,
                        onPressed: () => _settle(1),
                        child: Semantics(label: strings.openPlayer),
                      ),
                    )
                  : null,
            ),
          ),
          Positioned(
            left: favoriteX - 24,
            top: titleY - 24,
            child: _wrapSheetGesture(
              owner: .favorite,
              child: PressGuard(
                identity: (_selection, track.liked),
                child: IconButton.filled(
                  style: IconButton.styleFrom(
                    animationDuration: Duration.zero,
                    fixedSize: const Size.square(48),
                    backgroundColor: colors.surface.withValues(alpha: phase(.07, .15)),
                    foregroundColor: colors.primary,
                  ),
                  tooltip: _favoriteTooltip(track.liked, strings),
                  onPressed: widget.onLike,
                  icon: Icon(_favoriteIcon(track.liked)),
                ),
              ),
            ),
          ),
          if (p > 0)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: top,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: _handleBack,
              ),
            ),

          // 4. Header bar, grab handle, and debug lyrics list.
          Positioned(
            left: start + 14,
            right: artPadding + 14,
            top: panelTop,
            child: _sheetGate(
              opacity: topActions,
              interactive: enabled,
              child: Row(
                children: [
                  headerCollapse,
                  const Spacer(),
                  if (kDebugMode && !docked)
                    _sheetGate(
                      opacity: emphasis * (1 - compactQueueLift / .4).clamp(0, 1),
                      interactive: words <= 0 && compactQueueLift <= 0,
                      child: headerTrackToggles!,
                    ),
                ],
              ),
            ),
          ),
          if (inset > 0)
            Positioned(
              top: top + 9,
              left: w / 2 - 18,
              child: IgnorePointer(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: .80 * topActions * (1 - q)),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
          if (kDebugMode && words > .55 && titleY > lyricsTop + lyricsClearance)
            Positioned(
              top: lyricsTop + (split ? 56 : 84),
              bottom: h - titleY + (split ? 52 : 68),
              left: start + 22,
              right: artPadding + 22,
              child: _buildLyricsList(
                strings.previewLyrics,
                text,
                words,
                short: short,
                active: q == 1,
              ),
            ),

          // 5. Transport, play button, and timeline.
          Positioned(
            left: controlLeft,
            top: controlY - TransportGroup.height / 2,
            width: TransportGroup.width,
            height: TransportGroup.height,
            child: _sheetGate(
              opacity: controls * (1 - compactQueueLift / .4).clamp(0, 1),
              interactive: enabled && compactQueueLift <= 0,
              child: transportChild,
            ),
          ),
          Positioned(
            key: const ValueKey('playback-control'),
            left: playX - playSize / 2,
            top: controlY - playSize / 2,
            child: Focus(
              focusNode: _sheetFocus,
              skipTraversal: true,
              includeSemantics: false,
              child: _wrapSheetGesture(
                owner: .play,
                child: PlayButton(
                  clock: clock,
                  identity: _selection,
                  diameter: playSize,
                  transfer: transfer,
                  playing: widget.playing,
                  progress: widget.progress,
                  onPressed: widget.onToggle,
                ),
              ),
            ),
          ),
          // The slider can disappear mid-drag. Its vertical recognizer must
          // still receive reversal, release or cancellation at either end.
          if (showTimeline || _sheetDragOwner == .timeline)
            Positioned(
              key: const ValueKey('timeline-layer'),
              top: controlY + mix(34, sliderOffset, transfer),
              left: controlLeft,
              right: trailing + 14,
              child: IgnorePointer(
                ignoring: !enabled,
                child: _wrapSheetGesture(
                  owner: .timeline,
                  child: !showTimeline
                      ? const SizedBox.shrink()
                      : ValueListenableBuilder<Position?>(
                          valueListenable: widget.progress,
                          builder: (_, sample, _) => PlaybackTimeline(
                            key: ValueKey(track.id),
                            seekEpoch: widget.seekEpoch,
                            sample: sample,
                            clock: clock,
                            onSeek: widget.onSeek,
                            transfer: transfer * (1 - queueLift / .3),
                            labels: controls * (1 - queueLift / .3),
                            origin: playX - (w + controlLeft - 14 - trailing) / 2,
                          ),
                        ),
                ),
              ),
            ),

          // 6. Debug queue, mode actions, and bottom edge fade.
          if (kDebugMode && (p > .32 || dragging) && words < .35)
            Positioned(
              key: const ValueKey('queue-layer'),
              left: controlLeft,
              right: trailing + 14,
              top: headingTop,
              height: math.max(0, h - headingTop),
              child: _sheetGate(
                opacity: headingVisibility * (1 - words / .35),
                interactive: enabled && words <= 0 && headingVisibility > 0,
                child: _wrapSheetGesture(
                  owner: .queue,
                  child: Stack(
                    children: [
                      Positioned(
                        left: 56 * inlineClear,
                        right: inlineHeading ? 110 * inlineClear : (short ? 0 : 120),
                        top: 0,
                        height: 48,
                        child: _buildQueueHeading(strings, text, q),
                      ),
                      Positioned(
                        top: queueTop - headingTop,
                        height: math.max(0, mix(previewBottom, h, q) - queueTop),
                        left: 0,
                        right: 0,
                        child: _wrapDetailBody(
                          active: q == 1,
                          child: ListView.builder(
                            controller: queue,
                            primary: false,
                            physics: q < 1 || dragging
                                ? const NeverScrollableScrollPhysics()
                                : _detailScrollPhysics,
                            padding: EdgeInsets.only(bottom: bottomPadding + 24),
                            itemCount: q > 0 ? remaining : math.min(remaining, short ? 0 : 2),
                            itemBuilder: (_, i) {
                              if (i == 1 && q < 1 && nextPreview != null) return nextPreview;
                              final row = i == 0 && firstQueueRow != null
                                  ? firstQueueRow
                                  : queueRow(i);
                              return ExcludeSemantics(
                                excluding: !rowsReady,
                                child: _sheetGate(opacity: 1, interactive: rowsReady, child: row),
                              );
                            },
                          ),
                        ),
                      ),
                      if (peek || q > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: peek ? bottomPadding * (1 - q) : 0,
                          height: peek ? mix(22, bottomPadding + 12, q) : bottomPadding + 12,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    canvas.withValues(alpha: 0),
                                    peek
                                        ? canvas
                                        : canvas.withValues(
                                            alpha: Curves.easeOut.transform((q * 5).clamp(0, 1)),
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
          if (kDebugMode)
            Positioned(
              left: controlLeft + 4,
              right: trailing + 14,
              top: actionTop,
              child: _sheetGate(
                opacity: controls * (1 - math.max(words, queueLift) / .45).clamp(0, 1),
                interactive: enabled && words <= 0 && queueLift <= 0,
                child: modeActionsChild!,
              ),
            ),
          // 7. System bars, debug lyrics chip, and live status message.
          if (p > .9)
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
          if (kDebugMode && controls > 0 && (lyrics || q < .4))
            Positioned(
              right: docked ? artPadding + 14 : w - controlLeft - (short ? 48 : 120),
              top: lyricsTop,
              child: _sheetGate(
                opacity: controls * (lyrics ? emphasis : 1 - q / .4),
                interactive: enabled && !(q > 0 && q < 1),
                // Do not pass an in-flight tap to the sheet drag recognizer.
                absorb: true,
                child: Transform.scale(
                  alignment: docked ? Alignment.centerRight : Alignment.centerLeft,
                  scale: .80 + .20 * emphasis,
                  child: lyricsChipChild!,
                ),
              ),
            ),
          if (widget.message != null)
            Positioned(
              top: mix(restingTop - 9, math.max(inset * (1 - q), safe) + 60),
              left: start + 16,
              right: trailing + 16,
              child: FractionalTranslation(
                translation: Offset(0, p - 1),
                child: AbsorbPointer(
                  child: Semantics(
                    liveRegion: true,
                    child: Material(
                      color: colors.errorContainer,
                      borderRadius: BorderRadius.circular(16),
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

        // The shell handles a denied pop exactly once, with the player taking priority.
        return PopScope(
          canPop: !_playerOpen,
          child: Material(
            color: canvas,
            child: AbsorbPointer(
              absorbing: dragging,
              child: Listener(
                onPointerMove: _onBodyPointerMove,
                onPointerCancel: _endBodyPull,
                onPointerUp: _endBodyPull,
                child: Stack(fit: StackFit.expand, children: layers),
              ),
            ),
          ),
        );
      },
    );
  }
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
  child: ExcludeFocus(
    excluding: !interactive,
    child: absorb
        ? AbsorbPointer(absorbing: !interactive, child: child)
        : IgnorePointer(ignoring: !interactive, child: child),
  ),
);

ButtonStyle _pressShapeStyle(
  ButtonStyle base, {
  required bool reduced,
  required Duration duration,
  required double restingRadius,
  required double pressedRadius,
}) => base.copyWith(
  animationDuration: reduced ? Duration.zero : duration,
  shape: WidgetStateProperty.resolveWith(
    (states) => RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(
        states.contains(WidgetState.pressed) ? pressedRadius : restingRadius,
      ),
    ),
  ),
);

String _favoriteTooltip(bool liked, Strings strings) =>
    liked ? strings.removeFavorite : strings.addFavorite;

IconData _favoriteIcon(bool liked) =>
    liked ? Icons.favorite_rounded : Icons.favorite_border_rounded;
