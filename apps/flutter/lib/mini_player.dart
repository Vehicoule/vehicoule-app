import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'play_button.dart';
import 'playback.g.dart';
import 'strings.dart';

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({
    super.key,
    required this.title,
    required this.artist,
    this.artwork,
    required this.playing,
    required this.liked,
    required this.progress,
    required this.onToggle,
    required this.onLike,
  });

  final String title;
  final String artist;
  final String? artwork;
  final bool playing;
  final bool liked;
  final ValueListenable<Position?> progress;
  final VoidCallback? onToggle;
  final VoidCallback? onLike;

  static Widget _trackTransition(Widget child, Animation<double> animation) {
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, .12), end: Offset.zero).animate(animation),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 0),
      child: Row(
        spacing: 10,
        children: [
          Expanded(
            child: Material(
              color: colors.surfaceContainer,
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(24)),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 9, 6),
                child: Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : Durations.medium2,
                        switchInCurve: const Interval(.24, 1, curve: Curves.easeOutCubic),
                        switchOutCurve: const Interval(.48, 1, curve: Curves.easeIn),
                        transitionBuilder: _trackTransition,
                        child: Row(
                          key: ValueKey((artwork, title, artist)),
                          spacing: 10,
                          children: [
                            ClipRSuperellipse(
                              borderRadius: BorderRadius.circular(18),
                              child: Cover(asset: artwork, size: 56),
                            ),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 2,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleMedium,
                                  ),
                                  Text(
                                    artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: liked ? strings.removeFavorite : strings.addFavorite,
                      isSelected: liked,
                      onPressed: onLike,
                      icon: const Icon(Icons.favorite_border_rounded),
                      selectedIcon: const Icon(Icons.favorite_rounded),
                    ),
                  ],
                ),
              ),
            ),
          ),
          PlayButton(playing: playing, progress: progress, onPressed: onToggle),
        ],
      ),
    );
  }
}

class Cover extends StatelessWidget {
  const Cover({super.key, required this.asset, required this.size});
  final String? asset;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: asset == null
        ? ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            child: const Icon(Icons.music_note_rounded),
          )
        : Image.asset(
            asset!,
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
          ),
  );
}
