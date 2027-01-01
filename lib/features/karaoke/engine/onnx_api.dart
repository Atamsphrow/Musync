/// PC : les fonctions d'ONNX Runtime que Musync appelle, par son interface C.
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// Something of the engine's, known by its address only.
typedef OnnxHandle = Pointer<Void>;

/// Where the engine writes the address of what it makes.
typedef OnnxOut = Pointer<OnnxHandle>;

/// Texts, one after the other.
typedef OnnxTexts = Pointer<Pointer<Utf8>>;

/// The functions of `OrtApi` used here, by their place in the table that
/// `onnxruntime_c_api.h` declares. The table only ever grows at its end, so
/// these places hold for every later version.
class OnnxApi {
  OnnxApi(this._table);

  final Pointer<Pointer<Void>> _table;

  Pointer<NativeFunction<F>> _at<F extends Function>(int place) =>
      _table[place].cast();

  late final errorMessage = _at<Pointer<Utf8> Function(OnnxHandle)>(
    2,
  ).asFunction<Pointer<Utf8> Function(OnnxHandle)>();
  late final createEnv =
      _at<OnnxHandle Function(Int32, Pointer<Utf8>, OnnxOut)>(
        3,
      ).asFunction<OnnxHandle Function(int, Pointer<Utf8>, OnnxOut)>();
  late final disableTelemetry = _at<OnnxHandle Function(OnnxHandle)>(
    6,
  ).asFunction<OnnxHandle Function(OnnxHandle)>();
  late final createSession =
      _at<OnnxHandle Function(OnnxHandle, OnnxHandle, OnnxHandle, OnnxOut)>(7)
          .asFunction<
            OnnxHandle Function(OnnxHandle, OnnxHandle, OnnxHandle, OnnxOut)
          >();
  late final run =
      _at<
            OnnxHandle Function(
              OnnxHandle,
              OnnxHandle,
              OnnxTexts,
              OnnxOut,
              Size,
              OnnxTexts,
              Size,
              OnnxOut,
            )
          >(9)
          .asFunction<
            OnnxHandle Function(
              OnnxHandle,
              OnnxHandle,
              OnnxTexts,
              OnnxOut,
              int,
              OnnxTexts,
              int,
              OnnxOut,
            )
          >();
  late final createSessionOptions = _at<OnnxHandle Function(OnnxOut)>(
    10,
  ).asFunction<OnnxHandle Function(OnnxOut)>();
  late final disableMemoryArena = _at<OnnxHandle Function(OnnxHandle)>(
    19,
  ).asFunction<OnnxHandle Function(OnnxHandle)>();
  late final setThreads = _at<OnnxHandle Function(OnnxHandle, Int32)>(
    24,
  ).asFunction<OnnxHandle Function(OnnxHandle, int)>();
  late final createTensor =
      _at<
            OnnxHandle Function(
              OnnxHandle,
              OnnxHandle,
              Size,
              Pointer<Int64>,
              Size,
              Int32,
              OnnxOut,
            )
          >(49)
          .asFunction<
            OnnxHandle Function(
              OnnxHandle,
              OnnxHandle,
              int,
              Pointer<Int64>,
              int,
              int,
              OnnxOut,
            )
          >();
  late final tensorData = _at<OnnxHandle Function(OnnxHandle, OnnxOut)>(
    51,
  ).asFunction<OnnxHandle Function(OnnxHandle, OnnxOut)>();
  late final rank = _at<OnnxHandle Function(OnnxHandle, Pointer<Size>)>(
    61,
  ).asFunction<OnnxHandle Function(OnnxHandle, Pointer<Size>)>();
  late final dimensions =
      _at<OnnxHandle Function(OnnxHandle, Pointer<Int64>, Size)>(
        62,
      ).asFunction<OnnxHandle Function(OnnxHandle, Pointer<Int64>, int)>();
  late final typeAndShape = _at<OnnxHandle Function(OnnxHandle, OnnxOut)>(
    65,
  ).asFunction<OnnxHandle Function(OnnxHandle, OnnxOut)>();
  late final cpuMemory = _at<OnnxHandle Function(Int32, Int32, OnnxOut)>(
    69,
  ).asFunction<OnnxHandle Function(int, int, OnnxOut)>();
  late final releaseEnv = _release(92);
  late final releaseStatus = _release(93);
  late final releaseMemoryInfo = _release(94);
  late final releaseSession = _release(95);
  late final releaseValue = _release(96);
  late final releaseTypeAndShape = _release(99);
  late final releaseSessionOptions = _release(100);
  late final addConfigEntry =
      _at<OnnxHandle Function(OnnxHandle, Pointer<Utf8>, Pointer<Utf8>)>(130)
          .asFunction<
            OnnxHandle Function(OnnxHandle, Pointer<Utf8>, Pointer<Utf8>)
          >();

  // Those for graphics cards, since version 1.22.

  late final valueOf = _at<Pointer<Utf8> Function(OnnxHandle, Pointer<Utf8>)>(
    297,
  ).asFunction<Pointer<Utf8> Function(OnnxHandle, Pointer<Utf8>)>();
  late final registerModule =
      _at<OnnxHandle Function(OnnxHandle, Pointer<Utf8>, OnnxHandle)>(301)
          .asFunction<
            OnnxHandle Function(OnnxHandle, Pointer<Utf8>, OnnxHandle)
          >();
  late final devices =
      _at<OnnxHandle Function(OnnxHandle, Pointer<OnnxOut>, Pointer<Size>)>(303)
          .asFunction<
            OnnxHandle Function(OnnxHandle, Pointer<OnnxOut>, Pointer<Size>)
          >();
  late final addDevices =
      _at<
            OnnxHandle Function(
              OnnxHandle,
              OnnxHandle,
              OnnxOut,
              Size,
              OnnxTexts,
              OnnxTexts,
              Size,
            )
          >(304)
          .asFunction<
            OnnxHandle Function(
              OnnxHandle,
              OnnxHandle,
              OnnxOut,
              int,
              OnnxTexts,
              OnnxTexts,
              int,
            )
          >();
  late final makerOf = _at<Pointer<Utf8> Function(OnnxHandle)>(
    309,
  ).asFunction<Pointer<Utf8> Function(OnnxHandle)>();
  late final detailsOf = _at<OnnxHandle Function(OnnxHandle)>(
    311,
  ).asFunction<OnnxHandle Function(OnnxHandle)>();
  late final moduleOf = _at<Pointer<Utf8> Function(OnnxHandle)>(
    312,
  ).asFunction<Pointer<Utf8> Function(OnnxHandle)>();
  late final hardwareOf = _at<OnnxHandle Function(OnnxHandle)>(
    316,
  ).asFunction<OnnxHandle Function(OnnxHandle)>();

  void Function(OnnxHandle) _release(int place) =>
      _at<Void Function(OnnxHandle)>(
        place,
      ).asFunction<void Function(OnnxHandle)>();
}

final class OnnxApiBase extends Struct {
  external Pointer<NativeFunction<Pointer<Pointer<Void>> Function(Uint32)>>
  getApi;
  external Pointer<NativeFunction<Pointer<Utf8> Function()>> version;
}
