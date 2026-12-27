/// PC : quand passer d'un morceau à son instrumental, encore en cours
/// d'écriture.
library;

import 'dart:math' as math;

import 'package:musync/features/karaoke/engine/separation_plan.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Follows the worker through a song, for someone listening to it.
///
/// The instrumental takes over once the voice is gone up to the end of the
/// song, or will be by the time the ear gets there: it must not come back
/// halfway through.
class RemovalProgress {
  /// [pace]: how long a segment usually takes on this computer, if known.
  RemovalProgress(InstrumentalOpened opened, {Duration? pace})
    : _plan = SeparationPlan(length: opened.length, segment: opened.segment),
      _pace = pace ?? const Duration(seconds: 3);

  /// How far ahead of the ear the voice has to be gone, at least.
  static const Duration _smallestLead = Duration(seconds: 4);

  /// Under this, it is about to be heard again: the player reads the file more
  /// than a second in advance.
  static const Duration _leastLead = Duration(milliseconds: 1500);

  /// What the next segment may be late by.
  static const Duration _lateness = Duration(milliseconds: 500);

  /// What the work may be late by on what is left of it.
  static const double _delay = 1.25;

  /// The rate of the instrumental.
  static const int _rate = 44100;

  final SeparationPlan _plan;

  /// How long one segment takes, as of late. A guess to begin with.
  Duration _pace;
  bool _isPaceKnown = false;

  /// How long until the next segment is done.
  late Duration _next = _pace;

  /// How far ahead of the ear the voice has to be gone: until the next segment
  /// is done, too.
  Duration get _lead {
    final lead = _next + _lateness + _leastLead;
    return lead > _smallestLead ? lead : _smallestLead;
  }

  void add(SegmentDone event) {
    _plan.markDone(event.index);
    _next = event.next;
    _pace = _isPaceKnown ? _pace * 0.7 + event.took * 0.3 : event.took;
    _isPaceKnown = true;
  }

  /// How long the next segment will probably take.
  Duration get pace => _pace;

  /// Of the whole song, from 0 to 1.
  double get done => _plan.progress;

  bool get isFinished => _plan.isFinished;

  /// Whether the instrumental can be listened to from [position] on.
  /// [already]: it is being listened to; a shorter lead will do then.
  bool isClearFrom(Duration position, {required bool already}) =>
      _isClear(_plan, position, already: already);

  /// Whether the instrumental would still be fit to be listened to from
  /// [position] on if nothing more was done to it for a [pause].
  bool canWait(Duration position, Duration pause) =>
      _isClear(_plan, position, already: false, pause: pause);

  bool _isClear(
    SeparationPlan plan,
    Duration position, {
    required bool already,
    Duration pause = Duration.zero,
  }) {
    final heard = _sampleAt(position);
    final clear = plan.clearUntil(heard);
    if (clear >= plan.length || plan.isFinished) return true;
    final lead = _durationOf(clear - heard);
    if (already) return lead >= _leastLead;
    final work = _pace * (plan.leftFrom(heard) * _delay) + pause;
    return lead >= _lead + pause &&
        work <= _durationOf(plan.length - heard) - _lead;
  }

  /// How long until then, listening from [position]: the work to come is
  /// gone through in advance, at the pace of the work done.
  Duration waitFrom(Duration position, {required bool playing}) {
    final plan = _plan.copy();
    var wait = Duration.zero;
    while (true) {
      final at = playing ? position + wait : position;
      if (_isClear(plan, at, already: false)) return wait;
      final next = plan.nextFor(_sampleAt(at + _pace));
      if (next == null) return wait;
      plan.markDone(next);
      wait += _pace;
    }
  }

  int _sampleAt(Duration position) =>
      math.max(0, position.inMicroseconds * _rate ~/ 1000000);

  Duration _durationOf(int samples) =>
      Duration(microseconds: samples * 1000000 ~/ _rate);
}
