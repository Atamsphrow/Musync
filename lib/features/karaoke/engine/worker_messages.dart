/// PC : ce que le processus de calcul du karaoké dit à Musync, une ligne de
/// JSON par message ; et ce que Musync lui demande.
library;

import 'dart:convert';

import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';

export 'package:musync/features/karaoke/engine/worker_jobs.dart';

/// What the worker says, one per line of output.
sealed class WorkerEvent {
  const WorkerEvent();

  /// Null for a line that is none of the worker's: an engine may print too.
  static WorkerEvent? decode(String line) {
    if (!line.startsWith('{')) return null;
    final Object? json;
    try {
      json = jsonDecode(line);
    } on FormatException {
      return null;
    }
    return switch (json) {
      {'opened': final int length, 'segment': final int segment} =>
        InstrumentalOpened(length: length, segment: segment),
      {
        'done': final int index,
        'took': final int took,
        'next': final int next,
      } =>
        SegmentDone(
          index,
          Duration(milliseconds: took),
          next: Duration(milliseconds: next),
        ),
      {'listened': final num share} => LyricsProgress(share.toDouble()),
      {'draft': final draft} => LyricsDrafted(WrittenLyrics.fromJson(draft)),
      {'lyrics': final lyrics} => LyricsWritten(WrittenLyrics.fromJson(lyrics)),
      {'missed': final String cause, 'message': final String message} =>
        LyricsMissed(_causeNamed(cause), message),
      {'trying': final String card} => TryingCard(card),
      {'tried': final trial} => switch (CardTrial.fromJson(trial)) {
        null => null,
        final trial => CardTried(trial),
      },
      {'stopped': final String message} => CardStopped(message),
      {'finished': true} => const WorkFinished(),
      {'failed': final String cause, 'message': final String message} =>
        WorkFailed(_causeNamed(cause), message),
      _ => null,
    };
  }

  static WorkFailure _causeNamed(String name) =>
      WorkFailure.values.asNameMap()[name] ?? .other;

  Map<String, Object?> _toJson();

  String encode() => jsonEncode(_toJson());
}

/// The instrumental exists and can be played: for now, it is the song itself.
/// In samples at 44.1 kHz, as in `SeparationPlan`.
class InstrumentalOpened extends WorkerEvent {
  const InstrumentalOpened({required this.length, required this.segment});

  final int length;
  final int segment;

  @override
  Map<String, Object?> _toJson() => {'opened': length, 'segment': segment};
}

/// The voice is gone from one more segment.
class SegmentDone extends WorkerEvent {
  const SegmentDone(this.index, this.took, {Duration? next})
    : next = next ?? took;

  final int index;

  /// How long one takes, all in all: several may be seen to at the same time.
  final Duration took;

  /// How long it may be until the next one is done.
  final Duration next;

  @override
  Map<String, Object?> _toJson() => {
    'done': index,
    'took': took.inMilliseconds,
    'next': next.inMilliseconds,
  };
}

/// How much of the work on the lyrics is done, from 0 to 1.
class LyricsProgress extends WorkerEvent {
  const LyricsProgress(this.share);

  final double share;

  @override
  Map<String, Object?> _toJson() => {'listened': share};
}

/// The [lyrics] as far as they are written, to be read already: some lines may
/// be missing in between.
class LyricsDrafted extends WorkerEvent {
  const LyricsDrafted(this.lyrics);

  final WrittenLyrics lyrics;

  @override
  Map<String, Object?> _toJson() => {'draft': lyrics};
}

class LyricsWritten extends WorkerEvent {
  const LyricsWritten(this.lyrics);

  final WrittenLyrics lyrics;

  @override
  Map<String, Object?> _toJson() => {'lyrics': lyrics};
}

/// The lyrics could not be written; the work on the voice goes on.
class LyricsMissed extends WorkerEvent {
  const LyricsMissed(this.cause, this.message);

  final WorkFailure cause;

  /// For the log: technical, in English.
  final String message;

  @override
  Map<String, Object?> _toJson() => {'missed': cause.name, 'message': message};
}

/// The graphics card is about to be tried: if nothing comes after this, it
/// took the worker down with it.
class TryingCard extends WorkerEvent {
  const TryingCard(this.card);

  /// Its name; empty while it is being looked for.
  final String card;

  @override
  Map<String, Object?> _toJson() => {'trying': card};
}

/// What the graphics card is worth, for the network of this job.
class CardTried extends WorkerEvent {
  const CardTried(this.trial);

  final CardTrial trial;

  @override
  Map<String, Object?> _toJson() => {'tried': trial};
}

/// The graphics card has failed at what it could do: the processor does the
/// rest alone.
class CardStopped extends WorkerEvent {
  const CardStopped(this.message);

  /// For the log: technical, in English.
  final String message;

  @override
  Map<String, Object?> _toJson() => {'stopped': message};
}

class WorkFinished extends WorkerEvent {
  const WorkFinished();

  @override
  Map<String, Object?> _toJson() => {'finished': true};
}

enum WorkFailure {
  /// The song itself cannot be read.
  song,

  /// The network cannot be opened: its file is damaged or missing.
  model,

  /// Not enough memory.
  memory,

  /// The disk is full, or cannot be written to.
  disk,

  /// Nobody sings, or nothing that can be understood.
  silence,

  /// The song is in a language that is not recognised.
  language,

  /// It has stopped answering. The worker cannot say so itself.
  stuck,

  other,
}

class WorkFailed extends WorkerEvent {
  const WorkFailed(this.cause, this.message);

  final WorkFailure cause;

  /// For the log: technical, in English.
  final String message;

  @override
  Map<String, Object?> _toJson() => {'failed': cause.name, 'message': message};
}
