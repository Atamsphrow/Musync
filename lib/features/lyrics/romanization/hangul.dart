/// Le coréen, syllabe par syllabe, comme il se prononce.
///
/// Romanisation révisée, liaisons et assimilations comprises : 독립 se lit
/// « dongnip », 좋아 « joa ».
library;

import 'package:musync/features/lyrics/romanization/roman_piece.dart';

const int _first = 0xAC00;
const int _last = 0xD7A3;

bool isHangulSyllable(int unit) => unit >= _first && unit <= _last;

const List<String> _onsets = [
  'g', 'kk', 'n', 'd', 'tt', 'r', 'm', 'b', 'pp', 's', 'ss', '', //
  'j', 'jj', 'ch', 'k', 't', 'p', 'h',
];
const List<String> _vowels = [
  'a', 'ae', 'ya', 'yae', 'eo', 'e', 'yeo', 'ye', 'o', 'wa', 'wae', 'oe', //
  'yo', 'u', 'wo', 'we', 'wi', 'yu', 'eu', 'ui', 'i',
];

/// For each final consonant: said alone, then before a vowel — what stays,
/// and what goes to the next syllable.
const List<(String alone, String stays, String goes)> _codas = [
  ('', '', ''), ('k', '', 'g'), ('k', '', 'kk'), ('k', 'k', 's'), // - ㄱ ㄲ ㄳ
  ('n', '', 'n'), ('n', 'n', 'j'), ('n', '', 'n'), ('t', '', 'd'), // ㄴ ㄵ ㄶ ㄷ
  ('l', '', 'r'), ('k', 'l', 'g'), ('m', 'l', 'm'), ('l', 'l', 'b'), // ㄹ ㄺ ㄻ ㄼ
  ('l', 'l', 's'), ('l', 'l', 't'), ('p', 'l', 'p'), ('l', '', 'r'), // ㄽ ㄾ ㄿ ㅀ
  ('m', '', 'm'), ('p', '', 'b'), ('p', 'p', 's'), ('t', '', 's'), // ㅁ ㅂ ㅄ ㅅ
  ('t', '', 'ss'), ('ng', 'ng', ''), ('t', '', 'j'), ('t', '', 'ch'), // ㅆ ㅇ ㅈ ㅊ
  ('k', '', 'k'), ('t', '', 't'), ('p', '', 'p'), ('t', '', ''), // ㅋ ㅌ ㅍ ㅎ
];

const int _silent = 11;
const int _onsetH = 18;
const int _vowelI = 20;

/// ㅎ at the end of a syllable, alone or after ㄴ or ㄹ.
const Map<int, String> _codasWithH = {27: '', 6: 'n', 15: 'l'};
const Map<String, String> _breathed = {'g': 'k', 'd': 't', 'j': 'ch', 'b': 'p'};
const Map<String, String> _nasal = {'k': 'ng', 't': 'n', 'p': 'm'};

/// The readings of [word], Hangul syllables only.
List<RomanPiece> romanizeHangul(String word) {
  final pieces = <RomanPiece>[];
  var onset = '';
  for (var i = 0; i < word.length; i++) {
    final code = word.codeUnitAt(i) - _first;
    final vowel = _vowels[code % 588 ~/ 28];
    if (i == 0) onset = _onsets[code ~/ 588];
    final coda = code % 28;
    if (i + 1 == word.length) {
      pieces.add(RomanPiece(i, i + 1, '$onset$vowel${_codas[coda].$1}'));
      break;
    }
    final next = word.codeUnitAt(i + 1) - _first;
    final (stays, nextOnset) = _between(
      coda,
      next ~/ 588,
      next % 588 ~/ 28 == _vowelI,
    );
    pieces.add(RomanPiece(i, i + 1, '$onset$vowel$stays'));
    onset = nextOnset;
  }
  return pieces;
}

/// What becomes of [coda] before the consonant [onset] of the next syllable.
(String, String) _between(int coda, int onset, bool beforeI) {
  final (alone, stays, goes) = _codas[coda];
  final next = _onsets[onset];
  if (coda == 0) return ('', next);
  if (onset == _silent) {
    // 같이 « gachi », 굳이 « guji ».
    if (beforeI && goes == 't') return (stays, 'ch');
    if (beforeI && goes == 'd') return (stays, 'j');
    return (stays, goes);
  }
  if (_codasWithH[coda] case final kept?) {
    if (_breathed[next] case final breathed? when next != 'b') {
      return (kept, breathed);
    }
    if (next == 's') return (kept, 'ss');
    if (next == 'n') return (kept == 'l' ? 'l' : 'n', kept == 'l' ? 'l' : 'n');
  }
  if (onset == _onsetH) {
    if (_breathed[goes] case final breathed?) return (stays, breathed);
    if (alone == 't') return ('', 't');
  }
  if (next == 'n' || next == 'm') {
    if (alone == 'l' && next == 'n') return ('l', 'l');
    return (_nasal[alone] ?? alone, next);
  }
  if (next == 'r') {
    if (alone == 'l' || alone == 'n') return ('l', 'l');
    return (_nasal[alone] ?? alone, 'n');
  }
  return (alone, next);
}
