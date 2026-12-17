// Benchmark-only: capture process-wide CPU, not Flutter pipeline or presentation times.
import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

const cpuPeriodUs = 100000;

int Function() _androidProcessClock() {
  if (Abi.current() != Abi.androidArm64) {
    throw UnsupportedError('Expected Android arm64 process CPU clock');
  }
  // Bionic clock() reads CLOCK_PROCESS_CPUTIME_ID. NDK 30 time.h specifies
  // 1,000,000 ticks per second; clock_t is a signed long on this ABI.
  return DynamicLibrary.open('libc.so').lookupFunction<Long Function(), int Function()>('clock');
}

void recordCpuSample(List<List<int>> rows, int elapsedUs, int cpuUs) {
  if (cpuUs < 0) throw StateError('Process CPU clock unavailable');
  if (rows.isNotEmpty) {
    if (cpuUs < rows.last[1]) throw StateError('Nonmonotonic process CPU sample');
    if (elapsedUs <= rows.last[0]) {
      rows.last[1] = cpuUs;
      return;
    }
  }
  rows.add([elapsedUs, cpuUs]);
}

void _measure((SendPort, int Function()?, int Function()?) request) async {
  final (reply, clockForTest, wallUsForTest) = request;
  final read = clockForTest ?? _androidProcessClock();
  final stop = ReceivePort();
  final wall = wallUsForTest == null ? (Stopwatch()..start()) : null;
  int readElapsedUs() => wallUsForTest?.call() ?? wall!.elapsedMicroseconds;
  final rows = <List<int>>[];
  void capture() {
    final cpuUs = read();
    recordCpuSample(rows, readElapsedUs(), cpuUs);
  }

  capture();
  final timer = Timer.periodic(const Duration(microseconds: cpuPeriodUs), (_) => capture());
  reply.send(stop.sendPort);
  await stop.first;
  timer.cancel();
  capture();
  reply.send(rows);
  stop.close();
}

/// One independent sampler per phase. Starting it before the interaction avoids
/// delaying the sampler behind a busy Flutter UI isolate. The last row brackets
/// the entire phase, including the final partial sampling interval.
Future<List<List<int>>> sampleProcessCpu(
  Future<void> Function() body, {
  int Function()? clockForTest,
  int Function()? wallUsForTest,
}) async {
  final port = ReceivePort();
  final messages = StreamIterator<dynamic>(port);
  Isolate? worker;

  Future<T> receive<T>() async {
    if (await messages.moveNext().timeout(const Duration(seconds: 5))) {
      final result = messages.current;
      if (result is T) return result;
      throw StateError('Process CPU sampler failed: $result');
    }
    throw StateError('Process CPU sampler exited');
  }

  try {
    worker = await Isolate.spawn(
      _measure,
      (port.sendPort, clockForTest, wallUsForTest),
      onError: port.sendPort,
      onExit: port.sendPort,
    );
    final stop = await receive<SendPort>();
    await body();
    stop.send(null);
    return await receive<List<List<int>>>();
  } finally {
    worker?.kill(priority: Isolate.immediate);
    await messages.cancel();
    port.close();
  }
}
