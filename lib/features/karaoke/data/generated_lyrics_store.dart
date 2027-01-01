/// PC : range les paroles que Musync a écrites ou calées lui-même.
///
/// À part des instrumentaux, que l'on peut vider sans y penser, et jamais
/// dans le fichier du morceau sans que l'utilisateur le demande.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:musync/core/platform/desktop.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/core/utils/atomic_file.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/karaoke/data/karaoke_names.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:path/path.dart' as p;

final generatedLyricsStoreProvider = FutureProvider<GeneratedLyricsStore>((
  ref,
) async {
  final data = await appDocumentsDirectory();
  return GeneratedLyricsStore(Directory(p.join(data.path, 'karaoke-paroles')));
});

class GeneratedLyricsStore {
  const GeneratedLyricsStore(this.folder);

  final Directory folder;

  /// One file per song: written once, read when the song is played.
  File _fileOf(Song song) =>
      File(p.join(folder.path, '${karaokeNameOf(song)}.json'));

  /// The lyrics made for [song], as long as its file still has the [lines]
  /// they were made from. Null when there are none; and nothing at all when
  /// [write] never had its say on them.
  Future<({GeneratedLyrics? lyrics})?> read(
    Song song,
    List<String> lines,
  ) async {
    final file = _fileOf(song);
    try {
      if (!await file.exists()) return null;
      final json = jsonDecode(await file.readAsString());
      if (json is! Map<String, dynamic>) return null;
      if (json['lines'] != _keyOf(lines)) return null;
      if (json['lyrics'] == null) return (lyrics: null);
      final lyrics = WrittenLyrics.fromJson(json['lyrics']);
      return (lyrics: GeneratedLyrics(lyrics, hadText: lines.isNotEmpty));
    } on FileSystemException catch (error) {
      _warn('non lues', song.filePath, error);
    } on FormatException catch (error) {
      _warn('illisibles', song.filePath, error);
    }
    return null;
  }

  /// Keeps the [lyrics] made for [song] from the [lines] of its file. Null
  /// when the user wants none.
  Future<void> write(
    Song song,
    List<String> lines,
    WrittenLyrics? lyrics,
  ) async {
    try {
      await AtomicFile.writeString(
        _fileOf(song),
        jsonEncode({'lines': _keyOf(lines), 'lyrics': lyrics}),
      );
    } on FileSystemException catch (error) {
      _warn('non enregistrées', song.filePath, error);
    }
  }

  /// The app renamed or moved [oldPath] to [newPath].
  Future<void> movePath(String oldPath, String newPath) async {
    final (from, to) = (karaokePrefixOf(oldPath), karaokePrefixOf(newPath));
    try {
      if (!await folder.exists()) return;
      final files = await folder.list().toList();
      for (final file in files.whereType<File>()) {
        final name = p.basename(file.path);
        if (!name.startsWith(from)) continue;
        await file.rename(p.join(folder.path, name.replaceFirst(from, to)));
      }
    } on FileSystemException catch (error) {
      _warn('non déplacées', newPath, error);
    }
  }

  /// Tells one text from another. Null for none.
  static String? _keyOf(List<String> lines) => lines.isEmpty
      ? null
      : sha256.convert(utf8.encode(lines.join('\n'))).toString();

  static void _warn(String what, String path, Exception error) => DebugLog
      .instance
      .warning('Karaoké', 'Paroles générées $what : $path', error: error);
}
