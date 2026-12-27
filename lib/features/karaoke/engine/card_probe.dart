/// PC : l'essai de la carte graphique, une fois le vrai travail fait.
library;

import 'dart:io';

import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Has the graphics card tried by a network, and says what came of it.
///
/// It may take this process down from the moment it is looked for: what is
/// about to be done is always said first.
Future<void> probeCard(
  CardUse? use,
  void Function(WorkerEvent event) say, {
  required Future<String?> Function(String module) find,
  required Future<CardTrial> Function() attempt,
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
  say(CardTried(await attempt()));
}
