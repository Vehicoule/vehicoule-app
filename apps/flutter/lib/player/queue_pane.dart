import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../cover.dart';
import '../playback.g.dart';
import '../strings.dart';
import '../ui/press.dart';
import 'lyrics_pane.dart' show detailScrollPhysics;
import 'sheet_controller.dart';
import 'sheet_layout.dart';

Widget singleLineText(String data, TextStyle? style) =>
    Text(data, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);

Widget sheetGate({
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
  final text = theme.textTheme;
  final colors = theme.colorScheme;
  final favoriteColor = track.liked ? colors.primary : colors.onSurfaceVariant;
  return Padding(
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
              singleLineText(track.title, first ? text.titleLarge : text.titleMedium),
              singleLineText(track.artist, text.bodyMedium),
            ],
          ),
        ),
        if (interactive)
          ExpressiveIconButton(
            tooltip: track.liked ? strings.removeFavorite : strings.addFavorite,
            selected: track.liked,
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
  required Track track,
  required int index,
  required int count,
  required PlayerSheetController controller,
  required Object selection,
  required VoidCallback? Function(Track) play,
  required VoidCallback? Function(Track) favorite,
  required ThemeData theme,
  required Strings strings,
  required double bottomGap,
}) {
  // A heading tap can move the detent before the next build gates the rows.
  final detent = controller.target;
  VoidCallback? whenSettled(VoidCallback? command) => command == null
      ? null
      : () {
          if (controller.rowsSettled && controller.target == detent) command();
        };

  final first = index == 0;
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
        identity: (selection, track.id, track.liked, detent),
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
    required this.nextPreview,
    required this.queueRow,
  });

  final SheetMetrics m;
  final SheetFrame f;
  final PlayerSheetController controller;
  final Strings strings;
  final TextTheme text;
  final Color canvas;
  final int remaining;
  final Widget? nextPreview;
  final Widget Function(int index, double bottomGap) queueRow;

  @override
  Widget build(BuildContext context) {
    final rowsReady = f.enabled && controller.rowsSettled && f.words == 0;
    final showQueueHeading = remaining > 0 && !m.hideQueueHeading;
    final queueHeadingInteractive =
        showQueueHeading && f.enabled && f.words <= 0 && f.headingVisibility > 0;
    final surface = Theme.of(context).colorScheme.surface;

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
                      onTap: () => f.q > .5 ? controller.settle(1) : controller.openDetail(false),
                      customBorder: g2Border(BorderRadius.circular(24)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            Flexible(child: singleLineText(strings.coming, text.headlineSmall)),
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
              child: controller.wrapDetailBody(
                active: f.q == 1 && f.words == 0,
                child: ListView.builder(
                  controller: controller.queueScroll,
                  primary: false,
                  physics: f.q < 1 || f.words > 0 || controller.dragging
                      ? const NeverScrollableScrollPhysics()
                      : detailScrollPhysics,
                  padding: EdgeInsets.only(bottom: m.bottomPadding + 24),
                  itemCount: f.q > 0 ? remaining : math.min(remaining, m.short ? 0 : 2),
                  itemBuilder: (_, i) {
                    if (i == 1 && f.q < 1 && nextPreview != null) {
                      void openQueue() => controller.openDetail(false);
                      final exposeOpener = rowsReady && m.hideQueueHeading;
                      final openerShape = g2Border(
                        BorderRadius.vertical(
                          top: const Radius.circular(24),
                          bottom: Radius.circular(remaining == 2 ? 24 : 7),
                        ),
                      );
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 3),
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
                                  onTap: openQueue,
                                  child: nextPreview,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }
                    // Bind the current detent here, not in the static animation child.
                    final gap = i == 0 ? 8.0 : 3.0;
                    return sheetGate(opacity: 1, interactive: rowsReady, child: queueRow(i, gap));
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
    );
  }
}
