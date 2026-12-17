import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueChanged, ValueListenable, ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/playback.g.dart';
import 'package:vehicoule/playback_clock.dart';

/// A [ValueListenable] that notifies even when assigned an equal [Position],
/// exercising duplicate-sample dispatch without [ValueNotifier] deduplication.
class RawPositionNotifier extends ChangeNotifier implements ValueListenable<Position?> {
  RawPositionNotifier(this._value);

  Position? _value;

  @override
  Position? get value => _value;

  void emit(Position? next) {
    _value = next;
    notifyListeners();
  }
}

/// Creates a [PlaybackClock] over a fresh progress notifier and disposes both
/// after the current test.
({ValueNotifier<Position?> progress, PlaybackClock clock}) createPlaybackClock(
  Position? initial, {
  bool active = false,
}) {
  final progress = ValueNotifier<Position?>(initial);
  final clock = PlaybackClock(vsync: const TestVSync(), progress: progress, active: active);
  addTearDown(() {
    clock.dispose();
    progress.dispose();
  });
  return (progress: progress, clock: clock);
}

/// Unit harnesses without a PlaybackShell admit every request.
ValueChanged<PlaybackSeek> acceptSeeks(ValueChanged<int> record) => (request) {
  request.admit();
  record(request.positionMs);
};
