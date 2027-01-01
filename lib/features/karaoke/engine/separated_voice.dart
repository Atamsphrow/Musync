/// PC : la voix seule, gardée pour Whisper à mesure qu'elle est séparée.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/mel_spectrogram.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/resampler.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';
import 'package:musync/features/karaoke/engine/singing.dart';

/// What the song has and the [_rest] of it, without the voice, has not: in
/// mono, at the rate Whisper listens at.
class SeparatedVoice {
  factory SeparatedVoice({
    required PcmFile song,
    required PcmFile rest,
    required File file,
  }) {
    final common = song.rate.gcd(MelSpectrogram.rate);
    final resampler = Resampler(
      up: MelSpectrogram.rate ~/ common,
      down: song.rate ~/ common,
    );
    final sound = PcmFile.create(
      file,
      channels: 1,
      rate: MelSpectrogram.rate,
      length: resampler.lengthOf(song.length),
    );
    return SeparatedVoice._(song, rest, resampler, sound);
  }

  SeparatedVoice._(this._song, this._rest, this._resampler, this.sound);

  final PcmFile _song;
  final PcmFile _rest;
  final Resampler _resampler;

  /// Silent where the voice is still to come.
  final PcmFile sound;

  /// How many samples of the song a frame of [Singing] lasts.
  int get _frame => _song.rate ~/ Singing.framesPerSecond;

  /// Writes what is certain of the voice now that the segment [index] of
  /// [plan] is done, and was not before: from one sample of [sound] to
  /// another, in whole frames, but for the end of the song.
  (int, int) add(SeparationPlan plan, int index) {
    final (from, to) = plan.settledBy(index, margin: _resampler.reach + _frame);
    int sampleAt(int place) => place == _song.length
        ? sound.length
        : (place / _frame).ceil() * Singing.frame;
    final (first, end) = (sampleAt(from), sampleAt(to));
    for (var at = first; at < end; at += _blockSize) {
      final part = _resampler.convert(
        at,
        math.min(at + _blockSize, end),
        _read,
      );
      sound.write(
        at,
        Int16List.fromList([
          for (final value in part) value.round().clamp(-0x8000, 0x7FFF),
        ]),
      );
    }
    return (first, end);
  }

  static const int _blockSize = MelSpectrogram.rate;

  Float32List _read(int from, int count) {
    final all = _song.read(from, count);
    final rest = _rest.read(from, count);
    return Float32List.fromList([
      for (var i = 0; i < count; i++)
        (all[2 * i] - rest[2 * i] + all[2 * i + 1] - rest[2 * i + 1]) / 2,
    ]);
  }
}
