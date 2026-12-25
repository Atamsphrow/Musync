/// PC : les paroles d'un morceau, d'après sa voix séparée. Écrites par
/// Whisper quand on ne les a pas, calées sur la voix quand on les a.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/known_lyrics.dart';
import 'package:musync/features/karaoke/engine/letter_matching.dart';
import 'package:musync/features/karaoke/engine/missing_words.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/passage_reader.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/whisper_listener.dart';

/// Nobody sings, or nothing that can be understood.
class NoLyricsHeard implements Exception {
  const NoLyricsHeard();

  @override
  String toString() => 'NoLyricsHeard';
}

/// The song is in no language Whisper recognises: what it wrote would make
/// no sense.
class UnknownLanguage implements Exception {
  const UnknownLanguage(this.shares);

  /// How much it sounds like each language.
  final Map<String, double> shares;

  @override
  String toString() => 'UnknownLanguage: $shares';
}

class LyricsWriter {
  LyricsWriter(this._listener, {required this.onProgress});

  final WhisperListener _listener;

  /// Told how much is done, from 0 to 1.
  final void Function(double share) onProgress;

  /// Below this, Whisper only guesses the language.
  static const double _sureOfLanguage = 0.5;

  /// Below this, it does not know the language: 0.21 at most for Malagasy,
  /// 0.67 at least for the songs it can write down.
  static const double _knowsLanguage = 0.3;

  /// Even a language that a passage does not sound like at all may be the one
  /// of the song.
  static const double _smallestShare = 1e-6;

  /// The lyrics sung by [voice], a 16 kHz recording: the [known] ones, line
  /// after line, or whatever is heard when there are none, or when they are
  /// those of another song. In [language], or the one it sounds like.
  ///
  /// Throws [NoLyricsHeard], or [UnknownLanguage] when it has to be given.
  WrittenLyrics write(PcmFile voice, {List<String>? known, String? language}) {
    final singing = Singing.findIn(voice);
    final parts = singing.parts;
    if (parts.isEmpty) throw const NoLyricsHeard();
    final heard = <OnnxTensor>[];
    // A third of the work is to listen, a third to write, a third to read.
    var done = 0;
    void step() => onProgress(++done / (3 * parts.length));
    try {
      for (final part in parts) {
        heard.add(_listener.listen(_soundOf(voice, part)));
        step();
      }
      final languages = _languagesOf(singing, heard);
      final spoken =
          language ??
          languages.entries.reduce((a, b) => b.value > a.value ? b : a).key;
      final lyrics = known == null ? null : _KnownLyrics(known);
      final hasText = lyrics != null && lyrics.words.isNotEmpty;
      if (!hasText && language == null && languages[spoken]! < _knowsLanguage) {
        throw UnknownLanguage(languages);
      }
      final passages = [
        for (final (i, part) in parts.indexed)
          PassageReader(_listener, heard[i], part, spoken),
      ];
      final written = <HeardText>[];
      for (final passage in passages) {
        written.add(passage.write());
        step();
      }
      final placement = hasText
          ? _placementOf(lyrics, singing, passages, written)
          : null;
      final isKnown =
          placement != null &&
          !(languages[spoken]! > _sureOfLanguage && placement.isAnotherSong);
      final lines = isKnown
          ? _asKnown(lyrics!, placement, singing, passages)
          : _asHeard(singing, passages, written, onRead: step);
      if (lines.isEmpty) throw const NoLyricsHeard();
      return WrittenLyrics(lines, language: spoken, isKnown: isKnown);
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

  /// How much the whole song sounds like each language: they add up to 1. It
  /// has to be likely all along, not only here and there; each passage counts
  /// for as long as somebody sings in it.
  Map<String, double> _languagesOf(Singing singing, List<OnnxTensor> heard) {
    final odds = <String, double>{};
    var sung = 0.0;
    for (final (i, passage) in heard.indexed) {
      final seconds = singing.timeSungIn(singing.parts[i]);
      sung += seconds;
      _listener.languagesOf(passage).forEach((code, share) {
        odds[code] =
            (odds[code] ?? 0) +
            seconds * math.log(math.max(share, _smallestShare));
      });
    }
    return sharesOf(odds.map((code, odds) => MapEntry(code, odds / sung)));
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
    Singing singing,
    List<PassageReader> passages,
    List<HeardText> written, {
    required void Function() onRead,
  }) {
    final lines = <SungLine>[];
    for (final (i, passage) in passages.indexed) {
      if (written[i].certainty >= _leastCertain) {
        lines.addAll(
          passage
              .timeLines(written[i].tokens)
              .where((line) => !_madeUp.hasMatch(line.text)),
        );
      }
      onRead();
    }
    return withoutOverlap(tightened(lines, singing.loudness));
  }

  List<SungLine> _asKnown(
    _KnownLyrics lyrics,
    LyricsPlacement placement,
    Singing singing,
    List<PassageReader> passages,
  ) {
    final words = lyrics.words;
    final found = List<SungWord?>.filled(words.length, null);
    for (final (i, (from, to)) in placement.find().indexed) {
      if (from == to) continue;
      found.setAll(from, passages[i].timeWords(words.sublist(from, to)));
    }
    onProgress(1);
    if (found.nonNulls.isEmpty) return const [];
    final sung = completed(
      words,
      _tightened(found, lyrics.lineEnds, singing),
      lineEnds: lyrics.lineEnds,
      length: singing.loudness.length / Singing.framesPerSecond,
    );
    var from = 0;
    return [
      for (final (i, line) in lyrics.lines.indexed)
        SungLine(line, sung.sublist(from, from = lyrics.lineEnds[i])),
    ];
  }

  LyricsPlacement _placementOf(
    _KnownLyrics lyrics,
    Singing singing,
    List<PassageReader> passages,
    List<HeardText> written,
  ) {
    final vocabulary = _listener.vocabulary;
    final words = lyrics.words;
    // Every passage is read once, then some of them again.
    final expected = 3 * passages.length;
    var readings = 0;
    return LyricsPlacement(
      words: words,
      lineEnds: lyrics.lineEnds,
      sizes: [for (final word in words) vocabulary.encode(' $word').length],
      passages: [
        for (final (i, text) in written.indexed)
          HeardPassage(
            vocabulary.decode(text.tokens),
            sungFor: singing.timeSungIn(singing.parts[i]),
          ),
      ],
      fit: (passage, from, to) {
        final fits = passages[passage].fit(words.sublist(from, to));
        onProgress((2 + math.min(1, ++readings / expected)) / 3);
        return fits;
      },
    );
  }

  /// The words [found] where the voice says they are, the others still
  /// missing.
  static List<SungWord?> _tightened(
    List<SungWord?> found,
    List<int> lineEnds,
    Singing singing,
  ) {
    var from = 0;
    final next = tightened([
      for (final end in lineEnds)
        SungLine('', found.sublist(from, from = end).nonNulls.toList()),
    ], singing.loudness).expand((line) => line.words).iterator;
    return [
      for (final word in found)
        word == null ? null : (next..moveNext()).current,
    ];
  }
}

/// Lyrics cut into words.
class _KnownLyrics {
  _KnownLyrics(this.lines) {
    for (final line in lines) {
      words.addAll(_wordsOf(line));
      lineEnds.add(words.length);
    }
  }

  final List<String> lines;
  final List<String> words = [];

  /// After how many words each line ends.
  final List<int> lineEnds = [];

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
