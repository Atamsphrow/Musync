/// PC : retrouver quand chaque mot est chanté, d'après l'endroit du son que
/// Whisper regardait en le lisant.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Follows the singer through [attention]: for each head, one row of numbers
/// per token read, all of the same length.
///
/// Returns when each of the [count] rows after [from] begins, in steps: the
/// path from the first one to the last that keeps to where they looked, among
/// the first [steps].
List<int> followSinger(
  List<Float32List> attention, {
  required int from,
  required int count,
  required int steps,
}) {
  final looked = _whereTheyLooked(attention, from, count, steps);
  // The cheapest way to each place, from its left, from above or from both.
  final width = steps + 1;
  final cost = Float64List((count + 1) * width)
    ..fillRange(1, (count + 1) * width, double.infinity);
  final came = Uint8List((count + 1) * width);
  for (var row = 1; row <= count; row++) {
    for (var step = 1; step <= steps; step++) {
      final here = row * width + step;
      final both = cost[here - width - 1];
      final above = cost[here - width];
      final left = cost[here - 1];
      final (best, way) = both < above && both < left
          ? (both, _both)
          : above < both && above < left
          ? (above, _above)
          : (left, _left);
      cost[here] = best - looked[(row - 1) * steps + step - 1];
      came[here] = way;
    }
  }
  final starts = List.filled(count, 0);
  for (var (row, step) = (count, steps); row > 0 && step > 0;) {
    starts[row - 1] = step - 1;
    final way = came[row * width + step];
    if (way != _left) row--;
    if (way != _above) step--;
  }
  return starts;
}

const int _both = 0;
const int _above = 1;
const int _left = 2;

/// The heads put together, row after row, only [steps] long.
Float64List _whereTheyLooked(
  List<Float32List> attention,
  int from,
  int count,
  int steps,
) {
  final all = Float64List(count * steps);
  for (final head in attention) {
    // Beyond the passage there is only the silence that was added.
    final rows = from + count + 1;
    final length = head.length ~/ rows;
    final smooth = [
      for (var row = 0; row < rows; row++)
        _smoothed(
          Float32List.sublistView(head, row * length, row * length + steps),
        ),
    ];
    for (var step = 0; step < steps; step++) {
      var (sum, squares) = (0.0, 0.0);
      for (final row in smooth) {
        sum += row[step];
        squares += row[step] * row[step];
      }
      final mean = sum / rows;
      final spread = math.sqrt(math.max(0, squares / rows - mean * mean));
      for (var i = 0; i < count; i++) {
        all[i * steps + step] +=
            (smooth[from + i][step] - mean) /
            math.max(spread, 1e-9) /
            attention.length;
      }
    }
  }
  return all;
}

/// [row] as shares of its sum, each replaced by the middle one of the seven
/// around it.
Float64List _smoothed(Float32List row) {
  const reach = 3;
  var sum = 0.0;
  for (final value in row) {
    sum += value;
  }
  sum = math.max(sum, 1e-12);
  final around = Float64List(2 * reach + 1);
  final result = Float64List(row.length);
  for (var i = 0; i < row.length; i++) {
    for (var j = -reach; j <= reach; j++) {
      // Kept in order as they come.
      final value = row[(i + j).clamp(0, row.length - 1)] / sum;
      var place = j + reach;
      while (place > 0 && around[place - 1] > value) {
        around[place] = around[place - 1];
        place--;
      }
      around[place] = value;
    }
    result[i] = around[reach];
  }
  return result;
}
