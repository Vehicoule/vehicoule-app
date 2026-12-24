import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

/// Lifecycle states for one offline job, mirroring the Blood `DownloadPhase`
/// model in `core/downloads.blood`. A playable file exists only in
/// [OfflineJobState.completed]; every other state refuses publication.
enum OfflineJobState { downloading, paused, verifying, completed, failed, cancelled }

/// Fencing token for one transfer attempt. Every mutating call and every
/// progress event carries the attempt serial; operations tagged with a stale
/// serial are rejected, matching Blood's `DownloadAttempt { job, serial }`.
final class OfflineAttempt {
  const OfflineAttempt({required this.jobId, required this.serial});

  final String jobId;
  final int serial;

  @override
  bool operator ==(Object other) =>
      other is OfflineAttempt && other.jobId == jobId && other.serial == serial;

  @override
  int get hashCode => Object.hash(jobId, serial);

  @override
  String toString() => 'OfflineAttempt(jobId: $jobId, serial: $serial)';
}

/// Host-provided description of one fresh transfer. The store performs no
/// network access; the host authorizes every byte through [bytes].
final class OfflineTransferRequest {
  const OfflineTransferRequest({
    required this.jobId,
    required this.expectedBytes,
    required this.expectedSha256Hex,
    required this.bytes,
  });

  /// Opaque host-assigned job identity. Must match `[a-zA-Z0-9][a-zA-Z0-9._-]*`
  /// and must not contain `..`; it is used directly as a file name stem.
  final String jobId;

  /// Exact expected size in bytes. Bounded by the store's `maxFileBytes`.
  final int expectedBytes;

  /// Expected SHA-256 of the complete file as 64 lowercase hex characters.
  final String expectedSha256Hex;

  /// The authorized byte source. The store listens to this stream and writes
  /// chunks to the partial file; it never opens a connection itself.
  final Stream<List<int>> bytes;
}

/// Immutable view of one job's durable state, safe to hand to the UI.
final class OfflineJobSnapshot {
  const OfflineJobSnapshot({
    required this.jobId,
    required this.state,
    required this.bytesReceived,
    required this.expectedBytes,
    required this.attempt,
    this.failureReason,
  });

  final String jobId;
  final OfflineJobState state;
  final int bytesReceived;
  final int expectedBytes;

  /// The current attempt serial. Monotonic per job across restarts.
  final int attempt;

  /// Set when [state] is [OfflineJobState.failed]; null otherwise.
  final String? failureReason;

  /// Whether the host may call `resumeTransfer` for this job.
  bool get canResume => state == OfflineJobState.paused || state == OfflineJobState.failed;

  /// Whether the host may call `cancelTransfer` for this job.
  bool get canCancel => state == OfflineJobState.downloading || state == OfflineJobState.paused;

  /// Whether a verified published file exists for this job.
  bool get isPublished => state == OfflineJobState.completed;
}

/// Progress event emitted during an active transfer. Tagged with the attempt
/// serial so the host can fence late events from retired attempts.
final class OfflineProgress {
  const OfflineProgress({
    required this.jobId,
    required this.attempt,
    required this.bytesReceived,
    required this.expectedBytes,
  });

  final String jobId;
  final int attempt;
  final int bytesReceived;
  final int expectedBytes;
}

/// Raised when a store operation is refused: invalid request, stale attempt,
/// quota exceeded, digest mismatch, or conflicting job state.
final class OfflineStoreException implements Exception {
  const OfflineStoreException(this.message);

  final String message;

  @override
  String toString() => 'OfflineStoreException: $message';
}

/// App-private offline file storage with a resumable transfer adapter over
/// host-injected byte streams.
///
/// The store owns a root directory supplied by the host (typically the app's
/// private documents or support directory). It never performs network access,
/// never persists URLs or credentials, and never sees bytes the host has not
/// explicitly authorized through [OfflineTransferRequest.bytes].
///
/// Layout under the root:
///   manifest.json            durable job registry (atomic tmp+rename writes)
///   partial/`<jobId>`.part   in-flight bytes for resumable jobs
///   files/`<jobId>`.bin      verified published files
///
/// Integrity uses the streaming SHA-256 implementation from package:crypto. Publication is atomic: bytes land in `partial/`, the
/// digest is verified, the file is flushed, then renamed into `files/`.
///
/// Recovery on [open] reconciles the manifest with on-disk state: orphaned
/// partial and published files are removed, jobs interrupted mid-transfer
/// become [OfflineJobState.paused] (resumable), and published files are checked against their expected size and digest.
final class OfflineStore {
  OfflineStore({required String rootPath, required this.quotaBytes, int? maxFileBytes})
    : _rootPath = rootPath,
      _maxFileBytes = maxFileBytes ?? quotaBytes {
    if (rootPath.isEmpty) {
      throw ArgumentError.value(rootPath, 'rootPath', 'must not be empty');
    }
    if (quotaBytes <= 0) {
      throw ArgumentError.value(quotaBytes, 'quotaBytes', 'must be positive');
    }
    if (_maxFileBytes <= 0 || _maxFileBytes > quotaBytes) {
      throw ArgumentError.value(
        _maxFileBytes,
        'maxFileBytes',
        'must be positive and not exceed quotaBytes',
      );
    }
  }

  final String _rootPath;

  /// Total byte budget across all partial and published files.
  final int quotaBytes;

  final int _maxFileBytes;

  /// Maximum size of a single file. Requests above this are refused.
  /// Defaults to [quotaBytes].
  int get maxFileBytes => _maxFileBytes;

  static const _manifestName = 'manifest.json';
  static const _partialDir = 'partial';
  static const _filesDir = 'files';
  static const _manifestVersion = 1;

  final _jobs = <String, _JobEntry>{};
  final _terminalWaiters = <String, List<Completer<OfflineJobSnapshot>>>{};
  final _progressController = StreamController<OfflineProgress>.broadcast();
  Future<void> _writeChain = Future<void>.value();
  bool _opened = false;
  bool _closed = false;

  String get _manifestPath => '$_rootPath/$_manifestName';
  String get _partialPath => '$_rootPath/$_partialDir';
  String get _filesPath => '$_rootPath/$_filesDir';

  String _partialFileFor(String jobId) => '$_partialPath/$jobId.part';
  String _publishedFileFor(String jobId) => '$_filesPath/$jobId.bin';

  /// Total bytes currently stored (partial + published).
  int get usedBytes {
    var total = 0;
    for (final entry in _jobs.values) {
      total += entry.bytesReceived;
    }
    return total;
  }

  /// Broadcast stream of progress events. Events carry the attempt serial;
  /// the host must ignore events whose serial is stale for the job.
  Stream<OfflineProgress> get progress => _progressController.stream;

  /// Opens the store: creates the directory layout, loads the manifest, and
  /// reconciles durable state with on-disk files. Must be called before any
  /// other operation. Safe to call once; subsequent calls are no-ops.
  Future<void> open() async {
    if (_opened) return;
    if (_closed) {
      throw StateError('OfflineStore is closed; create a new instance');
    }
    await Directory(_partialPath).create(recursive: true);
    await Directory(_filesPath).create(recursive: true);
    await _loadManifest();
    await _reconcile();
    _opened = true;
  }

  /// Closes the store. Active transfers are cancelled; partial files for
  /// paused jobs are preserved for the next [open].
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final entry in _jobs.values.toList()) {
      if (entry.subscription != null) {
        await entry.subscription!.cancel();
        entry.subscription = null;
        await entry.closeSink();
        if (entry.state == OfflineJobState.downloading) {
          entry.state = OfflineJobState.paused;
        }
      }
    }
    final closing = <String, OfflineJobSnapshot>{
      for (final entry in _jobs.values) entry.jobId: _snapshot(entry),
    };
    await _persistManifest();
    for (final MapEntry(key: jobId, value: snapshot) in closing.entries) {
      final waiters = _terminalWaiters.remove(jobId);
      if (waiters == null) continue;
      for (final waiter in waiters) {
        if (!waiter.isCompleted) waiter.complete(snapshot);
      }
    }
    await _progressController.close();
  }

  /// Completes when [jobId] settles in a terminal state (completed, failed
  /// or cancelled) and returns that snapshot. A job already terminal resolves
  /// immediately; closing the store resolves pending waiters with the current
  /// snapshot.
  Future<OfflineJobSnapshot> waitForTerminal(String jobId) {
    _ensureOpen();
    final entry = _requireJob(jobId);
    if (_isTerminalState(entry.state)) {
      return Future<OfflineJobSnapshot>.value(_snapshot(entry));
    }
    final completer = Completer<OfflineJobSnapshot>();
    (_terminalWaiters[jobId] ??= <Completer<OfflineJobSnapshot>>[]).add(completer);
    return completer.future;
  }

  static bool _isTerminalState(OfflineJobState state) =>
      state == OfflineJobState.completed ||
      state == OfflineJobState.failed ||
      state == OfflineJobState.cancelled;

  void _notifyTerminal(_JobEntry entry) {
    if (!_isTerminalState(entry.state)) return;
    final waiters = _terminalWaiters.remove(entry.jobId);
    if (waiters == null) return;
    final snapshot = _snapshot(entry);
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete(snapshot);
    }
  }

  /// Returns snapshots of all known jobs, sorted by job ID.
  List<OfflineJobSnapshot> listJobs() {
    _ensureOpen();
    final ids = _jobs.keys.toList()..sort();
    return [for (final id in ids) _snapshot(_jobs[id]!)];
  }

  /// Returns the snapshot for [jobId], or null when unknown.
  OfflineJobSnapshot? job(String jobId) {
    _ensureOpen();
    final entry = _jobs[jobId];
    return entry == null ? null : _snapshot(entry);
  }

  /// Returns the absolute path of the published file for [jobId], or null
  /// when the job has no verified published copy.
  String? publishedFilePath(String jobId) {
    _ensureOpen();
    final entry = _jobs[jobId];
    if (entry == null || entry.state != OfflineJobState.completed) return null;
    return _publishedFileFor(jobId);
  }

  /// Starts a fresh transfer for [request]. The job must not already exist in
  /// a non-terminal state. Returns the fencing token for this attempt.
  ///
  /// Throws [OfflineStoreException] when the job ID is invalid, a conflicting
  /// job exists, the expected size exceeds [maxFileBytes], or the quota would
  /// be exceeded.
  Future<OfflineAttempt> startTransfer(OfflineTransferRequest request) async {
    _ensureOpen();
    _validateJobId(request.jobId);
    _validateDigest(request.expectedSha256Hex, 'expectedSha256Hex');
    if (request.expectedBytes <= 0) {
      throw OfflineStoreException('expectedBytes must be positive');
    }
    if (request.expectedBytes > maxFileBytes) {
      throw OfflineStoreException(
        'expectedBytes ${request.expectedBytes} exceeds maxFileBytes $maxFileBytes',
      );
    }
    final existing = _jobs[request.jobId];
    if (existing != null &&
        existing.state != OfflineJobState.cancelled &&
        existing.state != OfflineJobState.failed) {
      throw OfflineStoreException('job ${request.jobId} already exists in state ${existing.state}');
    }
    _checkQuota(request.jobId, request.expectedBytes);

    // A previous terminal entry for the same ID is fully replaced.
    if (existing != null) {
      await _removeFilesFor(request.jobId);
    }

    final entry = _JobEntry(
      jobId: request.jobId,
      expectedBytes: request.expectedBytes,
      expectedSha256Hex: request.expectedSha256Hex,
      state: OfflineJobState.downloading,
      attempt: (existing?.attempt ?? 0) + 1,
    );
    _jobs[request.jobId] = entry;
    await _persistManifest();
    _pump(entry, request.bytes, append: false);
    return OfflineAttempt(jobId: request.jobId, serial: entry.attempt);
  }

  /// Pauses an active transfer, preserving partial bytes for a later resume.
  /// The [attempt] must match the current attempt serial.
  Future<void> pauseTransfer(String jobId, {required int attempt}) async {
    _ensureOpen();
    final entry = _requireJob(jobId);
    _requireAttempt(entry, attempt);
    if (entry.state != OfflineJobState.downloading) {
      throw OfflineStoreException('job $jobId is ${entry.state}, not downloading');
    }
    await entry.subscription?.cancel();
    entry.subscription = null;
    await entry.closeSink();
    entry.state = OfflineJobState.paused;
    await _persistManifest();
  }

  /// Resumes a paused or failed transfer with a new host-provided byte stream
  /// starting at the current [bytesReceived] offset. Returns a fresh attempt
  /// token; the previous attempt is permanently fenced.
  ///
  /// When [expectedPartialSha256Hex] is provided, the existing partial file is
  /// verified against it before appending. On mismatch the partial is discarded
  /// and the transfer restarts from zero, matching the Blood download model:
  /// "if the object changed, discard the partial copy and start a fresh job."
  Future<OfflineAttempt> resumeTransfer(
    String jobId, {
    required Stream<List<int>> bytes,
    String? expectedPartialSha256Hex,
  }) async {
    _ensureOpen();
    final entry = _requireJob(jobId);
    if (entry.state != OfflineJobState.paused && entry.state != OfflineJobState.failed) {
      throw OfflineStoreException('job $jobId is ${entry.state}, not paused or failed');
    }
    _checkQuota(jobId, entry.expectedBytes);
    if (expectedPartialSha256Hex != null) {
      _validateDigest(expectedPartialSha256Hex, 'expectedPartialSha256Hex');
      await entry.closeSink();
      final partialFile = File(_partialFileFor(jobId));
      final actual = await _hashFile(partialFile);
      if (actual != expectedPartialSha256Hex) {
        // The remote object changed; discard and restart from zero.
        await _removeFilesFor(jobId);
        entry.bytesReceived = 0;
      }
    }
    await entry.closeSink();
    entry.attempt += 1;
    entry.state = OfflineJobState.downloading;
    entry.failureReason = null;
    await _persistManifest();
    _pump(entry, bytes, append: entry.bytesReceived > 0);
    return OfflineAttempt(jobId: jobId, serial: entry.attempt);
  }

  /// Cancels a transfer, deleting any partial bytes. The [attempt] must match
  /// the current attempt serial. Works from downloading or paused states.
  Future<void> cancelTransfer(String jobId, {required int attempt}) async {
    _ensureOpen();
    final entry = _requireJob(jobId);
    _requireAttempt(entry, attempt);
    if (entry.state != OfflineJobState.downloading && entry.state != OfflineJobState.paused) {
      throw OfflineStoreException('job $jobId is ${entry.state}, not cancellable');
    }
    await entry.subscription?.cancel();
    entry.subscription = null;
    await entry.closeSink();
    entry.state = OfflineJobState.cancelled;
    await _removeFilesFor(jobId);
    entry.bytesReceived = 0;
    await _persistManifest();
    _notifyTerminal(entry);
  }

  /// Removes a published file and its manifest entry. Also works for failed
  /// or cancelled jobs to reclaim their manifest slot. Active transfers must
  /// be cancelled first.
  Future<void> removeFile(String jobId) async {
    _ensureOpen();
    final entry = _requireJob(jobId);
    if (entry.state == OfflineJobState.downloading || entry.state == OfflineJobState.verifying) {
      throw OfflineStoreException('job $jobId is still active');
    }
    await entry.subscription?.cancel();
    entry.subscription = null;
    await entry.closeSink();
    await _removeFilesFor(jobId);
    _jobs.remove(jobId);
    await _persistManifest();
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  // Reserve the entire remaining size, including while a stream is idle.
  void _checkQuota(String id, int expectedBytes) {
    var available = quotaBytes;
    for (final other in _jobs.values) {
      if (other.jobId == id) continue;
      available -= switch (other.state) {
        OfflineJobState.cancelled || OfflineJobState.failed => other.bytesReceived,
        _ => other.expectedBytes,
      };
    }
    if (expectedBytes > available || expectedBytes > maxFileBytes) {
      throw const OfflineStoreException('quota exceeded');
    }
  }

  void _ensureOpen() {
    if (!_opened) throw StateError('OfflineStore.open() must be called first');
    if (_closed) throw StateError('OfflineStore is closed');
  }

  _JobEntry _requireJob(String jobId) {
    final entry = _jobs[jobId];
    if (entry == null) {
      throw OfflineStoreException('unknown job $jobId');
    }
    return entry;
  }

  void _requireAttempt(_JobEntry entry, int attempt) {
    if (attempt != entry.attempt) {
      throw OfflineStoreException(
        'stale attempt $attempt for job ${entry.jobId}; current is ${entry.attempt}',
      );
    }
  }

  OfflineJobSnapshot _snapshot(_JobEntry entry) {
    return OfflineJobSnapshot(
      jobId: entry.jobId,
      state: entry.state,
      bytesReceived: entry.bytesReceived,
      expectedBytes: entry.expectedBytes,
      attempt: entry.attempt,
      failureReason: entry.failureReason,
    );
  }

  static final _jobIdPattern = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$');

  void _validateJobId(String jobId) {
    if (jobId.isEmpty || !_jobIdPattern.hasMatch(jobId) || jobId.contains('..')) {
      throw OfflineStoreException('invalid job ID: $jobId');
    }
  }

  void _validateDigest(String hex, String field) {
    if (hex.length != 64 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) {
      throw OfflineStoreException('$field must be 64 lowercase hex characters');
    }
  }

  /// Pumps [stream] into the partial file for [entry]. When [append] is false
  /// the partial file is truncated first. Every chunk is fenced against the
  /// entry's current attempt serial: after cancel, pause, or resume, late
  /// chunks from a retired subscription are discarded.
  void _pump(_JobEntry entry, Stream<List<int>> stream, {required bool append}) {
    final attempt = entry.attempt;
    final partialFile = File(_partialFileFor(entry.jobId));
    entry.sink = partialFile.openWrite(mode: append ? FileMode.append : FileMode.write);
    var received = append ? entry.bytesReceived : 0;

    Future<void> handleChunk(List<int> chunk) async {
      // Fence: ignore chunks from a retired attempt.
      if (entry.attempt != attempt || entry.state != OfflineJobState.downloading || _closed) {
        return;
      }
      if (received + chunk.length > entry.expectedBytes) {
        entry.state = OfflineJobState.failed;
        entry.failureReason = 'byte overflow: expected ${entry.expectedBytes}';
        await entry.subscription?.cancel();
        entry.subscription = null;
        await entry.closeSink();
        await _persistManifest();
        _notifyTerminal(entry);
        return;
      }
      entry.sink?.add(chunk);
      received += chunk.length;
      entry.bytesReceived = received;
      _progressController.add(
        OfflineProgress(
          jobId: entry.jobId,
          attempt: attempt,
          bytesReceived: received,
          expectedBytes: entry.expectedBytes,
        ),
      );
    }

    Future<void> handleDone() async {
      // Fence synchronously before any await: after an error the state is
      // already failed and this handler must not overwrite the reason.
      if (entry.attempt != attempt || entry.state != OfflineJobState.downloading || _closed) {
        return;
      }
      entry.state = OfflineJobState.verifying;
      entry.subscription = null;
      await entry.closeSink();
      if (_closed) return;
      if (received != entry.expectedBytes) {
        entry.state = OfflineJobState.failed;
        entry.failureReason = 'size mismatch: got $received, expected ${entry.expectedBytes}';
        await _persistManifest();
        _notifyTerminal(entry);
        return;
      }
      await _persistManifest();
      await _verifyAndPublish(entry, attempt);
    }

    Future<void> handleError(Object error) async {
      // Transition synchronously before any await so a subsequent onDone
      // (which fires after onError for async* generators) sees the new state.
      if (entry.attempt != attempt || _closed) return;
      if (entry.state != OfflineJobState.downloading) return;
      entry.subscription = null;
      entry.state = OfflineJobState.failed;
      entry.failureReason = 'stream error';
      await entry.closeSink();
      await _persistManifest();
      _notifyTerminal(entry);
    }

    entry.subscription = stream.listen(
      handleChunk,
      onDone: handleDone,
      onError: handleError,
      cancelOnError: true,
    );
  }

  /// Verifies the partial file against the expected digest and atomically
  /// publishes it into `files/`. Fenced against [attempt].
  Future<void> _verifyAndPublish(_JobEntry entry, int attempt) async {
    final partialFile = File(_partialFileFor(entry.jobId));
    final publishedFile = File(_publishedFileFor(entry.jobId));
    try {
      final actual = await _hashFile(partialFile);
      if (entry.attempt != attempt || _closed) return;
      if (actual != entry.expectedSha256Hex) {
        entry.state = OfflineJobState.failed;
        entry.failureReason = 'digest mismatch';
        try {
          await partialFile.delete();
        } on FileSystemException {
          // Best-effort cleanup; the manifest already records the failure.
        }
        entry.bytesReceived = 0;
        await _persistManifest();
        _notifyTerminal(entry);
        return;
      }
      // Atomic publication: rename within the same filesystem.
      await partialFile.rename(publishedFile.path);
      if (entry.attempt != attempt || _closed) return;
      entry.state = OfflineJobState.completed;
      entry.failureReason = null;
      await _persistManifest();
      _notifyTerminal(entry);
    } on FileSystemException catch (e) {
      if (entry.attempt != attempt || _closed) return;
      entry.state = OfflineJobState.failed;
      entry.failureReason = 'publication failed: ${e.message}';
      await _persistManifest();
      _notifyTerminal(entry);
    }
  }

  Future<String> _hashFile(File file) async =>
      (await sha256.bind(file.openRead()).single).toString();

  Future<void> _removeFilesFor(String jobId) async {
    final partial = File(_partialFileFor(jobId));
    final published = File(_publishedFileFor(jobId));
    if (await partial.exists()) await partial.delete();
    if (await published.exists()) await published.delete();
  }

  // ---------------------------------------------------------------------------
  // Manifest persistence and recovery
  // ---------------------------------------------------------------------------

  Future<void> _loadManifest() async {
    final file = File(_manifestPath);
    if (!await file.exists()) return;
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      if (decoded['version'] != _manifestVersion) return;
      final entries = decoded['jobs'];
      if (entries is! List) return;
      for (final item in entries) {
        if (item is! Map<String, dynamic>) continue;
        final jobId = item['jobId'];
        final stateName = item['state'];
        final expectedBytes = item['expectedBytes'];
        final expectedSha256Hex = item['expectedSha256Hex'];
        final bytesReceived = item['bytesReceived'];
        final attempt = item['attempt'];
        if (jobId is! String ||
            stateName is! String ||
            expectedBytes is! int ||
            expectedSha256Hex is! String ||
            bytesReceived is! int ||
            attempt is! int) {
          continue;
        }
        final state = OfflineJobState.values.asNameMap()[stateName];
        if (state == null ||
            attempt <= 0 ||
            expectedBytes <= 0 ||
            bytesReceived < 0 ||
            bytesReceived > expectedBytes ||
            !_jobIdPattern.hasMatch(jobId) ||
            jobId.contains('..') ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha256Hex)) {
          continue;
        }
        _jobs[jobId] = _JobEntry(
          jobId: jobId,
          expectedBytes: expectedBytes,
          expectedSha256Hex: expectedSha256Hex,
          state: state,
          attempt: attempt,
          bytesReceived: bytesReceived,
          failureReason: item['failureReason'] as String?,
        );
      }
    } catch (_) {
      // Corrupt manifest: start empty rather than crash. Orphaned files are
      // cleaned up by _reconcile.
      _jobs.clear();
    }
  }

  /// Reconciles the loaded manifest with on-disk reality after a restart.
  Future<void> _reconcile() async {
    // Collect on-disk files.
    final partialDir = Directory(_partialPath);
    final filesDir = Directory(_filesPath);
    final onDiskPartial = <String>{};
    final onDiskPublished = <String>{};
    if (await partialDir.exists()) {
      await for (final entity in partialDir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.part')) {
          onDiskPartial.add(entity.uri.pathSegments.last.replaceFirst(RegExp(r'\.part$'), ''));
        }
      }
    }
    if (await filesDir.exists()) {
      await for (final entity in filesDir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.bin')) {
          onDiskPublished.add(entity.uri.pathSegments.last.replaceFirst(RegExp(r'\.bin$'), ''));
        }
      }
    }

    var changed = false;
    for (final entry in _jobs.values.toList()) {
      final jobId = entry.jobId;
      switch (entry.state) {
        case OfflineJobState.downloading:
        case OfflineJobState.verifying:
          // The process died mid-transfer or mid-verification. The partial
          // file may still be usable; mark paused so the host can resume.
          if (onDiskPartial.contains(jobId)) {
            entry.state = OfflineJobState.paused;
            // Trust the on-disk size over the manifest if they disagree.
            final file = File(_partialFileFor(jobId));
            entry.bytesReceived = await file.length();
          } else {
            entry.state = OfflineJobState.failed;
            entry.failureReason = 'partial file lost during restart';
            entry.bytesReceived = 0;
          }
          changed = true;
        case OfflineJobState.paused:
          if (!onDiskPartial.contains(jobId)) {
            entry.state = OfflineJobState.failed;
            entry.failureReason = 'partial file lost during restart';
            entry.bytesReceived = 0;
            changed = true;
          }
        case OfflineJobState.completed:
          final published = File(_publishedFileFor(jobId));
          if (onDiskPublished.contains(jobId)) {
            if (await published.length() != entry.expectedBytes ||
                await _hashFile(published) != entry.expectedSha256Hex) {
              await published.delete();
              entry.state = OfflineJobState.failed;
              entry.failureReason = 'published file failed integrity check';
              entry.bytesReceived = 0;
              changed = true;
            }
          } else {
            entry.state = OfflineJobState.failed;
            entry.failureReason = 'published file lost during restart';
            entry.bytesReceived = 0;
            changed = true;
          }
        case OfflineJobState.failed:
        case OfflineJobState.cancelled:
          break;
      }
    }

    // Remove orphaned files with no manifest entry.
    for (final jobId in onDiskPartial) {
      if (!_jobs.containsKey(jobId)) {
        try {
          await File(_partialFileFor(jobId)).delete();
        } on FileSystemException {
          // Best-effort cleanup of orphaned files.
        }
        changed = true;
      }
    }
    for (final jobId in onDiskPublished) {
      if (!_jobs.containsKey(jobId)) {
        try {
          await File(_publishedFileFor(jobId)).delete();
        } on FileSystemException {
          // Best-effort cleanup of orphaned files.
        }
        changed = true;
      }
    }

    if (changed) await _persistManifest();
  }

  /// Serializes manifest writes through a chain so concurrent completions
  /// cannot interleave. Uses tmp+rename for atomic replacement.
  Future<void> _persistManifest() {
    final snapshot = <String, dynamic>{
      'version': _manifestVersion,
      'jobs': [
        for (final entry in _jobs.values)
          <String, dynamic>{
            'jobId': entry.jobId,
            'state': entry.state.name,
            'expectedBytes': entry.expectedBytes,
            'expectedSha256Hex': entry.expectedSha256Hex,
            'bytesReceived': entry.bytesReceived,
            'attempt': entry.attempt,
            if (entry.failureReason != null) 'failureReason': entry.failureReason,
          },
      ],
    };
    _writeChain = _writeChain.then((_) async {
      try {
        final tmp = File('$_manifestPath.tmp');
        await tmp.writeAsString(jsonEncode(snapshot), flush: true);
        await tmp.rename(_manifestPath);
      } on FileSystemException {
        // Manifest persistence is best-effort; the in-memory state remains
        // authoritative for the current session.
      }
    });
    return _writeChain;
  }
}

/// Mutable in-memory state for one job. The manifest persists a projection of
/// this; the subscription and sink are session-only.
final class _JobEntry {
  _JobEntry({
    required this.jobId,
    required this.expectedBytes,
    required this.expectedSha256Hex,
    required this.state,
    required this.attempt,
    this.bytesReceived = 0,
    this.failureReason,
  });

  final String jobId;
  final int expectedBytes;
  final String expectedSha256Hex;
  OfflineJobState state;
  int attempt;
  int bytesReceived;
  String? failureReason;
  StreamSubscription<List<int>>? subscription;
  IOSink? sink;

  /// Flushes and closes the partial-file sink if one is open. Idempotent.
  Future<void> closeSink() async {
    final s = sink;
    if (s == null) return;
    sink = null;
    await s.flush();
    await s.close();
  }
}
