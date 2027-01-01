/// PC : retrouver dans des paroles ce que Whisper a cru entendre, fautes
/// comprises, en comparant les lettres une à une.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/core/utils/text_search.dart';

final RegExp _notLetters = RegExp(r'[^\p{L}\p{N}]', unicode: true);

/// What is left of [text] to compare: neither accents, capitals nor signs.
String lettersOf(String text) =>
    foldForSearch(text).replaceAll(_notLetters, '');

/// How long [word] is to sing: at least a letter.
int letterCount(String word) => math.max(1, lettersOf(word).length);

const int _both = 0;
const int _above = 1;
const int _left = 2;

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

/// The phrases of [known] that were [heard], as pairs of letters. Only the
/// long ones: the others are chance.
List<List<(int, int)>> phrasesHeard(String known, String heard) {
  const nearby = 2;
  const shortest = 8;
  final phrases = <List<(int, int)>>[];
  for (final pair in matchLetters(known, heard)) {
    final last = phrases.lastOrNull?.last;
    if (last != null &&
        pair.$1 - last.$1 <= nearby &&
        pair.$2 - last.$2 <= nearby) {
      phrases.last.add(pair);
    } else {
      phrases.add([pair]);
    }
  }
  return phrases.where((phrase) => phrase.length >= shortest).toList();
}
