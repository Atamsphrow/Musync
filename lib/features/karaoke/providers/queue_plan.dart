/// PC : les morceaux de la file d'attente à préparer d'avance pour le karaoké.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:musync/features/library/data/models/song.dart';

@immutable
class QueuePlan {
  const QueuePlan._(this.left, {required this.total, this.failed = 0});

  /// The songs of [queue] from the one at [from] on, then those before it: as
  /// many as can be kept.
  factory QueuePlan.of(List<Song> queue, {required int from}) {
    final start = math.max(0, from);
    final chosen = <Song>{};
    var length = Duration.zero;
    for (final song in [...queue.skip(start), ...queue.take(start)]) {
      final next = length + Duration(milliseconds: song.duration);
      if (next > _most || !chosen.add(song)) continue;
      length = next;
    }
    return QueuePlan._([...chosen], total: chosen.length);
  }

  /// How much music is prepared at most: a gigabyte and a half, out of the two
  /// the instrumentals may take.
  static const Duration _most = Duration(hours: 2);

  /// Those that are not ready yet, the next first.
  final List<Song> left;
  final int total;

  /// How many could not be.
  final int failed;

  bool get isOver => left.isEmpty;

  /// How many are ready.
  int get ready => total - left.length - failed;

  /// Nothing more is to be done for [song].
  QueuePlan without(Song song, {required bool isReady}) => QueuePlan._(
    [
      for (final other in left)
        if (other != song) other,
    ],
    total: total,
    failed: failed + (isReady ? 0 : 1),
  );
}
