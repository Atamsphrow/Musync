/// PC : des paroles avec le moment où chaque mot est chanté.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/singing.dart';

/// A word, and when it is sung, in seconds.
class SungWord {
  const SungWord(this.text, this.start, this.end);

  final String text;
  final double start;
  final double end;
}

class SungLine {
  const SungLine(this.text, this.words);

  final String text;

  /// Side by side, they are [text] without its spaces.
  final List<SungWord> words;
}

/// [lines] with their edges where the voice starts and stops: Whisper follows
/// the words, and a silence before or after them goes to whichever is near.
List<SungLine> tightened(List<SungLine> lines, Float64List loudness) {
  final paces = [
    for (final line in lines)
      for (final word in line.words)
        (word.end - word.start) / math.max(1, word.text.length),
  ]..sort();
  if (paces.isEmpty) return lines;
  final pace = paces[paces.length ~/ 2];
  return [
    for (final line in lines)
      SungLine(line.text, [
        for (final (i, word) in line.words.indexed)
          _tightened(
            word,
            loudness,
            longest: 2 * math.max(0.25, pace * word.text.length),
            isFirst: i == 0,
            isLast: i == line.words.length - 1,
          ),
      ]),
  ];
}

/// How far behind the voice its words are found, on average.
const double _late = 0.08;

SungWord _tightened(
  SungWord word,
  Float64List loudness, {
  required double longest,
  required bool isFirst,
  required bool isLast,
}) {
  var (start, end) = (word.start, word.end);
  if (isFirst) {
    start = _afterLastPause(loudness, start, end);
    if (end - start > longest) start = end - longest;
  }
  if (isLast) end = _beforeLongPause(loudness, start, end);
  return SungWord(word.text, start + _late, end + _late);
}

/// A pause is quieter than this next to the loudest moment of the word.
const double _quietShare = 0.3;
const int _shortestPause = 3;

double _afterLastPause(Float64List loudness, double start, double end) {
  final (from, to) = _frames(loudness, start, end);
  final quiet = _quietShare * _loudest(loudness, from, to);
  var (pause, sung) = (0, start);
  for (var i = from; i < to; i++) {
    if (loudness[i] < quiet) {
      pause++;
      continue;
    }
    if (pause >= _shortestPause) sung = i / Singing.framesPerSecond;
    pause = 0;
  }
  return sung;
}

double _beforeLongPause(Float64List loudness, double start, double end) {
  final (from, to) = _frames(loudness, start, end);
  final quiet = _quietShare * _loudest(loudness, from, to);
  var last = to;
  while (last > from + 1 && loudness[last - 1] < quiet) {
    last--;
  }
  return to - last < _shortestPause ? end : last / Singing.framesPerSecond;
}

(int, int) _frames(Float64List loudness, double start, double end) {
  final from = (start * Singing.framesPerSecond).floor();
  final to = (end * Singing.framesPerSecond).floor();
  final length = loudness.length;
  return (from.clamp(0, length), math.max(to, from + 1).clamp(0, length));
}

double _loudest(Float64List loudness, int from, int to) {
  var loudest = 0.0;
  for (var i = from; i < to; i++) {
    loudest = math.max(loudest, loudness[i]);
  }
  return loudest;
}
