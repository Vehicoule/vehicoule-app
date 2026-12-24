import 'package:material_ui/material_ui.dart';

import '../ui/press.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'search_controller.dart';
import 'search_filter_pills.dart';
import 'search_hit_tile.dart';
import 'search_models.dart';
import 'search_strings.dart';

/// Standalone unified / local-only Search page (M3.4 Track B).
///
/// Solid surface header (zero BackdropFilter) with a 48 dp Back button,
/// a clearable search field, and horizontal kind filter pills. Results
/// render as sliver sections: local hits (tap to play tracks, open detail
/// for albums/artists/playlists), remote transient hits (monochrome
/// provider badge + Save/Saved), and lyrics matches.
///
/// Zinc & Graphite tokens only, >= 48 dp touch targets, EN/FR localization,
/// safe at 2.0x text scale on 360 dp wide screens.
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.controller,
    required this.onBack,
    this.onPlayLocal,
    this.onOpenLocal,
    this.onPlayRemote,
    this.onOpenRemote,
    this.onHitSaved,
    this.topPadding = 0,
  });

  final UnifiedSearchController controller;
  final VoidCallback onBack;
  final ValueChanged<SearchHitItem>? onPlayLocal;
  final ValueChanged<SearchHitItem>? onOpenLocal;
  final ValueChanged<SearchHitItem>? onPlayRemote;
  final ValueChanged<SearchHitItem>? onOpenRemote;
  final ValueChanged<String>? onHitSaved;
  final double topPadding;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final TextEditingController _textController;
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.controller.query);
    _scrollController = ScrollController();
    _textController.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _textController.removeListener(_onTextChanged);
      _textController.text = widget.controller.query;
      _textController.addListener(_onTextChanged);
    }
  }

  void _onTextChanged() {
    final text = _textController.text;
    if (text == widget.controller.query) return;
    if (text.isEmpty) {
      widget.controller.clear();
    } else {
      widget.controller.setQuery(text);
    }
  }

  void _selectHistory(String query) {
    _textController.removeListener(_onTextChanged);
    _textController.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    _textController.addListener(_onTextChanged);
    widget.controller.selectHistory(query);
  }

  ValueChanged<SearchHitItem>? _wrapTap(ValueChanged<SearchHitItem>? callback) {
    if (callback == null) return null;
    return (hit) {
      widget.controller.recordCurrentQuery();
      callback(hit);
    };
  }

  @override
  void dispose() {
    _textController.removeListener(_onTextChanged);
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = SearchStrings.of(context);
    final theme = Theme.of(context);
    final controller = widget.controller;
    final gutter = compactGutter(MediaQuery.sizeOf(context).width);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Column(
        children: [
          // ── Floating M2 pill header on Zinc/Graphite canvas (zero BackdropFilter) ──
          _SearchHeader(
            topPadding: widget.topPadding,
            textController: _textController,
            controller: controller,
            onBack: widget.onBack,
            hint: controller.unified ? s.hintUnified : s.hintLocal,
          ),
          // ── Kind filter pills (rebuilds only when selected kind changes) ──
          ValueListenableBuilder<SearchKind>(
            valueListenable: controller.kindListenable,
            builder: (context, selectedKind, _) => SearchFilterPills(
              selected: selectedKind,
              unified: controller.unified,
              onSelected: controller.setKind,
            ),
          ),
          const SizedBox(height: 8),
          // ── Banners (rebuild only when problem/saveProblem/provider notices change) ──
          ValueListenableBuilder<int>(
            valueListenable: controller.bannersVersion,
            builder: (context, _, _) {
              final failedProviders = controller.failedProviders;
              final kindGapProviders = controller.kindGapProviders;
              final problem = controller.problem;
              final saveProblem = controller.saveProblem;
              if (failedProviders.isEmpty &&
                  kindGapProviders.isEmpty &&
                  problem == null &&
                  saveProblem == null) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: gutter),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (failedProviders.isNotEmpty)
                      _PartialFailureBanner(message: s.partialFailureNames(failedProviders)),
                    if (kindGapProviders.isNotEmpty)
                      _KindGapHintBanner(
                        message: s.kindGapNames(kindGapProviders, controller.kind),
                      ),
                    if (problem != null)
                      _ErrorBanner(
                        message: s.problemMessage(problem),
                        retryLabel: s.retry,
                        onRetry: controller.retry,
                      ),
                    if (saveProblem != null)
                      _ErrorBanner(
                        message: s.problemMessage(saveProblem),
                        retryLabel: null,
                        onRetry: null,
                        onDismiss: controller.dismissSaveProblem,
                        dismissLabel: s.clear,
                      ),
                  ],
                ),
              );
            },
          ),
          // ── Results (rebuild only when result/searching/empty state changes) ──
          Expanded(
            child: ValueListenableBuilder<int>(
              valueListenable: controller.resultsVersion,
              builder: (context, _, _) {
                final problem = controller.problem;
                final localHits = controller.localHits;
                final remoteHits = controller.remoteHits;
                final lyricMatches = controller.lyricMatches;
                final failedProviders = controller.failedProviders;
                final kindGapProviders = controller.kindGapProviders;
                final hasQuery = controller.hasQuery;
                final searching = controller.searching;
                // "No results" is only honest for a clean zero-hit answer.
                // When a failure or kind-gap banner already explains the
                // emptiness, showing "No results for …" alongside it would
                // contradict the banner, so the prompt stays hidden.
                final isEmpty =
                    hasQuery &&
                    !searching &&
                    problem == null &&
                    failedProviders.isEmpty &&
                    kindGapProviders.isEmpty &&
                    localHits.isEmpty &&
                    remoteHits.isEmpty &&
                    lyricMatches.isEmpty;

                Widget buildScroll(List<String> historyItems) => CustomScrollView(
                  key: const ValueKey('search-results-scroll'),
                  controller: _scrollController,
                  slivers: [
                    if (!hasQuery)
                      if (historyItems.isNotEmpty)
                        _recentSearchesSliver(
                          context: context,
                          items: historyItems,
                          gutter: gutter,
                          onSelect: _selectHistory,
                          onRemove: controller.removeHistory,
                          onClear: controller.clearHistory,
                        )
                      else
                        SliverFillRemaining(
                          child: _EmptyPrompt(
                            message: controller.unified ? s.emptyPrompt : s.emptyPromptLocal,
                          ),
                        )
                    else if (isEmpty)
                      SliverFillRemaining(
                        child: _EmptyPrompt(message: s.noResultsFor(controller.query)),
                      )
                    else ...[
                      if (searching)
                        const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: 24),
                            child: Center(
                              child: SizedBox(
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(strokeWidth: 2.4),
                              ),
                            ),
                          ),
                        ),
                      if (localHits.isNotEmpty) ...[
                        _SectionHeader(title: s.sectionLocal, gutter: gutter),
                        SliverPadding(
                          padding: EdgeInsets.symmetric(horizontal: gutter),
                          sliver: SliverList.separated(
                            itemCount: localHits.length,
                            separatorBuilder: (_, _) => const SizedBox(height: AppSpace.groupGap),
                            itemBuilder: (context, index) => SearchHitTile(
                              hit: localHits[index],
                              controller: controller,
                              onPlayLocal: _wrapTap(widget.onPlayLocal),
                              onOpenLocal: _wrapTap(widget.onOpenLocal),
                              first: index == 0,
                              last: index == localHits.length - 1,
                            ),
                          ),
                        ),
                      ],
                      if (remoteHits.isNotEmpty) ...[
                        _SectionHeader(title: s.sectionOnline, gutter: gutter),
                        SliverPadding(
                          padding: EdgeInsets.symmetric(horizontal: gutter),
                          sliver: SliverList.separated(
                            itemCount: remoteHits.length,
                            separatorBuilder: (_, _) => const SizedBox(height: AppSpace.groupGap),
                            itemBuilder: (context, index) => SearchHitTile(
                              hit: remoteHits[index],
                              controller: controller,
                              onPlayRemote: _wrapTap(widget.onPlayRemote),
                              onOpenRemote: _wrapTap(widget.onOpenRemote),
                              onHitSaved: widget.onHitSaved,
                              first: index == 0,
                              last: index == remoteHits.length - 1,
                            ),
                          ),
                        ),
                      ],
                      if (lyricMatches.isNotEmpty) ...[
                        _SectionHeader(title: s.sectionLyrics, gutter: gutter),
                        SliverPadding(
                          padding: EdgeInsets.symmetric(horizontal: gutter),
                          sliver: SliverList.separated(
                            itemCount: lyricMatches.length,
                            separatorBuilder: (_, _) => const SizedBox(height: AppSpace.groupGap),
                            itemBuilder: (context, index) => SearchLyricTile(
                              match: lyricMatches[index],
                              index: index,
                              first: index == 0,
                              last: index == lyricMatches.length - 1,
                            ),
                          ),
                        ),
                      ],
                      const SliverToBoxAdapter(child: SizedBox(height: AppSpace.feedBottom)),
                    ],
                  ],
                );
                final historyListenable = controller.historyListenable;
                if (!hasQuery && historyListenable != null) {
                  return ValueListenableBuilder<List<String>>(
                    valueListenable: historyListenable,
                    builder: (context, items, _) => buildScroll(items),
                  );
                }
                return buildScroll(const <String>[]);
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Floating M2 search header: 48 dp primary Back capsule + G2 pill search bar.
class _SearchHeader extends StatelessWidget {
  const _SearchHeader({
    required this.topPadding,
    required this.textController,
    required this.controller,
    required this.onBack,
    required this.hint,
  });

  final double topPadding;
  final TextEditingController textController;
  final UnifiedSearchController controller;
  final VoidCallback onBack;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final s = SearchStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final gutter = compactGutter(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.only(
        top: topPadding + AppSpace.topChromeOffset,
        left: gutter,
        right: gutter,
        bottom: 10,
      ),
      child: Row(
        children: [
          ExpressiveIconButton(
            key: const ValueKey('search-back'),
            tooltip: s.back,
            onPressed: onBack,
            actionIdentity: 'search-back',
            icon: Icon(Icons.arrow_back_rounded, color: colors.onPrimary),
            size: const Size.square(48),
            background: colors.primary,
            foreground: colors.onPrimary,
            restingRadius: AppRadius.pill,
            pressedRadius: AppRadius.pressed,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Material(
              color: colors.surface,
              shape: g2Border(BorderRadius.circular(AppRadius.pill)),
              clipBehavior: Clip.antiAlias,
              child: Semantics(
                label: s.searchFieldLabel,
                child: TextField(
                  key: const ValueKey('search-field'),
                  controller: textController,
                  style: text.titleMedium?.copyWith(color: colors.onSurface),
                  textAlignVertical: TextAlignVertical.center,
                  decoration: InputDecoration(
                    hintText: hint,
                    hintStyle: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                    filled: false,
                    isDense: false,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    prefixIcon: Padding(
                      padding: const EdgeInsetsDirectional.only(start: 14, end: 8),
                      child: Icon(Icons.search_rounded, size: 20, color: colors.onSurfaceVariant),
                    ),
                    prefixIconConstraints: const BoxConstraints(minWidth: 42, minHeight: 48),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: textController,
                      builder: (context, value, _) => value.text.isEmpty
                          ? const SizedBox.shrink()
                          : IconButton(
                              key: const ValueKey('search-clear'),
                              tooltip: s.clearSearchLabel,
                              onPressed: textController.clear,
                              icon: const Icon(Icons.close_rounded, size: 20),
                              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                              style: IconButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                foregroundColor: colors.onSurfaceVariant,
                              ),
                            ),
                    ),
                  ),
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => controller.submit(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Sliver section header with the shared M2 heading typography.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.gutter});

  final String title;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        gutter + 6,
        AppSpace.sectionGap,
        gutter + 6,
        AppSpace.headingBottom,
      ),
      sliver: SliverToBoxAdapter(
        child: Text(
          title,
          style: text.headlineSmall?.copyWith(color: colors.onSurface),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}

/// Accessible partial-failure banner listing unavailable providers.
class _PartialFailureBanner extends StatelessWidget {
  const _PartialFailureBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        key: const ValueKey('search-partial-failure-banner'),
        color: colors.surfaceContainerHigh,
        shape: g2Border(BorderRadius.circular(AppRadius.card)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.cloud_off_rounded, size: 20, color: colors.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(message, style: text.bodyMedium?.copyWith(color: colors.onSurface)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Accessible capability-gap hint listing providers that rejected the selected
/// result kind, so an empty kind screen still explains itself.
class _KindGapHintBanner extends StatelessWidget {
  const _KindGapHintBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        key: const ValueKey('search-kind-gap-banner'),
        color: colors.surfaceContainerHigh,
        shape: g2Border(BorderRadius.circular(AppRadius.card)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.info_outline_rounded, size: 20, color: colors.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(message, style: text.bodyMedium?.copyWith(color: colors.onSurface)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Typed error banner with optional Retry and Dismiss actions.
class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.message,
    required this.retryLabel,
    required this.onRetry,
    this.onDismiss,
    this.dismissLabel,
  });

  final String message;
  final String? retryLabel;
  final VoidCallback? onRetry;
  final VoidCallback? onDismiss;
  final String? dismissLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        key: const ValueKey('search-error-banner'),
        color: colors.surface,
        shape: g2Border(
          BorderRadius.circular(AppRadius.card),
          side: BorderSide(color: colors.outlineVariant),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.error_outline_rounded, size: 20, color: colors.onSurface),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(message, style: text.bodyMedium?.copyWith(color: colors.onSurface)),
                  ),
                  if (onDismiss != null)
                    IconButton(
                      key: const ValueKey('search-error-dismiss'),
                      tooltip: dismissLabel,
                      onPressed: onDismiss,
                      icon: const Icon(Icons.close_rounded, size: 18),
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        foregroundColor: colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
              if (onRetry != null && retryLabel != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 32),
                  child: TextButton(
                    key: const ValueKey('search-error-retry'),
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

/// Clean initial empty prompt / no-results state.
class _EmptyPrompt extends StatelessWidget {
  const _EmptyPrompt({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_rounded, size: 48, color: colors.outline),
            const SizedBox(height: 16),
            Text(
              message,
              style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

/// Builds a real sliver showing persisted recent queries when the search box is empty.
Widget _recentSearchesSliver({
  required BuildContext context,
  required List<String> items,
  required double gutter,
  required ValueChanged<String> onSelect,
  required ValueChanged<String> onRemove,
  required VoidCallback onClear,
}) {
  final s = SearchStrings.of(context);
  final colors = Theme.of(context).colorScheme;
  final text = Theme.of(context).textTheme;
  return SliverPadding(
    padding: EdgeInsets.fromLTRB(gutter, AppSpace.sectionGap, gutter, AppSpace.feedBottom),
    sliver: SliverList.list(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 6, right: 2, bottom: AppSpace.headingBottom),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  s.sectionRecent,
                  style: text.headlineSmall?.copyWith(color: colors.onSurface),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                key: const ValueKey('search-history-clear'),
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: onClear,
                child: Text(s.clearHistory),
              ),
            ],
          ),
        ),
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpace.groupGap),
          Material(
            key: ValueKey('search-history-item-$i'),
            color: colors.surface,
            shape: g2Border(
              BorderRadius.vertical(
                top: Radius.circular(i == 0 ? AppRadius.card : AppRadius.groupInner),
                bottom: Radius.circular(
                  i == items.length - 1 ? AppRadius.card : AppRadius.groupInner,
                ),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => onSelect(items[i]),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Row(
                  children: [
                    const SizedBox(width: 16),
                    Icon(Icons.history_rounded, size: 20, color: colors.onSurfaceVariant),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        items[i],
                        style: text.bodyLarge?.copyWith(color: colors.onSurface),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      key: ValueKey('search-history-remove-$i'),
                      tooltip: s.removeHistoryLabel(items[i]),
                      onPressed: () => onRemove(items[i]),
                      icon: const Icon(Icons.close_rounded, size: 18),
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        foregroundColor: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}
