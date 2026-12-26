/// PC : le spectrogramme que Demucs écoute, et le chemin inverse.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/fft.dart';

/// The spectrogram of a stereo segment, exactly as Demucs computes it
/// (`spec.py`, `HTDemucs._spec` and `_ispec`): the exported network holds
/// neither it nor its inverse.
///
/// Its numbers come as the network takes them: the real then the imaginary
/// part of the left channel, then of the right one, each [bins] × [frames].
class DemucsSpectrogram {
  /// 7.8 seconds at 44.1 kHz: what the network was trained on.
  static const int segment = 343980;
  static const int bins = _window ~/ 2;
  static const int frames = (segment + _hop - 1) ~/ _hop;

  static const int _window = 4096;
  static const int _hop = 1024;

  /// The sound is mirrored at both ends: to whole frames with a hop and a
  /// half more on each side, then by half a window, so that the first frame
  /// is centred on the first sample.
  static const int _pad = _hop ~/ 2 * 3;
  static const int _padded = frames * _hop + 2 * _pad;
  static const int _half = _window ~/ 2;
  static const int _extendedLength = _padded + _window;

  /// Frames that padding adds on each side, which Demucs leaves out.
  static const int _margin = 2;

  static final double _scale = 1 / math.sqrt(_window);

  final Fft _fft = Fft(_window);
  final Float64List _hann = Float64List.fromList([
    for (var i = 0; i < _window; i++)
      0.5 - 0.5 * math.cos(2 * math.pi * i / _window),
  ]);

  /// How much of the signal the windows laid over each other let through.
  late final Float32List _envelope = () {
    final envelope = Float32List(_extendedLength);
    for (var frame = 0; frame < frames + 2 * _margin; frame++) {
      for (var i = 0; i < _window; i++) {
        envelope[frame * _hop + i] += _hann[i] * _hann[i];
      }
    }
    return envelope;
  }();

  final Float64List _real = Float64List(_window);
  final Float64List _imaginary = Float64List(_window);
  final Float32List _left = Float32List(_extendedLength);
  final Float32List _right = Float32List(_extendedLength);

  /// Fills [spectrum] from [sound]: the left channel, then the right one.
  void forward(Float32List sound, Float32List spectrum) {
    _extend(Float32List.sublistView(sound, 0, segment), _left);
    _extend(Float32List.sublistView(sound, segment), _right);
    const part = bins * frames;
    for (var frame = 0; frame < frames; frame++) {
      final start = (frame + _margin) * _hop;
      // One transform for both channels: one as the real part, the other as
      // the imaginary part, told apart afterwards by their symmetry.
      for (var i = 0; i < _window; i++) {
        _real[i] = _left[start + i] * _hann[i];
        _imaginary[i] = _right[start + i] * _hann[i];
      }
      _fft.transform(_real, _imaginary);
      for (var bin = 0; bin < bins; bin++) {
        final mirror = (_window - bin) % _window;
        final at = bin * frames + frame;
        final half = _scale / 2;
        spectrum[at] = (_real[bin] + _real[mirror]) * half;
        spectrum[part + at] = (_imaginary[bin] - _imaginary[mirror]) * half;
        spectrum[2 * part + at] = (_imaginary[bin] + _imaginary[mirror]) * half;
        spectrum[3 * part + at] = (_real[mirror] - _real[bin]) * half;
      }
    }
  }

  static void _extend(Float32List sound, Float32List extended) {
    const start = _half + _pad;
    const end = start + segment;
    extended.setAll(start, sound);
    for (var i = 1; i <= _pad; i++) {
      extended[start - i] = sound[i];
    }
    for (var i = 0; i < _half + _padded - end; i++) {
      extended[end + i] = sound[segment - 2 - i];
    }
    for (var i = 1; i <= _half; i++) {
      extended[_half - i] = extended[_half + i];
      extended[_half + _padded - 1 + i] = extended[_half + _padded - 1 - i];
    }
  }

  /// Fills [sound] from [spectrum].
  void backward(Float32List spectrum, Float32List sound) {
    const part = bins * frames;
    _left.fillRange(0, _extendedLength, 0);
    _right.fillRange(0, _extendedLength, 0);
    for (var frame = 0; frame < frames; frame++) {
      _real[bins] = 0;
      _imaginary[bins] = 0;
      _real[0] = spectrum[frame];
      _imaginary[0] = spectrum[2 * part + frame];
      for (var bin = 1; bin < bins; bin++) {
        final at = bin * frames + frame;
        final leftReal = spectrum[at];
        final leftImaginary = spectrum[part + at];
        final rightReal = spectrum[2 * part + at];
        final rightImaginary = spectrum[3 * part + at];
        _real[bin] = leftReal - rightImaginary;
        _imaginary[bin] = leftImaginary + rightReal;
        _real[_window - bin] = leftReal + rightImaginary;
        _imaginary[_window - bin] = rightReal - leftImaginary;
      }
      _fft.transform(_imaginary, _real);
      final start = (frame + _margin) * _hop;
      for (var i = 0; i < _window; i++) {
        final gain = _hann[i] * _scale;
        _left[start + i] += _real[i] * gain;
        _right[start + i] += _imaginary[i] * gain;
      }
    }
    const first = _half + _pad;
    for (var i = 0; i < segment; i++) {
      final weight = _envelope[first + i];
      sound[i] = _left[first + i] / weight;
      sound[segment + i] = _right[first + i] / weight;
    }
  }
}
