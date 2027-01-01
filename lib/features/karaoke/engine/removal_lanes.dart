/// PC : le processeur et la carte graphique, qui enlèvent la voix d'un même
/// morceau en même temps, chacun à son allure.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Finds the voice in the [sound] of a segment, as a `VoiceModel` does.
typedef VoiceFinder = Future<Float32List> Function(Float32List sound);

/// One of those that take the voice away, one segment after the other.
class RemovalLane {
  RemovalLane(this.findVoice);

  final VoiceFinder findVoice;

  /// How long its latest segment took; null before the first one.
  Duration? pace;

  /// When it will probably be done with what it is doing, and see to the next
  /// thing; null while there is none for it.
  DateTime? _busyUntil;

  void begin(DateTime now, Duration estimate) => _busyUntil = now.add(estimate);

  void pause() => _busyUntil = null;

  /// In segments per microsecond.
  double get _rate => switch (pace) {
    null => 0,
    final pace => 1 / math.max(1, pace.inMicroseconds),
  };
}

/// Those that work on the same song.
extension RemovalLanes on List<RemovalLane> {
  double get _rate => fold(0, (sum, lane) => sum + lane._rate);

  /// How long a segment takes, all of them together. One has to be done.
  Duration get pace => Duration(microseconds: (1 / _rate).round());

  /// How long it may be until one of them is done with a segment.
  Duration get longestWait =>
      [for (final lane in this) ?lane.pace].reduce((a, b) => a < b ? a : b);

  /// How much of the work [lane] does, from 0 to 1.
  double shareOf(RemovalLane lane) =>
      lane.pace == null ? 0 : lane._rate / _rate;

  /// How many segments the others will have done by the time [lane], from
  /// [now] on, has done one in [estimate]. They had better be left to them: the
  /// ear is about to reach them, and would have to wait for the slowest one.
  int doneBefore(
    RemovalLane lane, {
    required DateTime now,
    required Duration estimate,
  }) {
    var count = 0;
    for (final other in this) {
      final free = other._busyUntil;
      if (other == lane || free == null) continue;
      final start = free.isBefore(now) ? now : free;
      final left = now.add(estimate).difference(start).inMicroseconds;
      count += math.max(0, (left * other._rate).floor());
    }
    return count;
  }
}
