/// PC : le vrai processus de calcul du karaoké avec une vraie carte graphique,
/// ou simulée, pour les tests.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:path/path.dart' as p;

import 'karaoke_worker_process.dart';
import 'tiny_tokenizer.dart';
import 'tiny_voice_model.dart';
import 'tiny_whisper.dart';
import 'tone.dart';

final String? onnxLibrary = Platform.environment['MUSYNC_ORT'];
final String? mpvLibrary = Platform.environment['MUSYNC_LIBMPV'];

/// ONNX Runtime's library for graphics cards.
final String? cardLibrary = Platform.environment['MUSYNC_WEBGPU'];

/// Why nothing can be tried on a card here, if so.
final String? skippedCard =
    onnxLibrary == null || mpvLibrary == null || cardLibrary == null
    ? 'sans MUSYNC_ORT, MUSYNC_LIBMPV ni MUSYNC_WEBGPU'
    : null;

const String _name = 'essai';

Future<List<WorkerEvent>> _outcomeOf(WorkerJob job) async {
  final process = await KaraokeProcess.start(startKaraokeWorker, job);
  final events = await process.events.toList();
  await process.stop();
  return events;
}

/// Has the tiny network take the voice out of 25 seconds of two notes, in
/// [folder].
Future<List<WorkerEvent>> separateOnCard(
  Directory folder, {
  String? trusted,
  String? module,
}) {
  const length = 25 * 44100;
  final song = File(p.join(folder.path, 'été à deux.wav'));
  final samples = Int16List(2 * length);
  for (var i = 0; i < length; i++) {
    samples[2 * i] = (9000 * math.sin(i * 0.05)).round();
    samples[2 * i + 1] = (6000 * math.sin(i * 0.031)).round();
  }
  PcmFile.create(song, channels: 2, rate: 44100, length: length)
    ..write(0, samples)
    ..close();
  final model = File(p.join(folder.path, 'modele.onnx'))
    ..writeAsBytesSync(tinyVoiceModel);
  return _outcomeOf(
    RemoveVoiceJob(
      onnxRuntime: onnxLibrary!,
      card: CardUse(module: module ?? cardLibrary!, trusted: trusted),
      model: model.path,
      libmpv: mpvLibrary!,
      song: song.path,
      folder: folder.path,
      name: _name,
    ),
  );
}

/// What [separateOnCard] left of the song.
Int16List instrumentalIn(Directory folder) {
  final file = PcmFile.open(InstrumentalFiles(folder.path, _name).instrumental);
  final sound = file.read(0, file.length);
  file.close();
  return sound;
}

/// Has the tiny Whisper write what it hears, in [folder].
Future<List<WorkerEvent>> transcribeOnCard(
  Directory folder, {
  String? trusted,
}) {
  String fileOf(String name, List<int> bytes) =>
      (File(p.join(folder.path, name))..writeAsBytesSync(bytes)).path;

  final voice = File(p.join(folder.path, 'été.voice.wav'));
  toneIn(voice, 6, [(1, 5)]).close();
  return _outcomeOf(
    WriteLyricsJob(
      onnxRuntime: onnxLibrary!,
      card: CardUse(module: cardLibrary!, trusted: trusted),
      lyrics: LyricsBrief(
        isPrecise: false,
        encoder: fileOf('encodeur.onnx', tinyWhisperEncoder),
        decoder: fileOf('decodeur.onnx', tinyWhisperDecoder),
        vocabulary: fileOf('mots.json', utf8.encode(tinyTokenizer())),
      ),
      voice: voice.path,
    ),
  );
}
