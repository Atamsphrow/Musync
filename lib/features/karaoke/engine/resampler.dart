/// PC : passe la voix de 44,1 à 16 kHz, ce que Whisper écoute.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Changes the rate of a sound by a ratio [up] / [down], cutting what the new
/// rate cannot hold (a windowed sinc, one filter per position between two
/// samples).
class Resampler {
  Resampler({required this.up, required this.down})
    : _reach = (_lobes * math.max(1, down / up)).ceil() {
    // 0.94: room for the filter to fall before the highest frequency.
    final cut = 0.94 * math.min(1, up / down);
    _filters = [
      for (var phase = 0; phase < up; phase++)
        Float64List.fromList([
          for (var i = 1 - _reach; i <= _reach; i++)
            _weight(i - phase / up, cut),
        ]),
    ];
  }

  static const int _lobes = 16;

  final int up;
  final int down;

  /// How far on each side a new sample draws from the old ones.
  final int _reach;
  late final List<Float64List> _filters;

  double _weight(double distance, double cut) {
    if (distance.abs() >= _reach) return 0;
    final x = math.pi * distance;
    final sinc = distance == 0 ? cut : math.sin(cut * x) / x;
    return sinc * (0.5 + 0.5 * math.cos(x / _reach));
  }

  /// How many samples come out of [length].
  int lengthOf(int length) => (length * up / down).ceil();

  /// Samples [from] to [to] of the result. [read] gives any part of the
  /// original: silence outside of it.
  Float32List convert(
    int from,
    int to,
    Float32List Function(int from, int count) read,
  ) {
    final first = from * down ~/ up + 1 - _reach;
    final last = (to - 1) * down ~/ up + _reach;
    final source = read(first, last - first + 1);
    final result = Float32List(to - from);
    for (var i = from; i < to; i++) {
      final place = i * down;
      final filter = _filters[place % up];
      final start = place ~/ up + 1 - _reach - first;
      var sum = 0.0;
      for (var j = 0; j < filter.length; j++) {
        sum += source[start + j] * filter[j];
      }
      result[i - from] = sum;
    }
    return result;
  }
}
