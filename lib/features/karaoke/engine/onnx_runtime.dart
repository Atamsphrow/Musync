/// PC : ONNX Runtime (Microsoft, licence MIT), appelé par son interface C.
/// C'est lui qui fait tourner Demucs et Whisper, sans Python.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:musync/features/karaoke/engine/onnx_api.dart';

/// What the engine answered instead of a result.
class OnnxException implements Exception {
  const OnnxException(this.message);

  final String message;

  @override
  String toString() => 'OnnxException: $message';
}

/// The engine, loaded from its library.
class OnnxRuntime {
  OnnxRuntime._(this._api, this._env, this._memory, this.version);

  /// Loads the library at [path]. A full path on Windows, which has an old
  /// one of its own under the same name.
  factory OnnxRuntime.open(String path) {
    final base = DynamicLibrary.open(path)
        .lookupFunction<
          Pointer<OnnxApiBase> Function(),
          Pointer<OnnxApiBase> Function()
        >('OrtGetApiBase')();
    final version = base.ref.version
        .asFunction<Pointer<Utf8> Function()>()()
        .toDartString();
    final table = base.ref.getApi
        .asFunction<Pointer<Pointer<Void>> Function(int)>()(_apiVersion);
    if (table == nullptr) {
      throw OnnxException('ONNX Runtime $version is too old');
    }
    final api = OnnxApi(table);
    return using((arena) {
      final env = arena<OnnxHandle>();
      _check(
        api,
        api.createEnv(_logErrors, 'musync'.toNativeUtf8(allocator: arena), env),
      );
      // On by default in Microsoft's builds for Windows.
      _check(api, api.disableTelemetry(env.value));
      final memory = arena<OnnxHandle>();
      _check(api, api.cpuMemory(_arenaAllocator, _defaultMemory, memory));
      return OnnxRuntime._(api, env.value, memory.value, version);
    });
  }

  /// The interface asked for: the one of ONNX Runtime 1.22.
  static const int _apiVersion = 22;

  static const int _logErrors = 3;
  static const int _arenaAllocator = 1;
  static const int _defaultMemory = 0;

  final OnnxApi _api;
  final OnnxHandle _env;
  final OnnxHandle _memory;

  /// The library's own, « 1.32.0 ».
  final String version;

  bool _isCardModuleIn = false;

  static void _check(OnnxApi api, OnnxHandle status) {
    if (status == nullptr) return;
    final message = api.errorMessage(status).toDartString();
    api.releaseStatus(status);
    throw OnnxException(message);
  }

  /// The graphics card that models can be run on, found by [module]: the
  /// path of the engine's library for them. Null if this computer has none.
  GraphicsCard? findCard(String module) => using((arena) {
    if (!_isCardModuleIn) {
      _check(
        _api,
        _api.registerModule(
          _env,
          'webgpu'.toNativeUtf8(allocator: arena),
          _pathIn(arena, module),
        ),
      );
      _isCardModuleIn = true;
    }
    final list = arena<OnnxOut>();
    final count = arena<Size>();
    _check(_api, _api.devices(_env, list, count));
    final cards = [
      for (var i = 0; i < count.value; i++)
        if (_api.moduleOf(list.value[i]).toDartString() == _cardModule)
          _cardAt(list.value[i], arena),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return cards.firstOrNull?.$2;
  });

  /// The card behind [device], after its rank among this computer's: Windows
  /// puts the most powerful first, as [openModel] does.
  (int, GraphicsCard) _cardAt(OnnxHandle device, Arena arena) {
    final hardware = _api.hardwareOf(device);
    final details = _api.detailsOf(hardware);
    String? detail(String name) {
      final value = _api.valueOf(details, name.toNativeUtf8(allocator: arena));
      return value == nullptr ? null : value.toDartString();
    }

    final rank = int.tryParse(detail('DxgiHighPerformanceIndex') ?? '') ?? 0;
    final names = [
      detail('Description') ?? '',
      _api.makerOf(hardware).toDartString(),
      'Carte graphique',
    ].map((name) => name.trim());
    return (
      rank,
      GraphicsCard._(
        device,
        names.firstWhere((name) => name.isNotEmpty),
        cardChoices(detail('DxgiVideoMemory')),
      ),
    );
  }

  static const String _cardModule = 'WebGpuExecutionProvider';

  /// Opens the model at [path], to run on [card] or else on the processor.
  /// [threads] 0 leaves it to the engine: one per physical core. With
  /// [leanMemory] it gives its memory back after a run, instead of keeping it
  /// for the next one.
  OnnxSession openModel(
    String path, {
    GraphicsCard? card,
    int threads = 0,
    Map<String, String> config = const {},
    bool leanMemory = false,
  }) => using((arena) {
    final options = arena<OnnxHandle>();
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
      if (card != null) _give(options.value, card, arena);
      final session = arena<OnnxHandle>();
      _check(
        _api,
        _api.createSession(_env, _pathIn(arena, path), options.value, session),
      );
      return OnnxSession._(this, session.value);
    } finally {
      _api.releaseSessionOptions(options.value);
    }
  });

  void _give(OnnxHandle options, GraphicsCard card, Arena arena) {
    final choices = card._choices;
    _check(
      _api,
      _api.addDevices(
        options,
        _env,
        arena<OnnxHandle>()..value = card._device,
        1,
        _textsIn(arena, choices.keys),
        _textsIn(arena, choices.values),
        choices.length,
      ),
    );
  }

  static OnnxHandle _pathIn(Arena arena, String path) => Platform.isWindows
      ? path.toNativeUtf16(allocator: arena).cast()
      : path.toNativeUtf8(allocator: arena).cast();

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

  OnnxTensor _tensor(OnnxHandle data, int bytes, List<int> shape, int type) =>
      using((arena) {
        final dimensions = arena<Int64>(shape.isEmpty ? 1 : shape.length);
        for (final (i, dimension) in shape.indexed) {
          dimensions[i] = dimension;
        }
        final value = arena<OnnxHandle>();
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

OnnxTexts _textsIn(Arena arena, Iterable<String> texts) {
  final list = arena<Pointer<Utf8>>(texts.length);
  for (final (i, text) in texts.indexed) {
    list[i] = text.toNativeUtf8(allocator: arena);
  }
  return list;
}

/// What is asked of the engine's library for a card with this much [memory]
/// of its own, as Windows says it: « 1988 MB ».
Map<String, String> cardChoices(String? memory) {
  final megabytes = int.tryParse(memory?.split(' ').first ?? '');
  return {
    'powerPreference': 'high-performance',
    if (megabytes != null && megabytes < _comfortable) ...{
      // The voice model takes 2.8 GB there, for want of having its memory back
      // before several steps; 2.1 GB when each has it back at once,
      'maxNumPendingDispatches': '1',
      // and 1.95 when nothing is copied to be laid out otherwise.
      'preferredLayout': 'NCHW',
    },
  };
}

/// Megabytes. A card of 4 GB says a little less.
const int _comfortable = 3500;

/// A graphics card that can run models.
class GraphicsCard {
  const GraphicsCard._(this._device, this.name, this._choices);

  final OnnxHandle _device;
  final Map<String, String> _choices;

  /// « NVIDIA GeForce RTX 3060 »; less when the system does not say as much,
  /// but never nothing.
  final String name;
}

/// Numbers in the engine's memory: they stay there until [dispose].
class OnnxTensor {
  OnnxTensor._(this._runtime, this._value, this.shape, this._ownData);

  /// What a model gave back: the engine owns its numbers.
  factory OnnxTensor._result(OnnxRuntime runtime, OnnxHandle value) =>
      using((arena) {
        final api = runtime._api;
        final info = arena<OnnxHandle>();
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
  final OnnxHandle _value;
  final List<int> shape;
  final OnnxHandle? _ownData;

  /// The numbers themselves, not a copy. Not to be used after [dispose].
  late final Float32List floats = using((arena) {
    final data = arena<OnnxHandle>();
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
  final OnnxHandle _session;

  /// Runs the model: the tensors named [outputs], in that order, each to be
  /// disposed of by the caller. The [inputs] remain the caller's.
  List<OnnxTensor> run(Map<String, OnnxTensor> inputs, List<String> outputs) =>
      using((arena) {
        final given = arena<OnnxHandle>(inputs.length);
        for (final (i, tensor) in inputs.values.indexed) {
          given[i] = tensor._value;
        }
        final results = arena<OnnxHandle>(outputs.length);
        for (var i = 0; i < outputs.length; i++) {
          results[i] = nullptr;
        }
        final api = _runtime._api;
        OnnxRuntime._check(
          api,
          api.run(
            _session,
            nullptr,
            _textsIn(arena, inputs.keys),
            given,
            inputs.length,
            _textsIn(arena, outputs),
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
