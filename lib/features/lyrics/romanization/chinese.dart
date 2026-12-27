/// Le chinois : un caractère, une syllabe (pinyin).
///
/// La table vient de `tool/romanization/chinese.py`, qui en décrit le format.
library;

import 'package:musync/features/lyrics/romanization/roman_piece.dart';

class ChineseReader {
  const ChineseReader._(this._characters, this._phrases, this._longest);

  factory ChineseReader.parse(String table) {
    final characters = <int, String>{};
    final phrases = <String, List<String>>{};
    var longest = 1;
    final lines = table.split('\n');
    final blank = lines.indexOf('');
    for (final line in lines.take(blank)) {
      characters[line.codeUnitAt(0)] = line.substring(1);
    }
    for (final line in lines.skip(blank + 1)) {
      final [words, sounds] = line.split('\t');
      phrases[words] = sounds.split(' ');
      if (words.length > longest) longest = words.length;
    }
    return ChineseReader._(characters, phrases, longest);
  }

  final Map<int, String> _characters;

  /// Those whose characters are not read as usual.
  final Map<String, List<String>> _phrases;
  final int _longest;

  /// The readings of [text], Chinese characters only.
  List<RomanPiece> read(String text) {
    final pieces = <RomanPiece>[];
    void add(String sound) => pieces.add(
      RomanPiece(pieces.length, pieces.length + 1, sound, startsWord: true),
    );
    while (pieces.length < text.length) {
      final sounds = _phraseAt(text, pieces.length);
      if (sounds != null) {
        sounds.forEach(add);
      } else {
        final at = pieces.length;
        add(_characters[text.codeUnitAt(at)] ?? text[at]);
      }
    }
    return pieces;
  }

  List<String>? _phraseAt(String text, int at) {
    final room = text.length - at;
    for (var size = room < _longest ? room : _longest; size > 1; size--) {
      final sounds = _phrases[text.substring(at, at + size)];
      if (sounds != null) return sounds;
    }
    return null;
  }
}
