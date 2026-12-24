import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

// Capture only the native address, never the owner's NativeCallable.
Future<int> _join(int address) => Isolate.run(
  () =>
      Pointer<NativeFunction<Int32 Function()>>.fromAddress(address)
          .asFunction<int Function()>()(),
);

class EnqueueFailure extends StateError {
  EnqueueFailure(this.code) : super('Enqueue failed ($code)');
  final int code;
  bool get full => code == -2;
}

typedef _Listener = Void Function(Int64, Int32, Pointer<Uint8>);

/// One Dart isolate owns a native session. Stop before replacing it.
class WireOwner {
  WireOwner(
    DynamicLibrary lib,
    int session, {
    bool shell = false,
    String? checkpoint,
    bool cleanApp = false,
  }) {
    final start = lib
        .lookupFunction<
          Int32 Function(Uint64, Pointer<NativeFunction<_Listener>>),
          int Function(int, Pointer<NativeFunction<_Listener>>)
        >(shell ? 'vca_shell_start' : 'vca_wire_start');
    _send = lib
        .lookupFunction<
          Int64 Function(Pointer<Uint8>, Size),
          int Function(Pointer<Uint8>, int)
        >('vca_wire_send');
    _replaceLoad = lib
        .lookupFunction<Int64 Function(), int Function()>(
          'vca_wire_replace_load',
        );
    _setRegion = lib.lookupFunction<
          Int64 Function(Pointer<Uint8>, Size),
          int Function(Pointer<Uint8>, int)
        >('vca_wire_set_region');
    _setProviderDisabled = lib.lookupFunction<
          Int64 Function(Uint64, Bool),
          int Function(int, bool)
        >('vca_wire_set_provider_disabled');
    _deviceCheck = lib.lookupFunction<
          Int64 Function(Uint64, Bool),
          int Function(int, bool)
        >('vca_wire_device_check');
    _setSaved = lib.lookupFunction<Int64 Function(Bool), int Function(bool)>(
      'vca_wire_set_saved',
    );
    _stop = lib.lookup<NativeFunction<Int32 Function()>>('vca_stop').address;
    _release = lib
        .lookupFunction<
          Void Function(Pointer<Uint8>),
          void Function(Pointer<Uint8>)
        >('vca_release');
    _listener = NativeCallable<_Listener>.listener(_receive);
    late final int code;
    try {
      if (checkpoint == null) {
        code = start(session, _listener.nativeFunction);
      } else {
        final open = lib
            .lookupFunction<
              Int32 Function(
                Uint64,
                Pointer<NativeFunction<_Listener>>,
                Pointer<Uint8>,
                Size,
              ),
              int Function(
                int,
                Pointer<NativeFunction<_Listener>>,
                Pointer<Uint8>,
                int,
              )
            >(cleanApp ? 'vca_app_start' : 'vca_persistent_start');
        final path = utf8.encode(checkpoint);
        if (path.isEmpty || path.length > 4096)
          throw ArgumentError('Checkpoint path');
        final input = _malloc(path.length);
        if (input == nullptr) throw StateError('Allocation failed');
        try {
          input.asTypedList(path.length).setAll(0, path);
          code = open(session, _listener.nativeFunction, input, path.length);
        } finally {
          _release(input);
        }
      }
    } catch (_) {
      _listener.close();
      rethrow;
    }
    if (code != 0) {
      _listener.close();
      throw StateError('Cannot start owner ($code)');
    }
  }

  final _requests = <int, Completer<List<String>>>{};
  final _drained = Completer<void>();
  late final NativeCallable<_Listener> _listener;
  late final int Function(Pointer<Uint8>, int) _send;
  late final int Function() _replaceLoad;
  late final int Function(Pointer<Uint8>, int) _setRegion;
  late final int Function(int, bool) _setProviderDisabled;
  late final int Function(int, bool) _deviceCheck;
  late final int Function(bool) _setSaved;
  late final void Function(Pointer<Uint8>) _release;
  late final int _stop;
  Future<void>? _closing;
  bool _joined = false;
  int _outstanding = 0;
  bool _closed = false;
  static const _timeout = Duration(seconds: 10);
  static final _malloc = DynamicLibrary.process()
      .lookupFunction<
        Pointer<Uint8> Function(Size),
        Pointer<Uint8> Function(int)
      >('malloc');

  Future<List<String>> exchange(String command) {
    if (_closed) throw StateError('Owner closed');
    final bytes = utf8.encode(command);
    if (bytes.isEmpty || bytes.length > 4096)
      throw ArgumentError('Command size');
    final buf = _malloc(bytes.length);
    if (buf == nullptr) throw StateError('Allocation failed');
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      final id = _send(buf, bytes.length);
      if (id <= 0) throw EnqueueFailure(id);
      final response = Completer<List<String>>();
      _requests[id] = response;
      _outstanding++;
      return response.future.timeout(
        _timeout,
        onTimeout: () {
          _requests.remove(id);
          throw TimeoutException('Native request $id', _timeout);
        },
      );
    } finally {
      _release(buf);
    }
  }

  /// Replaces the active playback load on the Blood owner thread and returns
  /// the new canonical decimal load serial.
  Future<String> replaceLoad() async {
    if (_closed) throw StateError('Owner closed');
    final id = _replaceLoad();
    if (id <= 0) throw EnqueueFailure(id);
    final response = Completer<List<String>>();
    _requests[id] = response;
    _outstanding++;
    final values = await response.future.timeout(
      _timeout,
      onTimeout: () {
        _requests.remove(id);
        throw TimeoutException('Native replaceLoad $id', _timeout);
      },
    );
    if (values.length != 1) {
      throw StateError('Unexpected replaceLoad response: $values');
    }
    return jsonDecode(values.single) as String;
  }

  /// Awaits the single response list for one enqueued owner-thread command.
  Future<List<String>> _awaitResponse(int id, String label) {
    final response = Completer<List<String>>();
    _requests[id] = response;
    _outstanding++;
    return response.future.timeout(
      _timeout,
      onTimeout: () {
        _requests.remove(id);
        throw TimeoutException('Native $label $id', _timeout);
      },
    );
  }

  Future<int> _statusCode(int id, String label) async {
    final values = await _awaitResponse(id, label);
    if (values.length != 1) {
      throw StateError('Unexpected $label response: $values');
    }
    return int.parse(values.single);
  }

  /// Sets the device region on the Blood owner thread and returns the probe
  /// status code: 0 applied and persisted, -1 refused (malformed or invalid
  /// region, or a non-durable handle), -4 checkpoint save failed and the
  /// in-memory region was rolled back.
  Future<int> setRegion(String region) async {
    if (_closed) throw StateError('Owner closed');
    final bytes = utf8.encode(region);
    if (bytes.isEmpty || bytes.length > 4096) {
      throw ArgumentError('Region size');
    }
    final buf = _malloc(bytes.length);
    if (buf == nullptr) throw StateError('Allocation failed');
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      final id = _setRegion(buf, bytes.length);
      if (id <= 0) throw EnqueueFailure(id);
      return await _statusCode(id, 'setRegion');
    } finally {
      _release(buf);
    }
  }

  /// Records or clears a provider opt-out on the Blood owner thread and
  /// returns the probe status code (0 applied, -1 non-durable, -4 rolled
  /// back after a failed checkpoint save).
  Future<int> setProviderDisabled(int providerId, bool disabled) async {
    if (_closed) throw StateError('Owner closed');
    final id = _setProviderDisabled(providerId, disabled);
    if (id <= 0) throw EnqueueFailure(id);
    return await _statusCode(id, 'setProviderDisabled');
  }

  /// Reads the durable device snapshot (region, opt-out, combined permission
  /// for [hostDeclared] and the fixture recording's saved flag) from the
  /// Blood owner thread.
  Future<Map<String, Object?>> deviceCheck(
    int providerId,
    bool hostDeclared,
  ) async {
    if (_closed) throw StateError('Owner closed');
    final id = _deviceCheck(providerId, hostDeclared);
    if (id <= 0) throw EnqueueFailure(id);
    final values = await _awaitResponse(id, 'deviceCheck');
    if (values.length != 1) {
      throw StateError('Unexpected deviceCheck response: $values');
    }
    final decoded = jsonDecode(values.single);
    if (decoded is! Map) {
      throw StateError('Unexpected deviceCheck payload: $values');
    }
    return decoded.cast<String, Object?>();
  }

  /// Saves or unsaves the fixture recording on the Blood owner thread and
  /// returns the probe status code (0 applied, -1 non-durable, -4 rolled
  /// back after a failed checkpoint save).
  Future<int> setSaved(bool saved) async {
    if (_closed) throw StateError('Owner closed');
    final id = _setSaved(saved);
    if (id <= 0) throw EnqueueFailure(id);
    return await _statusCode(id, 'setSaved');
  }

  void _receive(int id, int size, Pointer<Uint8> data) {
    final reply = _requests.remove(id);
    try {
      if (reply == null) return;
      if (size <= 0 || size > 65536 || data == nullptr) {
        throw StateError('Owner response failed ($size)');
      }
      final values = jsonDecode(utf8.decode(data.asTypedList(size))) as List;
      reply.complete(values.map(jsonEncode).toList());
    } catch (e, stack) {
      reply?.completeError(e, stack);
    } finally {
      if (data != nullptr) _release(data);
      _outstanding--;
      if (_joined && _outstanding == 0) _finish();
    }
  }

  void _finish() {
    _listener.close();
    _drained.complete();
  }

  Future<void> close() => _closing ??= _shutdown().timeout(_timeout);

  Future<void> _shutdown() async {
    _closed = true;
    final code = await _join(_stop);
    // NOT_RUNNING also guarantees no further native posts. A timeout may
    // retire a Dart request, but the eventual callback still owns its buffer.
    if (code != 0 && code != 7) throw StateError('Stop failed ($code)');
    _joined = true;
    if (_outstanding == 0) _finish();
    await _drained.future;
  }
}
