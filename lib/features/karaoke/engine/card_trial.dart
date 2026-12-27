/// PC : ce que vaut la carte graphique pour un réseau, à côté du processeur.
library;

import 'dart:typed_data';

/// What came of doing the same work with the graphics card, and without.
class CardTrial {
  const CardTrial({
    required this.card,
    required this.isRight,
    required this.took,
    required this.processorTook,
    this.error,
  });

  /// There is no card to try, or it cannot be spoken to.
  const CardTrial.none({String? error}) : this.failed('', error: error);

  /// [card] broke down.
  const CardTrial.failed(String card, {String? error})
    : this(
        card: card,
        isRight: false,
        took: Duration.zero,
        processorTook: Duration.zero,
        error: error,
      );

  /// Null for anything [toJson] does not make.
  static CardTrial? fromJson(Object? json) => switch (json) {
    {
      'card': final String card,
      'isRight': final bool isRight,
      'took': final int took,
      'processorTook': final int processorTook,
      'error': final String? error,
    } =>
      CardTrial(
        card: card,
        isRight: isRight,
        took: Duration(milliseconds: took),
        processorTook: Duration(milliseconds: processorTook),
        error: error,
      ),
    _ => null,
  };

  /// Its name; empty when there is none.
  final String card;

  /// Whether it answered as the processor did.
  final bool isRight;

  /// How long the work took with it.
  final Duration took;

  /// And how long the processor took on its own.
  final Duration processorTook;

  /// What went wrong, for the log.
  final String? error;

  /// How many times faster the work goes with it.
  double get speedUp =>
      processorTook.inMicroseconds / (took.inMicroseconds.clamp(1, 1 << 62));

  /// Under this, nobody would notice.
  static const double _leastSpeedUp = 1.15;

  bool get isWorthIt => isRight && speedUp >= _leastSpeedUp;

  Map<String, Object?> toJson() => {
    'card': card,
    'isRight': isRight,
    'took': took.inMilliseconds,
    'processorTook': processorTook.inMilliseconds,
    'error': error,
  };
}

/// Whether [answer] is [expected], but for what nobody could hear: a hundred
/// times weaker, 40 dB.
bool isSameAnswer(Float32List answer, Float32List expected) {
  if (answer.length != expected.length) return false;
  var (level, gap) = (0.0, 0.0);
  for (final (i, value) in expected.indexed) {
    final difference = answer[i] - value;
    level += value * value;
    gap += difference * difference;
  }
  // Not so either when the answer is not a number.
  return gap <= level / 10000;
}
