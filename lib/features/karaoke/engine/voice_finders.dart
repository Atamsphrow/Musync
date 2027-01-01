/// PC : Demucs, prêt à chercher la voix : dans un isolat pour le processeur,
/// et dans un autre pour la carte graphique.
library;

import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/apart.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/removal_lanes.dart';
import 'package:musync/features/karaoke/engine/voice_model.dart';
import 'package:musync/features/karaoke/engine/worker_jobs.dart';

Future<Apart<VoiceModel>> openOnProcessor(RemoveVoiceJob job) {
  final (library, path) = (job.onnxRuntime, job.model);
  return Apart.open(() => DemucsVoiceModel(OnnxRuntime.open(library), path));
}

/// Once in a process: what ONNX Runtime needs for a card is only taken once.
Future<Apart<CardVoiceModel>> openOnCard(RemoveVoiceJob job) {
  final (library, path) = (job.onnxRuntime, job.model);
  return Apart.open(() => CardVoiceModel(OnnxRuntime.open(library), path));
}

VoiceFinder finderIn(Apart<VoiceModel> model) =>
    (sound) => model.use(_findingVoiceIn(sound));

/// The name of the card that [model] is to run on, if there is one, found by
/// ONNX Runtime's [module] for them.
Future<String?> findCardOf(Apart<CardVoiceModel> model, String module) =>
    model.use(_findingCard(module));

// What is done apart takes nothing else along.

Float32List Function(VoiceModel) _findingVoiceIn(Float32List sound) => (model) {
  final voice = Float32List(sound.length);
  model.findVoice(sound, voice);
  return voice;
};

String? Function(CardVoiceModel) _findingCard(String module) =>
    (model) => model.findCard(module);

/// Demucs on the graphics card, which has to be found first.
class CardVoiceModel implements VoiceModel {
  CardVoiceModel(this._runtime, this._path);

  final OnnxRuntime _runtime;
  final String _path;
  GraphicsCard? _card;

  late final DemucsVoiceModel _model = DemucsVoiceModel(
    _runtime,
    _path,
    card: _card!,
  );

  String? findCard(String module) => (_card = _runtime.findCard(module))?.name;

  @override
  int get segment => _model.segment;

  @override
  void findVoice(Float32List sound, Float32List voice) =>
      _model.findVoice(sound, voice);

  @override
  void dispose() => _model.dispose();
}
