/// PC : « Karaoké » — l'instrumental à la place du morceau — et les
/// paroles écrites à partir de la voix.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/karaoke/data/generated_lyrics.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_names.dart';
import 'package:musync/features/karaoke/engine/card_trial.dart';
import 'package:musync/features/karaoke/engine/removal_progress.dart';
import 'package:musync/features/karaoke/engine/sung_lyrics.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/graphics_card.dart';
import 'package:musync/features/karaoke/providers/karaoke_failures.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_state.dart';
import 'package:musync/features/karaoke/providers/karaoke_work.dart';
import 'package:musync/features/karaoke/providers/lyrics_draft.dart';
import 'package:musync/features/karaoke/providers/queue_plan.dart';
import 'package:musync/features/karaoke/providers/song_keys.dart';
import 'package:musync/features/karaoke/providers/voice_pace.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:musync/features/player/providers/lyrics_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:synchronized/synchronized.dart';

export 'package:musync/features/karaoke/providers/karaoke_state.dart';

final karaokeProvider = NotifierProvider<KaraokeNotifier, KaraokeState>(
  KaraokeNotifier.new,
);

/// The song being played, if its file has lyrics that follow the music.
final _providedProvider = Provider<Song?>((ref) {
  final lyrics = ref.watch(currentLyricsProvider).valueOrNull;
  return switch (lyrics?.synced) {
    null || GeneratedLyrics() => null,
    final own => own.isEmpty ? null : lyrics?.song,
  };
});

/// How many models are there, and which can be counted on: those that are
/// there or on their way.
typedef _Supply = ({int ready, bool hasVoice, bool hasLyrics});

class KaraokeNotifier extends Notifier<KaraokeState> {
  late AudioPlayerService _player;

  /// Held while the work is changed.
  final Lock _lock = Lock();
  KaraokeWorkshop? _workshop;
  KaraokeWork? _work;
  bool _isDisposed = false;

  /// The song whose instrumental is played, if it is: from the moment the voice
  /// is gone from some of it, and to the end. Where it still is there, both are
  /// the same.
  Song? _takenOver;

  /// Running until the voice goes, or comes back.
  Timer? _turning;

  /// After this much more, it has for sure.
  static const Duration _turn = Duration(milliseconds: 150);

  /// What is left to do, the most urgent first.
  List<KaraokeNeed> _needs = const [];

  /// What nobody asks for any more, but may ask for again: the work on it goes
  /// on for as long as its song is played.
  List<KaraokeNeed> _kept = const [];

  /// Whether the lyrics are written while the voice is set apart: until this
  /// turns out to be too much for this computer.
  bool _isTogether = true;

  /// What went wrong: not tried again until asked for again.
  final Map<(Song, KaraokeTask), LyricsFailed> _failures = {};

  /// The songs the user wants the lyrics of, in the language they chose, if
  /// they did.
  final Map<Song, String?> _asked = {};

  /// Those they do not want the lyrics of.
  final Set<Song> _declined = {};

  /// The queue as it was when the user asked for it to be made ready, with
  /// « Karaoké » on or not.
  List<Song> _requested = const [];

  /// Whether the songs to come are made ready one after the other, for as long
  /// as « Karaoké » is on: until the user has had enough of it.
  bool _isGoingOn = true;

  /// What is made ready ahead of time, if anything.
  QueuePlan? _plan;

  /// Running while the player makes up its mind about the songs to come.
  Timer? _settling;

  /// What taking the voice away takes of the work on a song, about.
  static const double _voiceShare = 0.7;

  @override
  KaraokeState build() {
    _player = ref.watch(audioPlayerServiceProvider);
    JustAudioMediaKit.soundOf = _soundOf;
    JustAudioMediaKit.pitchOf = _pitchOf;
    // Once everything has changed: a provider read from inside a change may
    // be the one being refreshed, which Riverpod does not allow.
    ref
      ..listen(currentSongProvider, (before, song) {
        if (before?.filePath == song?.filePath) return;
        scheduleMicrotask(_onSongChanged);
      })
      ..listen(_providedProvider, (_, song) {
        scheduleMicrotask(() => _onProvided(song));
      })
      ..listen(karaokeModelsProvider.select(_supplyOf), (before, supply) {
        scheduleMicrotask(() => _onSupplied(before, supply));
      })
      ..listen(songKeysProvider, (_, _) {
        scheduleMicrotask(JustAudioMediaKit.soundChanged);
      });
    final subscriptions = [
      _player.playerStateStream.listen((_) => _onMoved()),
      _player.positionDiscontinuityStream.listen((_) => _onMoved()),
      _player.songsToComeStream.listen((_) => _onQueueChanged()),
    ];
    ref.onDispose(() {
      _isDisposed = true;
      _settling?.cancel();
      _turning?.cancel();
      JustAudioMediaKit.soundOf = null;
      JustAudioMediaKit.pitchOf = null;
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
      unawaited(_work?.stop());
      _work = null;
    });
    return const KaraokeState();
  }

  static _Supply _supplyOf(AsyncValue<Map<KaraokeModel, ModelStatus>> models) {
    final statuses = models.valueOrNull ?? const {};
    bool isComing(KaraokeModel model) =>
        statuses[model] is ModelReady || statuses[model] is ModelDownloading;
    return (
      ready: statuses.values.whereType<ModelReady>().length,
      hasVoice: isComing(.voice),
      hasLyrics: isComing(.lightLyrics) || isComing(.preciseLyrics),
    );
  }

  /// Takes the voice away, or gives it back at once. The model has to be
  /// there, or on its way.
  void toggle() {
    _failures.clear();
    _declined.clear();
    final work = _work;
    _kept = [
      if (state.isOn && work?.song == _player.currentSong) ...?work?.needs,
    ];
    state = KaraokeState(isOn: !state.isOn);
    _isGoingOn = true;
    _plan = _planNow();
    _refresh();
    unawaited(_schedule());
  }

  /// Tries again what went wrong for the song being played.
  void retry() {
    final song = _player.currentSong;
    _failures.removeWhere((need, _) => need.$1 == song);
    _refresh();
    unawaited(_schedule());
  }

  /// Has the lyrics of [song] written, even if it has some already. One of
  /// the models that write them has to be there, or on its way.
  void writeLyrics(Song song, {String? language}) {
    _failures.removeWhere((need, _) => need.$1 == song);
    _declined.remove(song);
    _asked[song] = language;
    _refresh();
    unawaited(_schedule());
  }

  /// Stops writing the lyrics of [song], or leaves it at what went wrong.
  void cancelLyrics(Song song) {
    _failures.remove((song, KaraokeTask.lyrics));
    _asked.remove(song);
    _declined.add(song);
    _kept = const [];
    unawaited(_schedule());
  }

  /// Deletes the lyrics Musync wrote for [song], for good.
  Future<void> removeLyrics(Song song) async {
    cancelLyrics(song);
    final workshop = await ref.read(karaokeWorkshopProvider.future);
    await workshop.dropLyrics(song);
    if (!_isDisposed) ref.invalidate(currentLyricsProvider);
  }

  /// Has the queue made ready for the karaoke ahead of time, one song after
  /// the other: from the one being played to the last, then those before it.
  /// The model has to be there, or on its way.
  void prepareQueue() {
    _failures.clear();
    final queue = _player.queue;
    final current = math.max(0, _player.currentIndex);
    _requested = [...queue.skip(current), ...queue.take(current)];
    _isGoingOn = true;
    _plan = _planNow();
    _refresh();
    unawaited(_schedule());
  }

  /// Leaves the queue at what is ready. With « Karaoké » on, the next song
  /// still is made ready.
  void stopPreparing() {
    _requested = const [];
    _isGoingOn = false;
    _plan = null;
    _refresh();
    unawaited(_schedule());
  }

  /// Deletes the instrumentals made so far, but those being listened to or
  /// about to be. The room is not taken again at once.
  Future<void> clearInstrumentals() async {
    stopPreparing();
    final workshop = await ref.read(karaokeWorkshopProvider.future);
    await _lock.synchronized(() async {
      workshop.instrumentals.clear(
        kept: [
          ?_work?.song,
          if (state.isOn) ...[?_player.currentSong, ?_player.nextSong],
        ],
      );
    });
    _refresh();
  }

  /// What the player hears [path] through.
  String? _soundOf(String path) {
    final cache = _workshop?.instrumentals;
    if (!state.isOn || cache == null) return null;
    final current = _player.currentSong;
    if (current != null && _isAt(current, path)) {
      return _takenOver == current || cache.has(current)
          ? cache.filesOf(current).instrumental.path
          : null;
    }
    for (final song in _player.queue) {
      if (!_isAt(song, path)) continue;
      return cache.has(song) || _isReadyToStart(song)
          ? cache.filesOf(song).instrumental.path
          : null;
    }
    return null;
  }

  /// Whether [song] can start without the voice, although that is still being
  /// taken away from the rest: as seen one second later, not to change our mind
  /// once it is being played.
  bool _isReadyToStart(Song song) =>
      _removalOf(song)?.takesOverAt(const Duration(seconds: 1)) ?? false;

  /// How many times higher than recorded it plays [path].
  double _pitchOf(String path) =>
      state.isOn ? ref.read(songKeysProvider.notifier).pitchOf(path) : 1;

  static bool _isAt(Song song, String path) =>
      plainPath(song.filePath) == plainPath(path);

  void _onSongChanged() {
    if (_isDisposed) return;
    _refresh();
    _scheduleIfUseful();
  }

  /// Other songs come next: they are the ones to make ready. Not at once: the
  /// player may go through others while its queue is being changed.
  void _onQueueChanged() {
    _settling?.cancel();
    _settling = Timer(const Duration(milliseconds: 300), _scheduleIfUseful);
  }

  /// Lyrics were found for [song] meanwhile, online for instance: nobody
  /// would see those Musync wrote. With no song, there may be some to write.
  void _onProvided(Song? song) {
    if (_isDisposed) return;
    if (song != null) {
      _failures.remove((song, KaraokeTask.lyrics));
      _asked.remove(song);
    }
    _refresh();
    _scheduleIfUseful();
  }

  /// A model has come, or will not after all.
  void _onSupplied(_Supply? before, _Supply supply) {
    if (_isDisposed) return;
    if (supply.ready > (before?.ready ?? 0)) _failures.clear();
    if (!supply.hasVoice || !supply.hasLyrics) _asked.clear();
    if (!supply.hasVoice) {
      _requested = const [];
      _plan = null;
    }
    if (!supply.hasVoice && state.isOn) state = const KaraokeState();
    _refresh();
    _scheduleIfUseful();
  }

  void _scheduleIfUseful() {
    final isPreparing = !(_plan?.isOver ?? true);
    if (state.isOn || _work != null || _asked.isNotEmpty || isPreparing) {
      unawaited(_schedule());
    }
  }

  void _onMoved() {
    final work = _work;
    if (work == null || work.song != _player.currentSong) return;
    work.follow(
      ListeningPosition(
        _player.position,
        DateTime.now(),
        playing: _player.isPlaying,
      ),
    );
    _refresh();
  }

  /// Says where things are, and has the player hear the right file.
  void _refresh() {
    if (_isDisposed) return;
    final song = _player.currentSong;
    final cache = _workshop?.instrumentals;
    final isDone = song != null && cache != null && cache.has(song);
    final progress = isDone ? null : _removalOf(song);
    final position = _player.position;
    final isPlayed =
        state.isOn &&
        (isDone ||
            progress != null &&
                (_takenOver == song || progress.takesOverAt(position)));
    if (isDone && isPlayed && _takenOver != song) cache.touch(song);
    _takenOver = isPlayed ? song : null;
    JustAudioMediaKit.soundChanged();
    final isGone = isPlayed && (progress?.isGoneAt(position) ?? true);
    _awaitTurn(isPlayed ? progress?.untilTurn(position) : null);
    state = KaraokeState(
      isOn: state.isOn,
      isVoiceGone: isGone,
      isVoiceBack:
          isPlayed && !isGone && (progress?.hasGoneBefore(position) ?? false),
      progress: progress?.done,
      wait: isGone || !state.isOn
          ? null
          : progress?.waitFrom(
              position,
              playing: _player.isPlaying,
              hasTakenOver: isPlayed,
            ),
      failure: _failures[(song, KaraokeTask.voice)]?.reason,
      lyrics: song == null ? null : _stageOf(song),
      preparation: _preparation,
    );
  }

  /// Says so when the voice goes or comes back, in [delay].
  void _awaitTurn(Duration? delay) {
    _turning?.cancel();
    if (delay == null || !_player.isPlaying) return;
    _turning = Timer(delay + _turn, _refresh);
  }

  QueuePreparation? get _preparation {
    final plan = _plan;
    if (plan == null) return null;
    final work = _work;
    final underWay = work != null && plan.left.contains(work.song)
        ? _shareOf(work)
        : 0;
    final QueuePlan(:ready, :failed, :total, :isWhole) = plan;
    return (
      ready: ready,
      failed: failed,
      total: total,
      share: total == 0 ? 1 : (ready + failed + underWay) / total,
      isWhole: isWhole,
    );
  }

  /// How much of what there is to do for its song [work] has done.
  double _shareOf(KaraokeWork work) => switch (work) {
    VoiceWork(:final progress) =>
      (_isToWrite(work.song) ? _voiceShare : 1) * (progress?.done ?? 0) +
          (1 - _voiceShare) * (work.lyrics?.done ?? 0),
    LyricsWork(:final lyrics) =>
      _voiceShare + (1 - _voiceShare) * (lyrics?.done ?? 1),
  };

  RemovalProgress? _removalOf(Song? song) => switch (_work) {
    final VoiceWork work when work.song == song => work.progress,
    _ => null,
  };

  /// Whether the lyrics of [song] are still to come.
  bool _isToWrite(Song song) =>
      _needs.any((need) => need.song == song && need.task == .lyrics);

  LyricsStage? _stageOf(Song song) {
    final isAsked = _asked.containsKey(song);
    final failure =
        _failures[(song, KaraokeTask.lyrics)] ??
        (isAsked ? _failures[(song, KaraokeTask.voice)] : null);
    if (failure != null) return failure;
    final work = _work;
    if (work != null && work.song == song) {
      if (work.lyrics case final lyrics?) {
        return work is VoiceWork
            ? ListeningAlong(_shareOf(work))
            : ListeningToVoice(lyrics.done);
      }
    }
    if (!isAsked && !_isToWrite(song)) return null;
    final workshop = _workshop;
    final isApart = workshop?.instrumentals.has(song) ?? false;
    final isShort =
        workshop != null &&
        (workshop.lyricsModel == null || !workshop.canRemoveVoice && !isApart);
    if (isShort) return const AwaitingModel();
    if (isApart) return const ListeningToVoice(0);
    return _isTogether
        ? const ListeningAlong(0)
        : SeparatingVoice(_removalOf(song)?.done ?? 0);
  }

  /// Completes once the changes under way are made.
  @visibleForTesting
  Future<void> get settled => _lock.synchronized(() {});

  /// Has the worker on what is the most urgent.
  Future<void> _schedule() => _lock.synchronized(() async {
    if (_isDisposed) return;
    final workshop = await ref.read(karaokeWorkshopProvider.future);
    if (_isDisposed) return;
    _workshop = workshop;
    final needs = await _needsNow(workshop);
    if (_isDisposed) return;
    _needs = needs;
    final work = _work;
    if (work != null) {
      if (_isBest(work, needs)) {
        await _adapt(work, workshop);
        return _refresh();
      }
      await _leave(work);
    }
    _refresh();
    if (needs.isNotEmpty) await _start(needs.first, workshop);
  });

  /// Whether [work] is to go on. When somebody waits for it, it is only left
  /// for the song being played; otherwise, for any song somebody waits for.
  bool _isBest(KaraokeWork work, List<KaraokeNeed> needs) {
    final current = _player.currentSong;
    final first = needs.firstOrNull;
    // The rest is done, and the others can wait for the card to be tried.
    if (work.trying != null) return first == null || first.song != current;
    if (first == null || !needs.any(work.covers)) return false;
    if (work.covers(first)) return true;
    return _isAwaited(work.song)
        ? first.song != current
        : !_isAwaited(first.song);
  }

  /// Whether [song] is not only one of those made ready ahead of time.
  bool _isAwaited(Song song) =>
      song == _player.currentSong ||
      state.isOn && song == _player.nextSong ||
      _asked.containsKey(song);

  /// Has [work] write the lyrics that are needed now along with the voice, or
  /// none any more.
  Future<void> _adapt(KaraokeWork work, KaraokeWorkshop workshop) async {
    // The voice and the lyrics are done by then.
    if (work is! VoiceWork || work.trying != null) return;
    final need = _lyricsAlong(work.song);
    if (need == work.lyrics?.need) return;
    _showDraft(null);
    work.write(need == null ? null : await workshop.lyricsFor(need));
  }

  /// The lyrics to write while the voice of [song] is set apart.
  KaraokeNeed? _lyricsAlong(Song song) => _isTogether
      ? _needs
            .where((need) => need.song == song && need.task == .lyrics)
            .firstOrNull
      : null;

  /// Has nobody on [work] any more. Half of an instrumental is of no use; the
  /// player goes back to the song before it is deleted.
  Future<void> _leave(KaraokeWork work) async {
    if (work == _work) {
      _showDraft(null);
      _work = null;
      _refresh();
    }
    await work.stop();
    final cache = _workshop?.instrumentals;
    if (cache != null && !cache.has(work.song)) cache.remove(work.song);
  }

  /// What is to be done: for the song being played, for the next one, so that
  /// nobody has to wait for it, for those the user asked for, then for the rest
  /// of what is to be made ready.
  Future<List<KaraokeNeed>> _needsNow(KaraokeWorkshop workshop) async {
    final current = _player.currentSong;
    final heard = state.isOn ? {?current, ?_player.nextSong} : const <Song>{};
    final needs = {
      for (final song in {...heard, ..._asked.keys})
        ...await _needsOf(song, workshop, isHeard: heard.contains(song)),
      if (_work case final work? when work.song == current)
        ..._kept.where(work.covers),
      ...await _plannedNeeds(workshop),
    };
    return [...needs];
  }

  /// What is to be made ready ahead of time as things are.
  QueuePlan? _planNow() {
    final toCome = state.isOn && _isGoingOn
        ? _player.songsToCome
        : const <Song>[];
    final songs = [
      if (toCome.isNotEmpty) ...[?_player.currentSong, ...toCome],
      ..._requested,
    ];
    return songs.isEmpty ? null : QueuePlan.of(songs);
  }

  /// What the songs of the plan need, the next one first; and where they are.
  Future<List<KaraokeNeed>> _plannedNeeds(KaraokeWorkshop workshop) async {
    final plan = _planNow();
    if (plan == null || !workshop.canRemoveVoice) {
      _plan = plan;
      return const [];
    }
    final needs = <KaraokeNeed>[];
    final left = <Song>[];
    var failed = 0;
    for (final song in plan.songs) {
      final its = await _needsOf(song, workshop, isHeard: true);
      needs.addAll(its);
      if (its.isNotEmpty) {
        left.add(song);
      } else if (!workshop.instrumentals.has(song)) {
        failed++;
      }
    }
    _plan = plan.at(left: left, failed: failed);
    return needs;
  }

  Future<List<KaraokeNeed>> _needsOf(
    Song song,
    KaraokeWorkshop workshop, {
    required bool isHeard,
  }) async {
    final isAsked = _asked.containsKey(song);
    final needsLyrics =
        workshop.lyricsModel != null &&
        !_failures.containsKey((song, KaraokeTask.lyrics)) &&
        (isAsked ||
            isHeard &&
                !_declined.contains(song) &&
                await workshop.lacksLyrics(song));
    final isApart = workshop.instrumentals.has(song);
    if (!isApart &&
        (!workshop.canRemoveVoice ||
            _failures.containsKey((song, KaraokeTask.voice)))) {
      return [];
    }
    return [
      if (!isApart && (isHeard || needsLyrics))
        (song: song, task: .voice, language: null),
      if (needsLyrics) (song: song, task: .lyrics, language: _asked[song]),
    ];
  }

  Future<void> _start(KaraokeNeed need, KaraokeWorkshop workshop) async {
    final KaraokeWork work;
    try {
      work = await workshop.start(
        need,
        lyrics: _lyricsAlong(need.song),
        kept: {?_player.currentSong, ...?_plan?.songs},
        onTick: _onMoved,
      );
    } on ProcessException catch (error) {
      _fail(need, WorkFailed(.other, '$error'));
      return _refresh();
    }
    if (_isDisposed) return work.stop();
    _work = work;
    work.events.listen((event) => _onEvent(work, event));
    _refresh();
    _onMoved();
  }

  void _onEvent(KaraokeWork work, WorkerEvent event) {
    if (work != _work) return;
    switch ((work, event)) {
      case (final VoiceWork work, final InstrumentalOpened opened):
        work.open(opened);
      case (final VoiceWork work, final SegmentDone done):
        work.progress?.add(done);
        _keepPace(work);
      case (_, LyricsProgress(:final share)):
        work.lyrics?.done = share;
      case (_, LyricsDrafted(:final lyrics)):
        if (work.lyrics?.accepts(lyrics) ?? false) _showDraft(lyrics);
      case (_, LyricsWritten(:final lyrics)):
        unawaited(_keepLyrics(work, lyrics));
      case (_, LyricsMissed(:final cause, :final message)):
        _onMissed(work, WorkFailed(cause, message));
      case (_, TryingCard(:final card)):
        work.trying = card;
      case (_, CardTried(:final trial)):
        work.trying = null;
        unawaited(_card.record(work.model, trial));
      case (_, CardStopped(:final message)):
        unawaited(_card.setAside(message));
      case (_, WorkFinished()):
        unawaited(_end(work));
      case (_, final WorkFailed failure):
        unawaited(_endFailed(work, failure));
      case _:
        break;
    }
    _refresh();
  }

  GraphicsCardNotifier get _card => ref.read(graphicsCardProvider.notifier);

  /// Remembers how long the processor takes. With a card to help it, that is
  /// known from its trial.
  void _keepPace(VoiceWork work) {
    final pace = work.progress?.pace;
    if (pace == null || work.card?.trusted != null) return;
    unawaited(ref.read(voicePaceProvider.notifier).keep(pace));
  }

  /// What there is so far of the lyrics being written.
  void _showDraft(WrittenLyrics? lyrics) {
    final song = _work?.song;
    ref.read(lyricsDraftProvider.notifier).state = lyrics == null
        ? null
        // The text of a file is never shown before it is complete.
        : (song: song!, lyrics: GeneratedLyrics(lyrics, hadText: false));
  }

  /// Keeps the lyrics [work] has [written], for good.
  Future<void> _keepLyrics(KaraokeWork work, WrittenLyrics written) =>
      _lock.synchronized(() async {
        final lyrics = work.lyrics;
        final workshop = _workshop;
        if (_isDisposed || lyrics == null || workshop == null) return;
        if (!lyrics.accepts(written)) return;
        await workshop.lyrics.write(work.song, lyrics.lines, written);
        if (_isDisposed) return;
        work.lyrics = null;
        _needs = [..._needs.where((need) => need != lyrics.need)];
        // Unless they were asked for again meanwhile, in another language.
        if (_asked[work.song] == lyrics.need.language) _asked.remove(work.song);
        if (work == _work) _showDraft(null);
        ref.invalidate(currentLyricsProvider);
        _refresh();
      });

  /// The lyrics that were to come with the voice will not. Alone, they may
  /// well: there is more memory then.
  void _onMissed(KaraokeWork work, WorkFailed failure) {
    final lyrics = work.lyrics;
    if (lyrics == null) return;
    work.lyrics = null;
    _showDraft(null);
    switch (failure.cause) {
      case .silence || .language || .model:
        _fail(lyrics.need, failure, model: lyrics.model);
      case .memory || .stuck || .song || .disk || .other:
        _doApart(failure);
    }
  }

  /// From now on, the voice first, then the lyrics.
  void _doApart(WorkFailed failure) {
    _isTogether = false;
    DebugLog.instance.warning(
      'Karaoké',
      'Voix puis paroles, et non plus ensemble',
      error: failure.message,
    );
  }

  /// The worker could not finish [work]. Because of the graphics card, or of
  /// the lyrics written meanwhile, it is done again without.
  Future<void> _endFailed(KaraokeWork work, WorkFailed failure) async {
    final trying = work.trying;
    final mayDoOtherwise = _mayDoOtherwise(failure.cause);
    if (trying != null) {
      await _card.record(
        work.model,
        // A card that does not answer would not answer the others either.
        failure.cause == .stuck
            ? CardTrial.none(error: failure.message)
            : CardTrial.failed(trying, error: failure.message),
      );
    } else if (work.card?.trusted != null && mayDoOtherwise) {
      await _card.setAside(failure.message);
    } else if (work is VoiceWork && work.lyrics != null && mayDoOtherwise) {
      _doApart(failure);
    } else {
      _fail(work.need, failure, model: work.model);
    }
    await _end(work);
  }

  static bool _mayDoOtherwise(WorkFailure cause) => switch (cause) {
    .model || .memory || .stuck || .other => true,
    .song || .disk || .silence || .language => false,
  };

  /// The worker is done with [work], one way or the other: on to the next.
  Future<void> _end(KaraokeWork work) async {
    await _lock.synchronized(() => _leave(work));
    await _schedule();
  }

  void _fail(KaraokeNeed need, WorkFailed failure, {KaraokeModel? model}) {
    final (:song, :task, language: _) = need;
    DebugLog.instance.error(
      'Karaoké',
      '${task == .voice ? 'Voix non retirée' : 'Paroles non écrites'} : '
          '${song.filePath}',
      error: failure.message,
    );
    _failures[(song, task)] = LyricsFailed(
      failure.cause,
      explainFailure(
        failure.cause,
        task,
        memory: model == KaraokeModel.preciseLyrics ? '2,5' : '1,6',
      ),
    );
    if (failure.cause == .model && model != null) {
      unawaited(_checkModel(need, model));
    }
  }

  Future<void> _checkModel(KaraokeNeed need, KaraokeModel model) async {
    final models = ref.read(karaokeModelsProvider.notifier);
    if (await models.verify(model) || _isDisposed) return;
    _failures[(need.song, need.task)] = const LyricsFailed(
      .model,
      modelToDownloadAgain,
    );
    _refresh();
  }
}
