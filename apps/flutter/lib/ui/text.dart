import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// Horizontal inset that keeps the two header groups apart on narrow screens.
double compactGutter(double width) =>
    math.min(AppSpace.gutterMax, math.max(0.0, (width - 264.0) / 2));

/// Renders single- or multi-line text with clean ellipsis truncation.
Widget ellipsizedText(String value, TextStyle? style, {int maxLines = 1, TextAlign? textAlign}) =>
    Text(
      value,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      textAlign: textAlign,
      style: style,
    );

typedef _MeasureKey = (
  String,
  TextStyle,
  TextScaler,
  bool,
  double?,
  double?,
  double?,
  TextDirection,
  Locale?,
  double,
  int?,
);

const _maxMeasureCacheEntries = 128;
final _measureCache = <_MeasureKey, Size>{};
int _measureCacheMisses = 0;

/// Clears the bounded [measureText] LRU cache (for tests).
@visibleForTesting
void clearMeasureTextCache() {
  _measureCache.clear();
  _measureCacheMisses = 0;
}

/// Number of cache entries currently stored by [measureText] (for tests).
@visibleForTesting
int get measureTextCacheLength => _measureCache.length;

/// Cumulative number of [TextPainter.layout] misses executed by [measureText] (for tests).
@visibleForTesting
int get measureTextCacheMisses => _measureCacheMisses;

/// Measures [value] using granular accessibility subscriptions (never broad
/// `MediaQuery.of`) with a bounded 128-entry LRU cache so repeated `'Ag'` and
/// heading measurements during `build()` run in O(1).
Size measureText(
  BuildContext context,
  String value,
  TextStyle style, {
  double maxWidth = double.infinity,
  int? maxLines = 1,
}) {
  final textScaler = MediaQuery.textScalerOf(context);
  final boldText = MediaQuery.boldTextOf(context);
  final lineHeightOverride = MediaQuery.maybeLineHeightScaleFactorOverrideOf(context);
  final letterSpacingOverride = MediaQuery.maybeLetterSpacingOverrideOf(context);
  final wordSpacingOverride = MediaQuery.maybeWordSpacingOverrideOf(context);
  final textDirection = Directionality.of(context);
  final locale = Localizations.maybeLocaleOf(context);

  final key = (
    value,
    style,
    textScaler,
    boldText,
    lineHeightOverride,
    letterSpacingOverride,
    wordSpacingOverride,
    textDirection,
    locale,
    maxWidth,
    maxLines,
  );
  final cached = _measureCache.remove(key);
  if (cached != null) {
    _measureCache[key] = cached;
    return cached;
  }

  _measureCacheMisses++;
  final effectiveStyle =
      boldText ||
          lineHeightOverride != null ||
          letterSpacingOverride != null ||
          wordSpacingOverride != null
      ? style.copyWith(
          fontWeight: boldText ? FontWeight.bold : null,
          height: lineHeightOverride,
          letterSpacing: letterSpacingOverride,
          wordSpacing: wordSpacingOverride,
        )
      : style;
  final painter = TextPainter(
    text: TextSpan(text: value, style: effectiveStyle),
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
    maxLines: maxLines,
    ellipsis: maxWidth.isFinite ? '…' : null,
  )..layout(maxWidth: maxWidth);
  final size = painter.size;
  painter.dispose();

  if (_measureCache.length >= _maxMeasureCacheEntries) {
    _measureCache.remove(_measureCache.keys.first);
  }
  _measureCache[key] = size;
  return size;
}
