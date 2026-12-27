/// PC : dans quel ordre enlever la voix d'un morceau, et où elle ne s'entend
/// déjà plus.
library;

import 'dart:math' as math;

/// A track cut into the overlapping segments the voice is removed from, one
/// after the other.
class SeparationPlan {
  SeparationPlan({required this.length, required this.segment})
    : overlap = segment ~/ 4,
      count = math.max(
        1,
        ((length - segment ~/ 4) / (segment - segment ~/ 4)).ceil(),
      );

  /// In samples, like everything here: the track, then what the model takes
  /// at once.
  final int length;
  final int segment;

  /// What a segment shares with the next one, to pass smoothly from one to
  /// the other: a quarter, as in Demucs.
  final int overlap;

  final int count;
  final Set<int> _done = {};
  final Set<int> _taken = {};

  int get _stride => segment - overlap;

  int startOf(int index) => index * _stride;

  int endOf(int index) => math.min(startOf(index) + segment, length);

  void markDone(int index) => _done.add(index);

  /// Somebody sees to [index]: it is no longer to be done [nextFor] anyone.
  void take(int index) => _taken.add(index);

  /// Whoever took [index] could not do it.
  void giveBack(int index) => _taken.remove(index);

  bool get isFinished => _done.length == count;

  /// From 0 to 1.
  double get progress => _done.length / count;

  SeparationPlan copy() =>
      SeparationPlan(length: length, segment: segment).._done.addAll(_done);

  /// How many segments are left to do to listen from [sample] to the end.
  int leftFrom(int sample) {
    var left = 0;
    for (var index = _segmentAt(sample); index < count; index++) {
      if (!_done.contains(index)) left++;
    }
    return left;
  }

  int _segmentAt(int sample) => (sample ~/ _stride).clamp(0, count - 1);

  /// What to do next for someone listening at [sample]: what they are about
  /// to hear, up to the end, then what comes before. The [spared] first ones
  /// are left to others. Null when nothing else is left to do.
  int? nextFor(int sample, {int spared = 0}) {
    final current = _segmentAt(sample);
    return [for (var i = 0; i < count; i++) (current + i) % count]
        .where((index) => !_done.contains(index) && !_taken.contains(index))
        .elementAtOrNull(spared);
  }

  /// What will not change any more now that [index] is done, and still could
  /// before: from one sample to another. What it shares with a segment that is
  /// still to be done waits for it, and so do [margin] samples beside that.
  (int, int) settledBy(int index, {required int margin}) {
    final (start, end) = (startOf(index), endOf(index));
    final isAfterDone = _done.contains(index - 1);
    final isBeforeDone = _done.contains(index + 1);
    final from = index == 0
        ? 0
        : start + (isAfterDone ? -margin : overlap + margin);
    final to = index == count - 1
        ? length
        : end + (isBeforeDone ? margin : -overlap - margin);
    return (math.min(from, length), math.min(to, length));
  }

  /// Up to where the voice is gone for someone listening from [sample] on;
  /// [sample] itself when it still is there.
  int clearUntil(int sample) {
    var index = _segmentAt(sample);
    if (!_done.contains(index)) index--;
    if (!_done.contains(index) || endOf(index) <= sample) return sample;
    while (_done.contains(index + 1)) {
      index++;
    }
    return endOf(index);
  }
}
