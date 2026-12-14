import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vehicoule/main.dart';
import 'package:vehicoule/mini_player.dart';

void main() {
  testWidgets(
    'only snapshots change transport and disposal cancels the subscription',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      late MockStreamHandlerEventSink sink;
      var cancelled = false;
      messenger.setMockStreamHandler(
        const EventChannel('org.vehicoule/player'),
        MockStreamHandler.inline(
          onListen: (_, events) {
            sink = events;
          },
          onCancel: (_) {
            cancelled = true;
          },
        ),
      );
      final commands = <String>[];
      final pending = Completer<void>();
      messenger.setMockMethodCallHandler(
        const MethodChannel('org.vehicoule/commands'),
        (call) async {
          commands.add(call.method);
          if (call.method == 'like') throw PlatformException(code: 'storage');
          if (commands.length > 2) await pending.future;
          return null;
        },
      );
      await tester.pumpWidget(const MaterialApp(home: PlaybackShell()));
      await tester.pump();
      const paused = {
        'title': 'Daybreak',
        'artist': 'Vehicoule',
        'selected': true,
        'playing': false,
        'liked': false,
      };
      sink.success({...paused, 'selected': false});
      sink.success(true);
      await tester.pumpAndSettle();
      final start = tester.widget<ListTile>(find.byType(ListTile)).onTap!;
      start();
      start();
      await tester.pumpAndSettle();
      expect(commands, ['start']);
      commands.clear();
      sink.success(false);
      sink.success(paused);
      await tester.pumpAndSettle();
      MiniPlayer player() => tester.widget<MiniPlayer>(find.byType(MiniPlayer));
      expect(player().onToggle, isNull);
      sink.success(true);
      await tester.pumpAndSettle();
      player().onToggle!();
      await tester.pump();
      expect(commands, ['toggle']);
      expect(player().playing, isFalse);
      sink.success({...paused, 'playing': true});
      sink.success(.3);
      await tester.pumpAndSettle();
      expect(player().playing, isTrue);
      expect(player().progress.value, .3);
      player().onLike!();
      await tester.pumpAndSettle();
      expect(find.text('Could not update favorites'), findsOneWidget);
      player().onToggle!();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(cancelled, isTrue);
      pending.completeError(PlatformException(code: 'disconnected'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
