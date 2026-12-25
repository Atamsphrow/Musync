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

/// The lyrics of a whole song, with their times.
class WrittenLyrics {
  const WrittenLyrics(
    this.lines, {
    required this.language,
    required this.isKnown,
  });

  factory WrittenLyrics.fromJson(Map<String, dynamic> json) {
    SungWord word(List<dynamic> json) => SungWord(
      json[0] as String,
      (json[1] as num).toDouble(),
      (json[2] as num).toDouble(),
    );
    return WrittenLyrics(
      [
        for (final [text as String, words as List] in json['lines'] as List)
          SungLine(text, [for (final item in words) word(item as List)]),
      ],
      language: json['language'] as String,
      isKnown: json['isKnown'] as bool,
    );
  }

  final List<SungLine> lines;

  /// The code of the language they are sung in.
  final String language;

  /// Whether they are the lyrics that were given, rather than what was heard.
  final bool isKnown;

  Map<String, Object?> toJson() {
    double rounded(double time) => (time * 1000).round() / 1000;
    return {
      'language': language,
      'isKnown': isKnown,
      'lines': [
        for (final line in lines)
          [
            line.text,
            [
              for (final word in line.words)
                [word.text, rounded(word.start), rounded(word.end)],
            ],
          ],
      ],
    };
  }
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
  final next = _evened(words, pace, loudness).iterator;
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
/// count of them, gives some no time at all, and may be done with them all
/// while the singer goes on.
List<SungWord> _evened(
  List<SungWord> words,
  double pace,
  Float64List loudness,
) {
  const least = 3;
  const shortest = 0.35;
  const longest = 3;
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
    // The time the singer goes on for was given to the word after them.
    final after = words.elementAtOrNull(first + same.length);
    final next = after == null ? null : _earliestStart(after, pace);
    final each = math.min(
      (_endOfSong(loudness, start, same.last.end, next) - start) / same.length,
      math.max(longest * usual, (same.last.end - start) / same.length),
    );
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

double _usual(SungWord word, double pace) =>
    math.max(_shortestWord, pace * letterCount(word.text));

/// Before this, whatever is sung is not [word], but something the lyrics do
/// not have.
double _earliestStart(SungWord word, double pace) =>
    math.max(word.start, word.end - 2 * _usual(word, pace));

SungWord _tightened(
  SungWord word,
  Float64List loudness, {
  required double pace,
  required bool isFirst,
  required bool isLast,
}) {
  var (start, end) = (word.start, word.end);
  if (isFirst) {
    start = math.max(
      _afterLastPause(loudness, start, end, _shortestPause),
      _earliestStart(word, pace),
    );
  } else if (word.seconds > _usual(word, pace)) {
    start = _afterLastPause(loudness, start, end, _shortestBreath);
  }
  if (isLast) end = _beforeLongPause(loudness, start, end);
  return SungWord(word.text, start + _late, end + _late);
}

/// A pause is quieter than this next to the loudest moment of the word.
const double _quietShare = 0.4;

// In frames.
const int _shortestPause = 3;

/// Longer than this, the singer has stopped.
const int _longPause = 50;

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

/// Until when somebody still sings after [end], without stopping for a while,
/// before the [next] word if there is one. How loud it has to be is taken
/// from [start] on.
double _endOfSong(
  Float64List loudness,
  double start,
  double end,
  double? next,
) {
  final (from, to) = _frames(loudness, start, end);
  final quiet = _quietShare * _loudest(loudness, from, to);
  final limit = next == null
      ? loudness.length
      : (next * Singing.framesPerSecond).floor();
  var last = to;
  for (var i = to; i < limit && i - last < _longPause; i++) {
    if (loudness[i] >= quiet) last = i + 1;
  }
  return last == to ? end : last / Singing.framesPerSecond;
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
