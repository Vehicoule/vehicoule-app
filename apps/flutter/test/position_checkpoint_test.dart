import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/blood_client.dart';
import 'package:vehicoule/blood/position_checkpoint.dart';

void main() {
  final loadA = LoadRef('1', '100');
  final loadB = LoadRef('1', '200');

  group('PositionCheckpoint', () {
    test('rejects negative durations', () {
      expect(
        () => PositionCheckpoint(firstReportDelay: const Duration(seconds: -1)),
        throwsArgumentError,
      );
      expect(
        () => PositionCheckpoint(reportInterval: const Duration(seconds: -1)),
        throwsArgumentError,
      );
    });

    test('poll returns null before any load begins', () {
      final cp = PositionCheckpoint();
      expect(cp.poll(generation: 0, nowMs: 0, positionMs: 0), isNull);
    });

    test('first report is null before firstReportDelay elapses', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 1000);
      // 14.999s elapsed — just under 15s.
      expect(cp.poll(generation: gen, nowMs: 1000 + 14999, positionMs: 5000), isNull);
    });

    test('first report is allowed at exactly firstReportDelay', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 1000);
      final report = cp.poll(generation: gen, nowMs: 1000 + 15000, positionMs: 5000);
      expect(report, isNotNull);
      expect(report!.load, loadA);
      expect(report.positionMs, 5000);
      expect(report.seekSerial, isNull);
    });

    test('poll returns null while a report is in flight', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      final first = cp.poll(generation: gen, nowMs: 15000, positionMs: 5000);
      expect(first, isNotNull);
      expect(cp.inFlight, isTrue);
      // Even after the interval, no concurrent write.
      expect(cp.poll(generation: gen, nowMs: 40000, positionMs: 8000), isNull);
    });

    test('acknowledge clears in-flight and records the position', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      cp.poll(generation: gen, nowMs: 15000, positionMs: 5000);
      cp.acknowledge(nowMs: 15000, positionMs: 5000);
      expect(cp.inFlight, isFalse);
      // Same position is now skipped as unchanged.
      expect(cp.poll(generation: gen, nowMs: 40000, positionMs: 5000), isNull);
    });

    test('second report respects reportInterval since last acknowledge', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      cp.poll(generation: gen, nowMs: 15000, positionMs: 5000);
      cp.acknowledge(nowMs: 15000, positionMs: 5000);
      // 14.999s after last report — still throttled.
      expect(cp.poll(generation: gen, nowMs: 15000 + 14999, positionMs: 8000), isNull);
      // At exactly 15s — allowed.
      final second = cp.poll(generation: gen, nowMs: 15000 + 15000, positionMs: 8000);
      expect(second, isNotNull);
      expect(second!.positionMs, 8000);
    });

    test('release clears in-flight without recording the position', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      cp.poll(generation: gen, nowMs: 15000, positionMs: 5000);
      cp.release();
      expect(cp.inFlight, isFalse);
      // Position was never acknowledged, so the same position can be
      // reported again on the next eligible poll.
      final retry = cp.poll(generation: gen, nowMs: 15000, positionMs: 5000);
      expect(retry, isNotNull);
      expect(retry!.positionMs, 5000);
    });

    test('stale generation from previous load is invalidated', () {
      final cp = PositionCheckpoint();
      final genA = cp.beginLoad(loadA, nowMs: 0);
      final genB = cp.beginLoad(loadB, nowMs: 100);
      expect(genB, greaterThan(genA));
      // Poll carrying the old generation is ignored.
      expect(cp.poll(generation: genA, nowMs: 20000, positionMs: 5000), isNull);
      // Poll carrying the new generation works.
      final report = cp.poll(generation: genB, nowMs: 100 + 15000, positionMs: 3000);
      expect(report, isNotNull);
      expect(report!.load, loadB);
    });

    test('beginLoad resets throttle state for the new load', () {
      final cp = PositionCheckpoint();
      final genA = cp.beginLoad(loadA, nowMs: 0);
      cp.poll(generation: genA, nowMs: 15000, positionMs: 5000);
      cp.acknowledge(nowMs: 15000, positionMs: 5000);
      // Switch to load B at t=20000. First report for B needs a fresh 15s.
      final genB = cp.beginLoad(loadB, nowMs: 20000);
      expect(cp.poll(generation: genB, nowMs: 20000 + 14999, positionMs: 1000), isNull);
      expect(cp.poll(generation: genB, nowMs: 20000 + 15000, positionMs: 1000), isNotNull);
    });

    test('confirmSeek bumps generation and records the serial', () {
      final cp = PositionCheckpoint();
      final genA = cp.beginLoad(loadA, nowMs: 0);
      final genB = cp.confirmSeek('42');
      expect(genB, greaterThan(genA));
      expect(cp.confirmedSeekSerial, '42');
      // Pre-seek generation is invalidated.
      expect(cp.poll(generation: genA, nowMs: 20000, positionMs: 5000), isNull);
    });

    test('report after confirmSeek carries the seek serial', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      cp.poll(generation: gen, nowMs: 15000, positionMs: 5000);
      cp.acknowledge(nowMs: 15000, positionMs: 5000);
      final genSeek = cp.confirmSeek('7');
      // After the interval, the next report carries the seek serial.
      final report = cp.poll(generation: genSeek, nowMs: 35000, positionMs: 9000);
      expect(report, isNotNull);
      expect(report!.seekSerial, '7');
      expect(report.positionMs, 9000);
    });

    test('confirmSeek throws when no load is active', () {
      final cp = PositionCheckpoint();
      expect(() => cp.confirmSeek('1'), throwsStateError);
    });

    test('flush bypasses the throttle', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      // Only 1s elapsed — poll would be throttled, flush is immediate.
      final report = cp.flush(generation: gen, positionMs: 3000);
      expect(report, isNotNull);
      expect(report!.positionMs, 3000);
    });

    test('flush returns null for unchanged position', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      cp.poll(generation: gen, nowMs: 15000, positionMs: 5000);
      cp.acknowledge(nowMs: 15000, positionMs: 5000);
      expect(cp.flush(generation: gen, positionMs: 5000), isNull);
    });

    test('flush returns null while in flight', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      cp.poll(generation: gen, nowMs: 15000, positionMs: 5000);
      expect(cp.flush(generation: gen, positionMs: 8000), isNull);
    });

    test('flush returns null for stale generation', () {
      final cp = PositionCheckpoint();
      final genA = cp.beginLoad(loadA, nowMs: 0);
      cp.beginLoad(loadB, nowMs: 100);
      expect(cp.flush(generation: genA, positionMs: 5000), isNull);
    });

    test('flush carries the confirmed seek serial', () {
      final cp = PositionCheckpoint();
      cp.beginLoad(loadA, nowMs: 0);
      final genSeek = cp.confirmSeek('99');
      final report = cp.flush(generation: genSeek, positionMs: 12000);
      expect(report, isNotNull);
      expect(report!.seekSerial, '99');
    });

    test('dispose invalidates all generations', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      cp.dispose();
      expect(cp.poll(generation: gen, nowMs: 20000, positionMs: 5000), isNull);
      expect(cp.flush(generation: gen, positionMs: 5000), isNull);
      expect(cp.activeLoad, isNull);
    });

    test('dispose is idempotent', () {
      final cp = PositionCheckpoint();
      cp.beginLoad(loadA, nowMs: 0);
      cp.dispose();
      cp.dispose();
      expect(cp.activeLoad, isNull);
    });

    test('poll and flush reject negative positionMs', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      expect(() => cp.poll(generation: gen, nowMs: 15000, positionMs: -1), throwsArgumentError);
      expect(() => cp.flush(generation: gen, positionMs: -1), throwsArgumentError);
    });

    test('custom durations are respected', () {
      final cp = PositionCheckpoint(
        firstReportDelay: const Duration(seconds: 5),
        reportInterval: const Duration(seconds: 2),
      );
      final gen = cp.beginLoad(loadA, nowMs: 0);
      expect(cp.poll(generation: gen, nowMs: 4999, positionMs: 1000), isNull);
      expect(cp.poll(generation: gen, nowMs: 5000, positionMs: 1000), isNotNull);
      cp.acknowledge(nowMs: 5000, positionMs: 1000);
      expect(cp.poll(generation: gen, nowMs: 6999, positionMs: 2000), isNull);
      expect(cp.poll(generation: gen, nowMs: 7000, positionMs: 2000), isNotNull);
    });

    test('zero durations allow immediate and continuous reporting', () {
      final cp = PositionCheckpoint(firstReportDelay: Duration.zero, reportInterval: Duration.zero);
      final gen = cp.beginLoad(loadA, nowMs: 0);
      expect(cp.poll(generation: gen, nowMs: 0, positionMs: 100), isNotNull);
      cp.acknowledge(nowMs: 0, positionMs: 100);
      expect(cp.poll(generation: gen, nowMs: 0, positionMs: 200), isNotNull);
    });

    test('position going backwards after seek is still reported', () {
      final cp = PositionCheckpoint();
      final gen = cp.beginLoad(loadA, nowMs: 0);
      cp.poll(generation: gen, nowMs: 15000, positionMs: 8000);
      cp.acknowledge(nowMs: 15000, positionMs: 8000);
      final genSeek = cp.confirmSeek('3');
      // Seek backwards to 2000 — different from last reported 8000.
      final report = cp.poll(generation: genSeek, nowMs: 35000, positionMs: 2000);
      expect(report, isNotNull);
      expect(report!.positionMs, 2000);
    });
  });
}
