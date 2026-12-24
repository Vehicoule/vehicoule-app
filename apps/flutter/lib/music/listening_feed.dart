import 'package:material_ui/material_ui.dart';

import '../playback.g.dart';
import '../strings.dart';
import '../ui/connected_button_group.dart';
import '../ui/feed.dart';
import '../ui/tokens.dart';
import 'media_card.dart';
import 'media_collection.dart';
import 'media_row.dart';
import 'track_actions.dart';

class ListeningFeed extends StatelessWidget {
  const ListeningFeed({
    super.key,
    required this.scroll,
    required this.header,
    required this.view,
    required this.onChange,
    required this.tracks,
    required this.actions,
    required this.scope,
    required this.busy,
    required this.failed,
    required this.more,
    required this.load,
  });

  final ScrollController scroll;
  final double header;
  final ListeningView view;
  final ValueChanged<ListeningView> onChange;
  final List<Track> tracks;
  final TrackActions actions;
  final Object? scope;
  final bool busy, failed, more;
  final VoidCallback load;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final history = view == ListeningView.history;
    final periods = {
      ListeningView.days30: s.days30,
      ListeningView.months6: s.months6,
      ListeningView.year: s.year,
    };
    final local = MaterialLocalizations.of(context);
    DateTime? date(int i) {
      final ms = tracks[i].listening!.startedAtMs;
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    }

    bool startsDay(int i) => i == 0 || !DateUtils.isSameDay(date(i), date(i - 1));
    MediaCardItem podium(int i) {
      final track = tracks[i];
      final info = track.listening!;
      final delta = info.delta;
      final rank = s.rankLabel(i + 1);
      final count = s.playCount(info.plays);
      return playableMediaCard(
        actions,
        track,
        scope: (scope, view, i),
        title: track.title,
        artworkAsset: track.artworkAsset,
        subtitle: [count, if (track.artist.isNotEmpty) track.artist].join(' · '),
        badge: delta == null ? rank : '$rank  ${delta > 0 ? '+' : ''}$delta',
        semanticLabel: [
          track.title,
          track.artist,
          count,
          if (delta != null) s.rankDeltaLabel(delta),
        ].join(', '),
      );
    }

    final start = history ? 0 : 3;
    return Feed(
      scroll: scroll,
      header: header,
      top: header + 4,
      slivers: [
        SliverToBoxAdapter(child: SubpageHeaderBar(title: history ? s.listeningHistory : s.myTop)),
        if (!history) ...[
          FeedInset(
            bottom: 16,
            sliver: SliverToBoxAdapter(
              child: ConnectedButtonGroup(
                selectedIndex: periods.keys.toList().indexOf(view),
                segments: [
                  for (final entry in periods.entries)
                    ConnectedButtonSegment(
                      label: entry.value,
                      actionIdentity: (view, entry.key),
                      onPressed: () => onChange(entry.key),
                    ),
                ],
              ),
            ),
          ),
          if (tracks.isNotEmpty)
            SliverToBoxAdapter(
              child: MediaCollection.podium(
                key: ValueKey(view),
                items: List.generate(tracks.length.clamp(0, 3), podium),
              ),
            ),
        ],
        if (tracks.length > start)
          FeedInset(
            top: history ? 0 : 12,
            sliver: SliverList.builder(
              itemCount: tracks.length - start,
              itemBuilder: (_, index) {
                final i = start + index;
                final track = tracks[i];
                final info = track.listening!;
                final first = history ? startsDay(i) : index == 0;
                final last = i == tracks.length - 1 || (history && startsDay(i + 1));
                final timestamp = history ? date(i) : null;
                final detail = history && timestamp != null
                    ? local.formatTimeOfDay(
                        TimeOfDay.fromDateTime(timestamp),
                        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
                      )
                    : history
                    ? null
                    : s.playCount(info.plays);
                return Column(
                  key: ValueKey(info.occurrence ?? track.id),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (history && first)
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          6,
                          index == 0 ? 0 : AppSpace.sectionGap,
                          0,
                          AppSpace.headingBottom,
                        ),
                        child: FeedHeadingBox(
                          title: timestamp == null
                              ? s.earlierListening
                              : local.formatFullDate(timestamp),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpace.groupGap),
                      child: TrackMediaRow(
                        track: track,
                        first: first,
                        last: last,
                        selected: actions.isSelected(track),
                        active: actions.isActive(track),
                        playIdentity: actions.playIdentity(track, (scope, view, info.occurrence)),
                        onPlay: actions.play(track),
                        onFavorite: actions.favorite(track),
                        subtitle: [?detail, if (track.artist.isNotEmpty) track.artist].join(' · '),
                        rank: history ? null : i + 1,
                        rankDelta: info.delta,
                        deltaSemanticLabel: info.delta == null
                            ? null
                            : s.rankDeltaLabel(info.delta!),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        if (failed || busy || more)
          FeedInset(
            top: 16,
            sliver: SliverToBoxAdapter(
              child: Center(
                child: busy
                    ? Semantics(liveRegion: true, child: Text(s.loadingLibrary))
                    : Column(
                        children: [
                          if (failed) Text(s.listeningFailed),
                          TextButton(onPressed: load, child: Text(failed ? s.retry : s.moreLikes)),
                        ],
                      ),
              ),
            ),
          )
        else if (tracks.isEmpty)
          MediaCollection.empty(message: s.noListening),
      ],
    );
  }
}
