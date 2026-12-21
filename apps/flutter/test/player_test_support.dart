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

/// Formats evenly-spaced LRC synced lyrics for widget tests exercising
/// [PlayerSheet] and [SyncedLyricsView] with real LRC timestamps.
LyricsResult testSyncedLyrics({List<String>? lines, bool french = false, int durationMs = 45000}) {
  final source =
      lines ??
      (french
          ? const [
              'Quand la nuit descend',
              'Les lumières du port',
              'Dessinent sur la mer',
              'Une ville à l’envers',
              'On remonte le quai',
              'Sans regarder l’heure',
              'Au bout de la jetée',
              'Il reste un peu de jour',
            ]
          : const [
              'When the evening falls',
              'All the harbour lights',
              'Draw across the water',
              'An upside-down town',
              'We walk up the quay',
              'Losing track of time',
              'At the end of the pier',
              'A little daylight stays',
            ]);
  final buffer = StringBuffer();
  for (var i = 0; i < source.length; i++) {
    final ms = ((i * durationMs) / source.length).ceil();
    final minutes = (ms ~/ 60000).toString().padLeft(2, '0');
    final seconds = ((ms % 60000) ~/ 1000).toString().padLeft(2, '0');
    final millis = (ms % 1000).toString().padLeft(3, '0');
    buffer.writeln('[$minutes:$seconds.$millis]${source[i]}');
  }
  return LyricsResult(status: LyricsStatus.text, synced: buffer.toString());
}
