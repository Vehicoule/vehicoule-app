import 'package:material_ui/material_ui.dart';

import '../blood/continuation_preference.dart';
import '../music/media_card.dart';
import '../music/media_collection.dart';
import '../music/media_row.dart';
import '../playback.g.dart';
import '../ui/connected_button_group.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/tokens.dart';
import 'settings_controller.dart';
import 'settings_strings.dart';

/// Shared Settings destination across Music, Video, and Books.
///
/// Follows the quiet monochrome Zinc/Graphite design tokens with continuous
/// superellipse surfaces, M3E connected controls, and EN/FR localization.
///
/// The continue-similar switch renders only when a [continuationPreference]
/// is supplied (directly or through [ContinuationPreferenceScope]) and its
/// capability is present; otherwise the Playback section stays hidden.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.scroll,
    required this.header,
    required this.controller,
    this.continuationPreference,
    this.pendingPluginUpdates = 0,
    this.installedPluginCount = 0,
    this.activePluginCount = 0,
    this.onOpenSources,
  });

  final ScrollController scroll;
  final double header;
  final AppSettingsController controller;
  final ContinuationPreference? continuationPreference;
  final int pendingPluginUpdates;
  final int installedPluginCount;
  final int activePluginCount;
  final VoidCallback? onOpenSources;

  String sourcesSubtitle(SettingsStrings s) {
    if (pendingPluginUpdates > 0) return s.sourcesSubtitleUpdates(pendingPluginUpdates);
    if (activePluginCount > 0) return s.sourcesSubtitleActive(activePluginCount);
    if (installedPluginCount > 0) {
      return s.sourcesSubtitleInstalledInactive(installedPluginCount);
    }
    return s.sourcesSubtitleDefault;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final s = SettingsStrings.of(context);
      final colors = Theme.of(context).colorScheme;
      final text = Theme.of(context).textTheme;
      final problem = controller.saveProblem ?? controller.loadProblem;
      final isSaveProblem = controller.saveProblem != null;
      final editable = controller.canEdit;
      final continuation = continuationPreference ?? ContinuationPreferenceScope.maybeOf(context);

      return Feed(
        key: const PageStorageKey('shared-settings'),
        scroll: scroll,
        header: header,
        top: header + 4,
        slivers: [
          FeedInset(
            bottom: AppSpace.headingBottom,
            sliver: SliverToBoxAdapter(
              child: Text(
                s.title,
                style: text.headlineLarge,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (problem != null)
            FeedInset(
              bottom: AppSpace.headingBottom,
              sliver: SliverToBoxAdapter(
                child: _SettingsErrorBanner(
                  message: s.problemMessage(problem, saving: isSaveProblem),
                  retryLabel: !isSaveProblem ? s.retry : null,
                  dismissLabel: s.dismiss,
                  onRetry: !isSaveProblem ? controller.load : null,
                  onDismiss: isSaveProblem || editable ? controller.dismissError : null,
                ),
              ),
            ),
          MediaCollection.heading(title: s.appearanceHeading, top: AppSpace.headingBottom),
          FeedInset(
            sliver: SliverToBoxAdapter(
              child: Semantics(
                container: true,
                label: s.themeTitle,
                child: ConnectedButtonGroup(
                  selectedIndex: controller.theme.index,
                  segments: [
                    ConnectedButtonSegment(
                      key: const ValueKey('settings-theme-system'),
                      label: s.themeSystem,
                      icon: Icons.brightness_auto_rounded,
                      actionIdentity: 'settings-theme-system',
                      onPressed: editable ? () => controller.setTheme(AppThemeMode.system) : null,
                    ),
                    ConnectedButtonSegment(
                      key: const ValueKey('settings-theme-zinc'),
                      label: s.themeZinc,
                      icon: Icons.light_mode_rounded,
                      actionIdentity: 'settings-theme-zinc',
                      onPressed: editable ? () => controller.setTheme(AppThemeMode.zinc) : null,
                    ),
                    ConnectedButtonSegment(
                      key: const ValueKey('settings-theme-graphite'),
                      label: s.themeGraphite,
                      icon: Icons.dark_mode_rounded,
                      actionIdentity: 'settings-theme-graphite',
                      onPressed: editable ? () => controller.setTheme(AppThemeMode.graphite) : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
          MediaCollection.heading(title: s.languageHeading),
          FeedInset(
            sliver: SliverToBoxAdapter(
              child: Semantics(
                container: true,
                label: s.languageTitle,
                child: ConnectedButtonGroup(
                  selectedIndex: controller.language.index,
                  segments: [
                    ConnectedButtonSegment(
                      key: const ValueKey('settings-language-system'),
                      label: s.languageSystem,
                      icon: Icons.translate_rounded,
                      actionIdentity: 'settings-language-system',
                      onPressed: editable
                          ? () => controller.setLanguage(AppLanguageMode.system)
                          : null,
                    ),
                    ConnectedButtonSegment(
                      key: const ValueKey('settings-language-en'),
                      label: s.languageEnglish,
                      actionIdentity: 'settings-language-en',
                      onPressed: editable ? () => controller.setLanguage(AppLanguageMode.en) : null,
                    ),
                    ConnectedButtonSegment(
                      key: const ValueKey('settings-language-fr'),
                      label: s.languageFrench,
                      actionIdentity: 'settings-language-fr',
                      onPressed: editable ? () => controller.setLanguage(AppLanguageMode.fr) : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (continuation != null && continuation.capabilityPresent) ...[
            MediaCollection.heading(title: s.playbackHeading),
            FeedInset(
              sliver: SliverToBoxAdapter(child: _ContinuationSwitchRow(preference: continuation)),
            ),
          ],
          MediaCollection.heading(title: s.sourcesHeading),
          FeedInset(
            sliver: SliverToBoxAdapter(
              child: TileMediaRow(
                first: true,
                last: true,
                tileMinHeight: 64,
                titleMaxLines: 2,
                item: MediaCardItem(
                  key: const ValueKey('settings-sources-plugins'),
                  title: s.sourcesTitle,
                  subtitle: sourcesSubtitle(s),
                  semanticLabel: '${s.sourcesTitle}, ${sourcesSubtitle(s)}',
                  icon: Icons.extension_rounded,
                  pressIdentity: 'settings-sources-plugins',
                  onTap: onOpenSources,
                ),
              ),
            ),
          ),
          MediaCollection.heading(title: s.aboutHeading),
          FeedInset(
            sliver: SliverToBoxAdapter(
              child: TileMediaRow(
                first: true,
                last: true,
                tileMinHeight: 64,
                titleMaxLines: 2,
                item: MediaCardItem(
                  key: const ValueKey('settings-licenses'),
                  title: s.licensesTitle,
                  subtitle: s.licensesSubtitle,
                  semanticLabel: '${s.licensesTitle}, ${s.licensesSubtitle}',
                  icon: Icons.description_outlined,
                  pressIdentity: 'settings-licenses',
                  onTap: () => showLicensePage(context: context, applicationName: 'Vehicoule'),
                ),
              ),
            ),
          ),
          if (controller.loading || controller.saving)
            FeedInset(
              sliver: SliverToBoxAdapter(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _SettingsErrorBanner extends StatelessWidget {
  const _SettingsErrorBanner({
    required this.message,
    this.retryLabel,
    required this.dismissLabel,
    this.onRetry,
    this.onDismiss,
  });

  final String message;
  final String? retryLabel;
  final String dismissLabel;
  final VoidCallback? onRetry;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        key: const ValueKey('settings-error-banner'),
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
                  Icon(Icons.error_outline_rounded, size: 20, color: colors.onSurface),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(message, style: text.bodyMedium?.copyWith(color: colors.onSurface)),
                  ),
                  if (onDismiss != null)
                    IconButton(
                      key: const ValueKey('settings-error-dismiss'),
                      tooltip: dismissLabel,
                      onPressed: onDismiss,
                      icon: const Icon(Icons.close_rounded, size: 18),
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    ),
                ],
              ),
              if (onRetry != null && retryLabel != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 32),
                  child: TextButton(
                    key: const ValueKey('settings-error-retry'),
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: onRetry,
                    child: Text(retryLabel!),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Switch row for the continue-similar queue-end preference.
///
/// Renders inside the Playback section only when the host capability is
/// present. The switch stays disabled until the preference hydrates, rolls
/// back with an inline message when a save fails, and offers a retry when the
/// initial load fails. Touch target stays at 48 dp per the design rules.
class _ContinuationSwitchRow extends StatelessWidget {
  const _ContinuationSwitchRow({required this.preference});

  final ContinuationPreference preference;

  @override
  Widget build(BuildContext context) {
    final s = SettingsStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: preference,
      builder: (context, _) {
        return Material(
          key: const ValueKey('settings-continuation-similar'),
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
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            s.continueSimilarTitle,
                            style: text.titleSmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            s.continueSimilarSubtitle,
                            style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Semantics(
                      label: s.continueSimilarSwitchLabel,
                      child: SizedBox(
                        key: const ValueKey('settings-continuation-similar-target'),
                        width: 48,
                        height: 48,
                        child: Center(
                          child: Switch(
                            key: const ValueKey('settings-continuation-similar-switch'),
                            value: preference.enabled,
                            onChanged: preference.canEdit
                                ? (value) => preference.setEnabled(value)
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (preference.saveFailed)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 4),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        s.saveFailed,
                        style: text.bodySmall?.copyWith(color: colors.error),
                      ),
                    ),
                  ),
                if (preference.loadFailed)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              s.loadFailed,
                              style: text.bodySmall?.copyWith(color: colors.error),
                            ),
                          ),
                        ),
                        TextButton(
                          key: const ValueKey('settings-continuation-retry'),
                          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                          onPressed: preference.load,
                          child: Text(s.retry),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
