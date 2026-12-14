import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

bool french(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'fr';

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({
    super.key,
    required this.title,
    required this.artist,
    required this.playing,
    required this.liked,
    required this.progress,
    required this.onToggle,
    required this.onLike,
  });

  final String title;
  final String artist;
  final bool playing;
  final bool liked;
  final ValueListenable<double> progress;
  final VoidCallback? onToggle;
  final VoidCallback? onLike;

  @override
  Widget build(BuildContext context) {
    final fr = french(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = Theme.of(context).colorScheme;
    final favorite = liked
        ? (fr ? 'Retirer des favoris' : 'Remove from favorites')
        : (fr ? 'Ajouter aux favoris' : 'Add to favorites');
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Expanded(
            child: Material(
              color: dark ? const Color(0xff3e414a) : colors.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: colors.outlineVariant),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
                child: Row(
                  children: [
                    const DaybreakCover(),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                              color: colors.onSurface,
                            ),
                          ),
                          Text(
                            artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: favorite,
                      onPressed: onLike,
                      color: liked ? colors.primary : colors.onSurfaceVariant,
                      icon: Icon(
                        liked
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox.square(
            dimension: 68,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: ValueListenableBuilder<double>(
                      valueListenable: progress,
                      builder: (_, value, _) => CircularProgressIndicator(
                        value: value,
                        strokeWidth: 4,
                        strokeCap: StrokeCap.round,
                        color: colors.primary,
                        backgroundColor: colors.outline,
                      ),
                    ),
                  ),
                ),
                IconButton.filled(
                  tooltip: playing ? 'Pause' : (fr ? 'Lire' : 'Play'),
                  onPressed: onToggle,
                  style: IconButton.styleFrom(
                    fixedSize: const Size.square(56),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(playing ? 24 : 28),
                    ),
                  ),
                  iconSize: 32,
                  icon: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class DaybreakCover extends StatelessWidget {
  const DaybreakCover({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 52,
    height: 52,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(9),
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color(0xff372776),
          Color(0xff9865bf),
          Color(0xffff9072),
          Color(0xffffca76),
          Color(0xffd95349),
          Color(0xff54244c),
        ],
        stops: [0, .28, .50, .59, .60, 1],
      ),
    ),
    alignment: const Alignment(.24, -.25),
    child: const DecoratedBox(
      decoration: BoxDecoration(
        color: Color(0xffffedb1),
        shape: BoxShape.circle,
      ),
      child: SizedBox.square(dimension: 15),
    ),
  );
}
