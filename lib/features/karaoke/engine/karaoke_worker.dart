/// PC : le processus à part qui fait les gros calculs du karaoké.
///
/// À part, et moins prioritaire, pour que la musique et l'interface ne
/// s'en ressentent pas ; sa mémoire (plus d'un Go) est rendue à la fin, et
/// une panne ne touche pas Musync. Il s'arrête quand Musync se ferme.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:musync/features/karaoke/engine/card_probe.dart';
import 'package:musync/features/karaoke/engine/lyrics_desk.dart';
import 'package:musync/features/karaoke/engine/lyrics_writer.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/voice_removal.dart';
import 'package:musync/features/karaoke/engine/worker_failures.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Does the job read from the standard input, then ends the process.
Future<void> runKaraokeWorker() async {
  final started = Completer<WorkerJob>();
  final orders = StreamController<WorkerOrder>();
  stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (line) => started.isCompleted
            ? orders.add(WorkerOrder.decode(line))
            : started.complete(WorkerJob.decode(line)),
        // Musync is gone.
        onDone: () => exit(0),
      );
  void say(WorkerEvent event) => stdout.writeln(event.encode());
  try {
    switch (await started.future) {
      case final RemoveVoiceJob job:
        await VoiceRemoval(job, say).run(orders.stream);
      case final WriteLyricsJob job:
        await _writeLyrics(job, orders.stream, say);
    }
    say(const WorkFinished());
  } on Object catch (error, stack) {
    say(WorkFailed(causeOf(error), '$error\n$stack'));
  }
  await stdout.flush();
  exit(0);
}

/// A guess at how long a passage takes.
const Duration _passage = Duration(seconds: 6);

/// The voice is there already: only the lyrics are left to write.
Future<void> _writeLyrics(
  WriteLyricsJob job,
  Stream<WorkerOrder> orders,
  void Function(WorkerEvent event) say,
) async {
  ListeningPosition? listening;
  orders.listen((order) {
    if (order is ListeningPosition) listening = order;
  });
  final voice = PcmFile.open(File(job.voice));
  final singing = Singing.findIn(voice);
  if (singing.parts.isEmpty) throw const NoLyricsHeard();
  final writer = await openWriter(job.onnxRuntime, job.lyrics, card: job.card);
  final desk = LyricsDesk(
    writer,
    singing,
    soundOf: (part) => soundOf(voice, part),
    say: say,
    took: _passage,
    isKnown: job.lyrics.known != null,
  );
  while (desk.hasWork) {
    final ear = listening?.at(DateTime.now().add(desk.cost)) ?? Duration.zero;
    await desk.advance(ear.inMilliseconds / Duration.millisecondsPerSecond);
  }
  await desk.finish();
  if (await writer.use((it) => it.listener.model.isOnCard)) return;
  await probeCard(
    job.card,
    say,
    find: (module) => writer.use(_findingCard(module)),
    attempt: (_) => writer.use((it) => it.listener.model.tryCard()),
  );
}

/// Takes nothing else along: what the work above holds cannot leave it.
String? Function(LyricsWriter) _findingCard(String module) =>
    (writer) => writer.listener.model.findCard(module);
