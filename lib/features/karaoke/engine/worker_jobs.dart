/// PC : ce que Musync demande à son processus de calcul, une ligne de JSON
/// par demande.
library;

import 'dart:convert';

/// The graphics card as a job may use it.
class CardUse {
  const CardUse({required this.module, this.trusted, this.processorTook});

  static CardUse? _fromJson(Object? json) => switch (json) {
    {
      'module': final String module,
      'trusted': final String? trusted,
      'processorTook': final int? processorTook,
    } =>
      CardUse(
        module: module,
        trusted: trusted,
        processorTook: processorTook == null
            ? null
            : Duration(milliseconds: processorTook),
      ),
    _ => null,
  };

  /// The path of ONNX Runtime's library for graphics cards.
  final String module;

  /// The name of the card that is known to do well. The worker tries any
  /// other, and says what came of it.
  final String? trusted;

  /// How long the processor took on its own for what the card was tried with.
  final Duration? processorTook;

  Map<String, Object?> toJson() => {
    'module': module,
    'trusted': trusted,
    'processorTook': processorTook?.inMilliseconds,
  };
}

/// How the lyrics of a song are to be written.
class LyricsBrief {
  const LyricsBrief({
    required this.isPrecise,
    required this.encoder,
    required this.decoder,
    required this.vocabulary,
    this.known,
    this.language,
  });

  LyricsBrief._(Map<String, dynamic> json)
    : isPrecise = json['isPrecise'] as bool,
      encoder = json['encoder'] as String,
      decoder = json['decoder'] as String,
      vocabulary = json['vocabulary'] as String,
      known = (json['known'] as List?)?.cast(),
      language = json['language'] as String?;

  static LyricsBrief? _fromJson(Object? json) => switch (json) {
    final Map<String, dynamic> json => LyricsBrief._(json),
    _ => null,
  };

  /// Which Whisper the next three files are: the large one, or the small one.
  final bool isPrecise;
  final String encoder;
  final String decoder;
  final String vocabulary;

  /// Those that are only to be given their times, line after line.
  final List<String>? known;

  /// The code of the language, when it is not to be guessed.
  final String? language;

  Map<String, Object?> toJson() => {
    'isPrecise': isPrecise,
    'encoder': encoder,
    'decoder': decoder,
    'vocabulary': vocabulary,
    'known': known,
    'language': language,
  };
}

/// What the worker is started for. Its first line of input.
sealed class WorkerJob {
  const WorkerJob({required this.onnxRuntime, this.card});

  WorkerJob._fromJson(Map<String, dynamic> json)
    : onnxRuntime = json['onnxRuntime'] as String,
      card = CardUse._fromJson(json['card']);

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

  /// Null to leave everything to the processor.
  final CardUse? card;

  Map<String, Object?> _toJson();

  String encode() =>
      jsonEncode({'onnxRuntime': onnxRuntime, 'card': card, ..._toJson()});
}

/// Writes [song] without its voice, as `InstrumentalFiles(folder, name)`.
class RemoveVoiceJob extends WorkerJob {
  const RemoveVoiceJob({
    required super.onnxRuntime,
    super.card,
    required this.model,
    required this.libmpv,
    required this.song,
    required this.folder,
    required this.name,
    this.pace,
    this.lyrics,
  });

  RemoveVoiceJob._fromJson(super.json)
    : model = json['model'] as String,
      libmpv = json['libmpv'] as String,
      song = json['song'] as String,
      folder = json['folder'] as String,
      name = json['name'] as String,
      pace = switch (json['pace']) {
        final int pace => Duration(milliseconds: pace),
        _ => null,
      },
      lyrics = LyricsBrief._fromJson(json['lyrics']),
      super._fromJson();

  /// The path of the network.
  final String model;
  final String libmpv;
  final String song;
  final String folder;
  final String name;

  /// How long this computer usually takes for a segment, if known.
  final Duration? pace;

  /// To be written from the voice while it comes, unless they are not wanted.
  final LyricsBrief? lyrics;

  @override
  Map<String, Object?> _toJson() => {
    'job': 'voice',
    'model': model,
    'libmpv': libmpv,
    'song': song,
    'folder': folder,
    'name': name,
    'pace': pace?.inMilliseconds,
    'lyrics': lyrics,
  };
}

/// Writes the [lyrics] sung by a [voice] that is there already.
class WriteLyricsJob extends WorkerJob {
  const WriteLyricsJob({
    required super.onnxRuntime,
    super.card,
    required this.lyrics,
    required this.voice,
  });

  WriteLyricsJob._fromJson(super.json)
    : lyrics = LyricsBrief._(json['lyrics'] as Map<String, dynamic>),
      voice = json['voice'] as String,
      super._fromJson();

  final LyricsBrief lyrics;

  /// The voice alone, as `InstrumentalFiles` keeps it.
  final String voice;

  @override
  Map<String, Object?> _toJson() => {
    'job': 'lyrics',
    'lyrics': lyrics,
    'voice': voice,
  };
}

/// What the worker is told during its work: every line of input after the
/// first.
sealed class WorkerOrder {
  const WorkerOrder();

  factory WorkerOrder.decode(String line) {
    final json = jsonDecode(line) as Map<String, dynamic>;
    return json.containsKey('lyrics')
        ? LyricsOrder(LyricsBrief._fromJson(json['lyrics']))
        : ListeningPosition._fromJson(json);
  }

  Map<String, Object?> _toJson();

  String encode() => jsonEncode(_toJson());
}

/// Where the song is being listened to. Never told of a song nobody listens
/// to for now.
class ListeningPosition extends WorkerOrder {
  const ListeningPosition(this.position, this.when, {required this.playing});

  ListeningPosition._fromJson(Map<String, dynamic> json)
    : position = Duration(milliseconds: json['position'] as int),
      when = DateTime.fromMillisecondsSinceEpoch(json['when'] as int),
      playing = json['playing'] as bool;

  final Duration position;
  final DateTime when;
  final bool playing;

  /// Where it will be at [time].
  Duration at(DateTime time) =>
      playing ? position + time.difference(when) : position;

  @override
  Map<String, Object?> _toJson() => {
    'position': position.inMilliseconds,
    'when': when.millisecondsSinceEpoch,
    'playing': playing,
  };
}

/// The lyrics are to be written after all, while the voice comes; or not any
/// more, without a [brief].
class LyricsOrder extends WorkerOrder {
  const LyricsOrder(this.brief);

  final LyricsBrief? brief;

  @override
  Map<String, Object?> _toJson() => {'lyrics': brief};
}
