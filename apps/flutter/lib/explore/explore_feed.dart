import 'package:material_ui/material_ui.dart';

import '../home/edge_fade.dart';
import '../music/category_blocks.dart';
import '../music/track_actions.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../ui/text.dart';
import '../ui/tokens.dart';
import 'explore_model.dart';
import 'region_picker.dart';

class ExploreFeed extends StatelessWidget {
  const ExploreFeed({
    super.key,
    required this.scroll,
    required this.header,
    required this.catalog,
    required this.region,
    required this.onRegionChanged,
    required this.scope,
    required this.slivers,
    this.categoryId,
    this.title,
    this.subtitle,
    this.bottomSpace = true,
  });

  final ScrollController scroll;
  final double header;
  final ExploreCatalog catalog;
  final ExploreRegion region;
  final ValueChanged<ExploreRegion>? onRegionChanged;
  final String scope;
  final String? categoryId, title, subtitle;
  final bool bottomSpace;
  final List<Widget> Function(double width, double gutter, Widget? regionChip) slivers;

  @override
  Widget build(BuildContext context) {
    final chip = catalog.regions.length > 1
        ? RegionPickerChip(
            toggleKey: ValueKey('$scope-region-toggle'),
            header: header,
            region: region,
            regions: catalog.regions,
            onSelected: onRegionChanged ?? (_) {},
            actionScope: categoryId == null ? '$scope-region' : ('$scope-region', categoryId!),
          )
        : null;
    return LayoutBuilder(
      builder: (context, bounds) {
        final gutter = compactGutter(bounds.maxWidth);
        return FeedViewport(
          height: bounds.maxHeight,
          scroll: scroll,
          header: header,
          gutter: gutter,
          child: ScrollNotificationObserver(
            child: CustomScrollView(
              controller: scroll,
              slivers: [
                SliverToBoxAdapter(child: SizedBox(height: header + 4)),
                if (title != null)
                  SliverToBoxAdapter(
                    child: SubpageHeaderBar(
                      title: title!,
                      subtitle: subtitle,
                      header: header,
                      gutter: gutter,
                      trailing: chip,
                    ),
                  ),
                ...slivers(bounds.maxWidth, gutter, chip),
                if (bottomSpace)
                  const SliverToBoxAdapter(child: SizedBox(height: AppSpace.feedBottom)),
              ],
            ),
          ),
        );
      },
    );
  }
}

MediaCardItem playableMediaCard(
  TrackActions actions,
  Track? track, {
  required Object scope,
  required String title,
  required String? artworkAsset,
  String? subtitle,
  String? badge,
  String? semanticLabel,
  Object? fallbackId,
  VoidCallback? openCategory,
  String? onTapHint,
}) => MediaCardItem(
  title: title,
  subtitle: subtitle,
  artworkAsset: artworkAsset,
  badge: badge,
  semanticLabel: semanticLabel,
  pressIdentity: track == null
      ? (actions.playbackIdentity, scope, fallbackId)
      : actions.playIdentity(track, scope),
  onTap: track == null ? openCategory : actions.play(track),
  onTapHint: track == null ? onTapHint : null,
  selected: track != null && actions.isSelected(track),
  active: track != null && actions.isActive(track),
);
