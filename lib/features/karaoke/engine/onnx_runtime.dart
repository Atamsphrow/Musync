/// PC : ONNX Runtime (Microsoft, licence MIT), appelé par son interface C.
/// C'est lui qui fait tourner Demucs et Whisper, sans Python.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// What the engine answered instead of a result.
class OnnxException implements Exception {
  const OnnxException(this.message);

  final String message;

  @override
  String toString() => 'OnnxException: $message';
}

typedef _Handle = Pointer<Void>;
typedef _Out = Pointer<Pointer<Void>>;

/// The functions of `OrtApi` used here, by their place in the table that
/// `onnxruntime_c_api.h` declares. The table only ever grows at its end, so
/// these places hold for every later version.
class _Api {
  _Api(this._table);

  final Pointer<Pointer<Void>> _table;

  Pointer<NativeFunction<F>> _at<F extends Function>(int place) =>
      _table[place].cast();

  late final errorMessage = _at<Pointer<Utf8> Function(_Handle)>(
    2,
  ).asFunction<Pointer<Utf8> Function(_Handle)>();
  late final createEnv = _at<_Handle Function(Int32, Pointer<Utf8>, _Out)>(
    3,
  ).asFunction<_Handle Function(int, Pointer<Utf8>, _Out)>();
  late final disableTelemetry = _at<_Handle Function(_Handle)>(
    6,
  ).asFunction<_Handle Function(_Handle)>();
  late final createSession =
      _at<_Handle Function(_Handle, _Handle, _Handle, _Out)>(
        7,
      ).asFunction<_Handle Function(_Handle, _Handle, _Handle, _Out)>();
  late final run =
      _at<
            _Handle Function(
              _Handle,
              _Handle,
              Pointer<Pointer<Utf8>>,
              _Out,
              Size,
              Pointer<Pointer<Utf8>>,
              Size,
              _Out,
            )
          >(9)
          .asFunction<
            _Handle Function(
              _Handle,
              _Handle,
              Pointer<Pointer<Utf8>>,
              _Out,
              int,
              Pointer<Pointer<Utf8>>,
              int,
              _Out,
            )
          >();
  late final createSessionOptions = _at<_Handle Function(_Out)>(
    10,
  ).asFunction<_Handle Function(_Out)>();
  late final disableMemoryArena = _at<_Handle Function(_Handle)>(
    19,
  ).asFunction<_Handle Function(_Handle)>();
  late final setThreads = _at<_Handle Function(_Handle, Int32)>(
    24,
  ).asFunction<_Handle Function(_Handle, int)>();
  late final createTensor =
      _at<
            _Handle Function(
              _Handle,
              _Handle,
              Size,
              Pointer<Int64>,
              Size,
              Int32,
              _Out,
            )
          >(49)
          .asFunction<
            _Handle Function(
              _Handle,
              _Handle,
              int,
              Pointer<Int64>,
              int,
              int,
              _Out,
            )
          >();
  late final tensorData = _at<_Handle Function(_Handle, _Out)>(
    51,
  ).asFunction<_Handle Function(_Handle, _Out)>();
  late final rank = _at<_Handle Function(_Handle, Pointer<Size>)>(
    61,
  ).asFunction<_Handle Function(_Handle, Pointer<Size>)>();
  late final dimensions = _at<_Handle Function(_Handle, Pointer<Int64>, Size)>(
    62,
  ).asFunction<_Handle Function(_Handle, Pointer<Int64>, int)>();
  late final typeAndShape = _at<_Handle Function(_Handle, _Out)>(
    65,
  ).asFunction<_Handle Function(_Handle, _Out)>();
  late final cpuMemory = _at<_Handle Function(Int32, Int32, _Out)>(
    69,
  ).asFunction<_Handle Function(int, int, _Out)>();
  late final releaseEnv = _release(92);
  late final releaseStatus = _release(93);
  late final releaseMemoryInfo = _release(94);
  late final releaseSession = _release(95);
  late final releaseValue = _release(96);
  late final releaseTypeAndShape = _release(99);
  late final releaseSessionOptions = _release(100);
  late final addConfigEntry =
      _at<_Handle Function(_Handle, Pointer<Utf8>, Pointer<Utf8>)>(130)
          .asFunction<
            _Handle Function(_Handle, Pointer<Utf8>, Pointer<Utf8>)
          >();

  void Function(_Handle) _release(int place) => _at<Void Function(_Handle)>(
    place,
  ).asFunction<void Function(_Handle)>();
}

final class _ApiBase extends Struct {
  external Pointer<NativeFunction<Pointer<Pointer<Void>> Function(Uint32)>>
  getApi;
  external Pointer<NativeFunction<Pointer<Utf8> Function()>> version;
}

/// The engine, loaded from its library.
class OnnxRuntime {
  OnnxRuntime._(this._api, this._env, this._memory, this.version);

  /// Loads the library at [path]. A full path on Windows, which has an old
  /// one of its own under the same name.
  factory OnnxRuntime.open(String path) {
    final base = DynamicLibrary.open(path)
        .lookupFunction<
          Pointer<_ApiBase> Function(),
          Pointer<_ApiBase> Function()
        >('OrtGetApiBase')();
    final version = base.ref.version
        .asFunction<Pointer<Utf8> Function()>()()
        .toDartString();
    final table = base.ref.getApi
        .asFunction<Pointer<Pointer<Void>> Function(int)>()(_apiVersion);
    if (table == nullptr) {
      throw OnnxException('ONNX Runtime $version is too old');
    }
    final api = _Api(table);
    return using((arena) {
      final env = arena<_Handle>();
      _check(
        api,
        api.createEnv(
          _logErrors,
          'musync'.toNativeUtf8(allocator: arena),
          env,
        ),
      );
      // On by default in Microsoft's builds for Windows.
      _check(api, api.disableTelemetry(env.value));
      final memory = arena<_Handle>();
      _check(api, api.cpuMemory(_arenaAllocator, _defaultMemory, memory));
      return OnnxRuntime._(api, env.value, memory.value, version);
    });
  }

  /// The interface asked for: the one of ONNX Runtime 1.22.
  static const int _apiVersion = 22;

  static const int _logErrors = 3;
  static const int _arenaAllocator = 1;
  static const int _defaultMemory = 0;

  final _Api _api;
  final _Handle _env;
  final _Handle _memory;

  /// The library's own, « 1.32.0 ».
  final String version;

  static void _check(_Api api, _Handle status) {
    if (status == nullptr) return;
    final message = api.errorMessage(status).toDartString();
    api.releaseStatus(status);
    throw OnnxException(message);
  }

  /// Opens the model at [path]. [threads] 0 leaves it to the engine: one per
  /// physical core. With [leanMemory] it gives its memory back after a run,
  /// instead of keeping it for the next one.
  OnnxSession openModel(
    String path, {
    int threads = 0,
    Map<String, String> config = const {},
    bool leanMemory = false,
  }) => using((arena) {
    final options = arena<_Handle>();
    _check(_api, _api.createSessionOptions(options));
    try {
      if (threads > 0) _check(_api, _api.setThreads(options.value, threads));
      if (leanMemory) _check(_api, _api.disableMemoryArena(options.value));
      for (final MapEntry(:key, :value) in config.entries) {
        _check(
          _api,
          _api.addConfigEntry(
            options.value,
            key.toNativeUtf8(allocator: arena),
            value.toNativeUtf8(allocator: arena),
          ),
        );
      }
      final session = arena<_Handle>();
      final name = Platform.isWindows
          ? path.toNativeUtf16(allocator: arena).cast<Void>()
          : path.toNativeUtf8(allocator: arena).cast<Void>();
      _check(_api, _api.createSession(_env, name, options.value, session));
      return OnnxSession._(this, session.value);
    } finally {
      _api.releaseSessionOptions(options.value);
    }
  });

  /// A tensor of [shape] full of zeros, to fill through [OnnxTensor.floats].
  OnnxTensor floats(List<int> shape) {
    final count = _count(shape);
    return _tensor(calloc<Float>(count).cast(), count * 4, shape, _float32);
  }

  OnnxTensor integers(List<int> values, List<int> shape) {
    final data = malloc<Int64>(values.length);
    data.asTypedList(values.length).setAll(0, values);
    return _tensor(data.cast(), values.length * 8, shape, _int64);
  }

  OnnxTensor boolean(bool value) => _tensor(
    (malloc<Uint8>()..value = value ? 1 : 0).cast(),
    1,
    const [1],
    _bool,
  );

  static const int _float32 = 1;
  static const int _int64 = 7;
  static const int _bool = 9;

  OnnxTensor _tensor(_Handle data, int bytes, List<int> shape, int type) =>
      using((arena) {
        final dimensions = arena<Int64>(shape.isEmpty ? 1 : shape.length);
        for (final (i, dimension) in shape.indexed) {
          dimensions[i] = dimension;
        }
        final value = arena<_Handle>();
        try {
          _check(
            _api,
            _api.createTensor(
              _memory,
              data,
              bytes,
              dimensions,
              shape.length,
              type,
              value,
            ),
          );
        } on OnnxException {
          malloc.free(data);
          rethrow;
        }
        return OnnxTensor._(this, value.value, List.unmodifiable(shape), data);
      });

  void dispose() {
    _api.releaseMemoryInfo(_memory);
    _api.releaseEnv(_env);
  }
}

int _count(List<int> shape) => shape.fold(1, (total, size) => total * size);

/// Numbers in the engine's memory: they stay there until [dispose].
class OnnxTensor {
  OnnxTensor._(this._runtime, this._value, this.shape, this._ownData);

  /// What a model gave back: the engine owns its numbers.
  factory OnnxTensor._result(OnnxRuntime runtime, _Handle value) =>
      using((arena) {
        final api = runtime._api;
        final info = arena<_Handle>();
        OnnxRuntime._check(api, api.typeAndShape(value, info));
        try {
          final rank = arena<Size>();
          OnnxRuntime._check(api, api.rank(info.value, rank));
          final dimensions = arena<Int64>(rank.value == 0 ? 1 : rank.value);
          OnnxRuntime._check(
            api,
            api.dimensions(info.value, dimensions, rank.value),
          );
          return OnnxTensor._(runtime, value, [
            for (var i = 0; i < rank.value; i++) dimensions[i],
          ], null);
        } finally {
          api.releaseTypeAndShape(info.value);
        }
      });

  final OnnxRuntime _runtime;
  final _Handle _value;
  final List<int> shape;
  final _Handle? _ownData;

  /// The numbers themselves, not a copy. Not to be used after [dispose].
  late final Float32List floats = using((arena) {
    final data = arena<_Handle>();
    OnnxRuntime._check(_runtime._api, _runtime._api.tensorData(_value, data));
    return data.value.cast<Float>().asTypedList(_count(shape));
  });

  void dispose() {
    _runtime._api.releaseValue(_value);
    if (_ownData case final data?) malloc.free(data);
  }
}

/// A model, ready to run.
class OnnxSession {
  OnnxSession._(this._runtime, this._session);

  final OnnxRuntime _runtime;
  final _Handle _session;

  /// Runs the model: the tensors named [outputs], in that order, each to be
  /// disposed of by the caller. The [inputs] remain the caller's.
  List<OnnxTensor> run(Map<String, OnnxTensor> inputs, List<String> outputs) =>
      using((arena) {
        Pointer<Pointer<Utf8>> names(Iterable<String> names) {
          final list = arena<Pointer<Utf8>>(names.length);
          for (final (i, name) in names.indexed) {
            list[i] = name.toNativeUtf8(allocator: arena);
          }
          return list;
        }

        final given = arena<_Handle>(inputs.length);
        for (final (i, tensor) in inputs.values.indexed) {
          given[i] = tensor._value;
        }
        final results = arena<_Handle>(outputs.length);
        for (var i = 0; i < outputs.length; i++) {
          results[i] = nullptr;
        }
        final api = _runtime._api;
        OnnxRuntime._check(
          api,
          api.run(
            _session,
            nullptr,
            names(inputs.keys),
            given,
            inputs.length,
            names(outputs),
            outputs.length,
            results,
          ),
        );
        return [
          for (var i = 0; i < outputs.length; i++)
            OnnxTensor._result(_runtime, results[i]),
        ];
      });

  void dispose() => _runtime._api.releaseSession(_session);
}
