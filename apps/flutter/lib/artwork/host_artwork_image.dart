import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'artwork_store.dart';

/// [ImageProvider] decoding host artwork at a 32 px-quantized target width.
///
/// The provider key is (store, mediaId, targetWidth): equal keys share one
/// decoded [ui.Image] through the framework [ImageCache], and [targetWidth]
/// keeps decoding cheap on 120 Hz lists by never decoding at full resolution.
///
/// A missing payload, empty bytes or a source failure complete the stream with
/// an error so the [Image] errorBuilder renders the graceful placeholder.
class HostArtworkImage extends ImageProvider<HostArtworkImage> {
  const HostArtworkImage({required this.store, required this.mediaId, required this.targetWidth});

  final ArtworkStore store;

  /// Opaque media ID after the `media:` prefix.
  final String mediaId;

  /// Physical pixel width to decode at, 32 px bucket-quantized by the caller.
  final int targetWidth;

  @override
  Future<HostArtworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<HostArtworkImage>(this);

  @override
  ImageStreamCompleter loadImage(HostArtworkImage key, ImageDecoderCallback decode) {
    final completer = MultiFrameImageStreamCompleter(
      codec: _loadCodec(key, decode),
      scale: 1.0,
      debugLabel: 'HostArtworkImage(${key.mediaId}, ${key.targetWidth}px)',
    );
    // Drop failed loads from the framework cache so a later resolve retries;
    // the store still serves cached misses without a platform call.
    completer.addEphemeralErrorListener((Object exception, StackTrace? stackTrace) {
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
    });
    return completer;
  }

  Future<ui.Codec> _loadCodec(HostArtworkImage key, ImageDecoderCallback decode) async {
    final payload = await key.store.load(key.mediaId);
    if (payload == null || payload.bytes.isEmpty) {
      throw StateError('HostArtworkImage: no artwork bytes for media:${key.mediaId}');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(payload.bytes);
    return decode(
      buffer,
      getTargetSize: (int intrinsicWidth, int intrinsicHeight) {
        if (intrinsicWidth <= key.targetWidth) {
          // Never upscale: decode at the intrinsic resolution.
          return ui.TargetImageSize(width: intrinsicWidth, height: intrinsicHeight);
        }
        final height = (intrinsicHeight * key.targetWidth / intrinsicWidth).round();
        return ui.TargetImageSize(width: key.targetWidth, height: height.clamp(1, intrinsicHeight));
      },
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HostArtworkImage &&
      other.store == store &&
      other.mediaId == mediaId &&
      other.targetWidth == targetWidth;

  @override
  int get hashCode => Object.hash(store, mediaId, targetWidth);
}
