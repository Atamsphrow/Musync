/// What follows a track when the app renames or moves its file.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/karaoke/providers/karaoke_work.dart';
import 'package:musync/features/karaoke/providers/song_keys.dart';
import 'package:musync/features/library/providers/favorites_provider.dart';
import 'package:musync/features/library/providers/listening_history_provider.dart';
import 'package:musync/features/lyrics/data/lyrics_word_timings_store.dart';

/// The app renamed or moved [oldPath] to [newPath]: what is kept by path —
/// the favourite, the listening history, the word-by-word timings — follows
/// the file. Each saves its own errors to the journal; this never throws on
/// their account.
Future<void> followMovedSong(Ref ref, String oldPath, String newPath) =>
    Future.wait([
      ref.read(favoritesProvider.notifier).movePath(oldPath, newPath),
      ref.read(listeningHistoryProvider.notifier).movePath(oldPath, newPath),
      _moveWordTimings(ref, oldPath, newPath),
      if (isDesktop) _moveKaraoke(ref, oldPath, newPath),
    ]);

/// The karaoke of a renamed track used to stay on the old path: the file
/// played line by line from then on.
Future<void> _moveWordTimings(Ref ref, String oldPath, String newPath) async {
  try {
    await ref.read(lyricsWordTimingsStoreProvider).movePath(oldPath, newPath);
  } catch (error, stack) {
    DebugLog.instance.error(
      'Paroles',
      'Mots du morceau non déplacés vers $newPath',
      error: error,
      stackTrace: stack,
    );
  }
}

/// On a PC, its instrumental, the lyrics Musync made for it, and the key it is
/// sung in.
Future<void> _moveKaraoke(Ref ref, String oldPath, String newPath) async {
  try {
    final workshop = await ref.read(karaokeWorkshopProvider.future);
    workshop.instrumentals.movePath(oldPath, newPath);
    await workshop.lyrics.movePath(oldPath, newPath);
    await ref.read(songKeysProvider.notifier).movePath(oldPath, newPath);
  } on Exception catch (error, stack) {
    DebugLog.instance.error(
      'Karaoké',
      'Karaoké du morceau non déplacé vers $newPath',
      error: error,
      stackTrace: stack,
    );
  }
}
