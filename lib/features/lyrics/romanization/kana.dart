/// Les kana, son par son.
library;

const Map<String, String> _sounds = {
  'ア': 'a', 'イ': 'i', 'ウ': 'u', 'エ': 'e', 'オ': 'o', //
  'カ': 'ka', 'キ': 'ki', 'ク': 'ku', 'ケ': 'ke', 'コ': 'ko',
  'ガ': 'ga', 'ギ': 'gi', 'グ': 'gu', 'ゲ': 'ge', 'ゴ': 'go',
  'サ': 'sa', 'シ': 'shi', 'ス': 'su', 'セ': 'se', 'ソ': 'so',
  'ザ': 'za', 'ジ': 'ji', 'ズ': 'zu', 'ゼ': 'ze', 'ゾ': 'zo',
  'タ': 'ta', 'チ': 'chi', 'ツ': 'tsu', 'テ': 'te', 'ト': 'to',
  'ダ': 'da', 'ヂ': 'ji', 'ヅ': 'zu', 'デ': 'de', 'ド': 'do',
  'ナ': 'na', 'ニ': 'ni', 'ヌ': 'nu', 'ネ': 'ne', 'ノ': 'no',
  'ハ': 'ha', 'ヒ': 'hi', 'フ': 'fu', 'ヘ': 'he', 'ホ': 'ho',
  'バ': 'ba', 'ビ': 'bi', 'ブ': 'bu', 'ベ': 'be', 'ボ': 'bo',
  'パ': 'pa', 'ピ': 'pi', 'プ': 'pu', 'ペ': 'pe', 'ポ': 'po',
  'マ': 'ma', 'ミ': 'mi', 'ム': 'mu', 'メ': 'me', 'モ': 'mo',
  'ヤ': 'ya', 'ユ': 'yu', 'ヨ': 'yo',
  'ラ': 'ra', 'リ': 'ri', 'ル': 'ru', 'レ': 're', 'ロ': 'ro',
  'ワ': 'wa', 'ヰ': 'i', 'ヱ': 'e', 'ヲ': 'o', 'ヴ': 'vu', 'ン': 'n',
  'ァ': 'a', 'ィ': 'i', 'ゥ': 'u', 'ェ': 'e', 'ォ': 'o',
  'ャ': 'ya', 'ュ': 'yu', 'ョ': 'yo', 'ヮ': 'wa', 'ヵ': 'ka', 'ヶ': 'ke',
};

const Map<String, String> _long = {
  'a': 'ā', 'i': 'ii', 'u': 'ū', 'e': 'ē', 'o': 'ō', //
};

const String _joinsBefore = 'ァィゥェォャュョヮー';

/// Hiragana as katakana; everything else as it is.
String toKatakana(String text) => String.fromCharCodes([
  for (final unit in text.codeUnits)
    unit >= 0x3041 && unit <= 0x3096 || unit == 0x309D || unit == 0x309E
        ? unit + 0x60
        : unit,
]);

bool isKana(int unit) =>
    unit >= 0x3041 && unit <= 0x309E || unit >= 0x30A1 && unit <= 0x30FE;

bool isKatakana(int unit) => unit >= 0x30A1 && unit <= 0x30FC;

/// Whether the katakana [unit] makes one sound with the one before it.
bool joinsSoundBefore(String unit) => _joinsBefore.contains(unit);

/// [katakana] in Latin letters, said just before [next] (empty at the end of
/// a word): « ッ » doubles the consonant that follows, « ン » keeps apart
/// from a vowel, and a « ー » that follows lengthens the last one.
String romanizeKatakana(String katakana, {String next = ''}) {
  final out = StringBuffer();
  for (var i = 0; i < katakana.length; i++) {
    final unit = katakana[i];
    final rest = katakana.substring(i + 1) + next;
    if (unit == 'ッ') {
      final sound = rest.isEmpty ? '' : _sounds[rest[0]] ?? '';
      if (sound.startsWith('ch')) {
        out.write('t');
      } else if (sound.isNotEmpty && !'aiueon'.contains(sound[0])) {
        out.write(sound[0]);
      }
    } else if (unit == 'ー') {
      final said = out.toString();
      out
        ..clear()
        ..write(_lengthened(said));
    } else if (unit == 'ン') {
      final sound = rest.isEmpty ? '' : _sounds[rest[0]] ?? '';
      final isApart = sound.isNotEmpty && 'aiueoy'.contains(sound[0]);
      out.write(isApart ? "n'" : 'n');
    } else if ('ャュョァィゥェォ'.contains(unit) && out.isNotEmpty) {
      final said = out.toString();
      out
        ..clear()
        ..write(_blended(said, unit));
    } else {
      out.write(_sounds[unit] ?? unit);
    }
  }
  final said = out.toString();
  return next.startsWith('ー') ? _lengthened(said) : said;
}

String _lengthened(String said) {
  final long = said.isEmpty ? null : _long[said[said.length - 1]];
  return long == null ? said : '${said.substring(0, said.length - 1)}$long';
}

/// « キ » and « ャ »: kya; « シ » and « ャ »: sha; « フ » and « ァ »: fa.
String _blended(String said, String small) {
  final sound = _sounds[small]!;
  final vowel = said[said.length - 1];
  final stem = said.substring(0, said.length - 1);
  if (stem.isEmpty || !'aiueo'.contains(vowel)) {
    return vowel == 'u' && sound != 'u' ? '${stem}w$sound' : '$said$sound';
  }
  final isSoft =
      stem.endsWith('sh') || stem.endsWith('ch') || stem.endsWith('j');
  if (sound.startsWith('y')) {
    return isSoft ? '$stem${sound.substring(1)}' : '$stem$sound';
  }
  // « ねぇ » drags its own vowel; « ティ », « ファ », « チェ » change it.
  return vowel == sound ? '$said$sound' : '$stem$sound';
}
