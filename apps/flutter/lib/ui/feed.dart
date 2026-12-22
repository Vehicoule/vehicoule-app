import 'package:flutter/widgets.dart';

import 'text.dart';
import 'tokens.dart';

/// Pixel updates and structural invalidations have different costs. Only the
/// latter require measuring the transform of every retained item.
class FeedMetrics extends ChangeNotifier {
  FeedMetrics(this.scroll, this.onOffset) {
    // ScrollController forwards position notifications across attach/detach.
    // The initial attachment itself need not emit a pixel notification.
    scroll?.addListener(_tick);
    if (onOffset != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (position != null) onOffset?.call(pixels);
      });
    }
  }

  final ScrollController? scroll;
  ValueChanged<double>? onOffset;
  final layout = ValueNotifier<int>(0);
  ScrollPosition? _fallback;
  double _scrollPixels = 0;
  double get scrollPixels => _scrollPixels;

  ScrollPosition? get position => scroll?.positions.firstOrNull ?? _fallback;
  double get pixels {
    final p = position;
    return p != null && p.hasPixels ? p.pixels : 0;
  }

  // Embedded viewports may rely on a primary controller. Register only once,
  // even when many children look through nested horizontal scrollables.
  void bind(BuildContext context) {
    if (scroll != null) return;
    final next = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (next == _fallback) return;
    _fallback?.removeListener(_tick);
    _fallback = next?..addListener(_tick);
  }

  void _tick() {
    // Resolve the shared position once per tick, including after reattachment.
    _scrollPixels = pixels;
    onOffset?.call(_scrollPixels);
    notifyListeners();
  }

  bool handle(ScrollMetricsNotification event) {
    if (event.depth == 0 && event.metrics.axis == Axis.vertical) {
      onOffset?.call(event.metrics.pixels);
      layout.value++;
    }
    return false;
  }

  @override
  void dispose() {
    onOffset = null;
    scroll?.removeListener(_tick);
    _fallback?.removeListener(_tick);
    layout.dispose();
    super.dispose();
  }
}

class FeedScope extends InheritedWidget {
  const FeedScope({super.key, required this.viewport, required this.metrics, required super.child});

  final FeedViewport viewport;
  final FeedMetrics metrics;
  double get header => viewport.header;
  double get width => viewport.width;
  double get gutter => viewport.gutter;
  double get contentWidth => width - 2 * gutter;

  static FeedScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FeedScope>();

  static FeedScope of(BuildContext context) => maybeOf(context)!;

  @override
  bool updateShouldNotify(FeedScope oldWidget) =>
      metrics != oldWidget.metrics ||
      width != oldWidget.width ||
      viewport.height != oldWidget.viewport.height ||
      header != oldWidget.header ||
      gutter != oldWidget.gutter;
}

/// Also usable around an existing scroll view, including the player queue.
class FeedViewport extends StatefulWidget {
  const FeedViewport({
    super.key,
    required this.height,
    this.width = 0,
    this.scroll,
    this.header = 0,
    this.gutter = 0,
    this.onOffset,
    required this.child,
  });

  final double height, width, header, gutter;
  final ScrollController? scroll;
  final ValueChanged<double>? onOffset;
  final Widget child;

  static FeedViewport? maybeOf(BuildContext context) => FeedScope.maybeOf(context)?.viewport;

  @override
  State<FeedViewport> createState() => _FeedViewportState();
}

class _FeedViewportState extends State<FeedViewport> {
  late FeedMetrics metrics = FeedMetrics(widget.scroll, widget.onOffset);

  @override
  void didUpdateWidget(FeedViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scroll != widget.scroll) {
      metrics.dispose();
      metrics = FeedMetrics(widget.scroll, widget.onOffset);
    }
    metrics.onOffset = widget.onOffset;
  }

  @override
  void dispose() {
    metrics.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollMetricsNotification>(
    onNotification: metrics.handle,
    child: NotificationListener<ScrollUpdateNotification>(
      onNotification: (event) {
        if (event.depth == 0 && event.metrics.axis == Axis.vertical && metrics.position == null) {
          widget.onOffset?.call(event.metrics.pixels);
        }
        return false;
      },
      child: FeedScope(viewport: widget, metrics: metrics, child: widget.child),
    ),
  );
}

class Feed extends StatelessWidget {
  const Feed({
    super.key,
    required this.scroll,
    required this.header,
    required this.slivers,
    this.top,
    this.bottom = AppSpace.feedBottom,
    this.onOffset,
    this.physics,
  });

  final ScrollController scroll;
  final double header, bottom;
  final double? top;
  final ValueChanged<double>? onOffset;
  final List<Widget> slivers;
  final ScrollPhysics? physics;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => FeedViewport(
      height: bounds.maxHeight,
      width: bounds.maxWidth,
      gutter: compactGutter(bounds.maxWidth),
      header: header,
      scroll: scroll,
      onOffset: onOffset,
      child: ScrollNotificationObserver(
        child: CustomScrollView(
          controller: scroll,
          physics: physics,
          slivers: [
            if ((top ?? header) > 0) SliverToBoxAdapter(child: SizedBox(height: top ?? header)),
            ...slivers,
            if (bottom > 0) SliverToBoxAdapter(child: SizedBox(height: bottom)),
          ],
        ),
      ),
    ),
  );
}

class FeedInset extends StatelessWidget {
  const FeedInset({super.key, this.top = 0, this.bottom = 0, required this.sliver});

  final double top, bottom;
  final Widget sliver;

  @override
  Widget build(BuildContext context) {
    final gutter = FeedScope.of(context).gutter;
    return SliverPadding(padding: EdgeInsets.fromLTRB(gutter, top, gutter, bottom), sliver: sliver);
  }
}
