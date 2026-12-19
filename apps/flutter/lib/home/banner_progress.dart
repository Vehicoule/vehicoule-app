import 'package:flutter/widgets.dart';

/// Shared by the scrolling banner and the fixed shell, including while the
/// home universe fades away. Only visibility changes rebuild input gates.
class BannerProgress {
  BannerProgress(this.home, {required bool featured}) {
    _featured = featured;
    _applyFeatured();
    _tint();
    home.addListener(_tint);
  }

  late bool _featured;
  bool get featured => _featured;
  set featured(bool value) {
    if (_featured == value) return;
    _featured = value;
    _applyFeatured();
    _tint();
  }

  void _applyFeatured() {
    final visible = _featured ? 1.0 : 0.0;
    artwork.value = copy.value = action.value = visible;
    actionable.value = _featured;
  }

  static const hiddenThreshold = .01;

  static Animation<double> _fade(ValueNotifier<double> alpha) =>
      Animation<double>.fromValueListenable(
        alpha,
        transformer: (value) {
          if (value <= hiddenThreshold) return 0;
          if (value >= .99) return 1;
          return value;
        },
      );

  late final copyFade = _fade(copy);
  late final actionFade = _fade(action);
  final Animation<double> home;
  final artwork = ValueNotifier<double>(0);
  final copy = ValueNotifier<double>(0);
  final action = ValueNotifier<double>(0);
  final actionable = ValueNotifier(false);
  final solid = ValueNotifier<double>(1);
  final flags = ValueNotifier((darkIcons: true, shield: true));
  double _extent = 0, _offset = 0;
  bool _disposed = false;

  void resize(double extent) {
    if (_extent == extent) return;
    _extent = extent;
    // The shell measures text during build. Publish after the viewport has
    // applied its new dimensions and any scroll correction.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed) update(_offset);
    });
  }

  void update(double offset) {
    _offset = offset;
    final remaining = _extent - offset;
    final alpha = _extent <= 0 ? 0.0 : ((remaining - 24) / 96).clamp(0.0, 1.0);
    artwork.value = alpha;
    copy.value = (1 - offset / 76).clamp(0.0, 1.0) * alpha;
    action.value = ((remaining - 64) / 42).clamp(0.0, 1.0) * alpha;
    actionable.value = action.value > hiddenThreshold;
    _tint();
  }

  void _tint() {
    final tint = 1 - home.value * artwork.value;
    solid.value = tint;
    flags.value = (darkIcons: tint >= .35, shield: tint >= .95);
  }

  void dispose() {
    _disposed = true;
    home.removeListener(_tint);
    artwork.dispose();
    copy.dispose();
    action.dispose();
    actionable.dispose();
    solid.dispose();
    flags.dispose();
  }
}
