import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/player/player_sheet.dart';
import 'package:vehicoule/theme.dart';

import 'player_test_support.dart';

typedef _Selection = ({Track track, int loadId, int inputEpoch});

Key _trackKey(String id, int? loadId) => ValueKey((id, loadId));

Finder _trackChildren(String id, int? loadId) => find.descendant(
  of: find.byType(PlayerSheet),
  matching: find.byWidgetPredicate(
    (widget) => widget is KeyedSubtree && widget.key == _trackKey(id, loadId),
  ),
);

Finder _trackSwitchers() => find.descendant(
  of: find.byType(PlayerSheet),
  matching: find.byWidgetPredicate(
    (widget) => widget is AnimatedSwitcher && widget.child?.key is ValueKey<(String, int?)>,
  ),
);

void main() {
  testWidgets('rapid duplicate media IDs preserve the active load through player switchers', (
    tester,
  ) async {
    const size = Size(400, 890);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await loadPlayerFonts(tester);

    final track42 = Track(id: '42', title: 'Track 42', artist: 'Artist', liked: false);
    final track43 = Track(id: '43', title: 'Track 43', artist: 'Artist', liked: false);
    final tracks = [track42, track43];
    final selection = ValueNotifier<_Selection>((track: track42, loadId: 101, inputEpoch: 0));
    addTearDown(selection.dispose);
    final progress = ValueNotifier<Position?>(
      Position(positionMs: 0, durationMs: 45000, advancing: false, loadId: 101),
    );
    addTearDown(progress.dispose);

    Future<void> select(Track track, int loadId, int inputEpoch) async {
      selection.value = (track: track, loadId: loadId, inputEpoch: inputEpoch);
      progress.value = Position(positionMs: 0, durationMs: 45000, advancing: false, loadId: loadId);
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);
    }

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
          child: ValueListenableBuilder<_Selection>(
            valueListenable: selection,
            builder: (_, current, _) => PlayerSheet(
              tracks: tracks,
              current: current.track,
              loadId: current.loadId,
              inputEpoch: current.inputEpoch,
              playing: false,
              play: (_) => null,
              favorite: (_) => null,
              progress: progress,
              onToggle: null,
              onLike: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_trackSwitchers(), findsNWidgets(2));
    expect(_trackChildren('42', 101), findsNWidgets(2));

    // Each skip starts another 300 ms transition. The returning media ID therefore
    // coexists with its previous occurrence while every load ID remains distinct.
    await select(track43, 102, 1);
    expect(_trackChildren('42', 101), findsNWidgets(2));
    expect(_trackChildren('43', 102), findsNWidgets(2));

    await select(track42, 103, 2);
    expect(_trackChildren('42', 101), findsNWidgets(2));
    expect(_trackChildren('43', 102), findsNWidgets(2));
    expect(_trackChildren('42', 103), findsNWidgets(2));

    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final sheet = tester.widget<PlayerSheet>(find.byType(PlayerSheet));
    expect(sheet.current, same(track42));
    expect(sheet.loadId, 103);
    expect(sheet.inputEpoch, 2);
    expect(progress.value?.loadId, 103);

    final switchers = tester.widgetList<AnimatedSwitcher>(_trackSwitchers()).toList();
    expect(switchers, hasLength(2));
    for (final switcher in switchers) {
      expect(switcher.child?.key, _trackKey('42', 103));
    }
    expect(_trackChildren('42', 101), findsNothing);
    expect(_trackChildren('43', 102), findsNothing);
    expect(_trackChildren('42', 103), findsNWidgets(2));

    final metadata = find.byKey(const ValueKey('sheet-metadata'));
    expect(find.descendant(of: metadata, matching: find.text('Track 42')), findsOneWidget);
    expect(find.descendant(of: metadata, matching: find.text('Track 43')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
