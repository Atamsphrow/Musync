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

/// A passage that was listened to, and what was made of it since.
class _Passage {
  _Passage(this.heard, this.languages);

  final OnnxTensor heard;

  /// How much it sounds like each language.
  final Map<String, double> languages;

  /// Those it was last written in, and what came of it.
  String? language;
  late PassageReader reader;
  late HeardText text;

  /// The same line by line, once they are asked for.
  List<SungLine>? lines;

  /// How well known words fit here, from one of them to another, and when they
  /// are sung if all of them are. Then those that are, as far as is known.
  final Map<(int, int), List<WordFit>> fits = {};
  final Map<(int, int), List<SungWord>> times = {};
  FoundWords? found;

  List<SungWord> timesOf(List<String> words, int from, int to) => from == to
      ? const []
      : times[(from, to)] ??= reader.timeWords(words.sublist(from, to));
}

/// Writes the lyrics of a song passage after passage, while the rest of its
/// voice is still to come.
class LyricsWriter {
  /// The [known] lyrics, line after line, are to be given their times: or
  /// else, and when they are those of another song, whatever is heard is
  /// written down. In [language], or the one it sounds like.
  LyricsWriter(this.listener, {List<String>? known, String? language})
    : _known = _KnownLyrics.of(known),
      _given = language;

  final WhisperListener listener;
  final _KnownLyrics? _known;
  final String? _given;
  final Map<SungPart, _Passage> _heard = {};

  /// Below this, Whisper only guesses the language.
  static const double _sureOfLanguage = 0.5;

  /// Below this, it does not know the language: 0.21 at most for Malagasy,
  /// 0.67 at least for the songs it can write down.
  static const double _knowsLanguage = 0.3;

  /// From this on, the rest of the song hardly ever says otherwise: as long as
  /// so many seconds of it are sung. One that Whisper does not know may well
  /// sound like another one up to 0.47.
  static const double _clearLanguage = 0.6;
  static const double _leastSung = 8;

  /// Even a language that a passage does not sound like at all may be the one
  /// of the song.
  static const double _smallestShare = 1e-6;

  /// Listens to [part], whose [sound] at 16 kHz this is, and writes it down if
  /// the language is clear by now.
  void hear(Singing singing, SungPart part, Float32List sound) {
    _forgetOthers(singing);
    _heard.remove(part)?.heard.dispose();
    final heard = listener.listen(sound);
    final passage = _heard[part] = _Passage(heard, listener.languagesOf(heard));
    final language = _languageSoFar(singing);
    if (language != null) _write(part, passage, language);
  }

  /// Whether some of what was heard is not written, or in another language than
  /// the one it seems to be now.
  bool isBehind(Singing singing) => _late(singing).isNotEmpty;

  /// Writes one passage of it: the first one that is still sung at the second
  /// [from] or later, if any.
  void catchUp(Singing singing, {double from = 0}) {
    final late = _late(singing);
    if (late.isEmpty) return;
    final (part, passage) = late.firstWhere(
      (it) => it.$1.end > from,
      orElse: () => late.first,
    );
    _write(part, passage, _languageSoFar(singing)!);
  }

  List<(SungPart, _Passage)> _late(Singing singing) {
    // Known lyrics are there to be read already.
    final language = _known == null ? _languageSoFar(singing) : null;
    return [
      if (language != null)
        for (final (part, passage) in _inOrder)
          if (passage.language != language) (part, passage),
    ];
  }

  /// What there is so far, to be read while the rest comes: null while the
  /// language is not clear. Known lyrics are all there, those not found yet
  /// without their words.
  WrittenLyrics? draftOf(Singing singing) {
    _forgetOthers(singing);
    if (_known case final known?) return _knownSoFar(known, singing);
    final language = _languageSoFar(singing);
    if (language == null) return null;
    final lines = _linesOf(singing, [
      for (final (_, passage) in _inOrder)
        if (passage.language == language) passage,
    ]);
    if (lines.isEmpty) return null;
    return WrittenLyrics(lines, language: language, isKnown: false);
  }

  /// The lyrics, once all the parts of [singing] were heard. [onProgress] is
  /// told how much of what is left to do is done, from 0 to 1.
  ///
  /// Throws [NoLyricsHeard], or [UnknownLanguage] when it has to be given.
  WrittenLyrics finish(
    Singing singing, {
    void Function(double share)? onProgress,
  }) {
    _forgetOthers(singing);
    if (_heard.isEmpty) throw const NoLyricsHeard();
    final languages = _languagesOf(singing);
    final spoken = _given ?? _likeliest(languages);
    final known = _known;
    if (known == null &&
        _given == null &&
        languages[spoken]! < _knowsLanguage) {
      throw UnknownLanguage(languages);
    }
    final passages = _inOrder;
    // Reading takes as long as writing.
    final steps = 2 * passages.length;
    var done = 0;
    void step() => onProgress?.call(++done / steps);
    for (final (part, passage) in passages) {
      if (passage.language != spoken) _write(part, passage, spoken);
      step();
    }
    final placement = known == null
        ? null
        : _placementOf(
            known,
            singing,
            passages,
            isOver: true,
            onProgress: (share) => onProgress?.call((1 + share) / 2),
          );
    final isKnown =
        placement != null &&
        !(languages[spoken]! > _sureOfLanguage && placement.isAnotherSong);
    final lines = isKnown
        ? _asKnown(known!, placement, singing, passages)
        : _linesOf(singing, [
            for (final (_, passage) in passages) passage,
          ], onRead: step);
    onProgress?.call(1);
    if (lines.isEmpty) throw const NoLyricsHeard();
    return WrittenLyrics(lines, language: spoken, isKnown: isKnown);
  }

  /// What it heard, as the song goes.
  List<(SungPart, _Passage)> get _inOrder =>
      [for (final MapEntry(:key, :value) in _heard.entries) (key, value)]
        ..sort((a, b) => a.$1.from.compareTo(b.$1.from));

  /// [singing] may have found better parts since: longer ones, most often.
  void _forgetOthers(Singing singing) {
    final parts = singing.parts.toSet();
    _heard.removeWhere((part, passage) {
      if (parts.contains(part)) return false;
      passage.heard.dispose();
      return true;
    });
  }

  void _write(SungPart part, _Passage passage, String language) {
    final reader = PassageReader(listener, passage.heard, part, language);
    passage
      ..reader = reader
      ..text = reader.write()
      ..language = language
      ..lines = null
      ..fits.clear()
      ..times.clear()
      ..found = null;
  }

  /// The language to write in for now, if any.
  String? _languageSoFar(Singing singing) {
    if (_given != null) return _given;
    if (_heard.isEmpty) return null;
    final languages = _languagesOf(singing);
    final likeliest = _likeliest(languages);
    // What is written then only serves to find one's way in known lyrics.
    if (_known != null) return likeliest;
    final sung = _heard.keys.fold(
      0.0,
      (sum, part) => sum + singing.timeSungIn(part),
    );
    final isClear =
        sung >= _leastSung && languages[likeliest]! >= _clearLanguage;
    // Begun, it goes on for as long as no other one is likelier.
    final isBegun = _heard.values.any((it) => it.language == likeliest);
    return isClear || isBegun ? likeliest : null;
  }

  static String _likeliest(Map<String, double> languages) =>
      languages.entries.reduce((a, b) => b.value > a.value ? b : a).key;

  /// How much what was heard sounds like each language: they add up to 1. It
  /// has to be likely all along, not only here and there; each passage counts
  /// for as long as somebody sings in it.
  Map<String, double> _languagesOf(Singing singing) {
    final odds = <String, double>{};
    var sung = 0.0;
    for (final MapEntry(key: part, value: passage) in _heard.entries) {
      final seconds = singing.timeSungIn(part);
      sung += seconds;
      passage.languages.forEach((code, share) {
        odds[code] =
            (odds[code] ?? 0) +
            seconds * math.log(math.max(share, _smallestShare));
      });
    }
    return sharesOf(odds.map((code, odds) => MapEntry(code, odds / sung)));
  }

  /// Whisper goes with it.
  void dispose() {
    for (final passage in _heard.values) {
      passage.heard.dispose();
    }
    _heard.clear();
    listener.dispose();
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

  /// The lines written for [passages], where the voice says they are.
  List<SungLine> _linesOf(
    Singing singing,
    List<_Passage> passages, {
    void Function()? onRead,
  }) {
    final lines = <SungLine>[];
    for (final passage in passages) {
      final _Passage(:reader, :text) = passage;
      lines.addAll(
        passage.lines ??= text.certainty < _leastCertain
            ? const []
            : reader
                  .timeLines(text.tokens)
                  .where((line) => !_madeUp.hasMatch(line.text))
                  .toList(),
      );
      onRead?.call();
    }
    return withoutOverlap(tightened(lines, singing.loudness));
  }

  List<SungLine> _asKnown(
    _KnownLyrics lyrics,
    LyricsPlacement placement,
    Singing singing,
    List<(SungPart, _Passage)> passages,
  ) {
    final words = lyrics.words;
    final found = List<SungWord?>.filled(words.length, null);
    for (final (i, (from, to)) in placement.find().indexed) {
      found.setAll(from, passages[i].$2.timesOf(words, from, to));
    }
    if (found.nonNulls.isEmpty) return const [];
    final sung = completed(
      words,
      _tightened(found, lyrics.lineEnds, singing),
      lineEnds: lyrics.lineEnds,
      length: _lengthOf(singing),
    );
    var from = 0;
    return [
      for (final (i, line) in lyrics.lines.indexed)
        SungLine(line, sung.sublist(from, from = lyrics.lineEnds[i])),
    ];
  }

  /// Known [lyrics] with the times of the words found in what was heard so
  /// far. Null when there are none, or when nothing of them was heard.
  WrittenLyrics? _knownSoFar(_KnownLyrics lyrics, Singing singing) {
    if (_heard.isEmpty) return null;
    final passages = _inOrder;
    final languages = _languagesOf(singing);
    final spoken = _given ?? _likeliest(languages);
    final placement = _placementOf(lyrics, singing, passages, isOver: false);
    if (placement.isTooSoon ||
        languages[spoken]! > _sureOfLanguage && placement.isAnotherSong) {
      return null;
    }
    final words = lyrics.words;
    final found = List<SungWord?>.filled(words.length, null);
    // In which passage each one is.
    final places = List<int?>.filled(words.length, null);
    for (final (i, place) in placement.findSoFar([
      for (final (_, passage) in passages) passage.found,
    ]).indexed) {
      final (_, passage) = passages[i];
      passage.found = place;
      final (from, to) = place.sung;
      found.setAll(from, passage.timesOf(words, from, to));
      places.fillRange(from, to, i);
    }
    if (found.nonNulls.isEmpty) return null;
    return WrittenLyrics(
      completedSoFar(
        lyrics.lines,
        words,
        _tightened(found, lyrics.lineEnds, singing),
        lineEnds: lyrics.lineEnds,
        length: _lengthOf(singing),
        mayCome: (from, to) => placement.isLeftBetween(
          from == 0 ? null : places[from - 1],
          places.elementAtOrNull(to),
        ),
      ),
      language: spoken,
      isKnown: true,
    );
  }

  static double _lengthOf(Singing singing) =>
      singing.loudness.length / Singing.framesPerSecond;

  /// [isOver]: nobody sings anywhere else than in [passages].
  LyricsPlacement _placementOf(
    _KnownLyrics lyrics,
    Singing singing,
    List<(SungPart, _Passage)> passages, {
    required bool isOver,
    void Function(double share)? onProgress,
  }) {
    Unheard unheardIn(int from, int to) =>
        isOver ? Unheard.nothing : singing.unheardIn(from, to);
    final vocabulary = listener.vocabulary;
    final words = lyrics.words;
    // Every passage is read once, then some of them again.
    final expected = 3 * passages.length;
    var readings = 0;
    return LyricsPlacement(
      words: words,
      lineEnds: lyrics.lineEnds,
      sizes: [for (final word in words) vocabulary.encode(' $word').length],
      passages: [
        for (final (i, (part, passage)) in passages.indexed)
          HeardPassage(
            vocabulary.decode(passage.text.tokens),
            sungFor: singing.timeSungIn(part),
            before: unheardIn(i == 0 ? 0 : passages[i - 1].$1.to, part.from),
          ),
      ],
      rest: unheardIn(
        passages.last.$1.to,
        singing.loudness.length * Singing.frame,
      ),
      fit: (passage, from, to) {
        final _Passage(:fits, :reader) = passages[passage].$2;
        if (fits[(from, to)] case final known?) return known;
        final read = fits[(from, to)] = reader.fit(words.sublist(from, to));
        onProgress?.call(math.min(1, ++readings / expected));
        return read;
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
  _KnownLyrics._(this.lines) {
    for (final line in lines) {
      words.addAll(_wordsOf(line));
      lineEnds.add(words.length);
    }
  }

  /// Null for [lines] without a word: those are no lyrics.
  static _KnownLyrics? of(List<String>? lines) {
    if (lines == null) return null;
    final lyrics = _KnownLyrics._(lines);
    return lyrics.words.isEmpty ? null : lyrics;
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
