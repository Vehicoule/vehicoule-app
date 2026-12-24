/// Pure Dart helper for computing which context tracks to enqueue after a tap.
///
/// When the user taps a track inside an ordered list context (album, playlist,
/// search results), the shell sends the ordered track ID list as
/// `PlaybackCommand.queueIds`. The Blood host resolves the tapped occurrence,
/// omits IDs without canonical metadata, and appends the returned suffix with
/// one batch enqueue after starting playback. Existing queue entries are never
/// replaced or reordered. This library isolates that decision so it can be
/// tested without Flutter, the bridge, or a running host.
library;

/// Default upper bound on how many context tracks a single tap may enqueue.
///
/// Matches the spirit of the 500-track context cap in `main.dart` while
/// keeping a single tap from flooding the queue with hundreds of entries.
const int defaultMaxContextEnqueue = 50;

/// Computes the bounded suffix of context tracks to enqueue after a tap.
///
/// Parameters:
/// - [contextTrackIds]: the ordered playable track IDs from the list context
///   (album, playlist, search results). May contain duplicate IDs — each
///   position is a distinct occurrence.
/// - [tappedIndex]: the index of the tapped track within [contextTrackIds].
/// - [existingQueueTrackIds]: the track IDs currently in the queue, in
///   playback order. Used only to avoid re-enqueueing a tail overlap; the
///   existing queue is never modified or replaced.
/// - [maxEnqueue]: upper bound on the number of tracks returned. Defaults to
///   [defaultMaxContextEnqueue].
/// - [unplayableTrackIds]: track IDs known to be missing or unplayable.
///   They are skipped in the result.
/// - [queuedPrefix]: number of leading candidates already matched in an
///   ordered queue context. This is combined with, rather than added to, the
///   tail overlap so the same occurrence is never skipped twice.
///
/// Returns the track IDs to append to the queue, in context order. The result
/// satisfies these invariants:
///
/// 1. **No replacement.** Existing queue entries are never removed, moved, or
///    modified. The result is purely additive.
/// 2. **No repeated queued prefix.** A tail overlap or an ordered matched
///    prefix is skipped so already-queued occurrences are not enqueued twice;
///    the larger of the two skip counts wins.
/// 3. **No collapsed duplicates.** Duplicate track IDs at distinct context
///    positions each produce a separate enqueue. Only the leading overlap or
///    matched prefix described in (2) is skipped; later duplicates are kept.
/// 4. **Missing/unplayable rows skipped.** IDs in [unplayableTrackIds] are
///    omitted from the result.
/// 5. **No wrap.** Tracks before [tappedIndex] are never enqueued. When the
///    tapped track is last, the result is empty.
/// 6. **Bounded.** At most [maxEnqueue] IDs are returned.
///
/// Throws [ArgumentError] when [tappedIndex] is out of range, [maxEnqueue]
/// is not positive, or [queuedPrefix] is negative.
List<String> computeQueueContextSuffix({
  required List<String> contextTrackIds,
  required int tappedIndex,
  required List<String> existingQueueTrackIds,
  int maxEnqueue = defaultMaxContextEnqueue,
  Set<String> unplayableTrackIds = const <String>{},
  int queuedPrefix = 0,
}) {
  if (tappedIndex < 0 || tappedIndex >= contextTrackIds.length) {
    throw ArgumentError.value(
      tappedIndex,
      'tappedIndex',
      'must be within 0..${contextTrackIds.length - 1}',
    );
  }
  if (maxEnqueue <= 0) {
    throw ArgumentError.value(maxEnqueue, 'maxEnqueue', 'must be positive');
  }
  if (queuedPrefix < 0) {
    throw ArgumentError.value(queuedPrefix, 'queuedPrefix', 'must be non-negative');
  }

  // No wrap: only tracks strictly after the tapped index are candidates.
  final candidateStart = tappedIndex + 1;
  if (candidateStart >= contextTrackIds.length) return const <String>[];

  // Build the candidate suffix, skipping unplayable rows.
  final candidates = <String>[
    for (var i = candidateStart; i < contextTrackIds.length; i++)
      if (!unplayableTrackIds.contains(contextTrackIds[i])) contextTrackIds[i],
  ];
  if (candidates.isEmpty) return const <String>[];

  // Skip the longest prefix of candidates that already appears as a suffix of
  // the existing queue. This avoids re-enqueueing tracks the user already has
  // queued at the tail, without touching any manual entries.
  var overlap = 0;
  final maxOverlap = candidates.length < existingQueueTrackIds.length
      ? candidates.length
      : existingQueueTrackIds.length;
  for (var length = maxOverlap; length > 0; length--) {
    var matches = true;
    for (var j = 0; j < length; j++) {
      if (candidates[j] != existingQueueTrackIds[existingQueueTrackIds.length - length + j]) {
        matches = false;
        break;
      }
    }
    if (matches) {
      overlap = length;
      break;
    }
  }

  if (queuedPrefix > overlap) overlap = queuedPrefix;
  if (overlap > candidates.length) overlap = candidates.length;

  final remaining = candidates.sublist(overlap);
  if (remaining.length <= maxEnqueue) return remaining;
  return remaining.sublist(0, maxEnqueue);
}
