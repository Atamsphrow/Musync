/// PC : la carte graphique et le processeur sur un même morceau — qui prend
/// quel passage, et ce que vaut une carte quand les deux travaillent.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/card_probe.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/removal_lanes.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';

/// How it went: when each segment was done, in seconds, and which ones each
/// lane did.
typedef _Outcome = ({List<double> times, List<List<int>> byLane});

/// Has lanes of these [paces], in seconds, see to a song of [count] segments,
/// from the first one on. They may join one after the other, at [starts], and
/// be off their pace by [unevenness].
_Outcome _work(
  List<double> paces, {
  List<double>? starts,
  int count = 36,
  double unevenness = 0,
}) {
  final random = math.Random(3);
  Duration seconds(double value) =>
      Duration(microseconds: (value * 1000000).round());
  final plan = SeparationPlan(length: 100 + 300 * count, segment: 400);
  expect(plan.count, count);
  final lanes = [for (final _ in paces) RemovalLane((sound) async => sound)];
  final joined = <RemovalLane>[];
  final _Outcome outcome = (
    times: List.filled(count, 0),
    byLane: [for (final _ in paces) []],
  );
  // When each one will move, unless it is waiting for something to do.
  final moves = {
    for (final (i, _) in paces.indexed) i: starts?.elementAt(i) ?? 0.0,
  };
  final doing = <int, ({int index, double took})>{};
  final waiting = <int>{};

  void giveWork(int i, double time) {
    final now = DateTime(2026).add(seconds(time));
    final estimate = lanes[i].pace ?? const Duration(seconds: 3);
    final index = plan.nextFor(
      0,
      spared: joined.doneBefore(lanes[i], now: now, estimate: estimate),
    );
    if (index == null) {
      waiting.add(i);
      lanes[i].pause();
      return;
    }
    waiting.remove(i);
    plan.take(index);
    final took = paces[i] * (1 + unevenness * (2 * random.nextDouble() - 1));
    doing[i] = (index: index, took: took);
    moves[i] = time + took;
    lanes[i].begin(now, estimate);
  }

  while (!plan.isFinished) {
    final MapEntry(key: i, value: time) = moves.entries.reduce(
      (a, b) => b.value < a.value ? b : a,
    );
    moves.remove(i);
    switch (doing.remove(i)) {
      case null:
        joined.add(lanes[i]);
      case (:final index, :final took):
        plan.markDone(index);
        outcome.times[index] = time;
        outcome.byLane[i].add(index);
        lanes[i].pace = seconds(took);
    }
    // Those that were waiting hear of it first.
    for (final lane in [...waiting, i]) {
      giveWork(lane, time);
    }
  }
  return outcome;
}

double _end(_Outcome outcome) => outcome.times.reduce(math.max);

/// How long a segment takes when they are all at it.
double _together(List<double> paces) =>
    1 / paces.fold(0, (sum, pace) => sum + 1 / pace);

void main() {
  group('à deux sur un morceau', () {
    // The card, next to a processor that takes 2.2 seconds.
    const cards = [0.2, 0.7, 1.0, 1.4, 2.2, 3.0, 5.0, 9.0];

    test('chaque passage une fois, presque aussi vite qu’il se peut', () {
      for (final card in cards) {
        for (final unevenness in [0.0, 0.2]) {
          final paces = [2.2, card];
          final outcome = _work(paces, unevenness: unevenness);
          final reason = 'carte : $card s, à $unevenness près';
          expect(outcome.byLane.expand((it) => it).toList()..sort(), [
            for (var i = 0; i < 36; i++) i,
          ], reason: reason);
          expect(
            _end(outcome),
            lessThan(36 * _together(paces) * 1.1 + paces.reduce(math.max)),
            reason: reason,
          );
        }
      }
    });

    test('la voix s’en va dans l’ordre où on l’entend', () {
      for (final card in cards) {
        final paces = [2.2, card];
        final outcome = _work(paces);
        for (var count = 1; count <= 36; count++) {
          expect(
            outcome.times.take(count).reduce(math.max),
            lessThan(count * _together(paces) + 1.5 * paces.reduce(math.max)),
            reason: 'carte : $card s, les $count premiers',
          );
        }
      }
    });

    test('la carte prend sa part dès qu’elle est prête', () {
      final paces = [2.2, 1.1];
      final outcome = _work(paces, starts: [0, 12]);
      final [onProcessor, onCard] = outcome.byLane;
      expect(onProcessor.take(6), [0, 1, 2, 3, 4, 5]);
      expect(onCard.length, greaterThan(onProcessor.length));
      expect(_end(outcome), lessThan(12 + 30 * _together(paces) + 2.2));
    });

    test('le dernier passage n’est pas pour le plus lent', () {
      expect(_end(_work([9, 1], count: 12)), lessThan(12));
    });

    test('seul, chacun fait tout, dans l’ordre', () {
      final outcome = _work([2]);
      expect(outcome.byLane.single, [for (var i = 0; i < 36; i++) i]);
      expect(_end(outcome), 72);
    });

    test('ce que chacun apporte', () {
      final slow = RemovalLane((sound) async => sound)
        ..pace = const Duration(seconds: 3);
      final fast = RemovalLane((sound) async => sound)
        ..pace = const Duration(seconds: 1);
      final fresh = RemovalLane((sound) async => sound);
      expect([slow].pace, const Duration(seconds: 3));
      expect([slow].shareOf(slow), 1);
      final all = [slow, fast, fresh];
      expect(all.pace, const Duration(milliseconds: 750));
      expect(all.longestWait, const Duration(seconds: 1));
      expect(all.shareOf(slow), closeTo(0.25, 1e-9));
      expect(all.shareOf(fresh), 0);
    });
  });

  group('l’essai de la carte avec le processeur', () {
    final sound = Float32List.fromList([1, -2, 3, 0]);
    VoiceFinder finder(int milliseconds, {double gain = 0.5}) => (sound) async {
      await Future<void>.delayed(Duration(milliseconds: milliseconds));
      return Float32List.fromList([for (final it in sound) it * gain]);
    };

    test('dit combien ils gagnent à deux', () async {
      for (final (card, least, most) in [(60, 2.2, 3.6), (240, 1.2, 1.8)]) {
        final trial = await tryTogether(
          'Carte',
          sound,
          onProcessor: finder(120),
          onCard: finder(card),
        );
        expect(trial.card, 'Carte');
        expect(trial.isRight, isTrue);
        expect(trial.speedUp, inInclusiveRange(least, most), reason: '$card');
        expect(trial.isWorthIt, isTrue);
      }
    });

    test('s’arrête à la première erreur', () async {
      var calls = 0;
      final trial = await tryTogether(
        'Carte',
        sound,
        onProcessor: finder(1),
        onCard: (sound) {
          calls++;
          return finder(1, gain: 0.4)(sound);
        },
      );
      expect(trial.isRight, isFalse);
      expect(trial.isWorthIt, isFalse);
      expect(calls, 1);
    });

    test('ou dès qu’elle ne peut plus', () async {
      final trial = await tryTogether(
        'Carte',
        sound,
        onProcessor: finder(1),
        onCard: (sound) => throw const OnnxException('device lost'),
      );
      expect((trial.card, trial.isRight), ('Carte', false));
      expect(trial.error, 'device lost');
    });
  });
}
