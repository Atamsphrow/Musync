/// PC : les paroles du karaoké, sans le vrai réseau Whisper (225 Mo).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/mel_spectrogram.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/singer_following.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/whisper_vocabulary.dart';

/// Every byte on its own, then a few words, as Whisper's file has them:
/// « Ġ » stands for a space, « Ã© » for the two bytes of « é ».
String _tokenizer() {
  final letters = [
    for (var c = 0x21; c < 0x7F; c++) String.fromCharCode(c),
    'Ġ', 'Ã', '©', //
  ];
  const merges = ['l a', 'Ġ v', 'i e', 'Ġv ie', 'Ġ la'];
  final words = [...letters, for (final pair in merges) pair.split(' ').join()];
  const special = [
    '<|endoftext|>',
    '<|startoftranscript|>',
    '<|en|>',
    '<|mg|>',
    '<|translate|>',
    '<|transcribe|>',
    '<|nocaptions|>',
    '<|notimestamps|>',
  ];
  return jsonEncode({
    'model': {
      'vocab': {for (final (id, word) in words.indexed) word: id},
      'merges': merges,
    },
    'added_tokens': [
      for (final (i, name) in special.indexed)
        {'id': words.length + i, 'content': name},
    ],
  });
}

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('paroles '));
  tearDown(() => folder.deleteSync(recursive: true));

  group('jetons de Whisper', () {
    late WhisperVocabulary words;
    setUp(() {
      final file = File('${folder.path}/mots.json')
        ..writeAsStringSync(_tokenizer());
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
    /// A voice of 200 Hz during the given seconds, silent otherwise.
    PcmFile voice(double length, List<(double, double)> sung) {
      const rate = MelSpectrogram.rate;
      final file = PcmFile.create(
        File('${folder.path}/voix.wav'),
        channels: 1,
        rate: rate,
        length: (length * rate).round(),
      );
      for (final (from, to) in sung) {
        final first = (from * rate).round();
        file.write(
          first,
          Int16List.fromList([
            for (var i = first; i < to * rate; i++)
              (8000 * math.sin(2 * math.pi * 200 * i / rate)).round(),
          ]),
        );
      }
      return file;
    }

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
