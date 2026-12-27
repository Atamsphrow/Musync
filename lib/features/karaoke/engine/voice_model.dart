/// PC : Demucs, qui sépare la voix du reste d'un morceau.
library;

import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/demucs_spectrogram.dart';
import 'package:musync/features/karaoke/engine/heavy_network.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';

/// Finds the voice in a few seconds of stereo sound.
abstract interface class VoiceModel {
  /// How many samples it takes at once, per channel.
  int get segment;

  /// Writes to [voice] the voice in [sound]. Both hold [segment] samples of
  /// the left channel, then as many of the right one.
  void findVoice(Float32List sound, Float32List voice);

  void dispose();
}

/// Demucs v4 « ft »: the network Meta trained for the voice alone, exported
/// to ONNX. It listens to the sound both as it is and as a spectrogram, and
/// answers both ways; the two answers are added up.
class DemucsVoiceModel implements VoiceModel {
  DemucsVoiceModel(OnnxRuntime runtime, String path, {GraphicsCard? card})
    : _network = HeavyNetwork(runtime, path, card: card),
      _sound = runtime.floats(const [1, 2, DemucsSpectrogram.segment]),
      _spectrum = runtime.floats(const [
        1,
        4,
        DemucsSpectrogram.bins,
        DemucsSpectrogram.frames,
      ]);

  /// Where the voice comes among « drums, bass, other, vocals ».
  static const int _voice = 3;

  static const List<String> _answers = ['spec', 'wav'];

  final HeavyNetwork _network;
  final OnnxTensor _sound;
  final OnnxTensor _spectrum;
  final DemucsSpectrogram _spectrogram = DemucsSpectrogram();

  @override
  int get segment => DemucsSpectrogram.segment;

  @override
  void findVoice(Float32List sound, Float32List voice) {
    _sound.floats.setAll(0, sound);
    _spectrogram.forward(sound, _spectrum.floats);
    final [spectrum, wave] = _network.run({
      'mix': _sound,
      'mag': _spectrum,
    }, _answers);
    try {
      _spectrogram.backward(_voiceOf(spectrum), voice);
      final direct = _voiceOf(wave);
      for (var i = 0; i < voice.length; i++) {
        voice[i] += direct[i];
      }
    } finally {
      spectrum.dispose();
      wave.dispose();
    }
  }

  /// As those of [HeavyNetwork].
  bool get isOnCard => _network.isOnCard;
  String? findCard(String module) => _network.findCard(module);
  CardTrial tryCard() =>
      _network.tryCard({'mix': _sound.shape, 'mag': _spectrum.shape}, _answers);

  static Float32List _voiceOf(OnnxTensor stems) {
    final size = stems.floats.length ~/ stems.shape[1];
    return Float32List.sublistView(
      stems.floats,
      _voice * size,
      (_voice + 1) * size,
    );
  }

  @override
  void dispose() {
    _sound.dispose();
    _spectrum.dispose();
    _network.dispose();
  }
}
