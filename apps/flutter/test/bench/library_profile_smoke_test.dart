// Offline host widget smoke test for the isolated Library profile workload.
//
// Runs the exact `runLibraryProfileWorkload` against real `LibraryFlow` and
// `AlbumDirectoryPage` widgets without a physical device or JNI library.
// Host `TestWidgetsFlutterBinding` does not emit real GPU FrameTiming batches,
// so frame timing validation is exercised in `library_profile_test.py` while
// this test verifies widget scenarios, pagination, density changes, concurrent
// refresh during scrolling, first-content latency fields, and process RSS fields.

import 'dart:ui' show FrameTiming, Size;

import 'package:flutter_test/flutter_test.dart';

import 'library_profile_workload.dart';

void main() {
  testWidgets('library profile workload exercises all five scenarios offline', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    var fakeUs = 100000;
    final frames = <FrameTiming>[];

    final report = await runLibraryProfileWorkload(
      tester,
      liveTimings: false,
      refreshHz: 120.0,
      frames: frames,
      nowUs: () {
        fakeUs += 16667;
        return fakeUs;
      },
      readRefreshHz: () => 120.0,
    );

    expect(report['schema'], 1);
    expect(report['workload'], 'library_profile');
    expect(report['rss_note'], contains('not Dart retained heap'));

    final scenarios = report['scenarios']! as Map<String, Object>;
    expect(scenarios.keys, containsAll(libraryProfileScenarios));

    for (final name in libraryProfileScenarios) {
      final row = scenarios[name]! as Map<String, Object>;
      expect(row['legs'], greaterThanOrEqualTo(1), reason: '$name legs');
      expect(row['sample_count'], 0, reason: 'host widget test produces no GPU FrameTimings');
      final rss = row['process_rss_bytes']! as Map<String, Object?>;
      expect(rss.keys, containsAll(<String>['before', 'after']));
      for (final value in rss.values) {
        if (value != null) expect(value, greaterThanOrEqualTo(0));
      }
    }

    final empty = scenarios['empty_hub']! as Map<String, Object>;
    expect(empty['items_rendered'], 0);
    expect(empty['first_content_us'], isA<int>());

    final sparse = scenarios['sparse_collection']! as Map<String, Object>;
    expect(sparse['items_rendered'], 4);
    expect(sparse['first_content_us'], isA<int>());
    expect(sparse['directory_first_content_us'], isA<int>());

    final large = scenarios['large_scroll']! as Map<String, Object>;
    expect(large['items_total'], 240);
    expect(large['items_loaded'], greaterThanOrEqualTo(80));
    expect(large['first_content_us'], isA<int>());

    final density = scenarios['density_change']! as Map<String, Object>;
    final cols = density['columns_visited']! as List<int>;
    expect(cols.length, 5);
    expect(cols[1], greaterThan(cols[0]));
    expect(cols, [cols.first, cols[1], cols.first, cols[1], cols.first]);

    final refresh = scenarios['refresh_during_scroll']! as Map<String, Object>;
    expect(refresh['revision_before'], 1);
    expect(refresh['revision_after'], 2);
    expect(refresh['items_loaded'], greaterThanOrEqualTo(80));
  });
}
