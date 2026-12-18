import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../home/edge_fade.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'sheet_controller.dart';
import 'sheet_layout.dart';

Widget buildQueueRowContent({
  required Track track,
  required int index,
  required int count,
  required ThemeData theme,
  required Strings strings,
  VoidCallback? onFavorite,
  bool interactive = true,
  bool favoriteEnabled = true,
}) {
  final first = index == 0;
  final last = index == count - 1;
  const outer = Radius.circular(AppRadius.card - 8);
  const inner = Radius.circular(AppRadius.thumbInner);
  final text = theme.textTheme;
  final colors = theme.colorScheme;
  final favoriteColor = track.liked ? colors.primary : colors.onSurfaceVariant;
  return Padding(
    padding: const EdgeInsets.all(8),
    child: Row(
      spacing: 12,
      children: [
        if (!first && !last)
          Cover(asset: track.artworkAsset, size: 50, radius: AppRadius.thumbInner)
        else
          ClipRSuperellipse(
            borderRadius: BorderRadius.only(
              topLeft: first ? outer : inner,
              bottomLeft: last ? outer : inner,
              topRight: inner,
              bottomRight: inner,
            ),
            child: Cover(asset: track.artworkAsset, size: first ? 56 : 50),
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ellipsizedText(track.title, first ? text.titleLarge : text.titleMedium),
              ellipsizedText(track.artist, text.bodyMedium),
            ],
          ),
        ),
        if (interactive)
          ExpressiveIconButton(
            tooltip: track.liked ? strings.removeFavorite : strings.addFavorite,
            selected: track.liked,
            itemScope: track.id,
            onPressed: onFavorite,
            background: Colors.transparent,
            foreground: favoriteColor,
            icon: const Icon(Icons.favorite_border_rounded),
            selectedIcon: const Icon(Icons.favorite_rounded),
          )
        else
          SizedBox.square(
            dimension: 48,
            child: Center(
              child: Icon(
                track.liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                size: 24,
                color: favoriteEnabled ? favoriteColor : colors.onSurface.withValues(alpha: 0.38),
              ),
            ),
          ),
      ],
    ),
  );
}

Widget buildQueueRow({
  bool interactive = true,
  required Track track,
  required int index,
  required int count,
  required PlayerSheetController controller,
  required Object selection,
  required VoidCallback? Function(Track) play,
  required VoidCallback? Function(Track) favorite,
  required ThemeData theme,
  required Strings strings,
}) {
  // A heading tap can move the detent before the next build gates the rows.
  final detent = controller.target;
  final generation = controller.interactionGeneration;
  VoidCallback? whenSettled(VoidCallback? command) => command == null
      ? null
      : () {
          if (controller.rowsSettled &&
              controller.target == detent &&
              controller.interactionGeneration == generation) {
            command();
          }
        };

  final first = index == 0;
  final last = index == count - 1;
  final card = Material(
    color: theme.colorScheme.surface,
    shape: g2Border(
      BorderRadius.vertical(
        top: Radius.circular(first ? AppRadius.card : AppRadius.groupInner),
        bottom: Radius.circular(last ? AppRadius.card : AppRadius.groupInner),
      ),
    ),
    clipBehavior: Clip.antiAlias,
    child: PressGuard(
      identity: (selection, track.id, track.liked, detent, generation),
      child: Semantics(
        container: true,
        button: true,
        child: InkWell(
          onTap: whenSettled(play(track)),
          child: buildQueueRowContent(
            track: track,
            index: index,
            count: count,
            theme: theme,
            strings: strings,
            onFavorite: whenSettled(favorite(track)),
          ),
        ),
      ),
    ),
  );
  // Keep the gate's repaint boundary inside the tuck so only the clip and
  // fade change as the card crosses the viewport edge.
  final gated = sheetGate(opacity: 1, interactive: interactive, child: card);
  final tucked = EdgeActions(
    header: 0,
    kind: EdgeKind.row,
    first: first,
    last: last,
    radius: AppRadius.card,
    child: gated,
  );
  return Padding(
    padding: last ? EdgeInsets.zero : const EdgeInsets.only(bottom: AppSpace.groupGap),
    child: Builder(builder: (context) => FeedViewport.maybeOf(context) == null ? gated : tucked),
  );
}

/// One cache per PlayerSheet build. Layout still follows every frame, but
/// changing the viewport alone must not replace the sliver's row delegate.
Widget Function(SheetFrame) queueListBuilder({
  required SheetMetrics m,
  required PlayerSheetController controller,
  required Strings strings,
  required Color surface,
  required int remaining,
  required Widget? nextPreview,
  required Widget Function(int index, bool rowsReady) queueRow,
}) {
  (int, bool, bool, bool, int)? previous;
  late ListView list;
  return (f) {
    final rowsReady = f.enabled && controller.rowsSettled && f.words == 0;
    final scrollable = f.q == 1 && f.words == 0 && !controller.dragging;
    final count = f.q > 0 ? remaining : math.min(remaining, m.short ? 0 : 2);
    final preview = f.q < 1 && nextPreview != null;
    final inputs = (count, preview, rowsReady, scrollable, controller.interactionGeneration);
    if (previous == inputs) return list;
    previous = inputs;
    return list = ListView.builder(
      controller: controller.queueScroll,
      primary: false,
      physics: !scrollable ? const NeverScrollableScrollPhysics() : detailScrollPhysics,
      padding: EdgeInsets.only(bottom: m.bottomPadding + 24),
      itemCount: count,
      itemBuilder: (_, i) {
        if (i == 1 && preview) {
          void openQueue() => controller.openDetail(false);
          final exposeOpener = rowsReady && m.hideQueueHeading;
          final openerShape = g2Border(
            BorderRadius.vertical(
              top: const Radius.circular(AppRadius.groupInner),
              bottom: Radius.circular(remaining == 2 ? AppRadius.card : AppRadius.groupInner),
            ),
          );
          return Padding(
            padding: remaining == 2
                ? EdgeInsets.zero
                : const EdgeInsets.only(bottom: AppSpace.groupGap),
            child: ExcludeSemantics(
              excluding: !exposeOpener,
              child: ExcludeFocus(
                excluding: !exposeOpener,
                child: Semantics(
                  container: exposeOpener,
                  button: exposeOpener,
                  label: exposeOpener ? strings.coming : null,
                  child: Material(
                    color: surface,
                    shape: openerShape,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      canRequestFocus: exposeOpener,
                      customBorder: openerShape,
                      onTap: controller.admit(openQueue),
                      child: nextPreview,
                    ),
                  ),
                ),
              ),
            ),
          );
        }
        // Bind the current detent here, not in the static animation child.
        return queueRow(i, rowsReady);
      },
    );
  };
}

class QueuePane extends StatelessWidget {
  const QueuePane({
    super.key,
    required this.m,
    required this.f,
    required this.controller,
    required this.strings,
    required this.text,
    required this.canvas,
    required this.remaining,
    required this.queueList,
  });

  final SheetMetrics m;
  final SheetFrame f;
  final PlayerSheetController controller;
  final Strings strings;
  final TextTheme text;
  final Color canvas;
  final int remaining;
  final Widget Function(SheetFrame) queueList;

  @override
  Widget build(BuildContext context) {
    final queueHeight = math.max(0.0, f.mix(m.previewBottom, m.height, f.q) - f.queueTop);
    final showQueueHeading = remaining > 0 && !m.hideQueueHeading;
    final queueHeadingInteractive =
        showQueueHeading && f.enabled && f.words <= 0 && f.headingVisibility > 0;

    return sheetGate(
      opacity: (f.headingVisibility * (1 - f.words / .35)).clamp(0.0, 1.0),
      interactive: f.enabled && f.words <= 0 && f.headingVisibility > 0,
      child: controller.wrapSheetGesture(
        owner: .queue,
        child: Stack(
          children: [
            if (showQueueHeading)
              Positioned(
                left: 56 * f.inlineClear,
                right: m.inlineHeading ? 110 * f.inlineClear : (m.short ? 0 : 120),
                top: 0,
                height: 48,
                child: sheetGate(
                  opacity: 1,
                  interactive: queueHeadingInteractive,
                  child: Semantics(
                    container: true,
                    button: true,
                    expanded: f.q > .5,
                    child: InkWell(
                      onTap: controller.admit(
                        () => f.q > .5 ? controller.settle(1) : controller.openDetail(false),
                      ),
                      customBorder: g2Border(BorderRadius.circular(24)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            Flexible(child: ellipsizedText(strings.coming, text.headlineSmall)),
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
              height: queueHeight,
              left: 0,
              right: 0,
              child: controller.wrapDetailBody(
                active: f.q == 1 && f.words == 0,
                child: FeedViewport(
                  height: queueHeight,
                  scroll: controller.queueScroll,
                  header: 0,
                  child: queueList(f),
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
    );
  }
}
