import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/explore/explore_repository.dart';

void main() {
  test('release always disables local Explore, profile requires opt-in', () {
    for (final define in [false, true]) {
      for (final debug in [false, true]) {
        expect(
          resolveUseLocalExplore(isDebug: debug, isRelease: true, localExploreDefine: define),
          isFalse,
        );
        expect(
          resolveUseLocalExplore(isDebug: debug, isRelease: false, localExploreDefine: define),
          debug || define,
        );
      }
    }
    expect(
      useLocalExplore,
      resolveUseLocalExplore(
        isDebug: kDebugMode,
        isRelease: kReleaseMode,
        localExploreDefine: const bool.fromEnvironment('VEHICOULE_LOCAL_EXPLORE'),
      ),
    );
    expect(ExploreCatalogSource.defaultSource, isA<LocalDebugExploreSource>());
  });
}
