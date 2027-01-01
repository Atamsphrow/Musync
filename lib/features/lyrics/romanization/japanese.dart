/// Le japonais : quels mots composent une ligne, et comment ils se lisent.
///
/// Le dictionnaire est une réduction d'IPADIC, faite par
/// `tool/romanization/japanese.py`, qui en décrit aussi le format.
library;

import 'dart:typed_data';

import 'package:musync/features/lyrics/romanization/kana.dart';
import 'package:musync/features/lyrics/romanization/roman_piece.dart';

/// A word found in a line.
typedef _Word = ({int start, int end, String reading, bool startsWord});

/// A way of reading the line up to [end], the cheapest that ends so.
class _Path {
  const _Path(
    this.before,
    this.start,
    this.end,
    this.entry,
    this.group,
    this.cost,
  );

  final _Path? before;
  final int start;
  final int end;

  /// Its place in the dictionary, -1 for a word it does not know.
  final int entry;
  final int group;
  final int cost;
}

class JapaneseReader {
  JapaneseReader._({
    required this._starts,
    required this._readingStarts,
    required this._links,
    required this._costs,
    required this._letters,
    required this._groups,
    required this._joins,
    required this._readings,
    required this._groupCount,
    required this._nounGroup,
  });

  factory JapaneseReader.parse(Uint8List bytes) {
    final header = Uint32List.sublistView(bytes, 0, 16);
    final [words, groups, letters, noun] = header.toList();
    var at = 16;
    Uint8List take(int length) =>
        Uint8List.sublistView(bytes, at, at += length);
    return JapaneseReader._(
      starts: Uint32List.sublistView(take(4 * (words + 1))),
      readingStarts: Uint32List.sublistView(take(4 * (words + 1))),
      links: Int16List.sublistView(take(2 * groups * groups)),
      costs: Int16List.sublistView(take(2 * words)),
      letters: Uint16List.sublistView(take(2 * letters)),
      groups: take(words),
      joins: take(words),
      readings: Uint8List.sublistView(bytes, at),
      groupCount: groups,
      nounGroup: noun,
    );
  }

  final Uint32List _starts;
  final Uint32List _readingStarts;
  final Int16List _links;
  final Int16List _costs;
  final Uint16List _letters;
  final Uint8List _groups;
  final Uint8List _joins;
  final Uint8List _readings;
  final int _groupCount;
  final int _nounGroup;

  static const int _edgeGroup = 0;
  static const int _joinsBefore = 1;
  static const int _joinsAfter = 2;

  /// What a word the dictionary does not know costs: a run of katakana is
  /// most likely one, any other letter alone hardly ever.
  static const int _katakanaCost = 6000;
  static const int _katakanaLetterCost = 300;
  static const int _unknownCost = 16000;

  /// The readings of [text], kanji and kana only.
  List<RomanPiece> read(String text) => _inLatin(text, _words(text));

  /// The cheapest way to cut [text] into words, as MeCab does: each word has
  /// a cost, and so has each word next to another.
  List<_Word> _words(String text) {
    final ends = List.generate(text.length + 1, (_) => <_Path>[]);
    ends[0].add(const _Path(null, 0, 0, -1, _edgeGroup, 0));
    for (var at = 0; at < text.length; at++) {
      if (ends[at].isEmpty) continue;
      void add(int end, int entry, int group, int cost) =>
          ends[end].add(_cheapest(ends[at], at, end, entry, group, cost));

      _entriesAt(text, at, (end, entry) {
        add(end, entry, _groups[entry], _costs[entry]);
      });
      var end = at;
      while (end < text.length && isKatakana(text.codeUnitAt(end))) {
        end++;
      }
      final isInside = at > 0 && isKatakana(text.codeUnitAt(at - 1));
      if (end > at && !isInside) {
        final length = end - at;
        add(end, -1, _nounGroup, _katakanaCost + length * _katakanaLetterCost);
      } else {
        add(at + 1, -1, _nounGroup, _unknownCost);
      }
    }
    final words = <_Word>[];
    _Path? path = _cheapest(
      ends.last,
      text.length,
      text.length,
      -1,
      _edgeGroup,
      0,
    ).before;
    while (path != null && path.before != null) {
      final before = path.before!;
      final entry = path.entry;
      final joins = entry < 0 ? 0 : _joins[entry];
      final joinsNext =
          before.entry >= 0 && _joins[before.entry] == _joinsAfter;
      words.add((
        start: path.start,
        end: path.end,
        reading: entry < 0
            ? toKatakana(text.substring(path.start, path.end))
            : _reading(entry),
        startsWord: joins != _joinsBefore && !joinsNext,
      ));
      path = before;
    }
    return words.reversed.toList();
  }

  _Path _cheapest(
    List<_Path> before,
    int start,
    int end,
    int entry,
    int group,
    int cost,
  ) {
    var best = before.first;
    var lowest = best.cost + _links[best.group * _groupCount + group];
    for (final path in before.skip(1)) {
      final total = path.cost + _links[path.group * _groupCount + group];
      if (total < lowest) {
        best = path;
        lowest = total;
      }
    }
    return _Path(best, start, end, entry, group, lowest + cost);
  }

  /// Calls [found] with each dictionary word that [text] has at [at].
  void _entriesAt(String text, int at, void Function(int, int) found) {
    var low = 0;
    var high = _groups.length;
    for (var i = 0; at + i < text.length; i++) {
      final letter = text.codeUnitAt(at + i);
      low = _firstWith(i, letter, low, high);
      high = _firstWith(i, letter + 1, low, high);
      if (low == high) return;
      // Sorted: the words that stop here come first.
      for (
        var entry = low;
        entry < high && _starts[entry + 1] - _starts[entry] == i + 1;
        entry++
      ) {
        found(at + i + 1, entry);
      }
    }
  }

  /// The first word of [low]..[high] whose letter [i] is [letter] or more.
  int _firstWith(int i, int letter, int low, int high) {
    var from = low;
    var to = high;
    while (from < to) {
      final middle = (from + to) >> 1;
      final place = _starts[middle] + i;
      final isBefore = place >= _starts[middle + 1] || _letters[place] < letter;
      if (isBefore) {
        from = middle + 1;
      } else {
        to = middle;
      }
    }
    return from;
  }

  String _reading(int entry) => String.fromCharCodes([
    for (var i = _readingStarts[entry]; i < _readingStarts[entry + 1]; i++)
      _readings[i] + 0x30A0,
  ]);

  List<RomanPiece> _inLatin(String text, List<_Word> words) {
    final sounds = [
      for (final word in words)
        ..._sounds(text.substring(word.start, word.end), word),
    ];
    return [
      for (final (i, sound) in sounds.indexed)
        RomanPiece(
          sound.start,
          sound.end,
          romanizeKatakana(
            sound.reading,
            next: i + 1 < sounds.length && !_isApart(sounds[i], sounds[i + 1])
                ? sounds[i + 1].reading
                : '',
          ),
          startsWord: sound.startsWord,
        ),
    ];
  }

  /// A « ッ » leans on whatever follows, even a word of its own.
  bool _isApart(_Word sound, _Word next) =>
      next.startsWord && !sound.reading.endsWith('ッ');

  /// [word], written [surface], cut finer where its kana allow it: « 溶けて »
  /// is to, ke, te.
  List<_Word> _sounds(String surface, _Word word) {
    final written = toKatakana(surface);
    final reading = word.reading;
    var tail = 0;
    while (tail < written.length &&
        tail < reading.length &&
        _isSame(
          written[written.length - 1 - tail],
          reading[reading.length - 1 - tail],
        )) {
      tail++;
    }
    var head = written.length - tail;
    var said = reading.length - tail;
    // Never in the middle of a sound.
    while (said < reading.length &&
        head < written.length &&
        joinsSoundBefore(reading[said])) {
      head++;
      said++;
    }
    final isWhole = head > 0 && said == 0;
    if (isWhole) return [word];
    final cuts = <(int, int)>[
      (0, 0),
      if (head > 0) (head, said),
      for (var i = 1; said + i < reading.length; i++)
        if (!joinsSoundBefore(reading[said + i])) (head + i, said + i),
      (written.length, reading.length),
    ];
    return [
      for (var i = 0; i + 1 < cuts.length; i++)
        if (cuts[i + 1].$1 > cuts[i].$1)
          (
            start: word.start + cuts[i].$1,
            end: word.start + cuts[i + 1].$1,
            reading: reading.substring(cuts[i].$2, cuts[i + 1].$2),
            startsWord: i == 0 && word.startsWord,
          ),
    ];
  }

  /// « よう » is said « ヨー », and the particle « は », « ワ ».
  bool _isSame(String written, String said) =>
      written == said ||
      said == 'ー' && 'アイウエオー'.contains(written) ||
      written == 'ハ' && said == 'ワ' ||
      written == 'ヘ' && said == 'エ';
}
