/// PC : les mots du karaoké, les mêmes partout.
library;

import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/providers/graphics_card.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';

/// What [model] is for.
String titleOfModel(KaraokeModel model) => switch (model) {
  .voice => 'Séparer la voix',
  .lightLyrics => 'Paroles, modèle rapide',
  _ => 'Paroles, modèle précis',
};

/// « 169 Mo », « 1,3 Go », « 2 Go ».
String roomOf(int bytes) {
  if (bytes < 999500000) return '${(bytes / 1000000).round()} Mo';
  final gigabytes = (bytes / 1000000000).toStringAsFixed(1);
  return '${gigabytes.replaceFirst('.0', '').replaceFirst('.', ',')} Go';
}

/// « 34 % », of a [share] from 0 to 1.
String percentOf(double share) => '${(share * 100).floor()} %';

/// « 12 s », « 3 min ».
String delayOf(Duration wait) {
  final seconds = (wait.inMilliseconds / 1000).ceil();
  return seconds < 60 ? '$seconds s' : '${(seconds / 60).ceil()} min';
}

/// What the graphics card does for the karaoke, or why it does nothing.
String newsOfCard(GraphicsCardState card) {
  final trials = card.trials;
  if (!card.isWanted) return 'Le processeur fait tous les calculs.';
  if (trials.isEmpty) {
    return 'Musync l’essaiera au prochain morceau, et la gardera si elle '
        'calcule plus vite que le processeur.';
  }
  if (card.hasNoCard) {
    return 'Aucune ne convient sur cet ordinateur : le processeur s’en '
        'charge.';
  }
  final MapEntry(key: model, value: trial) = trials.entries.firstWhere(
    (entry) => entry.value.isWorthIt,
    orElse: () => trials.entries.first,
  );
  final name = trial.card;
  if (card.isAside) {
    return '$name s’est arrêtée en route : le processeur prend le relais '
        'jusqu’au prochain démarrage de Musync.';
  }
  if (!trial.isRight) {
    return '$name n’a pas réussi l’essai : le processeur s’en charge.';
  }
  if (!trial.isWorthIt) {
    return '$name ne va pas plus vite que le processeur, qui s’en charge donc.';
  }
  return '$name ${model == .voice ? 'sépare' : 'écoute'} la voix '
      '${_timesOf(trial.speedUp)} plus vite que le processeur.';
}

/// « 1,7 fois », « 12 fois ».
String _timesOf(double ratio) =>
    '${ratio.toStringAsFixed(ratio < 9.5 ? 1 : 0).replaceFirst('.0', '')} fois'
        .replaceFirst('.', ',');

/// How much of the downloads under way is there, from 0 to 1, and whether
/// they wait for the connection.
({double share, bool isCut}) downloadedOf(
  Map<KaraokeModel, ModelStatus> models,
) {
  var (received, size, isCut) = (0, 0, false);
  for (final MapEntry(key: model, value: status) in models.entries) {
    if (status is! ModelDownloading) continue;
    received += status.received;
    size += model.size;
    isCut = isCut || status.isCut;
  }
  return (share: size == 0 ? 0 : received / size, isCut: isCut);
}
