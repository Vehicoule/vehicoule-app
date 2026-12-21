import 'package:material_ui/material_ui.dart';

import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'plugins_controller.dart';
import 'plugins_strings.dart';

/// Opens the first-run plugin consent sheet exactly once.
///
/// Offers **Install all** (opts into the official catalog) and **Not now**
/// (stays fully offline). Shows an inline error banner with Retry when the
/// install-all request fails (e.g. offline). Non-dismissible while busy.
Future<void> showFirstRunConsentSheet(
  BuildContext context, {
  required PluginsController controller,
}) {
  final s = PluginsStrings.of(context);
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    useRootNavigator: true,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    routeSettings: RouteSettings(name: s.firstRunTitle),
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    shape: g2Border(const BorderRadius.vertical(top: Radius.circular(AppRadius.hero))),
    clipBehavior: Clip.none,
    showDragHandle: false,
    builder: (sheetContext) => FirstRunConsentSheet(controller: controller),
  );
}

/// Modal bottom sheet content for the first-run plugin consent prompt.
/// Auto-dismisses when the controller completes the first-run flow.
class FirstRunConsentSheet extends StatefulWidget {
  const FirstRunConsentSheet({super.key, required this.controller});

  final PluginsController controller;

  @override
  State<FirstRunConsentSheet> createState() => _FirstRunConsentSheetState();
}

class _FirstRunConsentSheetState extends State<FirstRunConsentSheet> {
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(FirstRunConsentSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted || _popped) return;
    if (!widget.controller.needsFirstRunPrompt && !widget.controller.busy) {
      _popped = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pop();
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        final s = PluginsStrings.of(context);
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final text = theme.textTheme;
        final viewInsets = MediaQuery.viewInsetsOf(context);
        final size = MediaQuery.sizeOf(context);
        final gutter = compactGutter(size.width);
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final busy = controller.busy;
        final problem = controller.problem;

        final installAllButton = ExpressivePillButton(
          key: const ValueKey('first-run-install-all'),
          onPressed: busy ? null : () => controller.completeFirstRun(true),
          actionIdentity: ('first-run-install-all', busy),
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          background: colors.primary,
          foreground: colors.onPrimary,
          textStyle: text.labelLarge,
          restingRadius: AppRadius.pillCompact,
          pressedRadius: AppRadius.pressed,
          child: Text(s.installAll, textAlign: TextAlign.center),
        );

        final notNowButton = ExpressivePillButton(
          key: const ValueKey('first-run-not-now'),
          onPressed: busy ? null : () => controller.completeFirstRun(false),
          actionIdentity: ('first-run-not-now', busy),
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          background: colors.surface,
          foreground: colors.onSurface,
          textStyle: text.labelLarge,
          restingRadius: AppRadius.pillCompact,
          pressedRadius: AppRadius.pressed,
          child: Text(s.notNow, textAlign: TextAlign.center),
        );

        return Padding(
          padding: EdgeInsets.only(bottom: viewInsets.bottom),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(gutter + 6, 12, gutter + 6, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 16),
                      decoration: ShapeDecoration(
                        color: colors.outlineVariant,
                        shape: g2Border(BorderRadius.circular(2)),
                      ),
                    ),
                  ),
                  Semantics(
                    namesRoute: true,
                    header: true,
                    label: s.firstRunTitle,
                    child: ExcludeSemantics(child: Text(s.firstRunTitle, style: text.titleLarge)),
                  ),
                  const SizedBox(height: 12),
                  Text(s.firstRunExplanation, style: text.bodyMedium),
                  if (problem != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      container: true,
                      child: Material(
                        key: const ValueKey('first-run-error-banner'),
                        color: colors.surface,
                        shape: g2Border(BorderRadius.circular(AppRadius.card)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.error_outline_rounded,
                                    size: 20,
                                    color: colors.onSurface,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      s.problemMessage(problem),
                                      style: text.bodyMedium?.copyWith(color: colors.onSurface),
                                    ),
                                  ),
                                ],
                              ),
                              Padding(
                                padding: const EdgeInsetsDirectional.only(start: 32),
                                child: TextButton(
                                  key: const ValueKey('first-run-error-retry'),
                                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                                  onPressed: busy ? null : () => controller.completeFirstRun(true),
                                  child: Text(s.retry),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  LayoutBuilder(
                    builder: (context, bounds) {
                      final stack = bounds.maxWidth < 300 || scale > 1.4;
                      if (stack) {
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [installAllButton, const SizedBox(height: 8), notNowButton],
                        );
                      }
                      return Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [notNowButton, const SizedBox(width: 8), installAllButton],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
