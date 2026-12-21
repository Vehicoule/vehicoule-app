import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../strings.dart';
import '../theme.dart';
import 'press.dart';

/// Shared 54 dp G2 capsule container for floating top-bar controls.
class TopBarCapsule extends StatelessWidget {
  const TopBarCapsule({
    super.key,
    this.materialKey,
    this.color,
    this.chrome,
    this.solid,
    required this.child,
  }) : assert(
         color != null || (chrome != null && solid != null),
         'Provide either a fixed color or both chrome and solid.',
       );

  final Key? materialKey;
  final Color? color;
  final ShellChromeColors? chrome;
  final ValueListenable<double>? solid;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final content = RepaintBoundary(
      child: Padding(padding: const EdgeInsets.all(AppSpace.topCapsulePadding), child: child),
    );
    return RepaintBoundary(
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(AppRadius.capsule),
        child: solid != null && chrome != null
            ? _TopBarCapsuleTint(
                materialKey: materialKey,
                chrome: chrome!,
                solid: solid!,
                child: content,
              )
            : Material(
                key: materialKey,
                animateColor: false,
                animationDuration: Duration.zero,
                color: color,
                child: content,
              ),
      ),
    );
  }
}

class _TopBarCapsuleTint extends StatefulWidget {
  const _TopBarCapsuleTint({
    required this.materialKey,
    required this.chrome,
    required this.solid,
    required this.child,
  });

  final Key? materialKey;
  final ShellChromeColors chrome;
  final ValueListenable<double> solid;
  final Widget child;

  @override
  State<_TopBarCapsuleTint> createState() => _TopBarCapsuleTintState();
}

class _TopBarCapsuleTintState extends State<_TopBarCapsuleTint> {
  late Color _color;

  Color _resolve() => widget.chrome.capsuleFill(widget.solid.value);

  void _onChanged() {
    final next = _resolve();
    if (next != _color) setState(() => _color = next);
  }

  @override
  void initState() {
    super.initState();
    _color = _resolve();
    widget.solid.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(_TopBarCapsuleTint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.solid != widget.solid) {
      oldWidget.solid.removeListener(_onChanged);
      widget.solid.addListener(_onChanged);
    }
    _color = _resolve();
  }

  @override
  void dispose() {
    widget.solid.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Material(
    key: widget.materialKey,
    animateColor: false,
    animationDuration: Duration.zero,
    color: _color,
    child: widget.child,
  );
}

/// Expressive 48 x 48 icon button sized concentrically inside [TopBarCapsule].
class TopBarIconButton extends StatelessWidget {
  const TopBarIconButton({
    super.key,
    required this.chrome,
    required this.tooltip,
    required this.icon,
    this.actionIdentity,
    required this.onPressed,
  });

  final ShellChromeColors chrome;
  final String tooltip;
  final IconData icon;
  final Object? actionIdentity;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => ExpressiveIconButton(
    tooltip: tooltip,
    icon: Icon(icon),
    actionIdentity: actionIdentity,
    onPressed: onPressed,
    size: const Size.square(AppSpace.topControlSize),
    iconSize: 22,
    restingRadius: AppRadius.pillCompact,
    pressedRadius: AppRadius.pressed,
    background: Colors.transparent,
    foreground: chrome.capsuleInk,
    disabledBackground: Colors.transparent,
    disabledForeground: chrome.capsuleInk.withValues(alpha: .60),
  );
}

/// Icon-only trailing action inside the shared floating top bar.
@immutable
final class TopBarIconAction {
  const TopBarIconAction({
    this.key,
    required this.tooltip,
    required this.icon,
    this.actionIdentity,
    required this.onPressed,
  });

  final Key? key;
  final String tooltip;
  final IconData icon;
  final Object? actionIdentity;
  final VoidCallback? onPressed;
}

/// Sub-page override for the shared pinned [FloatingTopBar].
@immutable
final class TopBarSpec {
  const TopBarSpec({
    required this.onBack,
    this.trailingActions,
    this.solid,
    this.hideTrailing = false,
  });

  factory TopBarSpec.playable(
    Strings s, {
    required VoidCallback onBack,
    required Object? playbackIdentity,
    required Object? scope,
    required String? leadId,
    required bool leadActive,
    required String? excludedId,
    required VoidCallback? leadPlay,
    required VoidCallback? shuffleAction,
    ValueListenable<double>? solid,
  }) {
    return TopBarSpec(
      onBack: onBack,
      solid: solid,
      trailingActions: [
        TopBarIconAction(
          key: const ValueKey('top-bar-play'),
          tooltip: leadActive ? s.pause : s.listen,
          icon: leadActive ? Icons.pause_rounded : Icons.play_arrow_rounded,
          actionIdentity: leadId != null
              ? (playbackIdentity, 'top-bar-play', scope, leadId, leadActive)
              : (playbackIdentity, 'top-bar-play', scope),
          onPressed: leadPlay,
        ),
        TopBarIconAction(
          key: const ValueKey('top-bar-shuffle'),
          tooltip: s.shufflePlay,
          icon: Icons.shuffle_rounded,
          actionIdentity: (playbackIdentity, 'top-bar-shuffle', scope, excludedId),
          onPressed: shuffleAction,
        ),
      ],
    );
  }

  final VoidCallback onBack;
  final List<TopBarIconAction>? trailingActions;

  /// Optional top-bar capsule solidity (`0` over artwork -> `1` solid).
  /// When null, the shell falls back to its default banner solidity.
  final ValueListenable<double>? solid;

  /// When true, omits any trailing capsule (including shell utilities).
  final bool hideTrailing;
}

/// Shared horizontal top-bar layout keeping leading flush-start and trailing flush-end.
class FloatingTopBar extends StatelessWidget {
  const FloatingTopBar({super.key, required this.leading, this.trailing});

  final Widget leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      leading,
      if (trailing != null) ...[
        const SizedBox(width: 12),
        Expanded(
          child: Align(alignment: AlignmentDirectional.centerEnd, child: trailing!),
        ),
      ],
    ],
  );
}
