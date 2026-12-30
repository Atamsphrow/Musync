/// PC : enlève la voix d'un morceau entier, segment après segment.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';

/// Writes over [target], a copy of [source], what is left of it without the
/// voice that a `VoiceModel` finds. Segments can be done in any order: the
/// outcome is the same.
class VoiceRemover {
  /// [segment]: how many samples the network takes at once.
  VoiceRemover({
    required int segment,
    required this._source,
    required this._target,
  }) : plan = SeparationPlan(length: _source.length, segment: segment) {
    _measure();
  }

  static const int _blockSize = 1 << 16;

  final PcmFile _source;
  final PcmFile _target;
  final SeparationPlan plan;

  /// The voice where two segments overlap, as found by the first one done:
  /// waiting for the other one. By the index of the later segment.
  final Map<int, Float32List> _shared = {};

  /// The level Demucs expects: the whole track's, both channels together.
  late final double _mean;
  late final double _deviation;

  void _measure() {
    var (sum, squares) = (0.0, 0.0);
    for (var at = 0; at < _source.length; at += _blockSize) {
      final count = math.min(_blockSize, _source.length - at);
      final block = _source.read(at, count);
      for (var i = 0; i < count; i++) {
        final value = (block[2 * i] + block[2 * i + 1]) / 2;
        sum += value;
        squares += value * value;
      }
    }
    final count = math.max(1, _source.length);
    _mean = sum / count;
    _deviation = math.sqrt(math.max(0, squares / count - _mean * _mean));
  }

  /// How loud the whole track is, on average, next to the loudest it could be.
  double get level => _deviation / 0x8000;

  /// The end of a track is shorter than a segment: it goes in the middle of
  /// one, with the real sound around it, as in Demucs.
  int _roomBefore(int index) =>
      (plan.segment - (plan.endOf(index) - plan.startOf(index))) ~/ 2;

  Int16List _originalOf(int index) =>
      _source.read(plan.startOf(index) - _roomBefore(index), plan.segment);

  /// What to look for the voice in, for the segment [index] of [plan]: the
  /// left channel, then the right one.
  Float32List soundOf(int index) {
    final segment = plan.segment;
    final sound = Float32List(2 * segment);
    if (_deviation == 0) return sound;
    final original = _originalOf(index);
    for (var i = 0; i < segment; i++) {
      sound[i] = (original[2 * i] - _mean) / _deviation;
      sound[segment + i] = (original[2 * i + 1] - _mean) / _deviation;
    }
    return sound;
  }

  /// Takes out of the segment [index] the voice that was [found] in what
  /// [soundOf] gave.
  void remove(int index, Float32List found) {
    final segment = plan.segment;
    final start = plan.startOf(index);
    final length = plan.endOf(index) - start;
    final before = _roomBefore(index);
    final voice = Float32List(2 * length);
    for (var i = 0; i < length; i++) {
      voice[2 * i] = found[before + i] * _deviation;
      voice[2 * i + 1] = found[segment + before + i] * _deviation;
    }
    if (index > 0) _blend(index, voice, 0, isLater: true);
    if (index + 1 < plan.count) {
      final next = plan.startOf(index + 1) - start;
      _blend(index + 1, voice, next, isLater: false);
    }
    final original = _originalOf(index);
    final rest = Int16List(2 * length);
    for (var i = 0; i < rest.length; i++) {
      rest[i] = (original[2 * before + i] - voice[i]).round().clamp(
        -0x8000,
        0x7FFF,
      );
    }
    _target.write(start, rest);
    plan.markDone(index);
  }

  /// Passes from the segment before [later] to [later] over what they share,
  /// which starts at [at] in [voice]. When the other one is still to be done,
  /// keeps this one's share for it, and passes to the song as it is.
  void _blend(int later, Float32List voice, int at, {required bool isLater}) {
    final mine = Float32List.sublistView(
      voice,
      2 * at,
      2 * (at + plan.overlap),
    );
    final other = _shared.remove(later);
    if (other == null) {
      _shared[later] = Float32List.fromList(mine);
      _easeIn(mine, isLater: isLater);
      return;
    }
    for (var i = 0; i < mine.length; i++) {
      final passed = (i ~/ 2 + 1) / (plan.overlap + 1);
      final weight = isLater ? passed : 1 - passed;
      mine[i] = weight * mine[i] + (1 - weight) * other[i];
    }
  }

  /// Leaves the voice in at the outer edge of [mine], little by little: it may
  /// be listened to before the segment on the other side is done. A quarter of
  /// a second.
  void _easeIn(Float32List mine, {required bool isLater}) {
    final length = plan.overlap ~/ 8;
    for (var i = 0; i < length; i++) {
      final at = 2 * (isLater ? i : plan.overlap - 1 - i);
      mine[at] *= i / length;
      mine[at + 1] *= i / length;
    }
  }
}
