/// PC : partager des paroles connues entre les passages déjà entendus, quand
/// le reste du morceau est encore à écouter.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/engine/known_lyrics.dart';
import 'package:musync/features/karaoke/engine/singing.dart';

/// [count] words that have nothing in common, by lines of five.
List<String> _wordsOf(int count) {
  const letters = 'abcdefghijklmnopqrstuvwxyz';
  return [
    for (var i = 0; i < count; i++)
      [
        for (var j = 0; j < 5; j++)
          letters[(i * (7 + j * 4) + i ~/ 26 + j) % 26],
      ].join(),
  ];
}

/// How long a word is sung for, in seconds.
const double _pace = 0.4;

/// A passage where the words [from] to [to] are sung.
typedef _Sung = ({int from, int to, String text, Unheard before});

/// Places [words] with a Whisper that knows what is [sung] in each passage.
/// It finds the words that [seemRight] likely even where nobody sings them.
class _Placing {
  _Placing(
    this.words,
    this.sung, {
    bool Function(int passage, int word, int read)? seemRight,
  }) {
    placement = LyricsPlacement(
      words: words,
      lineEnds: [for (var i = 5; i <= words.length; i += 5) i],
      sizes: List.filled(words.length, 2),
      passages: [
        for (final passage in sung)
          HeardPassage(
            passage.text,
            sungFor: 1 + _pace * (passage.to - passage.from),
            before: passage.before,
          ),
      ],
      rest: Unheard(sung: _pace * (words.length - sung.last.to)),
      fit: (i, from, to) {
        read.add((i, from, to));
        final passage = sung[i];
        return [
          for (var word = from; word < to; word++)
            if (word >= passage.from && word < passage.to)
              const WordFit(odds: -0.1, seconds: _pace)
            else if (seemRight?.call(i, word, to - from) ?? false)
              const WordFit(odds: -0.1, seconds: 0)
            else
              const WordFit(odds: -20, seconds: 0),
        ];
      },
    );
  }

  final List<String> words;
  final List<_Sung> sung;
  late final LyricsPlacement placement;

  /// What was read along with which passage.
  final List<(int, int, int)> read = [];

  List<(int, int)> find([List<FoundWords?>? last]) => [
    for (final found in placement.findSoFar(
      last ?? [for (final _ in sung) null],
    ))
      found.sung,
  ];
}

void main() {
  final words = _wordsOf(60);
  String textOf(int from, int to) => words.sublist(from, to).join(' ');

  test('une ligne qui revient attend d’être chantée', () {
    final hook = [...words.take(10), for (var i = 0; i < 20; i++) 'oh'];
    final placing = _Placing(
      hook,
      [
        (
          from: 0,
          to: 15,
          text: '${textOf(0, 10)} oh oh oh oh oh',
          before: Unheard.nothing,
        ),
      ],
      // Once it has begun, Whisper expects nothing else.
      seemRight: (_, word, _) => word >= 10,
    );
    expect(placing.find(), [(0, 15)]);
  });

  test('un passage où personne ne chante ne prend pas de paroles', () {
    final placing = _Placing(
      words,
      [
        (from: 0, to: 0, text: 'mmm', before: Unheard.nothing),
        (from: 0, to: 10, text: textOf(0, 10), before: Unheard.nothing),
      ],
      // With few words to choose from, some always seem right.
      seemRight: (passage, _, read) => passage == 0 && read < 30,
    );
    final [(from, to), next] = placing.find();
    expect(to - from, 0);
    expect(next, (0, 10));
    expect(
      placing.read.where((it) => it.$1 == 0 && it.$3 - it.$2 < 30),
      isEmpty,
    );
  });

  test('la suite se cherche à côté de ce qui est déjà placé', () {
    final words = _wordsOf(400);
    final placing = _Placing(words, [
      (
        from: 100,
        to: 120,
        text: words.sublist(100, 120).join(' '),
        before: const Unheard(sung: 100 * _pace),
      ),
      (from: 120, to: 135, text: 'rien de clair', before: Unheard.nothing),
    ]);
    const first = (sung: (100, 120), read: (88, 132));
    expect(placing.find([first, null]), [(100, 120), (120, 135)]);
    // What was read already is not read again elsewhere.
    for (final (_, from, to) in placing.read) {
      expect(from, greaterThanOrEqualTo(88));
      expect(to - from, lessThan(70));
    }
  });

  test('ce qui était placé trop loin est repris', () {
    final placing = _Placing(words, [
      (from: 5, to: 15, text: 'rien de clair', before: Unheard.nothing),
      (from: 20, to: 35, text: textOf(20, 35), before: Unheard.nothing),
    ]);
    expect(placing.find([(sung: (45, 55), read: (33, 60)), null]), [
      (5, 15),
      (20, 35),
    ]);
  });

  test('sait si d’autres paroles peuvent encore venir', () {
    final placement = _Placing(words, [
      (from: 0, to: 5, text: '', before: Unheard.nothing),
      (from: 5, to: 9, text: '', before: const Unheard(sung: 3)),
      (from: 9, to: 12, text: '', before: const Unheard(unknown: 0.2)),
    ]).placement;
    expect(placement.isLeftBetween(null, 0), isFalse);
    expect(placement.isLeftBetween(0, 1), isTrue);
    expect(placement.isLeftBetween(1, 2), isFalse);
    expect(placement.isLeftBetween(0, 2), isTrue);
    expect(placement.isLeftBetween(2, null), isTrue);
  });
}
