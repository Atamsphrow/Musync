import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/library/data/music_scanner.dart';

/// A user-managed playback queue: a name, a snapshot of songs, and the index
/// of the song that was current when the queue was last active.
///
/// Songs are serialized in full (id, title, artist, album, duration,
/// file path, album id) rather than as bare paths: the queue is a snapshot
/// and must survive a restart even when the library has not been scanned yet.
/// A queue never depends on the library to resolve its own songs.
@immutable
class NamedQueue {
  /// Stable identifier used for persistence and for the default queue.
  final String id;

  final String name;

  final List<Song> songs;

  /// Index of the current song inside [songs]. Clamped defensively: it may
  /// have been persisted while the list was longer.
  final int currentIndex;

  /// Saved by itself when a list was played (« Synchronisées », « Récents »…),
  /// not created by the user: only these are pruned to the last
  /// `kMaxAutoQueues`.
  final bool auto;

  const NamedQueue({
    required this.id,
    required this.name,
    List<Song>? songs,
    this.currentIndex = 0,
    this.auto = false,
  }) : songs = songs ?? const [];

  int get length => songs.length;

  bool get isEmpty => songs.isEmpty;

  /// The song [currentIndex] points at, or null when the queue is empty.
  Song? get currentSong {
    if (songs.isEmpty) return null;
    return songs[currentIndex.clamp(0, songs.length - 1)];
  }

  /// Where playback should resume when this queue is activated.
  int get resumeIndex => songs.isEmpty ? 0 : currentIndex.clamp(0, songs.length - 1);

  NamedQueue copyWith({
    String? id,
    String? name,
    List<Song>? songs,
    int? currentIndex,
    bool? auto,
  }) {
    return NamedQueue(
      id: id ?? this.id,
      name: name ?? this.name,
      songs: songs ?? this.songs,
      currentIndex: currentIndex ?? this.currentIndex,
      auto: auto ?? this.auto,
    );
  }

  /// [withSongs] false: everything but the songs, stored apart.
  Map<String, dynamic> toJson({bool withSongs = true}) => {
        'id': id,
        'name': name,
        'currentIndex': currentIndex,
        if (auto) 'auto': true,
        if (withSongs) 'songs': songsToJson(),
      };

  List<Map<String, dynamic>> songsToJson() =>
      [for (final s in songs) _songToJson(s)];

  static List<Song> songsFromJson(Object? raw) => [
        if (raw is List)
          for (final song in raw)
            if (song is Map<String, dynamic>) _songFromJson(song),
      ];

  factory NamedQueue.fromJson(Map<String, dynamic> json) {
    return NamedQueue(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      currentIndex: (json['currentIndex'] as num?)?.toInt() ?? 0,
      auto: json['auto'] == true,
      songs: songsFromJson(json['songs']),
    );
  }

  /// True when the queue came back from storage with everything it needs:
  /// a non-empty id and name. Corrupt entries are dropped on load instead of
  /// crashing the whole list.
  bool get isValid => id.isNotEmpty && name.isNotEmpty;
}

/// Serialized next to [NamedQueue] on purpose: `Song` itself stays a pure
/// value object with no JSON knowledge, so tag/library refactors never have
/// to think about the queue store format.
Map<String, dynamic> _songToJson(Song song) => {
      'id': song.id,
      'title': song.title,
      'artist': song.artist,
      'album': song.album,
      'duration': song.duration,
      'filePath': song.filePath,
      'albumId': song.albumId,
    };

Song _songFromJson(Map<String, dynamic> json) => Song(
      id: migrateStoredSongId(
        (json['id'] as num?)?.toInt() ?? 0,
        json['filePath'] as String? ?? '',
        isIOS: Platform.isIOS,
      ),
      title: json['title'] as String? ?? '',
      artist: json['artist'] as String? ?? '',
      album: json['album'] as String? ?? '',
      duration: (json['duration'] as num?)?.toInt() ?? 0,
      filePath: json['filePath'] as String? ?? '',
      albumId: (json['albumId'] as num?)?.toInt(),
    );

/// Migration M121 : les ids iOS stockés sont des FNV-1a 32 bits, le hash
/// est passé en 64 bits (voir `MusicScanner.stableIdForPath`).
///
/// Un id stocké ne se convertit pas seul — mais chaque morceau stocké porte
/// aussi son `filePath`, dont l'id dérive : sur iOS, il est recalculé au
/// chargement, et l'ancien id devient le nouveau sans perte d'état (le
/// prochain `save()` réécrit la file avec les ids migrés). Côté Android
/// l'id est celui de MediaStore, pas un hash du chemin : il est conservé
/// tel quel. Sans chemin, il n'y a rien à recalculer : l'id stocké est
/// conservé (un morceau sans chemin ne peut de toute façon pas être joué).
///
/// `isIOS` est un paramètre — et non `Platform.isIOS` lu ici — pour que la
/// migration soit testable sous `flutter test` (Linux), où `Platform.isIOS`
/// est toujours faux.
@visibleForTesting
int migrateStoredSongId(int stored, String path, {required bool isIOS}) {
  if (!isIOS || path.isEmpty) return stored;
  return MusicScanner.stableIdForPath(path);
}
