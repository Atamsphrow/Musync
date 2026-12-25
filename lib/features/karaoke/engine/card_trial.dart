/// PC : ce que vaut la carte graphique pour un réseau, à côté du processeur.
library;

import 'dart:typed_data';

/// What came of giving the same work to the graphics card and to the
/// processor.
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

  final Duration took;
  final Duration processorTook;

  /// What went wrong, for the log.
  final String? error;

  /// How many times faster than the processor it is.
  double get speedUp =>
      processorTook.inMicroseconds / (took.inMicroseconds.clamp(1, 1 << 62));

  /// Under this, it is not worth slowing down what the screen shows.
  static const double _leastSpeedUp = 1.5;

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
