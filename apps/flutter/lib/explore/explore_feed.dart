import 'package:material_ui/material_ui.dart';

import '../music/category_blocks.dart';
import '../music/track_actions.dart';
import '../music/weighted_card_carousel.dart';
import '../playback.g.dart';
import '../ui/feed.dart';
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
  final List<Widget> Function(Widget? regionChip) slivers;

  @override
  Widget build(BuildContext context) {
    final chip = catalog.regions.length > 1
        ? RegionPickerChip(
            toggleKey: ValueKey('$scope-region-toggle'),
            region: region,
            regions: catalog.regions,
            onSelected: onRegionChanged ?? (_) {},
            actionScope: categoryId == null ? '$scope-region' : ('$scope-region', categoryId!),
          )
        : null;
    return Feed(
      key: PageStorageKey(('music', 'explore', scope, categoryId, 'feed')),
      scroll: scroll,
      header: header,
      top: header + 4,
      bottom: bottomSpace ? AppSpace.feedBottom : 0,
      slivers: [
        if (title != null)
          SliverToBoxAdapter(
            child: SubpageHeaderBar(title: title!, subtitle: subtitle, trailing: chip),
          ),
        ...slivers(chip),
      ],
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
