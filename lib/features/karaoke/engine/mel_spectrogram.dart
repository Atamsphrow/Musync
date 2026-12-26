/// PC : le son tel que Whisper l'écoute, en bandes de fréquences de plus en
/// plus larges, comme l'oreille.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/fft.dart';

class MelSpectrogram {
  MelSpectrogram(this.bands) : _filters = _filtersFor(bands);

  /// What Whisper listens to in one go: 30 seconds at 16 kHz.
  static const int rate = 16000;
  static const int window = 30 * rate;

  /// Columns, one per hundredth of a second.
  static const int columns = window ~/ _step;
  static const int _step = 160;

  static const int _size = 400;

  /// Rows.
  final int bands;
  final List<_Filter> _filters;
  final PowerSpectrum _spectrum = PowerSpectrum(_size);
  static final Float64List _hann = Float64List.fromList([
    for (var i = 0; i < _size; i++)
      0.5 - 0.5 * math.cos(2 * math.pi * i / _size),
  ]);

  /// The picture of [sound], which silence makes up to [window], written into
  /// [picture] row after row.
  void draw(Float32List sound, Float32List picture) {
    // The sound carries on past both ends as in a mirror.
    double at(int i) {
      final inside = i < 0
          ? -i
          : i >= window
          ? 2 * window - 2 - i
          : i;
      return inside < sound.length ? sound[inside] : 0;
    }

    final signal = Float64List(_size);
    final power = Float64List(_size ~/ 2 + 1);
    var loudest = double.negativeInfinity;
    for (var column = 0; column < columns; column++) {
      final from = column * _step - _size ~/ 2;
      for (var i = 0; i < _size; i++) {
        signal[i] = at(from + i) * _hann[i];
      }
      _spectrum.compute(signal, power);
      for (var band = 0; band < bands; band++) {
        final level =
            math.log(math.max(_filters[band].sumOf(power), 1e-10)) / math.ln10;
        picture[band * columns + column] = level;
        if (level > loudest) loudest = level;
      }
    }
    for (var i = 0; i < picture.length; i++) {
      picture[i] = (math.max(picture[i], loudest - 8) + 4) / 4;
    }
  }

  static List<_Filter> _filtersFor(int bands) {
    const highest = rate / 2;
    final top = _melOf(highest);
    final edges = [
      for (var i = 0; i < bands + 2; i++) _frequencyOf(top * i / (bands + 1)),
    ];
    return [
      for (var band = 0; band < bands; band++)
        _Filter(edges[band], edges[band + 1], edges[band + 2], rate / _size),
    ];
  }

  // Slaney's scale: straight up to 1000 Hz, then logarithmic.
  static const double _bend = 15;
  static const double _hertzPerMel = 200 / 3;
  static final double _growth = math.log(6.4) / 27;

  static double _melOf(double frequency) => frequency < _bend * _hertzPerMel
      ? frequency / _hertzPerMel
      : _bend + math.log(frequency / (_bend * _hertzPerMel)) / _growth;

  static double _frequencyOf(double mel) => mel < _bend
      ? mel * _hertzPerMel
      : _bend * _hertzPerMel * math.exp((mel - _bend) * _growth);
}

/// A triangle over the frequencies, its area always the same.
class _Filter {
  _Filter(double low, double middle, double high, double step)
    : _first = (low / step).ceil() {
    final height = 2 / (high - low);
    _weights = Float64List.fromList([
      for (var i = _first; i * step < high; i++)
        height *
            math.min(
              (i * step - low) / (middle - low),
              (high - i * step) / (high - middle),
            ),
    ]);
  }

  final int _first;
  late final Float64List _weights;

  double sumOf(Float64List power) {
    var sum = 0.0;
    for (var i = 0; i < _weights.length; i++) {
      sum += _weights[i] * power[_first + i];
    }
    return sum;
  }
}
