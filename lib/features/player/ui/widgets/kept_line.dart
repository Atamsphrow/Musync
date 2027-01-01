/// PC : la ligne à garder sous les yeux quand d'autres arrivent autour d'elle,
/// pendant que Musync écrit les paroles.
library;

import 'package:musync/core/id3/models/lyrics.dart';

/// Which line of some lyrics is which one of those that replace them.
typedef KeptLine = ({int before, int after});

/// Their times may be put right by a little.
const Duration _slack = Duration(seconds: 1);

/// The line of [before] nearest to the one at [index] that is still in [after].
/// Null when none is: they are those of another song.
KeptLine? keptLine(SyncedLyrics before, SyncedLyrics after, int index) {
  // Only their times are new, as when a text is given some.
  if (index >= 0 &&
      index < before.length &&
      before.toPlainText() == after.toPlainText()) {
    return (before: index, after: index);
  }
  final nearest = [for (var i = 0; i < before.length; i++) i]
    ..sort((a, b) => (a - index).abs().compareTo((b - index).abs()));
  for (final i in nearest) {
    final kept = after.lines.indexWhere(
      (line) => _isSame(line, before.lines[i]),
    );
    if (kept >= 0) return (before: i, after: kept);
  }
  return null;
}

bool _isSame(LyricLine a, LyricLine b) {
  final (from, to) = (a.timestamp, b.timestamp);
  return a.text == b.text &&
      from != null &&
      to != null &&
      (from - to).abs() < _slack;
}
