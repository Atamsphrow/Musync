/// PC : le processus à part qui fait les gros calculs du karaoké.
///
/// À part, et moins prioritaire, pour que la musique et l'interface ne
/// s'en ressentent pas ; sa mémoire (plus d'un Go) est rendue à la fin, et
/// une panne ne touche pas Musync. Il s'arrête quand Musync se ferme.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/audio_decoder.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/karaoke/engine/lyrics_writer.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/resampler.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/voice_model.dart';
import 'package:musync/features/karaoke/engine/voice_remover.dart';
import 'package:musync/features/karaoke/engine/whisper_listener.dart';
import 'package:musync/features/karaoke/engine/whisper_model.dart';
import 'package:musync/features/karaoke/engine/whisper_vocabulary.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Does the job read from the standard input, then ends the process.
Future<void> runKaraokeWorker() async {
  final started = Completer<WorkerJob>();
  final orders = StreamController<String>();
  stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (line) => started.isCompleted
            ? orders.add(line)
            : started.complete(WorkerJob.decode(line)),
        // Musync is gone.
        onDone: () => exit(0),
      );
  void say(WorkerEvent event) => stdout.writeln(event.encode());
  try {
    switch (await started.future) {
      case final RemoveVoiceJob job:
        await _removeVoice(job, orders.stream, say);
      case final WriteLyricsJob job:
        await _writeLyrics(job, say);
    }
    say(const WorkFinished());
  } on Object catch (error, stack) {
    say(WorkFailed(_causeOf(error), '$error\n$stack'));
  }
  await stdout.flush();
  exit(0);
}

WorkFailure _causeOf(Object error) => switch (error) {
  _ when _speaksOfMemory.hasMatch('$error') => .memory,
  OnnxException() || UnreadableVocabulary() => .model,
  UnreadableSong() => .song,
  NoLyricsHeard() => .silence,
  UnknownLanguage() => .language,
  FileSystemException() => .disk,
  _ => .other,
};

final RegExp _speaksOfMemory = RegExp(
  'allocat|out ?of ?memory',
  caseSensitive: false,
);

/// In an isolate of its own: it never stops for a while, and this one has to
/// notice when Musync is gone.
Future<void> _writeLyrics(
  WriteLyricsJob job,
  void Function(WorkerEvent) say,
) async {
  final progress = ReceivePort()
    ..listen((share) => say(LyricsProgress(share as double)));
  try {
    say(LyricsWritten(await _lyricsOf(job, progress.sendPort)));
  } finally {
    progress.close();
  }
}

Future<WrittenLyrics> _lyricsOf(WriteLyricsJob job, SendPort progress) =>
    Isolate.run(() {
      final model = WhisperModel(
        OnnxRuntime.open(job.onnxRuntime),
        job.isPrecise ? .precise : .light,
        encoder: job.encoder,
        decoder: job.decoder,
      );
      final vocabulary = WhisperVocabulary.read(File(job.vocabulary));
      return LyricsWriter(
        WhisperListener(model, vocabulary),
        onProgress: progress.send,
      ).write(
        PcmFile.open(File(job.voice)),
        known: job.known,
        language: job.language,
      );
    });

/// How far ahead of the ear the player reads.
const Duration _readAhead = Duration(milliseconds: 1500);

/// A guess at how long the first segment will take.
const Duration _firstSegment = Duration(seconds: 3);

Future<void> _removeVoice(
  RemoveVoiceJob job,
  Stream<String> orders,
  void Function(WorkerEvent) say,
) async {
  var listening = ListeningPosition(
    Duration.zero,
    DateTime.now(),
    playing: false,
  );
  orders.listen((line) => listening = ListeningPosition.decode(line));

  final files = InstrumentalFiles(job.folder, job.name);
  final (libmpv, song, wav) = (job.libmpv, job.song, files.original);
  // Together: one mostly waits for the disk, the other for the processor.
  final decoded = Isolate.run(
    () => decodeAudio(libmpv: libmpv, song: song, wav: wav),
  );
  // Reported below, once the network is open.
  decoded.ignore();
  final model = DemucsVoiceModel(OnnxRuntime.open(job.onnxRuntime), job.model);
  await decoded;
  files.original.copySync(files.instrumental.path);
  final original = PcmFile.open(files.original);
  final instrumental = PcmFile.open(files.instrumental, writable: true);
  final remover = VoiceRemover(
    model: model,
    source: original,
    target: instrumental,
  );
  final plan = remover.plan;
  say(InstrumentalOpened(length: plan.length, segment: plan.segment));

  final watch = Stopwatch();
  var took = _firstSegment;
  while (!plan.isFinished) {
    // Lets the latest position in.
    await Future<void>.delayed(Duration.zero);
    final heard = listening.at(DateTime.now().add(took)) + _readAhead;
    final next = plan.nextFor(heard.inMilliseconds * original.rate ~/ 1000)!;
    watch
      ..reset()
      ..start();
    remover.removeFrom(next);
    took = watch.elapsed;
    say(SegmentDone(next, took));
  }
  _keepVoice(original, instrumental, files);
  original.close();
  instrumental.close();
  files.original.deleteSync();
}

/// Writes the voice for Whisper: what the instrumental lacks.
void _keepVoice(
  PcmFile original,
  PcmFile instrumental,
  InstrumentalFiles files,
) {
  const rate = 16000;
  final common = original.rate.gcd(rate);
  final resampler = Resampler(
    up: rate ~/ common,
    down: original.rate ~/ common,
  );
  final voice = PcmFile.create(
    files.voiceInProgress,
    channels: 1,
    rate: rate,
    length: resampler.lengthOf(original.length),
  );
  Float32List read(int from, int count) {
    final all = original.read(from, count);
    final rest = instrumental.read(from, count);
    return Float32List.fromList([
      for (var i = 0; i < count; i++)
        (all[2 * i] - rest[2 * i] + all[2 * i + 1] - rest[2 * i + 1]) / 2,
    ]);
  }

  for (var from = 0; from < voice.length; from += rate) {
    final to = math.min(from + rate, voice.length);
    final part = resampler.convert(from, to, read);
    voice.write(
      from,
      Int16List.fromList([
        for (final value in part) value.round().clamp(-0x8000, 0x7FFF),
      ]),
    );
  }
  voice.close();
  files.voiceInProgress.renameSync(files.voice.path);
}
