import 'package:material_ui/material_ui.dart';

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
    surfaceContainer: graphite ? const Color(0xff373a42) : const Color(0xffd3d9e3),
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
      height: 72,
      elevation: 0,
      backgroundColor: canvas,
      indicatorColor: colors.surfaceContainer,
      indicatorShape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(14)),
      labelPadding: const EdgeInsets.only(top: 3),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) =>
            IconThemeData(size: 26, color: states.contains(WidgetState.selected) ? ink : secondary),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return type(
          12,
          selected ? FontWeight.w700 : FontWeight.w500,
          0,
        ).copyWith(color: selected ? ink : secondary);
      }),
    ),
    iconButtonTheme: const IconButtonThemeData(variant: StyleVariant.material3Expressive),
    textTheme: base.textTheme.copyWith(
      displayMedium: type(58, FontWeight.w700, -1.7),
      headlineSmall: type(24, FontWeight.w600, -.8),
      titleLarge: type(22, FontWeight.w600, -.6),
      titleMedium: type(16, FontWeight.w600, -.15),
      labelLarge: type(14, FontWeight.w600, 0),
      labelSmall: type(11, FontWeight.w700, 1.55),
      bodyMedium: type(13, FontWeight.w400, 0).copyWith(color: secondary),
    ),
  );
}
