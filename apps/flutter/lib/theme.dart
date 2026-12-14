import 'package:material_ui/material_ui.dart';

ThemeData playerTheme(Brightness brightness) {
  final graphite = brightness == Brightness.dark;
  final canvas = graphite ? const Color(0xff0b0c0e) : const Color(0xffe9ecf1);
  final ink = graphite ? const Color(0xfff4f6f9) : const Color(0xff111215);
  final secondary = graphite ? const Color(0xffccd1dc) : const Color(0xff454a54);
  final surface = graphite ? const Color(0xff27292f) : Colors.white;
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
    surfaceContainerHigh: graphite ? tonal : const Color(0xffdfe3ea),
    outline: graphite ? const Color(0xff767c89) : const Color(0xff858b95),
    outlineVariant: graphite ? const Color(0xff5d6270) : tonal,
  );
  final base = ThemeData(colorScheme: colors, scaffoldBackgroundColor: canvas);
  return base.copyWith(
    iconButtonTheme: const IconButtonThemeData(variant: StyleVariant.material3Expressive),
    textTheme: base.textTheme.copyWith(
      titleMedium: base.textTheme.titleMedium!.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: 0,
      ),
      bodyMedium: base.textTheme.bodyMedium!.copyWith(color: secondary, letterSpacing: 0),
    ),
  );
}
