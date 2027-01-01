/// Finds the tracks of a settings export again on another device.
///
/// An export names tracks by their path, and no path is the same on a phone
/// and on a PC. The export therefore also says what each track is — title,
/// artist, length — and the import looks for the same one in the library it
/// arrives in.
library;

import 'package:musync/features/library/data/favorites_store.dart';
import 'package:musync/features/library/data/models/song.dart';

/// How far apart two readings of one track's length may be: MediaStore and
/// the PC scanner do not measure it the same way.
const int _lengthToleranceMs = 3000;

/// More than any real path has folders worth comparing.
const int _maxFolders = 12;

/// What a path is made of, whichever system wrote it.
List<String> _parts(String path) => [
  for (final part in path.split(RegExp(r'[/\\]')))
    if (part.isNotEmpty) part.toLowerCase(),
];

String _normalized(String text) => text.trim().toLowerCase();

/// Maps every path of [paths] found in [songs] to the path it has there.
///
/// A path the library already lists maps to itself. For the others, the same
/// file name comes first — confirmed by the length, or by the folder when no
/// length is known — then the same title, artist and length. A track that
/// could be several is left out rather than guessed, and two paths never lead
/// to the same track.
Map<String, String> matchTracks({
  required Iterable<String> paths,
  required Map<String, FavoriteKey> described,
  required List<Song> songs,
}) {
  final wanted = paths.toSet();
  final here = {for (final song in songs) song.filePath};
  final found = {
    for (final path in wanted)
      if (here.contains(path)) path: path,
  };
  final taken = {...found.values};

  final byName = <String, List<Song>>{};
  final byTitle = <String, List<Song>>{};
  for (final song in songs) {
    final parts = _parts(song.filePath);
    if (parts.isNotEmpty) (byName[parts.last] ??= []).add(song);
    (byTitle[_normalized(song.title)] ??= []).add(song);
  }

  for (final path in wanted) {
    if (found.containsKey(path)) continue;
    final parts = _parts(path);
    if (parts.isEmpty) continue;
    final track = described[path];
    final song =
        _sameFile(parts, track, byName[parts.last] ?? const [], taken) ??
        (track == null
            ? null
            : _sameTrack(
                track,
                byTitle[_normalized(track.title)] ?? const [],
                taken,
              ));
    if (song == null) continue;
    taken.add(song.filePath);
    found[path] = song.filePath;
  }
  return found;
}

/// Null when one of the two lengths is unknown.
bool? _sameLength(FavoriteKey? track, Song song) =>
    track == null || track.durationMs <= 0 || song.duration <= 0
    ? null
    : (track.durationMs - song.duration).abs() <= _lengthToleranceMs;

/// Folders shared by both paths, counted up from the file.
int _sharedFolders(List<String> a, List<String> b) {
  var count = 0;
  while (count < _maxFolders &&
      count + 2 <= a.length &&
      count + 2 <= b.length &&
      a[a.length - 2 - count] == b[b.length - 2 - count]) {
    count++;
  }
  return count;
}

Song? _sameFile(
  List<String> parts,
  FavoriteKey? track,
  List<Song> sameName,
  Set<String> taken,
) {
  Song? best;
  var bestFolders = -1;
  var tied = false;
  for (final song in sameName) {
    if (taken.contains(song.filePath)) continue;
    final folders = _sharedFolders(parts, _parts(song.filePath));
    final sameLength = _sameLength(track, song);
    // « 01.mp3 » alone says nothing: without a length, the folder has to
    // agree too.
    if (sameLength == false || (sameLength == null && folders == 0)) continue;
    if (folders > bestFolders) {
      best = song;
      bestFolders = folders;
      tied = false;
    } else if (folders == bestFolders) {
      tied = true;
    }
  }
  return tied ? null : best;
}

Song? _sameTrack(FavoriteKey track, List<Song> sameTitle, Set<String> taken) {
  if (_normalized(track.title).isEmpty) return null;
  final same = [
    for (final song in sameTitle)
      if (!taken.contains(song.filePath) &&
          _normalized(song.artist) == _normalized(track.artist) &&
          _sameLength(track, song) == true)
        song,
  ];
  return same.length == 1 ? same.single : null;
}
