import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Shared G2 corner radii for Vehicoule surfaces, cards, pills, and press morphs.
abstract final class AppRadius {
  static const double banner = 32;
  static const double hero = 28;
  static const double capsule = 27;
  static const double pill = 26;
  static const double pillCompact = 24;
  static const double card = 24;
  static const double cover = 20;
  static const double chip = 16;
  static const double badge = 12;
  static const double groupInner = 10;
  static const double thumbInner = 8;
  static const double pressed = 12;
  static const double pressedTight = 10;
  static const double seamPressed = 6;

  /// Concentric inner corner radius inset by [padding], clamped to `[min, outer]`.
  static double concentric(double outer, double padding, {double min = 4.0}) {
    final lower = math.min(min, outer);
    return (outer - padding).clamp(lower, outer).toDouble();
  }
}

/// Shared layout spacing scale across Home, Explore, Library, and shell chrome.
abstract final class AppSpace {
  static const double gutterMax = 14;
  static const double topChromeOffset = 6;
  static const double topCapsulePadding = 3;
  static const double topControlSize = 48;
  static const double topBarHeight = topControlSize + 2 * topCapsulePadding;
  static const double topHeaderClearance = 65;
  static const double groupGap = 2;
  static const double bentoGap = 4;
  static const double segmentGap = 3;
  static const double chipGap = 8;
  static const double shelfArtistGap = 10;
  static const double shelfCoverGap = 12;
  static const double headingBottom = 12;
  static const double sectionGap = 24;
  static const double feedBottom = 20;
}

/// Shared Material 3 Expressive springs, durations, and reduced-motion helpers.
abstract final class AppMotion {
  static const SpringDescription pressDown = Springs.standardFastSpatial;
  static const SpringDescription pressRelease = Springs.expressiveFastSpatial;

  static const Duration short = Durations.short4;
  static const Curve shapeCurve = Curves.easeOutCubic;

  /// Whether the enclosing [MediaQuery] requests reduced / disabled animations.
  static bool isReduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}
