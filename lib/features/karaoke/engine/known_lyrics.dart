/// PC : retrouver où sont chantées des paroles que l'on connaît déjà.
///
/// Whisper lit les paroles en écoutant un passage du morceau : les mots qui y
/// sont chantés prennent leur temps, les autres s'écrasent au même instant.
/// Il s'y perd quand on lui en donne trop : on part donc de repères sûrs, ce
/// qu'il a entendu de lui-même, puis on resserre à chaque lecture.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/letter_matching.dart';

/// How a word fits in a passage it was read along with.
class WordFit {
  const WordFit({required this.odds, required this.seconds});

  /// How likely it is there after the words before it, as a logarithm.
  final double odds;

  /// How long it is sung for.
  final double seconds;
}

/// A passage of the song, and what Whisper wrote down for it by itself.
class HeardPassage {
  const HeardPassage(this.text, {required this.sungFor});

  final String text;

  /// How long somebody sings, in seconds.
  final double sungFor;
}

/// Shares the words of known lyrics out between the passages of a song.
class LyricsPlacement {
  /// [sizes] tells how many tokens each word takes, and [lineEnds] after how
  /// many words each line ends. [fit] reads the words from one place to
  /// another along with a passage: as many of them as it can.
  LyricsPlacement({
    required List<String> words,
    required List<int> lineEnds,
    required List<int> sizes,
    required this.passages,
    required this.fit,
  }) : _words = [for (final word in words) lettersOf(word)],
       _lineStarts = {0, ...lineEnds} {
    _lettersBefore = _sumsOf([for (final word in _words) _lengthOf(word)]);
    _tokensBefore = _sumsOf(sizes);
  }

  final List<HeardPassage> passages;
  final List<WordFit> Function(int passage, int from, int to) fit;

  final List<String> _words;
  final Set<int> _lineStarts;
  late final List<int> _lettersBefore;
  late final List<int> _tokensBefore;

  static int _lengthOf(String word) => math.max(1, word.length);

  static List<int> _sumsOf(List<int> values) {
    var sum = 0;
    return [0, for (final value in values) sum += value];
  }

  /// The readings already made: the same words are often asked for again.
  final Map<(int, int, int), List<WordFit>> _readings = {};

  late final String _known = _words.join();
  late final List<String> _heard = [
    for (final passage in passages) lettersOf(passage.text),
  ];
  late final List<List<(int, int)>> _phrases = phrasesHeard(
    _known,
    _heard.join(),
  );

  double get _sungFor =>
      passages.fold(0, (sum, passage) => sum + passage.sungFor);

  /// Any two songs have less than this share of their phrases in common.
  static const double _chance = 0.05;
  static const int _fewestLetters = 40;
  static const double _sameLetters = 0.8;

  /// Whether these seem to be the lyrics of another song: next to nothing of
  /// them was heard. Nobody can tell when Whisper writes with other letters.
  bool get isAnotherSong {
    final heard = _heard.join();
    final letters = {..._known.split('')};
    final readable = heard.split('').where(letters.contains).length;
    final least = math.min(_known.length, heard.length);
    if (least < _fewestLetters || readable < _sameLetters * heard.length) {
      return false;
    }
    final common = _phrases.fold(0, (sum, phrase) => sum + phrase.length);
    return common < _chance * least;
  }

  static const int _mostReadings = 4;

  /// How many words more to read, before and after those found last.
  static const int _surroundings = 12;

  /// For each passage, the first word sung there and the one after the last.
  List<(int, int)> find() {
    final widest = _ranges();
    var shares = _shareOut(widest);
    for (var reading = 1; reading < _mostReadings; reading++) {
      final last = shares;
      shares = _shareOut(_around(last, widest));
      if (shares.indexed.every((share) => share.$2 == last[share.$1])) break;
    }
    return shares;
  }

  List<(int, int)> _around(List<(int, int)> shares, List<(int, int)> widest) {
    final ranges = <(int, int)>[];
    var last = 0;
    for (final (i, (from, to)) in shares.indexed) {
      // When nothing seems to be sung here, look after the words before.
      final first = from == to ? math.min(from, last) : from;
      final start = math.max(widest[i].$1, first - _surroundings);
      final end = math.min(widest[i].$2, to + _surroundings);
      ranges.add((start, math.max(start, end)));
      last = to;
    }
    return ranges;
  }

  /// Read all at once, more tokens than this lead Whisper astray.
  static const int _mostTokens = 200;

  /// The words each passage may hold: from the last sure one of the passages
  /// before to the first sure one of those after.
  List<(int, int)> _ranges() {
    final sure = _sureWords();
    final count = passages.length;
    final from = List.filled(count, 0);
    final to = List.filled(count, _words.length);
    for (var i = 1; i < count; i++) {
      from[i] = sure[i - 1]?.$2 ?? from[i - 1];
    }
    for (var i = count - 2; i >= 0; i--) {
      to[i] = sure[i + 1]?.$1 ?? to[i + 1];
    }
    final expected = _expectedLetters(sure);
    return [
      for (var i = 0; i < count; i++)
        _narrowed(from[i], math.max(from[i], to[i]), expected[i]),
    ];
  }

  /// What can be read of the words [from] to [to], around the letters
  /// [expected].
  (int, int) _narrowed(int from, int to, (double, double) expected) {
    int tokens(int from, int to) => _tokensBefore[to] - _tokensBefore[from];
    if (tokens(from, to) <= _mostTokens) return (from, to);
    int wordAt(double letter) {
      final next = _lettersBefore.indexWhere((before) => before > letter);
      return (next < 0 ? _words.length : next - 1).clamp(from, to);
    }

    var first = wordAt(math.max(0, expected.$1));
    var last = math.min(to, wordAt(expected.$2) + 1);
    while (tokens(first, last) < _mostTokens) {
      if (first > from) first--;
      if (last < to) last++;
    }
    return (first, last);
  }

  /// The letters each passage should hold, were they sung at an even pace
  /// between two sure passages. With as many again on each side.
  List<(double, double)> _expectedLetters(Map<int, (int, int)> sure) {
    final letters = _lettersBefore.last.toDouble();
    final starts = <double>[];
    var time = 0.0;
    for (final passage in passages) {
      starts.add(time);
      time += passage.sungFor;
    }
    final known = [
      (0.0, 0.0),
      for (final (i, passage) in passages.indexed)
        if (sure[i] case (final from, final to))
          (
            starts[i] + passage.sungFor / 2,
            (_lettersBefore[from] + _lettersBefore[to]) / 2,
          ),
      (time, letters),
    ];
    double at(double time) {
      final next = known.indexWhere((point) => point.$1 >= time, 1);
      final (t1, l1) = next < 0 ? known.last : known[next];
      final (t0, l0) = known[(next < 0 ? known.length - 1 : next) - 1];
      return t1 <= t0 ? l1 : l0 + (l1 - l0) * (time - t0) / (t1 - t0);
    }

    return [
      for (final (i, passage) in passages.indexed)
        () {
          final from = at(starts[i]);
          final to = at(starts[i] + passage.sungFor);
          final room = math.max(to - from, letters * passage.sungFor / time);
          return (from - room, to + room);
        }(),
    ];
  }

  /// The words Whisper wrote down by itself, by passage: the first one, and
  /// the one after the last. Of a chorus, nobody knows which one was heard:
  /// only the phrases found once in the lyrics are sure.
  Map<int, (int, int)> _sureWords() {
    final wordOf = [
      for (final (i, word) in _words.indexed) ...List.filled(word.length, i),
    ];
    final passageOf = [
      for (final (i, text) in _heard.indexed) ...List.filled(text.length, i),
    ];
    final found = <int, List<int>>{};
    for (final phrase in _phrases) {
      final text = _known.substring(phrase.first.$1, phrase.last.$1 + 1);
      if (_known.indexOf(text) != _known.lastIndexOf(text)) continue;
      for (final (i, j) in phrase) {
        (found[wordOf[i]] ??= []).add(passageOf[j]);
      }
    }
    final sure = <int, (int, int)>{};
    for (final MapEntry(key: word, value: places) in found.entries) {
      if (places.length < math.min(3, _words[word].length)) continue;
      sure.update(
        places[places.length ~/ 2],
        (words) => (words.$1, word + 1),
        ifAbsent: () => (word, word + 1),
      );
    }
    return sure;
  }

  // What follows is in logarithms of odds.

  /// What leaving a word out costs, and each of its letters: one Whisper
  /// finds hard to read costs more.
  static const double _unsung = -3;
  static const double _unsungLetter = -0.8;

  /// What changing passages in the middle of a line costs.
  static const double _cutLine = -1;

  /// The best way to share the words out, each passage taking neighbours from
  /// its range in [ranges].
  List<(int, int)> _shareOut(List<(int, int)> ranges) {
    final count = _words.length;
    final fits = [
      for (final (i, (from, to)) in ranges.indexed)
        from < to
            ? _readings[(i, from, to)] ??= fit(i, from, to)
            : const <WordFit>[],
    ];
    final usual = _usualOdds(ranges, fits);
    final unsung = [
      for (final word in _words)
        _unsung + (_unsungLetter + usual) * _lengthOf(word),
    ];
    double cut(int word) =>
        word == count || _lineStarts.contains(word) ? 0 : _cutLine;

    // The best total once the first words are placed, passage after passage.
    var best = Float64List(count + 1);
    for (var i = 0; i < count; i++) {
      best[i + 1] = best[i] + unsung[i];
    }
    final starts = <List<int>>[];
    final skipped = <Uint8List>[];
    for (final (i, (first, _)) in ranges.indexed) {
      final scores = _scoresOf(fits[i], first, usual);
      final last = first + fits[i].length;
      // At first, nothing is sung here.
      final next = Float64List.fromList(best);
      final start = [for (var word = 0; word <= count; word++) word];
      for (var from = first; from < last; from++) {
        final before = best[from] + cut(from) - scores[from - first];
        for (var to = from + 1; to <= last; to++) {
          final total = before + scores[to - first] + cut(to);
          if (total > next[to]) {
            next[to] = total;
            start[to] = from;
          }
        }
      }
      final skip = Uint8List(count + 1);
      for (var word = 1; word <= count; word++) {
        final total = next[word - 1] + unsung[word - 1];
        if (total > next[word]) {
          next[word] = total;
          skip[word] = 1;
        }
      }
      best = next;
      starts.add(start);
      skipped.add(skip);
    }

    final shares = List.filled(ranges.length, (0, 0));
    var end = count;
    for (var i = ranges.length - 1; i >= 0; i--) {
      while (skipped[i][end] == 1) {
        end--;
      }
      shares[i] = (starts[i][end], end);
      end = starts[i][end];
    }
    return shares;
  }

  /// What a word loses at most for being unlikely: Whisper does not know every
  /// name.
  static const double _mostUnlikely = -10;

  /// What each letter of a word costs when there is no time to sing it, in
  /// less than this share of the usual time.
  static const double _squashed = -0.6;
  static const double _shortest = 0.35;

  /// How well the words from [first] on fit, added up.
  Float64List _scoresOf(List<WordFit> fits, int first, double usual) {
    final pace = _sungFor / _lettersBefore.last;
    final scores = Float64List(fits.length + 1);
    for (final (i, fit) in fits.indexed) {
      final letters = _lengthOf(_words[first + i]);
      final time = fit.seconds / (_shortest * pace * letters);
      scores[i + 1] =
          scores[i] +
          math.max(fit.odds, _mostUnlikely + usual * letters) +
          _squashed * letters * (1 - math.min(1, time));
    }
    return scores;
  }

  /// How likely a letter is where its word fits best: nearly 0 in a language
  /// Whisper knows well, much less in one it hardly ever heard.
  double _usualOdds(List<(int, int)> ranges, List<List<WordFit>> fits) {
    final best = <int, double>{};
    for (final (i, passage) in fits.indexed) {
      for (final (j, fit) in passage.indexed) {
        final word = ranges[i].$1 + j;
        final odds = fit.odds / _lengthOf(_words[word]);
        best[word] = math.max(best[word] ?? odds, odds);
      }
    }
    if (best.isEmpty) return 0;
    final sorted = best.values.toList()..sort();
    return sorted[sorted.length ~/ 2];
  }
}
