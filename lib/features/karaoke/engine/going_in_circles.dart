/// PC : reconnaître que Whisper tourne en rond, sans attendre qu'il s'arrête.
library;

import 'dart:math' as math;

/// Fewer tokens than this may well be sung: « la la la… ».
const int _shortestLoop = 32;

/// A line may well be sung three times in a row.
const int _rounds = 4;

/// Whether [words] end with the same ones over and over again, as Whisper does
/// when it has lost the singer: it hardly ever finds its way out.
bool goesInCircles(List<int> words) {
  for (var period = 1; ; period++) {
    final loop = math.max(_shortestLoop, _rounds * period);
    if (loop > words.length) return false;
    final first = words.length - loop + period;
    var i = words.length - 1;
    while (i >= first && words[i] == words[i - period]) {
      i--;
    }
    if (i < first) return true;
  }
}
