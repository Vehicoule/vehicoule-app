import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/queue_context.dart';

void main() {
  group('computeQueueContextSuffix', () {
    test('returns tracks after the tapped index in context order', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c', 'd', 'e'],
        tappedIndex: 1,
        existingQueueTrackIds: [],
      );
      expect(result, ['c', 'd', 'e']);
    });

    test('returns empty when the tapped track is last (no wrap)', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c'],
        tappedIndex: 2,
        existingQueueTrackIds: [],
      );
      expect(result, isEmpty);
    });

    test('returns empty when context has a single track', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a'],
        tappedIndex: 0,
        existingQueueTrackIds: [],
      );
      expect(result, isEmpty);
    });

    test('never enqueues tracks before the tapped index (no wrap)', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c', 'd'],
        tappedIndex: 2,
        existingQueueTrackIds: [],
      );
      expect(result, ['d']);
      expect(result, isNot(contains('a')));
      expect(result, isNot(contains('b')));
    });

    test('skips a queued tail overlap (no repeated prefix)', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c', 'd', 'e'],
        tappedIndex: 1,
        existingQueueTrackIds: ['x', 'y', 'c', 'd'],
      );
      // Queue tail [c, d] matches suffix head [c, d]; only [e] is new.
      expect(result, ['e']);
    });

    test('skips partial tail overlap of length one', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c', 'd'],
        tappedIndex: 0,
        existingQueueTrackIds: ['z', 'b'],
      );
      // Queue tail [b] matches suffix head [b]; result is [c, d].
      expect(result, ['c', 'd']);
    });

    test('does not skip when queue tail only partially matches suffix head', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c', 'd'],
        tappedIndex: 0,
        existingQueueTrackIds: ['b', 'x'],
      );
      // Queue tail is [b, x] which does not match suffix head [b, c].
      // The full suffix [b, c, d] is enqueued.
      expect(result, ['b', 'c', 'd']);
    });

    test('preserves duplicate occurrences at distinct positions', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'a', 'c'],
        tappedIndex: 0,
        existingQueueTrackIds: [],
      );
      // Both occurrences of 'a' after the tap are enqueued.
      expect(result, ['b', 'a', 'c']);
    });

    test('preserves duplicates even when the first is in the queue tail', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'a', 'c'],
        tappedIndex: 0,
        existingQueueTrackIds: ['b'],
      );
      // Queue tail [b] overlaps suffix head [b]; the second 'a' is a distinct
      // occurrence and is still enqueued.
      expect(result, ['a', 'c']);
    });

    test('skips unplayable track IDs', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c', 'd', 'e'],
        tappedIndex: 0,
        existingQueueTrackIds: [],
        unplayableTrackIds: {'c', 'e'},
      );
      expect(result, ['b', 'd']);
    });

    test('skips unplayable rows before computing overlap', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'X', 'c', 'd'],
        tappedIndex: 0,
        existingQueueTrackIds: ['b', 'c'],
        unplayableTrackIds: {'X'},
      );
      // Candidates after filtering: [b, c, d]. Queue tail [b, c] overlaps.
      expect(result, ['d']);
    });

    test('respects maxEnqueue bound', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c', 'd', 'e', 'f', 'g'],
        tappedIndex: 0,
        existingQueueTrackIds: [],
        maxEnqueue: 3,
      );
      expect(result, ['b', 'c', 'd']);
    });

    test('bound applies after overlap skip', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c', 'd', 'e', 'f'],
        tappedIndex: 0,
        existingQueueTrackIds: ['b', 'c'],
        maxEnqueue: 2,
      );
      // Candidates: [b, c, d, e, f]. Overlap [b, c] skipped. Remaining
      // [d, e, f] truncated to 2.
      expect(result, ['d', 'e']);
    });

    test('does not modify the existing queue (pure function)', () {
      final queue = ['x', 'y', 'z'];
      computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c'],
        tappedIndex: 0,
        existingQueueTrackIds: queue,
      );
      expect(queue, ['x', 'y', 'z']);
    });

    test('throws when tappedIndex is negative', () {
      expect(
        () => computeQueueContextSuffix(
          contextTrackIds: ['a', 'b'],
          tappedIndex: -1,
          existingQueueTrackIds: [],
        ),
        throwsArgumentError,
      );
    });

    test('throws when tappedIndex is out of range', () {
      expect(
        () => computeQueueContextSuffix(
          contextTrackIds: ['a', 'b'],
          tappedIndex: 2,
          existingQueueTrackIds: [],
        ),
        throwsArgumentError,
      );
    });

    test('throws when maxEnqueue is not positive', () {
      expect(
        () => computeQueueContextSuffix(
          contextTrackIds: ['a', 'b'],
          tappedIndex: 0,
          existingQueueTrackIds: [],
          maxEnqueue: 0,
        ),
        throwsArgumentError,
      );
    });

    test('handles empty existing queue', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c'],
        tappedIndex: 0,
        existingQueueTrackIds: [],
      );
      expect(result, ['b', 'c']);
    });

    test('handles overlap longer than candidate suffix', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b'],
        tappedIndex: 0,
        existingQueueTrackIds: ['x', 'y', 'b'],
      );
      // Candidate suffix is just [b]. Queue tail [b] fully overlaps.
      expect(result, isEmpty);
    });

    test('handles all candidates unplayable', () {
      final result = computeQueueContextSuffix(
        contextTrackIds: ['a', 'b', 'c'],
        tappedIndex: 0,
        existingQueueTrackIds: [],
        unplayableTrackIds: {'b', 'c'},
      );
      expect(result, isEmpty);
    });
  });
}
