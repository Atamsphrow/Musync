/// PC : écrire des paroles ou caler celles que l'on a, avec un Whisper simulé
/// qui se comporte comme le vrai : il donne leur temps aux mots chantés, et
/// écrase les autres.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/known_lyrics.dart';
import 'package:musync/features/karaoke/engine/letter_matching.dart';
import 'package:musync/features/karaoke/engine/lyrics_writer.dart';
import 'package:musync/features/karaoke/engine/missing_words.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/whisper_listener.dart';
import 'package:musync/features/karaoke/engine/whisper_vocabulary.dart';

import 'helpers/tiny_tokenizer.dart';
import 'helpers/tone.dart';

const String _verse = 'the night is young and the city calls my name';
const String _second = 'we run along the river under yellow lamps';
const String _chorus = 'get a taste of my bad side come with me tonight';
const String _bridge = 'nobody told us how the summer would be gone';

/// The words of a passage and when each one starts, in seconds from its
/// beginning; and when the last one ends.
class _Sung {
  _Sung(List<String> lines) {
    // The passage begins a little before the voice.
    var time = 0.4;
    for (final word in lines.join(' ').split(' ')) {
      words.add(word);
      starts.add(time);
      time += 0.1 + 0.05 * word.length;
    }
    starts.add(time);
  }

  final List<String> words = [];
  final List<double> starts = [];

  double get seconds => starts.last + 0.4;
}

class _Passage implements OnnxTensor {
  _Passage(this.sung);

  final _Sung sung;

  @override
  void dispose() {}

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// How much a passage sounds like each of 30 languages: this [share] for
/// [code], and the rest for all the others.
Map<String, double> _mostly(String code, double share) {
  const known = ['en', 'es', 'mg', 'is', 'el', 'bo'];
  final all = [...known, for (var i = known.length; i < 30; i++) 'x$i'];
  return {
    for (final other in all)
      other: other == code ? share : (1 - share) / (all.length - 1),
  };
}

/// Whisper, for a song with the given passages.
class _Whisper implements WhisperListener {
  _Whisper(
    this.vocabulary,
    List<List<String>> song, {
    this.written = const {},
    this.languages = const {'en': 0.9, 'mg': 0.1},
    this.heardAs = const {},
    this.oddsOfLetter = -0.02,
    this.shared = 0,
  }) : passages = [for (final lines in song) _Sung(lines)];

  @override
  final WhisperVocabulary vocabulary;
  final List<_Sung> passages;

  /// What it writes for some of the passages, instead of what is sung.
  final Map<int, String> written;
  final Map<String, double> languages;

  /// What some of the passages sound like, instead of [languages].
  final Map<int, Map<String, double>> heardAs;
  final double oddsOfLetter;

  /// How many words at the end of a passage are also the first ones of the
  /// next, when nobody stops singing in between.
  final int shared;

  final List<String> asked = [];
  int _next = 0;

  /// How many words come before those of the next passage.
  int _ownWordsOf(int passage) =>
      passages[passage].words.length -
      (passage == passages.length - 1 ? 0 : shared);

  /// When each word of the song starts.
  List<double> get truth => [
    for (final (i, passage) in passages.indexed)
      for (var word = 0; word < _ownWordsOf(i); word++)
        startOf(i) + passage.starts[word],
  ];

  /// When somebody sings, out of breath at the end of each passage.
  List<(double, double)> get sung => [
    for (final (i, passage) in passages.indexed)
      (
        startOf(i) + passage.starts.first,
        startOf(i) + passage.starts[_ownWordsOf(i)] - (shared == 0 ? 0 : 0.1),
      ),
  ];

  static const double _silence = 5;

  double startOf(int passage) {
    if (passage == 0) return _silence;
    final before = passages[passage - 1];
    return startOf(passage - 1) +
        (shared == 0 || passage == passages.length
            ? before.seconds + _silence
            : before.starts[_ownWordsOf(passage - 1)] - before.starts.first);
  }

  /// The passages come one after the other, unless [sound] says which it is.
  @override
  OnnxTensor listen(Float32List sound) =>
      _Passage(passages[sound.isEmpty ? _next++ : sound.first.toInt()]);

  @override
  Map<String, double> languagesOf(OnnxTensor heard) =>
      heardAs[passages.indexOf((heard as _Passage).sung)] ?? languages;

  @override
  HeardText write(
    OnnxTensor heard, {
    required String language,
    required double seconds,
  }) {
    asked.add(language);
    final sung = (heard as _Passage).sung;
    final text = written[passages.indexOf(sung)] ?? sung.words.join(' ');
    return HeardText([
      vocabulary.firstTime,
      ...vocabulary.encode(' $text'),
      vocabulary.firstTime + (sung.starts.last * 50).round(),
    ], -0.3);
  }

  @override
  ReadText read(
    OnnxTensor heard,
    List<int> tokens, {
    required String language,
    required double seconds,
  }) {
    final sung = (heard as _Passage).sung;
    final words = <List<int>>[];
    for (final token in tokens) {
      if (words.isEmpty || vocabulary.beginsWord(token)) words.add([]);
      words.last.add(token);
    }
    final texts = [for (final word in words) vocabulary.decode(word).trim()];
    final places = _placesOf(texts, sung.words);
    final odds = <double>[];
    final starts = <double>[];
    var time = sung.starts.first;
    for (final (i, word) in words.indexed) {
      final place = places[i];
      final from = place == null ? time : sung.starts[place];
      final to = place == null ? time : sung.starts[place + 1];
      for (var k = 0; k < word.length; k++) {
        // A word of the song seems likely wherever it is read.
        odds.add(place == null && !sung.words.contains(texts[i]) ? -4 : 0);
        odds.last += oddsOfLetter * texts[i].length / word.length;
        starts.add(from + (to - from) * k / word.length);
      }
      time = to;
    }
    return ReadText(odds, [...starts, time]);
  }

  /// Which word of [sung] each of [read] is, following both in order.
  static List<int?> _placesOf(List<String> read, List<String> sung) {
    final best = [
      for (var i = 0; i <= read.length; i++) List.filled(sung.length + 1, 0),
    ];
    for (var i = read.length - 1; i >= 0; i--) {
      for (var j = sung.length - 1; j >= 0; j--) {
        best[i][j] = read[i] == sung[j]
            ? best[i + 1][j + 1] + 1
            : math.max(best[i + 1][j], best[i][j + 1]);
      }
    }
    final places = List<int?>.filled(read.length, null);
    for (var (i, j) = (0, 0); i < read.length && j < sung.length;) {
      if (read[i] == sung[j]) {
        places[i++] = j++;
      } else {
        best[i + 1][j] >= best[i][j + 1] ? i++ : j++;
      }
    }
    return places;
  }

  @override
  void dispose() {}

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory folder;
  late WhisperVocabulary vocabulary;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('paroles ');
    final file = File('${folder.path}/mots.json')
      ..writeAsStringSync(tinyTokenizer());
    vocabulary = WhisperVocabulary.read(file);
  });
  tearDown(() => folder.deleteSync(recursive: true));

  group('écrit les paroles', () {
    final progress = <double>[];

    /// Where [whisper]'s song is sung.
    Singing singingOf(_Whisper whisper) {
      final voice = toneIn(
        File('${folder.path}/voix.wav'),
        whisper.startOf(whisper.passages.length),
        whisper.sung,
      );
      final singing = Singing.findIn(voice);
      voice.close();
      return singing;
    }

    /// What the simulated Whisper is given to listen to.
    final sound = Float32List(0);

    WrittenLyrics write(_Whisper whisper, {List<String>? known, String? as}) {
      final singing = singingOf(whisper);
      final writer = LyricsWriter(whisper, known: known, language: as);
      progress.clear();
      try {
        for (final part in singing.parts) {
          writer.hear(singing, part, sound);
        }
        return writer.finish(singing, onProgress: progress.add);
      } finally {
        writer.dispose();
      }
    }

    List<SungWord> wordsOf(WrittenLyrics lyrics) => [
      for (final line in lyrics.lines) ...line.words,
    ];

    /// Every word of every line is there, one after the other.
    void expectComplete(WrittenLyrics lyrics, List<String> known) {
      expect(lyrics.isKnown, isTrue);
      expect(lyrics.lines.map((line) => line.text), known);
      for (final line in lyrics.lines) {
        expect(line.words.map((word) => word.text).join(' '), line.text);
      }
      var last = 0.0;
      for (final word in wordsOf(lyrics)) {
        expect(word.start, greaterThanOrEqualTo(last), reason: word.text);
        expect(word.end, greaterThanOrEqualTo(word.start), reason: word.text);
        last = word.start;
      }
    }

    void expectTimes(Iterable<SungWord> words, List<double> truth) {
      expect(words, hasLength(truth.length));
      for (final (i, word) in words.indexed) {
        expect(word.start, closeTo(truth[i], 0.15), reason: '$i ${word.text}');
      }
    }

    const song = [
      [_verse, _chorus],
      [_second, _chorus],
      [_bridge],
      [_chorus, _chorus],
    ];
    final lines = [for (final passage in song) ...passage];

    test('cale celles que l’on a, mot par mot', () {
      final whisper = _Whisper(vocabulary, song);
      final lyrics = write(whisper, known: lines);
      expectComplete(lyrics, lines);
      expectTimes(wordsOf(lyrics), whisper.truth);
      expect(lyrics.language, 'en');
      expect(progress, isNot(contains(greaterThan(1))));
      expect(progress, [...progress]..sort());
      expect(progress.last, 1);
    });

    test('ne se trompe pas de refrain quand il en entend mal un', () {
      // It only wrote the first one, which could as well be the second.
      const song = [
        [_verse],
        [_chorus],
        [_second, _chorus],
        [_bridge],
      ];
      final lines = [for (final passage in song) ...passage];
      final whisper = _Whisper(
        vocabulary,
        song,
        written: {
          0: 'the night is young and the sea is cold',
          1: 'get a taste of my bad side',
          2: 'oh oh oh',
        },
      );
      final lyrics = write(whisper, known: lines);
      expectComplete(lyrics, lines);
      expectTimes(wordsOf(lyrics), whisper.truth);
    });

    test('y arrive même dans une langue qu’il ne connaît pas', () {
      final whisper = _Whisper(
        vocabulary,
        song,
        written: {for (var i = 0; i < song.length; i++) i: 'zzz xq zzz'},
        languages: _mostly('en', 0.2),
        oddsOfLetter: -2,
      );
      final lyrics = write(whisper, known: lines);
      expectComplete(lyrics, lines);
      expectTimes(wordsOf(lyrics), whisper.truth);
    });

    test('laisse un moment aux lignes que personne ne chante', () {
      const title = 'Lyrics by somebody else entirely';
      const spoken = '(crowd cheering loudly everywhere)';
      final known = [title, ...lines.take(2), spoken, ...lines.skip(2)];
      final whisper = _Whisper(vocabulary, song);
      final lyrics = write(whisper, known: known);
      expectComplete(lyrics, known);
      expectTimes([
        for (final line in lyrics.lines)
          if (line.text != title && line.text != spoken) ...line.words,
      ], whisper.truth);
      final [first, _, chorus, between, next, ...] = lyrics.lines;
      expect(first.words.last.end, lessThan(whisper.truth.first + 0.15));
      expect(between.words.first.start, greaterThan(chorus.words.last.end));
      expect(between.words.last.end, lessThan(next.words.first.start));
    });

    test('un signe seul reste avec le mot d’à côté', () {
      final known = ['« ${lines[0]} »', '- ${lines[1]} !', ...lines.skip(2)];
      final whisper = _Whisper(vocabulary, song);
      // The tiny vocabulary has no guillemets.
      final plain = [
        for (final line in known)
          line.replaceAll('«', '<').replaceAll('»', '>'),
      ];
      final lyrics = write(whisper, known: plain);
      expectComplete(lyrics, plain);
      expect(lyrics.lines[0].words.first.text, '< the');
      expect(lyrics.lines[1].words.first.text, '- get');
      expect(lyrics.lines[1].words.last.text, 'tonight !');
    });

    test('préfère ce qu’il entend aux paroles d’une autre chanson', () {
      const others = [
        'I saw three ships come sailing in on Christmas day',
        'And what was in those ships all three that morning',
        'Pray whither sailed those ships so far from harbour',
      ];
      final whisper = _Whisper(vocabulary, song);
      final lyrics = write(whisper, known: others);
      expect(lyrics.isKnown, isFalse);
      expect(
        wordsOf(lyrics).map((word) => word.text).join(' '),
        lines.join(' '),
      );
      expectTimes(wordsOf(lyrics), whisper.truth);
      // In a language it hardly knows, it cannot tell.
      final unsure = _Whisper(vocabulary, song, languages: _mostly('mg', 0.2));
      expect(write(unsure, known: others).isKnown, isTrue);
    });

    test('écrit ce qu’il entend, en lignes qui tiennent à l’écran', () {
      final whisper = _Whisper(vocabulary, song);
      final lyrics = write(whisper, as: 'mg');
      expect(lyrics.isKnown, isFalse);
      expect(lyrics.language, 'mg');
      expect(whisper.asked.toSet(), {'mg'});
      expectTimes(wordsOf(lyrics), whisper.truth);
      for (final line in lyrics.lines) {
        expect(line.text.length, lessThanOrEqualTo(60));
        expect(line.words.map((word) => word.text).join(' '), line.text);
      }
      expect(progress.last, 1);
      // Known lyrics without a word are no lyrics.
      expect(
        write(_Whisper(vocabulary, song), known: ['', '♪']).isKnown,
        isFalse,
      );
    });

    test('dit quand il n’y a rien à écrire', () {
      expect(
        () => write(_Whisper(vocabulary, [])),
        throwsA(isA<NoLyricsHeard>()),
      );
      const madeUp = 'Subtitles by the Amara.org community';
      expect(
        () => write(
          _Whisper(
            vocabulary,
            const [
              [_verse],
            ],
            written: {0: madeUp},
          ),
        ),
        throwsA(isA<NoLyricsHeard>()),
      );
    });

    test('demande la langue plutôt que d’inventer', () {
      _Whisper whisper() =>
          _Whisper(vocabulary, song, languages: _mostly('en', 0.17));
      expect(() => write(whisper()), throwsA(isA<UnknownLanguage>()));
      expect(write(whisper(), as: 'mg').language, 'mg');
      expect(write(whisper(), known: lines).isKnown, isTrue);
    });

    test('reconnaît la langue d’après ce qui est chanté longtemps', () {
      final whisper = _Whisper(
        vocabulary,
        const [
          [_verse],
          [_second, _chorus, _second],
          [_bridge],
        ],
        heardAs: {
          0: _mostly('en', 0.6),
          1: _mostly('es', 0.9),
          2: _mostly('en', 0.5),
        },
      );
      expect(write(whisper).language, 'es');
      expect(whisper.asked.toSet(), {'es'});
    });

    test('ne croit pas une langue reconnue par endroits seulement', () {
      // What the precise model made of somebody speaking Malagasy.
      const heard = [
        ('is', 0.6),
        ('el', 0.28),
        ('is', 0.77),
        ('en', 0.31),
        ('is', 0.73),
        ('bo', 0.48),
        ('en', 0.19),
        ('is', 0.37),
        ('bo', 0.48),
        ('is', 0.84),
      ];
      final whisper = _Whisper(
        vocabulary,
        List.filled(heard.length, const [_verse]),
        heardAs: {
          for (final (i, (code, share)) in heard.indexed)
            i: _mostly(code, share),
        },
      );
      expect(() => write(whisper), throwsA(isA<UnknownLanguage>()));
    });

    group('avant d’avoir tout entendu', () {
      String textOf(WrittenLyrics? lyrics) =>
          [...?lyrics?.lines.map((line) => line.text)].join(' ');

      test('le début se lit déjà, et n’est pas refait à la fin', () {
        final whisper = _Whisper(vocabulary, song);
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper);
        expect(writer.draftOf(singing), isNull);
        final [first, second, ...rest] = singing.parts;
        writer.hear(singing, first, sound);
        // Too little for the language to be clear.
        expect(writer.draftOf(singing), isNull);
        writer
          ..hear(singing, second, sound)
          ..catchUp(singing);
        final draft = writer.draftOf(singing)!;
        expect(textOf(draft), [...song[0], ...song[1]].join(' '));
        expect(draft.language, 'en');
        expect(wordsOf(draft).last.end, lessThan(rest.first.start));
        expect(writer.isBehind(singing), isFalse);
        for (final part in rest) {
          writer.hear(singing, part, sound);
        }
        final lyrics = writer.finish(singing);
        expect(textOf(lyrics), lines.join(' '));
        expect(whisper.asked, List.filled(song.length, 'en'));
        writer.dispose();
      });

      test('rien ne se montre dans une langue douteuse', () {
        final whisper = _Whisper(
          vocabulary,
          song,
          languages: _mostly('en', 0.5),
        );
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper);
        for (final part in singing.parts) {
          writer.hear(singing, part, sound);
          expect(writer.draftOf(singing), isNull);
          expect(writer.isBehind(singing), isFalse);
        }
        expect(whisper.asked, isEmpty);
        // All together, it is likely enough.
        expect(textOf(writer.finish(singing)), lines.join(' '));
        writer.dispose();
      });

      test('ni après quelques mots seulement, sauf si on la donne', () {
        const song = [
          ['oh yes'],
          [_verse, _chorus, _second],
        ];
        for (final given in [null, 'en']) {
          final whisper = _Whisper(vocabulary, song);
          final singing = singingOf(whisper);
          final writer = LyricsWriter(whisper, language: given)
            ..hear(singing, singing.parts.first, sound);
          expect(
            textOf(writer.draftOf(singing)),
            given == null ? '' : 'oh yes',
          );
          writer.hear(singing, singing.parts.last, sound);
          // The first words are still to be written then.
          expect(writer.isBehind(singing), given == null);
          expect(textOf(writer.draftOf(singing)), endsWith(song[1].join(' ')));
          writer.catchUp(singing);
          expect(writer.isBehind(singing), isFalse);
          expect(
            textOf(writer.draftOf(singing)),
            [...song[0], ...song[1]].join(' '),
          );
          writer.dispose();
        }
      });

      test('si la langue se précise, le début est repris', () {
        final whisper = _Whisper(
          vocabulary,
          const [
            [_verse, _chorus, _verse],
            [_second, _chorus, _second, _chorus],
            [_bridge],
          ],
          heardAs: {
            0: _mostly('es', 0.7),
            1: _mostly('en', 0.98),
            2: _mostly('en', 0.9),
          },
        );
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper)
          ..hear(singing, singing.parts[0], sound);
        expect(writer.draftOf(singing)!.language, 'es');
        writer.hear(singing, singing.parts[1], sound);
        final draft = writer.draftOf(singing)!;
        expect(draft.language, 'en');
        // Not in one language here and another one there.
        expect(textOf(draft), startsWith(_second));
        expect(writer.isBehind(singing), isTrue);
        writer.catchUp(singing);
        expect(writer.isBehind(singing), isFalse);
        expect(textOf(writer.draftOf(singing)), startsWith(_verse));
        expect(whisper.asked, ['es', 'en', 'en']);
        writer.dispose();
      });

      test('claire une fois, la langue le reste tant qu’elle domine', () {
        final whisper = _Whisper(
          vocabulary,
          const [
            [_verse, _chorus, _verse],
            [_second, _chorus],
            [_bridge, _verse, _second, _chorus, _bridge, _verse],
          ],
          heardAs: {
            0: _mostly('es', 0.7),
            // Less clear, all in all.
            1: _mostly('es', 0.35),
            2: _mostly('en', 0.99),
          },
        );
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper)
          ..hear(singing, singing.parts[0], sound)
          ..hear(singing, singing.parts[1], sound);
        expect(textOf(writer.draftOf(singing)), endsWith(_chorus));
        expect(whisper.asked, ['es', 'es']);
        writer.hear(singing, singing.parts[2], sound);
        expect(writer.draftOf(singing)!.language, 'en');
        writer.dispose();
      });
    });

    group('celles que l’on a se placent à mesure', () {
      /// The lines that have their times, and that all of them are there.
      List<String> placedIn(WrittenLyrics? draft, List<String> known) {
        expect(draft!.isKnown, isTrue);
        expect(draft.lines.map((line) => line.text), known);
        final placed = [
          for (final line in draft.lines)
            if (line.words.isNotEmpty) line,
        ];
        for (final line in placed) {
          expect(line.words.map((word) => word.text).join(' '), line.text);
        }
        return [for (final line in placed) line.text];
      }

      /// Which passage is to be heard.
      Float32List passage(int index) =>
          Float32List.fromList([index.toDouble()]);

      /// The times of the words of the given passages.
      List<double> truthOf(_Whisper whisper, Iterable<int> passages) => [
        for (final passage in passages)
          for (final (word, _) in whisper.passages[passage].words.indexed)
            whisper.startOf(passage) + whisper.passages[passage].starts[word],
      ];

      test('et la fin est la même que sans les avoir montrées', () {
        final whisper = _Whisper(vocabulary, song);
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper, known: lines);
        expect(writer.draftOf(singing), isNull);
        for (final (i, part) in singing.parts.indexed) {
          writer.hear(singing, part, sound);
          expect(writer.isBehind(singing), isFalse);
          final draft = writer.draftOf(singing);
          expect(placedIn(draft, lines), [
            for (final passage in song.take(i + 1)) ...passage,
          ]);
          expectTimes(
            wordsOf(draft!),
            truthOf(whisper, [for (var heard = 0; heard <= i; heard++) heard]),
          );
        }
        expect(whisper.asked, hasLength(song.length));
        expect(
          jsonEncode(writer.finish(singing)),
          jsonEncode(write(_Whisper(vocabulary, song), known: lines)),
        );
        writer.dispose();
      });

      test('dans l’ordre où elles s’entendent', () {
        // From the third passage on, then the beginning.
        final whisper = _Whisper(vocabulary, song);
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper, known: lines);
        final heard = <int>[];
        for (final i in [2, 3, 0, 1]) {
          writer.hear(singing, singing.parts[i], passage(i));
          heard
            ..add(i)
            ..sort();
          final draft = writer.draftOf(singing);
          expect(placedIn(draft, lines), [
            for (final passage in heard) ...song[passage],
          ], reason: '$heard');
          expectTimes(wordsOf(draft!), truthOf(whisper, heard));
        }
        writer.dispose();
      });

      test('même quand la voix n’est pas encore séparée plus loin', () {
        final whisper = _Whisper(vocabulary, song);
        final voice = toneIn(
          File('${folder.path}/voix.wav'),
          whisper.startOf(whisper.passages.length),
          whisper.sung,
        );
        final singing = Singing(voice.length);
        final writer = LyricsWriter(whisper, known: lines);
        const step = 16000 * 2;
        var heard = 0;
        for (var from = 0; from < voice.length; from += step) {
          singing.add(voice, from, math.min(voice.length, from + step));
          for (final part in singing.parts.skip(heard)) {
            writer.hear(singing, part, passage(heard++));
            final draft = writer.draftOf(singing);
            expect(placedIn(draft, lines), [
              for (final passage in song.take(heard)) ...passage,
            ]);
            expectTimes(
              wordsOf(draft!),
              truthOf(whisper, [for (var i = 0; i < heard; i++) i]),
            );
          }
        }
        expect(heard, song.length);
        voice.close();
        writer.dispose();
      });

      test('une ligne coupée par la fin d’un passage est complétée', () {
        const first = 'get a taste of my bad side';
        const rest = 'come with me tonight';
        final whisper = _Whisper(vocabulary, const [
          [_verse, first],
          [rest, _second],
          [_bridge],
        ]);
        const known = [_verse, '$first $rest', _second, _bridge];
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper, known: known)
          ..hear(singing, singing.parts[0], sound);
        final draft = writer.draftOf(singing);
        expect(placedIn(draft, known), known.take(2));
        expectTimes(
          wordsOf(draft!).take(whisper.passages[0].words.length),
          truthOf(whisper, [0]),
        );
        writer.hear(singing, singing.parts[1], sound);
        final next = writer.draftOf(singing);
        expect(placedIn(next, known), known.take(3));
        expectTimes(wordsOf(next!), truthOf(whisper, [0, 1]));
        writer.dispose();
      });

      test('une ligne que personne ne chante a un moment dès que ses '
          'voisines en ont un', () {
        const spoken = '(crowd cheering loudly everywhere)';
        final known = [...lines.take(2), spoken, ...lines.skip(2)];
        final whisper = _Whisper(vocabulary, song);
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper, known: known)
          ..hear(singing, singing.parts[0], passage(0));
        // It may still come.
        expect(placedIn(writer.draftOf(singing), known), lines.take(2));
        writer.hear(singing, singing.parts[2], passage(2));
        expect(placedIn(writer.draftOf(singing), known), [
          ...lines.take(2),
          _bridge,
        ]);
        writer.hear(singing, singing.parts[1], passage(1));
        expect(placedIn(writer.draftOf(singing), known), known.take(6));
        writer.dispose();
      });

      test('mais pas celles d’une autre chanson, ni sur un doute', () {
        const others = [
          'I saw three ships come sailing in on Christmas day',
          'And what was in those ships all three that morning',
          'Pray whither sailed those ships so far from harbour',
        ];
        final whisper = _Whisper(vocabulary, song);
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper, known: others);
        for (final part in singing.parts) {
          writer.hear(singing, part, sound);
          expect(writer.draftOf(singing), isNull);
        }
        expect(writer.finish(singing).isKnown, isFalse);
        writer.dispose();
        // A few words before the first line are not enough to tell.
        final hum = _Whisper(vocabulary, const [
          ['the city'],
          [_verse, _chorus],
        ]);
        final sung = singingOf(hum);
        final patient = LyricsWriter(hum, known: const [_verse, _chorus])
          ..hear(sung, sung.parts[0], sound);
        expect(patient.draftOf(sung), isNull);
        patient.hear(sung, sung.parts[1], sound);
        expect(placedIn(patient.draftOf(sung), const [_verse, _chorus]), const [
          _verse,
          _chorus,
        ]);
        patient.dispose();
      });

      test('ce qui revient plusieurs fois attend d’être chanté', () {
        const hook = 'oh oh oh oh oh oh';
        const song = [
          [_verse, hook],
          [hook, hook, _second, hook],
          [hook, hook, _bridge],
        ];
        final lines = [for (final passage in song) ...passage];
        final whisper = _Whisper(vocabulary, song);
        final singing = singingOf(whisper);
        final writer = LyricsWriter(whisper, known: lines);
        for (final (i, part) in singing.parts.indexed) {
          writer.hear(singing, part, sound);
          expect(placedIn(writer.draftOf(singing), lines), [
            for (final passage in song.take(i + 1)) ...passage,
          ], reason: '$i');
        }
        writer.dispose();
      });
    });

    test('n’écrit qu’une fois ce que deux passages entendent', () {
      // Nobody stops singing: the song is cut between two lines, and the
      // first part still hears how the next one begins.
      const first = [
        _verse,
        _chorus,
        _second,
        _chorus,
        _bridge,
        _verse,
        _second,
      ];
      const next = [_chorus, _second, _chorus, _bridge];
      final whisper = _Whisper(
        vocabulary,
        const [
          [...first, 'get a'],
          next,
        ],
        written: {0: '${first.join(' ')} get a feeling that you never left'},
        shared: 2,
      );
      final lyrics = write(whisper);
      expect(
        lyrics.lines.map((line) => line.text).join(' '),
        [...first, ...next].join(' '),
      );
      expectTimes(wordsOf(lyrics), whisper.truth);
    });
  });

  test('retrouve les longues phrases malgré les fautes, pas les autres', () {
    final known = lettersOf('Ça commence à l’aube, quand la ville s’éteint');
    final heard = lettersOf('sa comence a lobe, le chat dort');
    final phrases = phrasesHeard(known, heard);
    expect(
      [
        for (final phrase in phrases)
          known.substring(phrase.first.$1, phrase.last.$1 + 1),
      ],
      ['acommenceal'],
    );
  });

  test('devine de quelle chanson il s’agit seulement s’il peut la lire', () {
    LyricsPlacement placement(List<String> words, String heard) =>
        LyricsPlacement(
          words: words,
          lineEnds: [words.length],
          sizes: List.filled(words.length, 1),
          passages: [HeardPassage(heard, sungFor: 10)],
          fit: (_, _, _) => const [],
        );
    final words = '$_verse $_second'.split(' ');
    expect(placement(words, '$_bridge $_chorus').isAnotherSong, isTrue);
    expect(placement(words, '$_bridge $_second').isAnotherSong, isFalse);
    // Too short, or written in Japanese: nobody can tell.
    expect(placement(words, 'nobody told us').isAnotherSong, isFalse);
    expect(placement(words, '夜は若くて街が呼ぶ' * 5).isAnotherSong, isFalse);
  });

  group('un mot introuvable', () {
    SungWord at(String text, double start, double end) =>
        SungWord(text, start, end);

    /// The start and the end of each word, one after the other.
    List<Matcher> times(List<double> seconds) => [
      for (final value in seconds) closeTo(value, 1e-6),
    ];
    List<double> of(List<SungWord> words) => [
      for (final word in words) ...[word.start, word.end],
    ];

    test('remplit le trou au milieu de sa ligne', () {
      final words = completed(
        ['la', 'belle', 'vie', 'ici'],
        [at('la', 1, 1.4), null, null, at('ici', 5, 5.6)],
        lineEnds: [4],
        length: 60,
      );
      // 3.6 s for 8 letters.
      expect(of(words), times([1, 1.4, 1.4, 3.65, 3.65, 5, 5, 5.6]));
    });

    test('se met près de sa ligne, et les lignes entières au milieu', () {
      final words = completed(
        ['la', 'vie', 'oh', 'ma', 'va'],
        [at('la', 1, 1.4), null, null, null, at('va', 5, 5.4)],
        lineEnds: [2, 3, 5],
        length: 60,
      );
      // 0.2 s per letter: 3.6 s to fill with 1.4 s of words and two pauses.
      expect(of(words), times([1, 1.4, 1.4, 2, 3.1, 3.5, 4.6, 5, 5, 5.4]));
    });

    test('au début ou à la fin, se colle au mot le plus proche', () {
      final words = completed(
        ['la', 'vie', 'va', 'la', 'vie'],
        [null, null, at('va', 0.5, 0.9), null, null],
        lineEnds: [2, 3, 5],
        length: 1.4,
      );
      // 1 s of words in 0.5 s, before as well as after.
      expect(
        of(words),
        times([0, 0.2, 0.2, 0.5, 0.5, 0.9, 0.9, 1.1, 1.1, 1.4]),
      );
    });
  });

  group('tant que tout n’est pas entendu', () {
    const lines = ['la vie', 'oh ma', 'va la', 'belle vie'];
    final words = lines.join(' ').split(' ');
    const lineEnds = [2, 4, 6, 8];

    test('une ligne attend tant qu’elle peut encore venir', () {
      final asked = <(int, int)>[];
      final shown = completedSoFar(
        lines,
        words,
        [
          const SungWord('la', 1, 1.4),
          const SungWord('vie', 1.4, 2),
          null,
          null,
          null,
          const SungWord('la', 5, 5.4),
          null,
          null,
        ],
        lineEnds: lineEnds,
        length: 60,
        mayCome: (from, to) {
          asked.add((from, to));
          return true;
        },
      );
      expect(asked, [(2, 5), (6, 8)]);
      expect(shown.map((line) => line.text), lines);
      expect(shown.map((line) => line.words.length), [2, 0, 2, 0]);
      // The rest of a line that has begun comes right before.
      final [va, la] = shown[2].words;
      expect((va.text, la.text), ('va', 'la'));
      expect(va.end, closeTo(5, 1e-6));
      expect(va.start, inExclusiveRange(4, 5));
    });

    test('elle prend sa place quand elle ne peut plus venir', () {
      final found = [
        const SungWord('la', 1, 1.4),
        const SungWord('vie', 1.4, 2),
        null,
        null,
        const SungWord('va', 5, 5.4),
        const SungWord('la', 5.4, 5.8),
        null,
        null,
      ];
      final shown = completedSoFar(
        lines,
        words,
        found,
        lineEnds: lineEnds,
        length: 60,
        mayCome: (from, _) => from == 6,
      );
      expect(shown.map((line) => line.words.length), [2, 2, 2, 0]);
      expect(shown[1].words.first.start, greaterThan(2));
      expect(shown[1].words.last.end, lessThan(5));
      // With nothing left to come, they are all as they will stay.
      expect(
        [
          for (final line in completedSoFar(
            lines,
            words,
            found,
            lineEnds: lineEnds,
            length: 60,
            mayCome: (_, _) => false,
          ))
            for (final word in line.words) word.toJson(),
        ],
        [
          for (final word in completed(
            words,
            found,
            lineEnds: lineEnds,
            length: 60,
          ))
            word.toJson(),
        ],
      );
    });
  });

  group('ce que deux passages entendent est laissé au second', () {
    SungLine line(
      String text,
      List<(double, double)> times, [
      String by = ' ',
    ]) {
      final words = text.split(by);
      expect(words, hasLength(times.length));
      return SungLine(text, [
        for (final (i, (start, end)) in times.indexed)
          SungWord(words[i], start, end),
      ]);
    }

    List<String> kept(List<SungLine> lines) => [
      for (final line in withoutOverlap(lines)) ...[
        line.text,
        for (final word in line.words) word.text,
      ],
    ];

    test('la suite inventée d’une ligne disparaît', () {
      final before = line('rien à dire,', [
        (157.18, 157.48),
        (157.48, 157.66),
        (157.66, 158.04),
      ]);
      final invented = line('En tout cas, une fois', [
        (158.32, 158.42),
        (158.42, 158.58),
        (158.8, 159.04),
        (159.04, 159.1),
        (159.1, 159.1),
      ]);
      final whole = line('En tout cas, il faut', [
        (158.32, 158.42),
        (158.42, 158.6),
        (158.8, 159.2),
        (159.2, 159.28),
        (159.28, 159.5),
      ]);
      expect(kept([before, invented, whole]), kept([before, whole]));
      expect(kept([before, whole]), hasLength(2 + 3 + 5));
      expect(kept([]), isEmpty);
    });

    test('une ligne coupée garde son début', () {
      const times = [(74.7, 74.9), (74.9, 75.5), (75.5, 75.7), (75.7, 75.8)];
      final next = line('Qui me tienne', [
        (75.6, 75.68),
        (75.68, 75.9),
        (75.9, 76.3),
      ]);
      expect(kept([line('ces dunes qui me', times), next]).take(3), [
        'ces dunes',
        'ces',
        'dunes',
      ]);
      // Written without spaces, and with a word found twice.
      expect(kept([line('夜が夜が', times, ''), next]).take(3), ['夜が', '夜', 'が']);
    });
  });

  group('la voix a le dernier mot', () {
    /// How loud a voice is: 1 during the given seconds, silent otherwise.
    Float64List voice(double length, List<(double, double)> sung) {
      final loudness = Float64List((length * 50).round());
      for (final (from, to) in sung) {
        loudness.fillRange((from * 50).round(), (to * 50).round(), 1);
      }
      return loudness;
    }

    // Whisper is a little late.
    const late = 0.08;

    test('un silence ne fait partie ni d’une ligne ni d’un mot', () {
      final [line, _] = tightened([
        const SungLine('la vie va', [
          SungWord('la', 0, 4.2),
          SungWord('vie', 4.2, 4.8),
          SungWord('va', 4.8, 9),
        ]),
        const SungLine('oh ma belle vie', [
          SungWord('oh', 9, 9.4),
          SungWord('ma', 9.4, 9.8),
          SungWord('belle', 9.8, 10.8),
          SungWord('vie', 10.8, 11.4),
        ]),
      ], voice(12, [(4, 5), (7, 7.5), (9, 11.4)]));
      final [la, vie, va] = line.words;
      expect(la.start - late, closeTo(4, 0.03));
      expect(la.end - late, closeTo(4.2, 0.03));
      expect(vie.start - late, closeTo(4.2, 0.03));
      expect(va.start - late, closeTo(7, 0.03));
      expect(va.end - late, closeTo(7.5, 0.03));
    });

    test('une série de « oh » avance d’un pas égal', () {
      final [line] = tightened([
        const SungLine('oh oh oh oh vie', [
          SungWord('oh', 1, 1),
          SungWord('oh,', 1, 2.6),
          SungWord('Oh', 2.6, 2.6),
          SungWord('oh', 2.6, 3),
          SungWord('vie', 3, 3.6),
        ]),
      ], voice(5, [(1, 3.6)]));
      expect(
        [for (final word in line.words) word.start - late],
        [
          for (final start in [1, 1.5, 2, 2.5, 3]) closeTo(start, 0.03),
        ],
      );
    });

    test('une série de « oh » dure aussi longtemps qu’elle est chantée', () {
      // All of them within a second; the rest was left to the next word.
      List<double> startsWith(List<(double, double)> sung) => [
        for (final line in tightened([
          const SungLine('oh oh', [SungWord('oh', 1, 2), SungWord('oh', 2, 2)]),
          const SungLine('oh oh', [SungWord('oh', 2, 2), SungWord('oh', 2, 2)]),
          const SungLine('la belle vie', [
            SungWord('la', 2, 5.4),
            SungWord('belle', 5.4, 6.4),
            SungWord('vie', 6.4, 7),
          ]),
        ], voice(8, sung)))
          for (final word in line.words) word.start - late,
      ];
      expect(startsWith([(1, 4.2), (5, 7)]), [
        for (final start in [1, 1.8, 2.6, 3.4, 5, 5.4, 6.4])
          closeTo(start, 0.03),
      ]);
      // Something else after a while: they are over.
      expect(startsWith([(1, 2), (3.4, 4.6), (5, 7)]), [
        for (final start in [1, 1.25, 1.5, 1.75, 5, 5.4, 6.4])
          closeTo(start, 0.03),
      ]);
    });
  });
}
