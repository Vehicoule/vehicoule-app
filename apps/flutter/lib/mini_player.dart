import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'play_button.dart';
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
  final ValueListenable<double> progress;
  final VoidCallback? onToggle;
  final VoidCallback? onLike;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Row(
        spacing: 12,
        children: [
          Expanded(
            child: Material(
              color: colors.surfaceContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: colors.outlineVariant),
              ),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  spacing: 8,
                  children: [
                    Cover(asset: artwork, size: 52),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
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
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(9),
    child: SizedBox.square(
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
    ),
  );
}
