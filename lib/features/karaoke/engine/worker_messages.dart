/// PC : ce que Musync et son processus de calcul se disent, une ligne de JSON
/// par message.
library;

import 'dart:convert';

/// What the worker is started for. Its first line of input.
sealed class WorkerJob {
  const WorkerJob({required this.onnxRuntime, required this.model});

  factory WorkerJob.decode(String line) {
    final json = jsonDecode(line) as Map<String, dynamic>;
    return RemoveVoiceJob(
      onnxRuntime: json['onnxRuntime'] as String,
      model: json['model'] as String,
      libmpv: json['libmpv'] as String,
      song: json['song'] as String,
      folder: json['folder'] as String,
      name: json['name'] as String,
    );
  }

  /// The path of ONNX Runtime's library, then of the network to run.
  final String onnxRuntime;
  final String model;

  Map<String, Object?> _toJson();

  String encode() =>
      jsonEncode({'onnxRuntime': onnxRuntime, 'model': model, ..._toJson()});
}

/// Writes [song] without its voice, as `InstrumentalFiles(folder, name)`.
class RemoveVoiceJob extends WorkerJob {
  const RemoveVoiceJob({
    required super.onnxRuntime,
    required super.model,
    required this.libmpv,
    required this.song,
    required this.folder,
    required this.name,
  });

  final String libmpv;
  final String song;
  final String folder;
  final String name;

  @override
  Map<String, Object?> _toJson() => {
    'libmpv': libmpv,
    'song': song,
    'folder': folder,
    'name': name,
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
