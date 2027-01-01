/// What a store does with a data file it cannot read.
library;

import 'dart:io';

import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';

/// Sets [file] aside as `.corrupt` (see [AtomicFile.setAside]) and says so in
/// the journal under [area]: the store then starts empty without its next
/// save destroying the only copy of the user's data. [error] is what made
/// the file unreadable, when there was one. Never throws.
///
/// A file that could not be *read* ([error] is a [FileSystemException]) is
/// not corrupt as far as anyone knows — the error may pass. It stays where
/// it is, only protected from being written over for the rest of the run.
Future<void> setAsideUnreadable(File file, String area, [Object? error]) async {
  if (error is FileSystemException) {
    AtomicFile.quarantine(file);
    DebugLog.instance.warning(
      area,
      'Fichier impossible à lire : laissé en place et protégé de toute '
      'écriture jusqu’au prochain démarrage',
      error: error,
    );
    return;
  }
  try {
    final copy = await AtomicFile.setAside(file);
    if (copy == null) return;
    DebugLog.instance.warning(
      area,
      'Fichier illisible mis de côté (${copy.path.split(Platform.pathSeparator).last}) '
      'au lieu d’être écrasé',
      error: error,
    );
  } catch (moveError) {
    DebugLog.instance.error(
      area,
      'Fichier illisible impossible à mettre de côté : il ne sera pas réécrit '
      'pendant cette session',
      error: moveError,
    );
  }
}
