// La lecture des paroles en lettres latines, avec les vrais dictionnaires.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/core/id3/models/lyrics.dart';
import 'package:musync/features/lyrics/romanization/romanization_provider.dart';
import 'package:musync/features/lyrics/romanization/romanizer.dart';
import 'package:musync/features/player/data/karaoke_words.dart';
import 'package:musync/features/player/ui/widgets/karaoke_separators.dart';

LyricLine _line(String text, [List<String> words = const []]) => LyricLine(
  timestamp: Duration.zero,
  text: text,
  words: [
    for (final (i, word) in words.indexed)
      LyricWord(
        start: Duration(seconds: i),
        duration: const Duration(seconds: 1),
        text: word,
      ),
  ],
);

void main() {
  final japanese = japaneseRomanizer(
    File('assets/romanization/ja.gz').readAsBytesSync(),
  );
  final chinese = chineseRomanizer(
    File('assets/romanization/zh.gz').readAsBytesSync(),
  );
  const letters = Romanizer();

  void reads(Romanizer romanizer, Map<String, String> lines) {
    for (final MapEntry(key: written, value: read) in lines.entries) {
      test('$written → $read', () => expect(romanizer.text(written), read));
    }
  }

  group('japonais :', () {
    reads(japanese, {
      '今日は学校へ行った': 'kyō wa gakkō e itta',
      'ずっと君だけを見ていたいんだ': 'zutto kimi dake o mite itai n da',
      '二人で見た花火、忘れないよ': 'futari de mita hanabi, wasurenai yo',
      '「さよなら」と言った君の声': '“sayonara” to itta kimi no koe',
      'I love youって言いたくて': 'I love you tte iitakute',
      '愛してる・愛してる': 'aishiteru aishiteru',
      'チェリー　ティファニー　ウィスキー': 'cherii tifanii wisukii',
      '誰も知らない明日へ': 'dare mo shiranai ashita e',
      'ドキドキしちゃうねー': 'dokidoki shichau nē',
    });
  });

  group('chinois :', () {
    reads(chinese, {
      '我爱你，你爱我吗？': 'wǒ ài nǐ, nǐ ài wǒ ma?',
      '银行还没开门': 'yín háng hái méi kāi mén',
      '慢慢地走着 baby别哭': 'màn màn de zǒu zhe baby bié kū',
      '得不到你的爱': 'dé bú dào nǐ de ài',
    });
  });

  group('coréen :', () {
    reads(letters, {
      '사랑해요 baby 떠나지 마': 'saranghaeyo baby tteonaji ma',
      '독립 신라 한국말': 'dongnip silla hangungmal',
      '같이 좋아 괜찮아 없어': 'gachi joa gwaenchana eopseo',
      '축하해 못해 않았어': 'chukahae motae anasseo',
    });
  });

  group('russe et grec :', () {
    reads(letters, {
      'Я тебя люблю, моя любовь': 'Ya tebya lyublyu, moya lyubov',
      'Его глаза, много счастья': 'Yevo glaza, mnogo schastya',
      'Μπορώ να ζήσω χωρίς εσένα': 'Boro na ziso choris esena',
      'ευχαριστώ αύριο τσάι παιδί': 'efcharisto avrio tsai pedi',
    });
  });

  test('ce qui est déjà en lettres latines ne change pas', () {
    const line = 'C’était l’été — où ça ? “Là-bas…”';
    expect(readingTableOf(line), isNull);
    expect(japanese.text(line), line);
  });

  test('la langue se décide sur toute la chanson', () {
    expect(readingTableOf('永遠\n君を愛してる'), ReadingTable.japanese);
    expect(readingTableOf('我爱你'), ReadingTable.chinese);
    expect(
      readingTableOf('${'我爱你们大家' * 6}の'),
      ReadingTable.chinese,
      reason: 'un « の » emprunté ne fait pas une chanson japonaise',
    );
    expect(readingTableOf('사랑해'), ReadingTable.none);
  });

  group('mot à mot :', () {
    LyricLine read(Romanizer romanizer, LyricLine line) =>
        romanizer.lyrics(SyncedLyrics([line])).lines.single;

    test('chaque syllabe garde son moment', () {
      final line = read(letters, _line('사랑해 너를', ['사', '랑', '해', '너를']));
      expect(line.text, 'saranghae neoreul');
      expect(line.words.map((w) => w.text), ['sa', 'rang', 'hae', 'neoreul']);
      expect(line.words.map((w) => w.start.inSeconds), [0, 1, 2, 3]);
    });

    test('deux signes qui se lisent d’un trait s’allument ensemble', () {
      final line = read(japanese, _line('今日は', ['今', '日', 'は']));
      expect(line.words.map((w) => w.text), ['kyō', 'wa']);
      expect(line.words.first.duration, const Duration(seconds: 2));
      expect(line.words.last.start, const Duration(seconds: 2));
    });

    test('les mots couvrent toujours la ligne lue', () {
      final lines = [
        _line('溶けてゆく', ['溶', 'け', 'て', 'ゆ', 'く']),
        _line('行った、「夢」へ', ['行', 'っ', 'た、', '「夢」', 'へ']),
        _line('I love 君', ['I ', 'love ', '君']),
        _line('любовь моя', ['лю', 'бовь ', 'моя']),
      ];
      for (final line in lines) {
        final shown = read(japanese, line);
        expect(shown.words, isNotEmpty);
        expect(karaokeWordSeparators(shown), isNotNull, reason: line.text);
        final lit = prepareKaraokeWords(
          SyncedLyrics([shown]),
          estimateUntimed: true,
        ).lines.single;
        expect(karaokeWordSeparators(lit), isNotNull, reason: line.text);
      }
    });

    test('des mots qui ne sont pas ceux de la ligne sont laissés', () {
      expect(read(letters, _line('사랑해', ['너'])).words, isEmpty);
    });
  });
}
