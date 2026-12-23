import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'artwork/artwork_scope.dart';
import 'artwork/artwork_source.dart';
import 'artwork/host_artwork_image.dart';

/// Smooth 4-stop bottom-weighted scrim for media cards with overlaid white ink.
const cardPhotoScrim = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  stops: [0.0, 0.36, 0.68, 1.0],
  colors: [Color(0x00000000), Color(0x1A000000), Color(0x8F000000), Color(0xDB000000)],
);

/// Vertical scrim for the full-bleed Home hero banner.
const bannerPhotoScrim = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  stops: [0.0, 0.30, 0.62, 1.0],
  colors: [Color(0x9E000000), Color(0x1F000000), Color(0x8C000000), Color(0xCC000000)],
);

/// Corner radial-like glow anchoring the Home hero title and action.
const bannerPhotoGlow = LinearGradient(
  begin: Alignment.bottomLeft,
  end: Alignment.topRight,
  colors: [Color(0xc0000000), Colors.transparent],
  stops: [.05, .64],
);

/// Clips [child] using G2 continuous [ClipRSuperellipse] whenever [borderRadius]
/// is non-zero or [radius] is positive.
Widget clipArtwork({
  required double size,
  double radius = 0,
  BorderRadius? borderRadius,
  required Widget child,
}) {
  if (borderRadius != null) {
    if (borderRadius == BorderRadius.zero) return child;
    return ClipRSuperellipse(borderRadius: borderRadius, child: child);
  }
  if (radius <= 0) return child;
  return ClipRSuperellipse(borderRadius: BorderRadius.circular(radius), child: child);
}

class Cover extends StatelessWidget {
  const Cover({super.key, required this.asset, required this.size, this.radius});

  final String? asset;
  final double size;

  /// Optional corner radius; when provided and positive, clips with G2
  /// continuous [ClipRSuperellipse].
  final double? radius;

  static final _thumbnailCache = Expando<Map<(String, int), ImageProvider>>('cover_thumbnails');

  static int _quantize(double logical, double dpr) {
    if (!logical.isFinite || !dpr.isFinite || logical <= 0 || dpr <= 0) {
      return 32;
    }
    final px = (logical * dpr).ceil();
    return math.max(32, ((px + 31) ~/ 32) * 32);
  }

  /// Bundle-cached, 32 px bucket-quantized thumbnail for [asset].
  ///
  /// Bundled assets keep the exact [AssetImage] + [ResizeImage] + [Expando]
  /// path. A `media:` reference resolves through the mounted [ArtworkScope] as
  /// a [HostArtworkImage] decoded at the quantized width and height (defaulting
  /// to a square [size]x[size] box so `BoxFit.cover` never downscales landscape
  /// thumbnails below the vertical pixel density); without a scope it falls
  /// back to the bundled path for legacy callers, while [Cover] and
  /// [CoverBackdrop] use [resolveImage] and render their placeholder instead.
  static ImageProvider thumbnail(
    BuildContext context,
    String asset,
    double size, {
    double? height,
  }) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final quantizedW = _quantize(size, dpr);
    final quantizedH = height == null ? quantizedW : _quantize(height, dpr);
    final mediaId = parseMediaArtworkId(asset);
    if (mediaId != null) {
      final store = ArtworkScope.maybeOf(context);
      if (store != null) {
        return HostArtworkImage(
          store: store,
          mediaId: mediaId,
          targetWidth: quantizedW,
          targetHeight: quantizedH,
          epoch: store.epochFor(mediaId),
        );
      }
    }
    final bundle = DefaultAssetBundle.of(context);
    final byAsset = _thumbnailCache[bundle] ??= <(String, int), ImageProvider>{};
    return byAsset.putIfAbsent((
      asset,
      quantizedW,
    ), () => ResizeImage.resizeIfNeeded(quantizedW, null, AssetImage(asset, bundle: bundle)));
  }

  /// Nullable variant of [thumbnail] for [Cover] and [CoverBackdrop]: returns
  /// null when [asset] is a `media:` reference with an empty ID or when no
  /// [ArtworkScope] is mounted, so isolated widget tests and malformed refs
  /// render the placeholder instead of trying to load `media:...` as a bundled
  /// asset.
  static ImageProvider? resolveImage(
    BuildContext context,
    String asset,
    double size, {
    double? height,
  }) {
    if (asset.startsWith(mediaArtworkPrefix) &&
        (parseMediaArtworkId(asset) == null || ArtworkScope.maybeOf(context) == null)) {
      return null;
    }
    return thumbnail(context, asset, size, height: height);
  }

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: const Icon(Icons.music_note_rounded),
    );
    final image = asset == null ? null : resolveImage(context, asset!, size, height: size);
    final content = SizedBox.square(
      dimension: size,
      child: image == null
          ? placeholder
          : Image(
              key: ValueKey(asset),
              image: image,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              gaplessPlayback: true,
              excludeFromSemantics: true,
              errorBuilder: (context, error, stackTrace) => placeholder,
            ),
    );
    final r = radius;
    return r == null ? content : clipArtwork(size: size, radius: r, child: content);
  }
}

/// Full-bleed artwork with 32 px bucket-quantized decoding, asset-keyed gapless
/// playback (never flashing stale artwork across target changes), and 4-stop scrims.
class CoverBackdrop extends StatelessWidget {
  const CoverBackdrop({
    super.key,
    required this.artworkAsset,
    this.banner = false,
    required this.decodeWidth,
    this.decodeHeight,
  });

  final String? artworkAsset;
  final bool banner;
  final double decodeWidth;
  final double? decodeHeight;

  static const _cardScrim = BoxDecoration(gradient: cardPhotoScrim);
  static const _bannerScrim = BoxDecoration(gradient: bannerPhotoScrim);
  static const _bannerGlow = BoxDecoration(gradient: bannerPhotoGlow);

  @override
  Widget build(BuildContext context) {
    final image = artworkAsset == null
        ? null
        : Cover.resolveImage(context, artworkAsset!, decodeWidth, height: decodeHeight);
    return Stack(
      fit: StackFit.expand,
      children: [
        image == null
            ? const ColoredBox(color: Colors.black87)
            : Image(
                key: ValueKey(artworkAsset),
                image: image,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
                gaplessPlayback: true,
                excludeFromSemantics: true,
                errorBuilder: (context, error, stackTrace) =>
                    const ColoredBox(color: Colors.black87),
              ),
        DecoratedBox(decoration: banner ? _bannerScrim : _cardScrim),
        if (banner) const DecoratedBox(decoration: _bannerGlow),
      ],
    );
  }
}
