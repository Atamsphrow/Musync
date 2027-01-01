/// PC : où en est la voix d'un morceau pendant qu'il est joué — où elle est
/// déjà partie, et dans combien de temps elle partira.
library;

import 'package:musync/features/karaoke/engine/removal_route.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Follows the worker through a song, for someone listening to it.
///
/// Where the voice is still there, the instrumental is the song itself: it can
/// be played as soon as the voice is gone somewhere, and to the end.
///
/// When the computer takes the voice away and writes the lyrics faster than
/// the music, the voice comes first: it must not come back, and the lyrics
/// follow while it is far enough away. A slower one cannot keep both up. It
/// sees to each stretch far enough ahead instead, for its lyrics to be there
/// in time as well.
class RemovalProgress {
  /// [pace]: how long a segment usually takes on this computer, if known.
  RemovalProgress(
    InstrumentalOpened opened, {
    Duration? pace,
    this._now = DateTime.now,
  }) : _plan = SeparationPlan(length: opened.length, segment: opened.segment),
       _pace = pace ?? const Duration(seconds: 2) {
    _since = _now();
  }

  /// How long the voice has to be gone for the instrumental to take over.
  static const Duration _smallestLead = Duration(seconds: 4);

  /// What the next segment may be late by.
  static const Duration _lateness = Duration(milliseconds: 500);

  /// What the work may be late by on what is left of it.
  static const double _delay = 1.25;

  /// How many more segments it takes, usually, to get to the end of a passage.
  static const int _segmentsToEnd = 2;

  final SeparationPlan _plan;
  final DateTime Function() _now;

  /// How long one segment takes, as of late. A guess to begin with.
  Duration _pace;
  bool _isPaceKnown = false;

  /// Null when there are no lyrics to write.
  WritingPace? writing;

  /// How long the segment under way takes, and since when it is.
  late Duration _next = _pace;
  late DateTime _since;

  /// How far ahead of the ear the voice has to be gone: until the next segment
  /// is done, too.
  Duration get _lead {
    final lead = _next + _lateness + RemovalRoute.readAhead;
    return lead > _smallestLead ? lead : _smallestLead;
  }

  void add(SegmentDone event) {
    _plan.markDone(event.index);
    _next = event.next;
    writing = event.writing;
    _since = _now();
    _pace = _isPaceKnown ? _pace * 0.7 + event.took * 0.3 : event.took;
    _isPaceKnown = true;
  }

  /// How long a segment will probably take.
  Duration get pace => _pace;

  /// Whether the voice goes faster than the music, even with some delay.
  bool get keepsUp => _pace * _delay < _step;

  /// Whether the music goes faster than the voice and the lyrics together.
  bool get isRushed => writing != null && _fullPace * _delay >= _step;

  /// How long a segment takes with its lyrics.
  Duration get _fullPace => _pace + (writing?.perSegment ?? Duration.zero);

  /// How much further each segment goes.
  Duration get _step => durationOf(_plan.startOf(1));

  /// Which way to go through the song for someone who will be done with the
  /// next segment [first] from now.
  RemovalRoute routeFrom(Duration first, {required bool isPlaying}) =>
      switch (writing) {
        final writing? when isRushed => RemovalRoute(
          // The passage has to be heard to its end, then written.
          first: first + _pace * _segmentsToEnd + writing.passage,
          pace: _fullPace,
          isPlaying: isPlaying,
        ),
        _ => RemovalRoute(first: first, pace: _pace, isPlaying: isPlaying),
      };

  /// Of the whole song, from 0 to 1.
  double get done => _plan.progress;

  bool get isFinished => _plan.isFinished;

  /// Whether the instrumental is to be played instead of the song from
  /// [position] on: the voice is gone there for a while, or will be further on.
  bool takesOverAt(Duration position) => _takesOver(_plan, samplesIn(position));

  bool _takesOver(SeparationPlan plan, int sample) {
    final stretch = plan.clearAfter(sample);
    if (stretch == null) return false;
    final (from, to) = stretch;
    if (from > sample || to == plan.length) return true;
    // Nothing better is to be expected of a slow computer.
    return durationOf(to - sample) >= (keepsUp ? _lead : _smallestLead);
  }

  /// Whether the voice is gone from the instrumental at [position], and not
  /// about to be back.
  bool isGoneAt(Duration position) {
    final sample = samplesIn(position);
    return _startOfNext(_plan, sample) == sample;
  }

  /// Where the voice goes for someone listening from [sample] on: there, if it
  /// is gone already. Null when it stays to the end.
  static int? _startOfNext(SeparationPlan plan, int sample) {
    final stretch = plan.clearAfter(sample);
    if (stretch == null) return null;
    final (from, to) = stretch;
    // The player has read that far already.
    final isOver =
        to < plan.length && durationOf(to - sample) < RemovalRoute.readAhead;
    return isOver ? plan.clearAfter(to)?.$1 : from;
  }

  /// Whether the voice had gone somewhere before [position].
  bool hasGoneBefore(Duration position) {
    final sample = samplesIn(position);
    final first = _plan.clearAfter(0);
    return first != null && first.$1 < sample;
  }

  /// How long until the voice goes or comes back, for someone who listens to
  /// the instrumental from [position] on as it is. Null when it will not.
  Duration? untilTurn(Duration position) {
    final sample = samplesIn(position);
    final start = _startOfNext(_plan, sample);
    if (start == null) return null;
    if (start > sample) return durationOf(start - sample);
    final end = _plan.clearUntil(sample);
    return end == _plan.length
        ? null
        : durationOf(end - sample) - RemovalRoute.readAhead;
  }

  /// How long until the voice goes, listening from [position], once the
  /// instrumental [hasTakenOver] or will: the work to come is gone through in
  /// advance, at the pace of the work done. Null when it will not.
  Duration? waitFrom(
    Duration position, {
    required bool playing,
    required bool hasTakenOver,
  }) {
    final plan = _plan.copy();
    var wait = Duration.zero;
    var next = _untilNext;
    while (true) {
      final sample = samplesIn(playing ? position + wait : position);
      if (hasTakenOver || _takesOver(plan, sample)) {
        final from = _startOfNext(plan, sample);
        if (from == sample) return wait;
        final rest = from == null ? null : durationOf(from - sample);
        // Nothing else will be done before.
        if (playing && rest != null && rest <= next) return wait + rest;
      }
      final route = routeFrom(next, isPlaying: playing);
      final index = route.next(plan, sample);
      if (index == null) return null;
      plan.markDone(index);
      wait += next;
      next = _pace;
    }
  }

  Duration get _untilNext {
    final left = _next - _now().difference(_since);
    return left.isNegative ? Duration.zero : left;
  }

  /// Whether the voice can be left alone for [time] to see to the lyrics, by
  /// someone listening from [position] on.
  bool canWrite(Duration position, Duration time) =>
      isRushed || canWait(position, time * (writing?.share ?? 1));

  /// Whether the voice would still stay away from [position] on if nothing
  /// more was done to it for a [pause].
  bool canWait(Duration position, Duration pause) {
    final sample = samplesIn(position);
    final clear = _plan.clearUntil(sample);
    if (clear >= _plan.length) return true;
    final lead = durationOf(clear - sample);
    final work = _pace * (_plan.leftFrom(sample) * _delay) + pause;
    return lead >= _lead + pause &&
        work <= durationOf(_plan.length - sample) - _lead;
  }
}
