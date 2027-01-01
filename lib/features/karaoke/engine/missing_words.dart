/// PC : donner un moment aux mots que Whisper n'a trouvés nulle part, d'après
/// leurs voisins : une ligne incomplète ne pourrait pas se colorer mot à mot.
library;

import 'dart:math' as math;

import 'package:musync/features/karaoke/engine/letter_matching.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';

/// All of [words] with their times, whether [found] or not. At least one was.
///
/// The others are sung at the usual pace: next to the words found in their
/// line, or else halfway between the lines around them. [lineEnds] tells
/// after how many words each line ends, and [length] how long the song lasts.
List<SungWord> completed(
  List<String> words,
  List<SungWord?> found, {
  required List<int> lineEnds,
  required double length,
}) {
  final pace = paceOf(found.nonNulls);
  final all = <SungWord>[];
  while (all.length < words.length) {
    final from = all.length;
    if (found[from] case final word?) {
      all.add(word);
      continue;
    }
    final next = found.indexWhere((word) => word != null, from);
    final to = next < 0 ? words.length : next;
    all.addAll(
      _between(
        all.lastOrNull?.end,
        next < 0 ? null : found[next]!.start,
        lines: _linesOf(words, from, to, lineEnds),
        startsLine: from == 0 || lineEnds.contains(from),
        endsLine: next < 0 || lineEnds.contains(to),
        pace: pace,
        length: length,
      ),
    );
  }
  return _inOrder(all);
}

/// The [lines] of a song that is still being listened to: those [found], at
/// least in part, with all their words, and the others without any when they
/// [mayCome] later. That is asked of all the words missing between two found
/// ones, from the first to the one after the last.
List<SungLine> completedSoFar(
  List<String> lines,
  List<String> words,
  List<SungWord?> found, {
  required List<int> lineEnds,
  required double length,
  required bool Function(int from, int to) mayCome,
}) {
  final isToCome = List.filled(words.length, false);
  for (var from = 0; from < words.length; from++) {
    if (found[from] != null) continue;
    final next = found.indexWhere((word) => word != null, from);
    final to = next < 0 ? words.length : next;
    if (mayCome(from, to)) isToCome.fillRange(from, to, true);
    from = to;
  }
  var last = 0;
  final ranges = [for (final end in lineEnds) (last, last = end)];
  bool isPlaced((int, int) range) =>
      isToCome.sublist(range.$1, range.$2).contains(false);

  // The words of the others are left out: they have no moment yet.
  final placed = ranges.where(isPlaced).toList();
  var count = 0;
  final sung = completed(
    [for (final (from, to) in placed) ...words.sublist(from, to)],
    [for (final (from, to) in placed) ...found.sublist(from, to)],
    lineEnds: [for (final (from, to) in placed) count += to - from],
    length: length,
  ).iterator;
  return [
    for (final (i, range) in ranges.indexed)
      SungLine(lines[i], [
        if (isPlaced(range))
          for (var word = range.$1; word < range.$2; word++)
            (sung..moveNext()).current,
      ]),
  ];
}

/// The words [from] to [to], line by line.
List<List<String>> _linesOf(
  List<String> words,
  int from,
  int to,
  List<int> lineEnds,
) {
  final lines = <List<String>>[];
  var start = from;
  for (final end in [...lineEnds.where((end) => end < to), to]) {
    if (end <= start) continue;
    lines.add(words.sublist(start, end));
    start = end;
  }
  return lines;
}

/// The words of [lines], sung after [before] and before [after].
List<SungWord> _between(
  double? before,
  double? after, {
  required List<List<String>> lines,
  required bool startsLine,
  required bool endsLine,
  required double pace,
  required double length,
}) {
  final wanted = lines
      .expand((line) => line)
      .fold(0.0, (sum, word) => sum + pace * letterCount(word));
  final start = before ?? math.max(0, after! - wanted);
  final end = after ?? math.min(length, start + wanted);
  final room = math.max(0.0, end - start);
  // Silence goes between the lines, never inside of one.
  final pauses = lines.length - 1 + (startsLine ? 1 : 0) + (endsLine ? 1 : 0);
  final speed = pauses == 0 ? room / wanted : math.min(1.0, room / wanted);
  final pause = pauses == 0 ? 0.0 : (room - wanted * speed) / pauses;
  final sung = <SungWord>[];
  var time = start + (startsLine ? pause : 0);
  for (final line in lines) {
    for (final word in line) {
      final from = time;
      time += pace * letterCount(word) * speed;
      sung.add(SungWord(word, from, time));
    }
    time += pause;
  }
  return sung;
}

/// Two passages may overlap a little: [words] with none before the last.
List<SungWord> _inOrder(List<SungWord> words) {
  var last = 0.0;
  return [
    for (final word in words)
      SungWord(
        word.text,
        last = math.max(last, word.start),
        math.max(last, word.end),
      ),
  ];
}
