/// PC : les paroles d'un morceau, écrites passage après passage, même si sa
/// voix est encore en train d'être séparée.
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/apart.dart';
import 'package:musync/features/karaoke/engine/heavy_network.dart';
import 'package:musync/features/karaoke/engine/lyrics_writer.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/whisper_listener.dart';
import 'package:musync/features/karaoke/engine/whisper_model.dart';
import 'package:musync/features/karaoke/engine/whisper_vocabulary.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Opens Whisper in an isolate of its own, as [brief] says.
Future<Apart<LyricsWriter>> openWriter(
  String onnxRuntime,
  LyricsBrief brief, {
  CardUse? card,
}) => Apart.open(() {
  // First: next to nothing is lost when it cannot be read.
  final vocabulary = WhisperVocabulary.read(File(brief.vocabulary));
  final runtime = OnnxRuntime.open(onnxRuntime);
  final model = WhisperModel(
    runtime,
    brief.isPrecise ? .precise : .light,
    encoder: brief.encoder,
    decoder: brief.decoder,
    card: trustedCard(runtime, card),
  );
  return LyricsWriter(
    WhisperListener(model, vocabulary),
    known: brief.known,
    language: brief.language,
  );
});

/// The sound of [part] of a [voice], as Whisper wants it.
Float32List soundOf(PcmFile voice, SungPart part) => Float32List.fromList([
  for (final value in voice.read(part.from, part.to - part.from)) value / 32768,
]);

/// What a passage has added.
typedef _Outcome = ({WrittenLyrics? draft, bool isBehind});

/// Has the passages of one song listened to, the most useful ones first, and
/// says what comes of it.
class LyricsDesk {
  /// [soundOf] a passage among those [_singing] finds. [guess]: how long one
  /// of them will take, before any did.
  LyricsDesk(
    this._writer,
    this._singing, {
    required this._soundOf,
    required this._say,
    required this._took,
    required bool isKnown,
  }) : _hearing = isKnown ? 2 / 3 : 0.95;

  final Apart<LyricsWriter> _writer;
  final Singing _singing;
  final Float32List Function(SungPart part) _soundOf;
  final void Function(WorkerEvent event) _say;

  /// How much of the work is to go through the passages: the text only has to
  /// be found again afterwards when it is known.
  final double _hearing;

  /// How long a passage takes, as of late.
  Duration _took;
  bool _hasTaken = false;

  final Set<SungPart> _heard = {};
  bool _isBehind = false;
  double _done = 0;

  /// What a passage may take more than the ones before it.
  static const double _delay = 1.5;

  /// How long a passage takes, about, then how long to allow for [advance].
  Duration get pace => _took;
  Duration get cost => _took * _delay;

  /// Whether it has listened to a passage already.
  bool get hasBegun => _hasTaken;

  /// Whether there is anything to do for now.
  bool get hasWork => _isBehind || _left.isNotEmpty;

  /// Whether any of it is still sung at the [second] of the song or later.
  bool hasWorkAfter(double second) =>
      _isBehind || _left.any((part) => part.end > second);

  Iterable<SungPart> get _left =>
      _singing.parts.where((part) => !_heard.contains(part));

  /// Sees to one passage: what is the most useful to somebody who will be at
  /// the [second] of the song by the time it is done.
  Future<void> advance(double second) async {
    final _Outcome outcome;
    if (_isBehind) {
      outcome = await _writer.use(_catchingUp(_singing, second));
    } else {
      final left = _left.toList();
      final part = left.firstWhere(
        (part) => part.end > second,
        orElse: () => left.first,
      );
      final watch = Stopwatch()..start();
      outcome = await _writer.use(_hearingOf(_singing, part, _soundOf(part)));
      _took = _hasTaken ? _took * 0.7 + watch.elapsed * 0.3 : watch.elapsed;
      _hasTaken = true;
      _heard.add(part);
    }
    _isBehind = outcome.isBehind;
    if (outcome.draft case final draft?) _say(LyricsDrafted(draft));
    // Some were replaced by longer ones since.
    _heard.retainAll(_singing.parts);
    _sayDone(_hearing * _singing.shareCoveredBy(_heard));
  }

  /// Once everything was heard: says the lyrics, or throws as
  /// [LyricsWriter.finish] does.
  Future<void> finish() async {
    final told = ReceivePort()
      ..listen((share) {
        _sayDone(_hearing + (1 - _hearing) * (share as double));
      });
    try {
      _say(
        LyricsWritten(await _writer.use(_finishing(_singing, told.sendPort))),
      );
    } finally {
      told.close();
    }
  }

  void _sayDone(double share) {
    _done = math.max(_done, share);
    _say(LyricsProgress(_done));
  }

  /// Gives back the memory Whisper takes.
  Future<void> close() async {
    await _writer.use(_dispose);
    _writer.close();
  }

  // What is done over there takes nothing else along.

  static void _dispose(LyricsWriter writer) => writer.dispose();

  static _Outcome Function(LyricsWriter) _hearingOf(
    Singing singing,
    SungPart part,
    Float32List sound,
  ) => (writer) {
    writer.hear(singing, part, sound);
    return _outcomeOf(writer, singing);
  };

  static _Outcome Function(LyricsWriter) _catchingUp(
    Singing singing,
    double second,
  ) => (writer) {
    writer.catchUp(singing, from: second);
    return _outcomeOf(writer, singing);
  };

  static _Outcome _outcomeOf(LyricsWriter writer, Singing singing) =>
      (draft: writer.draftOf(singing), isBehind: writer.isBehind(singing));

  static WrittenLyrics Function(LyricsWriter) _finishing(
    Singing singing,
    SendPort told,
  ) =>
      (writer) => writer.finish(singing, onProgress: told.send);
}
