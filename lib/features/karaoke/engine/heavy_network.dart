/// PC : un réseau lourd, confié à la carte graphique quand elle va plus vite.
library;

import 'dart:math' as math;

import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';

/// A model that keeps the whole processor busy for seconds at a time.
class HeavyNetwork {
  HeavyNetwork(this._runtime, this._path, {GraphicsCard? card})
    : _session = _open(_runtime, _path, card);

  static OnnxSession _open(
    OnnxRuntime runtime,
    String path,
    GraphicsCard? card,
  ) => runtime.openModel(
    path,
    card: card,
    // Next to nothing is left to the processor then: it has not to wait at
    // full speed.
    threads: card == null ? 0 : 1,
    // Hardly slower than keeping its memory from one run to the next, for a
    // lot less of it.
    leanMemory: true,
  );

  final OnnxRuntime _runtime;
  final String _path;
  OnnxSession _session;

  /// Runs it, as [OnnxSession.run] does.
  List<OnnxTensor> run(Map<String, OnnxTensor> inputs, List<String> outputs) =>
      _session.run(inputs, outputs);

  /// Has [card] do what the processor does, on noise of these [shapes], and
  /// leaves the network to it if it is worth it.
  ///
  /// It lets go between two steps, some seconds long each.
  Future<CardTrial> tryCard(
    GraphicsCard card,
    Map<String, List<int>> shapes,
    List<String> outputs,
  ) async {
    final question = {
      for (final MapEntry(:key, :value) in shapes.entries) key: _noise(value),
    };
    var expected = const <OnnxTensor>[];
    var answer = const <OnnxTensor>[];
    OnnxSession? other;
    try {
      final watch = Stopwatch()..start();
      expected = _session.run(question, outputs);
      final processorTook = watch.elapsed;
      await _pause();
      final onCard = other = _open(_runtime, _path, card);
      await _pause();
      // The first time, the card also gets ready.
      _disposeAll(onCard.run(question, outputs));
      await _pause();
      watch.reset();
      answer = onCard.run(question, outputs);
      final trial = CardTrial(
        card: card.name,
        isRight: _isSame(answer, expected),
        took: watch.elapsed,
        processorTook: processorTook,
      );
      if (trial.isWorthIt) {
        other = _session;
        _session = onCard;
      }
      return trial;
    } on OnnxException catch (error) {
      return CardTrial.failed(card.name, error: error.message);
    } finally {
      other?.dispose();
      _disposeAll([...question.values, ...expected, ...answer]);
    }
  }

  static Future<void> _pause() => Future.delayed(Duration.zero);

  static bool _isSame(List<OnnxTensor> answer, List<OnnxTensor> expected) {
    for (final (i, tensor) in expected.indexed) {
      if (!isSameAnswer(answer[i].floats, tensor.floats)) return false;
    }
    return true;
  }

  OnnxTensor _noise(List<int> shape) {
    // The same every time: an outcome can be looked into.
    final random = math.Random(1);
    final tensor = _runtime.floats(shape);
    final values = tensor.floats;
    for (var i = 0; i < values.length; i++) {
      values[i] = 2 * random.nextDouble() - 1;
    }
    return tensor;
  }

  static void _disposeAll(List<OnnxTensor> tensors) {
    for (final tensor in tensors) {
      tensor.dispose();
    }
  }

  void dispose() => _session.dispose();
}
