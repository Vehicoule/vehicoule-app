import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/music_library.dart';
import 'package:vehicoule/playback.g.dart';

class _Api extends PlaybackApi {
  _Api(this.label);

  final String label;
  final revisions = <int>[];

  @override
  Future<MusicPage> musicPage(int revision, int offset, int limit) async {
    revisions.add(revision);
    return MusicPage(
      tracks: [Track(id: label, title: label, artist: 'Artist', liked: false)],
      overview: MusicOverview(savedTracks: 1, likedTracks: 0),
    );
  }
}

Player _snapshot(int revision, {bool playing = false}) => Player(
  track: Track(id: 'current', title: 'Current', artist: 'Artist', liked: false),
  selected: false,
  seekable: false,
  playing: playing,
  libraryRevision: revision,
);

MusicLibraryScope _scope(WidgetTester tester) =>
    tester.widget<MusicLibraryScope>(find.byType(MusicLibraryScope));

void main() {
  testWidgets('contextual start reaches PlaybackCommand even for a selected duplicate ID', (
    tester,
  ) async {
    final events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    final commands = <PlaybackCommand>[];
    await tester.pumpWidget(
      MaterialApp(
        home: PlaybackShell(
          events: events.stream,
          send: (command) async {
            commands.add(command);
            return null;
          },
        ),
      ),
    );
    events.add(Connection(ready: true));
    events.add(
      Player(
        track: Track(id: 'a', title: 'A', artist: 'Artist', liked: false),
        loadId: 1,
        selected: true,
        seekable: true,
        playing: true,
        libraryRevision: 1,
      ),
    );
    await tester.pump();

    final scope = _scope(tester);
    final reader = scope.notifier!.value!;
    final track = Track(id: 'a', title: 'A', artist: 'Artist', liked: false, parentId: 'album');
    expect(await scope.command(reader, PlaybackAction.start, track), isTrue);
    expect(
      await scope.commandInContext(reader, PlaybackAction.start, track, ['a', 'c', 'a']),
      isTrue,
    );

    expect(commands, hasLength(2));
    expect(commands[0].action, PlaybackAction.toggle);
    expect(commands[0].queueIds, isNull);
    expect(commands[1].action, PlaybackAction.start);
    expect(commands[1].parentId, 'album');
    expect(commands[1].queueIds, ['a', 'c', 'a']);
  });

  testWidgets('unchanged revisions keep readers while reconnect and API swap reattach', (
    tester,
  ) async {
    final events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    final stream = events.stream;
    final firstApi = _Api('first');
    final secondApi = _Api('second');

    Future<void> pump(PlaybackApi api) => tester.pumpWidget(
      MaterialApp(
        home: PlaybackShell(events: stream, send: (command) async => null, playbackApi: api),
      ),
    );

    await pump(firstApi);
    events.add(_snapshot(7));
    await tester.pump();
    final firstLibrary = _scope(tester).notifier!;
    final firstReader = firstLibrary.value!;
    await firstReader(0, 1);
    expect(firstApi.revisions, [7]);

    await pump(secondApi);
    final secondLibrary = _scope(tester).notifier!;
    final secondReader = secondLibrary.value!;
    expect(secondLibrary, isNot(same(firstLibrary)));
    expect(secondReader, isNot(same(firstReader)));
    await secondReader(0, 1);
    expect(secondApi.revisions, [7]);
    expect(firstApi.revisions, [7]);

    events.add(_snapshot(7, playing: true));
    await tester.pump();
    expect(_scope(tester).notifier, same(secondLibrary));
    expect(secondLibrary.value, same(secondReader));

    events.add(Connection(ready: false));
    await tester.pump();
    expect(secondLibrary.value, isNull);
    events.add(_snapshot(7));
    await tester.pump();
    final restored = secondLibrary.value!;
    expect(restored, isNot(same(secondReader)));
    await restored(0, 1);
    expect(secondApi.revisions, [7, 7]);
  });
}
