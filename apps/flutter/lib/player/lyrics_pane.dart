import 'dart:async' show Timer;
import 'dart:convert' show LineSplitter;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../playback_clock.dart';
import '../strings.dart';
import '../ui/press.dart';
import 'lyrics_timing.dart';
import 'sheet_layout.dart';

/// Lyrics overlay mounted only while lyrics are open or opening.
///
/// Renders synced LRC lines with active tracking, tap-to-seek, soft alpha edge
/// fades, distinct past/active/upcoming hierarchy, and auto-follow suspended
/// briefly during manual scrolling. Falls back to plain text when no timed
/// lines exist, and renders localized loading/instrumental/offline/unavailable/
/// failed states with retry when applicable.
class SyncedLyricsView extends StatefulWidget {
  const SyncedLyricsView({
    super.key,
    required this.lyrics,
    this.loading = false,
    this.onRetry,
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

  final LyricsResult? lyrics;
  final bool loading;
  final VoidCallback? onRetry;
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
  final _held = <int>{};
  Timer? _resumeFollowTimer;
  bool _manualScroll = false, _followScheduled = false;

  List<TimedLyric> _timed = const [];
  List<({int timedIndex, TimedLyric lyric})> _visibleTimed = const [];
  Map<int, int> _timedToVisible = const {};
  List<GlobalKey> _lineKeys = const [];
  List<String> _plainLines = const [];

  int _activeIndex = -1;
  bool _hasDuration = false;

  int get _durationMs => widget.progress.value?.durationMs ?? 0;
  bool get _isSynced => _visibleTimed.isNotEmpty;
  bool get _isPlain => !_isSynced && _plainLines.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _parseLyrics(widget.lyrics);
    _activeIndex = _computeActiveIndex();
    _hasDuration = _durationMs > 0;
    widget.clock.addCoarseListener(_syncActiveLine);
    widget.progress.addListener(_syncActiveLine);
    _scheduleFollow();
  }

  @override
  void didUpdateWidget(SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clock != widget.clock) {
      oldWidget.clock.removeListener(_syncActiveLine);
      widget.clock.addCoarseListener(_syncActiveLine);
    }
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeListener(_syncActiveLine);
      widget.progress.addListener(_syncActiveLine);
    }

    final lyricsChanged = oldWidget.lyrics != widget.lyrics;
    if (lyricsChanged) {
      _parseLyrics(widget.lyrics);
      _manualScroll = false;
      _resumeFollowTimer?.cancel();
      _resumeFollowTimer = null;
    }

    if (oldWidget.clock != widget.clock || oldWidget.progress != widget.progress || lyricsChanged) {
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

  void _parseLyrics(LyricsResult? lyrics) {
    if (lyrics == null || lyrics.status != LyricsStatus.text) {
      _timed = const [];
      _visibleTimed = const [];
      _timedToVisible = const {};
      _lineKeys = const [];
      _plainLines = const [];
      return;
    }

    final synced = lyrics.synced;
    final parsed = synced != null && synced.trim().isNotEmpty
        ? parseTimedLyrics(synced)
        : const <TimedLyric>[];
    final visible = <({int timedIndex, TimedLyric lyric})>[];
    final indexMap = <int, int>{};
    for (var i = 0; i < parsed.length; i++) {
      if (parsed[i].text.isEmpty) continue;
      indexMap[i] = visible.length;
      visible.add((timedIndex: i, lyric: parsed[i]));
    }

    if (visible.isNotEmpty) {
      _timed = parsed;
      _visibleTimed = visible;
      _timedToVisible = indexMap;
      if (_lineKeys.length != visible.length) {
        _lineKeys = List.generate(visible.length, (_) => GlobalKey());
      }
      _plainLines = const [];
      return;
    }

    _timed = const [];
    _visibleTimed = const [];
    _timedToVisible = const {};
    _lineKeys = const [];

    final plain = lyrics.plain;
    if (plain != null && plain.trim().isNotEmpty) {
      final raw = const LineSplitter().convert(plain).map((l) => l.trim()).toList();
      var start = 0;
      while (start < raw.length && raw[start].isEmpty) {
        start++;
      }
      var end = raw.length;
      while (end > start && raw[end - 1].isEmpty) {
        end--;
      }
      _plainLines = raw.sublist(start, end);
    } else {
      _plainLines = const [];
    }
  }

  int _computeActiveIndex() {
    if (!_isSynced) return -1;
    final posMs = _durationMs > 0
        ? widget.clock.positionMs.round()
        : (widget.progress.value?.positionMs ?? 0);
    return activeLyricIndexAt(_timed, posMs);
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
    if (!_isSynced || _held.isNotEmpty || _followScheduled || _manualScroll || !widget.settled) {
      return;
    }
    _followScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _followScheduled = false;
      if (!mounted ||
          !_isSynced ||
          _held.isNotEmpty ||
          _manualScroll ||
          !widget.settled ||
          widget.dragging ||
          !_scroll.hasClients) {
        return;
      }
      final visibleIndex = _timedToVisible[_activeIndex];
      if (visibleIndex == null || visibleIndex < 0 || visibleIndex >= _lineKeys.length) return;
      final lineContext = _lineKeys[visibleIndex].currentContext;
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

  void _seekToTimedIndex(int timedIndex) {
    final durationMs = _durationMs;
    if (durationMs <= 0 || timedIndex < 0 || timedIndex >= _timed.length) return;
    final targetMs = _timed[timedIndex].positionMs.clamp(0, durationMs);
    // Only admission through the shell may change the shared clock, which in
    // turn determines the active line.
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
    if (widget.loading) {
      return _buildStatusPane(context, loading: true);
    }
    if (_isSynced) {
      return _buildSyncedPane(context);
    }
    if (_isPlain) {
      return _buildPlainPane(context);
    }
    return _buildStatusPane(context, loading: false);
  }

  Widget _buildSyncedPane(BuildContext context) {
    final styleDuration = widget.reduced ? Duration.zero : Durations.short4;
    final count = _visibleTimed.length;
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
                    for (var i = 0; i < count; i++)
                      _buildSyncedLine(i, _visibleTimed[i], count, styleDuration),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildSyncedLine(
    int visibleIndex,
    ({int timedIndex, TimedLyric lyric}) entry,
    int count,
    Duration styleDuration,
  ) {
    final canSeek = widget.settled && !widget.dragging && _hasDuration && widget.onSeek != null;
    final isActive = _activeIndex >= 0 && entry.timedIndex == _activeIndex;
    final isPast = _activeIndex >= 0 && entry.timedIndex < _activeIndex;
    final denom = math.max(1, count - 1);
    final reveal = Curves.easeInOut.transform(
      ((widget.words - .22 - .28 * visibleIndex / denom) / .34).clamp(0.0, 1.0),
    );
    final alpha = (isActive ? 1.0 : (isPast ? 0.62 : 0.89)) * reveal;
    final scale = isActive ? 1.0 : (isPast ? 0.92 : 0.96);
    final weight = isActive ? FontWeight.w800 : (isPast ? FontWeight.w500 : FontWeight.w600);

    return KeyedSubtree(
      key: _lineKeys[visibleIndex],
      child: Semantics(
        button: canSeek,
        selected: isActive,
        child: Material(
          type: MaterialType.transparency,
          child: PressGuard(
            identity: (widget.seekEpoch, canSeek),
            child: InkWell(
              onTap: canSeek ? () => _seekToTimedIndex(entry.timedIndex) : null,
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
                    child: Text(entry.lyric.text),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPlainPane(BuildContext context) {
    final reveal = Curves.easeInOut.transform(((widget.words - .22) / .42).clamp(0.0, 1.0));
    final style = widget.baseStyle.copyWith(
      height: 1.32,
      fontSize: widget.short ? 20 : 24,
      fontWeight: FontWeight.w500,
      color: Colors.white.withValues(alpha: 0.92 * reveal),
    );
    return ShaderMask(
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
        stops: [0.0, _fadeTopStop, _fadeBottomStop, 1.0],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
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
                for (final line in _plainLines)
                  if (line.isEmpty)
                    SizedBox(height: widget.short ? 14 : 18)
                  else
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                      child: Text(line, style: style),
                    ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildStatusPane(BuildContext context, {required bool loading}) {
    final s = Strings.of(context);
    final reveal = Curves.easeInOut.transform(((widget.words - .22) / .42).clamp(0.0, 1.0));
    final status = widget.lyrics?.status ?? LyricsStatus.unavailable;

    final IconData icon;
    final String message;
    final bool canRetry;
    if (loading) {
      icon = Icons.lyrics_outlined;
      message = s.loadingLyrics;
      canRetry = false;
    } else {
      switch (status) {
        case LyricsStatus.instrumental:
          icon = Icons.music_note_rounded;
          message = s.lyricsInstrumental;
          canRetry = false;
        case LyricsStatus.offline:
          icon = Icons.cloud_off_rounded;
          message = s.lyricsOffline;
          canRetry = widget.onRetry != null;
        case LyricsStatus.failed:
          icon = Icons.error_outline_rounded;
          message = s.lyricsFailed;
          canRetry = widget.onRetry != null;
        case LyricsStatus.text:
        case LyricsStatus.unavailable:
          icon = Icons.lyrics_outlined;
          message = s.lyricsUnavailable;
          canRetry = false;
      }
    }

    return LayoutBuilder(
      builder: (_, constraints) {
        final viewportHeight = constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
        return SingleChildScrollView(
          key: const ValueKey('lyrics-scroll'),
          controller: _scroll,
          primary: false,
          physics: !widget.settled || widget.dragging
              ? const NeverScrollableScrollPhysics()
              : detailScrollPhysics,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: viewportHeight),
            child: Center(
              child: Opacity(
                opacity: reveal,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (loading)
                        const SizedBox.square(
                          dimension: 28,
                          child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                        )
                      else
                        Icon(icon, size: 32, color: Colors.white.withValues(alpha: 0.85)),
                      const SizedBox(height: 12),
                      Text(
                        message,
                        textAlign: TextAlign.center,
                        style: widget.baseStyle.copyWith(
                          fontSize: widget.short ? 16 : 18,
                          fontWeight: FontWeight.w600,
                          color: Colors.white.withValues(alpha: 0.94),
                        ),
                      ),
                      if (canRetry) ...[
                        const SizedBox(height: 16),
                        FilledButton.tonal(
                          onPressed: widget.settled && !widget.dragging ? widget.onRetry : null,
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.white.withValues(alpha: 0.18),
                            foregroundColor: Colors.white,
                            minimumSize: const Size(88, 48),
                            shape: g2Border(BorderRadius.circular(24)),
                          ),
                          child: Text(s.retry),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
