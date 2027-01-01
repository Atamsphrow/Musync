/// PC : de quel passage enlever la voix ensuite, pour quelqu'un qui écoute le
/// morceau : elle doit être partie quand l'oreille y arrive.
library;

import 'dart:math' as math;

import 'package:musync/features/karaoke/engine/separation_plan.dart';

/// What to see to next in a song.
///
/// While it is being played, a computer faster than the music starts where the
/// ear is about to be, and stays ahead of it to the end. A slower one would run
/// after the ear for the whole song, always a little too late. It goes further
/// ahead instead, just enough to have a whole stretch ready in time, until the
/// ear catches up with it; then it does the same again.
class RemovalRoute {
  /// The next segment will be done [first] from now, and each of the following
  /// ones a [pace] later.
  RemovalRoute({
    required Duration first,
    required Duration pace,
    required this.isPlaying,
  }) : _first = samplesIn(first + readAhead + _lateness),
       _pace = samplesIn(pace);

  /// How far ahead of the ear the player reads.
  static const Duration readAhead = Duration(milliseconds: 1500);

  /// What the next segment may be late by.
  static const Duration _lateness = Duration(milliseconds: 500);

  /// How long the voice has to be gone, for it not to come and go all the time:
  /// a verse, about.
  static final int _stretch = samplesIn(const Duration(seconds: 25));

  /// How far the player will have read by then, from where the ear is now.
  final int _first;
  final int _pace;

  /// Otherwise there is nothing to run after.
  final bool isPlaying;

  /// The segment of [plan] to do next, for an ear that is at [sample]. The
  /// [spared] first ones are left to others. Null when nothing else is left to
  /// do.
  int? next(SeparationPlan plan, int sample, {int spared = 0}) {
    if (!isPlaying) {
      return plan.nextFor(sample + samplesIn(readAhead), spared: spared);
    }
    final read = sample + _first;
    for (var index = plan.segmentAt(read); index < plan.count; index++) {
      if (!plan.isSeenTo(index) && _isWorth(plan, index, read)) {
        return plan.nextFor(plan.startOf(index), spared: spared);
      }
    }
    // It is too late for the rest: it will be there next time.
    return plan.nextFor(0, spared: spared);
  }

  /// Whether the voice would be gone for long enough around [index], if it was
  /// done once the player has [read] that far, then the next ones.
  bool _isWorth(SeparationPlan plan, int index, int read) {
    if (read >= plan.endOf(index)) return false;
    final from = _startOfStretch(plan, index, read);
    for (var last = index; last < plan.count - 1; last++) {
      final end = plan.endOf(last);
      if (end - from >= _stretch) return true;
      if (plan.isSeenTo(last + 1)) continue;
      read += _pace;
      if (read > end) return false;
    }
    return true;
  }

  /// Where the voice would have left, if [index] was done by then: with the
  /// segments before it, when they are done too and it is not too late to go on
  /// from them.
  static int _startOfStretch(SeparationPlan plan, int index, int read) {
    var first = index;
    if (index > 0 && plan.endOf(index - 1) >= read) {
      while (first > 0 && plan.isSeenTo(first - 1)) {
        first--;
      }
    }
    return first < index
        ? plan.startOf(first)
        : math.max(read, plan.startOf(index));
  }
}
