/// PC : ce que Whisper lit dans un passage du morceau, mot par mot.
library;

import 'package:musync/features/karaoke/engine/known_lyrics.dart';
import 'package:musync/features/karaoke/engine/letter_matching.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/whisper_listener.dart';

/// A passage Whisper has listened to, sung in a given language.
class PassageReader {
  PassageReader(this._listener, this._heard, this._part, this._language);

  final WhisperListener _listener;
  final OnnxTensor _heard;
  final SungPart _part;
  final String _language;

  HeardText write() =>
      _listener.write(_heard, language: _language, seconds: _part.seconds);

  ReadText _read(List<int> tokens) => _listener.read(
    _heard,
    tokens,
    language: _language,
    seconds: _part.seconds,
  );

  List<List<int>> _tokensOf(List<String> words) => [
    for (final word in words) _listener.vocabulary.encode(' $word'),
  ];

  /// How well each of [words] fits here, for as many as Whisper can keep in
  /// mind.
  List<WordFit> fit(List<String> words) {
    final tokens = <List<int>>[];
    var count = 0;
    for (final word in _tokensOf(words)) {
      count += word.length;
      if (count > WhisperListener.longestText) break;
      tokens.add(word);
    }
    final read = _read([for (final word in tokens) ...word]);
    final fits = <WordFit>[];
    var from = 0;
    for (final word in tokens) {
      final to = from + word.length;
      fits.add(
        WordFit(
          odds: read.odds.sublist(from, to).reduce((a, b) => a + b),
          seconds: read.starts[to] - read.starts[from],
        ),
      );
      from = to;
    }
    return fits;
  }

  /// [words] with the time each one is sung at.
  List<SungWord> timeWords(List<String> words) {
    final tokens = _tokensOf(words);
    final starts = _read([for (final word in tokens) ...word]).starts;
    var next = 0;
    return [
      for (final (i, word) in words.indexed)
        SungWord(
          word,
          _part.start + starts[next],
          _part.start + starts[next += tokens[i].length],
        ),
    ];
  }

  /// The lines of a text Whisper wrote here: each of its times ends one.
  List<SungLine> timeLines(List<int> tokens) {
    final words = _listener.vocabulary;
    final lines = <List<int>>[[]];
    for (final token in tokens) {
      if (token < words.end) {
        lines.last.add(token);
      } else if (lines.last.isNotEmpty) {
        lines.add([]);
      }
    }
    lines.removeWhere((line) => words.decode(line).trim().isEmpty);
    if (lines.isEmpty) return const [];
    final starts = _read([for (final line in lines) ...line]).starts;
    var first = 0;
    return [
      for (final line in lines)
        for (final sung in _shortened(
          _wordsIn(line, starts.sublist(first, (first += line.length) + 1)),
        ))
          SungLine(
            sung.map((word) => word.text).join(_isUnspaced ? '' : ' '),
            sung,
          ),
    ];
  }

  /// Written without spaces: every character is taken for a word.
  bool get _isUnspaced =>
      const {'zh', 'yue', 'ja', 'th', 'lo', 'my', 'km'}.contains(_language);

  /// The words [tokens] make, which are sung from [starts] on.
  List<SungWord> _wordsIn(List<int> tokens, List<double> starts) {
    final vocabulary = _listener.vocabulary;
    final words = <(int, int)>[];
    for (var from = 0; from < tokens.length;) {
      var to = from + 1;
      while (to < tokens.length &&
          !(_isUnspaced
              ? vocabulary.isWhole(tokens.sublist(from, to))
              : vocabulary.beginsWord(tokens[to]))) {
        to++;
      }
      bool isSign((int, int) word) => lettersOf(
        vocabulary.decode(tokens.sublist(word.$1, word.$2)),
      ).isEmpty;
      // A sign on its own goes with its neighbour.
      if (words.isNotEmpty && (isSign((from, to)) || isSign(words.last))) {
        words.last = (words.last.$1, to);
      } else {
        words.add((from, to));
      }
      from = to;
    }
    return [
      for (final (from, to) in words)
        SungWord(
          vocabulary.decode(tokens.sublist(from, to)).trim(),
          _part.start + starts[from],
          _part.start + starts[to],
        ),
    ];
  }

  static const int _longestLine = 60;
  static final RegExp _pause = RegExp(r'[,.;:!?…]$');

  /// [words] cut where the singer breathes, until each part fits on a line.
  static List<List<SungWord>> _shortened(List<SungWord> words) {
    int lengthOf(Iterable<SungWord> words) =>
        words.fold(0, (sum, word) => sum + word.text.length + 1);
    final length = lengthOf(words);
    if (length <= _longestLine || words.length < 4) return [words];
    var (best, cut) = (double.negativeInfinity, words.length ~/ 2);
    for (var i = 1; i < words.length; i++) {
      final before = lengthOf(words.take(i)) / length;
      if (before < 0.25 || before > 0.75) continue;
      final score =
          words[i].start -
          words[i - 1].start +
          (_pause.hasMatch(words[i - 1].text) ? 1 : 0) -
          2 * (before - 0.5).abs();
      if (score > best) (best, cut) = (score, i);
    }
    return [
      ..._shortened(words.sublist(0, cut)),
      ..._shortened(words.sublist(cut)),
    ];
  }
}
