/// Pure Dart helper for selecting deterministic recommendation tracks after a
/// track ends naturally.
///
/// When the active load finishes and the Blood queue is exhausted, the shell
/// may opt in to extending playback with similar tracks. This library isolates
/// that decision so it can be tested without Flutter, the bridge, or a running
/// host. The caller passes real host state — the canonical [BloodTrackMeta]
/// catalog, saved track IDs, current queue IDs, and recent listening history —
/// and receives a bounded, ordered list of track IDs to enqueue. No IO, no
/// timers, no randomness: the same input always produces the same output.
library;

import 'blood_track_meta.dart';

/// Default upper bound on how many tracks a single natural-end recommendation
/// may return.
///
/// Aligns with [defaultMaxContextEnqueue] so a natural end never floods the
/// queue with more entries than a single manual tap may enqueue.
const int defaultMaxRecommendations = 50;

/// Computes a deterministic, bounded list of track IDs similar to the seed
/// track that just ended naturally.
///
/// Parameters:
/// - [seedTrackId]: the canonical track ID that just finished playing. Its
///   [BloodTrackMeta] must be present in [catalog]; otherwise the result is
///   empty because similarity cannot be computed.
/// - [catalog]: the real canonical metadata entries known to the host. Each
///   entry is a recommendation candidate. The list order is significant: it
///   is the stable tie-break order for equal-scored candidates.
/// - [savedTrackIds]: additional candidate IDs from the saved library. IDs
///   already present in [catalog] are deduplicated; IDs without catalog
///   metadata are skipped (they are unplayable for scoring purposes).
/// - [queueTrackIds]: track IDs currently in the queue, in playback order.
///   They are skipped so a recommendation never duplicates a queued entry.
/// - [recentTrackIds]: recently played track IDs, most recent first. They are
///   skipped so a recommendation never immediately repeats recent listening.
/// - [unplayableTrackIds]: track IDs known to be missing or unplayable.
///   They are skipped in the result.
/// - [maxRecommendations]: upper bound on the number of track IDs returned.
///   Defaults to [defaultMaxRecommendations].
///
/// Similarity scoring against the seed track:
/// - Same `albumId`: +2 (strongest signal — same album)
/// - Same `artistId`: +1 (weaker signal — same artist, different album)
/// - Both: +3 (cumulative)
/// - Neither: score 0 — the candidate is not similar enough and is excluded.
///
/// Returns the recommended track IDs, highest score first. The result
/// satisfies these invariants:
///
/// 1. **Deterministic.** The same input always produces the same output. No
///    randomness, no wall-clock, no IO.
/// 2. **Stable tie break.** Candidates with equal scores keep their relative
///    order from the input (catalog order first, then saved-only IDs).
/// 3. **No queued repeats.** IDs in [queueTrackIds] are never returned.
/// 4. **No recent repeats.** IDs in [recentTrackIds] are never returned.
/// 5. **No duplicates.** The seed itself is never returned, and each track ID
///    appears at most once in the result.
/// 6. **No unplayable rows.** IDs in [unplayableTrackIds] or without catalog
///    metadata are omitted.
/// 7. **Similarity gated.** Only candidates sharing the seed's `albumId` or
///    `artistId` are returned; unrelated tracks are never recommended.
/// 8. **Bounded.** At most [maxRecommendations] IDs are returned.
/// 9. **Pure.** No input list or set is modified.
///
/// Throws [ArgumentError] when [maxRecommendations] is not positive.
List<String> selectNaturalEndRecommendations({
  required String seedTrackId,
  required List<BloodTrackMeta> catalog,
  List<String> savedTrackIds = const <String>[],
  List<String> queueTrackIds = const <String>[],
  List<String> recentTrackIds = const <String>[],
  Set<String> unplayableTrackIds = const <String>{},
  int maxRecommendations = defaultMaxRecommendations,
}) {
  if (maxRecommendations <= 0) {
    throw ArgumentError.value(maxRecommendations, 'maxRecommendations', 'must be positive');
  }

  // Index the catalog by track ID for lookup and seed resolution.
  final catalogById = <String, BloodTrackMeta>{};
  for (final meta in catalog) {
    catalogById[meta.id] = meta;
  }

  final seed = catalogById[seedTrackId];
  if (seed == null) return const <String>[];

  // Build the exclusion set: queued, recent, unplayable, and the seed itself.
  final excluded = <String>{
    seedTrackId,
    ...queueTrackIds,
    ...recentTrackIds,
    ...unplayableTrackIds,
  };

  // Build the ordered candidate pool: catalog order first, then saved-only
  // IDs that have catalog metadata. Each ID appears at most once.
  final candidateIds = <String>[];
  final seenCandidates = <String>{};
  for (final meta in catalog) {
    if (seenCandidates.add(meta.id)) candidateIds.add(meta.id);
  }
  for (final id in savedTrackIds) {
    if (seenCandidates.add(id) && catalogById.containsKey(id)) {
      candidateIds.add(id);
    }
  }

  // Score each candidate against the seed and keep only similar, non-excluded
  // tracks. Decorate with the original index for a stable tie break.
  final scored = <({String id, int score, int index})>[];
  for (var i = 0; i < candidateIds.length; i++) {
    final id = candidateIds[i];
    if (excluded.contains(id)) continue;
    final meta = catalogById[id]!;
    var score = 0;
    if (seed.albumId.isNotEmpty && meta.albumId == seed.albumId) score += 2;
    if (seed.artistId.isNotEmpty && meta.artistId == seed.artistId) score += 1;
    if (score == 0) continue;
    scored.add((id: id, score: score, index: i));
  }

  // Stable sort: score descending, then original candidate order ascending.
  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    return a.index.compareTo(b.index);
  });

  // Take at most maxRecommendations, deduplicating by ID (the stable sort
  // already guarantees uniqueness, but guard defensively).
  final result = <String>[];
  final seenResult = <String>{};
  for (final entry in scored) {
    if (result.length >= maxRecommendations) break;
    if (seenResult.add(entry.id)) result.add(entry.id);
  }
  return result;
}
