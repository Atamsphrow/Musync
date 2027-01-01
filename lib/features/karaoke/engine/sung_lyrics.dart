/// PC : des paroles avec le moment où chaque mot est chanté.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/letter_matching.dart';
import 'package:musync/features/karaoke/engine/singing.dart';

/// A word, and when it is sung, in seconds.
class SungWord {
  const SungWord(this.text, this.start, this.end);

  factory SungWord.fromJson(Object? json) {
    if (json case [final String text, final num start, final num end]) {
      return SungWord(text, start.toDouble(), end.toDouble());
    }
    throw FormatException('Not a word', json);
  }

  final String text;
  final double start;
  final double end;

  double get seconds => end - start;

  /// To the millisecond.
  List<Object?> toJson() => [
    text,
    for (final time in [start, end]) (time * 1000).round() / 1000,
  ];
}

class SungLine {
  const SungLine(this.text, this.words);

  factory SungLine.fromJson(Object? json) {
    if (json case [final String text, final List<dynamic> words]) {
      return SungLine(text, [...words.map(SungWord.fromJson)]);
    }
    throw FormatException('Not a line', json);
  }

  final String text;

  /// Side by side, they are [text] without its spaces. None while nobody knows
  /// yet when the line is sung.
  final List<SungWord> words;

  List<Object?> toJson() => [text, words];
}

/// The lyrics of a whole song, with their times.
class WrittenLyrics {
  const WrittenLyrics(
    this.lines, {
    required this.language,
    required this.isKnown,
  });

  factory WrittenLyrics.fromJson(Object? json) {
    if (json case {
      'language': final String language,
      'isKnown': final bool isKnown,
      'lines': final List<dynamic> lines,
    }) {
      return WrittenLyrics(
        [...lines.map(SungLine.fromJson)],
        language: language,
        isKnown: isKnown,
      );
    }
    throw FormatException('Not lyrics', json);
  }

  final List<SungLine> lines;

  /// The code of the language they are sung in.
  final String language;

  /// Whether they are the lyrics that were given, rather than what was heard.
  final bool isKnown;

  Map<String, Object?> toJson() => {
    'language': language,
    'isKnown': isKnown,
    'lines': lines,
  };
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

/// [lines] without what is there twice: a song may be cut while somebody
/// sings, then Whisper makes up the end of a line that the next passage has as
/// it is sung.
List<SungLine> withoutOverlap(List<SungLine> lines) {
  final kept = <SungLine>[];
  var next = double.infinity;
  for (final line in lines.reversed) {
    final words = line.words
        .takeWhile((word) => (word.start + word.end) / 2 < next)
        .toList();
    if (words.isEmpty) continue;
    final end = words.fold(
      0,
      (end, word) => line.text.indexOf(word.text, end) + word.text.length,
    );
    kept.add(SungLine(line.text.substring(0, end), words));
    next = words.first.start;
  }
  return kept.reversed.toList();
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
