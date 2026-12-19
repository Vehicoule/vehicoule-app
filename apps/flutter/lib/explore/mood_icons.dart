import 'package:material_ui/material_ui.dart';

import 'explore_model.dart';

/// Exhaustive rounded Material icon mapping for [ExploreMoodIcon].
IconData moodIconData(ExploreMoodIcon icon) => switch (icon) {
  ExploreMoodIcon.focus => Icons.headphones_rounded,
  ExploreMoodIcon.chill => Icons.spa_rounded,
  ExploreMoodIcon.workout => Icons.fitness_center_rounded,
  ExploreMoodIcon.commute => Icons.directions_transit_rounded,
  ExploreMoodIcon.party => Icons.celebration_rounded,
  ExploreMoodIcon.energy => Icons.bolt_rounded,
  ExploreMoodIcon.sleep => Icons.bedtime_rounded,
  ExploreMoodIcon.feelGood => Icons.wb_sunny_rounded,
};
