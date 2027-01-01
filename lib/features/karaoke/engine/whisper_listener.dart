/// PC : ce que Whisper entend dans un passage chanté : la langue, le texte,
/// et le moment de chaque mot.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/going_in_circles.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/singer_following.dart';
import 'package:musync/features/karaoke/engine/whisper_model.dart';
import 'package:musync/features/karaoke/engine/whisper_vocabulary.dart';

/// What Whisper wrote down, its times among the tokens.
class HeardText {
  const HeardText(this.tokens, this.certainty, {this.isStuck = false});

  final List<int> tokens;

  /// The mean of its odds, as logarithms: 0 when it had no doubt.
  final double certainty;

  /// Whether it was interrupted because it went round in circles.
  final bool isStuck;
}

/// A text read along with a passage.
class ReadText {
  const ReadText(this.odds, this.starts);

  /// How likely each token was after the ones before it, as logarithms.
  final List<double> odds;

  /// When each token starts to be sung, then when the last one ends, in
  /// seconds from the beginning of the passage.
  final List<double> starts;
}

class WhisperListener {
  WhisperListener(this.model, this.vocabulary);

  final WhisperModel model;
  final WhisperVocabulary vocabulary;
  final math.Random _random = math.Random(0);

  /// The longest text it can keep in mind.
  static const int longestText = 440;

  OnnxTensor listen(Float32List sound) => model.listen(sound);

  void dispose() => model.dispose();

  /// How likely each language is, by code: they add up to 1.
  Map<String, double> languagesOf(OnnxTensor heard) {
    final reading = WhisperReading(model, heard);
    try {
      final odds = reading.read([vocabulary.start]).single;
      return sharesOf(
        vocabulary.languages.map((code, token) => MapEntry(code, odds[token])),
      );
    } finally {
      reading.dispose();
    }
  }

  // As OpenAI does: when the text goes round in circles, or Whisper does not
  // believe in it, another try leaves more and more to chance.
  static const List<double> _temperatures = [0, 0.2, 0.4, 0.6, 0.8];

  /// After going round in circles, it only does so again with less than this;
  /// then it finds its way out about every other time.
  static const List<double> _waysOut = [0.6, 0.6, 0.6, 0.8, 0.8];
  static const double _mostRepeated = 2.4;
  static const double _leastCertain = -1;

  /// Writes down what is sung in the [seconds] of [heard].
  HeardText write(
    OnnxTensor heard, {
    required String language,
    required double seconds,
  }) {
    HeardText? best;
    final left = [..._temperatures];
    while (left.isNotEmpty) {
      final text = _write(heard, language, seconds, left.removeAt(0));
      if (best == null && text.isStuck) {
        left
          ..clear()
          ..addAll(_waysOut);
      }
      if (best == null || text.certainty > best.certainty) best = text;
      if (!text.isStuck &&
          text.certainty >= _leastCertain &&
          _repetitionIn(text.tokens) <= _mostRepeated) {
        return text;
      }
    }
    return best!;
  }

  double _repetitionIn(List<int> tokens) {
    final bytes = vocabulary.bytesOf(tokens);
    return bytes.length / zlib.encode(bytes).length;
  }

  static const int _longestAnswer = 220;

  HeardText _write(
    OnnxTensor heard,
    String language,
    double seconds,
    double temperature,
  ) {
    final reading = WhisperReading(model, heard);
    final rules = _WritingRules(vocabulary, seconds);
    try {
      var odds = reading.read([
        vocabulary.start,
        vocabulary.languages[language]!,
        vocabulary.transcribe,
      ]).last;
      final written = <int>[];
      final words = <int>[];
      var total = 0.0;
      var isStuck = false;
      while (written.length < _longestAnswer && !isStuck) {
        final likely = rules.apply(odds, written);
        final next = temperature == 0
            ? _likeliest(likely)
            : _drawn(likely, temperature);
        total += likely[next];
        if (next == vocabulary.end) break;
        written.add(next);
        if (next < vocabulary.end) {
          words.add(next);
          isStuck = goesInCircles(words);
        }
        if (!isStuck) odds = reading.read([next]).single;
      }
      return HeardText(written, total / (written.length + 1), isStuck: isStuck);
    } finally {
      reading.dispose();
    }
  }

  static int _likeliest(Float64List odds) {
    var best = 0;
    for (var i = 1; i < odds.length; i++) {
      if (odds[i] > odds[best]) best = i;
    }
    return best;
  }

  int _drawn(Float64List odds, double temperature) {
    var total = 0.0;
    for (final value in odds) {
      total += math.exp(value / temperature);
    }
    var left = _random.nextDouble() * total;
    for (var i = 0; i < odds.length; i++) {
      left -= math.exp(odds[i] / temperature);
      if (left < 0) return i;
    }
    return _likeliest(odds);
  }

  /// Reads [tokens] along with the [seconds] of [heard]: how well they fit,
  /// and when each one is sung.
  ReadText read(
    OnnxTensor heard,
    List<int> tokens, {
    required String language,
    required double seconds,
  }) {
    final reading = WhisperReading(model, heard);
    try {
      final before = [
        vocabulary.start,
        vocabulary.languages[language]!,
        vocabulary.transcribe,
        vocabulary.noTimes,
      ];
      final odds = reading.read([
        ...before,
        ...tokens,
        vocabulary.end,
      ], followSinger: true);
      // What is read after a token is found while reading that token.
      final first = before.length - 1;
      return ReadText(
        [
          for (final (i, token) in tokens.indexed)
            odds[first + i][token] - _logOfSum(odds[first + i]),
        ],
        followSinger(
          reading.attention,
          from: first,
          count: tokens.length + 1,
          steps: (seconds / WhisperReading.step).ceil(),
        ).map((step) => step * WhisperReading.step).toList(),
      );
    } finally {
      reading.dispose();
    }
  }
}

/// [odds], given as logarithms, brought back to shares that add up to 1.
Map<String, double> sharesOf(Map<String, double> odds) {
  final best = odds.values.reduce(math.max);
  final shares = odds.map(
    (code, odds) => MapEntry(code, math.exp(odds - best)),
  );
  final total = shares.values.reduce((a, b) => a + b);
  return shares.map((code, share) => MapEntry(code, share / total));
}

double _logOfSum(List<double> odds, [int from = 0]) {
  var best = double.negativeInfinity;
  for (var i = from; i < odds.length; i++) {
    if (odds[i] > best) best = odds[i];
  }
  if (best == double.negativeInfinity) return best;
  var sum = 0.0;
  for (var i = from; i < odds.length; i++) {
    sum += math.exp(odds[i] - best);
  }
  return best + math.log(sum);
}

/// What may come next in a text with its times: a time, words, the time they
/// end at, the time of the next words…
class _WritingRules {
  _WritingRules(this._words, double seconds)
    : _latest = (seconds / WhisperVocabulary.timeStep).round();

  final WhisperVocabulary _words;
  final int _latest;

  /// The first words come within a second.
  static const int _latestStart = 50;

  static const double _never = double.negativeInfinity;

  /// Notes, brackets and other signs nobody sings, as listed by OpenAI: the
  /// same tokens in every size of Whisper.
  static const List<int> _signs = [
    1, 2, 7, 8, 9, 10, 14, 25, 26, 27, 28, 29, 31, 58, 59, 60, 61, 62, 63, //
    90, 91, 92, 93, 359, 503, 522, 542, 873, 893, 902, 918, 922, 931, 1350,
    1853, 1982, 2460, 2627, 3246, 3253, 3268, 3536, 3846, 3961, 4183, 4667,
    6585, 6647, 7273, 9061, 9383, 10428, 10929, 11938, 12033, 12331, 12562,
    13793, 14157, 14635, 15265, 15618, 16553, 16604, 18362, 18956, 20075,
    21675, 22520, 26130, 26161, 26435, 28279, 29464, 31650, 32302, 32470,
    36865, 42863, 47425, 49870, 50254,
  ];

  /// The odds of each token after [written], as true logarithms.
  Float64List apply(Float32List odds, List<int> written) {
    final firstTime = _words.firstTime;
    final likely = Float64List.fromList(odds);
    for (final sign in _signs) {
      likely[sign] = _never;
    }
    likely
      ..fillRange(_words.start, firstTime, _never)
      ..fillRange(
        math.min(firstTime + _latest + 1, likely.length),
        likely.length,
        _never,
      );
    bool isTime(int fromTheEnd) =>
        written.length < fromTheEnd ||
        written[written.length - fromTheEnd] >= firstTime;
    if (written.isEmpty) {
      likely
        ..fillRange(0, firstTime, _never)
        ..fillRange(firstTime + _latestStart + 1, likely.length, _never);
    } else {
      final last = written.lastIndexWhere((token) => token >= firstTime);
      // Words that have just ended may be followed by others at once.
      final mayRepeat = isTime(1) && !isTime(2);
      likely.fillRange(firstTime, written[last] + (mayRepeat ? 0 : 1), _never);
      if (isTime(1)) {
        isTime(2)
            ? likely.fillRange(firstTime, likely.length, _never)
            : likely.fillRange(0, _words.end, _never);
      }
    }
    _normalize(likely);
    // Some time rather than any single word: then it is a time.
    var bestWord = _never;
    for (var i = 0; i < firstTime; i++) {
      if (likely[i] > bestWord) bestWord = likely[i];
    }
    if (_logOfSum(likely, firstTime) > bestWord) {
      likely.fillRange(0, firstTime, _never);
    }
    return likely;
  }

  static void _normalize(Float64List odds) {
    final total = _logOfSum(odds);
    for (var i = 0; i < odds.length; i++) {
      odds[i] -= total;
    }
  }
}
