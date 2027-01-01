/// PC : la voix d'un morceau séparée de la musique, par le processeur et la
/// carte graphique ensemble, et ses paroles écrites en même temps, à mesure
/// que la voix arrive.
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:musync/features/karaoke/engine/audio_decoder.dart';
import 'package:musync/features/karaoke/engine/card_probe.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/karaoke/engine/lyrics_desk.dart';
import 'package:musync/features/karaoke/engine/lyrics_writer.dart';
import 'package:musync/features/karaoke/engine/onnx_runtime.dart';
import 'package:musync/features/karaoke/engine/pcm_file.dart';
import 'package:musync/features/karaoke/engine/removal_lanes.dart';
import 'package:musync/features/karaoke/engine/removal_progress.dart';
import 'package:musync/features/karaoke/engine/separated_voice.dart';
import 'package:musync/features/karaoke/engine/separation_plan.dart';
import 'package:musync/features/karaoke/engine/singing.dart';
import 'package:musync/features/karaoke/engine/voice_finders.dart';
import 'package:musync/features/karaoke/engine/voice_remover.dart';
import 'package:musync/features/karaoke/engine/worker_failures.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';

/// Does a [RemoveVoiceJob].
///
/// What the ear is about to reach comes first, as [RemovalProgress] says.
class VoiceRemoval {
  VoiceRemoval(this._job, this._say) : _wanted = _job.lyrics;

  final RemoveVoiceJob _job;
  final void Function(WorkerEvent event) _say;

  /// A voice this much quieter than the song is only what is left of the
  /// music: ten times less in most songs, while somebody sings from three
  /// times this on.
  static const double _quietShare = 0.02;

  /// How long a passage takes next to a segment, about: to have the voice kept
  /// far enough away before the first one.
  static const double _lightPassage = 1.2;
  static const double _precisePassage = 3;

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

  /// It also writes the lyrics.
  late final RemovalLane _processor;

  /// Those that take the voice away.
  final List<RemovalLane> _lanes = [];
  late final _card = openOnCard(_job);

  /// Whether this computer's card is still to show what it is worth.
  late bool _isTrialDue = _job.card != null && _job.card!.trusted == null;

  /// What it is to be tried on: where the voice is the loudest.
  ({Float32List sound, double level})? _loudest;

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
    final model = await openOnProcessor(_job);
    await decoded;
    _open(await model.use((it) => it.segment));
    _processor = RemovalLane(finderIn(model));
    await Future.any([
      _work(_processor),
      // The work is done when the processor has nothing left to do, whether
      // the card was ready in time or not.
      _haveCardHelp().then((_) => Completer<void>().future),
    ]);
    // Last: nobody is to wait for the rest because of it. It takes memory.
    await _closing;
    await _tryCard();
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
    _progress = RemovalProgress(opened, pace: _job.pace);
    _say(opened);
  }

  /// Has the card known to do well take its share, from the moment it is
  /// ready. If it fails, the processor goes on alone.
  Future<void> _haveCardHelp() async {
    final use = _job.card;
    if (use == null || use.trusted == null) return;
    while (!_isTurnOfCard) {
      await _news.future;
    }
    if (_plan.isFinished) return;
    RemovalLane? lane;
    try {
      final card = await _card;
      if (await findCardOf(card, use.module) != use.trusted) {
        // It was changed for another one.
        _isTrialDue = true;
        return;
      }
      lane = RemovalLane(finderIn(card));
      final watch = Stopwatch()..start();
      await lane.findVoice(Float32List(2 * _plan.segment));
      // It also got ready: the next ones will not take longer.
      lane.pace = watch.elapsed;
      await _work(lane);
    } on OnnxException catch (error) {
      _lanes.remove(lane);
      _say(CardStopped(error.message));
      _tell();
    }
  }

  /// Whether the card may get ready. It slows the processor down, which is not
  /// to happen while somebody waits for it to take the voice away and to write
  /// the first words, unless it would be too slow on its own.
  bool get _isTurnOfCard {
    if (_listening == null || !_progress.keepsUp) return true;
    final hasWords = _desk?.hasBegun ?? false;
    if (_wanted != null && _singing.isSung && !hasWords) return false;
    return _progress.canWait(_earIn(Duration.zero), _paceOf(_processor));
  }

  Future<void> _tryCard() async {
    final sound = _loudest?.sound;
    if (sound == null || !_singing.isSung) return;
    await probeCard(
      _job.card,
      _say,
      find: (module) async => findCardOf(await _card, module),
      attempt: (card) async => tryTogether(
        card,
        sound,
        onProcessor: _processor.findVoice,
        onCard: finderIn(await _card),
      ),
    );
  }

  /// Has [lane] do one thing after the other until there is nothing left: take
  /// the voice away and, for the processor, write the lyrics.
  Future<void> _work(RemovalLane lane) async {
    _lanes.add(lane);
    while (true) {
      // Lets the latest orders in.
      await Future<void>.delayed(Duration.zero);
      _progress.writing = _writing;
      final writes = lane == _processor;
      if (writes) _seeToDesk();
      final isWriting = writes && _wanted != null;
      final next = _nextFor(lane);
      if (isWriting && _mayWrite(isFree: next == null)) {
        await _forLyrics((desk) {
          _begin(lane, desk.cost);
          return desk.advance(_secondsIn(_earIn(_timeFor(desk))));
        });
      } else if (next != null) {
        await _removeFrom(next, lane);
      } else if (isWriting && _plan.isFinished && _desk != null) {
        await _finishLyrics();
      } else if (_plan.isFinished && !isWriting) {
        return;
      } else {
        lane.pause();
        await _news.future;
      }
    }
  }

  /// [lane] starts something that will take about [estimate]: the others may
  /// have something better to do now.
  void _begin(RemovalLane lane, Duration estimate) {
    lane.begin(DateTime.now(), estimate);
    _tell();
  }

  /// Where the ear will be [later] on.
  Duration _earIn(Duration later) =>
      _listening?.at(DateTime.now().add(later)) ?? Duration.zero;

  /// How long [lane] will probably take for a segment.
  Duration _paceOf(RemovalLane lane) => lane.pace ?? _progress.pace;

  /// How long a passage takes the processor.
  Duration _passageOf(LyricsBrief brief) =>
      _desk?.pace ??
      _paceOf(_processor) * (brief.isPrecise ? _precisePassage : _lightPassage);

  WritingPace? get _writing => switch (_wanted) {
    null => null,
    final wanted => WritingPace(
      _passageOf(wanted),
      share: _processor.pace == null ? 1 : _lanes.shareOf(_processor),
    ),
  };

  /// The segment [lane] is to do next, if the others are not to do the rest
  /// sooner.
  int? _nextFor(RemovalLane lane) {
    final own = _paceOf(lane);
    final route = _progress.routeFrom(
      own,
      isPlaying: _listening?.playing ?? false,
    );
    return route.next(
      _plan,
      samplesIn(_earIn(Duration.zero)),
      spared: _lanes.doneBefore(lane, now: DateTime.now(), estimate: own),
    );
  }

  Future<void> _removeFrom(int index, RemovalLane lane) async {
    final watch = Stopwatch()..start();
    _plan.take(index);
    _begin(lane, _paceOf(lane));
    final sound = _remover.soundOf(index);
    final Float32List voice;
    try {
      voice = await lane.findVoice(sound);
    } on OnnxException {
      _plan.giveBack(index);
      rethrow;
    }
    _remover.remove(index, voice);
    if (_isTrialDue) _keepForTrial(sound, voice);
    final (from, to) = _voice.add(_plan, index);
    _singing.add(_sound, from, to);
    if (_plan.isFinished) _finishVoice();
    lane.pace = watch.elapsed;
    final done = SegmentDone(
      index,
      _lanes.pace,
      next: _lanes.longestWait,
      writing: _writing,
    );
    _progress.add(done);
    _say(done);
    _tell();
  }

  /// The song itself will be gone by then.
  void _keepForTrial(Float32List sound, Float32List voice) {
    final level = voice.fold(0.0, (sum, value) => sum + value * value);
    if (level > (_loudest?.level ?? 0)) _loudest = (sound: sound, level: level);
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
    if (!_progress.canWrite(_earIn(Duration.zero), Duration.zero)) return;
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
        took: _passageOf(brief),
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

  /// Whether to see to the lyrics now. Unless the processor [isFree], its share
  /// of the voice waits meanwhile.
  bool _mayWrite({required bool isFree}) {
    final desk = _desk;
    if (desk == null) return false;
    final ear = _earIn(Duration.zero);
    if (!isFree && !_progress.canWrite(ear, desk.cost)) return false;
    final time = _timeFor(desk);
    if (_listening != null && !_plan.isFinished) {
      // Once written, a passage has to be there before it is heard: it cannot
      // always wait for its end.
      _singing.hurry(
        _secondsIn(ear),
        _secondsIn(_earIn(time + _paceOf(_processor))),
      );
    }
    // What would come too late can wait, when there is not enough time for
    // everything.
    return isFree || !_progress.isRushed
        ? desk.hasWork
        : desk.hasWorkAfter(_secondsIn(_earIn(time)));
  }

  /// How long to allow for a passage. It had better be late at times than be
  /// cut short when there is not enough time for everything: a short one takes
  /// nearly as long as a whole one.
  Duration _timeFor(LyricsDesk desk) =>
      _progress.isRushed ? desk.pace : desk.cost;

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
}
