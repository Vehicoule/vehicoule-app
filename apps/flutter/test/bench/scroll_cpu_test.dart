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

int Function() _signalReading(SendPort notify, int target) {
  var readings = 0;
  return () {
    readings++;
    if (readings == target) notify.send(true);
    return readings * 1000;
  };
}

int Function() _wallTimestamps(List<int> values) {
  var index = 0;
  return () {
    final value = index < values.length ? values[index] : values.last;
    index++;
    return value;
  };
}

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

  test('back-to-back captures at the same timestamp coalesce monotonically', () {
    final rows = <List<int>>[];
    recordCpuSample(rows, 0, 100);
    recordCpuSample(rows, 100000, 250);
    recordCpuSample(rows, 200000, 400);
    // Same-microsecond final capture updates CPU without duplicating the timestamp.
    recordCpuSample(rows, 200000, 480);
    recordCpuSample(rows, 199999, 500);
    expect(rows, [
      [0, 100],
      [100000, 250],
      [200000, 500],
    ]);
    // Negative or regressing CPU readings fail closed regardless of timestamp progression.
    expect(() => recordCpuSample(rows, 200000, 420), throwsStateError);
    expect(() => recordCpuSample(rows, 300000, 499), throwsStateError);
    expect(() => recordCpuSample(rows, 300000, -1), throwsStateError);
  });

  test('final capture in the same microsecond as the last periodic tick stays monotonic', () async {
    final reading = ReceivePort();
    addTearDown(reading.close);
    final rows = await sampleProcessCpu(
      () async {
        await reading.first.timeout(const Duration(seconds: 5));
      },
      clockForTest: _signalReading(reading.sendPort, 3),
      wallUsForTest: _wallTimestamps([0, 100000, 200000]),
    );
    expect(rows.length, 3);
    expect(rows[0], [0, 1000]);
    expect(rows[1], [100000, 2000]);
    expect(rows[2].first, 200000);
    expect(rows[2].last, greaterThanOrEqualTo(4000));
    for (var i = 1; i < rows.length; i++) {
      expect(rows[i].first, greaterThan(rows[i - 1].first));
      expect(rows[i].last, greaterThanOrEqualTo(rows[i - 1].last));
    }
  });
}
