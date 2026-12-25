/// PC : retrouver où sont chantées des paroles que l'on connaît déjà.
///
/// Whisper a d'abord écrit ce qu'il entendait, fautes comprises. Les suites
/// de lettres communes donnent des repères sûrs ; entre eux, c'est lui qui
/// dit dans quel passage chaque mot se lit le mieux.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/core/utils/text_search.dart';

final RegExp _notLetters = RegExp(r'[^\p{L}\p{N}]', unicode: true);

/// What is left of [text] to compare: neither accents, capitals nor signs.
String lettersOf(String text) =>
    foldForSearch(text).replaceAll(_notLetters, '');

/// Pairs the letters of two texts, in order, as (place in [known], place in
/// [heard]): those that read the same on the best way through both.
List<(int, int)> matchLetters(String known, String heard) {
  const wrong = -1.0;
  const missing = -0.6;
  final width = heard.length + 1;
  final came = Uint8List((known.length + 1) * width)
    ..fillRange(1, width, _left);
  var above = Float64List.fromList([
    for (var j = 0; j < width; j++) j * missing,
  ]);
  var row = Float64List(width);
  for (var i = 1; i <= known.length; i++) {
    row[0] = i * missing;
    came[i * width] = _above;
    final letter = known.codeUnitAt(i - 1);
    for (var j = 1; j < width; j++) {
      final both =
          above[j - 1] + (heard.codeUnitAt(j - 1) == letter ? 1 : wrong);
      final skipKnown = above[j] + missing;
      final skipHeard = row[j - 1] + missing;
      final best = math.max(both, skipKnown);
      if (skipHeard > best) {
        row[j] = skipHeard;
        came[i * width + j] = _left;
      } else {
        row[j] = best;
        came[i * width + j] = both >= skipKnown ? _both : _above;
      }
    }
    (above, row) = (row, above);
  }
  final pairs = <(int, int)>[];
  for (var (i, j) = (known.length, heard.length); i > 0 || j > 0;) {
    final way = came[i * width + j];
    if (way != _left) i--;
    if (way != _above) j--;
    if (way == _both && known.codeUnitAt(i) == heard.codeUnitAt(j)) {
      pairs.add((i, j));
    }
  }
  return pairs.reversed.toList();
}

const int _both = 0;
const int _above = 1;
const int _left = 2;

/// The runs of at least [least] neighbours in [pairs]: shorter ones are only
/// chance.
List<(int, int)> sureRuns(List<(int, int)> pairs, {int least = 8}) {
  const nearby = 2;
  final sure = <(int, int)>[];
  var run = <(int, int)>[];
  for (final pair in pairs) {
    if (run.lastOrNull case (
      final i,
      final j,
    ) when pair.$1 - i > nearby || pair.$2 - j > nearby) {
      if (run.length >= least) sure.addAll(run);
      run = [];
    }
    run.add(pair);
  }
  return [...sure, if (run.length >= least) ...run];
}

/// Shares [words] out between the passages of a song: for each one, the first
/// word sung there and the one after the last.
///
/// [heard] is what Whisper wrote down for each passage. [fit] says how likely
/// each of the words from one place to another is in a passage, as
/// logarithms, for as many of them as it can take.
List<(int, int)> shareOut({
  required List<String> words,
  required List<String> heard,
  required List<double> Function(int part, int from, int to) fit,
}) {
  final marks = _marks(words, heard);
  final count = heard.length;
  // Between the last sure word of the passages before and the first of those
  // after, a word may belong here.
  final from = List.filled(count, 0);
  final to = List.filled(count, words.length);
  for (var part = 1; part < count; part++) {
    from[part] = marks[part - 1]?.$2 ?? from[part - 1];
  }
  for (var part = count - 2; part >= 0; part--) {
    to[part] = marks[part + 1]?.$1 ?? to[part + 1];
  }

  // The best total once the first words are placed, passage after passage.
  var best = Float64List.fromList([
    for (var i = 0; i <= words.length; i++) i * _unsung,
  ]);
  final starts = <Int32List>[];
  final skipped = <Uint8List>[];
  for (var part = 0; part < count; part++) {
    final first = from[part];
    final odds = first < to[part]
        ? fit(part, first, to[part])
        : const <double>[];
    final sums = Float64List(odds.length + 1);
    for (final (i, value) in odds.indexed) {
      sums[i + 1] = sums[i] + value;
    }
    // At first, nothing is sung here.
    final next = Float64List.fromList(best);
    final start = Int32List.fromList([
      for (var i = 0; i <= words.length; i++) i,
    ]);
    for (var a = first; a < first + odds.length; a++) {
      for (var b = a + 1; b <= first + odds.length; b++) {
        final total = best[a] + sums[b - first] - sums[a - first];
        if (total > next[b]) {
          next[b] = total;
          start[b] = a;
        }
      }
    }
    final skip = Uint8List(words.length + 1);
    for (var i = 1; i <= words.length; i++) {
      if (next[i - 1] + _unsung > next[i]) {
        next[i] = next[i - 1] + _unsung;
        skip[i] = 1;
      }
    }
    best = next;
    starts.add(start);
    skipped.add(skip);
  }
  final shares = List.filled(count, (0, 0));
  var end = words.length;
  for (var part = count - 1; part >= 0; part--) {
    while (skipped[part][end] == 1) {
      end--;
    }
    shares[part] = (starts[part][end], end);
    end = starts[part][end];
  }
  return shares;
}

/// Leaving a word out costs as much as a very unlikely one.
const double _unsung = -14;

/// The sure words of each passage: the first one, and the one after the last.
Map<int, (int, int)> _marks(List<String> words, List<String> heard) {
  final known = <int>[];
  final knownText = StringBuffer();
  for (final (i, word) in words.indexed) {
    final letters = lettersOf(word);
    knownText.write(letters);
    known.addAll(List.filled(letters.length, i));
  }
  final parts = <int>[];
  final heardText = StringBuffer();
  for (final (part, text) in heard.indexed) {
    final letters = lettersOf(text);
    heardText.write(letters);
    parts.addAll(List.filled(letters.length, part));
  }
  final found = <int, List<int>>{};
  for (final (i, j) in sureRuns(matchLetters('$knownText', '$heardText'))) {
    (found[known[i]] ??= []).add(parts[j]);
  }
  final marks = <int, (int, int)>{};
  for (final MapEntry(key: word, value: places) in found.entries) {
    if (places.length < math.min(3, lettersOf(words[word]).length)) continue;
    marks.update(
      places[places.length ~/ 2],
      (mark) => (mark.$1, word + 1),
      ifAbsent: () => (word, word + 1),
    );
  }
  return marks;
}
