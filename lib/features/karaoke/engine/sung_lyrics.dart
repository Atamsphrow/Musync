/// PC : des paroles avec le moment où chaque mot est chanté.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/letter_matching.dart';
import 'package:musync/features/karaoke/engine/singing.dart';

/// A word, and when it is sung, in seconds.
class SungWord {
  const SungWord(this.text, this.start, this.end);

  final String text;
  final double start;
  final double end;

  double get seconds => end - start;
}

class SungLine {
  const SungLine(this.text, this.words);

  final String text;

  /// Side by side, they are [text] without its spaces.
  final List<SungWord> words;
}

/// Nobody sings a letter faster than this.
const double _shortestLetter = 0.02;

/// How long a letter is usually sung for. There is at least one of [words].
double paceOf(Iterable<SungWord> words) {
  final paces = [
    for (final word in words) word.seconds / letterCount(word.text),
  ]..sort();
  return math.max(_shortestLetter, paces[paces.length ~/ 2]);
}

/// [lines] with their words where the voice says they are: Whisper follows
/// the words, and a silence goes to whichever is next to it.
List<SungLine> tightened(List<SungLine> lines, Float64List loudness) {
  final words = [for (final line in lines) ...line.words];
  if (words.isEmpty) return lines;
  final pace = paceOf(words);
  final next = _evened(words, pace).iterator;
  return [
    for (final line in lines)
      SungLine(line.text, [
        for (var i = 0; i < line.words.length; i++)
          _tightened(
            (next..moveNext()).current,
            loudness,
            pace: pace,
            isFirst: i == 0,
            isLast: i == line.words.length - 1,
          ),
      ]),
  ];
}

/// [words] with the same time for each « oh » of a long series: Whisper loses
/// count of them, and gives some no time at all.
List<SungWord> _evened(List<SungWord> words, double pace) {
  const least = 3;
  const shortest = 0.35;
  final even = <SungWord>[];
  while (even.length < words.length) {
    final first = even.length;
    final letters = lettersOf(words[first].text);
    final same = words
        .skip(first)
        .takeWhile((word) => lettersOf(word.text) == letters)
        .toList();
    final usual = pace * letterCount(words[first].text);
    if (same.length < least ||
        same.every((word) => word.seconds >= shortest * usual)) {
      even.addAll(same);
      continue;
    }
    final start = same.first.start;
    final each = (same.last.end - start) / same.length;
    even.addAll([
      for (final (i, word) in same.indexed)
        SungWord(word.text, start + i * each, start + (i + 1) * each),
    ]);
  }
  return even;
}

/// How far behind the voice its words are found, on average.
const double _late = 0.08;

/// A word takes no less than this, however short.
const double _shortestWord = 0.25;

SungWord _tightened(
  SungWord word,
  Float64List loudness, {
  required double pace,
  required bool isFirst,
  required bool isLast,
}) {
  final usual = math.max(_shortestWord, pace * letterCount(word.text));
  var (start, end) = (word.start, word.end);
  if (isFirst) {
    start = _afterLastPause(loudness, start, end, _shortestPause);
    // Whatever was sung before the line is not in the lyrics.
    start = math.max(start, end - 2 * usual);
  } else if (word.seconds > usual) {
    start = _afterLastPause(loudness, start, end, _shortestBreath);
  }
  if (isLast) end = _beforeLongPause(loudness, start, end);
  return SungWord(word.text, start + _late, end + _late);
}

/// A pause is quieter than this next to the loudest moment of the word.
const double _quietShare = 0.4;

// In frames.
const int _shortestPause = 3;

/// Within a line, less than this is only a consonant.
const int _shortestBreath = 8;

double _afterLastPause(
  Float64List loudness,
  double start,
  double end,
  int shortest,
) {
  final (from, to) = _frames(loudness, start, end);
  final quiet = _quietShare * _loudest(loudness, from, to);
  var (pause, sung) = (0, start);
  for (var i = from; i < to; i++) {
    if (loudness[i] < quiet) {
      pause++;
      continue;
    }
    if (pause >= shortest) sung = i / Singing.framesPerSecond;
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
