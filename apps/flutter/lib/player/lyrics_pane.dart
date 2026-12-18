import 'dart:async' show Timer;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../playback_clock.dart';
import '../ui/press.dart';
import 'sheet_layout.dart';

/// Synced lyrics overlay mounted only while lyrics are open or opening.
/// Tracks playback progress, supports tap-to-seek, soft alpha edge fades,
/// distinct past/active/upcoming hierarchy, and auto-follow suspended briefly
/// during manual scrolling.
class SyncedLyricsView extends StatefulWidget {
  const SyncedLyricsView({
    super.key,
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
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  static const _fadeTopStop = 0.14;
  static const _fadeBottomStop = 0.84;
  static const _followAlignment = 0.32;

  final _scroll = ScrollController();
  late List<GlobalKey> _lineKeys = List.generate(widget.lines.length, (_) => GlobalKey());
  final _held = <int>{};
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
  void didUpdateWidget(SyncedLyricsView oldWidget) {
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
    if (_held.isNotEmpty || _followScheduled || _manualScroll || !widget.settled) return;
    _followScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _followScheduled = false;
      if (!mounted ||
          _held.isNotEmpty ||
          _manualScroll ||
          !widget.settled ||
          widget.dragging ||
          !_scroll.hasClients) {
        return;
      }
      if (_activeIndex < 0 || _activeIndex >= _lineKeys.length) return;
      final lineContext = _lineKeys[_activeIndex].currentContext;
      final render = lineContext?.findRenderObject();
      final viewport = render == null ? null : RenderAbstractViewport.maybeOf(render);
      if (lineContext == null || viewport == null || render == null) return;
      final position = _scroll.position;
      final viewportDimension = position.viewportDimension;
      final minExtent = position.minScrollExtent;
      final maxExtent = position.maxScrollExtent;
      final leading = viewport.getOffsetToReveal(render, 0).offset;
      final trailing = viewport.getOffsetToReveal(render, 1).offset;
      final topInset = viewportDimension * _fadeTopStop;
      final bottomInset = viewportDimension * (1.0 - _fadeBottomStop);
      final rawClearMin = trailing + bottomInset;
      final rawClearMax = leading - topInset;
      final preferred = viewport
          .getOffsetToReveal(render, _followAlignment)
          .offset
          .clamp(minExtent, maxExtent);
      final offset = _scroll.offset;
      final double target;
      if (rawClearMin <= rawClearMax) {
        final clearMin = rawClearMin.clamp(minExtent, maxExtent);
        final clearMax = rawClearMax.clamp(minExtent, maxExtent);
        if (offset >= clearMin - 0.5 && offset <= clearMax + 0.5) return;
        target = preferred.clamp(clearMin, clearMax);
      } else {
        target = preferred;
      }
      if ((offset - target).abs() <= 0.5) return;
      if (widget.reduced) {
        _scroll.jumpTo(target);
      } else {
        _scroll.animateTo(target, duration: Durations.medium2, curve: Curves.easeOutCubic);
      }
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
    final seek = PlaybackSeek(widget.clock, targetMs);
    widget.onSeek?.call(seek);
    if (!mounted || !seek.admitted) return;
    _resumeFollowTimer?.cancel();
    _resumeFollowTimer = null;
    _manualScroll = false;
    _scheduleFollow();
  }

  void _lift(PointerEvent event) {
    if (!mounted || !_held.remove(event.pointer) || _held.isNotEmpty) return;
    if (_manualScroll) {
      _resumeAfterIdle();
    } else {
      _scheduleFollow();
    }
  }

  void _resumeAfterIdle() {
    _resumeFollowTimer?.cancel();
    if (_held.isNotEmpty || !_scroll.hasClients || _scroll.position.isScrollingNotifier.value) {
      return;
    }
    _resumeFollowTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || _held.isNotEmpty) return;
      _manualScroll = false;
      _scheduleFollow();
    });
  }

  bool _onUserScroll(UserScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification.direction != ScrollDirection.idle) {
      _manualScroll = true;
      _resumeFollowTimer?.cancel();
    } else if (_manualScroll) {
      _resumeAfterIdle();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final styleDuration = widget.reduced ? Duration.zero : Durations.short4;
    final count = widget.lines.length;
    return Listener(
      onPointerDown: (event) {
        if (!mounted) return;
        _held.add(event.pointer);
        _resumeFollowTimer?.cancel();
      },
      onPointerUp: _lift,
      onPointerCancel: _lift,
      child: NotificationListener<UserScrollNotification>(
        onNotification: _onUserScroll,
        child: ShaderMask(
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
            stops: [0.0, _fadeTopStop, _fadeBottomStop, 1.0],
          ).createShader(bounds),
          blendMode: BlendMode.dstIn,
          // The eight fixed demo lines can all be laid out so the active one
          // is reachable even when it starts well outside a short viewport.
          child: LayoutBuilder(
            builder: (_, constraints) {
              final viewportHeight = constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
              final topPad = math.max(28.0, viewportHeight * _fadeTopStop);
              final bottomPad = math.max(48.0, viewportHeight * (1.0 - _fadeBottomStop));
              return SingleChildScrollView(
                key: const ValueKey('lyrics-scroll'),
                controller: _scroll,
                primary: false,
                physics: !widget.settled || widget.dragging
                    ? const NeverScrollableScrollPhysics()
                    : detailScrollPhysics,
                padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, line) in widget.lines.indexed)
                      _buildLine(i, line, count, styleDuration),
                  ],
                ),
              );
            },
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
    final alpha = (isActive ? 1.0 : (isPast ? 0.62 : 0.89)) * reveal;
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
