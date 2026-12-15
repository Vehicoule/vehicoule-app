import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/theme.dart';

double contrast(Color a, Color b) {
  final ratio = (a.computeLuminance() + .05) / (b.computeLuminance() + .05);
  return ratio < 1 ? 1 / ratio : ratio;
}

void main() {
  for (final brightness in Brightness.values) {
    test('Mini-player text and boundary remain distinct in ${brightness.name}', () {
      final theme = playerTheme(brightness);
      final c = theme.colorScheme;
      final panel = c.surfaceContainer;
      final edge = Color.alphaBlend(playerEdge(c).color, panel);
      expect(contrast(c.primary, panel), greaterThanOrEqualTo(7));
      expect(contrast(c.onSurfaceVariant, panel), greaterThanOrEqualTo(4.5));
      if (brightness == Brightness.dark) {
        expect(contrast(edge, theme.scaffoldBackgroundColor), greaterThanOrEqualTo(3));
        expect(contrast(panel, c.surface), greaterThan(1.4));
      } else {
        expect(contrast(edge, panel), greaterThan(1.4));
      }
    });
  }
}
