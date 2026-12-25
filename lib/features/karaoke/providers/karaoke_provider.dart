/// PC : « Sans la voix » — l'instrumental à la place du morceau.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_media_kit/mediakit_player.dart';
import 'package:musync/core/services/debug_log.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/removal_progress.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/data/audio_player_service.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

/// The libraries the calculations are made with, by their full paths: beside
/// Musync's own program. The variables are for the trials on Linux.
final karaokeLibrariesProvider =
    Provider<({String onnxRuntime, String libmpv})>((ref) {
      final folder = p.dirname(Platform.resolvedExecutable);
      final environment = Platform.environment;
      return (
        onnxRuntime:
            environment['MUSYNC_ORT'] ?? p.join(folder, 'onnxruntime.dll'),
        libmpv: environment['MUSYNC_LIBMPV'] ?? p.join(folder, 'libmpv-2.dll'),
      );
    });

/// What becomes of the voice of the song being played.
@immutable
class KaraokeState {
  const KaraokeState({
    this.isOn = false,
    this.isVoiceGone = false,
    this.progress,
    this.wait,
    this.failure,
  });

  /// « Sans la voix » is asked for, for this song and the next ones.
  final bool isOn;

  /// The instrumental is what is heard.
  final bool isVoiceGone;

  /// How much of this song's instrumental is done, from 0 to 1, while it is
  /// being made.
  final double? progress;

  /// How long before the voice goes, once known.
  final Duration? wait;

  /// Why it will not, for the user.
  final String? failure;
}

/// The song whose instrumental is being made.
class _Work {
  _Work(this.song, this._process, {required void Function() onTick})
    : _clock = Timer.periodic(_every, (_) => onTick());

  /// How often the worker is told where the ear is, when nothing happens.
  static const Duration _every = Duration(seconds: 5);

  final Song song;
  final KaraokeProcess _process;
  final Timer _clock;

  /// Null until the song is decoded.
  RemovalProgress? progress;

  Stream<WorkerEvent> get events => _process.events;

  void follow(ListeningPosition position) => _process.follow(position);

  Future<void> stop() {
    _clock.cancel();
    return _process.stop();
  }
}

final karaokeProvider = NotifierProvider<KaraokeNotifier, KaraokeState>(
  KaraokeNotifier.new,
);

class KaraokeNotifier extends Notifier<KaraokeState> {
  late AudioPlayerService _player;
  final Lock _lock = Lock();
  InstrumentalCache? _cache;
  _Work? _work;
  bool _isClear = false;
  bool _isDisposed = false;

  /// What went wrong, by song path: not tried again until asked for again.
  final Map<String, String> _failures = {};

  @override
  KaraokeState build() {
    _player = ref.watch(audioPlayerServiceProvider);
    JustAudioMediaKit.soundOf = _soundOf;
    ref.listen(currentSongProvider, (before, song) {
      if (before?.filePath == song?.filePath) return;
      _isClear = false;
      // Once everything has changed: a provider read from inside a change may
      // be the one being refreshed, which Riverpod does not allow.
      scheduleMicrotask(_onSongChanged);
    });
    final subscriptions = [
      _player.playerStateStream.listen((_) => _onMoved()),
      _player.positionDiscontinuityStream.listen((_) => _onMoved()),
    ];
    ref.onDispose(() {
      _isDisposed = true;
      JustAudioMediaKit.soundOf = null;
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
      unawaited(_work?.stop());
      _work = null;
    });
    return const KaraokeState();
  }

  /// Takes the voice away, or gives it back at once. The model has to be
  /// there.
  void toggle() {
    _failures.clear();
    state = KaraokeState(isOn: !state.isOn);
    _refresh();
    unawaited(_schedule());
  }

  /// What the player hears [path] through.
  String? _soundOf(String path) {
    final cache = _cache;
    if (!state.isOn || cache == null) return null;
    final current = _player.currentSong;
    if (current != null && _isAt(current, path)) {
      return _isClear || cache.has(current)
          ? cache.filesOf(current).instrumental.path
          : null;
    }
    for (final song in _player.queue) {
      if (!_isAt(song, path)) continue;
      return cache.has(song) ? cache.filesOf(song).instrumental.path : null;
    }
    return null;
  }

  static bool _isAt(Song song, String path) =>
      InstrumentalCache.plainPath(song.filePath) ==
      InstrumentalCache.plainPath(path);

  void _onSongChanged() {
    if (_isDisposed) return;
    _refresh();
    if (state.isOn || _work != null) unawaited(_schedule());
  }

  void _onMoved() {
    final work = _work;
    if (work == null || work.song != _player.currentSong) return;
    _tellPosition(work);
    _refresh();
  }

  void _tellPosition(_Work work) => work.follow(
    ListeningPosition(
      _player.position,
      DateTime.now(),
      playing: _player.isPlaying,
    ),
  );

  /// Says where things are, and has the player hear the right file.
  void _refresh() {
    if (_isDisposed) return;
    final song = _player.currentSong;
    final cache = _cache;
    final isDone = song != null && cache != null && cache.has(song);
    final progress = _work?.song == song ? _work?.progress : null;
    final position = _player.position;
    final isClear =
        state.isOn &&
        (isDone ||
            (progress?.isClearFrom(position, already: _isClear) ?? false));
    if (isClear && !_isClear && isDone) cache.touch(song);
    _isClear = isClear;
    JustAudioMediaKit.soundChanged();
    state = KaraokeState(
      isOn: state.isOn,
      isVoiceGone: isClear,
      progress: isDone ? null : progress?.done,
      wait: isClear || !state.isOn
          ? null
          : progress?.waitFrom(position, playing: _player.isPlaying),
      failure: _failures[song?.filePath],
    );
  }

  /// Has the worker on the right song: the one being played, then the next
  /// one, so that nobody has to wait for it.
  Future<void> _schedule() => _lock.synchronized(() async {
    if (_isDisposed) return;
    final cache = await ref.read(instrumentalCacheProvider.future);
    if (_isDisposed) return;
    _cache = cache;
    final work = _work;
    final wanted = _wanted(cache);
    if (work != null) {
      if (work.song == wanted) return;
      _work = null;
      await work.stop();
      cache.remove(work.song);
    }
    _refresh();
    if (wanted != null) await _start(wanted, cache);
  });

  Song? _wanted(InstrumentalCache cache) {
    final current = _player.currentSong;
    // Given its voice back, a song is finished all the same: it may be taken
    // away again.
    if (!state.isOn) return _work?.song == current ? current : null;
    for (final song in [current, _player.nextSong]) {
      if (song == null || cache.has(song)) continue;
      if (!_failures.containsKey(song.filePath)) return song;
    }
    return null;
  }

  Future<void> _start(Song song, InstrumentalCache cache) async {
    final models = await ref.read(modelStoreProvider.future);
    const model = KaraokeModel.voice;
    final libraries = ref.read(karaokeLibrariesProvider);
    final files = cache.filesOf(song);
    cache.trim(kept: _player.currentSong);
    final KaraokeProcess process;
    try {
      process = await KaraokeProcess.start(
        ref.read(karaokeProcessStarterProvider),
        RemoveVoiceJob(
          onnxRuntime: libraries.onnxRuntime,
          model: models.pathOf(model, model.files.single),
          libmpv: libraries.libmpv,
          song: MediaKitPlayer.mpvPath(song.filePath),
          folder: files.folder,
          name: files.name,
        ),
      );
    } on ProcessException catch (error) {
      _fail(song, WorkFailed(.other, '$error'));
      _refresh();
      return;
    }
    final work = _Work(song, process, onTick: _onMoved);
    if (_isDisposed) return work.stop();
    _work = work;
    work.events.listen((event) => _onEvent(work, event));
    _onMoved();
  }

  void _onEvent(_Work work, WorkerEvent event) {
    if (work != _work) return;
    switch (event) {
      case final InstrumentalOpened opened:
        work.progress = RemovalProgress(opened);
      case final SegmentDone done:
        work.progress?.add(done);
      case WorkFinished():
        unawaited(_end(work));
      case final WorkFailed failure:
        _fail(work.song, failure);
        unawaited(_end(work));
      // Nobody asks for lyrics yet.
      case LyricsProgress() || LyricsWritten():
        break;
    }
    _refresh();
  }

  /// The worker is done with [work], one way or the other: on to the next.
  Future<void> _end(_Work work) async {
    _work = null;
    await work.stop();
    if (_failures.containsKey(work.song.filePath)) _cache?.remove(work.song);
    await _schedule();
  }

  void _fail(Song song, WorkFailed failure) {
    DebugLog.instance.error(
      'Karaoké',
      'Voix non retirée : ${song.filePath}',
      error: failure.message,
    );
    _failures[song.filePath] = switch (failure.cause) {
      .song => 'Ce morceau n’a pas pu être lu.',
      .model => 'Le modèle n’a pas pu être ouvert.',
      .memory =>
        'Il n’y a pas assez de mémoire libre (1,5 Go). Fermez d’autres '
            'programmes, puis réessayez.',
      .disk =>
        'L’instrumental n’a pas pu être écrit. Vérifiez la place qui reste '
            'sur le disque.',
      .silence ||
      .language ||
      .other => 'Le calcul s’est arrêté. Les détails sont dans le Journal.',
    };
    if (failure.cause == .model) unawaited(_checkModel(song));
  }

  Future<void> _checkModel(Song song) async {
    final models = ref.read(karaokeModelsProvider.notifier);
    if (await models.verify(KaraokeModel.voice) || _isDisposed) return;
    _failures[song.filePath] =
        'Le modèle téléchargé était abîmé. Réessayez : il sera téléchargé à '
        'nouveau.';
    _refresh();
  }
}
