/// PC : de quel passage enlever la voix ensuite pendant que le morceau est
/// joué, et ce qu’on entend alors, d’un ordinateur rapide à un ordinateur
/// bien plus lent que la musique.
library;

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/removal_lanes.dart';
import 'package:musync/features/karaoke/engine/removal_route.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';

/// What the network takes at once: 7.8 s, a segment starting every 5.85 s.
const int _segment = 343980;
const double _stride = 5.85;
const int _rate = 44100;

/// How far ahead of the ear the player reads.
const double _readAhead = 1.5;

/// How long it takes to get everything ready.
const double _opening = 1.3;

Duration _of(double seconds) =>
    Duration(microseconds: (seconds * 1000000).round());

SeparationPlan _planOf(double length) =>
    SeparationPlan(length: (length * _rate).round(), segment: _segment);

/// Where the voice is not heard, from one second to another.
typedef _Stretch = ({double from, double to});

/// Plays a song of [length] seconds, from its start, while lanes of these
/// [paces], in seconds for a segment, take its voice away. Those that came too
/// [late] were to be done before they were heard.
({List<_Stretch> gone, List<int> late}) _play(
  double length,
  List<double> paces, {
  double unevenness = 0,
}) {
  final random = math.Random(7);
  final plan = _planOf(length);
  final lanes = [for (final _ in paces) RemovalLane((sound) async => sound)];
  // As of the first segment of each: the worker has to guess before that.
  for (final (i, pace) in paces.indexed) {
    lanes[i].pace = _of(pace);
  }
  final start = DateTime(2026);
  final doneAt = List.filled(plan.count, double.infinity);
  final free = {for (final (i, _) in paces.indexed) i: _opening};
  final doing = <int, int>{};
  // For the next time the song is played.
  final spare = <int>{};
  final late = <int>[];
  while (free.isNotEmpty) {
    final MapEntry(key: i, value: time) = free.entries.reduce(
      (a, b) => b.value < a.value ? b : a,
    );
    free.remove(i);
    if (doing.remove(i) case final index?) {
      plan.markDone(index);
      doneAt[index] = time;
      final isLate = time + _readAhead > plan.endOf(index) / _rate;
      if (isLate && !spare.contains(index)) late.add(index);
    }
    if (time >= length) continue;
    final now = start.add(_of(time));
    final own = lanes[i].pace!;
    final next = RemovalRoute(first: own, pace: lanes.pace, isPlaying: true)
        .next(
          plan,
          samplesIn(_of(time)),
          spared: lanes.doneBefore(lanes[i], now: now, estimate: own),
        );
    if (next == null) continue;
    if (next < plan.segmentAt(samplesIn(_of(time)))) spare.add(next);
    plan.take(next);
    lanes[i].begin(now, own);
    doing[i] = next;
    free[i] =
        time + paces[i] * (1 + unevenness * (2 * random.nextDouble() - 1));
  }

  // What is read of the file is what is in it by then.
  bool isGone(double ear) {
    final sample = samplesIn(_of(ear));
    for (var index = 0; index < plan.count; index++) {
      if (sample < plan.startOf(index) || sample >= plan.endOf(index)) continue;
      if (doneAt[index] <= ear - _readAhead) return true;
    }
    return false;
  }

  final gone = <_Stretch>[];
  double? from;
  for (var ear = 0.0; ear < length; ear += 0.05) {
    if (isGone(ear)) {
      from ??= ear;
    } else if (from != null) {
      gone.add((from: from, to: ear));
      from = null;
    }
  }
  if (from != null) gone.add((from: from, to: length));
  return (gone: gone, late: late);
}

double _shareOf(List<_Stretch> gone, double length) =>
    gone.fold(0.0, (sum, it) => sum + it.to - it.from) / length;

void main() {
  const length = 210.0;

  group('un ordinateur plus rapide que la musique', () {
    test('la voix part vite, et ne revient pas', () {
      for (final pace in [0.4, 1.0, 2.0, 3.0, 4.0, 5.0, 5.6]) {
        final (:gone, :late) = _play(length, [pace]);
        final reason = '$pace s';
        expect(gone, hasLength(1), reason: reason);
        expect(gone.single.to, closeTo(length, 0.1), reason: reason);
        expect(
          gone.single.from,
          lessThan(_opening + pace + 2 + _stride),
          reason: reason,
        );
        expect(late, isEmpty, reason: reason);
      }
    });

    test('commence par ce qui s’entend, s’il peut continuer à temps', () {
      final plan = _planOf(length);
      int? first(double pace, {double at = 0}) => RemovalRoute(
        first: _of(pace),
        pace: _of(pace),
        isPlaying: true,
      ).next(plan, samplesIn(_of(at)));
      expect(first(2), 0);
      // Clear until 7.8 s, and nothing more before 8 s.
      expect(first(4), 1);
      expect(first(2, at: 60), 10);
    });
  });

  group('un ordinateur plus lent que la musique', () {
    const paces = [6.2, 7.0, 8.8, 11.7, 13.5, 17.5];

    test('va plus loin, pour que la voix parte tout un passage', () {
      for (final pace in paces) {
        final (:gone, :late) = _play(length, [pace]);
        final reason = '$pace s : $gone';
        for (final (:from, :to) in gone.take(gone.length - 1)) {
          expect(to - from, greaterThan(20), reason: reason);
        }
        expect(late, isEmpty, reason: reason);
        // As much of the song as this computer can do meanwhile, nearly.
        expect(
          _shareOf(gone, length),
          greaterThan(0.75 * _stride / pace),
          reason: reason,
        );
      }
    });

    test('sans attendre plus qu’il ne faut', () {
      for (final pace in paces) {
        final (:gone, late: _) = _play(length, [pace]);
        final behind = 3 * (pace - _stride);
        expect(
          gone.first.from,
          lessThan(_opening + pace + 2 + behind + _stride),
          reason: '$pace s',
        );
      }
    });

    test('même s’il n’est pas régulier', () {
      for (final pace in paces) {
        final (:gone, late: _) = _play(length, [pace], unevenness: 0.25);
        expect(
          _shareOf(gone, length),
          greaterThan(0.65 * _stride / pace),
          reason: '$pace s : $gone',
        );
      }
    });

    test('trop lent pour ce morceau, il fait au moins sa fin', () {
      final (:gone, late: _) = _play(60, [25]);
      expect(gone.single.to, closeTo(60, 0.1));
      expect(gone.single.to - gone.single.from, greaterThan(5));
    });
  });

  test('à deux, ils se partagent ce qui vient', () {
    // Neither would do on its own.
    final (:gone, :late) = _play(length, [13.5, 8.5]);
    expect(_shareOf(gone, length), greaterThan(0.85));
    expect(late, isEmpty);
    // With a good card, as if it was alone.
    final (gone: withCard, late: _) = _play(length, [9, 1]);
    expect(withCard, hasLength(1));
    expect(withCard.single.from, lessThan(10));
  });

  test('revenu en arrière, il rejoint ce qui est déjà fait', () {
    final plan = _planOf(length);
    for (var index = 8; index < 20; index++) {
      plan.markDone(index);
    }
    final order = <int>[];
    for (var time = 10.0; order.length < 6; time += 4) {
      final next = RemovalRoute(
        first: _of(4),
        pace: _of(4),
        isPlaying: true,
      ).next(plan, samplesIn(_of(time)))!;
      plan.markDone(next);
      order.add(next);
    }
    expect(order, [3, 4, 5, 6, 7, 20]);
  });

  test('en pause, rien ne presse : dans l’ordre, à partir de là', () {
    final plan = _planOf(length);
    final route = RemovalRoute(first: _of(20), pace: _of(20), isPlaying: false);
    expect(route.next(plan, 0), 0);
    // The player has read a little further than what was heard.
    expect(route.next(plan, samplesIn(_of(30))), 5);
    expect(route.next(plan, samplesIn(_of(28.5))), 5);
    expect(route.next(plan, samplesIn(_of(30)), spared: 2), 7);
  });

  test('ce qui ne peut plus l’être à temps l’est pour la prochaine fois', () {
    final plan = _planOf(length);
    for (var index = 0; index < plan.count - 1; index++) {
      if (index != 3 && index != 20) plan.markDone(index);
    }
    final route = RemovalRoute(first: _of(10), pace: _of(10), isPlaying: true);
    final nearEnd = samplesIn(_of(length - 5));
    expect(route.next(plan, nearEnd), 3);
    plan.take(3);
    expect(route.next(plan, nearEnd), 20);
    expect(route.next(plan, nearEnd, spared: 1), plan.count - 1);
    plan
      ..markDone(3)
      ..markDone(20)
      ..markDone(plan.count - 1);
    expect(route.next(plan, nearEnd), isNull);
  });
}
