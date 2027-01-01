/// PC : où l'on chante, dans la voix du morceau, à mesure qu'elle est
/// séparée.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/mel_spectrogram.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';

/// A passage to listen to in one go, in samples.
class SungPart {
  const SungPart(this.from, this.to);

  final int from;
  final int to;

  double get start => from / MelSpectrogram.rate;
  double get end => to / MelSpectrogram.rate;
  double get seconds => end - start;

  @override
  bool operator ==(Object other) =>
      other is SungPart && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

/// What is left to listen to in a stretch of the song, in seconds.
class Unheard {
  const Unheard({this.sung = 0, this.unknown = 0});

  static const Unheard nothing = Unheard();

  /// How long somebody sings in it, where the voice is known already.
  final double sung;

  /// How long the voice is still to come for.
  final double unknown;

  /// In most songs, somebody sings for this share of the time.
  static const double _usualShare = 0.6;

  /// How long somebody sings in it all, probably, then at most.
  double get likely => sung + _usualShare * unknown;
  double get longest => sung + unknown;
}

/// A passage that will not change any more, in frames; [since]: where the
/// voice was known from when it was already being sung there.
typedef _Passage = ({int from, int to, SungPart part, int? since});

/// The passages of a song where somebody sings.
class Singing {
  /// Of a voice of this [length], in samples, that is still to come. When it
  /// is quieter than [least], nobody sings.
  Singing(int length, {double least = 0})
    : loudness = Float64List(length ~/ frame),
      _raw = Float64List(length ~/ frame),
      _isKnown = Uint8List(length ~/ frame),
      _least = math.max(least, _silence);

  /// Those of a whole [voice].
  factory Singing.findIn(PcmFile voice) =>
      Singing(voice.length)..add(voice, 0, voice.length);

  /// In samples.
  static const int frame = MelSpectrogram.rate ~/ framesPerSecond;

  // All of these are in frames.
  static const int framesPerSecond = 50;
  static const int _margin = 20;
  static const int _shortestPause = 20;
  static const int _shortestPassage = 8;
  static const int _longestPassage = 28 * framesPerSecond;
  static const int _longestGap = 4 * framesPerSecond;

  /// Whisper does not make much of less than this.
  static const int _shortestHurried = 10 * framesPerSecond;

  /// The loudness of a frame is the mean of those around it: as many on each
  /// side.
  static const int _spread = 2;

  /// Quieter than this next to the loudest moments, nobody sings.
  static const double _quietShare = 0.05;
  static const double _silence = 2e-4;

  /// How loud the voice is, [framesPerSecond] times per second: 0 where it is
  /// not known yet.
  final Float64List loudness;

  /// The same before it is evened out.
  final Float64List _raw;
  final Uint8List _isKnown;
  final double _least;

  /// How loud it is at least when somebody sings.
  late double _threshold = _least;
  List<_Passage> _passages = const [];

  /// The passages that more of the voice would not change, in order.
  List<SungPart> get parts => [
    for (final passage in _passages)
      if (_framesSungIn(passage.from, passage.to) >= _shortestPassage)
        passage.part,
  ];

  /// How long somebody really sings in [part], in seconds.
  double timeSungIn(SungPart part) =>
      math.max(
        _shortestPassage,
        _framesSungIn(part.from ~/ frame, part.to ~/ frame),
      ) /
      framesPerSecond;

  /// What there is to listen to from one sample to another.
  Unheard unheardIn(int from, int to) {
    var (sung, unknown) = (0, 0);
    for (var i = from ~/ frame; i < to ~/ frame; i++) {
      if (_isKnown[i] == 0) {
        unknown++;
      } else if (loudness[i] > _threshold) {
        sung++;
      }
    }
    return Unheard(
      sung: sung / framesPerSecond,
      unknown: unknown / framesPerSecond,
    );
  }

  int _framesSungIn(int from, int to) {
    var frames = 0;
    for (var i = from; i < to; i++) {
      if (loudness[i] > _threshold) frames++;
    }
    return frames;
  }

  /// How much of the song needs no more listening once [heard] have been
  /// listened to, from 0 to 1: nobody sings in the rest of what is known.
  double shareCoveredBy(Iterable<SungPart> heard) {
    if (loudness.isEmpty) return 1;
    final isCovered = Uint8List(loudness.length);
    for (final (first, end) in _runs) {
      for (var i = first; i < end; i++) {
        if (loudness[i] <= _threshold) isCovered[i] = 1;
      }
    }
    for (final part in heard) {
      isCovered.fillRange(part.from ~/ frame, part.to ~/ frame, 1);
    }
    return isCovered.where((it) => it == 1).length / loudness.length;
  }

  /// The [voice] is as it will stay from [from] to [to]: whole frames, but for
  /// the end of the song.
  void add(PcmFile voice, int from, int to) {
    _measure(voice, from ~/ frame, to ~/ frame);
    _threshold = _thresholdNow;
    _settle();
  }

  /// Ends a passage that is still open if some of it is sung between the
  /// seconds [from] and [to]: its words are wanted before the rest of it comes.
  void hurry(double from, double to) => _settle(
    from: (from * framesPerSecond).floor(),
    to: (to * framesPerSecond).floor(),
  );

  /// Whether somebody sings in what is known of the voice.
  bool get isSung =>
      _passages.isNotEmpty ||
      _runs.any((run) => _passagesIn(run.$1, run.$2).isNotEmpty);

  void _measure(PcmFile voice, int first, int end) {
    const loudest = 32768;
    const block = 500;
    for (var from = first; from < end; from += block) {
      final count = math.min(block, end - from);
      final sound = voice.read(from * frame, count * frame);
      for (var i = 0; i < count; i++) {
        var sum = 0.0;
        for (var k = i * frame; k < (i + 1) * frame; k++) {
          sum += sound[k] * sound[k];
        }
        _raw[from + i] = math.sqrt(sum / frame) / loudest;
      }
    }
    _isKnown.fillRange(first, end, 1);
    final last = loudness.length - 1;
    final from = math.max(0, first - _spread);
    final to = math.min(last, end - 1 + _spread);
    for (var i = from; i <= to; i++) {
      if (_isKnown[i] == 0) continue;
      var sum = 0.0;
      for (var near = i - _spread; near <= i + _spread; near++) {
        sum += _raw[near.clamp(0, last)];
      }
      loudness[i] = sum / (2 * _spread + 1);
    }
  }

  double get _thresholdNow {
    final known = Float64List.fromList([
      for (final (i, value) in loudness.indexed)
        if (_isKnown[i] == 1) value,
    ])..sort();
    if (known.isEmpty) return _least;
    final loud = known[(0.95 * (known.length - 1)).round()];
    return math.max(_quietShare * loud, _least);
  }

  /// Where the loudness is certain, from one frame to another: it is not next
  /// to what is still to come.
  List<(int, int)> get _runs {
    final length = loudness.length;
    final runs = <(int, int)>[];
    for (var i = 0; i < length; i++) {
      if (_isKnown[i] == 0) continue;
      final from = i;
      while (i < length && _isKnown[i] == 1) {
        i++;
      }
      final first = from == 0 ? 0 : from + _spread;
      final end = i == length ? length : i - _spread;
      if (first < end) runs.add((first, end));
    }
    return runs;
  }

  void _settle({int from = 0, int to = 0}) => _passages = [
    for (final (first, end) in _runs)
      ..._passagesOfRun(
        first,
        end,
        isWanted: (start, stop) => start < to && stop > from,
      ),
  ];

  /// Those already settled, with what there is around them now.
  List<_Passage> _passagesOfRun(
    int first,
    int end, {
    required bool Function(int start, int stop) isWanted,
  }) {
    final passages = <_Passage>[];
    var from = first;
    for (final next in [
      for (final passage in _passages)
        if (passage.from >= first &&
            passage.to <= end &&
            // Otherwise, more of its beginning has come.
            first >= (passage.since ?? 0))
          passage,
      null,
    ]) {
      final found = next == null
          ? _settledIn(from, end, isWanted: isWanted)
          : _passagesIn(from, next.from);
      for (final (start, stop) in found) {
        final isUnderWay = start - first < _shortestPause && first > 0;
        passages.add((
          from: start,
          to: stop,
          part: SungPart(
            math.max(first, start - _margin) * frame,
            math.min(end, stop + _margin) * frame,
          ),
          since: isUnderWay ? first : null,
        ));
      }
      if (next == null) break;
      passages.add(next);
      from = next.to;
    }
    return passages;
  }

  /// The passages from [from] to [end], but for the one that may still go on
  /// after it: unless it [isWanted].
  List<(int, int)> _settledIn(
    int from,
    int end, {
    required bool Function(int start, int stop) isWanted,
  }) {
    final passages = _passagesIn(from, end);
    if (end == loudness.length || passages.isEmpty) return passages;
    final (start, stop) = passages.last;
    if (end - stop >= _longestGap) return passages;
    passages.removeLast();
    if (stop - start >= _shortestHurried && isWanted(start, stop)) {
      passages.add((start, _hurriedEnd(start, stop, end)));
    }
    return passages;
  }

  /// Where to leave a passage from [start] to [stop] that may go on after
  /// [end].
  int _hurriedEnd(int start, int stop, int end) {
    if (end - stop >= _shortestPause) return stop;
    final latest = stop - _margin;
    return _quietest(start + (latest - start) * 3 ~/ 5, latest);
  }

  /// The passages between two frames, as if nothing came after [end].
  List<(int, int)> _passagesIn(int first, int end) {
    final sung = <(int, int)>[];
    for (var i = first; i < end; i++) {
      if (loudness[i] <= _threshold) continue;
      final from = i;
      while (i < end && loudness[i] > _threshold) {
        i++;
      }
      // A breath does not end a passage.
      if (sung.isNotEmpty && from - sung.last.$2 < _shortestPause) {
        sung.last = (sung.last.$1, i);
      } else {
        sung.add((from, i));
      }
    }
    final passages = <(int, int)>[];
    for (final (from, to) in sung) {
      if (to - from < _shortestPassage) continue;
      final last = passages.lastOrNull;
      if (last != null &&
          to - last.$1 <= _longestPassage &&
          from - last.$2 < _longestGap) {
        passages.last = (last.$1, to);
      } else {
        passages.add((from, to));
      }
      while (passages.last.$2 - passages.last.$1 > _longestPassage) {
        final (start, stop) = passages.last;
        final cut = _quietest(
          start + _longestPassage * 3 ~/ 5,
          start + _longestPassage,
        );
        passages
          ..last = (start, cut)
          ..add((cut, stop));
      }
    }
    return passages;
  }

  int _quietest(int from, int to) {
    var best = from;
    for (var i = from; i < to; i++) {
      if (loudness[i] < loudness[best]) best = i;
    }
    return best;
  }
}
