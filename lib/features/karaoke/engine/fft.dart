/// PC : la transformée de Fourier dont Demucs et Whisper ont besoin.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// The transform of a power of two of complex numbers, in place.
class Fft {
  Fft(this.size)
    : assert(size > 1 && size & (size - 1) == 0, 'a power of two'),
      _cos = Float64List(size ~/ 2),
      _sin = Float64List(size ~/ 2),
      _reversed = Uint32List(size) {
    for (var i = 0; i < size ~/ 2; i++) {
      _cos[i] = math.cos(2 * math.pi * i / size);
      _sin[i] = math.sin(2 * math.pi * i / size);
    }
    final bits = size.bitLength - 1;
    for (var i = 0; i < size; i++) {
      _reversed[i] = (_reversed[i >> 1] >> 1) | ((i & 1) << (bits - 1));
    }
  }

  final int size;
  final Float64List _cos;
  final Float64List _sin;
  final Uint32List _reversed;

  /// Forward, unscaled. Giving the two parts in the other order runs it
  /// backwards, [size] times too large.
  void transform(Float64List real, Float64List imaginary) {
    for (var i = 0; i < size; i++) {
      final j = _reversed[i];
      if (j <= i) continue;
      final r = real[i];
      final m = imaginary[i];
      real[i] = real[j];
      imaginary[i] = imaginary[j];
      real[j] = r;
      imaginary[j] = m;
    }
    for (var half = 1; half < size; half *= 2) {
      final step = size ~/ (2 * half);
      for (var start = 0; start < size; start += 2 * half) {
        for (var i = 0, turn = 0; i < half; i++, turn += step) {
          final a = start + i;
          final b = a + half;
          final c = _cos[turn];
          final s = _sin[turn];
          final r = real[b] * c + imaginary[b] * s;
          final m = imaginary[b] * c - real[b] * s;
          real[b] = real[a] - r;
          imaginary[b] = imaginary[a] - m;
          real[a] += r;
          imaginary[a] += m;
        }
      }
    }
  }
}

/// The energy of each frequency of a real signal whose length is not a power
/// of two (Bluestein: the transform turned into a convolution, which is done
/// with a longer one that is).
class PowerSpectrum {
  PowerSpectrum(this.size)
    : _fft = Fft(_powerOfTwoFrom(2 * size - 1)),
      _cos = Float64List(size),
      _sin = Float64List(size) {
    final n = _fft.size;
    _chirpReal = Float64List(n);
    _chirpImaginary = Float64List(n);
    for (var i = 0; i < size; i++) {
      // i² modulo 2·size, or the angle loses its precision.
      final angle = math.pi * (i * i % (2 * size)) / size;
      _cos[i] = math.cos(angle);
      _sin[i] = math.sin(angle);
      for (final j in {i, (n - i) % n}) {
        _chirpReal[j] = _cos[i];
        _chirpImaginary[j] = _sin[i];
      }
    }
    _fft.transform(_chirpReal, _chirpImaginary);
    _real = Float64List(n);
    _imaginary = Float64List(n);
  }

  /// How many numbers go in; `size ~/ 2 + 1` come out.
  final int size;
  final Fft _fft;
  final Float64List _cos;
  final Float64List _sin;
  late final Float64List _chirpReal;
  late final Float64List _chirpImaginary;
  late final Float64List _real;
  late final Float64List _imaginary;

  static int _powerOfTwoFrom(int least) {
    var size = 1;
    while (size < least) {
      size *= 2;
    }
    return size;
  }

  void compute(Float64List signal, Float64List power) {
    final n = _fft.size;
    for (var i = 0; i < size; i++) {
      _real[i] = signal[i] * _cos[i];
      _imaginary[i] = -signal[i] * _sin[i];
    }
    _real.fillRange(size, n, 0);
    _imaginary.fillRange(size, n, 0);
    _fft.transform(_real, _imaginary);
    for (var i = 0; i < n; i++) {
      final r = _real[i] * _chirpReal[i] - _imaginary[i] * _chirpImaginary[i];
      _imaginary[i] =
          _real[i] * _chirpImaginary[i] + _imaginary[i] * _chirpReal[i];
      _real[i] = r;
    }
    _fft.transform(_imaginary, _real);
    // The last turn of each number does not change its energy.
    for (var i = 0; i <= size ~/ 2; i++) {
      final r = _real[i] / n;
      final m = _imaginary[i] / n;
      power[i] = r * r + m * m;
    }
  }
}
