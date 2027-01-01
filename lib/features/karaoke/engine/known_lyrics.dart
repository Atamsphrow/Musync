/// PC : retrouver où sont chantées des paroles que l'on connaît déjà.
///
/// Whisper lit les paroles en écoutant un passage du morceau : les mots qui y
/// sont chantés prennent leur temps, les autres s'écrasent au même instant.
/// Il s'y perd quand on lui en donne trop : on part donc de repères sûrs, ce
/// qu'il a entendu de lui-même, puis on resserre à chaque lecture.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/letter_matching.dart';
import 'package:musync/features/karaoke/engine/singing.dart';

/// How a word fits in a passage it was read along with.
class WordFit {
  const WordFit({required this.odds, required this.seconds});

  /// How likely it is there after the words before it, as a logarithm.
  final double odds;

  /// How long it is sung for.
  final double seconds;
}

/// A passage of the song, and what Whisper wrote down for it by itself.
class HeardPassage {
  const HeardPassage(
    this.text, {
    required this.sungFor,
    this.before = Unheard.nothing,
  });

  final String text;

  /// How long somebody sings, in seconds.
  final double sungFor;

  /// What nobody has listened to yet between the last passage and this one.
  final Unheard before;
}

/// Which words are [sung] in a passage, among those [read] along with it: from
/// the first one to the one after the last.
typedef FoundWords = ({(int, int) sung, (int, int) read});

/// Shares the words of known lyrics out between the passages of a song.
class LyricsPlacement {
  /// [sizes] tells how many tokens each word takes, and [lineEnds] after how
  /// many words each line ends. [fit] reads the words from one place to
  /// another along with a passage: as many of them as it can. The same ones are
  /// often asked for again. The [rest] comes after the last passage: some of
  /// the song may still be left to listen to.
  LyricsPlacement({
    required List<String> words,
    required List<int> lineEnds,
    required List<int> sizes,
    required this.passages,
    required this.fit,
    this.rest = Unheard.nothing,
  }) : _words = [for (final word in words) lettersOf(word)],
       _lineStarts = {0, ...lineEnds} {
    _lettersBefore = _sumsOf([for (final word in _words) _lengthOf(word)]);
    _tokensBefore = _sumsOf(sizes);
  }

  final List<HeardPassage> passages;
  final List<WordFit> Function(int passage, int from, int to) fit;
  final Unheard rest;

  final List<String> _words;
  final Set<int> _lineStarts;
  late final List<int> _lettersBefore;
  late final List<int> _tokensBefore;

  static int _lengthOf(String word) => math.max(1, word.length);

  static List<int> _sumsOf(List<int> values) {
    var sum = 0;
    return [0, for (final value in values) sum += value];
  }

  late final String _known = _words.join();
  late final List<String> _heard = [
    for (final passage in passages) lettersOf(passage.text),
  ];
  late final List<List<(int, int)>> _phrases = phrasesHeard(
    _known,
    _heard.join(),
  );

  /// How long somebody sings in the passages, then in the whole song.
  late final double _heardFor = passages.fold(
    0,
    (sum, passage) => sum + passage.sungFor,
  );
  late final double _sungFor = passages.fold(
    _heardFor + rest.likely,
    (sum, passage) => sum + passage.before.likely,
  );

  /// Any two songs have less than this share of their phrases in common.
  static const double _chance = 0.05;
  static const int _fewestLetters = 40;
  static const double _sameLetters = 0.8;

  /// Whether these seem to be the lyrics of another song: next to nothing of
  /// them was heard. Nobody can tell when Whisper writes with other letters.
  bool get isAnotherSong {
    final heard = _heard.join();
    final letters = {..._known.split('')};
    final readable = heard.split('').where(letters.contains).length;
    final least = math.min(_known.length, heard.length);
    if (least < _fewestLetters || readable < _sameLetters * heard.length) {
      return false;
    }
    final common = _phrases.fold(0, (sum, phrase) => sum + phrase.length);
    return common < _chance * least;
  }

  /// Whether too little was heard to tell if these are the right lyrics.
  bool get isTooSoon =>
      _phrases.isEmpty && _heard.join().length < _fewestLetters;

  static const int _mostReadings = 4;

  /// How many words more to read, before and after those found last.
  static const int _surroundings = 12;

  /// For each passage, the first word sung there and the one after the last.
  List<(int, int)> find() {
    final widest = _ranges();
    var shares = _shareOut(widest);
    for (var reading = 1; reading < _mostReadings; reading++) {
      final last = shares;
      shares = _shareOut(_around(last, widest));
      if (shares.indexed.every((share) => share.$2 == last[share.$1])) break;
    }
    return shares;
  }

  /// The same while some of the song is still to be listened to. Reads as
  /// little as it can: [last] is what came of it before, for the passages that
  /// were there already.
  List<FoundWords> findSoFar(List<FoundWords?> last) {
    final everywhere = List.filled(passages.length, (0, _words.length));
    var read = _rangesSoFar(last);
    var shares = _shareOut(read);
    for (var reading = 1; reading < _mostReadings; reading++) {
      final wider = _around(shares, everywhere);
      final next = [
        for (final (i, range) in read.indexed)
          _isAround(range, shares[i]) ? range : wider[i],
      ];
      if (next.indexed.every((range) => range.$2 == read[range.$1])) break;
      read = next;
      shares = _shareOut(read);
    }
    return [
      for (final (i, share) in shares.indexed) (sung: share, read: read[i]),
    ];
  }

  /// Whether some of the words between two passages may be sung where nobody
  /// has listened yet: null for the beginning and the end of the song.
  bool isLeftBetween(int? first, int? last) {
    final from = first == null ? 0 : first + 1;
    final to = last ?? passages.length;
    var left = last == null ? rest.longest : 0.0;
    for (var i = from; i <= to && i < passages.length; i++) {
      left += passages[i].before.longest;
    }
    return left >= _nearlyNothing;
  }

  /// How many words have to be read around those found, to be sure that no other
  /// one is sung there; and how many are too much for Whisper to find its way.
  static const int _fewestAround = 4;
  static const int _mostAround = 20;

  bool _isAround((int, int) range, (int, int) share) {
    // Read on their own, words that nobody sings here would seem to fit.
    if (share.$1 == share.$2) return true;
    final before = share.$1 - range.$1;
    final after = range.$2 - share.$2;
    return before <= _mostAround &&
        after <= _mostAround &&
        (before >= _fewestAround || range.$1 == 0) &&
        (after >= _fewestAround || range.$2 == _words.length);
  }

  /// What to read first along with each passage: the same as [last] time, if
  /// what was heard since does not say otherwise.
  List<(int, int)> _rangesSoFar(List<FoundWords?> last) {
    final sure = _sureWords();
    final (from, to) = _boundsOf(sure);
    bool isKept(int i, (int, int) share) {
      final own = sure[i];
      return share.$1 >= from[i] - _surroundings &&
          share.$2 <= to[i] + _surroundings &&
          (own == null || share.$1 < own.$2 && share.$2 > own.$1);
    }

    final kept = [
      for (final (i, found) in last.indexed)
        found != null && isKept(i, found.sung) ? found : null,
    ];
    final expected = _expectedLetters({
      ...sure,
      for (final (i, found) in kept.indexed)
        if (found case (sung: (final from, final to), read: _) when from < to)
          i: (from, to),
    });
    return [
      for (final (i, found) in kept.indexed)
        found?.read ??
            _nextTo(kept, i) ??
            _narrowed(from[i], math.max(from[i], to[i]), expected[i]),
    ];
  }

  /// Less than this between two passages is no more than a word or two.
  static const double _nearlyNothing = 0.5;

  /// How much more to read than what a passage seems to hold.
  static const double _slack = 1.25;

  /// What to read along with the passage [i] when nothing is left to listen to
  /// between it and one that was [found]: the words go on from one to the
  /// other.
  (int, int)? _nextTo(List<FoundWords?> found, int i) {
    (int, int)? sungIn(int near) {
      final gap = passages.elementAtOrNull(math.max(near, i))?.before;
      return gap == null || gap.longest >= _nearlyNothing
          ? null
          : found.elementAtOrNull(near)?.sung;
    }

    final before = i == 0 ? null : sungIn(i - 1);
    final after = sungIn(i + 1);
    if (before == null && after == null) return null;
    final letters =
        _slack *
        math.max(
          _heard[i].length,
          _lettersBefore.last * passages[i].sungFor / _sungFor,
        );
    final from = before?.$2 ?? _wordAt(_lettersBefore[after!.$1] - letters);
    final to = before == null
        ? after!.$1
        : math.min(
            after?.$1 ?? _words.length,
            _wordAt(_lettersBefore[from] + letters) + 1,
          );
    var first = math.max(0, from - _surroundings);
    var last = math.min(_words.length, math.max(from, to) + _surroundings);
    while (_tokensIn(first, last) > _mostTokens) {
      before == null ? first++ : last--;
    }
    return (first, last);
  }

  /// The word that holds this [letter] of the lyrics.
  int _wordAt(double letter) {
    final next = _lettersBefore.indexWhere((before) => before > letter);
    return next < 0 ? _words.length : math.max(0, next - 1);
  }

  List<(int, int)> _around(List<(int, int)> shares, List<(int, int)> widest) {
    final ranges = <(int, int)>[];
    var last = 0;
    for (final (i, (from, to)) in shares.indexed) {
      // When nothing seems to be sung here, look after the words before.
      final first = from == to ? math.min(from, last) : from;
      final start = math.max(widest[i].$1, first - _surroundings);
      final end = math.min(widest[i].$2, to + _surroundings);
      ranges.add((start, math.max(start, end)));
      last = to;
    }
    return ranges;
  }

  /// Read all at once, more tokens than this lead Whisper astray.
  static const int _mostTokens = 200;

  int _tokensIn(int from, int to) => _tokensBefore[to] - _tokensBefore[from];

  /// The words each passage may hold: from the last sure one of the passages
  /// before to the first sure one of those after.
  List<(int, int)> _ranges() {
    final sure = _sureWords();
    final (from, to) = _boundsOf(sure);
    final expected = _expectedLetters(sure);
    return [
      for (var i = 0; i < passages.length; i++)
        _narrowed(from[i], math.max(from[i], to[i]), expected[i]),
    ];
  }

  (List<int> from, List<int> to) _boundsOf(Map<int, (int, int)> sure) {
    final count = passages.length;
    final from = List.filled(count, 0);
    final to = List.filled(count, _words.length);
    for (var i = 1; i < count; i++) {
      from[i] = sure[i - 1]?.$2 ?? from[i - 1];
    }
    for (var i = count - 2; i >= 0; i--) {
      to[i] = sure[i + 1]?.$1 ?? to[i + 1];
    }
    return (from, to);
  }

  /// What can be read of the words [from] to [to], around the letters
  /// [expected].
  (int, int) _narrowed(int from, int to, (double, double) expected) {
    if (_tokensIn(from, to) <= _mostTokens) return (from, to);
    var first = _wordAt(expected.$1).clamp(from, to);
    var last = math.min(to, _wordAt(expected.$2).clamp(from, to) + 1);
    while (_tokensIn(first, last) < _mostTokens) {
      if (first > from) first--;
      if (last < to) last++;
    }
    return (first, last);
  }

  /// The letters each passage should hold, were they sung at an even pace
  /// between two sure passages. With as many again on each side.
  List<(double, double)> _expectedLetters(Map<int, (int, int)> sure) {
    final letters = _lettersBefore.last.toDouble();
    final starts = <double>[];
    var time = 0.0;
    for (final passage in passages) {
      time += passage.before.likely;
      starts.add(time);
      time += passage.sungFor;
    }
    time += rest.likely;
    final known = [
      (0.0, 0.0),
      for (final (i, passage) in passages.indexed)
        if (sure[i] case (final from, final to))
          (
            starts[i] + passage.sungFor / 2,
            (_lettersBefore[from] + _lettersBefore[to]) / 2,
          ),
      (time, letters),
    ];
    double at(double time) {
      final next = known.indexWhere((point) => point.$1 >= time, 1);
      final (t1, l1) = next < 0 ? known.last : known[next];
      final (t0, l0) = known[(next < 0 ? known.length - 1 : next) - 1];
      return t1 <= t0 ? l1 : l0 + (l1 - l0) * (time - t0) / (t1 - t0);
    }

    return [
      for (final (i, passage) in passages.indexed)
        () {
          final from = at(starts[i]);
          final to = at(starts[i] + passage.sungFor);
          final room = math.max(to - from, letters * passage.sungFor / time);
          return (from - room, to + room);
        }(),
    ];
  }

  /// The words Whisper wrote down by itself, by passage: the first one, and
  /// the one after the last. Of a chorus, nobody knows which one was heard:
  /// only the phrases found once in the lyrics are sure.
  Map<int, (int, int)> _sureWords() {
    final wordOf = [
      for (final (i, word) in _words.indexed) ...List.filled(word.length, i),
    ];
    final passageOf = [
      for (final (i, text) in _heard.indexed) ...List.filled(text.length, i),
    ];
    final found = <int, List<int>>{};
    for (final phrase in _phrases) {
      final text = _known.substring(phrase.first.$1, phrase.last.$1 + 1);
      if (_known.indexOf(text) != _known.lastIndexOf(text)) continue;
      for (final (i, j) in phrase) {
        (found[wordOf[i]] ??= []).add(passageOf[j]);
      }
    }
    final sure = <int, (int, int)>{};
    for (final MapEntry(key: word, value: places) in found.entries) {
      if (places.length < math.min(3, _words[word].length)) continue;
      sure.update(
        places[places.length ~/ 2],
        (words) => (words.$1, word + 1),
        ifAbsent: () => (word, word + 1),
      );
    }
    return sure;
  }

  // What follows is in logarithms of odds.

  /// What leaving a word out costs, and each of its letters: one Whisper
  /// finds hard to read costs more.
  static const double _unsung = -3;
  static const double _unsungLetter = -0.8;

  /// What changing passages in the middle of a line costs.
  static const double _cutLine = -1;

  /// What leaving a word for later costs, next to leaving it out: it may well
  /// be sung where nobody has listened yet. Each letter of one Whisper guesses
  /// costs half as much as having no time to be sung here.
  static const double _laterShare = 0.5;
  static const double _guessed = _squashed / 2;

  /// How many words in a row make a line known, and how far back.
  static const int _sameWords = 3;
  static const int _recently = 60;

  /// The words that were just sung after the same ones as here: Whisper guesses
  /// them without hearing them.
  late final List<bool> _isAgain = [
    for (var i = 0; i < _words.length; i++) _comesAgain(i),
  ];

  bool _comesAgain(int word) {
    for (
      var before = word - 1;
      before >= _sameWords - 1 && word - before <= _recently;
      before--
    ) {
      var same = 0;
      while (same < _sameWords &&
          _words[before - same] == _words[word - same]) {
        same++;
      }
      if (same == _sameWords) return true;
    }
    return false;
  }

  /// The best way to share the words out, each passage taking neighbours from
  /// its range in [ranges]; the others are left for later, where some of the
  /// song is still to be listened to.
  List<(int, int)> _shareOut(List<(int, int)> ranges) {
    final count = _words.length;
    final fits = [
      for (final (i, (from, to)) in ranges.indexed)
        from < to ? fit(i, from, to) : const <WordFit>[],
    ];
    final odds = _bestOdds(ranges, fits);
    final usual = _usualOf(odds);
    final unsung = [
      for (final word in _words)
        _unsung + (_unsungLetter + usual) * _lengthOf(word),
    ];
    final later = [
      for (final (i, word) in _words.indexed)
        _isAgain[i]
            ? (math.max(usual, odds[i] ?? usual) + _guessed) * _lengthOf(word)
            : usual * _lengthOf(word) +
                  _laterShare * (_unsung + _unsungLetter * _lengthOf(word)),
    ];
    double cut(int word) =>
        word == count || _lineStarts.contains(word) ? 0 : _cutLine;

    // The best total once the first words are placed, passage after passage.
    var best = Float64List(count + 1);
    for (var i = 0; i < count; i++) {
      best[i + 1] = best[i] + unsung[i];
    }
    // Tells which words it is better to pass over, for so much each.
    Uint8List passOver(List<double> costs) {
      final isPassed = Uint8List(count + 1);
      for (var word = 1; word <= count; word++) {
        final total = best[word - 1] + costs[word - 1];
        if (total > best[word]) {
          best[word] = total;
          isPassed[word] = 1;
        }
      }
      return isPassed;
    }

    Uint8List leaveFor(Unheard unheard) => unheard.longest < _nearlyNothing
        ? Uint8List(count + 1)
        : passOver(later);
    final starts = <List<int>>[];
    final skipped = <Uint8List>[];
    final left = <Uint8List>[];
    for (final (i, (first, _)) in ranges.indexed) {
      left.add(leaveFor(passages[i].before));
      final scores = _scoresOf(fits[i], first, usual);
      final last = first + fits[i].length;
      // At first, nothing is sung here.
      final next = Float64List.fromList(best);
      final start = [for (var word = 0; word <= count; word++) word];
      for (var from = first; from < last; from++) {
        final before = best[from] + cut(from) - scores[from - first];
        for (var to = from + 1; to <= last; to++) {
          final total = before + scores[to - first] + cut(to);
          if (total > next[to]) {
            next[to] = total;
            start[to] = from;
          }
        }
      }
      best = next;
      starts.add(start);
      skipped.add(passOver(unsung));
    }
    left.add(leaveFor(rest));

    final shares = List.filled(ranges.length, (0, 0));
    var end = count;
    void goBack(Uint8List isPassed) {
      while (isPassed[end] == 1) {
        end--;
      }
    }

    for (var i = ranges.length - 1; i >= 0; i--) {
      goBack(left[i + 1]);
      goBack(skipped[i]);
      shares[i] = (starts[i][end], end);
      end = starts[i][end];
    }
    return shares;
  }

  /// What a word loses at most for being unlikely: Whisper does not know every
  /// name.
  static const double _mostUnlikely = -10;

  /// What each letter of a word costs when there is no time to sing it, in
  /// less than this share of the usual time.
  static const double _squashed = -0.6;
  static const double _shortest = 0.35;

  /// How well the words from [first] on fit, added up.
  Float64List _scoresOf(List<WordFit> fits, int first, double usual) {
    final pace = _sungFor / _lettersBefore.last;
    final scores = Float64List(fits.length + 1);
    for (final (i, fit) in fits.indexed) {
      final letters = _lengthOf(_words[first + i]);
      final time = fit.seconds / (_shortest * pace * letters);
      scores[i + 1] =
          scores[i] +
          math.max(fit.odds, _mostUnlikely + usual * letters) +
          _squashed * letters * (1 - math.min(1, time));
    }
    return scores;
  }

  /// How likely each letter of the words is, where they fit best.
  Map<int, double> _bestOdds(
    List<(int, int)> ranges,
    List<List<WordFit>> fits,
  ) {
    final best = <int, double>{};
    for (final (i, passage) in fits.indexed) {
      for (final (j, fit) in passage.indexed) {
        final word = ranges[i].$1 + j;
        final odds = fit.odds / _lengthOf(_words[word]);
        best[word] = math.max(best[word] ?? odds, odds);
      }
    }
    return best;
  }

  /// How likely a letter usually is, of the words with these [odds]: nearly 0
  /// in a language Whisper knows well, much less in one it hardly ever heard.
  double _usualOf(Map<int, double> odds) {
    if (odds.isEmpty) return 0;
    final sorted = odds.values.toList()..sort();
    // The others are sung where nobody has listened yet.
    final sung = (_words.length * _heardFor / _sungFor).ceil();
    final count = sung.clamp(1, sorted.length);
    return sorted[sorted.length - count + count ~/ 2];
  }
}
