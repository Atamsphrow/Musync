/// PC : les mots du karaoké, les mêmes partout.
library;

import 'package:musync/features/karaoke/data/karaoke_models.dart';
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
