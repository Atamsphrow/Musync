/// Une « voix » de synthèse pour les tests du karaoké.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/mel_spectrogram.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';

/// [length] seconds of silence, with a note of 200 Hz during each of the
/// moments [sung].
PcmFile toneIn(File file, double length, List<(double, double)> sung) {
  const rate = MelSpectrogram.rate;
  final voice = PcmFile.create(
    file,
    channels: 1,
    rate: rate,
    length: (length * rate).round(),
  );
  for (final (from, to) in sung) {
    final first = (from * rate).round();
    voice.write(
      first,
      Int16List.fromList([
        for (var i = first; i < to * rate; i++)
          (8000 * math.sin(2 * math.pi * 200 * i / rate)).round(),
      ]),
    );
  }
  return voice;
}
