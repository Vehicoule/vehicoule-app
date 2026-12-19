import 'package:material_ui/material_ui.dart';

import 'ui/tokens.dart';

export 'ui/tokens.dart';

ThemeData playerTheme(Brightness brightness) {
  final graphite = brightness == Brightness.dark;
  final canvas = graphite ? const Color(0xff0d0e11) : const Color(0xffeceef2);
  final ink = graphite ? const Color(0xfff6f7fa) : const Color(0xff101114);
  final secondary = graphite ? const Color(0xffc7cbd4) : const Color(0xff464a54);
  final surface = graphite ? const Color(0xff23252b) : Colors.white;
  final tonal = graphite ? const Color(0xff3e414a) : const Color(0xffd3d8e2);
  final colors = ColorScheme.fromSeed(seedColor: ink, brightness: brightness).copyWith(
    primary: ink,
    secondaryContainer: tonal,
    onSecondaryContainer: ink,
    onPrimary: graphite ? canvas : surface,
    surface: surface,
    onSurface: ink,
    onSurfaceVariant: secondary,
    surfaceContainer: graphite ? tonal : surface,
    surfaceContainerLow: graphite ? const Color(0xff303238) : const Color(0xffd9dde5),
    surfaceContainerHigh: graphite ? tonal : const Color(0xffdfe3ea),
    outline: graphite ? const Color(0xff8a919c) : const Color(0xff707783),
    outlineVariant: graphite ? const Color(0xff5d6270) : tonal,
  );
  final base = ThemeData(
    fontFamily: 'Google Sans Flex',
    colorScheme: colors,
    scaffoldBackgroundColor: canvas,
  );
  TextStyle type(double size, FontWeight weight, double spacing) => TextStyle(
    fontFamily: 'Google Sans Flex',
    fontSize: size,
    fontWeight: weight,
    letterSpacing: spacing,
    height: 1.16,
    fontVariations: [
      FontVariation('opsz', size.clamp(14.0, 56.0)),
      FontVariation('ROND', size > 40 ? 28 : 12),
    ],
    color: ink,
  );
  return base.copyWith(
    navigationBarTheme: NavigationBarThemeData(
      height: 56,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
      elevation: 0,
      backgroundColor: canvas,
      indicatorColor: colors.primary,
      indicatorShape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(AppRadius.chip),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 28,
          color: states.contains(WidgetState.selected) ? colors.onPrimary : ink,
        ),
      ),
    ),
    iconButtonTheme: const IconButtonThemeData(variant: StyleVariant.material3Expressive),
    filledButtonTheme: const FilledButtonThemeData(variant: StyleVariant.material3Expressive),
    textTheme: base.textTheme.copyWith(
      displayMedium: type(58, FontWeight.w700, -1.7),
      headlineLarge: type(30, FontWeight.w700, -0.9).copyWith(height: 1.12),
      headlineSmall: type(24, FontWeight.w600, -.8),
      titleLarge: type(22, FontWeight.w600, -.6),
      titleMedium: type(16, FontWeight.w600, -.15),
      titleSmall: type(14, FontWeight.w600, -0.1),
      labelLarge: type(14, FontWeight.w600, 0),
      labelSmall: type(11, FontWeight.w700, 1.55),
      bodyMedium: type(13, FontWeight.w400, 0).copyWith(color: secondary),
    ),
  );
}

// Keep the player distinct from both the page and the quieter media rows.
BorderSide playerEdge(ColorScheme colors, [double visibility = 1]) => BorderSide(
  color: colors.primary.withValues(
    alpha: (colors.brightness == Brightness.dark ? .17 : .16) * visibility,
  ),
);

/// Monochrome capsule surface and ink roles for the top floating shell chrome.
///
/// Translucent monochrome fills (Zinc 0.70, Graphite 0.78) avoid
/// BackdropFilter and its offscreen blur passes to protect the 120 Hz raster budget.
/// Graphite keeps a calm dark neutral capsule (`#101114 @ 0.78` over hero ->
/// `#23252B` solid) with a `#F6F7FA` active pill instead of a glaring white block.
class ShellChromeColors {
  const ShellChromeColors({
    required this.capsuleSolid,
    required this.capsuleOverHero,
    required this.capsuleInk,
    required this.activePill,
    required this.activeInk,
  });

  final Color capsuleSolid;
  final Color capsuleOverHero;
  final Color capsuleInk;
  final Color activePill;
  final Color activeInk;

  /// Interpolates the capsule fill from translucent hero (`solid == 0`) to solid (`solid == 1`).
  Color capsuleFill(double solid) =>
      Color.lerp(capsuleOverHero, capsuleSolid, solid.clamp(0.0, 1.0))!;
}

/// Resolves the top shell capsule chrome palette for Zinc (light) and Graphite (dark).
ShellChromeColors shellChromeColors(ColorScheme colors) {
  if (colors.brightness == Brightness.dark) {
    return ShellChromeColors(
      capsuleSolid: colors.surface,
      capsuleOverHero: const Color(0xff101114).withValues(alpha: 0.78),
      capsuleInk: colors.onSurface,
      activePill: colors.primary,
      activeInk: colors.onPrimary,
    );
  }
  return ShellChromeColors(
    capsuleSolid: colors.primary,
    capsuleOverHero: colors.primary.withValues(alpha: 0.70),
    capsuleInk: colors.onPrimary,
    activePill: colors.onPrimary,
    activeInk: colors.primary,
  );
}
