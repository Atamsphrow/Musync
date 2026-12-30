/// PC : la séparation de la voix, sans le vrai réseau Demucs (170 Mo).
///
/// ONNX Runtime et libmpv ne sont essayés pour de vrai que si leurs
/// bibliothèques sont données par MUSYNC_ORT et MUSYNC_LIBMPV.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/audio_decoder.dart';
import 'package:musync/features/karaoke/engine/demucs_spectrogram.dart';
import 'package:musync/features/karaoke/engine/fft.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/resampler.dart';
import 'package:musync/features/karaoke/engine/separated_voice.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/voice_model.dart';
import 'package:musync/features/karaoke/engine/voice_remover.dart';

final String? _onnx = Platform.environment['MUSYNC_ORT'];
final String? _libmpv = Platform.environment['MUSYNC_LIBMPV'];

/// Finds that the voice is a quarter of whatever it hears.
class _QuarterVoice implements VoiceModel {
  const _QuarterVoice();

  @override
  int get segment => 400;

  @override
  void findVoice(Float32List sound, Float32List voice) {
    for (var i = 0; i < sound.length; i++) {
      voice[i] = sound[i] / 4;
    }
  }

  @override
  void dispose() {}
}

/// The transform as its definition says it.
(double, double) _slowTransform(List<double> signal, int bin) {
  var (real, imaginary) = (0.0, 0.0);
  for (final (i, value) in signal.indexed) {
    final angle = -2 * math.pi * bin * i / signal.length;
    real += value * math.cos(angle);
    imaginary += value * math.sin(angle);
  }
  return (real, imaginary);
}

void main() {
  final random = math.Random(7);
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('karaoké '));
  tearDown(() => folder.deleteSync(recursive: true));

  Float64List noise(int count) => Float64List.fromList([
    for (var i = 0; i < count; i++) random.nextDouble() * 2 - 1,
  ]);

  group('transformée de Fourier', () {
    test('d’une puissance de deux, aller et retour', () {
      final signal = noise(64);
      final real = Float64List.fromList(signal);
      final imaginary = Float64List(64);
      final fft = Fft(64)..transform(real, imaginary);
      for (var bin = 0; bin < 64; bin++) {
        final (r, i) = _slowTransform(signal, bin);
        expect(real[bin], closeTo(r, 1e-9));
        expect(imaginary[bin], closeTo(i, 1e-9));
      }
      fft.transform(imaginary, real);
      for (var i = 0; i < 64; i++) {
        expect(real[i] / 64, closeTo(signal[i], 1e-12));
      }
    });

    test('l’énergie de chaque fréquence, d’une longueur quelconque', () {
      final signal = noise(400);
      final power = Float64List(201);
      PowerSpectrum(400).compute(signal, power);
      for (final bin in [0, 1, 7, 100, 199, 200]) {
        final (r, i) = _slowTransform(signal, bin);
        expect(power[bin], closeTo(r * r + i * i, 1e-6));
      }
    });
  });

  group('spectrogramme de Demucs', () {
    const segment = DemucsSpectrogram.segment;
    const bins = DemucsSpectrogram.bins;
    const frames = DemucsSpectrogram.frames;

    test('place une note au bon endroit, dans le bon canal', () {
      // 100 cycles per window of 4096 samples, on the right only.
      final sound = Float32List(2 * segment);
      for (var i = 0; i < segment; i++) {
        sound[segment + i] = math.cos(2 * math.pi * 100 * i / 4096);
      }
      final spectrum = Float32List(4 * bins * frames);
      DemucsSpectrogram().forward(sound, spectrum);
      double level(int part, int bin) =>
          spectrum[(part * bins + bin) * frames + frames ~/ 2].abs();
      // Half the window's sum, over the square root of its length.
      expect(level(2, 100), closeTo(4096 / 4 / 64, 1e-3));
      expect(level(2, 200), lessThan(1e-3));
      expect(level(0, 100) + level(1, 100), lessThan(1e-3));
    });

    test('redonne le son d’origine', () {
      final sound = Float32List.fromList(noise(2 * segment));
      // What is at the very last frequency is left out by Demucs.
      for (var i = 2 * segment - 1; i > 0; i--) {
        sound[i] = (sound[i] + sound[i - 1]) / 2;
      }
      final spectrum = Float32List(4 * bins * frames);
      final back = Float32List(2 * segment);
      DemucsSpectrogram()
        ..forward(sound, spectrum)
        ..backward(spectrum, back);
      // Demucs leaves out the frames of the two ends: there the sound fades,
      // and there a segment weighs nothing against its neighbour.
      const edge = 2048;
      var worst = 0.0;
      for (final channel in [0, segment]) {
        for (var i = channel + edge; i < channel + segment - edge; i++) {
          worst = math.max(worst, (sound[i] - back[i]).abs());
        }
      }
      expect(worst, lessThan(0.001));
    });
  });

  group('passage à 16 kHz', () {
    final resampler = Resampler(up: 160, down: 441);
    Float32List tone(double frequency, int from, int count) =>
        Float32List.fromList([
          for (var i = from; i < from + count; i++)
            math.sin(2 * math.pi * frequency * i / 44100),
        ]);

    test('garde la voix à sa place et à son niveau', () {
      expect(resampler.lengthOf(44100), 16000);
      final whole = resampler.convert(
        0,
        3000,
        (from, count) => tone(700, from, count),
      );
      for (var i = 0; i < whole.length; i++) {
        expect(
          whole[i],
          closeTo(math.sin(2 * math.pi * 700 * i / 16000), 0.002),
        );
      }
      // In parts, it comes out the same.
      final part = resampler.convert(
        1234,
        1300,
        (from, count) => tone(700, from, count),
      );
      expect(part, whole.sublist(1234, 1300));
    });

    test('coupe ce qui ne tiendrait pas dans 16 kHz', () {
      final gone = resampler.convert(
        0,
        2000,
        (from, count) => tone(9500, from, count),
      );
      expect(gone.map((value) => value.abs()).reduce(math.max), lessThan(0.01));
    });
  });

  group('ordre de la séparation', () {
    // Segments of 400 that start every 300: 0-400, 300-700, 600-1000.
    SeparationPlan plan() => SeparationPlan(length: 1000, segment: 400);

    test('couvre tout le morceau sans segment inutile', () {
      expect(plan().count, 3);
      expect(plan().endOf(2), 1000);
      expect(SeparationPlan(length: 1001, segment: 400).count, 4);
      expect(SeparationPlan(length: 100, segment: 400).count, 1);
      expect(SeparationPlan(length: 0, segment: 400).count, 1);
    });

    test('commence par ce qui va s’entendre, puis revient au début', () {
      final work = plan();
      final order = <int>[];
      for (var i = 0; i < work.count; i++) {
        final next = work.nextFor(650)!;
        order.add(next);
        work.markDone(next);
      }
      expect(order, [2, 0, 1]);
      expect(work.isFinished, isTrue);
      expect(work.nextFor(0), isNull);
      expect(plan().nextFor(5000), 2);
    });

    test('à plusieurs, chacun prend le sien', () {
      final plan = SeparationPlan(length: 1000, segment: 400);
      expect(plan.nextFor(0), 0);
      plan.take(0);
      expect(plan.nextFor(0), 1);
      plan
        ..take(1)
        ..take(2);
      expect(plan.nextFor(0), isNull);
      expect(plan.isFinished, isFalse);
      // Somebody could not do it.
      plan.giveBack(1);
      expect(plan.nextFor(0), 1);
      // The first ones may be left to those who will be faster.
      plan.giveBack(2);
      expect(plan.nextFor(0, spared: 1), 2);
      expect(plan.nextFor(650, spared: 1), 1);
      expect(plan.nextFor(0, spared: 2), isNull);
      plan
        ..markDone(0)
        ..markDone(1)
        ..markDone(2);
      expect(plan.isFinished, isTrue);
    });

    test('sait ce qui ne changera plus, une fois et une seule', () {
      for (final order in [
        [0, 1, 2],
        [2, 1, 0],
        [1, 0, 2],
        [0, 2, 1],
      ]) {
        final plan = SeparationPlan(length: 1000, segment: 400);
        final times = List.filled(1000, 0);
        for (final index in order) {
          plan.markDone(index);
          final (from, to) = plan.settledBy(index, margin: 10);
          for (var i = from; i < to; i++) {
            times[i]++;
            // Neither is it shared with a segment still to be done.
            for (final near in [i - 10, i + 10]) {
              if (near < 0 || near >= 1000) continue;
              for (var other = 0; other < plan.count; other++) {
                final isShared =
                    near >= plan.startOf(other) && near < plan.endOf(other);
                final isDone = order.indexOf(other) <= order.indexOf(index);
                expect(!isShared || isDone, isTrue, reason: '$order $i');
              }
            }
          }
        }
        expect(times, everyElement(1), reason: '$order');
      }
    });

    test('sait jusqu’où la voix ne s’entend plus', () {
      final work = plan()..markDone(1);
      expect(work.clearUntil(0), 0);
      expect(work.clearUntil(300), 700);
      // Heard as the next segment's, but already covered by this one.
      expect(work.clearUntil(650), 700);
      expect(work.clearUntil(700), 700);
      work.markDone(2);
      expect(work.clearUntil(350), 1000);
      expect(work.clearUntil(250), 250);
      expect(work.progress, closeTo(2 / 3, 1e-9));
    });

    test('sait où elle ne s’entendra plus', () {
      final work = plan();
      expect(work.clearAfter(0), isNull);
      work.markDone(1);
      expect(work.clearAfter(0), (300, 700));
      expect(work.clearAfter(299), (300, 700));
      expect(work.clearAfter(450), (450, 700));
      expect(work.clearAfter(700), isNull);
      work.markDone(2);
      expect(work.clearAfter(0), (300, 1000));
      expect(work.clearAfter(1000), isNull);
    });
  });

  group('fichier WAV', () {
    test('se relit comme il a été écrit, avec du silence autour', () {
      final file = File('${folder.path}/a.wav');
      PcmFile.create(file, channels: 2, rate: 44100, length: 5)
        ..write(1, Int16List.fromList([1, -2, 3, -4]))
        ..close();
      final read = PcmFile.open(file);
      expect((read.channels, read.rate, read.length), (2, 44100, 5));
      expect(read.read(0, 3), [0, 0, 1, -2, 3, -4]);
      expect(read.read(-1, 3), [0, 0, 0, 0, 1, -2]);
      expect(read.read(2, 9), [3, -4, ...List.filled(16, 0)]);
      expect(read.read(50, 1), [0, 0]);
      read.close();
      PcmFile.open(file, writable: true)
        ..write(0, Int16List.fromList([9, 9]))
        ..close();
      expect(file.lengthSync(), 44 + 20);
      final again = PcmFile.open(file);
      expect(again.read(0, 2), [9, 9, 1, -2]);
      again.close();
    });

    test('un en-tête plus long ou une fin manquante se lisent aussi', () {
      final sound = Int16List.fromList([5, 6, 7, 8]);
      final file = File('${folder.path}/b.wav')
        ..writeAsBytesSync([
          ...'RIFF\x00\x00\x00\x00WAVE'.codeUnits,
          ...'LIST\x03\x00\x00\x00abc\x00'.codeUnits,
          ...'fmt \x10\x00\x00\x00'.codeUnits,
          ...[1, 0, 1, 0, 0x80, 0x3E, 0, 0, 0, 0x7D, 0, 0, 2, 0, 16, 0],
          // What is written while the length is still unknown.
          ...'data\x00\xF0\xFF\x7F'.codeUnits,
          ...Uint8List.sublistView(sound),
        ]);
      final read = PcmFile.open(file);
      expect((read.channels, read.rate, read.length), (1, 16000, 4));
      expect(read.read(1, 2), [6, 7]);
      read.close();
    });

    test('autre chose est refusé', () {
      final file = File('${folder.path}/c.wav')
        ..writeAsStringSync('ceci n’est pas un son, mais du texte');
      expect(() => PcmFile.open(file), throwsA(isA<FileSystemException>()));
    });
  });

  group('voix enlevée', () {
    Int16List separate(Int16List sound, {List<int>? order}) {
      final source = PcmFile.create(
        File('${folder.path}/source.wav'),
        channels: 2,
        rate: 44100,
        length: sound.length ~/ 2,
      )..write(0, sound);
      final target = PcmFile.create(
        File('${folder.path}/target.wav'),
        channels: 2,
        rate: 44100,
        length: sound.length ~/ 2,
      )..write(0, sound);
      const model = _QuarterVoice();
      final remover = VoiceRemover(
        segment: model.segment,
        source: source,
        target: target,
      );
      for (final index
          in order ?? [for (var i = 0; i < remover.plan.count; i++) i]) {
        final voice = Float32List(2 * model.segment);
        model.findVoice(remover.soundOf(index), voice);
        remover.remove(index, voice);
      }
      final rest = target.read(0, target.length);
      source.close();
      target.close();
      return rest;
    }

    final sound = Int16List.fromList([
      for (var i = 0; i < 2 * 1000; i++) random.nextInt(40000) - 20000,
    ]);

    test('laisse le reste, quel que soit l’ordre', () {
      final rest = separate(sound);
      // The average level is not the model's to remove.
      final mean = sound.reduce((a, b) => a + b) / sound.length;
      for (final (i, value) in rest.indexed) {
        expect(value, closeTo(sound[i] - (sound[i] - mean) / 4, 1));
      }
      expect(separate(sound, order: [2, 0, 1]), rest);
      expect(separate(sound, order: [1, 2, 0]), rest);
    });

    test('un segment pas encore traité garde la voix', () {
      final rest = separate(sound, order: [0]);
      expect(rest.sublist(2 * 400), sound.sublist(2 * 400));
      expect(rest.sublist(0, 2 * 400), isNot(sound.sublist(0, 2 * 400)));
    });

    test('elle s’en va et revient en douceur à côté d’un passage pas fait', () {
      final steady = Int16List.fromList([
        for (var i = 0; i < 1000; i++) ...[i.isEven ? 8000 : -8000, 0],
      ]);
      final rest = separate(steady, order: [1]);
      // How much of the voice was taken away, from 0 to 1.
      double takenAt(int i) => 1 - (rest[2 * i].abs() - 6000) / 2000;
      expect(takenAt(300), closeTo(0, 0.01));
      expect(takenAt(306), closeTo(0.5, 0.05));
      expect([for (var i = 312; i < 688; i++) takenAt(i)], everyElement(1));
      expect(takenAt(693), closeTo(0.5, 0.05));
      expect(takenAt(699), closeTo(0, 0.01));
      expect(separate(steady, order: [1, 0, 2]), separate(steady));
      expect(separate(steady, order: [0, 2, 1]), separate(steady));
    });

    test('un morceau muet ou très court ne pose pas de problème', () {
      expect(separate(Int16List(2 * 1000)), everyElement(0));
      final short = Int16List.fromList([100, 100, 200, 200]);
      expect(separate(short), [113, 113, 188, 188]);
    });
  });

  group('voix gardée pour Whisper', () {
    const length = 5 * 44100 + 1234;
    late PcmFile song;
    late PcmFile rest;
    setUp(() {
      // Two notes that only the song has: 200 Hz, louder and louder.
      Int16List sound({required bool withVoice}) => Int16List.fromList([
        for (var i = 0; i < length; i++)
          for (final level in [1, 0.5])
            (4000 * math.sin(i * 0.31) * level +
                    (withVoice
                        ? 6000 *
                              (i / length) *
                              math.sin(2 * math.pi * 200 * i / 44100)
                        : 0))
                .round(),
      ]);
      PcmFile write(String name, {required bool withVoice}) => PcmFile.create(
        File('${folder.path}/$name.wav'),
        channels: 2,
        rate: 44100,
        length: length,
      )..write(0, sound(withVoice: withVoice));
      song = write('morceau', withVoice: true);
      rest = write('reste', withVoice: false);
    });
    tearDown(() {
      song.close();
      rest.close();
    });

    Int16List voiceIn(List<int> order) {
      final voice = SeparatedVoice(
        song: song,
        rest: rest,
        file: File('${folder.path}/voix.wav'),
      );
      final plan = SeparationPlan(length: length, segment: 60000);
      for (final index in order) {
        plan.markDone(index);
        final (from, to) = voice.add(plan, index);
        expect(from % Singing.frame, 0);
        expect(to % Singing.frame, anyOf(0, voice.sound.length % 320));
      }
      expect(plan.isFinished, isTrue);
      final sound = voice.sound.read(0, voice.sound.length);
      voice.sound.close();
      return sound;
    }

    test('est ce que l’instrumental n’a pas, à 16 kHz', () {
      final voice = voiceIn([0, 1, 2, 3, 4]);
      expect(voice, hasLength((length * 160 / 441).ceil()));
      for (var i = 100; i < voice.length - 100; i += 37) {
        final time = i / 16000;
        final level = 6000 * time * 44100 / length;
        expect(
          voice[i],
          closeTo(level * math.sin(2 * math.pi * 200 * time), 12),
        );
      }
    });

    test('est la même quel que soit l’ordre des segments', () {
      final voice = voiceIn([0, 1, 2, 3, 4]);
      expect(voiceIn([3, 4, 0, 1, 2]), voice);
      expect(voiceIn([1, 3, 0, 2, 4]), voice);
      expect(voiceIn([4, 3, 2, 1, 0]), voice);
    });
  });

  group('ONNX Runtime', skip: _onnx == null ? 'sans ONNX Runtime' : null, () {
    // y = b ? a × n : a, and t = a turned over.
    const model =
        'CAg6ywEKFwoBbhIBZiIEQ2FzdCoJCgJ0bxgBoAECCg4KAWEKAWYSAXAiA011bAoTCgFi'
        'CgFwCgFhEgF5IgVXaGVyZQogCgFhEgF0IglUcmFuc3Bvc2UqDQoEcGVybUABQACgAQcS'
        'AWdaFQoBYRIQCg4IARIKCgMSAXIKAxIBY1oQCgFuEgsKCQgHEgUKAxIBY1oPCgFiEgoK'
        'CAgJEgQKAggBYhUKAXkSEAoOCAESCgoDEgFyCgMSAWNiFQoBdBIQCg4IARIKCgMSAWMK'
        'AxIBckIECgAQEQ==';

    test('fait tourner un modèle et dit ce qui ne va pas', () {
      final file = File('${folder.path}/modèle.onnx')
        ..writeAsBytesSync(base64Decode(model));
      final runtime = OnnxRuntime.open(_onnx!);
      final session = runtime.openModel(
        file.path,
        threads: 1,
        config: const {'session.intra_op.allow_spinning': '0'},
      );
      final a = runtime.floats(const [2, 3]);
      a.floats.setAll(0, [1, 2, 3, 4, 5, 6]);
      final n = runtime.integers(const [10, 20, 30], const [3]);
      final b = runtime.boolean(true);
      final [t, y] = session.run({'a': a, 'n': n, 'b': b}, const ['t', 'y']);
      expect(y.shape, [2, 3]);
      expect(y.floats, [10, 40, 90, 40, 100, 180]);
      expect(t.shape, [3, 2]);
      expect(t.floats, [1, 4, 2, 5, 3, 6]);
      expect(
        () => session.run({'a': a}, const ['y']),
        throwsA(isA<OnnxException>()),
      );
      expect(
        () => runtime.openModel('${folder.path}/absent.onnx'),
        throwsA(isA<OnnxException>()),
      );
      for (final tensor in [a, n, b, t, y]) {
        tensor.dispose();
      }
      session.dispose();
      runtime.dispose();
    });
  });

  group('décodage', skip: _libmpv == null ? 'sans libmpv' : null, () {
    test('donne du 16 bits stéréo à 44,1 kHz', () {
      final song = File('${folder.path}/été.wav');
      final mono = PcmFile.create(song, channels: 1, rate: 8000, length: 8000)
        ..write(0, Int16List.fromList(List.filled(8000, 1000)));
      mono.close();
      final wav = File('${folder.path}/decode.wav');
      final before = Directory.current.path;
      decodeAudio(libmpv: _libmpv!, song: song.path, wav: wav);
      expect(Directory.current.path, before);
      final sound = PcmFile.open(wav);
      expect((sound.channels, sound.rate), (2, 44100));
      expect(sound.length, closeTo(44100, 500));
      final [left, right] = sound.read(20000, 1);
      expect(left, right);
      expect(left.abs(), greaterThan(600));
      sound.close();
    });

    test('un fichier illisible est signalé', () {
      final song = File('${folder.path}/faux.mp3')..writeAsStringSync('non');
      expect(
        () => decodeAudio(
          libmpv: _libmpv!,
          song: song.path,
          wav: File('${folder.path}/rien.wav'),
        ),
        throwsA(isA<UnreadableSong>()),
      );
    });
  });
}
