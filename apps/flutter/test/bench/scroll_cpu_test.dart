import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';

import 'scroll_cpu.dart';

var _ticks = 0;
int _counter() => _ticks += 1000;
int _unavailable() => -1;

int Function() _signalSecondReading(SendPort notify) => () {
  final ticks = _counter();
  if (ticks == 2000) notify.send(true);
  return ticks;
};

void main() {
  test('the sampler brackets work on a separate isolate and includes a final reading', () async {
    final reading = ReceivePort();
    addTearDown(reading.close);
    final notify = reading.sendPort;
    final rows = await sampleProcessCpu(() async {
      await reading.first.timeout(const Duration(seconds: 5));
    }, clockForTest: _signalSecondReading(notify));
    expect(rows.length, greaterThanOrEqualTo(3));
    for (final (i, row) in rows.indexed) {
      expect(row.last, (i + 1) * 1000);
      if (i > 0) expect(row.first, greaterThan(rows[i - 1].first));
    }
    expect(_ticks, 0, reason: 'Sampler ran on the UI isolate');
  });

  test('worker failure is not converted into zero CPU', () async {
    var started = false;
    await expectLater(
      sampleProcessCpu(() async => started = true, clockForTest: _unavailable),
      throwsStateError,
    );
    expect(started, isFalse);
  });

  test('a failed interaction is propagated and the sampler can run again', () async {
    await expectLater(
      sampleProcessCpu(() async => throw ArgumentError(), clockForTest: _counter),
      throwsArgumentError,
    );
    final rows = await sampleProcessCpu(() async {}, clockForTest: _counter);
    expect(rows.first.last, 1000);
    expect(rows.last.last, greaterThan(1000));
  });
}
