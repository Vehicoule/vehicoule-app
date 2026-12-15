import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode;

import 'cover.dart';
import 'play_button.dart';
import 'playback.g.dart';
import 'playback_clock.dart';
import 'shell.dart';
import 'strings.dart';
import 'theme.dart';
import 'timeline.dart';
import 'transport.dart';

class PlayerSheet extends StatefulWidget {
  const PlayerSheet({
    super.key,
    required this.tracks,
    required this.current,
    required this.playing,
    required this.play,
    required this.favorite,
    required this.progress,
    required this.onToggle,
    required this.onLike,
    this.message,
    this.onSeek,
  });
  final List<Track> tracks;
  final Track? current;
  final bool playing;
  final VoidCallback? Function(Track) play;
  final VoidCallback? Function(Track) favorite;
  final String? message;
  final ValueListenable<Position?> progress;
  final VoidCallback? onToggle;
  final VoidCallback? onLike;
  final ValueChanged<int>? onSeek;
  @override
  State<PlayerSheet> createState() => _PlayerSheetState();
}

class _PlayerSheetState extends State<PlayerSheet> with TickerProviderStateMixin {
  late final motion = AnimationController(vsync: this, upperBound: kDebugMode ? 2 : 1);
  late final entrance = AnimationController(vsync: this, value: 1, duration: Durations.medium2);
  late final animation = Listenable.merge([motion, entrance]);
  final frozen = SnapshotController();
  @override
  void initState() {
    super.initState();
    motion.addListener(() {
      frozen.allowSnapshotting = motion.value > 0;
    });
  }

  late final clock = PlaybackClock(
    vsync: this,
    progress: widget.progress,
    active: widget.current != null && widget.playing && widget.onToggle != null,
    trackId: widget.current?.id,
  );
  final homeKey = GlobalKey();
  final FocusNode sheetFocus = FocusNode(debugLabel: 'PlayerSheet', skipTraversal: true);
  FocusNode? returnFocus;
  int target = 0;
  int? bodyPointer;
  VelocityTracker? velocityTracker;
  bool pulling = false;

  bool lyrics = false, dragging = false, repeat = false, shuffle = false;
  final saved = <String>{}, listed = <String>{};
  final queue = ScrollController();
  void resetQueue() {
    if (queue.hasClients) queue.jumpTo(0);
  }

  @override
  void dispose() {
    queue.dispose();
    sheetFocus.dispose();
    frozen.dispose();
    entrance.dispose();
    motion.dispose();
    clock.dispose();
    super.dispose();
  }

  // The first queue row can be visible on the very first frame when
  // animations are disabled. Warm only its thumbnail at the actual size.
  ImageProvider? _upNext;
  void _prepareNextCover() {
    final tracks = widget.tracks;
    final index = tracks.indexWhere((track) => track.id == widget.current?.id);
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
      active: widget.current != null && widget.playing && widget.onToggle != null,
      reduced: MediaQuery.disableAnimationsOf(context),
      trackId: widget.current?.id,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prepareNextCover();
    _syncClock();
  }

  @override
  void didUpdateWidget(PlayerSheet old) {
    super.didUpdateWidget(old);
    _prepareNextCover();
    if (old.current == null && widget.current != null && !MediaQuery.disableAnimationsOf(context)) {
      entrance.forward(from: 0);
    }
    if (widget.current == null) {
      target = 0;
      dragging = pulling = false;
      bodyPointer = null;
      velocityTracker = null;
      motion.reset();
      restoreFocus();
    }

    _syncClock();
  }

  void focusSheet() {
    if (returnFocus == null) {
      final current = FocusManager.instance.primaryFocus;
      if (current != null && current != sheetFocus && current.context != null) {
        returnFocus = current;
      }
    }
    sheetFocus.requestFocus();
  }

  void restoreFocus() {
    final node = returnFocus;
    returnFocus = null;
    if (node == null) {
      if (sheetFocus.hasPrimaryFocus) sheetFocus.unfocus();
      return;
    }
    void restore() {
      if (mounted && node.context != null && node.canRequestFocus) node.requestFocus();
    }

    if (node.canRequestFocus) {
      restore();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => restore());
    }
  }

  void settle(int open, [double velocity = 0]) {
    if (open > 0 && target == 0) focusSheet();
    if (open == 0) restoreFocus();
    setState(() {
      dragging = false;
      target = open;
    });
    final end = open.toDouble();
    pulling = false;
    void finish() {
      if (mounted && target == open && open < 2) resetQueue();
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      motion.value = end;
      finish();
      return;
    }
    motion
        .animateWith(
          SpringSimulation(
            const SpringDescription(mass: 1, stiffness: 252, damping: 31),
            motion.value,
            end,
            velocity,
            snapToEnd: true,
          ),
        )
        .then((_) => finish());
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.current;
    final media = MediaQuery.of(context), w = media.size.width, h = media.size.height;
    final theme = Theme.of(context),
        c = theme.colorScheme,
        canvas = theme.scaffoldBackgroundColor,
        text = theme.textTheme;
    final s = Strings.of(context);
    final large = media.textScaler.scale(16) / 16;
    final bar = math.max(68.0, 12 + 29 * 1.16 * large + 2);
    final restingTop = h - media.padding.bottom - 56 - bar;
    final host = CompactShell(
      key: homeKey,
      playerOpen: () => motion.value > 0,
      tracks: widget.tracks,
      current: widget.current,
      playing: widget.playing,
      play: widget.play,
      favorite: widget.favorite,
      message: widget.message,
      miniPlayer: m == null ? null : SizedBox(height: bar + 9),
    );
    if (m == null) return host;
    final rows = widget.tracks, index = rows.indexWhere((e) => e.id == widget.current?.id);
    final next = [
      if (index >= 0)
        for (int n = 1; n < rows.length; n++) rows[(index + n) % rows.length],
    ];
    Widget queueRow(BuildContext context, int i) {
      final a = next[i];
      return Padding(
        padding: EdgeInsets.only(bottom: i == 0 ? 8 : 3),
        child: Material(
          color: c.surface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(
                i == 0
                    ? 28
                    : i == 1
                    ? 24
                    : 7,
              ),
              bottom: Radius.circular(
                i == 0
                    ? 28
                    : i == next.length - 1
                    ? 24
                    : 7,
              ),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.play(a),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                spacing: 12,
                children: [
                  ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(i == 0 ? 20 : 16),
                    child: Cover(asset: a.artworkAsset, size: i == 0 ? 56 : 50),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          a.title,
                          style: i == 0 ? text.titleLarge : text.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          a.artist,
                          style: text.bodyMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: a.liked ? s.removeFavorite : s.addFavorite,
                    onPressed: widget.favorite(a),
                    icon: Icon(a.liked ? Icons.favorite_rounded : Icons.favorite_border_rounded),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget trackChange(Widget child) => AnimatedSwitcher(
      duration: media.disableAnimations ? Duration.zero : Durations.medium2,
      child: KeyedSubtree(key: ValueKey(m.id), child: child),
    );
    final cover = m.artworkAsset == null
        ? ColoredBox(color: c.outline)
        : Image.asset(m.artworkAsset!, fit: BoxFit.cover, excludeFromSemantics: true);
    final safe = media.padding.top + 6;
    final start = media.padding.left;
    final trailing = media.padding.right;
    final available = w - start - trailing;
    // Keep artwork and transport side by side when stacking would obscure the queue.
    final split = available >= 520 && h - media.padding.vertical < 520;
    final divide = split ? start + math.min(available * .48, available - 282) : start;
    final artEnd = split ? divide : w;
    final short = h - media.padding.vertical < 690 || large > 1.45;
    final inset = split ? 0.0 : math.min(safe + 76, math.max(0.0, h - media.padding.bottom - 600));
    final end = h - media.padding.bottom;
    final sliderOffset = short ? 38.0 : 51.0;
    final stampStyle = text.bodyMedium!;
    final stampHeight = media.textScaler.scale(stampStyle.fontSize!) * stampStyle.height!;
    // Preserve the gap below the 48 dp Material slider at large text sizes.
    final baseOffset = short ? 117.0 : 128.0;
    final actionOffset = math.max(baseOffset, sliderOffset + 48 + stampHeight.ceil() + 8);
    // Reserve a complete next row above the system inset, or only its
    // heading when height or text scaling makes the preview impractical.
    final headingOffset = split
        ? 50.0
        : short
        ? 58.0
        : 56.0;
    const rowOffset = 54.0;
    const previewHeight = 72.0;
    final rest = !kDebugMode
        ? (split ? (safe + end - actionOffset) / 2 : end - actionOffset - 10)
        : split
        ? math.max(safe + 40, (safe + end - actionOffset - headingOffset - 10) / 2)
        : end - actionOffset - headingOffset - (short ? 48 : rowOffset + previewHeight) - 12;
    final distance = math.max(1.0, restingTop - inset);
    final factor = math.min(large, 1.22);
    final id = m.id;
    final dark = theme.brightness == Brightness.dark;
    final surface = dark ? c.surfaceContainerHigh : c.surface;
    void detail(bool words) {
      setState(() {
        lyrics = words;
      });
      settle(2);
    }

    void back() => settle(target == 2 || (dragging && motion.value > 1) ? 1 : 0);
    void toggleSet(Set<String> set) => setState(() {
      if (!set.remove(id)) set.add(id);
    });
    return AnimatedBuilder(
      animation: animation,
      child: host,
      builder: (context, home) {
        final p = motion.value.clamp(0.0, 1.0), q = (motion.value - 1).clamp(0.0, 1.0);
        double mix(double a, double b, [double? t]) => lerpDouble(a, b, t ?? p)!;
        double phase(double a, double b) =>
            Curves.easeInOut.transform(((p - a) / (b - a)).clamp(0, 1));
        final spread = phase(0, .27),
            reveal = phase(.08, .38),
            transfer = phase(.12, .36),
            controls = phase(.29, .55),
            topActions = phase(.52, .92);
        final origin = restingTop + 12 * (1 - Curves.easeOutCubic.transform(entrance.value));
        final top = mix(origin, inset) - inset * q;
        final mid = rest;
        final words = lyrics ? q : 0.0;
        final seam = mix(
          mix(origin + bar / 2, mid),
          split
              ? rest
              : lyrics
              ? end - (short ? 126 : 144)
              : safe + 202,
          q,
        );
        final right = mix(w - trailing - 92, artEnd, spread), left = mix(start + 14, 0, spread);
        final controlLeft = mix(start, divide, spread) + 14;
        final artPadding = split ? w - divide : trailing;
        final queueLift = split && !lyrics ? Curves.easeInOut.transform(q) : 0.0;
        final bottom = (split ? mix(origin + bar / 2, h) : seam) + bar / 2 * (1 - spread);
        final panelTop = top + mix(inset > 0 ? 18 : safe, safe, q);
        final radius = mix(24, 38, spread) * (1 - (inset > 0 ? q : phase(.82, 1)));
        final art = Rect.fromLTRB(
          mix(start + 20, 0, spread),
          top + (bar - 56) / 2 * (1 - spread),
          mix(start + 76, right, phase(0, .24)),
          bottom - (bar - 56) / 2 * (1 - spread),
        );
        final titleX = start + mix(86, 22, reveal);
        final titleY = mix(
          (top + bottom) / 2,
          split
              ? end - 62 * factor
              : seam - mix(65, (short ? 88 : 106) * factor, phase(.26, .94)) + q * (short ? 7 : 14),
          phase(.19, .52),
        );
        final favoriteX = mix(w - trailing - 125, w - artPadding - 42, phase(.085, .35));
        final playSize = mix(68, short ? 84 : 98, phase(.25, .94)) - q * 14;
        final playX = mix(w - trailing - 48, w - trailing - 64, phase(.29, .80));
        final controlY = seam;
        final titleSize = mix(42, 30, q);
        final frame = BorderRadius.vertical(
          top: Radius.circular(radius),
          bottom: Radius.circular(mix(24, 36, spread)),
        );
        final enabled = !dragging && (p == 1 || (target == 1 && top - inset < .5));
        final headerInk = c.onPrimary, headerBg = c.primary.withValues(alpha: .77);
        final actionTop = controlY + actionOffset;
        // Exchange the two action slots through a fade. Keep the controls
        // and metadata clear, even during a slow reversal.
        final docked = words >= .36;
        final exchange = docked ? (words - .36) / .64 : 1 - words / .36;
        final emphasis = Curves.easeOut.transform(exchange.clamp(0, 1));
        final lyricsTop = docked ? panelTop : actionTop;
        final lift = lyrics || short ? 0.0 : Curves.easeInOut.transform(q);
        final headingTop = mix(actionTop + headingOffset * (1 - lift), controlY + 46, queueLift);
        final headingVisibility = Curves.easeInOut.transform(
          ((end - headingTop - 48) /
                  (split
                      ? 6
                      : short
                      ? 12
                      : 24))
              .clamp(0, 1),
        );
        final queueTop = headingTop + rowOffset + 6 * lift;
        final range = math.max(180.0, mid - safe - 202);
        void update(double dy) {
          final px =
              distance * motion.value.clamp(0.0, 1.0) + range * math.max(0, motion.value - 1) - dy;
          motion.value = px <= distance ? px / distance : 1 + (px - distance) / range;
        }

        void release(double dy) {
          final pos = motion.value;
          final fling = dy.abs() > 460;
          // A short flick from rest crosses the nearest detent. A long drag
          // arriving just shy of a detent should not skip it.
          final from = (pos - target).abs() < .065 ? target.toDouble() : pos;
          final stop = fling ? (dy < 0 ? from.floor() + 1 : from.ceil() - 1) : pos.round();
          settle(
            stop.clamp(0, kDebugMode ? 2 : 1),
            (-dy / (pos > 1 ? range : distance)).clamp(-3, 3),
          );
        }

        // The scrollable owns the gesture until a real finger pulls past
        // its leading edge. Keep tracking above the lists as they disappear.
        Widget detailBody(Widget child) => Listener(
          onPointerDown: (e) {
            if (q != 1 || bodyPointer != null) return;
            bodyPointer = e.pointer;
            velocityTracker = VelocityTracker.withKind(e.kind)
              ..addPosition(e.timeStamp, e.position);
          },
          child: NotificationListener<OverscrollNotification>(
            onNotification: (n) {
              if (n.dragDetails != null && n.overscroll < 0 && bodyPointer != null && !dragging) {
                pulling = dragging = true;
                motion.stop();
                update(-n.overscroll);
              }
              return false;
            },
            child: child,
          ),
        );
        void endBody(PointerEvent e) {
          if (e.pointer != bodyPointer) return;
          bodyPointer = null;
          final velocity = velocityTracker?.getVelocity().pixelsPerSecond.dy ?? 0;
          velocityTracker = null;
          if (!pulling) return;
          if (e is PointerCancelEvent) {
            settle(target);
          } else {
            release(velocity);
          }
        }

        Widget sheetGesture([Widget? child]) => Listener(
          onPointerDown: (_) {
            if (motion.isAnimating && bodyPointer == null) motion.stop();
          },
          onPointerCancel: (e) {
            if (bodyPointer == null) settle(target);
          },
          onPointerUp: (_) {
            if (bodyPointer == null && !dragging && motion.value != target) settle(target);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: child == null && p == 0 ? () => settle(1) : null,
            child: child,
            onVerticalDragStart: (_) {
              if (target == 0) focusSheet();
              setState(() => dragging = true);
              motion.stop();
              if (motion.value <= 1 && target != 2) lyrics = false;
            },
            onVerticalDragUpdate: (d) {
              if (dragging) update(d.delta.dy);
            },
            onVerticalDragCancel: () {
              if (dragging) settle(target);
            },
            onVerticalDragEnd: (d) {
              if (dragging) release(d.velocity.pixelsPerSecond.dy);
            },
          ),
        );
        Widget action(
          String label,
          IconData icon,
          VoidCallback on, {
          bool? active,
          bool header = false,
          double? corner,
        }) => IconButton.filled(
          tooltip: label,
          isSelected: active,
          onPressed: on,
          style:
              IconButton.styleFrom(
                fixedSize: const Size.square(48),
                backgroundColor: active == true
                    ? c.primary
                    : header
                    ? headerBg
                    : surface,
                foregroundColor: active == true
                    ? c.onPrimary
                    : header
                    ? headerInk
                    : c.primary,
              ).copyWith(
                animationDuration: media.disableAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                shape: WidgetStateProperty.resolveWith(
                  (states) => RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      states.contains(WidgetState.pressed)
                          ? 11
                          : active == true
                          ? 17
                          : corner ?? 24,
                    ),
                  ),
                ),
              ),
          icon: Icon(icon),
        );
        Widget metadata(bool light) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: mix(2, 4),
          children: [
            Text(
              m.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.titleMedium!.copyWith(
                fontSize: mix(16, titleSize * factor / large, phase(.16, .97)),
                letterSpacing: mix(-.15, -1.7),
                fontWeight: FontWeight.lerp(FontWeight.w600, FontWeight.w700, p),
                color: light ? Colors.white : c.primary,
              ),
            ),
            Text(
              m.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodyMedium!.copyWith(
                fontSize: mix(13, 18 * factor / large),
                color: light ? Colors.white.withValues(alpha: .85) : c.onSurfaceVariant,
              ),
            ),
          ],
        );
        final width = math.max(1.0, favoriteX - 32 - titleX);
        final edge = ((art.right - titleX) / width).clamp(0.0, 1.0);
        Widget side(bool light, double fraction) => ClipRect(
          child: Align(
            alignment: light ? Alignment.centerLeft : Alignment.centerRight,
            widthFactor: fraction,
            child: SizedBox(
              width: width,
              child: trackChange(Align(alignment: Alignment.centerLeft, child: metadata(light))),
            ),
          ),
        );
        return PopScope(
          canPop: p == 0 && target == 0,
          onPopInvokedWithResult: (done, _) {
            if (!done && (motion.value > 0 || target > 0)) back();
          },
          child: Material(
            color: canvas,
            child: AbsorbPointer(
              absorbing: dragging,
              child: Listener(
                onPointerMove: (e) {
                  if (bodyPointer != e.pointer) return;
                  velocityTracker?.addPosition(e.timeStamp, e.position);
                  if (pulling) update(e.delta.dy);
                },
                onPointerCancel: endBody,
                onPointerUp: endBody,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: p < .27 ? h : top + radius,
                      child: ClipRect(
                        child: OverflowBox(
                          alignment: Alignment.topCenter,
                          minHeight: h,
                          maxHeight: h,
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
                                    excluding: target != 0 || dragging,
                                    child: RepaintBoundary(child: home!),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    ...[
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        height: p < .27 ? h : top + radius,
                        child: IgnorePointer(
                          child: ColoredBox(
                            color: Colors.black.withValues(alpha: .78 * phase(0, .88)),
                          ),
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
                    ],
                    Positioned(
                      left: left,
                      top: top,
                      width: right - left,
                      height: bottom - top,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: RoundedSuperellipseBorder(
                            borderRadius: frame,
                            side: playerEdge(c, 1 - spread),
                          ),
                          color: c.surfaceContainer.withValues(alpha: 1 - phase(.24, .27)),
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
                            trackChange(SizedBox.expand(child: cover)),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.black.withValues(
                                      alpha: .32 * phase(.46, 1) + words * .34,
                                    ),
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
                      width: width,
                      height: 184,
                      child: Row(
                        children: [
                          if (edge > 0) side(true, edge),
                          if (edge < 1) side(false, 1 - edge),
                        ],
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: top,
                      height: p == 0 ? bar : h - top,
                      child: sheetGesture(),
                    ),
                    Positioned(
                      left: favoriteX - 24,
                      top: titleY - 24,
                      child: sheetGesture(
                        IconButton.filled(
                          style: IconButton.styleFrom(
                            animationDuration: Duration.zero,
                            fixedSize: const Size.square(48),
                            backgroundColor: c.surface.withValues(alpha: phase(.07, .15)),
                            foregroundColor: c.primary,
                          ),
                          tooltip: m.liked ? s.removeFavorite : s.addFavorite,
                          onPressed: widget.onLike,
                          icon: Icon(
                            m.liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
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
                        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: back),
                      ),
                    Positioned(
                      left: start + 14,
                      right: artPadding + 14,
                      top: panelTop,
                      child: ExcludeFocus(
                        excluding: !enabled,
                        child: IgnorePointer(
                          ignoring: !enabled,
                          child: Opacity(
                            opacity: topActions,
                            child: Row(
                              children: [
                                action(
                                  s.collapse,
                                  Icons.keyboard_arrow_down_rounded,
                                  back,
                                  header: true,
                                ),
                                const Spacer(),
                                if (kDebugMode && !docked)
                                  Opacity(
                                    opacity: emphasis,
                                    child: IgnorePointer(
                                      ignoring: words > 0,
                                      child: ExcludeFocus(
                                        excluding: words > 0,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: headerBg,
                                            borderRadius: BorderRadius.circular(26),
                                          ),
                                          child: Row(
                                            children: [
                                              for (final add in [true, false])
                                                IconButton(
                                                  tooltip: add ? s.addToPlaylist : s.download,
                                                  color: headerInk,
                                                  onPressed: () => toggleSet(add ? listed : saved),
                                                  icon: Icon(
                                                    add
                                                        ? (listed.contains(id)
                                                              ? Icons.playlist_add_check_rounded
                                                              : Icons.playlist_add_rounded)
                                                        : (saved.contains(id)
                                                              ? Icons.download_done_rounded
                                                              : Icons.download_rounded),
                                                  ),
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
                    if (kDebugMode && words > .55 && titleY > lyricsTop + (split ? 116 : 152))
                      Positioned(
                        top: lyricsTop + (split ? 56 : 84),
                        bottom: h - titleY + (split ? 52 : 68),
                        left: start + 22,
                        right: artPadding + 22,
                        child: detailBody(
                          ListView(
                            primary: false,
                            physics: pulling
                                ? const NeverScrollableScrollPhysics()
                                : const ClampingScrollPhysics(
                                    parent: AlwaysScrollableScrollPhysics(),
                                  ),
                            padding: EdgeInsets.zero,
                            children: [
                              for (final (i, l) in s.previewLyrics.indexed)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 18),
                                  child: Text(
                                    l,
                                    style: text.headlineSmall!.copyWith(
                                      height: 1.08,
                                      fontSize: short
                                          ? 24
                                          : i == 2
                                          ? 34
                                          : 29,
                                      fontWeight: i == 2 ? FontWeight.w800 : FontWeight.w600,
                                      color: Colors.white.withValues(
                                        alpha:
                                            (i == 2 ? 1.0 : .75) *
                                            Curves.easeInOut.transform(
                                              ((words -
                                                          .55 -
                                                          .24 * i / (s.previewLyrics.length - 1)) /
                                                      .21)
                                                  .clamp(0, 1),
                                            ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    Positioned(
                      left: controlLeft,
                      top: controlY - 31,
                      width: 149,
                      height: 62,
                      child: ExcludeFocus(
                        excluding: !enabled,
                        child: IgnorePointer(
                          ignoring: !enabled,
                          child: Opacity(
                            opacity: controls,
                            child: sheetGesture(
                              TransportGroup(
                                previous: next.isEmpty ? null : widget.play(next.last),
                                next: next.isEmpty ? null : widget.play(next.first),
                                previousLabel: s.previous,
                                nextLabel: s.next,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      key: const ValueKey('playback-control'),
                      left: playX - playSize / 2,
                      top: controlY - playSize / 2,
                      child: Focus(
                        focusNode: sheetFocus,
                        skipTraversal: true,
                        includeSemantics: false,
                        child: sheetGesture(
                          PlayButton(
                            clock: clock,
                            diameter: playSize,
                            transfer: transfer,
                            playing: widget.playing,
                            progress: widget.progress,
                            onPressed: widget.onToggle,
                          ),
                        ),
                      ),
                    ),
                    if (transfer > 0 && queueLift < .3)
                      Positioned(
                        top: controlY + mix(34, sliderOffset, transfer),
                        left: controlLeft,
                        right: trailing + 14,
                        child: IgnorePointer(
                          ignoring: !enabled,
                          child: ValueListenableBuilder<Position?>(
                            valueListenable: widget.progress,
                            builder: (_, sample, _) => PlaybackTimeline(
                              key: ValueKey((
                                id,
                                sample?.loadId,
                                widget.onSeek != null,
                                sample?.durationMs ?? 0,
                              )),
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
                    if (kDebugMode && (p > .32 || dragging) && words < .35)
                      Positioned(
                        left: controlLeft,
                        right: trailing + 14,
                        top: headingTop,
                        height: math.max(0, h - headingTop),
                        child: Opacity(
                          opacity: headingVisibility * (1 - words / .35),
                          child: ExcludeFocus(
                            excluding: !enabled || words > 0 || headingVisibility == 0,
                            child: IgnorePointer(
                              ignoring: !enabled || words > 0 || headingVisibility == 0,
                              child: sheetGesture(
                                Stack(
                                  children: [
                                    Positioned(
                                      left: 0,
                                      right: short ? 0 : 120,
                                      top: 0,
                                      height: 48,
                                      child: Semantics(
                                        container: true,
                                        button: true,
                                        expanded: q > .5,
                                        child: InkWell(
                                          onTap: () => q > .5 ? settle(1) : detail(false),
                                          borderRadius: BorderRadius.circular(24),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(horizontal: 8),
                                            child: Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    s.coming,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: text.headlineSmall,
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                Transform.scale(
                                                  scaleY: math.cos(math.pi * q),
                                                  child: const Icon(
                                                    Icons.keyboard_arrow_up_rounded,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top: queueTop - headingTop,
                                      height: math.max(0, mix(end - 12, h, q) - queueTop),
                                      left: 0,
                                      right: 0,
                                      child: detailBody(
                                        ListView.builder(
                                          controller: queue,
                                          primary: false,
                                          physics: q < 1 || dragging
                                              ? const NeverScrollableScrollPhysics()
                                              : const ClampingScrollPhysics(
                                                  parent: AlwaysScrollableScrollPhysics(),
                                                ),
                                          padding: EdgeInsets.only(
                                            bottom: media.padding.bottom + 24,
                                          ),
                                          itemCount: q > 0
                                              ? next.length
                                              : math.min(next.length, short ? 0 : 1),
                                          itemBuilder: queueRow,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (kDebugMode)
                      Positioned(
                        left: controlLeft + 4,
                        right: trailing + 14,
                        top: actionTop,
                        child: ExcludeFocus(
                          excluding: !enabled || words > 0 || queueLift > 0,
                          child: IgnorePointer(
                            ignoring: !enabled || words > 0 || queueLift > 0,
                            child: Opacity(
                              opacity:
                                  controls * (1 - math.max(words, queueLift) / .45).clamp(0, 1),
                              child: Row(
                                children: [
                                  const Spacer(),
                                  action(
                                    s.shuffle,
                                    Icons.shuffle_rounded,
                                    () => setState(() => shuffle = !shuffle),
                                    active: shuffle,
                                  ),
                                  const SizedBox(width: 6),
                                  action(
                                    s.repeatMode,
                                    Icons.repeat_rounded,
                                    () => setState(() => repeat = !repeat),
                                    active: repeat,
                                    corner: 15,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (q > 0 && !lyrics)
                      Positioned(
                        left: split ? divide : 0,
                        right: 0,
                        bottom: 0,
                        height: media.padding.bottom + 12,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  canvas.withValues(alpha: 0),
                                  canvas.withValues(
                                    alpha: Curves.easeOut.transform((q * 5).clamp(0, 1)),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (p > .9)
                      IgnorePointer(
                        child: AnnotatedRegion<SystemUiOverlayStyle>(
                          value: SystemUiOverlayStyle.light.copyWith(
                            statusBarColor: Colors.transparent,
                            systemNavigationBarColor: Colors.transparent,
                            systemNavigationBarIconBrightness: theme.brightness == Brightness.dark
                                ? Brightness.light
                                : Brightness.dark,
                          ),
                          child: SizedBox.expand(),
                        ),
                      ),
                    if (kDebugMode && controls > 0 && (lyrics || q < .4))
                      Positioned(
                        right: docked ? artPadding + 14 : w - controlLeft - (short ? 48 : 120),
                        top: lyricsTop,
                        child: Opacity(
                          opacity: controls * (lyrics ? emphasis : 1 - q / .4),
                          child: ExcludeFocus(
                            excluding: !enabled || (q > 0 && q < 1),
                            // Do not pass an in-flight tap to the sheet drag recognizer.
                            child: AbsorbPointer(
                              absorbing: !enabled || (q > 0 && q < 1),
                              child: Transform.scale(
                                alignment: docked ? Alignment.centerRight : Alignment.centerLeft,
                                scale: .80 + .20 * emphasis,
                                child: FilledButton(
                                  onPressed: () => docked ? settle(1) : detail(true),
                                  style:
                                      FilledButton.styleFrom(
                                        minimumSize: Size.zero,
                                        fixedSize: Size(short ? 48 : 120, 48),
                                        backgroundColor: c.primary,
                                        foregroundColor: c.onPrimary,
                                        padding: EdgeInsets.zero,
                                      ).copyWith(
                                        animationDuration: media.disableAnimations
                                            ? Duration.zero
                                            : const Duration(milliseconds: 140),
                                        shape: WidgetStateProperty.resolveWith(
                                          (states) => RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              states.contains(WidgetState.pressed) ? 12 : 24,
                                            ),
                                          ),
                                        ),
                                      ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.lyrics_outlined,
                                        semanticLabel: short ? s.lyrics : null,
                                      ),
                                      if (!short) ...[const SizedBox(width: 8), Text(s.lyrics)],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (p > 0 && widget.message != null)
                      Positioned(
                        top: math.max(top, safe) + 60,
                        left: start + 16,
                        right: trailing + 16,
                        child: IgnorePointer(
                          child: Semantics(
                            liveRegion: true,
                            child: Material(
                              color: c.errorContainer,
                              borderRadius: BorderRadius.circular(16),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(
                                  widget.message!,
                                  textAlign: TextAlign.center,
                                  style: text.bodyMedium!.copyWith(color: c.onErrorContainer),
                                ),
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
        );
      },
    );
  }
}
