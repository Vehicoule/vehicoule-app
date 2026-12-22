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

/// [ImageProvider] decoding host artwork at a 32 px-quantized target size.
///
/// The provider key is (store, mediaId, targetWidth, targetHeight, epoch):
/// equal keys share one decoded [ui.Image] through the framework [ImageCache],
/// [targetWidth] and optional [targetHeight] keep decoding cheap on 120 Hz
/// lists while guaranteeing `BoxFit.cover` containers never decode landscape or
/// portrait artwork below their rendered physical pixel density, and [epoch]
/// rotates keys when [ArtworkStore.clear] or [ArtworkStore.evict] invalidates
/// stale entries (e.g., on library revision changes).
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
    this.targetHeight,
    this.epoch = 0,
  });

  final ArtworkStore store;

  /// Opaque media ID after the `media:` prefix.
  final String mediaId;

  /// Physical pixel width to decode at, 32 px bucket-quantized by the caller.
  final int targetWidth;

  /// Optional physical pixel height for `BoxFit.cover` containers.
  ///
  /// When provided, decoding uses `max(targetWidth / w, targetHeight / h)`
  /// clamped to `<= 1.0` so non-square artwork (such as 16:9 thumbnails inside
  /// square tiles or tall cards) retains full native density on both axes.
  final int? targetHeight;

  /// Effective physical pixel height (defaults to [targetWidth] for square boxes).
  int get effectiveTargetHeight => targetHeight ?? targetWidth;

  /// Store invalidation epoch for [mediaId].
  final int epoch;

  @override
  Future<HostArtworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<HostArtworkImage>(this);

  @override
  ImageStreamCompleter loadImage(
    HostArtworkImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _loadCodec(key, decode),
    scale: 1.0,
    debugLabel:
        'HostArtworkImage(${key.mediaId}, ${key.targetWidth}x${key.effectiveTargetHeight}px, e${key.epoch})',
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
          final targetW = key.targetWidth < 1 ? 1 : key.targetWidth;
          final targetH = key.effectiveTargetHeight < 1 ? 1 : key.effectiveTargetHeight;
          if (intrinsicWidth <= targetW || intrinsicHeight <= targetH) {
            // Never upscale on either axis: decode at the intrinsic resolution.
            return ui.TargetImageSize(width: intrinsicWidth, height: intrinsicHeight);
          }
          // BoxFit.cover requires matching the larger scale factor so neither
          // axis falls below its rendered physical pixel size.
          if (targetH * intrinsicWidth > targetW * intrinsicHeight) {
            final width = (intrinsicWidth * targetH / intrinsicHeight).round();
            return ui.TargetImageSize(width: width.clamp(1, intrinsicWidth), height: targetH);
          }
          final height = (intrinsicHeight * targetW / intrinsicWidth).round();
          return ui.TargetImageSize(width: targetW, height: height.clamp(1, intrinsicHeight));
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
      other.effectiveTargetHeight == effectiveTargetHeight &&
      other.epoch == epoch;

  @override
  int get hashCode => Object.hash(store, mediaId, targetWidth, effectiveTargetHeight, epoch);
}
