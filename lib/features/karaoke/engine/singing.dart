/// PC : où l'on chante, dans la voix séparée du morceau.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/mel_spectrogram.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';

/// A passage to listen to in one go, in samples.
class SungPart {
  const SungPart(this.from, this.to);

  final int from;
  final int to;

  double get start => from / MelSpectrogram.rate;
  double get end => to / MelSpectrogram.rate;
  double get seconds => end - start;
}

/// The passages of a song where somebody sings.
class Singing {
  Singing._(this.loudness, this._threshold, this.parts);

  factory Singing.findIn(PcmFile voice) {
    final loudness = _loudnessOf(voice);
    final threshold = _thresholdOf(loudness);
    return Singing._(loudness, threshold, [
      for (final (from, to) in _passages(loudness, threshold))
        SungPart(
          math.max(0, from - _margin) * _frame,
          math.min(loudness.length, to + _margin) * _frame,
        ),
    ]);
  }

  static const int _frame = MelSpectrogram.rate ~/ framesPerSecond;

  // All of these are in frames.
  static const int framesPerSecond = 50;
  static const int _margin = 20;
  static const int _shortestPause = 20;
  static const int _shortestPassage = 8;
  static const int _longestPassage = 28 * framesPerSecond;
  static const int _longestGap = 4 * framesPerSecond;

  /// Quieter than this next to the loudest moments, nobody sings.
  static const double _quietShare = 0.05;
  static const double _silence = 2e-4;

  /// How loud the voice is, [framesPerSecond] times per second.
  final Float64List loudness;

  /// How loud it is at least when somebody sings.
  final double _threshold;
  final List<SungPart> parts;

  /// How long somebody really sings in [part], in seconds.
  double timeSungIn(SungPart part) {
    var frames = 0;
    for (var i = part.from ~/ _frame; i < part.to ~/ _frame; i++) {
      if (loudness[i] > _threshold) frames++;
    }
    return math.max(_shortestPassage, frames) / framesPerSecond;
  }

  static Float64List _loudnessOf(PcmFile voice) {
    const loudest = 32768;
    final raw = Float64List(voice.length ~/ _frame);
    const block = 500;
    for (var first = 0; first < raw.length; first += block) {
      final count = math.min(block, raw.length - first);
      final sound = voice.read(first * _frame, count * _frame);
      for (var frame = 0; frame < count; frame++) {
        var sum = 0.0;
        for (var i = frame * _frame; i < (frame + 1) * _frame; i++) {
          sum += sound[i] * sound[i];
        }
        raw[first + frame] = math.sqrt(sum / _frame) / loudest;
      }
    }
    double at(int i) => raw[i.clamp(0, raw.length - 1)];
    return Float64List.fromList([
      for (var i = 0; i < raw.length; i++)
        (at(i - 2) + at(i - 1) + at(i) + at(i + 1) + at(i + 2)) / 5,
    ]);
  }

  static double _thresholdOf(Float64List loudness) {
    if (loudness.isEmpty) return _silence;
    final sorted = Float64List.fromList(loudness)..sort();
    final loud = sorted[(0.95 * (sorted.length - 1)).round()];
    return math.max(_quietShare * loud, _silence);
  }

  static List<(int, int)> _passages(Float64List loudness, double threshold) {
    final sung = <(int, int)>[];
    for (var i = 0; i < loudness.length; i++) {
      if (loudness[i] <= threshold) continue;
      final from = i;
      while (i < loudness.length && loudness[i] > threshold) {
        i++;
      }
      // A breath does not end a passage.
      if (sung.isNotEmpty && from - sung.last.$2 < _shortestPause) {
        sung.last = (sung.last.$1, i);
      } else {
        sung.add((from, i));
      }
    }
    final passages = <(int, int)>[];
    for (final (from, to) in sung) {
      if (to - from < _shortestPassage) continue;
      final last = passages.lastOrNull;
      if (last != null &&
          to - last.$1 <= _longestPassage &&
          from - last.$2 < _longestGap) {
        passages.last = (last.$1, to);
      } else {
        passages.add((from, to));
      }
      while (passages.last.$2 - passages.last.$1 > _longestPassage) {
        final (start, end) = passages.last;
        final cut = _quietest(
          loudness,
          start + _longestPassage * 3 ~/ 5,
          start + _longestPassage,
        );
        passages
          ..last = (start, cut)
          ..add((cut, end));
      }
    }
    return passages;
  }

  static int _quietest(Float64List loudness, int from, int to) {
    var best = from;
    for (var i = from; i < to; i++) {
      if (loudness[i] < loudness[best]) best = i;
    }
    return best;
  }
}
