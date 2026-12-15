import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/playback.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = 'dev.flutter.pigeon.vehicoule.PlaybackApi.send';

  test('PlaybackApi round-trips seek commands through the generated codec', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final received = <PlaybackCommand>[];
    PlaybackProblem? reply = PlaybackProblem.unavailable;
    messenger.setMockMessageHandler(channel, (message) async {
      final decoded = PlaybackApi.pigeonChannelCodec.decodeMessage(message) as List<Object?>;
      expect(decoded, hasLength(1));
      received.add(decoded.single! as PlaybackCommand);
      return PlaybackApi.pigeonChannelCodec.encodeMessage(<Object?>[reply]);
    });
    addTearDown(() => messenger.setMockMessageHandler(channel, null));

    final commands = <PlaybackCommand>[
      PlaybackCommand(
        action: PlaybackAction.seek,
        mediaId: 'lake',
        selectedId: 'lake',
        loadId: 12,
        playing: true,
        liked: false,
        positionMs: 30000,
      ),
      PlaybackCommand(
        action: PlaybackAction.seek,
        mediaId: 'lake',
        selectedId: null,
        loadId: null,
        playing: false,
        liked: true,
        positionMs: null,
      ),
      PlaybackCommand(
        action: PlaybackAction.seek,
        mediaId: 'lake',
        selectedId: 'lake',
        loadId: 1,
        playing: false,
        liked: false,
        positionMs: 0,
      ),
      PlaybackCommand(
        action: PlaybackAction.seek,
        mediaId: 'lake',
        selectedId: 'lake',
        loadId: 1,
        playing: true,
        liked: true,
        positionMs: -1,
      ),
      PlaybackCommand(
        action: PlaybackAction.seek,
        mediaId: 'lake',
        selectedId: 'other',
        loadId: 99,
        playing: false,
        liked: false,
        positionMs: -30000,
      ),
    ];

    for (final command in commands) {
      reply = command.positionMs != null && command.positionMs! < 0
          ? PlaybackProblem.unavailable
          : null;
      final result = await PlaybackApi().send(command);
      expect(result, reply, reason: command.toString());
    }
    expect(received, commands);
  });
}
