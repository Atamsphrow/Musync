/// PC : la voix d'un morceau séparée de la musique, et ses paroles écrites
/// en même temps, à mesure que la voix arrive.
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/apart.dart';
import 'package:musync/features/karaoke/engine/audio_decoder.dart';
import 'package:musync/features/karaoke/engine/card_probe.dart';
import 'package:musync/features/karaoke/engine/heavy_network.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/karaoke/engine/lyrics_desk.dart';
import 'package:musync/features/karaoke/engine/lyrics_writer.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/removal_progress.dart';
import 'package:musync/features/karaoke/engine/separated_voice.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/voice_model.dart';
import 'package:musync/features/karaoke/engine/voice_remover.dart';
import 'package:musync/features/karaoke/engine/worker_failures.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Does a [RemoveVoiceJob].
///
/// What the ear is about to reach comes first. The voice must not come back:
/// the lyrics are only seen to while it is far enough away.
class VoiceRemoval {
  VoiceRemoval(this._job, this._say) : _wanted = _job.lyrics;

  final RemoveVoiceJob _job;
  final void Function(WorkerEvent event) _say;

  /// How far ahead of the ear the player reads.
  static const Duration _readAhead = Duration(milliseconds: 1500);

  /// A voice this much quieter than the song is only what is left of the
  /// music: ten times less in most songs, while somebody sings from three
  /// times this on.
  static const double _quietShare = 0.02;

  /// How long a passage takes next to a segment, about: to have the voice kept
  /// far enough away before the first one.
  static const double _lightPassage = 1.7;
  static const double _precisePassage = 5;

  late final _files = InstrumentalFiles(_job.folder, _job.name);
  late final PcmFile _original;
  late final PcmFile _instrumental;
  late final VoiceRemover _remover;
  late final SeparatedVoice _voice;
  late final Singing _singing;
  late final RemovalProgress _progress;

  /// The voice alone, to be read.
  late PcmFile _sound;

  SeparationPlan get _plan => _remover.plan;

  /// Null while nobody listens to the song.
  ListeningPosition? _listening;

  /// The lyrics still to be written, if any.
  LyricsBrief? _wanted;

  /// Those the desk is open for, or opening.
  LyricsBrief? _openFor;
  LyricsDesk? _desk;
  Future<void>? _closing;

  /// Completed when something has changed.
  Completer<void> _news = Completer();

  Future<void> run(Stream<WorkerOrder> orders) async {
    orders.listen(_obey);
    // Together: one mostly waits for the disk, the other for the processor.
    final decoded = _decode()..ignore();
    final model = await Apart.open(_voiceModelOf(_job));
    await decoded;
    _open(await model.use((it) => it.segment));
    final isOnCard = await model.use((it) => it.isOnCard);
    await Future.wait([
      _work(model, writes: !isOnCard),
      // The processor is free for the lyrics.
      if (isOnCard) _work(null, writes: true),
    ], eagerError: true);
    if (isOnCard) return;
    // Last: nobody is to wait for the rest because of it. It takes memory.
    await _closing;
    await probeCard(
      _job.card,
      _say,
      find: (module) => model.use(_findingCard(module)),
      attempt: () => model.use((it) => it.tryCard()),
    );
  }

  void _obey(WorkerOrder order) {
    switch (order) {
      case ListeningPosition():
        _listening = order;
      case LyricsOrder(:final brief):
        _wanted = brief;
    }
    _tell();
  }

  void _tell() {
    final news = _news;
    _news = Completer();
    news.complete();
  }

  Future<void> _decode() {
    final (libmpv, song, wav) = (_job.libmpv, _job.song, _files.original);
    return Isolate.run(() => decodeAudio(libmpv: libmpv, song: song, wav: wav));
  }

  void _open(int segment) {
    _files.original.copySync(_files.instrumental.path);
    _original = PcmFile.open(_files.original);
    _instrumental = PcmFile.open(_files.instrumental, writable: true);
    _remover = VoiceRemover(
      segment: segment,
      source: _original,
      target: _instrumental,
    );
    _voice = SeparatedVoice(
      song: _original,
      rest: _instrumental,
      file: _files.voiceInProgress,
    );
    _sound = _voice.sound;
    _singing = Singing(_sound.length, least: _quietShare * _remover.level);
    final opened = InstrumentalOpened(length: _plan.length, segment: segment);
    _progress = RemovalProgress(opened);
    _say(opened);
  }

  /// Does one thing after the other until there is nothing left: takes the
  /// voice away, when given the [model] for it, and [writes] the lyrics.
  Future<void> _work(
    Apart<DemucsVoiceModel>? model, {
    required bool writes,
  }) async {
    while (true) {
      // Lets the latest orders in.
      await Future<void>.delayed(Duration.zero);
      if (writes) _seeToDesk();
      final isWriting = writes && _wanted != null;
      if (isWriting && _mayWrite(isAlone: model == null)) {
        await _forLyrics((desk) => desk.advance(_secondsIn(_earIn(desk.cost))));
      } else if (model != null && _next != null) {
        await _removeFrom(_next!, model);
      } else if (isWriting && _plan.isFinished && _desk != null) {
        await _finishLyrics();
      } else if (_plan.isFinished && !isWriting) {
        return;
      } else {
        await _news.future;
      }
    }
  }

  /// Where the ear will be [later] on.
  Duration _earIn(Duration later) =>
      _listening?.at(DateTime.now().add(later)) ?? Duration.zero;

  /// The segment to do next.
  int? get _next {
    final heard = _earIn(_progress.pace) + _readAhead;
    return _plan.nextFor(heard.inMilliseconds * _original.rate ~/ 1000);
  }

  Future<void> _removeFrom(int index, Apart<DemucsVoiceModel> model) async {
    final watch = Stopwatch()..start();
    _plan.take(index);
    _remover.remove(
      index,
      await model.use(_findingVoiceIn(_remover.soundOf(index))),
    );
    final (from, to) = _voice.add(_plan, index);
    _singing.add(_sound, from, to);
    if (_plan.isFinished) _finishVoice();
    final done = SegmentDone(index, watch.elapsed);
    _progress.add(done);
    _say(done);
    _tell();
  }

  /// The instrumental is complete: from now on, the voice is there under its
  /// own name to say so.
  void _finishVoice() {
    _sound.close();
    _files.voiceInProgress.renameSync(_files.voice.path);
    _sound = PcmFile.open(_files.voice);
    _original.close();
    _instrumental.close();
    _files.original.deleteSync();
  }

  /// Opens Whisper as soon as it is of use and nobody would wait because of
  /// it, or closes it once the lyrics are not wanted any more.
  void _seeToDesk() {
    final wanted = _wanted;
    if (_openFor != null && _openFor != wanted) {
      _closing = _desk?.close();
      _desk = _openFor = null;
    }
    if (wanted == null || _openFor != null) return;
    if (!_singing.isSung) {
      if (_plan.isFinished) _miss(wanted, const NoLyricsHeard(), .empty);
      return;
    }
    if (!_progress.canWait(_earIn(Duration.zero), Duration.zero)) return;
    _openFor = wanted;
    unawaited(_openDesk(wanted));
  }

  Future<void> _openDesk(LyricsBrief brief) async {
    try {
      final writer = await openWriter(_job.onnxRuntime, brief);
      final desk = LyricsDesk(
        writer,
        _singing,
        soundOf: (part) => soundOf(_sound, part),
        say: _say,
        took:
            _progress.pace *
            (brief.isPrecise ? _precisePassage : _lightPassage),
        isKnown: brief.known != null,
      );
      if (_openFor == brief) {
        _desk = desk;
      } else {
        await desk.close();
      }
    } on Object catch (error, stack) {
      _miss(brief, error, stack);
    }
    _tell();
  }

  /// Whether to see to the lyrics now. Unless that [isAlone], the voice waits
  /// meanwhile.
  bool _mayWrite({required bool isAlone}) {
    final desk = _desk;
    if (desk == null) return false;
    final ear = _earIn(Duration.zero);
    if (!isAlone && !_progress.canWait(ear, desk.cost)) return false;
    if (_listening != null && !_plan.isFinished) {
      // Once written, a passage has to be there before it is heard: it cannot
      // always wait for its end.
      _singing.hurry(
        _secondsIn(ear),
        _secondsIn(_earIn(desk.cost + _progress.pace)),
      );
    }
    return desk.hasWork;
  }

  static double _secondsIn(Duration duration) =>
      duration.inMicroseconds / Duration.microsecondsPerSecond;

  /// Says the lyrics, now that the whole song was heard.
  Future<void> _finishLyrics() => _forLyrics((desk) async {
    await desk.finish();
    if (_wanted == _openFor) _wanted = null;
  });

  Future<void> _forLyrics(Future<void> Function(LyricsDesk desk) action) async {
    final brief = _openFor!;
    try {
      await action(_desk!);
    } on Object catch (error, stack) {
      _miss(brief, error, stack);
    }
  }

  /// The lyrics [brief] asked for will not come: the voice is seen to as if
  /// nobody had.
  void _miss(LyricsBrief brief, Object error, StackTrace stack) {
    if (_wanted != brief) return;
    _say(LyricsMissed(causeOf(error), '$error\n$stack'));
    _wanted = null;
  }

  // What is done apart takes nothing else along.

  static DemucsVoiceModel Function() _voiceModelOf(RemoveVoiceJob job) => () {
    final runtime = OnnxRuntime.open(job.onnxRuntime);
    return DemucsVoiceModel(
      runtime,
      job.model,
      card: trustedCard(runtime, job.card),
    );
  };

  static Float32List Function(DemucsVoiceModel) _findingVoiceIn(
    Float32List sound,
  ) => (model) {
    final voice = Float32List(sound.length);
    model.findVoice(sound, voice);
    return voice;
  };

  static String? Function(DemucsVoiceModel) _findingCard(String module) =>
      (model) => model.findCard(module);
}
