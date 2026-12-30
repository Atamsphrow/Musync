/// PC : les morceaux à préparer d'avance pour le karaoké, et où ils en sont.
library;

import 'package:flutter/foundation.dart';
import 'package:musync/features/library/data/models/song.dart';

@immutable
class QueuePlan {
  const QueuePlan._(
    this.songs, {
    required this.left,
    required this.isWhole,
    this.failed = 0,
  });

  /// As many of [songs] as can be kept: the first ones before the others.
  factory QueuePlan.of(Iterable<Song> songs) {
    final chosen = <Song>{};
    var length = Duration.zero;
    var isWhole = true;
    for (final song in songs) {
      if (chosen.contains(song)) continue;
      final next = length + _lengthOf(song);
      if (next > _most) {
        isWhole = false;
        continue;
      }
      chosen.add(song);
      length = next;
    }
    final all = [...chosen];
    return QueuePlan._(all, left: all, isWhole: isWhole);
  }

  /// How much music is prepared at most: a gigabyte and a half, out of the two
  /// the instrumentals may take.
  static const Duration _most = Duration(hours: 2);

  /// Of a song that does not say.
  static const Duration _usual = Duration(minutes: 5);

  static Duration _lengthOf(Song song) =>
      song.duration > 0 ? Duration(milliseconds: song.duration) : _usual;

  /// The next one first.
  final List<Song> songs;

  /// Those that are not ready yet.
  final List<Song> left;

  /// Whether none had to be left out.
  final bool isWhole;

  /// How many could not be made ready.
  final int failed;

  int get total => songs.length;

  bool get isOver => left.isEmpty;

  /// How many are ready.
  int get ready => total - left.length - failed;

  /// The same, once it is known which songs are [left], and that [failed] of
  /// the others will not be ready.
  QueuePlan at({required List<Song> left, required int failed}) =>
      QueuePlan._(songs, left: left, isWhole: isWhole, failed: failed);
}
