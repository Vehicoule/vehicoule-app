import 'package:material_ui/material_ui.dart';

import '../music/media_collection.dart';
import '../playback.g.dart';
import '../ui/feed.dart';
import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'plugins_controller.dart';
import 'plugins_strings.dart';

/// Sources & Plugins destination: catalog source configuration, pending
/// update consent, installed plugin management, and catalog installations.
///
/// Follows the shared Settings visual language: Zinc/Graphite tokens, G2 card
/// borders, >= 48 dp touch targets, zero BackdropFilter, EN/FR localization.
class SourcesPluginsPage extends StatelessWidget {
  const SourcesPluginsPage({
    super.key,
    required this.scroll,
    required this.header,
    required this.controller,
  });

  final ScrollController scroll;
  final double header;
  final PluginsController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final s = PluginsStrings.of(context);
      final colors = Theme.of(context).colorScheme;
      final text = Theme.of(context).textTheme;
      final problem = controller.problem;
      final busy = controller.busy;
      final checking = controller.checkingUpdates;
      final catalogUrl = controller.catalogUrl;
      final pendingUpdates = controller.pendingUpdates;
      final installed = controller.plugins;
      final available = controller.availableCatalogEntries;

      return Feed(
        key: const PageStorageKey('sources-plugins'),
        scroll: scroll,
        header: header,
        top: header + 4,
        slivers: [
          FeedInset(
            bottom: AppSpace.headingBottom,
            sliver: SliverToBoxAdapter(
              child: Text(
                s.pageTitle,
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
                child: _PluginsErrorBanner(
                  message: s.problemMessage(problem),
                  dismissLabel: s.errorDismiss,
                  retryLabel: s.retry,
                  onRetry: !controller.hydrated
                      ? (controller.loading ? null : controller.load)
                      : (catalogUrl != null && !busy && !checking ? controller.checkUpdates : null),
                  onDismiss: controller.dismissProblem,
                ),
              ),
            ),
          MediaCollection.heading(title: s.catalogSourceHeading, top: AppSpace.headingBottom),
          FeedInset(
            sliver: SliverToBoxAdapter(
              child: _CatalogSourceCard(
                catalogUrl: catalogUrl,
                defaultCatalogUrl: controller.defaultCatalogUrl,
                busy: busy,
                checking: checking,
                onUseOfficial: busy
                    ? null
                    : () => controller.setCatalogSource(controller.defaultCatalogUrl),
                onEditUrl: busy ? null : () => _showEditUrlDialog(context, controller),
                onTurnOff: busy || catalogUrl == null
                    ? null
                    : () => controller.setCatalogSource(null),
                onCheckUpdates: busy || checking || catalogUrl == null
                    ? null
                    : controller.checkUpdates,
              ),
            ),
          ),
          if (pendingUpdates.isNotEmpty) ...[
            MediaCollection.heading(title: s.pendingUpdatesHeading),
            FeedInset(
              sliver: SliverToBoxAdapter(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppSpace.groupGap,
                  children: [
                    for (final (index, plugin) in pendingUpdates.indexed)
                      _PendingUpdateRow(
                        key: ValueKey('plugins-pending-${plugin.id}'),
                        plugin: plugin,
                        first: index == 0,
                        last: index == pendingUpdates.length - 1,
                        busy: controller.isPluginBusy(plugin.id),
                        onUpdate: () => controller.updatePlugin(plugin.id),
                        onDismiss: () => controller.dismissUpdate(plugin.id),
                      ),
                  ],
                ),
              ),
            ),
          ],
          MediaCollection.heading(title: s.installedHeading),
          if (installed.isEmpty)
            MediaCollection.empty(message: s.noPluginsInstalled)
          else
            FeedInset(
              sliver: SliverToBoxAdapter(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppSpace.groupGap,
                  children: [
                    for (final (index, plugin) in installed.indexed)
                      _InstalledPluginRow(
                        key: ValueKey('plugins-installed-${plugin.id}'),
                        plugin: plugin,
                        first: index == 0,
                        last: index == installed.length - 1,
                        busy: controller.isPluginBusy(plugin.id),
                        onToggle: (enabled) => controller.setPluginEnabled(plugin.id, enabled),
                        onUninstall: () => _showUninstallDialog(context, controller, plugin),
                      ),
                  ],
                ),
              ),
            ),
          if (available.isNotEmpty) ...[
            MediaCollection.heading(title: s.availableHeading),
            FeedInset(
              sliver: SliverToBoxAdapter(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppSpace.groupGap,
                  children: [
                    for (final (index, entry) in available.indexed)
                      _AvailablePluginRow(
                        key: ValueKey('plugins-available-${entry.id}'),
                        entry: entry,
                        first: index == 0,
                        last: index == available.length - 1,
                        busy: controller.isPluginBusy(entry.id),
                        onInstall: () => controller.installPlugin(entry.id),
                      ),
                  ],
                ),
              ),
            ),
          ],
          if (busy || checking)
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

  Future<void> _showEditUrlDialog(BuildContext context, PluginsController controller) async {
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _EditUrlDialog(initialUrl: controller.catalogUrl ?? ''),
    );
    if (result != null) {
      await controller.setCatalogSource(result);
    }
  }

  Future<void> _showUninstallDialog(
    BuildContext context,
    PluginsController controller,
    PluginInfo plugin,
  ) async {
    final s = PluginsStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        shape: g2Border(BorderRadius.circular(AppRadius.card)),
        title: Text(s.uninstallConfirmTitle(plugin.name), style: text.titleLarge),
        content: Text(s.uninstallConfirmBody, style: text.bodyMedium),
        actions: [
          TextButton(
            key: const ValueKey('plugins-uninstall-cancel'),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(s.cancel),
          ),
          FilledButton(
            key: ValueKey('plugins-uninstall-confirm-${plugin.id}'),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(s.confirm),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.uninstallPlugin(plugin.id);
    }
  }
}

// ─── Error banner ───

class _PluginsErrorBanner extends StatelessWidget {
  const _PluginsErrorBanner({
    required this.message,
    required this.dismissLabel,
    required this.retryLabel,
    this.onRetry,
    required this.onDismiss,
  });

  final String message;
  final String dismissLabel;
  final String retryLabel;
  final VoidCallback? onRetry;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        key: const ValueKey('plugins-error-banner'),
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
                  IconButton(
                    key: const ValueKey('plugins-error-dismiss'),
                    tooltip: dismissLabel,
                    onPressed: onDismiss,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  ),
                ],
              ),
              if (onRetry != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 32),
                  child: TextButton(
                    key: const ValueKey('plugins-error-retry'),
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: onRetry,
                    child: Text(retryLabel),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Catalog source card ───

class _CatalogSourceCard extends StatelessWidget {
  const _CatalogSourceCard({
    required this.catalogUrl,
    required this.defaultCatalogUrl,
    required this.busy,
    required this.checking,
    required this.onUseOfficial,
    required this.onEditUrl,
    required this.onTurnOff,
    required this.onCheckUpdates,
  });

  final String? catalogUrl;
  final String? defaultCatalogUrl;
  final bool busy;
  final bool checking;
  final VoidCallback? onUseOfficial;
  final VoidCallback? onEditUrl;
  final VoidCallback? onTurnOff;
  final VoidCallback? onCheckUpdates;

  @override
  Widget build(BuildContext context) {
    final s = PluginsStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final sourceLabel = catalogUrl ?? s.catalogOff;

    final officialButton = ExpressivePillButton(
      key: const ValueKey('plugins-source-official'),
      onPressed: onUseOfficial,
      actionIdentity: 'plugins-source-official',
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      background: colors.surface,
      foreground: colors.onSurface,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(s.useOfficialCatalog, textAlign: TextAlign.center),
    );

    final editButton = ExpressivePillButton(
      key: const ValueKey('plugins-source-edit'),
      onPressed: onEditUrl,
      actionIdentity: 'plugins-source-edit',
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      background: colors.surface,
      foreground: colors.onSurface,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(s.editUrl, textAlign: TextAlign.center),
    );

    final turnOffButton = ExpressivePillButton(
      key: const ValueKey('plugins-source-clear'),
      onPressed: onTurnOff,
      actionIdentity: 'plugins-source-clear',
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      background: colors.surface,
      foreground: colors.onSurface,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(s.turnOffSource, textAlign: TextAlign.center),
    );

    final checkButton = ExpressivePillButton(
      key: const ValueKey('plugins-check-updates'),
      onPressed: onCheckUpdates,
      actionIdentity: 'plugins-check-updates',
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      background: colors.primary,
      foreground: colors.onPrimary,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(checking ? s.checkingUpdates : s.checkForUpdates, textAlign: TextAlign.center),
    );

    return Material(
      color: colors.surface,
      shape: g2Border(BorderRadius.circular(AppRadius.card)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.cloud_outlined, size: 22, color: colors.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: ellipsizedText(
                    sourceLabel,
                    text.bodyMedium?.copyWith(color: colors.onSurface),
                    maxLines: scale > 1.3 ? 3 : 2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, bounds) {
                final stack = bounds.maxWidth < 320 || scale > 1.4;
                if (stack) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      officialButton,
                      editButton,
                      if (catalogUrl != null) turnOffButton,
                      checkButton,
                    ],
                  );
                }
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    officialButton,
                    editButton,
                    if (catalogUrl != null) turnOffButton,
                    checkButton,
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Pending update row ───

class _PendingUpdateRow extends StatelessWidget {
  const _PendingUpdateRow({
    super.key,
    required this.plugin,
    required this.first,
    required this.last,
    required this.busy,
    required this.onUpdate,
    required this.onDismiss,
  });

  final PluginInfo plugin;
  final bool first;
  final bool last;
  final bool busy;
  final VoidCallback onUpdate;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final s = PluginsStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final available = plugin.updateAvailableVersion ?? '';

    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final shape = g2Border(
      BorderRadius.only(
        topLeft: first ? outer : inner,
        topRight: first ? outer : inner,
        bottomLeft: last ? outer : inner,
        bottomRight: last ? outer : inner,
      ),
    );

    final updateButton = ExpressivePillButton(
      key: ValueKey('plugins-update-${plugin.id}'),
      onPressed: busy ? null : onUpdate,
      actionIdentity: ('plugins-update', plugin.id, busy),
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      background: colors.primary,
      foreground: colors.onPrimary,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(s.update, textAlign: TextAlign.center),
    );

    final dismissButton = ExpressivePillButton(
      key: ValueKey('plugins-dismiss-${plugin.id}'),
      onPressed: busy ? null : onDismiss,
      actionIdentity: ('plugins-dismiss', plugin.id, busy),
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      background: colors.surface,
      foreground: colors.onSurface,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(s.dismiss, textAlign: TextAlign.center),
    );

    return Material(
      color: colors.surface,
      shape: shape,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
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
                      ellipsizedText(plugin.name, text.titleSmall, maxLines: 2),
                      const SizedBox(height: 2),
                      ellipsizedText(s.versionDiff(plugin.version, available), text.bodyMedium),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, bounds) {
                final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                final stack = bounds.maxWidth < 280 || scale > 1.4;
                if (stack) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [updateButton, dismissButton],
                  );
                }
                return Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [dismissButton, const SizedBox(width: 8), updateButton],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Installed plugin row ───

class _InstalledPluginRow extends StatelessWidget {
  const _InstalledPluginRow({
    super.key,
    required this.plugin,
    required this.first,
    required this.last,
    required this.busy,
    required this.onToggle,
    required this.onUninstall,
  });

  final PluginInfo plugin;
  final bool first;
  final bool last;
  final bool busy;
  final ValueChanged<bool> onToggle;
  final VoidCallback onUninstall;

  @override
  Widget build(BuildContext context) {
    final s = PluginsStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final shape = g2Border(
      BorderRadius.only(
        topLeft: first ? outer : inner,
        topRight: first ? outer : inner,
        bottomLeft: last ? outer : inner,
        bottomRight: last ? outer : inner,
      ),
    );

    final chips = [
      for (final u in plugin.universes) s.universeLabel(u),
      for (final c in plugin.capabilities) s.capabilityLabel(c),
    ];

    final statusLabel = plugin.active ? s.active : (plugin.enabled ? s.needsAttention : s.paused);

    return Material(
      color: colors.surface,
      shape: shape,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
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
                      ellipsizedText(plugin.name, text.titleSmall, maxLines: 2),
                      const SizedBox(height: 2),
                      ellipsizedText('v${plugin.version}', text.bodyMedium),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Semantics(
                  label: statusLabel,
                  child: ExcludeSemantics(
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: plugin.active
                            ? colors.primary.withValues(alpha: 0.12)
                            : colors.surfaceContainerHigh,
                        shape: g2Border(BorderRadius.circular(AppRadius.badge)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        child: Text(
                          statusLabel,
                          style: text.labelSmall?.copyWith(
                            color: plugin.active ? colors.primary : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (chips.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final chip in chips)
                    DecoratedBox(
                      decoration: ShapeDecoration(
                        color: colors.surfaceContainerHigh,
                        shape: g2Border(BorderRadius.circular(AppRadius.chip)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        child: Text(chip, style: text.labelSmall),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(plugin.enabled ? s.disable : s.enable, style: text.labelLarge),
                ),
                Semantics(
                  label: s.togglePluginLabel(plugin.name),
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: Center(
                      child: Switch(
                        key: ValueKey('plugins-toggle-${plugin.id}'),
                        value: plugin.enabled,
                        onChanged: busy ? null : onToggle,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  key: ValueKey('plugins-uninstall-${plugin.id}'),
                  tooltip: s.uninstall,
                  onPressed: busy ? null : onUninstall,
                  icon: const Icon(Icons.delete_outline_rounded, size: 22),
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Available catalog plugin row ───

class _AvailablePluginRow extends StatelessWidget {
  const _AvailablePluginRow({
    super.key,
    required this.entry,
    required this.first,
    required this.last,
    required this.busy,
    required this.onInstall,
  });

  final CatalogEntry entry;
  final bool first;
  final bool last;
  final bool busy;
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    final s = PluginsStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    const outer = Radius.circular(AppRadius.card);
    const inner = Radius.circular(AppRadius.groupInner);
    final shape = g2Border(
      BorderRadius.only(
        topLeft: first ? outer : inner,
        topRight: first ? outer : inner,
        bottomLeft: last ? outer : inner,
        bottomRight: last ? outer : inner,
      ),
    );

    final chips = [
      for (final u in entry.universes) s.universeLabel(u),
      for (final c in entry.capabilities) s.capabilityLabel(c),
    ];

    final installButton = ExpressivePillButton(
      key: ValueKey('plugins-install-${entry.id}'),
      onPressed: busy ? null : onInstall,
      actionIdentity: ('plugins-install', entry.id, busy),
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      background: colors.primary,
      foreground: colors.onPrimary,
      textStyle: text.labelLarge,
      restingRadius: AppRadius.pillCompact,
      pressedRadius: AppRadius.pressed,
      child: Text(s.install, textAlign: TextAlign.center),
    );

    return Material(
      color: colors.surface,
      shape: shape,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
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
                      ellipsizedText(entry.name, text.titleSmall, maxLines: 2),
                      const SizedBox(height: 2),
                      ellipsizedText('v${entry.version}', text.bodyMedium),
                    ],
                  ),
                ),
              ],
            ),
            if (chips.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final chip in chips)
                    DecoratedBox(
                      decoration: ShapeDecoration(
                        color: colors.surfaceContainerHigh,
                        shape: g2Border(BorderRadius.circular(AppRadius.chip)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        child: Text(chip, style: text.labelSmall),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Align(alignment: AlignmentDirectional.centerEnd, child: installButton),
          ],
        ),
      ),
    );
  }
}

// ─── Edit URL dialog ───

class _EditUrlDialog extends StatefulWidget {
  const _EditUrlDialog({required this.initialUrl});

  final String initialUrl;

  @override
  State<_EditUrlDialog> createState() => _EditUrlDialogState();
}

class _EditUrlDialogState extends State<_EditUrlDialog> {
  late final _fieldController = TextEditingController(text: widget.initialUrl);
  String? _error;

  @override
  void dispose() {
    _fieldController.dispose();
    super.dispose();
  }

  void _submit() {
    final s = PluginsStrings.of(context);
    final trimmed = _fieldController.text.trim();
    final uri = Uri.tryParse(trimmed);
    if (trimmed.isEmpty || uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      setState(() => _error = s.editUrlInvalid);
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final s = PluginsStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    final fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadius.chip),
      borderSide: BorderSide(color: colors.outlineVariant),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadius.chip),
      borderSide: BorderSide(color: colors.primary, width: 1.5),
    );

    return AlertDialog(
      backgroundColor: colors.surface,
      shape: g2Border(BorderRadius.circular(AppRadius.card)),
      title: Text(s.editUrlDialogTitle, style: text.titleLarge),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('plugins-source-url-input'),
            controller: _fieldController,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              hintText: s.editUrlHint,
              filled: true,
              fillColor: colors.surfaceContainerHigh,
              border: fieldBorder,
              enabledBorder: fieldBorder,
              focusedBorder: focusedBorder,
              errorText: _error,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('plugins-source-url-cancel'),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(s.cancel),
        ),
        FilledButton(
          key: const ValueKey('plugins-source-url-save'),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: _submit,
          child: Text(s.save),
        ),
      ],
    );
  }
}
