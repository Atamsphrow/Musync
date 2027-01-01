/// Le cyrillique et le grec, lettre par lettre.
library;

import 'package:musync/features/lyrics/romanization/roman_piece.dart';

const Map<String, String> _cyrillic = {
  'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'yo', //
  'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', 'к': 'k', 'л': 'l', 'м': 'm',
  'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
  'ф': 'f', 'х': 'kh', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'shch',
  'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
  // Ukrainian and Belarusian.
  'є': 'ye', 'і': 'i', 'ї': 'yi', 'ґ': 'g', 'ў': 'w',
  // Serbian and Macedonian.
  'ђ': 'dj', 'ј': 'j', 'љ': 'lj', 'њ': 'nj', 'ћ': 'c', 'џ': 'dz', 'ѓ': 'gj',
  'ќ': 'kj', 'ѕ': 'dz',
};

/// After one of these — or nothing — « е » is read « ye ».
const String _opensYe = 'аеёиоуыэюяьъ';

/// « -ого » is read « ovo », except in these.
final RegExp _genitive = RegExp(r'[её]го$|ого$');
final RegExp _hardG = RegExp(
  r'^(не)?(много|немного|строго|дорого|убого|лего)$',
);

/// The readings of [word], letters of the Cyrillic alphabet only.
List<RomanPiece> romanizeCyrillic(String word) {
  final lower = word.toLowerCase();
  final spokenV = _genitive.hasMatch(lower) && !_hardG.hasMatch(lower)
      ? lower.length - 2
      : -1;
  return _letters(word, (at) {
    final letter = lower[at];
    if (at == spokenV) return (1, 'v');
    if (letter == 'е' && (at == 0 || _opensYe.contains(lower[at - 1]))) {
      return (1, 'ye');
    }
    return (1, _cyrillic[letter] ?? letter);
  });
}

const Map<String, String> _greek = {
  'α': 'a', 'β': 'v', 'γ': 'g', 'δ': 'd', 'ε': 'e', 'ζ': 'z', 'η': 'i', //
  'θ': 'th', 'ι': 'i', 'κ': 'k', 'λ': 'l', 'μ': 'm', 'ν': 'n', 'ξ': 'x',
  'ο': 'o', 'π': 'p', 'ρ': 'r', 'σ': 's', 'ς': 's', 'τ': 't', 'υ': 'i',
  'φ': 'f', 'χ': 'ch', 'ψ': 'ps', 'ω': 'o', 'ϊ': 'i', 'ϋ': 'i',
};

/// Two letters, one sound. « μπ », « ντ », « γκ » open a word as b, d, g.
const Map<String, String> _greekPairs = {
  'ου': 'ou', 'αι': 'e', 'ει': 'i', 'οι': 'i', 'υι': 'i', //
  'γγ': 'ng', 'γξ': 'nx', 'γχ': 'nch', 'τζ': 'tz', 'τσ': 'ts',
};
const Map<String, (String first, String inside)> _greekStops = {
  'μπ': ('b', 'b'),
  'ντ': ('d', 'nd'),
  'γκ': ('g', 'ng'),
};

const Map<String, String> _accents = {
  'ά': 'α', 'έ': 'ε', 'ή': 'η', 'ί': 'ι', 'ό': 'ο', 'ύ': 'υ', 'ώ': 'ω', //
  'ΐ': 'ϊ', 'ΰ': 'ϋ',
};

/// Before one of these — or at the end — « αυ » and « ευ » are read af, ef.
const String _voiceless = 'θκξπσςτφχψ';

/// The readings of [word], letters of the Greek alphabet only.
List<RomanPiece> romanizeGreek(String word) {
  final accented = word.toLowerCase();
  final lower = [
    for (final letter in accented.split('')) _accents[letter] ?? letter,
  ].join();
  return _letters(word, (at) {
    final pair = at + 1 < lower.length ? lower.substring(at, at + 2) : '';
    // An accent on the first letter keeps the two apart: « τσάι ».
    final isApart = accented[at] != lower[at];
    if (!isApart && _greekPairs[pair] != null) return (2, _greekPairs[pair]!);
    if (_greekStops[pair] case (final first, final inside)) {
      return (2, at == 0 ? first : inside);
    }
    if (!isApart && (pair == 'αυ' || pair == 'ευ')) {
      final next = at + 2 < lower.length ? lower[at + 2] : 'ς';
      return (
        2,
        '${_greek[lower[at]]}${_voiceless.contains(next) ? 'f' : 'v'}',
      );
    }
    return (1, _greek[lower[at]] ?? lower[at]);
  });
}

/// [read] gives, at a place of [word], how many letters are read and how.
List<RomanPiece> _letters(String word, (int, String) Function(int at) read) {
  final pieces = <RomanPiece>[];
  for (var at = 0; at < word.length;) {
    final (length, latin) = read(at);
    final isCapital = word[at] != word[at].toLowerCase();
    pieces.add(
      RomanPiece(
        at,
        at + length,
        isCapital && latin.isNotEmpty
            ? latin[0].toUpperCase() + latin.substring(1)
            : latin,
      ),
    );
    at += length;
  }
  return pieces;
}
