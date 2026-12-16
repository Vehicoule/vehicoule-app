import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/playback.g.dart';

/// Serves artwork from the Android debug bundle during widget tests.
class ArtworkBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => key.endsWith('.jpg')
      ? ByteData.sublistView(
          File('android/app/src/debug/assets/flutter_assets/$key').readAsBytesSync(),
        )
      : rootBundle.load(key);
}

/// Loads the app fonts so text measurements match the real UI.
Future<void> loadPlayerFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (final (name, path) in [
      ('Google Sans Flex', 'fonts/GoogleSansFlex.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
    ]) {
      final loader = FontLoader(name)..addFont(rootBundle.load(path));
      await loader.load();
    }
  });
}

/// Pumps through sheet transitions and settles remaining animations.
Future<void> settleSheet(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 2));
  await tester.pumpAndSettle();
}

const _catalog = [
  ('sillage', 'Sillage', 'Lina Mora'),
  ('outside', 'Outside In', 'Milo Jane'),
  ('mauve', 'Mauve', 'Romy Vale'),
  ('altitude', 'Altitude', 'Orée & Milo Jane'),
  ('vallee', 'Vallée', 'Avril'),
  ('rivages', 'Rivages', 'Lina Mora'),
  ('mirage', 'Mirage', 'Lune'),
  ('braise', 'Braise', 'Nora Vale'),
  ('lowlights', 'Low Light', 'Nils Bay'),
  ('daybreak', 'Daybreak', 'Vehicoule'),
];

/// Full catalog with real artists and artwork for layout tests.
List<Track> playerTracks({String? firstTitle}) => [
  for (final (i, a) in _catalog.indexed)
    Track(
      id: a.$1,
      artist: a.$3,
      title: i == 0 && firstTitle != null ? firstTitle : a.$2,
      liked: a.$1 == 'outside',
      artworkAsset: '${a.$1}.jpg',
    ),
];

/// Minimal catalog without artwork for sheet interaction tests.
List<Track> sheetTracks({int count = 10}) => [
  for (final a in _catalog.take(count))
    Track(id: a.$1, title: a.$2, artist: 'Artist', liked: false),
];
