/// PC : où en est le karaoké du morceau en cours.
library;

import 'package:flutter/foundation.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// What becomes of the voice of the song being played, and of its lyrics.
@immutable
class KaraokeState {
  const KaraokeState({
    this.isOn = false,
    this.isVoiceGone = false,
    this.isVoiceBack = false,
    this.progress,
    this.wait,
    this.failure,
    this.lyrics,
    this.preparation,
  });

  /// « Karaoké » is asked for, for this song and the next ones.
  final bool isOn;

  /// The voice is not heard any more.
  final bool isVoiceGone;

  /// It had gone, and is heard again for now: it is taken away more slowly than
  /// the music goes, or not in order.
  final bool isVoiceBack;

  /// The instrumental is there, to the last note.
  bool get isDone => isVoiceGone && progress == null;

  /// How much of this song's instrumental is done, from 0 to 1, while it is
  /// being made.
  final double? progress;

  /// How long before the voice goes, once known.
  final Duration? wait;

  /// Why it will not, for the user.
  final String? failure;

  /// What is being done for the lyrics, if anything.
  final LyricsStage? lyrics;

  /// How far the songs made ready ahead of time have got, if there are any.
  final QueuePreparation? preparation;
}

/// How many songs of the queue are ready and how many could not be, out of
/// [total]; [share] of the whole work is done, from 0 to 1. Unless it
/// [isWhole], there is no room for the rest of the queue for now.
typedef QueuePreparation = ({
  int ready,
  int failed,
  int total,
  double share,
  bool isWhole,
});

/// How far the writing of a song's lyrics has got.
sealed class LyricsStage {
  const LyricsStage();
}

/// The models it takes are still being downloaded.
class AwaitingModel extends LyricsStage {
  const AwaitingModel();
}

/// The voice has to be apart first: [share] of it is, from 0 to 1.
class SeparatingVoice extends LyricsStage {
  const SeparatingVoice(this.share);

  final double share;
}

/// [share] of the work on the voice is done, from 0 to 1.
class ListeningToVoice extends LyricsStage {
  const ListeningToVoice(this.share);

  final double share;
}

/// Both at once: the voice is listened to as it comes. [share] of the whole is
/// done, from 0 to 1.
class ListeningAlong extends LyricsStage {
  const ListeningAlong(this.share);

  final double share;
}

class LyricsFailed extends LyricsStage {
  const LyricsFailed(this.cause, this.reason);

  final WorkFailure cause;

  /// For the user.
  final String reason;
}
