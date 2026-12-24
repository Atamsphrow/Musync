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
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/resampler.dart';
import 'package:musync/features/karaoke/engine/voice_model.dart';
import 'package:musync/features/karaoke/engine/voice_remover.dart';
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
    }
    say(const WorkFinished());
  } on OnnxException catch (error) {
    say(WorkFailed(_isMemory('$error') ? .memory : .model, '$error'));
  } on UnreadableSong catch (error) {
    say(WorkFailed(.song, '$error'));
  } on FileSystemException catch (error) {
    say(WorkFailed(.disk, '$error'));
  } on Object catch (error, stack) {
    say(WorkFailed(_isMemory('$error') ? .memory : .other, '$error\n$stack'));
  }
  await stdout.flush();
  exit(0);
}

bool _isMemory(String error) => RegExp(
  'allocat|out ?of ?memory',
  caseSensitive: false,
).hasMatch(error);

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
  final (libmpv, song, wav) = (job.libmpv, job.song, files.original.path);
  // Together: one mostly waits for the disk, the other for the processor.
  final decoded = Isolate.run(
    () => decodeAudio(libmpv: libmpv, song: song, wav: wav),
  );
  // Reported below, once the network is open.
  decoded.ignore();
  final model = DemucsVoiceModel(
    OnnxRuntime.open(job.onnxRuntime),
    job.model,
  );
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
