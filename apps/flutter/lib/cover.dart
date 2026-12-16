import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

class Cover extends StatelessWidget {
  const Cover({super.key, required this.asset, required this.size});
  final String? asset;
  final double size;

  static ImageProvider thumbnail(BuildContext context, String asset, double size) =>
      ResizeImage.resizeIfNeeded(
        math.max(1, (size * MediaQuery.devicePixelRatioOf(context)).ceil()),
        null,
        AssetImage(asset, bundle: DefaultAssetBundle.of(context)),
      );

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: asset == null
        ? ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            child: const Icon(Icons.music_note_rounded),
          )
        : Image(
            image: thumbnail(context, asset!, size),
            fit: BoxFit.cover,
            excludeFromSemantics: true,
          ),
  );
}
