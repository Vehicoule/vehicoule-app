import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'artwork_store.dart';

class _MissingArtworkException implements Exception {
  const _MissingArtworkException(this.mediaId);

  final String mediaId;

  @override
  String toString() => 'HostArtworkImage: no artwork bytes for media:$mediaId';
}

/// [ImageProvider] decoding host artwork at a 32 px-quantized target width.
///
/// The provider key is (store, mediaId, targetWidth, epoch): equal keys share
/// one decoded [ui.Image] through the framework [ImageCache], [targetWidth]
/// keeps decoding cheap on 120 Hz lists by never decoding at full resolution,
/// and [epoch] rotates keys when [ArtworkStore.clear] or [ArtworkStore.evict]
/// invalidates stale entries (e.g., on library revision changes).
///
/// A missing payload, empty bytes or a source failure complete the stream with
/// an error so the [Image] errorBuilder renders the graceful placeholder.
/// Transient source and decode failures evict the key from [ImageCache] so a
/// later resolve retries, while genuine missing artwork remains cached until
/// [epoch] advances so scrolling artless lists does not churn the pipeline.
class HostArtworkImage extends ImageProvider<HostArtworkImage> {
  const HostArtworkImage({
    required this.store,
    required this.mediaId,
    required this.targetWidth,
    this.epoch = 0,
  });

  final ArtworkStore store;

  /// Opaque media ID after the `media:` prefix.
  final String mediaId;

  /// Physical pixel width to decode at, 32 px bucket-quantized by the caller.
  final int targetWidth;

  /// Store invalidation epoch for [mediaId].
  final int epoch;

  @override
  Future<HostArtworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<HostArtworkImage>(this);

  @override
  ImageStreamCompleter loadImage(HostArtworkImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _loadCodec(key, decode),
        scale: 1.0,
        debugLabel: 'HostArtworkImage(${key.mediaId}, ${key.targetWidth}px, e${key.epoch})',
      );

  Future<ui.Codec> _loadCodec(HostArtworkImage key, ImageDecoderCallback decode) async {
    try {
      final payload = await key.store.load(key.mediaId);
      if (payload == null || payload.bytes.isEmpty) {
        throw _MissingArtworkException(key.mediaId);
      }
      final buffer = await ui.ImmutableBuffer.fromUint8List(payload.bytes);
      return await decode(
        buffer,
        getTargetSize: (int intrinsicWidth, int intrinsicHeight) {
          if (intrinsicWidth <= key.targetWidth) {
            // Never upscale: decode at the intrinsic resolution.
            return ui.TargetImageSize(width: intrinsicWidth, height: intrinsicHeight);
          }
          final height = (intrinsicHeight * key.targetWidth / intrinsicWidth).round();
          return ui.TargetImageSize(
            width: key.targetWidth,
            height: height.clamp(1, intrinsicHeight),
          );
        },
      );
    } on _MissingArtworkException {
      rethrow;
    } catch (_) {
      // Transient host read or decode failure: evict from the framework cache so
      // a subsequent resolve retries instead of pinning the failure.
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is HostArtworkImage &&
      other.store == store &&
      other.mediaId == mediaId &&
      other.targetWidth == targetWidth &&
      other.epoch == epoch;

  @override
  int get hashCode => Object.hash(store, mediaId, targetWidth, epoch);
}
