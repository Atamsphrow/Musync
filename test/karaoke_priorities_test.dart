/// PC : la voix et les paroles d'un morceau qu'on est en train d'écouter, d'un
/// ordinateur rapide à un ordinateur bien plus lent que la musique — ce qui
/// est prêt quand l'oreille y arrive.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/removal_progress.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:path/path.dart' as p;

const double _length = 210;

/// How far ahead of the ear the player reads.
const double _readAhead = 1.5;

/// How long it takes to get everything ready.
const double _opening = 1.3;

/// Somebody sings for three seconds in four, but for the long breaks.
final List<({double from, double to})> _lines = [
  for (var start = 12.0; start < _length - 12; start += 4)
    if (start % 70 < 56) (from: start, to: start + 3),
];

Duration _of(double seconds) =>
    Duration(microseconds: (seconds * 1000000).round());

double _secondsIn(Duration duration) =>
    duration.inMicroseconds / Duration.microsecondsPerSecond;

/// A computer that takes [pace] seconds for a segment, and [passage] times as
/// much for a passage of twenty seconds.
class _Computer {
  _Computer(this.pace, this.passage);

  final double pace;
  final double passage;

  final _plan = SeparationPlan(
    length: (_length * 44100).round(),
    segment: 343980,
  );
  late final _doneAt = List.filled(_plan.count, double.infinity);
  final Map<SungPart, double> _writtenAt = {};
  double _now = _opening;
  late double _took = pace * passage;

  late final _progress = RemovalProgress(
    InstrumentalOpened(length: _plan.length, segment: _plan.segment),
    pace: _of(pace),
    now: () => DateTime(2026).add(_of(_now)),
  );

  /// Does as the worker does, while the song is played from its start.
  void play(PcmFile voice) {
    final singing = Singing(voice.length);
    while (_now < _length) {
      _progress.writing = _writing;
      final next = _progress
          .routeFrom(_of(pace), isPlaying: true)
          .next(_plan, samplesIn(_of(_now)));
      final part = _toWrite(singing, isFree: next == null);
      if (part != null) {
        _write(part);
      } else if (next != null) {
        _remove(next, voice, singing);
      } else {
        return;
      }
    }
  }

  WritingPace get _writing => WritingPace(_of(_took));

  SungPart? _toWrite(Singing singing, {required bool isFree}) {
    final cost = _took * 1.5;
    if (!isFree && !_progress.canWrite(_of(_now), _of(cost))) return null;
    final time = _progress.isRushed ? _took : cost;
    singing.hurry(_now, _now + time + pace);
    final left = singing.parts.where((it) => !_writtenAt.containsKey(it));
    final inTime = left.where((it) => it.end > _now + time).firstOrNull;
    return isFree || !_progress.isRushed ? inTime ?? left.firstOrNull : inTime;
  }

  void _write(SungPart part) {
    // Whisper listens to half a minute whatever there is in it.
    final took = pace * passage * (0.7 + 0.015 * part.seconds);
    _now += took;
    _took = _took * 0.7 + took * 0.3;
    _writtenAt[part] = _now;
  }

  /// How long the voice is said to stay, as of each second it does.
  final List<({double at, double? wait})> _foretold = [];

  void _foretell() {
    if (_isGoneAt(_now)) return;
    final wait = _progress.waitFrom(
      _of(_now),
      playing: true,
      hasTakenOver: false,
    );
    _foretold.add((at: _now, wait: wait == null ? null : _secondsIn(wait)));
  }

  /// By how many seconds what was said was wrong, at most, until the voice
  /// went for the first time.
  double get worstForecast {
    var gone = 0.0;
    while (!_isGoneAt(gone)) {
      gone += 0.1;
    }
    return [
      for (final (:at, :wait) in _foretold)
        if (at < gone) (at + (wait ?? _length) - gone).abs(),
    ].fold(0, math.max);
  }

  void _remove(int index, PcmFile voice, Singing singing) {
    _now += pace;
    _plan.markDone(index);
    _doneAt[index] = _now;
    _progress.add(SegmentDone(index, _of(pace), writing: _writing));
    _foretell();
    final (from, to) = _plan.settledBy(index, margin: 0);
    int sampleAt(int place) => place == _plan.length
        ? voice.length
        : (_secondsIn(durationOf(place)) * 50).ceil() * Singing.frame;
    singing.add(voice, sampleAt(from), sampleAt(to));
  }

  bool _isGoneAt(double ear) {
    final sample = samplesIn(_of(ear));
    for (var index = 0; index < _plan.count; index++) {
      if (sample < _plan.startOf(index) || sample >= _plan.endOf(index)) {
        continue;
      }
      if (_doneAt[index] <= ear - _readAhead) return true;
    }
    return false;
  }

  /// For how much of the song the voice is gone when it is heard, from 0 to 1.
  double get gone {
    final moments = [for (var ear = 0.0; ear < _length; ear += 0.1) ear];
    return moments.where(_isGoneAt).length / moments.length;
  }

  /// How many of the lines are there before they are sung, from 0 to 1.
  double get inTime {
    bool isThere(({double from, double to}) line) => _writtenAt.entries.any(
      (it) =>
          it.key.start <= line.from + 0.5 &&
          it.key.end >= line.to - 0.5 &&
          it.value <= line.from,
    );
    return _lines.where(isThere).length / _lines.length;
  }

  @override
  String toString() =>
      '$pace s × $passage : sans voix ${(100 * gone).round()} %, '
      'paroles à temps ${(100 * inTime).round()} %';
}

void main() {
  late Directory folder;
  late PcmFile voice;

  setUpAll(() {
    folder = Directory.systemTemp.createTempSync('musync_priorites');
    voice = PcmFile.create(
      File(p.join(folder.path, 'voix.wav')),
      channels: 1,
      rate: 16000,
      length: (_length * 16000).round(),
    );
    final sound = Int16List(voice.length);
    for (final (:from, :to) in _lines) {
      for (var i = (from * 16000).round(); i < to * 16000; i++) {
        sound[i] = (8000 * math.sin(i * 0.2)).round();
      }
    }
    voice.write(0, sound);
  });

  tearDownAll(() {
    voice.close();
    folder.deleteSync(recursive: true);
  });

  _Computer play(double pace, double passage) =>
      _Computer(pace, passage)..play(voice);

  test('assez rapide pour les deux : la voix ne revient pas', () {
    for (final (pace, passage) in [(0.5, 3.0), (1.0, 3.0), (2.0, 1.2)]) {
      final computer = play(pace, passage);
      printOnFailure('$computer');
      expect(computer.gone, greaterThan(0.95));
      expect(computer.inTime, greaterThan(0.95));
    }
  });

  test('un peu trop lent : les paroles aussi sont prêtes à temps', () {
    for (final (pace, passage) in [(3.0, 2.6), (4.0, 1.2), (5.0, 1.2)]) {
      final computer = play(pace, passage);
      printOnFailure('$computer');
      expect(computer.gone, greaterThan(0.75));
      expect(computer.inTime, greaterThan(0.65));
    }
  });

  test('bien trop lent : des passages entiers, avec leurs paroles', () {
    for (final (pace, passage) in [
      (5.0, 1.2),
      (8.3, 1.2),
      (11.8, 1.2),
      (4.0, 3.0),
      (8.3, 3.0),
    ]) {
      final computer = play(pace, passage);
      printOnFailure('$computer');
      // As much as can be done while the music goes on.
      final share = 5.85 / (pace * (1 + 0.24 * passage));
      expect(computer.gone, greaterThan(0.65 * share));
      expect(computer.inTime, greaterThan(0.4 * share));
    }
  });

  test('dit à peu près quand la voix partira', () {
    for (final (pace, passage) in [
      (2.0, 1.2),
      (3.0, 3.0),
      (4.0, 1.2),
      (8.3, 1.2),
    ]) {
      final computer = play(pace, passage);
      printOnFailure('$computer : ${computer._foretold}');
      expect(computer.worstForecast, lessThan(3 * pace));
    }
  });

  group('ce qui passe d’abord', () {
    const ear = Duration(seconds: 20);

    RemovalProgress progressAt(double pace, {WritingPace? writing}) =>
        RemovalProgress(
          const InstrumentalOpened(length: 210 * 44100, segment: 343980),
          pace: _of(pace),
          now: () => DateTime(2026),
        )..writing = writing;

    test('la voix, tant qu’elle pourrait revenir', () {
      const pause = Duration(seconds: 3);
      const writing = WritingPace(Duration(seconds: 2));
      final progress = progressAt(2, writing: writing);
      expect(progress.canWrite(ear, pause), isFalse);
      for (var index = 0; index < 8; index++) {
        progress.add(
          SegmentDone(index, const Duration(seconds: 2), writing: writing),
        );
      }
      expect(progress.canWrite(ear, pause), isTrue);
    });

    test('les paroles, s’il ne peut pas tenir les deux', () {
      const passage = Duration(seconds: 5);
      final slow = progressAt(4, writing: const WritingPace(passage));
      expect(slow.isRushed, isTrue);
      expect(slow.canWrite(ear, passage), isTrue);
      // Without lyrics to write, or when the card does most of the voice.
      expect(progressAt(4).isRushed, isFalse);
      expect(progressAt(8).isRushed, isFalse);
      const helped = WritingPace(passage, share: 0.2);
      expect(progressAt(4, writing: helped).isRushed, isFalse);
    });

    test('il vise alors plus loin, le temps de les écrire', () {
      final plan = SeparationPlan(length: 210 * 44100, segment: 343980);
      int? firstOf(RemovalProgress it) => it
          .routeFrom(const Duration(seconds: 4), isPlaying: true)
          .next(plan, samplesIn(ear));
      const writing = WritingPace(Duration(seconds: 5));
      expect(firstOf(progressAt(4)), 4);
      expect(firstOf(progressAt(4, writing: writing)), 7);
    });

    test('et ce qui le dit arrive entier', () {
      const writing = WritingPace(Duration(milliseconds: 7250), share: 0.4);
      SegmentDone copyOf(SegmentDone done) =>
          WorkerEvent.decode(done.encode())! as SegmentDone;
      const took = Duration(seconds: 2);
      final copy = copyOf(const SegmentDone(3, took, writing: writing)).writing;
      expect(copy?.passage, writing.passage);
      expect(copy?.share, writing.share);
      expect(copyOf(const SegmentDone(3, took)).writing, isNull);
    });
  });
}
