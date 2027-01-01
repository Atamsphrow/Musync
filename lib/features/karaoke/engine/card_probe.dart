/// PC : l'essai de la carte graphique, une fois le vrai travail fait.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/removal_lanes.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Has the graphics card tried by a network, and says what came of it.
///
/// It may take this process down from the moment it is looked for: what is
/// about to be done is always said first.
Future<void> probeCard(
  CardUse? use,
  void Function(WorkerEvent event) say, {
  required Future<String?> Function(String module) find,
  required Future<CardTrial> Function(String card) attempt,
}) async {
  if (use == null) return;
  Future<void> warn(String card) {
    say(TryingCard(card));
    return stdout.flush();
  }

  await warn('');
  final String? card;
  try {
    card = await find(use.module);
  } on OnnxException catch (error) {
    return say(CardTried(CardTrial.none(error: error.message)));
  }
  if (card == null) return say(const CardTried(CardTrial.none()));
  await warn(card);
  say(CardTried(await attempt(card)));
}

/// What [card] brings to the processor for taking the voice away: both look
/// for it in this [sound], one after the other, then at the same time.
Future<CardTrial> tryTogether(
  String card,
  Float32List sound, {
  required VoiceFinder onProcessor,
  required VoiceFinder onCard,
}) async {
  try {
    final watch = Stopwatch()..start();
    final expected = await onProcessor(sound);
    final alone = watch.elapsed;
    final isRight = isSameAnswer(await onCard(sound), expected);
    return CardTrial(
      card: card,
      isRight: isRight,
      took: isRight ? await _paceOf([onProcessor, onCard], sound) : .zero,
      processorTook: alone,
    );
  } on OnnxException catch (error) {
    return CardTrial.failed(card, error: error.message);
  }
}

/// How long a segment takes when all these [finders] are at it: each of them
/// goes on until all have done one.
Future<Duration> _paceOf(List<VoiceFinder> finders, Float32List sound) async {
  final watch = Stopwatch()..start();
  var left = finders.length;
  final lanes = await Future.wait([
    for (final finder in finders)
      () async {
        var done = 0;
        while (done == 0 || left > 0) {
          await finder(sound);
          if (done++ == 0) left--;
        }
        return RemovalLane(finder)..pace = watch.elapsed ~/ done;
      }(),
  ]);
  return lanes.pace;
}
