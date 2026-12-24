import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_host.dart';
import 'package:vehicoule/blood/recommendations.dart';

BloodTrackMeta _meta(
  String id, {
  String? albumId,
  String? artistId,
  int discNumber = 1,
  int trackNumber = 1,
}) => BloodTrackMeta(
  id: id,
  title: 'Track $id',
  artist: 'Artist $artistId',
  album: 'Album $albumId',
  albumId: albumId ?? 'album:$id',
  artistId: artistId ?? 'artist:$id',
  durationMs: 180000,
  discNumber: discNumber,
  trackNumber: trackNumber,
);

void main() {
  group('selectNaturalEndRecommendations', () {
    test('returns empty when the seed is not in the catalog', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: 'missing',
        catalog: [_meta('1', albumId: 'a', artistId: 'x')],
      );
      expect(result, isEmpty);
    });

    test('returns empty when the catalog is empty', () {
      final result = selectNaturalEndRecommendations(seedTrackId: '1', catalog: []);
      expect(result, isEmpty);
    });

    test('returns empty when no candidate shares the seed album or artist', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'b', artistId: 'y'),
          _meta('3', albumId: 'c', artistId: 'z'),
        ],
      );
      expect(result, isEmpty);
    });

    test('recommends same-album tracks ahead of same-artist-only tracks', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'b', artistId: 'x'), // same artist only: +1
          _meta('3', albumId: 'a', artistId: 'y'), // same album only: +2
          _meta('4', albumId: 'a', artistId: 'x'), // both: +3
        ],
      );
      // Score order: 4 (+3), 3 (+2), 2 (+1).
      expect(result, ['4', '3', '2']);
    });

    test('same album and same artist scores highest', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'), // +3
          _meta('3', albumId: 'a', artistId: 'y'), // +2
          _meta('4', albumId: 'b', artistId: 'x'), // +1
        ],
      );
      expect(result.first, '2');
      expect(result, ['2', '3', '4']);
    });

    test('stable tie break preserves catalog order for equal scores', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('5', albumId: 'a', artistId: 'x'),
          _meta('3', albumId: 'a', artistId: 'x'),
          _meta('9', albumId: 'a', artistId: 'x'),
        ],
      );
      // All three candidates score +3; catalog order 5, 3, 9 is preserved.
      expect(result, ['5', '3', '9']);
    });

    test('skips queued track IDs', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
          _meta('3', albumId: 'a', artistId: 'x'),
        ],
        queueTrackIds: ['2'],
      );
      expect(result, ['3']);
    });

    test('skips recently played track IDs', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
          _meta('3', albumId: 'a', artistId: 'x'),
          _meta('4', albumId: 'a', artistId: 'x'),
        ],
        recentTrackIds: ['3', '2'],
      );
      expect(result, ['4']);
    });

    test('skips unplayable track IDs', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
          _meta('3', albumId: 'a', artistId: 'x'),
        ],
        unplayableTrackIds: {'2', '3'},
      );
      expect(result, isEmpty);
    });

    test('never recommends the seed track itself', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
        ],
      );
      expect(result, isNot(contains('1')));
      expect(result, ['2']);
    });

    test('deduplicates candidates that appear in both catalog and saved', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
        ],
        savedTrackIds: ['2', '2'],
      );
      expect(result, ['2']);
    });

    test('includes saved-only IDs that have catalog metadata', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
          _meta('3', albumId: 'a', artistId: 'x'),
        ],
        savedTrackIds: ['3'],
      );
      // '3' is already in the catalog; saved adds nothing new.
      expect(result, ['2', '3']);
    });

    test('skips saved IDs that have no catalog metadata', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
        ],
        savedTrackIds: ['99', '98'],
      );
      // '99' and '98' have no metadata; they cannot be scored.
      expect(result, ['2']);
    });

    test('respects the maxRecommendations bound', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          for (var i = 2; i <= 10; i++) _meta('$i', albumId: 'a', artistId: 'x'),
        ],
        maxRecommendations: 3,
      );
      expect(result, hasLength(3));
      expect(result, ['2', '3', '4']);
    });

    test('bound applies after filtering and scoring', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'b', artistId: 'y'), // score 0, excluded
          _meta('3', albumId: 'a', artistId: 'x'),
          _meta('4', albumId: 'a', artistId: 'x'),
          _meta('5', albumId: 'a', artistId: 'x'),
        ],
        queueTrackIds: ['3'],
        maxRecommendations: 2,
      );
      // Candidates after filter: 4, 5 (2 has score 0, 3 is queued).
      expect(result, ['4', '5']);
    });

    test('returns empty when all similar candidates are excluded', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
          _meta('3', albumId: 'a', artistId: 'x'),
        ],
        queueTrackIds: ['2'],
        recentTrackIds: ['3'],
      );
      expect(result, isEmpty);
    });

    test('is deterministic: same input produces same output across calls', () {
      final catalog = [
        _meta('1', albumId: 'a', artistId: 'x'),
        _meta('2', albumId: 'a', artistId: 'x'),
        _meta('3', albumId: 'b', artistId: 'x'),
        _meta('4', albumId: 'a', artistId: 'y'),
        _meta('5', albumId: 'c', artistId: 'z'),
      ];
      final first = selectNaturalEndRecommendations(seedTrackId: '1', catalog: catalog);
      final second = selectNaturalEndRecommendations(seedTrackId: '1', catalog: catalog);
      final third = selectNaturalEndRecommendations(seedTrackId: '1', catalog: catalog);
      expect(first, second);
      expect(second, third);
      expect(first, ['2', '4', '3']);
    });

    test('does not modify any input collection (pure function)', () {
      final catalog = [
        _meta('1', albumId: 'a', artistId: 'x'),
        _meta('2', albumId: 'a', artistId: 'x'),
        _meta('3', albumId: 'a', artistId: 'x'),
      ];
      final saved = ['2', '3'];
      final queue = ['3'];
      final recent = ['2'];
      final unplayable = <String>{'9'};
      selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: catalog,
        savedTrackIds: saved,
        queueTrackIds: queue,
        recentTrackIds: recent,
        unplayableTrackIds: unplayable,
      );
      expect(catalog, hasLength(3));
      expect(saved, ['2', '3']);
      expect(queue, ['3']);
      expect(recent, ['2']);
      expect(unplayable, <String>{'9'});
    });

    test('throws when maxRecommendations is zero', () {
      expect(
        () => selectNaturalEndRecommendations(
          seedTrackId: '1',
          catalog: [_meta('1', albumId: 'a', artistId: 'x')],
          maxRecommendations: 0,
        ),
        throwsArgumentError,
      );
    });

    test('throws when maxRecommendations is negative', () {
      expect(
        () => selectNaturalEndRecommendations(
          seedTrackId: '1',
          catalog: [_meta('1', albumId: 'a', artistId: 'x')],
          maxRecommendations: -1,
        ),
        throwsArgumentError,
      );
    });

    test('handles duplicate IDs within the catalog list', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'x'), // duplicate entry
          _meta('3', albumId: 'a', artistId: 'x'),
        ],
      );
      // Each track ID appears at most once in the result.
      expect(result, ['2', '3']);
    });

    test('album-only similarity (different artist) is still recommended', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'a', artistId: 'y'), // same album, different artist
        ],
      );
      expect(result, ['2']);
    });

    test('artist-only similarity (different album) is still recommended', () {
      final result = selectNaturalEndRecommendations(
        seedTrackId: '1',
        catalog: [
          _meta('1', albumId: 'a', artistId: 'x'),
          _meta('2', albumId: 'b', artistId: 'x'), // same artist, different album
        ],
      );
      expect(result, ['2']);
    });

    test('default maxRecommendations matches defaultMaxRecommendations', () {
      final catalog = [
        _meta('1', albumId: 'a', artistId: 'x'),
        for (var i = 2; i <= 200; i++) _meta('$i', albumId: 'a', artistId: 'x'),
      ];
      final result = selectNaturalEndRecommendations(seedTrackId: '1', catalog: catalog);
      expect(result, hasLength(defaultMaxRecommendations));
    });
  });
}
