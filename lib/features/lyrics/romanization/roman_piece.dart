/// Un morceau de ligne et sa lecture en lettres latines.
library;

import 'package:flutter/foundation.dart';

/// `text[start..end)` is read [latin].
///
/// The smallest part of a line that has a reading of its own: a letter, a
/// syllable, a kanji word. Word timings are carried over piece by piece.
@immutable
class RomanPiece {
  const RomanPiece(this.start, this.end, this.latin, {this.startsWord = false});

  final int start;
  final int end;
  final String latin;

  /// Set apart from the piece before it, although nothing separates them in
  /// the original: Japanese and Chinese are written without spaces.
  final bool startsWord;

  RomanPiece shifted(int by) =>
      RomanPiece(start + by, end + by, latin, startsWord: startsWord);

  @override
  bool operator ==(Object other) =>
      other is RomanPiece &&
      other.start == start &&
      other.end == end &&
      other.latin == latin &&
      other.startsWord == startsWord;

  @override
  int get hashCode => Object.hash(start, end, latin, startsWord);

  @override
  String toString() => '$start-$end${startsWord ? ' ' : ''}«$latin»';
}
