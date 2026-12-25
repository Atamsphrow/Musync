/// PC : les paroles d'un morceau, d'après sa voix séparée. Écrites par
/// Whisper quand on ne les a pas, calées sur la voix quand on les a.
library;

import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/known_lyrics.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/whisper_listener.dart';

/// Nobody sings, or nothing that can be understood.
class NoLyricsHeard implements Exception {
  const NoLyricsHeard();
}

class LyricsWriter {
  LyricsWriter(this._listener, {required this.onProgress});

  final WhisperListener _listener;

  /// Told how much is done, from 0 to 1.
  final void Function(double share) onProgress;

  /// The lyrics sung by [voice], a 16 kHz recording: [known] ones, line after
  /// line, or whatever is heard. In [language], or the one it sounds like.
  ({String language, List<SungLine> lines}) write(
    PcmFile voice, {
    List<String>? known,
    String? language,
  }) {
    final singing = Singing.findIn(voice);
    final parts = singing.parts;
    if (parts.isEmpty) throw const NoLyricsHeard();
    final heard = <OnnxTensor>[];
    var done = 0;
    // Listening to a passage, writing it down, then finding its words.
    void step() => onProgress(++done / (3 * parts.length));
    try {
      for (final part in parts) {
        heard.add(_listener.listen(_soundOf(voice, part)));
        step();
      }
      final spoken = language ?? _languageOf(heard);
      final passages = [
        for (final (i, part) in parts.indexed)
          _Passage(_listener, heard[i], part, spoken),
      ];
      final written = <HeardText>[];
      for (final passage in passages) {
        written.add(passage.write());
        step();
      }
      final lines = known == null
          ? _asHeard(passages, written, step)
          : _asKnown(passages, written, known, step);
      if (lines.isEmpty) throw const NoLyricsHeard();
      return (language: spoken, lines: tightened(lines, singing.loudness));
    } finally {
      for (final tensor in heard) {
        tensor.dispose();
      }
    }
  }

  Float32List _soundOf(PcmFile voice, SungPart part) {
    final sound = voice.read(part.from, part.to - part.from);
    return Float32List.fromList([for (final value in sound) value / 32768]);
  }

  /// The language most of the passages sound like.
  String _languageOf(List<OnnxTensor> heard) {
    final votes = <String, double>{};
    for (final passage in heard) {
      _listener.languagesOf(passage).forEach((code, share) {
        votes.update(code, (sum) => sum + share, ifAbsent: () => share);
      });
    }
    return votes.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  /// Whisper believes less than this in what it makes up.
  static const double _leastCertain = -1;

  /// What it writes over music without words, or at the end of a video.
  static final RegExp _madeUp = RegExp(
    r'^\W*(m[uú]si[ckq]\w*|applau\w*|[♪♫]+)\W*$|amara\.org|sous-titr|'
    r'subt[ií]tul|untertitel|(thanks|thank you) for watching|'
    r"merci d.avoir regardé",
    caseSensitive: false,
  );

  List<SungLine> _asHeard(
    List<_Passage> passages,
    List<HeardText> written,
    void Function() step,
  ) {
    final lines = <SungLine>[];
    for (final (i, passage) in passages.indexed) {
      if (written[i].certainty >= _leastCertain) {
        lines.addAll(
          passage
              .timeLines(written[i].tokens)
              .where((line) => !_madeUp.hasMatch(line.text)),
        );
      }
      step();
    }
    return lines;
  }

  List<SungLine> _asKnown(
    List<_Passage> passages,
    List<HeardText> written,
    List<String> known,
    void Function() step,
  ) {
    final words = <String>[];
    final ends = <int>[];
    for (final line in known) {
      words.addAll(_wordsOf(line));
      ends.add(words.length);
    }
    final shares = shareOut(
      words: words,
      heard: [
        for (final text in written) _listener.vocabulary.decode(text.tokens),
      ],
      fit: (part, from, to) => passages[part].fit(words.sublist(from, to)),
    );
    final timed = List<SungWord?>.filled(words.length, null);
    for (final (i, passage) in passages.indexed) {
      final (from, to) = shares[i];
      if (from < to) {
        timed.setAll(from, passage.timeWords(words.sublist(from, to)));
      }
      step();
    }
    var from = 0;
    return [
      for (final (i, line) in known.indexed)
        SungLine(line, [
          for (final word in timed.sublist(from, from = ends[i])) ?word,
        ]),
    ];
  }

  /// The words of [line]. A sign on its own goes with the word before it, or
  /// after when it comes first.
  static List<String> _wordsOf(String line) {
    final words = <String>[];
    var opening = '';
    for (final word in line.trim().split(RegExp(r'\s+'))) {
      if (lettersOf(word).isNotEmpty) {
        words.add('$opening$word');
        opening = '';
      } else if (words.isNotEmpty) {
        words.last = '${words.last} $word';
      } else {
        opening += '$word ';
      }
    }
    return words;
  }
}

/// A passage Whisper has listened to.
class _Passage {
  _Passage(this._listener, this._heard, this._part, this._language);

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

  /// How likely each of [words] is here, for as many as Whisper can keep in
  /// mind.
  List<double> fit(List<String> words) {
    final tokens = <List<int>>[];
    var count = 0;
    for (final word in _tokensOf(words)) {
      count += word.length;
      if (count > WhisperListener.longestText) break;
      tokens.add(word);
    }
    final odds = _read([for (final word in tokens) ...word]).odds;
    var next = 0;
    return [
      for (final word in tokens)
        odds.sublist(next, next += word.length).reduce((a, b) => a + b),
    ];
  }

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

  /// The lines of a text with its times: one per time.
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
