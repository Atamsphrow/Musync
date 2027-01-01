/// PC : les instrumentaux déjà faits, gardés pour la prochaine écoute.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/karaoke/data/karaoke_names.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Where the karaoke keeps what it can download or work out again: on this
/// computer only, unlike the settings, which may follow the user's account.
final karaokeFolderProvider = FutureProvider<Directory>((ref) async {
  final folder = Directory(
    p.join((await getApplicationCacheDirectory()).path, 'karaoke'),
  );
  return folder.create(recursive: true);
});

final instrumentalCacheProvider = FutureProvider<InstrumentalCache>((
  ref,
) async {
  final folder = await ref.watch(karaokeFolderProvider.future);
  final songs = Directory(p.join(folder.path, 'morceaux'));
  return InstrumentalCache(await songs.create())..removeUnfinished();
});

class InstrumentalCache {
  const InstrumentalCache(this.folder, {this.limit = 2000000000});

  final Directory folder;

  /// How much room the instrumentals may take, in bytes: two gigabytes, some
  /// forty songs.
  final int limit;

  InstrumentalFiles filesOf(Song song) =>
      InstrumentalFiles(folder.path, karaokeNameOf(song));

  /// Whether the instrumental of [song] is there, whole.
  bool has(Song song) => filesOf(song).voice.existsSync();

  /// [song] is being listened to: it goes to the end of those to remove.
  void touch(Song song) => _try('Instrumental non daté', () {
    filesOf(song).voice.setLastModifiedSync(DateTime.now());
  });

  /// Deletes what work that never ended left behind. To be called before any
  /// work is started.
  void removeUnfinished() {
    final whole = {for (final voice in _voices()) _songOf(voice)};
    for (final file in _files()) {
      if (!whole.contains(_songOf(file)) || _isWork(file)) _delete(file);
    }
  }

  /// Deletes what was made of [song].
  void remove(Song song) {
    final name = filesOf(song).name;
    for (final file in _files()) {
      if (_songOf(file) == name) _delete(file);
    }
  }

  /// Deletes everything but what was made of [kept].
  void clear({Iterable<Song> kept = const []}) {
    final names = _namesOf(kept);
    for (final file in _files()) {
      if (!names.contains(_songOf(file))) _delete(file);
    }
  }

  Set<String> _namesOf(Iterable<Song> songs) => {
    for (final song in songs) filesOf(song).name,
  };

  /// Makes room for one more, the songs not listened to for the longest going
  /// first — but [kept], which are being listened to or about to be.
  void trim({Iterable<Song> kept = const []}) {
    final names = _namesOf(kept);
    var size = this.size;
    final voices = _voices()
      ..sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
    for (final voice in voices) {
      if (size <= limit) return;
      final name = _songOf(voice);
      if (names.contains(name)) continue;
      for (final file in _files().where((file) => _songOf(file) == name)) {
        size -= file.lengthSync();
        _delete(file);
      }
    }
  }

  /// What everything takes, in bytes.
  int get size => _files().fold(0, (sum, file) => sum + file.lengthSync());

  /// The app renamed or moved [oldPath] to [newPath].
  void movePath(String oldPath, String newPath) {
    final (from, to) = (karaokePrefixOf(oldPath), karaokePrefixOf(newPath));
    for (final name in _voices().map(_songOf)) {
      if (!name.startsWith(from)) continue;
      final files = InstrumentalFiles(folder.path, name);
      final moved = InstrumentalFiles(folder.path, name.replaceFirst(from, to));
      _try('Instrumental non déplacé', () {
        // The voice last: it says that the rest is there.
        files.instrumental.renameSync(moved.instrumental.path);
        files.voice.renameSync(moved.voice.path);
      });
    }
  }

  List<File> _files() => [...folder.listSync().whereType<File>()];

  List<File> _voices() => [
    for (final file in _files())
      if (file.path.endsWith('.voice.wav')) file,
  ];

  /// The files of one song share all that comes before the first dot.
  static String _songOf(File file) => p.basename(file.path).split('.').first;

  static bool _isWork(File file) =>
      file.path.endsWith('.original.wav') || file.path.endsWith('.part');

  static void _delete(File file) =>
      _try('Instrumental non supprimé', file.deleteSync);

  /// A file that cannot be touched — still open in the player — only costs
  /// some room.
  static void _try(String failure, void Function() action) {
    try {
      action();
    } on FileSystemException catch (error) {
      DebugLog.instance.warning('Karaoké', failure, error: error);
    }
  }
}
