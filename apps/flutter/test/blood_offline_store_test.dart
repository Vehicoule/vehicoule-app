import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicoule/blood/offline_store.dart';

// Precomputed SHA-256 digests for synthetic fixtures (verified via shasum).
// Fixture A: 256 bytes, byte[i] = i % 256.
const _shaA256 = '40aff2e9d2d8922e47afd4648e6967497158785fbd1da870e7110266bf944880';
// Fixture B: 65536 bytes (64 KiB), byte[i] = i % 251.
const _shaB64k = '4b640d85ab3ba30fd02c9fc9db4a8928f416322ad27022ea58a65aaee68a4df2';
// Fixture C: 1000 bytes, byte[i] = i % 256.
const _shaC1000 = 'a8af099bf2e878609558dbf69d8f88f4a31040a8cf84b549a0cfa912f12ffc3f';
// First 500 bytes of fixture B (partial resume validation).
const _shaBFirst500 = 'f6b8396506ad2ac31bfe6d73fa0155e090b62b4321043dafe308090296b28d84';
// 100 bytes of 0xAB.
const _sha100xAB = 'bfca652f5e96a3de2157627a800b350e7798ded367fb74a7eb52ef0aa35d9cfb';
// Single byte 0x00.
const _shaOneZero = '6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d';

List<int> _fixtureA() => List<int>.generate(256, (i) => i % 256);
List<int> _fixtureB() => List<int>.generate(65536, (i) => i % 251);
List<int> _fixtureC() => List<int>.generate(1000, (i) => i % 256);
List<int> _fixture100xAB() => List<int>.filled(100, 0xAB);

/// Streams [data] in chunks of [chunkSize] bytes.
Stream<List<int>> _chunked(List<int> data, int chunkSize) async* {
  for (var i = 0; i < data.length; i += chunkSize) {
    final end = (i + chunkSize) < data.length ? i + chunkSize : data.length;
    yield data.sublist(i, end);
    await Future<void>.delayed(Duration.zero);
  }
}

/// Streams [data] then throws.
Stream<List<int>> _erroring(List<int> data, Object error) async* {
  yield data;
  throw error;
}

/// A stream that delivers [initial] then stays open until the subscription is
/// cancelled. Uses a StreamController (not async*) so that cancellation is
/// immediate rather than blocked on a pending await.
Stream<List<int>> _pending(List<int> initial) {
  final controller = StreamController<List<int>>();
  controller.add(initial);
  // Intentionally never closed: the store cancels the subscription on
  // pause/cancel/close. The controller is discarded when the test ends.
  return controller.stream;
}

Future<Directory> _tempDir() => Directory.systemTemp.createTemp('vehicoule-offline-store-test-');

void main() {
  test('idle concurrent jobs reserve their remaining quota', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final store = OfflineStore(rootPath: dir.path, quotaBytes: 300);
    await store.open();
    addTearDown(store.close);
    OfflineTransferRequest request(String id) => OfflineTransferRequest(
      jobId: id,
      expectedBytes: 256,
      expectedSha256Hex: _shaA256,
      bytes: _pending([0]),
    );
    final first = await store.startTransfer(request('one'));
    await expectLater(store.startTransfer(request('two')), throwsA(isA<OfflineStoreException>()));
    await store.cancelTransfer('one', attempt: first.serial);
    await store.startTransfer(request('two'));
  });

  test('waitForTerminal resolves published and failed jobs', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024);
    await store.open();
    addTearDown(store.close);
    final attempt = await store.startTransfer(
      OfflineTransferRequest(
        jobId: 'wait-ok',
        expectedBytes: 256,
        expectedSha256Hex: _shaA256,
        bytes: Stream.value(_fixtureA()),
      ),
    );
    final done = await store.waitForTerminal('wait-ok').timeout(const Duration(seconds: 5));
    expect(done.state, OfflineJobState.completed);
    expect(done.attempt, attempt.serial);
    expect((await store.waitForTerminal('wait-ok')).state, OfflineJobState.completed);

    await store.startTransfer(
      OfflineTransferRequest(
        jobId: 'wait-bad',
        expectedBytes: 256,
        expectedSha256Hex: _shaOneZero,
        bytes: Stream.value(_fixtureA()),
      ),
    );
    final failed = await store.waitForTerminal('wait-bad').timeout(const Duration(seconds: 5));
    expect(failed.state, OfflineJobState.failed);
    expect(failed.failureReason, 'digest mismatch');
  });

  test('waitForTerminal resolves pending waiters when the store closes', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final store = OfflineStore(rootPath: dir.path, quotaBytes: 512);
    await store.open();
    await store.startTransfer(
      OfflineTransferRequest(
        jobId: 'pending',
        expectedBytes: 256,
        expectedSha256Hex: _shaA256,
        bytes: _pending([0]),
      ),
    );
    final waiting = store.waitForTerminal('pending');
    await store.close();
    final snapshot = await waiting.timeout(const Duration(seconds: 5));
    expect(snapshot.state, OfflineJobState.paused);
  });

  test('same-size tampering invalidates a published copy on reopen', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final store = OfflineStore(rootPath: dir.path, quotaBytes: 512);
    await store.open();
    await store.startTransfer(
      OfflineTransferRequest(
        jobId: 'data.bin',
        expectedBytes: 256,
        expectedSha256Hex: _shaA256,
        bytes: Stream.value(_fixtureA()),
      ),
    );
    await _waitForState(store, 'data.bin', OfflineJobState.completed);
    final file = File(store.publishedFilePath('data.bin')!);
    await store.close();
    await file.writeAsBytes(List.filled(256, 1));
    final restored = OfflineStore(rootPath: dir.path, quotaBytes: 512);
    await restored.open();
    addTearDown(restored.close);
    expect(restored.publishedFilePath('data.bin'), isNull);
    expect(restored.job('data.bin')!.state, OfflineJobState.failed);
    expect(restored.usedBytes, 0);
  });

  test('source errors cannot persist a private URL or credential', () async {
    final dir = await _tempDir();
    addTearDown(() => dir.delete(recursive: true));
    final store = OfflineStore(rootPath: dir.path, quotaBytes: 512);
    await store.open();
    await store.startTransfer(
      OfflineTransferRequest(
        jobId: 'private',
        expectedBytes: 256,
        expectedSha256Hex: _shaA256,
        bytes: _erroring([1], StateError('https://invalid.example/?secret=hidden')),
      ),
    );
    await _waitForState(store, 'private', OfflineJobState.failed);
    await store.close();
    final manifest = await File('${dir.path}/manifest.json').readAsString();
    expect(manifest, isNot(contains('secret')));
    expect(manifest, isNot(contains('https')));
  });

  group('SHA-256 test vectors', () {
    // These vectors verify the streaming digest indirectly
    // through successful and failed publications.
    test('single-byte file publishes with correct digest', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = <int>[0x00];
      final attempt = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'one-byte',
          expectedBytes: 1,
          expectedSha256Hex: _shaOneZero,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'one-byte', OfflineJobState.completed);
      expect(store.job('one-byte')!.state, OfflineJobState.completed);
      expect(attempt.serial, 1);
    });

    test('fixture A (256 bytes) publishes with correct digest', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'fixture-a',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'fixture-a', OfflineJobState.completed);

      final path = store.publishedFilePath('fixture-a');
      expect(path, isNotNull);
      final written = await File(path!).readAsBytes();
      expect(written, data);
    });

    test('fixture B (64 KiB) chunked publishes with correct digest', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureB();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'fixture-b',
          expectedBytes: data.length,
          expectedSha256Hex: _shaB64k,
          bytes: _chunked(data, 4096),
        ),
      );
      await _waitForState(store, 'fixture-b', OfflineJobState.completed);

      final path = store.publishedFilePath('fixture-b');
      final written = await File(path!).readAsBytes();
      expect(written, data);
    });
  });

  group('validation', () {
    test('rejects invalid job IDs', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      for (final badId in ['../etc/passwd', 'foo/bar', 'foo..bar', '.hidden', '', 'foo\\bar']) {
        expect(
          () => store.startTransfer(
            OfflineTransferRequest(
              jobId: badId,
              expectedBytes: data.length,
              expectedSha256Hex: _shaA256,
              bytes: Stream<List<int>>.value(data),
            ),
          ),
          throwsA(isA<OfflineStoreException>()),
          reason: 'job ID "$badId" should be rejected',
        );
      }
    });

    test('rejects invalid digest format', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      for (final badDigest in [
        'xyz',
        _shaA256.toUpperCase(),
        _shaA256.substring(1),
        '${_shaA256}ff',
        'g' * 64,
      ]) {
        expect(
          () => store.startTransfer(
            OfflineTransferRequest(
              jobId: 'bad-digest',
              expectedBytes: data.length,
              expectedSha256Hex: badDigest,
              bytes: Stream<List<int>>.value(data),
            ),
          ),
          throwsA(isA<OfflineStoreException>()),
          reason: 'digest "$badDigest" should be rejected',
        );
      }
    });

    test('rejects non-positive expectedBytes', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      expect(
        () => store.startTransfer(
          OfflineTransferRequest(
            jobId: 'zero',
            expectedBytes: 0,
            expectedSha256Hex: _shaOneZero,
            bytes: Stream<List<int>>.value(<int>[]),
          ),
        ),
        throwsA(isA<OfflineStoreException>()),
      );
    });

    test('rejects operations before open', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      expect(() => store.listJobs(), throwsStateError);
      expect(() => store.job('x'), throwsStateError);
    });

    test('rejects invalid constructor arguments', () {
      expect(() => OfflineStore(rootPath: '', quotaBytes: 1024), throwsArgumentError);
      expect(() => OfflineStore(rootPath: '/tmp/x', quotaBytes: 0), throwsArgumentError);
      expect(
        () => OfflineStore(rootPath: '/tmp/x', quotaBytes: 1024, maxFileBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => OfflineStore(rootPath: '/tmp/x', quotaBytes: 1024, maxFileBytes: 2048),
        throwsArgumentError,
      );
    });
  });

  group('integrity failures', () {
    test('digest mismatch fails and removes partial', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'bad-digest-job',
          expectedBytes: data.length,
          expectedSha256Hex: _shaB64k, // wrong digest
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'bad-digest-job', OfflineJobState.failed);

      final snapshot = store.job('bad-digest-job')!;
      expect(snapshot.state, OfflineJobState.failed);
      expect(snapshot.failureReason, contains('digest mismatch'));
      expect(store.publishedFilePath('bad-digest-job'), isNull);
      // Partial file must be removed on digest mismatch.
      expect(await File('${dir.path}/partial/bad-digest-job.part').exists(), isFalse);
    });

    test('size mismatch (too few bytes) fails', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA().sublist(0, 100); // only 100 of 256 bytes
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'short',
          expectedBytes: 256,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'short', OfflineJobState.failed);
      expect(store.job('short')!.failureReason, contains('size mismatch'));
    });

    test('byte overflow (too many bytes) fails', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      final oversized = <int>[...data, ...data]; // 512 bytes for a 256-byte job
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'overflow',
          expectedBytes: 256,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(oversized),
        ),
      );
      await _waitForState(store, 'overflow', OfflineJobState.failed);
      expect(store.job('overflow')!.failureReason, contains('overflow'));
    });

    test('stream error mid-transfer fails but preserves partial', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA().sublist(0, 100);
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'stream-error',
          expectedBytes: 256,
          expectedSha256Hex: _shaA256,
          bytes: _erroring(data, StateError('network dropped')),
        ),
      );
      await _waitForState(store, 'stream-error', OfflineJobState.failed);

      final snapshot = store.job('stream-error')!;
      expect(snapshot.failureReason, contains('stream error'));
      expect(snapshot.bytesReceived, 100);
      // Partial is preserved for potential resume.
      expect(await File('${dir.path}/partial/stream-error.part').exists(), isTrue);
    });
  });

  group('pause and resume', () {
    test('pause preserves partial, resume completes', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureB();
      final firstHalf = data.sublist(0, 500);
      final secondHalf = data.sublist(500);

      // Start with a stream that delivers 500 bytes then hangs.
      final attempt1 = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'resume-job',
          expectedBytes: data.length,
          expectedSha256Hex: _shaB64k,
          bytes: _pending(firstHalf),
        ),
      );
      await _waitForBytes(store, 'resume-job', 500);

      // Pause the transfer.
      await store.pauseTransfer('resume-job', attempt: attempt1.serial);
      expect(store.job('resume-job')!.state, OfflineJobState.paused);
      expect(store.job('resume-job')!.bytesReceived, 500);

      // Resume with the remaining bytes and partial digest validation.
      final attempt2 = await store.resumeTransfer(
        'resume-job',
        bytes: Stream<List<int>>.value(secondHalf),
        expectedPartialSha256Hex: _shaBFirst500,
      );
      expect(attempt2.serial, greaterThan(attempt1.serial));

      await _waitForState(store, 'resume-job', OfflineJobState.completed);
      final path = store.publishedFilePath('resume-job');
      final written = await File(path!).readAsBytes();
      expect(written, data);
    });

    test('resume with mismatched partial digest discards and restarts', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureB();
      final firstHalf = data.sublist(0, 500);

      final attempt1 = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'resume-mismatch',
          expectedBytes: data.length,
          expectedSha256Hex: _shaB64k,
          bytes: _pending(firstHalf),
        ),
      );
      await _waitForBytes(store, 'resume-mismatch', 500);
      await store.pauseTransfer('resume-mismatch', attempt: attempt1.serial);

      // Provide a WRONG partial digest: the store must discard and restart.
      final attempt2 = await store.resumeTransfer(
        'resume-mismatch',
        bytes: Stream<List<int>>.value(data), // full data from zero
        expectedPartialSha256Hex: _sha100xAB, // wrong partial digest
      );
      expect(attempt2.serial, greaterThan(attempt1.serial));

      await _waitForState(store, 'resume-mismatch', OfflineJobState.completed);
      final path = store.publishedFilePath('resume-mismatch');
      final written = await File(path!).readAsBytes();
      expect(written, data);
    });

    test('resume from failed state works', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      final firstPart = data.sublist(0, 100);
      final secondPart = data.sublist(100);

      // Start, deliver 100 bytes, then error.
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'resume-failed',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _erroring(firstPart, StateError('boom')),
        ),
      );
      await _waitForState(store, 'resume-failed', OfflineJobState.failed);
      expect(store.job('resume-failed')!.bytesReceived, 100);

      // Resume from failed state with remaining bytes.
      await store.resumeTransfer('resume-failed', bytes: Stream<List<int>>.value(secondPart));
      await _waitForState(store, 'resume-failed', OfflineJobState.completed);

      final path = store.publishedFilePath('resume-failed');
      final written = await File(path!).readAsBytes();
      expect(written, data);
    });

    test('pause with stale attempt is rejected', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      final attempt = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'stale-pause',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data),
        ),
      );
      await _waitForBytes(store, 'stale-pause', data.length);

      // Pause with the correct attempt, then try to pause again with the same
      // (now stale) attempt.
      await store.pauseTransfer('stale-pause', attempt: attempt.serial);
      expect(
        () => store.pauseTransfer('stale-pause', attempt: attempt.serial),
        throwsA(isA<OfflineStoreException>()),
      );
    });
  });

  group('cancellation', () {
    test('cancel active transfer removes partial', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      final attempt = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'cancel-active',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data.sublist(0, 100)),
        ),
      );
      await _waitForBytes(store, 'cancel-active', 100);

      await store.cancelTransfer('cancel-active', attempt: attempt.serial);
      expect(store.job('cancel-active')!.state, OfflineJobState.cancelled);
      expect(store.job('cancel-active')!.bytesReceived, 0);
      expect(await File('${dir.path}/partial/cancel-active.part').exists(), isFalse);
    });

    test('cancel paused transfer removes partial', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      final attempt = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'cancel-paused',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data.sublist(0, 100)),
        ),
      );
      await _waitForBytes(store, 'cancel-paused', 100);
      await store.pauseTransfer('cancel-paused', attempt: attempt.serial);

      // After pause, the attempt serial is still current.
      await store.cancelTransfer('cancel-paused', attempt: attempt.serial);
      expect(store.job('cancel-paused')!.state, OfflineJobState.cancelled);
      expect(await File('${dir.path}/partial/cancel-paused.part').exists(), isFalse);
    });

    test('cancel with stale attempt is rejected', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      final attempt = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'stale-cancel',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data),
        ),
      );
      await _waitForBytes(store, 'stale-cancel', data.length);
      await store.pauseTransfer('stale-cancel', attempt: attempt.serial);

      // Resume mints a new attempt; the old one is now stale.
      final attempt2 = await store.resumeTransfer('stale-cancel', bytes: _pending(<int>[]));
      expect(
        () => store.cancelTransfer('stale-cancel', attempt: attempt.serial),
        throwsA(isA<OfflineStoreException>()),
      );
      // The new attempt can still cancel.
      await store.cancelTransfer('stale-cancel', attempt: attempt2.serial);
      expect(store.job('stale-cancel')!.state, OfflineJobState.cancelled);
    });
  });

  group('stale attempt fencing', () {
    test('late chunks from retired attempt are discarded', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      final controller = StreamController<List<int>>();

      final attempt1 = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'fencing',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: controller.stream,
        ),
      );

      // Deliver first half.
      controller.add(data.sublist(0, 128));
      await _waitForBytes(store, 'fencing', 128);

      // Pause and resume with a new stream; attempt1 is now retired.
      await store.pauseTransfer('fencing', attempt: attempt1.serial);
      final controller2 = StreamController<List<int>>();
      final attempt2 = await store.resumeTransfer('fencing', bytes: controller2.stream);

      // Late chunk from the retired attempt1 subscription must be ignored.
      controller.add(data.sublist(128, 256));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(store.job('fencing')!.bytesReceived, 128);

      // The new attempt delivers the rest.
      controller2.add(data.sublist(128));
      controller2.close();
      await _waitForState(store, 'fencing', OfflineJobState.completed);
      expect(attempt2.serial, greaterThan(attempt1.serial));

      final path = store.publishedFilePath('fencing');
      final written = await File(path!).readAsBytes();
      expect(written, data);

      await controller.close();
    });

    test('progress events carry attempt serial for fencing', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final events = <OfflineProgress>[];
      final sub = store.progress.listen(events.add);
      addTearDown(sub.cancel);

      final data = _fixtureA();
      final attempt = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'progress-test',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _chunked(data, 64),
        ),
      );
      await _waitForState(store, 'progress-test', OfflineJobState.completed);

      expect(events, isNotEmpty);
      for (final event in events) {
        expect(event.jobId, 'progress-test');
        expect(event.attempt, attempt.serial);
        expect(event.expectedBytes, data.length);
      }
      // Progress is monotonically non-decreasing.
      for (var i = 1; i < events.length; i++) {
        expect(events[i].bytesReceived, greaterThanOrEqualTo(events[i - 1].bytesReceived));
      }
      expect(events.last.bytesReceived, data.length);
    });
  });

  group('quota and bounds', () {
    test('quota exceeded is refused', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 512);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA(); // 256 bytes
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'quota-1',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'quota-1', OfflineJobState.completed);

      // Second 256-byte job would bring total to 512, which fits.
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'quota-2',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'quota-2', OfflineJobState.completed);

      // Third job would exceed 512.
      expect(
        () => store.startTransfer(
          OfflineTransferRequest(
            jobId: 'quota-3',
            expectedBytes: data.length,
            expectedSha256Hex: _shaA256,
            bytes: Stream<List<int>>.value(data),
          ),
        ),
        throwsA(isA<OfflineStoreException>()),
      );
    });

    test('maxFileBytes exceeded is refused', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024, maxFileBytes: 128);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA(); // 256 bytes > 128 max
      expect(
        () => store.startTransfer(
          OfflineTransferRequest(
            jobId: 'too-big',
            expectedBytes: data.length,
            expectedSha256Hex: _shaA256,
            bytes: Stream<List<int>>.value(data),
          ),
        ),
        throwsA(isA<OfflineStoreException>()),
      );
    });

    test('usedBytes tracks partial and published', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      expect(store.usedBytes, 0);

      final data = _fixtureA();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'usage-1',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'usage-1', OfflineJobState.completed);
      expect(store.usedBytes, 256);

      // Start a second job that stays partial.
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'usage-2',
          expectedBytes: 1000,
          expectedSha256Hex: _shaC1000,
          bytes: _pending(_fixtureC().sublist(0, 200)),
        ),
      );
      await _waitForBytes(store, 'usage-2', 200);
      expect(store.usedBytes, 456);
    });
  });

  group('recovery after restart', () {
    test('downloading job becomes paused on reopen', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));

      final store1 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store1.open();
      final data = _fixtureA();
      await store1.startTransfer(
        OfflineTransferRequest(
          jobId: 'recover-paused',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data.sublist(0, 100)),
        ),
      );
      await _waitForBytes(store1, 'recover-paused', 100);
      // Simulate crash: close without cancelling (close pauses active jobs).
      await store1.close();

      // Reopen: the job should be paused with 100 bytes preserved.
      final store2 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store2.open();
      addTearDown(store2.close);

      final snapshot = store2.job('recover-paused')!;
      expect(snapshot.state, OfflineJobState.paused);
      expect(snapshot.bytesReceived, 100);
      expect(snapshot.canResume, isTrue);

      // Resume and complete.
      await store2.resumeTransfer(
        'recover-paused',
        bytes: Stream<List<int>>.value(data.sublist(100)),
      );
      await _waitForState(store2, 'recover-paused', OfflineJobState.completed);
      final path = store2.publishedFilePath('recover-paused');
      final written = await File(path!).readAsBytes();
      expect(written, data);
    });

    test('completed job survives restart', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));

      final store1 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store1.open();
      final data = _fixtureA();
      await store1.startTransfer(
        OfflineTransferRequest(
          jobId: 'recover-completed',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store1, 'recover-completed', OfflineJobState.completed);
      await store1.close();

      final store2 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store2.open();
      addTearDown(store2.close);

      final snapshot = store2.job('recover-completed')!;
      expect(snapshot.state, OfflineJobState.completed);
      expect(snapshot.isPublished, isTrue);
      final path = store2.publishedFilePath('recover-completed');
      expect(path, isNotNull);
      final written = await File(path!).readAsBytes();
      expect(written, data);
    });

    test('completed job with missing file becomes failed', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));

      final store1 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store1.open();
      final data = _fixtureA();
      await store1.startTransfer(
        OfflineTransferRequest(
          jobId: 'recover-missing',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store1, 'recover-missing', OfflineJobState.completed);
      await store1.close();

      // Delete the published file behind the store's back.
      await File('${dir.path}/files/recover-missing.bin').delete();

      final store2 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store2.open();
      addTearDown(store2.close);

      final snapshot = store2.job('recover-missing')!;
      expect(snapshot.state, OfflineJobState.failed);
      expect(snapshot.failureReason, contains('published file lost'));
    });

    test('orphaned partial file is cleaned up on reopen', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));

      // Create an orphaned partial file with no manifest entry.
      await Directory('${dir.path}/partial').create(recursive: true);
      await File('${dir.path}/partial/orphan.part').writeAsBytes([1, 2, 3]);
      await Directory('${dir.path}/files').create(recursive: true);
      await File('${dir.path}/files/orphan.bin').writeAsBytes([4, 5, 6]);

      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      expect(await File('${dir.path}/partial/orphan.part').exists(), isFalse);
      expect(await File('${dir.path}/files/orphan.bin').exists(), isFalse);
      expect(store.listJobs(), isEmpty);
    });

    test('corrupt manifest is tolerated', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));

      await File('${dir.path}/manifest.json').writeAsString('not json {{{');
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      expect(store.listJobs(), isEmpty);
    });

    test('paused job with missing partial becomes failed', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));

      final store1 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store1.open();
      final data = _fixtureA();
      final attempt = await store1.startTransfer(
        OfflineTransferRequest(
          jobId: 'recover-lost-partial',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data.sublist(0, 100)),
        ),
      );
      await _waitForBytes(store1, 'recover-lost-partial', 100);
      await store1.pauseTransfer('recover-lost-partial', attempt: attempt.serial);
      await store1.close();

      // Delete the partial file behind the store's back.
      await File('${dir.path}/partial/recover-lost-partial.part').delete();

      final store2 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store2.open();
      addTearDown(store2.close);

      final snapshot = store2.job('recover-lost-partial')!;
      expect(snapshot.state, OfflineJobState.failed);
      expect(snapshot.failureReason, contains('partial file lost'));
    });
  });

  group('removal', () {
    test('removeFile deletes published file and manifest entry', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'remove-me',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'remove-me', OfflineJobState.completed);
      expect(store.usedBytes, 256);

      await store.removeFile('remove-me');
      expect(store.job('remove-me'), isNull);
      expect(store.usedBytes, 0);
      expect(await File('${dir.path}/files/remove-me.bin').exists(), isFalse);
    });

    test('removeFile refuses active transfer', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'remove-active',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data),
        ),
      );
      await _waitForBytes(store, 'remove-active', data.length);

      expect(() => store.removeFile('remove-active'), throwsA(isA<OfflineStoreException>()));
    });

    test('removeFile on unknown job throws', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      expect(() => store.removeFile('nonexistent'), throwsA(isA<OfflineStoreException>()));
    });
  });

  group('duplicate and conflict handling', () {
    test('duplicate job ID in non-terminal state is refused', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'dupe',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data),
        ),
      );
      await _waitForBytes(store, 'dupe', data.length);

      expect(
        () => store.startTransfer(
          OfflineTransferRequest(
            jobId: 'dupe',
            expectedBytes: data.length,
            expectedSha256Hex: _shaA256,
            bytes: Stream<List<int>>.value(data),
          ),
        ),
        throwsA(isA<OfflineStoreException>()),
      );
    });

    test('restart after cancel mints a fresh attempt serial', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final data = _fixtureA();
      final attempt1 = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'restart-serial',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data.sublist(0, 50)),
        ),
      );
      await _waitForBytes(store, 'restart-serial', 50);
      await store.cancelTransfer('restart-serial', attempt: attempt1.serial);

      // Starting again after cancel replaces the entry with a new serial.
      final attempt2 = await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'restart-serial',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      expect(attempt2.serial, greaterThan(attempt1.serial));
      await _waitForState(store, 'restart-serial', OfflineJobState.completed);
    });
  });

  group('concurrent transfers', () {
    test('multiple jobs transfer independently', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      addTearDown(store.close);

      final dataA = _fixtureA();
      final dataC = _fixtureC();
      final dataAB = _fixture100xAB();

      await Future.wait([
        store.startTransfer(
          OfflineTransferRequest(
            jobId: 'concurrent-a',
            expectedBytes: dataA.length,
            expectedSha256Hex: _shaA256,
            bytes: _chunked(dataA, 32),
          ),
        ),
        store.startTransfer(
          OfflineTransferRequest(
            jobId: 'concurrent-c',
            expectedBytes: dataC.length,
            expectedSha256Hex: _shaC1000,
            bytes: _chunked(dataC, 100),
          ),
        ),
        store.startTransfer(
          OfflineTransferRequest(
            jobId: 'concurrent-ab',
            expectedBytes: dataAB.length,
            expectedSha256Hex: _sha100xAB,
            bytes: _chunked(dataAB, 10),
          ),
        ),
      ]);

      await _waitForState(store, 'concurrent-a', OfflineJobState.completed);
      await _waitForState(store, 'concurrent-c', OfflineJobState.completed);
      await _waitForState(store, 'concurrent-ab', OfflineJobState.completed);

      expect(await File(store.publishedFilePath('concurrent-a')!).readAsBytes(), dataA);
      expect(await File(store.publishedFilePath('concurrent-c')!).readAsBytes(), dataC);
      expect(await File(store.publishedFilePath('concurrent-ab')!).readAsBytes(), dataAB);
      expect(store.usedBytes, dataA.length + dataC.length + dataAB.length);
    });
  });

  group('manifest content', () {
    test('manifest persists no URLs or credentials', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();

      final data = _fixtureA();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'manifest-check',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: Stream<List<int>>.value(data),
        ),
      );
      await _waitForState(store, 'manifest-check', OfflineJobState.completed);
      await store.close();

      final manifest = await File('${dir.path}/manifest.json').readAsString();
      final decoded = jsonDecode(manifest) as Map<String, dynamic>;
      expect(decoded['version'], 1);
      final jobs = decoded['jobs'] as List;
      expect(jobs.length, 1);
      final job = jobs[0] as Map<String, dynamic>;

      // Only opaque identifiers, digests, sizes and states are persisted.
      final keys = job.keys.toSet();
      expect(
        keys,
        containsAll([
          'jobId',
          'state',
          'expectedBytes',
          'expectedSha256Hex',
          'bytesReceived',
          'attempt',
        ]),
      );
      // No URL, credential, or path fields.
      final manifestLower = manifest.toLowerCase();
      expect(manifestLower, isNot(contains('http')));
      expect(manifestLower, isNot(contains('url')));
      expect(manifestLower, isNot(contains('token')));
      expect(manifestLower, isNot(contains('credential')));
      expect(manifestLower, isNot(contains('password')));
      expect(manifestLower, isNot(contains('secret')));
      expect(manifestLower, isNot(contains('authorization')));
    });
  });

  group('close behavior', () {
    test('close pauses active transfers and persists', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();

      final data = _fixtureA();
      await store.startTransfer(
        OfflineTransferRequest(
          jobId: 'close-pauses',
          expectedBytes: data.length,
          expectedSha256Hex: _shaA256,
          bytes: _pending(data.sublist(0, 80)),
        ),
      );
      await _waitForBytes(store, 'close-pauses', 80);
      await store.close();

      // Reopen: the job should be paused.
      final store2 = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store2.open();
      addTearDown(store2.close);
      expect(store2.job('close-pauses')!.state, OfflineJobState.paused);
      expect(store2.job('close-pauses')!.bytesReceived, 80);
    });

    test('operations after close throw StateError', () async {
      final dir = await _tempDir();
      addTearDown(() => dir.delete(recursive: true));
      final store = OfflineStore(rootPath: dir.path, quotaBytes: 1024 * 1024);
      await store.open();
      await store.close();

      expect(() => store.listJobs(), throwsStateError);
    });
  });
}

/// Polls until the job reaches [state] or the timeout elapses.
Future<void> _waitForState(
  OfflineStore store,
  String jobId,
  OfflineJobState state, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final snapshot = store.job(jobId);
    if (snapshot != null && snapshot.state == state) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  final snapshot = store.job(jobId);
  throw TestFailure(
    'timed out waiting for job $jobId to reach $state; '
    'current: ${snapshot?.state} (${snapshot?.failureReason})',
  );
}

/// Polls until the job has received at least [bytes] bytes.
Future<void> _waitForBytes(
  OfflineStore store,
  String jobId,
  int bytes, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final snapshot = store.job(jobId);
    if (snapshot != null && snapshot.bytesReceived >= bytes) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  final snapshot = store.job(jobId);
  throw TestFailure(
    'timed out waiting for job $jobId to reach $bytes bytes; '
    'current: ${snapshot?.bytesReceived}',
  );
}
