import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/theme.dart';

void main() {
  const size = Size(400, 890);
  final track = Track(id: 'lake', title: 'Lake', artist: 'Ocean', liked: false);

  Future<(StreamController<PlaybackEvent>, List<PlaybackCommand>)> mount(WidgetTester t) async {
    await t.binding.setSurfaceSize(size);
    addTearDown(() => t.binding.setSurfaceSize(null));
    final events = StreamController<PlaybackEvent>.broadcast(sync: true);
    addTearDown(events.close);
    final calls = <PlaybackCommand>[];
    await t.pumpWidget(
      MaterialApp(
        theme: playerTheme(Brightness.light),
        home: PlaybackShell(
          events: events.stream,
          send: (command) async {
            calls.add(command);
            return null;
          },
        ),
      ),
    );
    return (events, calls);
  }

  void select(
    StreamController<PlaybackEvent> events, {
    int? load,
    bool seekable = true,
    bool playing = false,
  }) {
    events.add(
      Player(
        selected: true,
        playing: playing,
        track: track,
        loadId: load,
        choices: [track],
        seekable: seekable,
      ),
    );
    events.add(Position(loadId: load, positionMs: 2000, durationMs: 60000, advancing: playing));
  }

  Future<void> open(WidgetTester t) async {
    await t.tapAt(t.getCenter(find.text('Lake').last));
    await t.pumpAndSettle();
  }

  testWidgets('Seek is bound to the displayed selection, including same-track reloads', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    final slider = find.byType(Slider);
    final finger = await t.startGesture(t.getCenter(slider));
    await t.pump(const Duration(milliseconds: 150));
    select(events, load: 12);
    await finger.up();
    expect(calls, isEmpty);
    await t.pumpAndSettle();
    await t.tap(slider);
    await t.pump();
    expect(calls.single.action, PlaybackAction.seek);
    expect(calls.single.mediaId, 'lake');
    expect(calls.single.selectedId, 'lake');
    expect(calls.single.loadId, 12);
    expect(calls.single.positionMs, 30000);
    events.add(Connection(ready: false));
    await t.pumpAndSettle();
    expect(t.widget<Slider>(slider).onChanged, isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Duration refinement preserves the active scrub and uses the new duration', (
    t,
  ) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    final finger = await t.startGesture(t.getCenter(find.byType(Slider)));
    await t.pump(const Duration(milliseconds: 150));
    events.add(Position(loadId: 11, positionMs: 2000, durationMs: 62000, advancing: false));
    await t.pump();
    await finger.up();
    expect(calls.single.action, PlaybackAction.seek);
    expect(calls.single.positionMs, 31000);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Restored suspended selection seeks without a live load', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: null, seekable: true);
    await t.pumpAndSettle();
    await open(t);
    final slider = find.byType(Slider);
    expect(t.widget<Slider>(slider).onChanged, isNotNull);
    await t.tap(slider);
    await t.pump();
    expect(calls, hasLength(1));
    final command = calls.single;
    expect(command.action, PlaybackAction.seek);
    expect(command.mediaId, 'lake');
    expect(command.selectedId, 'lake');
    expect(command.loadId, isNull);
    expect(command.positionMs, 30000);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Host can disable seeking independently of load identity', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11);
    await t.pumpAndSettle();
    await open(t);
    final slider = find.byType(Slider);
    expect(t.widget<Slider>(slider).onChanged, isNotNull);
    await t.tap(slider);
    await t.pump();
    expect(calls.single.action, PlaybackAction.seek);
    expect(calls.single.loadId, 11);

    for (final load in [11, null, 0, -1]) {
      select(events, load: load, seekable: false);
      await t.pumpAndSettle();
      expect(t.widget<Slider>(slider).onChanged, isNull);
    }
    expect(calls, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Loading switch before a frame rejects a stale seek', (t) async {
    final (events, calls) = await mount(t);
    events.add(Connection(ready: true));
    select(events, load: 11, seekable: true);
    await t.pumpAndSettle();
    await open(t);
    final slider = find.byType(Slider);
    expect(t.widget<Slider>(slider).onChanged, isNotNull);

    // Host readiness changes for the same identity and load before the next frame.
    events.add(
      Player(
        selected: true,
        playing: false,
        track: track,
        loadId: 11,
        choices: [track],
        seekable: false,
      ),
    );
    await t.tap(slider);
    expect(calls, isEmpty);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(slider).onChanged, isNull);

    // Losing the connection before a frame also guards the stale callback.
    select(events, load: 11, seekable: true);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(slider).onChanged, isNotNull);
    events.add(Connection(ready: false));
    await t.tap(slider);
    expect(calls, isEmpty);
    await t.pumpAndSettle();
    expect(t.widget<Slider>(slider).onChanged, isNull);
    await t.pumpWidget(const SizedBox());
  });
}
