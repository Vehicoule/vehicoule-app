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
    this.retryButtonKey,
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
    this.foregroundColor,
    this.edgeFade = true,
  });

  final LyricsResult? lyrics;
  final bool loading;
  final VoidCallback? onRetry;
  final Key? retryButtonKey;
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

  /// Foreground base color for lyric lines and status indicators. Defaults to
  /// [Colors.white] for the full-screen blurred artwork backdrop.
  final Color? foregroundColor;

  /// Whether to apply the soft vertical [ShaderMask] edge fade.
  final bool edgeFade;

  @override
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  static const _fadeTopStop = 0.14;
  static const _fadeBottomStop = 0.84;
  static const _followAlignment = 0.32;
  // Above this many visible lyric lines the pane switches from an eager
  // SingleChildScrollView+Column to a lazy ListView.builder. Short tracks keep
  // the eager path: every line fits within the viewport plus a reasonable
  // cache window, so laziness buys nothing there and the eager path keeps
  // all lines simultaneously findable for semantics/focus. Long tracks (the
  // 120 Hz p95 concern) build only the visible sliver.
  //
  // Note: `cacheExtent`/`scrollCacheExtent` cannot be used to pre-build
  // off-screen lines on the pinned Flutter 3.50.1 Nix build — verified
  // empirically that a plain ListView.builder with
  // `scrollCacheExtent: ScrollCacheExtent.pixels(1000)` still only builds
  // the visible viewport sliver. The hybrid threshold is the reliable
  // mechanism on this toolchain.
  static const _lazyThreshold = 30;
  static const _fadeGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
    stops: [0.0, _fadeTopStop, _fadeBottomStop, 1.0],
  );
  static final _lineBorder = g2Border(BorderRadius.circular(14));
  static final _retryBorder = g2Border(BorderRadius.circular(24));
  static final _splashColor = Colors.white.withValues(alpha: .12);
  static final _highlightColor = Colors.white.withValues(alpha: .08);

  final _scroll = ScrollController();
  final _held = <int>{};
  Timer? _resumeFollowTimer;
  bool _manualScroll = false, _followScheduled = false;

  List<TimedLyric> _timed = const [];
  List<({int timedIndex, TimedLyric lyric})> _visibleTimed = const [];
  Map<int, int> _timedToVisible = const {};
  List<GlobalKey> _lineKeys = const [];
  List<String> _plainLines = const [];

  /// Laid-out heights of built synced lines, used to estimate scroll offsets
  /// for off-screen lines during auto-follow with the lazy list.
  final _lineExtents = <int, double>{};
  double? _lastViewportWidth;

  int _activeIndex = -1;
  int _activeWordIndex = -1;
  bool _hasDuration = false;

  Color get _foreground => widget.foregroundColor ?? Colors.white;

  double get _estimatedLineExtent {
    if (_lineExtents.isNotEmpty) {
      return _lineExtents.values.reduce((a, b) => a + b) / _lineExtents.length;
    }
    final fontSize = widget.short ? 22.0 : 28.0;
    return fontSize * 1.24 + 22.0;
  }

  int get _durationMs => widget.progress.value?.durationMs ?? 0;
  bool get _isSynced => _visibleTimed.isNotEmpty;
  bool get _isPlain => !_isSynced && _plainLines.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _parseLyrics(widget.lyrics);
    _activeIndex = _computeActiveIndex();
    _activeWordIndex = _computeActiveWordIndex();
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
    if (oldWidget.short != widget.short) {
      _lineExtents.clear();
    }

    final lyricsChanged = oldWidget.lyrics != widget.lyrics;
    if (lyricsChanged) {
      _parseLyrics(widget.lyrics);
      _manualScroll = false;
      _resumeFollowTimer?.cancel();
      _resumeFollowTimer = null;
      if (_scroll.hasClients && _scroll.offset != 0) {
        _scroll.jumpTo(0);
      }
    }

    if (oldWidget.clock != widget.clock || oldWidget.progress != widget.progress || lyricsChanged) {
      _activeIndex = _computeActiveIndex();
      _activeWordIndex = _computeActiveWordIndex();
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
    _lineExtents.clear();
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
      _lineKeys = List.generate(visible.length, (_) => GlobalKey());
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

  /// The active word index within the currently active line, or `-1` when no
  /// line is active, the active line carries no word timings, or no word has
  /// started yet at the current playback position.
  int _computeActiveWordIndex() {
    if (_activeIndex < 0 || _activeIndex >= _timed.length) return -1;
    final words = _timed[_activeIndex].words;
    if (words.isEmpty) return -1;
    final posMs = _durationMs > 0
        ? widget.clock.positionMs.round()
        : (widget.progress.value?.positionMs ?? 0);
    return activeWordIndexAt(words, posMs);
  }

  void _syncActiveLine() {
    final next = _computeActiveIndex();
    final lineMoved = next != _activeIndex;
    // When the line itself moved, the word index must be recomputed against
    // the new line; otherwise only re-evaluate words on the same line.
    final nextWord = lineMoved
        ? (next >= 0 && next < _timed.length && _timed[next].words.isNotEmpty
              ? activeWordIndexAt(
                  _timed[next].words,
                  _durationMs > 0
                      ? widget.clock.positionMs.round()
                      : (widget.progress.value?.positionMs ?? 0),
                )
              : -1)
        : _computeActiveWordIndex();
    final wordMoved = nextWord != _activeWordIndex;
    final hasDuration = _durationMs > 0;
    if (!lineMoved && !wordMoved && hasDuration == _hasDuration) return;
    setState(() {
      _activeIndex = next;
      _activeWordIndex = nextWord;
      _hasDuration = hasDuration;
    });
    if (lineMoved) _scheduleFollow();
  }

  double _sumExtents(int from, int to, double fallback) {
    var total = 0.0;
    for (var i = from; i < to; i++) {
      total += _lineExtents[i] ?? fallback;
    }
    return total;
  }

  bool _jumpToEstimatedLine(int visibleIndex) {
    final position = _scroll.position;
    final avg = _estimatedLineExtent;
    final desiredAnchor = position.viewportDimension * _followAlignment;

    // Anchor from the nearest currently-built line when available so jumps
    // converge rapidly even when line heights are heterogeneous or the lazy
    // sliver initially underestimated maxScrollExtent.
    int? nearestIndex;
    RenderObject? nearestRender;
    var bestDistance = 1 << 30;
    for (var i = 0; i < _lineKeys.length; i++) {
      final ctx = _lineKeys[i].currentContext;
      if (ctx == null) continue;
      final dist = (i - visibleIndex).abs();
      if (dist < bestDistance) {
        final ro = ctx.findRenderObject();
        if (ro != null) {
          bestDistance = dist;
          nearestIndex = i;
          nearestRender = ro;
        }
      }
    }

    double estimated;
    if (nearestIndex != null && nearestRender != null) {
      final viewport = RenderAbstractViewport.maybeOf(nearestRender);
      if (viewport != null) {
        final anchorLeading = viewport.getOffsetToReveal(nearestRender, 0).offset;
        final delta = visibleIndex >= nearestIndex
            ? _sumExtents(nearestIndex, visibleIndex, avg)
            : -_sumExtents(visibleIndex, nearestIndex, avg);
        estimated = anchorLeading + delta - desiredAnchor;
      } else {
        final topPadding = math.max(28.0, position.viewportDimension * _fadeTopStop);
        estimated = topPadding + _sumExtents(0, visibleIndex, avg) - desiredAnchor;
      }
    } else {
      final topPadding = math.max(28.0, position.viewportDimension * _fadeTopStop);
      estimated = topPadding + _sumExtents(0, visibleIndex, avg) - desiredAnchor;
    }

    final target = estimated.clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((position.pixels - target).abs() <= 0.5) return false;
    position.jumpTo(target);
    return true;
  }

  void _scheduleFollow() {
    if (!_isSynced || _held.isNotEmpty || _followScheduled || _manualScroll || !widget.settled) {
      return;
    }
    _followScheduled = true;
    final binding = WidgetsBinding.instance;
    var retries = 0;
    void attempt() {
      binding.addPostFrameCallback((_) {
        if (!mounted ||
            !_isSynced ||
            _held.isNotEmpty ||
            _manualScroll ||
            !widget.settled ||
            widget.dragging ||
            !_scroll.hasClients) {
          _followScheduled = false;
          return;
        }
        final visibleIndex = _timedToVisible[_activeIndex];
        if (visibleIndex == null || visibleIndex < 0 || visibleIndex >= _lineKeys.length) {
          _followScheduled = false;
          return;
        }
        final lineContext = _lineKeys[visibleIndex].currentContext;
        if (lineContext == null) {
          // The lazy list has not built the target line yet (it is off-screen).
          // Jump to an estimated offset so the line enters the built range,
          // then retry exact positioning on the next frame.
          if (retries < 6 && _jumpToEstimatedLine(visibleIndex)) {
            retries++;
            binding.ensureVisualUpdate();
            attempt();
          } else {
            _followScheduled = false;
          }
          return;
        }
        _followScheduled = false;
        final render = lineContext.findRenderObject();
        final viewport = render == null ? null : RenderAbstractViewport.maybeOf(render);
        if (viewport == null || render == null) return;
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
    }

    attempt();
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

  Widget _buildScrollPane({
    required Widget Function(double viewportHeight) builder,
    bool withFade = true,
  }) {
    final fade = withFade && widget.edgeFade;
    final content = LayoutBuilder(
      builder: (_, constraints) {
        final viewportHeight = constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
        final EdgeInsets padding;
        if (fade) {
          padding = EdgeInsets.only(
            top: math.max(28.0, viewportHeight * _fadeTopStop),
            bottom: math.max(48.0, viewportHeight * (1.0 - _fadeBottomStop)),
          );
        } else if (withFade) {
          padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 16);
        } else {
          padding = EdgeInsets.zero;
        }
        return SingleChildScrollView(
          key: const ValueKey('lyrics-scroll'),
          controller: _scroll,
          primary: false,
          physics: !widget.settled || widget.dragging
              ? const NeverScrollableScrollPhysics()
              : detailScrollPhysics,
          padding: padding,
          child: builder(viewportHeight),
        );
      },
    );
    if (!fade) return content;
    return ShaderMask(
      shaderCallback: _fadeGradient.createShader,
      blendMode: BlendMode.dstIn,
      child: content,
    );
  }

  /// Lazy scroll pane for long lyric tracks (above [_lazyThreshold] lines).
  /// Only the visible viewport sliver is built, instead of every line upfront.
  ///
  /// The [ShaderMask] `dstIn` edge fade is intentional and preserved when
  /// [SyncedLyricsView.edgeFade] is true: the lyrics pane renders directly over
  /// the blurred cover photo ([_surfaceLayers] in player_sheet.dart applies
  /// `ImageFiltered` blur when lyrics are open, plus a dark gradient scrim).
  /// The perf win comes from the lazy list and per-line [RepaintBoundary], not
  /// from removing the mask.
  Widget _buildLazyScrollPane({
    required int itemCount,
    required Widget Function(BuildContext context, int index) itemBuilder,
  }) {
    final fade = widget.edgeFade;
    final content = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (_lastViewportWidth != null && (_lastViewportWidth! - width).abs() > 0.5) {
          _lineExtents.clear();
        }
        _lastViewportWidth = width;
        final viewportHeight = constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
        final padding = fade
            ? EdgeInsets.only(
                top: math.max(28.0, viewportHeight * _fadeTopStop),
                bottom: math.max(48.0, viewportHeight * (1.0 - _fadeBottomStop)),
              )
            : const EdgeInsets.symmetric(horizontal: 16, vertical: 16);
        return ListView.builder(
          key: const ValueKey('lyrics-scroll'),
          controller: _scroll,
          primary: false,
          addAutomaticKeepAlives: false,
          addRepaintBoundaries: false,
          physics: !widget.settled || widget.dragging
              ? const NeverScrollableScrollPhysics()
              : detailScrollPhysics,
          padding: padding,
          itemCount: itemCount,
          itemBuilder: itemBuilder,
        );
      },
    );
    if (!fade) return content;
    return ShaderMask(
      shaderCallback: _fadeGradient.createShader,
      blendMode: BlendMode.dstIn,
      child: content,
    );
  }

  Widget _buildSyncedPane(BuildContext context) {
    final styleDuration = widget.reduced ? Duration.zero : Durations.short4;
    final count = _visibleTimed.length;
    final lineAlignment = AlignmentDirectional.centerStart.resolve(Directionality.of(context));

    Widget buildLine(int index) =>
        _buildSyncedLine(index, _visibleTimed[index], count, styleDuration, lineAlignment);

    final Widget scrollPane;
    if (count > _lazyThreshold) {
      scrollPane = _buildLazyScrollPane(
        itemCount: count,
        itemBuilder: (context, index) {
          final line = buildLine(index);
          // Record the laid-out extent once per line for off-screen
          // auto-follow offset estimation.
          if (!_lineExtents.containsKey(index)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || index >= _lineKeys.length) return;
              final render = _lineKeys[index].currentContext?.findRenderObject();
              if (render is RenderBox && render.hasSize) {
                _lineExtents[index] = render.size.height;
              }
            });
          }
          // Match the eager Column(crossAxisAlignment: stretch) so each
          // line keeps its full-width tap target.
          return SizedBox(width: double.infinity, child: line);
        },
      );
    } else {
      scrollPane = _buildScrollPane(
        builder: (_) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (var i = 0; i < count; i++) buildLine(i)],
        ),
      );
    }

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
        child: scrollPane,
      ),
    );
  }

  /// Builds word-level [TextSpan] children for the active line when it carries
  /// word timings. Words before the active word are highlighted (near-full
  /// opacity), the active word is emphasized (full opacity, heaviest weight),
  /// and upcoming words are dimmed. Gap text between words inherits the
  /// surrounding [AnimatedDefaultTextStyle]. Returns `null` when word spans
  /// cannot be mapped onto the display text (e.g. out-of-order tags from
  /// adversarial input), in which case the caller falls back to plain text.
  List<TextSpan>? _buildWordSpans(TimedLyric line, Color foreground) {
    final words = line.words;
    if (words.isEmpty) return null;
    final text = line.text;
    final spans = <TextSpan>[];
    var searchFrom = 0;
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      final wordStart = text.indexOf(word.text, searchFrom);
      if (wordStart < 0) return null;
      if (wordStart > searchFrom) {
        spans.add(TextSpan(text: text.substring(searchFrom, wordStart)));
      }
      final TextStyle wordStyle;
      if (i < _activeWordIndex) {
        // Already sung: highlighted at near-full opacity.
        wordStyle = TextStyle(
          color: foreground.withValues(alpha: 0.92),
          fontWeight: FontWeight.w700,
        );
      } else if (i == _activeWordIndex) {
        // Currently sung: full opacity with the heaviest weight.
        wordStyle = TextStyle(color: foreground, fontWeight: FontWeight.w900);
      } else {
        // Not yet sung: dimmed so the karaoke progression stays readable.
        wordStyle = TextStyle(
          color: foreground.withValues(alpha: 0.38),
          fontWeight: FontWeight.w500,
        );
      }
      spans.add(TextSpan(text: word.text, style: wordStyle));
      searchFrom = wordStart + word.text.length;
    }
    if (searchFrom < text.length) {
      spans.add(TextSpan(text: text.substring(searchFrom)));
    }
    return spans;
  }

  Widget _buildSyncedLine(
    int visibleIndex,
    ({int timedIndex, TimedLyric lyric}) entry,
    int count,
    Duration styleDuration,
    Alignment lineAlignment,
  ) {
    final foreground = _foreground;
    final canSeek = widget.settled && !widget.dragging && _hasDuration && widget.onSeek != null;
    final isActive = _activeIndex >= 0 && entry.timedIndex == _activeIndex;
    final isPast = _activeIndex >= 0 && entry.timedIndex < _activeIndex;
    final denom = count > 1 ? count - 1 : 1;
    final reveal = Curves.easeInOut.transform(
      ((widget.words - .22 - .28 * visibleIndex / denom) / .34).clamp(0.0, 1.0),
    );
    final alpha = (isActive ? 1.0 : (isPast ? 0.62 : 0.89)) * reveal;
    final scale = isActive ? 1.0 : (isPast ? 0.92 : 0.96);
    final weight = isActive ? FontWeight.w800 : (isPast ? FontWeight.w500 : FontWeight.w600);

    // Word-level highlighting applies only to the active line when it carries
    // word timings. All other lines keep the existing line-level styling and
    // the plain Text widget so semantics, keys and find.text() stay stable.
    final wordSpans = isActive ? _buildWordSpans(entry.lyric, foreground) : null;
    final Widget lineText = wordSpans != null
        ? Text.rich(TextSpan(children: wordSpans))
        : Text(entry.lyric.text);

    return KeyedSubtree(
      key: _lineKeys[visibleIndex],
      child: RepaintBoundary(
        child: Semantics(
          button: canSeek,
          selected: isActive,
          child: Material(
            type: MaterialType.transparency,
            child: PressGuard(
              identity: (widget.seekEpoch, canSeek),
              child: InkWell(
                onTap: canSeek ? () => _seekToTimedIndex(entry.timedIndex) : null,
                customBorder: _lineBorder,
                splashColor: widget.foregroundColor == null
                    ? _splashColor
                    : foreground.withValues(alpha: .12),
                highlightColor: widget.foregroundColor == null
                    ? _highlightColor
                    : foreground.withValues(alpha: .08),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
                  child: AnimatedScale(
                    alignment: lineAlignment,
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
                        color: foreground.withValues(alpha: alpha),
                      ),
                      child: lineText,
                    ),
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
    final foreground = _foreground;
    final reveal = Curves.easeInOut.transform(((widget.words - .22) / .42).clamp(0.0, 1.0));
    final style = widget.baseStyle.copyWith(
      height: 1.32,
      fontSize: widget.short ? 20 : 24,
      fontWeight: FontWeight.w500,
      color: foreground.withValues(alpha: 0.92 * reveal),
    );
    final count = _plainLines.length;

    Widget buildLine(int index) {
      final line = _plainLines[index];
      return line.isEmpty
          ? SizedBox(height: widget.short ? 14 : 18)
          : RepaintBoundary(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                child: Text(line, style: style),
              ),
            );
    }

    if (count > _lazyThreshold) {
      return _buildLazyScrollPane(
        itemCount: count,
        itemBuilder: (context, index) => SizedBox(width: double.infinity, child: buildLine(index)),
      );
    }
    return _buildScrollPane(
      builder: (_) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (var i = 0; i < count; i++) buildLine(i)],
      ),
    );
  }

  Widget _buildStatusPane(BuildContext context, {required bool loading}) {
    final s = Strings.of(context);
    final foreground = _foreground;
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

    return _buildScrollPane(
      withFade: false,
      builder: (viewportHeight) => ConstrainedBox(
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
                    SizedBox.square(
                      dimension: 28,
                      child: CircularProgressIndicator(strokeWidth: 2.5, color: foreground),
                    )
                  else
                    Icon(icon, size: 32, color: foreground.withValues(alpha: 0.85)),
                  const SizedBox(height: 12),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: widget.baseStyle.copyWith(
                      fontSize: widget.short ? 16 : 18,
                      fontWeight: FontWeight.w600,
                      color: foreground.withValues(alpha: 0.94),
                    ),
                  ),
                  if (canRetry) ...[
                    const SizedBox(height: 16),
                    FilledButton.tonal(
                      key: widget.retryButtonKey,
                      onPressed: widget.settled && !widget.dragging ? widget.onRetry : null,
                      style: FilledButton.styleFrom(
                        backgroundColor: foreground.withValues(alpha: 0.18),
                        foregroundColor: foreground,
                        minimumSize: const Size(88, 48),
                        shape: _retryBorder,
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
  }
}
