import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

Future<
  ({
    ValueNotifier<({Track track, int loadId})> selection,
    ValueNotifier<Position?> progress,
    Track trackA,
    Track trackB,
  })
>
_mountPlayerSheet(WidgetTester tester) async {
  const size = Size(400, 890);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await loadPlayerFonts(tester);

  final tracks = sheetTracks();
  final trackA = tracks[0];
  final trackB = tracks[1];

  final selection = ValueNotifier<({Track track, int loadId})>((track: trackA, loadId: 1));
  addTearDown(selection.dispose);
  final progress = ValueNotifier<Position?>(
    Position(positionMs: 0, durationMs: 45000, advancing: false, loadId: 1),
  );
  addTearDown(progress.dispose);

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: playerTheme(Brightness.light),
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('fr')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: const MediaQueryData(
          disableAnimations: false,
          size: size,
          padding: EdgeInsets.only(top: 44, bottom: 24),
          devicePixelRatio: 3,
        ),
        child: ValueListenableBuilder<({Track track, int loadId})>(
          valueListenable: selection,
          builder: (_, current, _) => PlayerSheet(
            tracks: tracks,
            current: current.track,
            loadId: current.loadId,
            playing: false,
            play: (_) => () {},
            favorite: (_) => null,
            progress: progress,
            onToggle: () {},
            onLike: () {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  return (selection: selection, progress: progress, trackA: trackA, trackB: trackB);
}

void main() {
  testWidgets(
    'PlayerSheet handles rapid A -> B -> A transition within 50ms without duplicate key errors',
    (tester) async {
      final mounted = await _mountPlayerSheet(tester);

      // Rapidly skip A(loadId: 1) -> B(loadId: 2) -> A(loadId: 3) within 50ms
      // (well under the 300ms Durations.medium2 AnimatedSwitcher transition).
      for (final next in [(track: mounted.trackB, loadId: 2), (track: mounted.trackA, loadId: 3)]) {
        mounted.selection.value = next;
        mounted.progress.value = Position(
          positionMs: 0,
          durationMs: 45000,
          advancing: false,
          loadId: next.loadId,
        );
        await tester.pump(const Duration(milliseconds: 25));
      }

      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text(mounted.trackA.title), findsWidgets);
    },
  );

  testWidgets(
    'PlayerSheet handles rapid A -> B -> A -> B -> A duplicate queue transitions without key collision',
    (tester) async {
      final mounted = await _mountPlayerSheet(tester);

      // Multiple outgoing transitions for the same track ID stay active in
      // AnimatedSwitcher's previous-children list simultaneously.
      for (final next in [
        (track: mounted.trackB, loadId: 2),
        (track: mounted.trackA, loadId: 3),
        (track: mounted.trackB, loadId: 4),
        (track: mounted.trackA, loadId: 5),
      ]) {
        mounted.selection.value = next;
        mounted.progress.value = Position(
          positionMs: 0,
          durationMs: 45000,
          advancing: false,
          loadId: next.loadId,
        );
        await tester.pump(const Duration(milliseconds: 20));
      }

      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text(mounted.trackA.title), findsWidgets);
    },
  );
}
