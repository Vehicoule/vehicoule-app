import 'package:material_ui/material_ui.dart';

import 'ui/press.dart';

/// Connected Previous / Next transport controls for the expanded player.
class TransportGroup extends StatelessWidget {
  const TransportGroup({
    super.key,
    this.previous,
    this.next,
    this.previousIdentity,
    this.nextIdentity,
    required this.previousLabel,
    required this.nextLabel,
  });

  /// Outer layout width, including the 4 px canvas halo on each side.
  static const double width = 149;

  /// Outer layout height, including the 4 px canvas halo on top and bottom.
  static const double height = 62;

  final VoidCallback? previous;
  final VoidCallback? next;
  final Object? previousIdentity;
  final Object? nextIdentity;
  final String previousLabel;
  final String nextLabel;

  static const _halo = 4.0;
  static const _gap = 4.0;
  static const _buttonHeight = height - 2 * _halo;
  static const _restWidth = (width - 2 * _halo - _gap) / 2;
  static const _outerRadius = _buttonHeight / 2;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canvas = theme.scaffoldBackgroundColor;
    final surface = theme.brightness == Brightness.dark
        ? colors.surfaceContainerHigh
        : colors.surface;

    BorderRadiusDirectional radius(bool start, double inner, [double pad = 0]) =>
        BorderRadiusDirectional.horizontal(
          start: Radius.circular((start ? _outerRadius : inner) + pad),
          end: Radius.circular((start ? inner : _outerRadius) + pad),
        );

    return SizedBox(
      width: width,
      height: height,
      child: PressSpring(
        weights: [previous != null ? 1 : 0, next != null ? -1 : 0],
        identities: [previousIdentity, nextIdentity],
        builder: (_, bias, scope, _) {
          final delta = (bias * 10).clamp(-18.0, 18.0);
          double halfWidth(int i) => _restWidth + (i == 0 ? delta : -delta);
          double innerRadius(int i) => (8 + (i == 0 ? -3.5 : 3.5) * bias).clamp(4.0, 12.0);

          return Stack(
            fit: StackFit.expand,
            children: [
              for (var i = 0; i < 2; i++)
                PositionedDirectional(
                  start: i == 0 ? 0 : null,
                  end: i == 0 ? null : 0,
                  top: 0,
                  width: halfWidth(i) + 2 * _halo,
                  height: height,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: canvas,
                        shape: g2Border(radius(i == 0, innerRadius(i), _halo)),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(_halo),
                child: Row(
                  children: [
                    for (var i = 0; i < 2; i++) ...[
                      if (i == 1) const SizedBox(width: _gap),
                      scope.button(
                        i,
                        tooltip: i == 0 ? previousLabel : nextLabel,
                        onPressed: i == 0 ? previous : next,
                        size: Size(halfWidth(i), _buttonHeight),
                        radius: radius(i == 0, innerRadius(i)),
                        icon: i == 0
                            ? const Icon(Icons.skip_previous_rounded)
                            : const Icon(Icons.skip_next_rounded),
                        iconSize: 28,
                        background: surface,
                        foreground: colors.primary,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
