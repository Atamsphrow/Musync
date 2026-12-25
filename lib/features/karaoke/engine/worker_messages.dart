/// PC : ce que Musync et son processus de calcul se disent, une ligne de JSON
/// par message.
library;

import 'dart:convert';

import 'package:musync/features/karaoke/engine/sung_lyrics.dart';

/// What the worker is started for. Its first line of input.
sealed class WorkerJob {
  const WorkerJob({required this.onnxRuntime});

  factory WorkerJob.decode(String line) {
    final json = jsonDecode(line) as Map<String, dynamic>;
    return switch (json['job']) {
      'voice' => RemoveVoiceJob._fromJson(json),
      'lyrics' => WriteLyricsJob._fromJson(json),
      final job => throw FormatException('Unknown job: $job'),
    };
  }

  /// The path of ONNX Runtime's library.
  final String onnxRuntime;

  Map<String, Object?> _toJson();

  String encode() => jsonEncode({'onnxRuntime': onnxRuntime, ..._toJson()});
}

/// Writes [song] without its voice, as `InstrumentalFiles(folder, name)`.
class RemoveVoiceJob extends WorkerJob {
  const RemoveVoiceJob({
    required super.onnxRuntime,
    required this.model,
    required this.libmpv,
    required this.song,
    required this.folder,
    required this.name,
  });

  RemoveVoiceJob._fromJson(Map<String, dynamic> json)
    : model = json['model'] as String,
      libmpv = json['libmpv'] as String,
      song = json['song'] as String,
      folder = json['folder'] as String,
      name = json['name'] as String,
      super(onnxRuntime: json['onnxRuntime'] as String);

  /// The path of the network.
  final String model;
  final String libmpv;
  final String song;
  final String folder;
  final String name;

  @override
  Map<String, Object?> _toJson() => {
    'job': 'voice',
    'model': model,
    'libmpv': libmpv,
    'song': song,
    'folder': folder,
    'name': name,
  };
}

/// Writes the lyrics sung by [voice], or gives their times to the [known]
/// ones.
class WriteLyricsJob extends WorkerJob {
  const WriteLyricsJob({
    required super.onnxRuntime,
    required this.isPrecise,
    required this.encoder,
    required this.decoder,
    required this.vocabulary,
    required this.voice,
    this.known,
    this.language,
  });

  WriteLyricsJob._fromJson(Map<String, dynamic> json)
    : isPrecise = json['isPrecise'] as bool,
      encoder = json['encoder'] as String,
      decoder = json['decoder'] as String,
      vocabulary = json['vocabulary'] as String,
      voice = json['voice'] as String,
      known = (json['known'] as List?)?.cast(),
      language = json['language'] as String?,
      super(onnxRuntime: json['onnxRuntime'] as String);

  /// Which Whisper the next three files are: the large one, or the small one.
  final bool isPrecise;
  final String encoder;
  final String decoder;
  final String vocabulary;

  /// The voice alone, as `InstrumentalFiles` keeps it.
  final String voice;

  /// Line after line.
  final List<String>? known;

  /// The code of the language, when it is not to be guessed.
  final String? language;

  @override
  Map<String, Object?> _toJson() => {
    'job': 'lyrics',
    'isPrecise': isPrecise,
    'encoder': encoder,
    'decoder': decoder,
    'vocabulary': vocabulary,
    'voice': voice,
    'known': known,
    'language': language,
  };
}

/// Where the song is being listened to: every line of input after the first.
class ListeningPosition {
  const ListeningPosition(this.position, this.when, {required this.playing});

  factory ListeningPosition.decode(String line) {
    final json = jsonDecode(line) as Map<String, dynamic>;
    return ListeningPosition(
      Duration(milliseconds: json['position'] as int),
      DateTime.fromMillisecondsSinceEpoch(json['when'] as int),
      playing: json['playing'] as bool,
    );
  }

  final Duration position;
  final DateTime when;
  final bool playing;

  /// Where it will be at [time].
  Duration at(DateTime time) =>
      playing ? position + time.difference(when) : position;

  String encode() => jsonEncode({
    'position': position.inMilliseconds,
    'when': when.millisecondsSinceEpoch,
    'playing': playing,
  });
}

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
      {'done': final int index, 'milliseconds': final int milliseconds} =>
        SegmentDone(index, Duration(milliseconds: milliseconds)),
      {'listened': final num share} => LyricsProgress(share.toDouble()),
      {'lyrics': final Map<String, dynamic> lyrics} => LyricsWritten(
        WrittenLyrics.fromJson(lyrics),
      ),
      {'finished': true} => const WorkFinished(),
      {'failed': final String cause, 'message': final String message} =>
        WorkFailed(
          WorkFailure.values.asNameMap()[cause] ?? WorkFailure.other,
          message,
        ),
      _ => null,
    };
  }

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
  const SegmentDone(this.index, this.took);

  final int index;
  final Duration took;

  @override
  Map<String, Object?> _toJson() => {
    'done': index,
    'milliseconds': took.inMilliseconds,
  };
}

/// How much of the work on the lyrics is done, from 0 to 1.
class LyricsProgress extends WorkerEvent {
  const LyricsProgress(this.share);

  final double share;

  @override
  Map<String, Object?> _toJson() => {'listened': share};
}

class LyricsWritten extends WorkerEvent {
  const LyricsWritten(this.lyrics);

  final WrittenLyrics lyrics;

  @override
  Map<String, Object?> _toJson() => {'lyrics': lyrics.toJson()};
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
