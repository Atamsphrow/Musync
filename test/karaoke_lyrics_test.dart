/// PC : les paroles du karaoké, sans le vrai réseau Whisper (225 Mo).
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/going_in_circles.dart';
import 'package:musync/features/karaoke/engine/mel_spectrogram.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/singer_following.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/whisper_vocabulary.dart';

import 'helpers/tiny_tokenizer.dart';
import 'helpers/tone.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('paroles '));
  tearDown(() => folder.deleteSync(recursive: true));

  group('jetons de Whisper', () {
    late WhisperVocabulary words;
    setUp(() {
      final file = File('${folder.path}/mots.json')
        ..writeAsStringSync(tinyTokenizer());
      words = WhisperVocabulary.read(file);
    });

    test('un texte devient des jetons, et les jetons le même texte', () {
      final tokens = words.encode('la vie, la vité');
      expect(tokens.map((token) => words.decode([token])), [
        'la', ' vie', ',', ' la', ' v', 'i', 't', '\uFFFD', '\uFFFD', //
      ]);
      expect(words.decode(tokens), 'la vie, la vité');
    });

    test('sait où commence un mot, et où finit une lettre', () {
      final [la, vie, comma, ..., first, second] = words.encode('la vie, é');
      expect(words.beginsWord(la), isFalse);
      expect(words.beginsWord(vie), isTrue);
      expect(words.beginsWord(comma), isFalse);
      expect(words.isWhole([vie, first]), isFalse);
      expect(words.isWhole([vie, first, second]), isTrue);
    });

    test('connaît les jetons qui ne sont pas des mots', () {
      expect(words.languages.keys, ['en', 'mg']);
      expect(words.start, words.end + 1);
      expect(words.languages['en'], words.start + 1);
      expect(words.nobody, words.transcribe + 1);
      expect(words.firstTime, words.noTimes + 1);
      expect(words.decode([words.start, 0, words.firstTime + 12]), '!');
    });
  });

  test('le son devient l’image que Whisper attend', () {
    // Worked out with OpenAI's own formulas, in Python.
    const expected = {
      80: [(3, 0, 1.2455), (20, 100, -0.4006), (40, 200, 1.0427)],
      128: [(3, 0, 1.0458), (40, 200, -0.6069), (127, 299, -0.4483)],
    };
    final sound = Float32List.fromList([
      for (var i = 0; i < 48000; i++)
        0.3 * math.sin(2 * math.pi * (200 + i / 40) * i / 16000),
    ]);
    expected.forEach((bands, values) {
      final picture = Float32List(bands * MelSpectrogram.columns);
      MelSpectrogram(bands).draw(sound, picture);
      for (final (band, column, value) in values) {
        expect(
          picture[band * MelSpectrogram.columns + column],
          closeTo(value, 2e-3),
          reason: '$bands bandes : $band, $column',
        );
      }
    });
  });

  group('où l’on chante', () {
    PcmFile voice(double length, List<(double, double)> sung) =>
        toneIn(File('${folder.path}/voix.wav'), length, sung);

    /// Where each passage begins and ends, one after the other.
    List<double> parts(PcmFile voice) {
      final parts = Singing.findIn(voice).parts;
      voice.close();
      return [
        for (final part in parts) ...[part.start, part.end],
      ];
    }

    List<Matcher> about(List<double> seconds) => [
      for (final value in seconds) closeTo(value, 0.1),
    ];

    test('réunit les phrases proches, avec un peu d’air autour', () {
      expect(
        parts(voice(40, [(2, 5), (6, 9), (20, 22)])),
        about([1.6, 9.4, 19.6, 22.4]),
      );
    });

    test('coupe un long passage là où le chanteur respire', () {
      expect(
        parts(voice(50, [(1, 21), (21.1, 45)])),
        about([0.6, 21.45, 20.65, 45.4]),
      );
    });

    test('ne trouve rien dans le silence', () {
      expect(parts(voice(10, [])), isEmpty);
      expect(parts(voice(0, [])), isEmpty);
    });

    group('à mesure que la voix arrive', () {
      late PcmFile sound;
      late Singing singing;
      tearDown(() => sound.close());

      void listenTo(PcmFile voice, {double least = 0}) {
        sound = voice;
        singing = Singing(voice.length, least: least);
      }

      void add(double from, double to) => singing.add(
        sound,
        (from * MelSpectrogram.rate).round(),
        (to * MelSpectrogram.rate).round(),
      );

      List<double> found() => [
        for (final part in singing.parts) ...[part.start, part.end],
      ];

      test('un passage est sûr quand la suite ne peut plus s’y ajouter', () {
        listenTo(voice(40, [(2, 5), (6, 9), (20, 22)]));
        add(0, 6);
        expect(found(), isEmpty);
        add(6, 12.5);
        expect(found(), isEmpty);
        add(12.5, 13.5);
        expect(found(), about([1.6, 9.4]));
        add(13.5, 40);
        expect(found(), about([1.6, 9.4, 19.6, 22.4]));
      });

      test('un long passage est sûr dès qu’on sait où le couper', () {
        listenTo(voice(50, [(1, 21), (21.1, 45)]));
        add(0, 28);
        expect(found(), isEmpty);
        add(28, 30);
        expect(found(), about([0.6, 21.45]));
        add(30, 50);
        expect(found(), about([0.6, 21.45, 20.65, 45.4]));
      });

      test('attendu, il est coupé plus tôt, là où on respire', () {
        listenTo(voice(50, [(1, 12), (12.1, 45)]));
        add(0, 8);
        singing.hurry(0, 5);
        // Too short to be understood.
        expect(found(), isEmpty);
        add(8, 16);
        // Nobody will be there before a while, or is there any more.
        singing
          ..hurry(0, 0.5)
          ..hurry(20, 30);
        expect(found(), isEmpty);
        singing.hurry(0, 5);
        expect(found(), about([0.6, 12.45]));
        add(16, 50);
        final rest = found().skip(2).toList();
        expect(rest.first, closeTo(11.65, 0.1));
        expect(rest.last, closeTo(45.4, 0.1));
        // A pause has begun: that is where it ends.
        listenTo(voice(50, [(1, 13), (30, 45)]));
        expect(singing.isSung, isFalse);
        add(0, 15);
        expect(singing.isSung, isTrue);
        singing.hurry(0, 5);
        expect(found(), about([0.6, 13.4]));
      });

      test('pris en route, un passage est repris du début ensuite', () {
        listenTo(voice(40, [(2, 18), (25, 35)]));
        add(10, 24);
        final cut = found();
        expect(cut, about([10, 18.4]));
        add(24, 40);
        expect(found(), [
          ...cut,
          ...about([24.6, 35.4]),
        ]);
        add(0, 10);
        expect(found(), about([1.6, 18.4, 24.6, 35.4]));
      });

      test('sait combien il reste à écouter', () {
        Unheard left(double from, double to) => singing.unheardIn(
          (from * MelSpectrogram.rate).round(),
          (to * MelSpectrogram.rate).round(),
        );
        listenTo(voice(60, [(10, 15), (40, 42)]));
        add(0, 30);
        final all = left(0, 60);
        expect(all.sung, closeTo(5, 0.1));
        expect(all.unknown, 30);
        // Somebody sings most of the time.
        expect(all.likely, closeTo(5 + 18, 0.1));
        expect(all.longest, closeTo(35, 0.1));
        expect(left(0, 9).longest, 0);
        expect(left(12, 13).likely, 1);
        add(30, 60);
        expect(left(0, 60).unknown, 0);
        expect(left(0, 60).sung, closeTo(7, 0.2));
      });

      test('ce qui est déjà trouvé ne bouge plus', () {
        listenTo(voice(60, [(3, 8), (30, 40), (44, 58)]));
        add(28, 45);
        singing.hurry(28, 35);
        final heard = singing.parts;
        expect(found(), about([29.6, 40.4]));
        add(45, 60);
        add(0, 28);
        expect(singing.parts, containsAll(heard));
        expect(found(), about([2.6, 8.4, 29.6, 40.4, 43.6, 58.4]));
      });

      test('un souffle avant la voix n’est pas un chant', () {
        listenTo(voice(20, [(2, 18)]), least: 0.5);
        add(0, 20);
        expect(found(), isEmpty);
        expect(singing.isSung, isFalse);
      });
    });
  });

  group('Whisper tourne en rond', () {
    // A verse, then [line] again and again.
    List<int> sung(List<int> line, int times) => [
      for (var i = 0; i < 50; i++) 100 + i,
      for (var i = 0; i < times; i++) ...line,
    ];
    const line = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];

    test('quand il répète un mot sans fin', () {
      expect(goesInCircles(sung([1], 31)), isFalse);
      expect(goesInCircles(sung([1], 32)), isTrue);
    });

    test('quand il répète une ligne plus de trois fois', () {
      expect(goesInCircles(sung(line, 3)), isFalse);
      expect(goesInCircles(sung(line, 4)), isTrue);
    });

    test('mais pas quand il est passé à autre chose', () {
      expect(goesInCircles([...sung(line, 4), 11]), isFalse);
      expect(goesInCircles(sung(line, 0)), isFalse);
      expect(goesInCircles([]), isFalse);
    });
  });

  test('suit le chanteur d’après ce que Whisper regarde', () {
    // Two tokens to begin with, then four sung from the steps 3, 10, 12 and
    // 40, then the end at the step 50. Whisper hears 60 steps, 55 of them
    // sung.
    const starts = [3, 10, 12, 40, 50, 55];
    const rows = 2 + 5;
    final head = Float32List(rows * 60)..fillRange(0, rows * 60, 0.001);
    for (var token = 0; token < 5; token++) {
      for (var step = starts[token]; step < starts[token + 1]; step++) {
        head[(token + 1) * 60 + step] = 0.9;
      }
    }
    final found = followSinger([head, head], from: 1, count: 5, steps: 55);
    for (final (token, step) in found.skip(1).indexed) {
      expect(step, closeTo(starts[token + 1], 2), reason: 'jeton $token');
    }
  });
}
