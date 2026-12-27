/// Les paroles telles qu'on les lit, en lettres latines.
///
/// À l'écran seulement : ni le fichier ni les mots enregistrés ne changent.
library;

import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/lyrics/romanization/alphabets.dart';
import 'package:musync/features/lyrics/romanization/chinese.dart';
import 'package:musync/features/lyrics/romanization/hangul.dart';
import 'package:musync/features/lyrics/romanization/japanese.dart';
import 'package:musync/features/lyrics/romanization/kana.dart';
import 'package:musync/features/lyrics/romanization/roman_piece.dart';

/// What reading a song takes besides its letters.
enum ReadingTable { none, japanese, chinese }

enum _Script { eastAsian, hangul, cyrillic, greek, space, other }

final RegExp _foreign = RegExp(
  r'[\u0370-\u03ff\u1f00-\u1fff\u0400-\u052f\u3005-\u3007\u3041-\u30fe'
  r'\u3400-\u9fff\uac00-\ud7a3]',
);

/// A song in Japanese has kana all along; a Chinese one may borrow a « の ».
const double _kanaShare = 0.05;

bool _isHan(int unit) =>
    unit >= 0x3400 && unit <= 0x9FFF || unit >= 0x3005 && unit <= 0x3007;

/// The table that the whole song [text] needs, or null when it is already in
/// Latin letters. Decided for the song: a line of kanji alone reads as
/// Chinese just as well.
ReadingTable? readingTableOf(String text) {
  if (!_foreign.hasMatch(text)) return null;
  var kana = 0;
  var han = 0;
  for (final unit in text.codeUnits) {
    if (isKana(unit)) kana++;
    if (_isHan(unit)) han++;
  }
  if (kana > 0 && kana >= (kana + han) * _kanaShare) {
    return ReadingTable.japanese;
  }
  return han > 0 ? ReadingTable.chinese : ReadingTable.none;
}

const Map<String, String> _punctuation = {
  '、': ',', '，': ',', '。': '.', '．': '.', '！': '!', '？': '?', //
  '：': ':', '；': ';', '…': '…', '～': '~', '〜': '~', '「': '“', '」': '”',
  '『': '“', '』': '”', '（': '(', '）': ')', '【': '[', '】': ']',
  '《': '“', '》': '”', '〈': '“', '〉': '”',
};

final RegExp _opensAtEnd = RegExp(r"[(\[{“‘«¿¡\-–—'’/]$");
final RegExp _closesAtStart = RegExp(r"^[)\]}”’»,.!?:;…~\-–—'/]");

class Romanizer {
  const Romanizer({this.japanese, this.chinese});

  final JapaneseReader? japanese;
  final ChineseReader? chinese;

  /// [text] as it is read, line by line.
  String text(String text) =>
      [for (final line in text.split('\n')) _assemble(line)].join('\n');

  /// The same lines at the same times, read instead of written. Words follow,
  /// two of them becoming one when they share a reading (« 今|日 », kyō).
  SyncedLyrics lyrics(SyncedLyrics lyrics) =>
      SyncedLyrics([for (final line in lyrics.lines) _line(line)]);

  LyricLine _line(LyricLine line) {
    if (!_foreign.hasMatch(line.text)) return line;
    final pieces = _pieces(line.text);
    return line.copyWith(
      text: _join(line.text, pieces),
      words: _words(line, pieces),
    );
  }

  String _assemble(String line) =>
      _foreign.hasMatch(line) ? _join(line, _pieces(line)) : line;

  /// Every letter of [text] belongs to a piece; only spaces do not.
  List<RomanPiece> _pieces(String text) {
    final pieces = <RomanPiece>[];
    for (var at = 0; at < text.length;) {
      final script = _scriptOf(text.codeUnitAt(at));
      var end = at + 1;
      while (end < text.length && _scriptOf(text.codeUnitAt(end)) == script) {
        end++;
      }
      pieces.addAll([
        for (final piece in _read(script, text.substring(at, end)))
          piece.shifted(at),
      ]);
      at = end;
    }
    return pieces;
  }

  List<RomanPiece> _read(_Script script, String run) => switch (script) {
    _Script.space => const [],
    _Script.hangul => romanizeHangul(run),
    _Script.cyrillic => romanizeCyrillic(run),
    _Script.greek => romanizeGreek(run),
    _Script.eastAsian =>
      japanese?.read(run) ?? chinese?.read(run) ?? _asWritten(run),
    _Script.other => _asWritten(run),
  };

  static List<RomanPiece> _asWritten(String run) => [
    for (var i = 0; i < run.length; i++)
      RomanPiece(i, i + 1, _punctuation[run[i]] ?? _halfWidth(run[i])),
  ];

  /// « Ａ » as « A ».
  static String _halfWidth(String letter) {
    final unit = letter.codeUnitAt(0);
    return unit > 0xFF00 && unit < 0xFF5F
        ? String.fromCharCode(unit - 0xFEE0)
        : letter;
  }

  static _Script _scriptOf(int unit) {
    // « ・ » stands between the words of a foreign name.
    if (unit == 0x30FB) return _Script.space;
    if (isKana(unit) || _isHan(unit)) return _Script.eastAsian;
    if (isHangulSyllable(unit)) return _Script.hangul;
    if (unit >= 0x0400 && unit <= 0x052F) return _Script.cyrillic;
    if (unit >= 0x0370 && unit <= 0x03FF) return _Script.greek;
    return String.fromCharCode(unit).trim().isEmpty
        ? _Script.space
        : _Script.other;
  }

  /// [pieces] of [text] one after the other, spaced as they are read.
  static String _join(String text, List<RomanPiece> pieces) {
    final out = StringBuffer();
    RomanPiece? before;
    for (final piece in pieces) {
      if (piece.latin.isEmpty) continue;
      if (before != null && _isSpaced(text, before, piece)) out.write(' ');
      out.write(piece.latin);
      before = piece;
    }
    return out.toString();
  }

  static bool _isSpaced(String text, RomanPiece before, RomanPiece piece) {
    for (var i = before.end; i < piece.start; i++) {
      if (_scriptOf(text.codeUnitAt(i)) == _Script.space) return true;
    }
    if (_opensAtEnd.hasMatch(before.latin)) return false;
    if (_closesAtStart.hasMatch(piece.latin)) return false;
    if (piece.startsWord) return true;
    // « 恋をlove », « 夢、明日 »: nothing was written between the two.
    return _scriptOf(text.codeUnitAt(before.start)) == _Script.eastAsian &&
        _scriptOf(text.codeUnitAt(piece.start)) != _Script.eastAsian &&
        !_punctuation.containsKey(text[piece.start]);
  }

  static List<LyricWord> _words(LyricLine line, List<RomanPiece> pieces) {
    final places = _placesOf(line);
    if (places == null) return const [];
    final words = <LyricWord>[];
    var piece = 0;
    for (var word = 0; word < places.length; word++) {
      final first = word;
      final firstPiece = piece;
      var end = places[word];
      while (piece < pieces.length && pieces[piece].start < end) {
        // Read in one go with the next word: they light together.
        while (pieces[piece].end > end && word + 1 < places.length) {
          end = places[++word];
        }
        piece++;
      }
      final latin = _join(line.text, pieces.sublist(firstPiece, piece));
      if (latin.isEmpty) continue;
      final from = line.words[first];
      final to = line.words[word];
      words.add(
        LyricWord(
          start: from.start,
          duration: to.start + to.duration - from.start,
          text: latin,
          isBackground: from.isBackground,
        ),
      );
    }
    return words;
  }

  /// Where each word of [line] ends in its text; null when they do not cover
  /// it, as the karaoke view requires too.
  static List<int>? _placesOf(LyricLine line) {
    final text = line.text;
    if (line.words.isEmpty) return null;
    final ends = <int>[];
    var at = 0;
    void skipSpaces() {
      while (at < text.length && text[at].trim().isEmpty) {
        at++;
      }
    }

    for (final LyricWord(text: word) in line.words) {
      final letters = word.trim();
      skipSpaces();
      if (letters.isEmpty) return null;
      if (!text.startsWith(letters, at)) return null;
      at += letters.length;
      ends.add(at);
    }
    skipSpaces();
    return at == text.length ? ends : null;
  }
}
