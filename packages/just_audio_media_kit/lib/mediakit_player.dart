import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'src/set_property.dart';

/// An [AudioPlayerPlatform] which wraps `package:media_kit`'s [Player]
class MediaKitPlayer extends AudioPlayerPlatform {
  static const kErrorCode = 1;

  /// The computer has no sound output, or it cannot be opened.
  static const kNoOutputCode = 2;

  /// `package:media_kit`'s [Player]
  late final Player _player;

  /// The subscriptions that have to be disposed
  late final List<StreamSubscription> _streamSubscriptions;

  final _readyCompleter = Completer<void>();

  /// Completes when the player is ready
  Future<void> ready() => _readyCompleter.future;

  static final _logger = Logger('MediaKitPlayer');

  final _eventController = StreamController<PlaybackEventMessage>.broadcast();
  final _dataController = StreamController<PlayerDataMessage>.broadcast();

  ProcessingStateMessage _processingState = ProcessingStateMessage.idle;
  Duration _bufferedPosition = Duration.zero;
  Duration _position = Duration.zero;
  Duration? _duration;
  bool _playing = false;
  bool _mediaOpened = false;
  Completer<Duration?>? _loadCompleter;

  /// The index that's currently playing, in the app's own order
  int _currentIndex = 0;

  /// Where to go in the current file once mpv has opened it.
  Duration? _setPosition;

  /// The files, in the app's own order, and the order they are played in:
  /// [_order] holds one index into [_medias] per entry of mpv's playlist. The
  /// two differ under shuffle only.
  List<Media> _medias = const [];
  List<int> _order = const [];
  List<int> _shuffleOrder = const [];
  bool _shuffling = false;

  /// Where mpv is in its playlist.
  int _slot = 0;

  /// False from the moment mpv moves to a file until it has opened it.
  bool _fileLoaded = false;

  /// The slots mpv has moved to without opening anything yet. It names a file
  /// it cannot read only once it is already on the next one.
  List<int> _unopened = const [];

  /// The last slot whose file mpv did open.
  int _openedSlot = 0;

  /// Nothing is left in mpv's hands: the last file could not be opened.
  bool _ranOut = false;

  /// What mpv still says is of no interest: released, or its load failed.
  bool _deaf = false;

  /// The file the sound comes from when it is not the current file's own.
  String? _sound;

  /// How many times higher than recorded the current file is played.
  double _pitch = 1;

  /// How much sound waits in mpv's output (its « audio-buffer »). It counts it
  /// as [_pitch] times longer than it is: without this, the lyrics would be
  /// late on a voice that was raised.
  static const _awaitingOutput = Duration(milliseconds: 200);

  NativePlayer get _native => _player.platform! as NativePlayer;

  Media? get _currentMedia =>
      _currentIndex < _medias.length ? _medias[_currentIndex] : null;

  MediaKitPlayer(super.id) {
    _player = Player(
        configuration: PlayerConfiguration(
      pitch: JustAudioMediaKit.pitch,
      protocolWhitelist: JustAudioMediaKit.protocolWhitelist,
      title: JustAudioMediaKit.title,
      bufferSize: JustAudioMediaKit.bufferSize,
      logLevel: JustAudioMediaKit.mpvLogLevel,
      ready: () => _readyCompleter.complete(_setUp()),
    ));

    _streamSubscriptions = [
      _player.stream.duration.listen((duration) {
        if (_deaf || duration <= Duration.zero) return;
        _updateDuration(duration);
        _fileOpened();
        _updatePlaybackEvent();
      }),
      _player.stream.position.listen((position) {
        if (_deaf) return;
        if (position > Duration.zero) _fileOpened();
        if (_setPosition != null) return;
        final start = _currentMedia?.start;
        _position =
            (start == null ? position : position - start) +
            _awaitingOutput * (_pitch - 1);
        if (_position < Duration.zero) _position = Duration.zero;
        _updatePlaybackEvent();
      }),
      _player.stream.buffering.listen((isBuffering) {
        if (_deaf || !_mediaOpened) return;
        if (!isBuffering) _fileOpened();
        if (_processingState == ProcessingStateMessage.loading ||
            (_processingState == ProcessingStateMessage.completed &&
                !isBuffering)) {
          return;
        }
        _processingState = isBuffering
            ? ProcessingStateMessage.buffering
            : ProcessingStateMessage.ready;
        _updatePlaybackEvent();
      }),
      _player.stream.buffer.listen((buffer) {
        if (_deaf) return;
        _bufferedPosition = buffer;
        _updatePlaybackEvent();
      }),
      _player.stream.completed.listen((completed) {
        if (_deaf || !completed) return;
        if (_slot == _order.length - 1 &&
            _player.state.playlistMode == PlaylistMode.none) {
          _processingState = ProcessingStateMessage.completed;
          _updatePlaybackEvent();
        }
      }),
      _player.stream.error.listen(_onError),
      _player.stream.playlist.listen((playlist) {
        if (!_deaf && _mediaOpened) _onSlot(playlist.index);
      }),
      _player.stream.log.listen((event) {
        // ignore: avoid_print
        print("MPV: [${event.level}] ${event.prefix}: ${event.text}");
      }),
    ];
  }

  Future<void> _setUp() async {
    await setProperty(_player, 'prefetch-playlist',
        JustAudioMediaKit.prefetchPlaylist ? 'yes' : 'no');
    // A .lrc beside a song is lyrics for the app, not a subtitle track: mpv
    // cannot read it and reports an error for every such song.
    await setProperty(_player, 'sub-auto', 'no');
    await setProperty(_player, 'audio-file-auto', 'no');
    _native.onLoadHooks.add(_nameSound);
  }

  /// mpv is about to open a file, and waits for this: from its first note,
  /// its sound comes from the right place.
  Future<void> _nameSound() async {
    final path = _plainPath(_get('path'));
    _playAt(JustAudioMediaKit.pitchOf?.call(path) ?? 1);
    final sound = _sound = JustAudioMediaKit.soundOf?.call(path);
    _command(['change-list', 'audio-files', 'clr', '']);
    if (sound != null) {
      _command(['change-list', 'audio-files', 'append', mpvPath(sound)]);
    }
    await _setCache();
  }

  /// mpv reads a file well in advance: too early for one still being written.
  Future<void> _setCache() => _set('cache', _sound == null ? 'yes' : 'no');

  /// The file being listened to when it is not the song itself, else ''.
  @visibleForTesting
  String get soundFile => _get('current-tracks/audio/external-filename');

  /// How many times higher than recorded mpv plays.
  @visibleForTesting
  double get pitch => _get('af').isEmpty ? 1 : double.parse(_get('speed'));

  /// See [JustAudioMediaKit.soundChanged].
  void soundChanged() {
    final media = _currentMedia;
    if (_deaf || !_fileLoaded || media == null) return;
    final path = _filePath(media.uri);
    _playAt(JustAudioMediaKit.pitchOf?.call(path) ?? 1);
    final sound = JustAudioMediaKit.soundOf?.call(path);
    if (sound == _sound) return;
    _sound = sound;
    unawaited(_setCache());
    if (sound != null) {
      _command(['audio-add', mpvPath(sound), 'select']);
      _command(_seekInPlace);
      return;
    }
    final borrowed = _get('current-tracks/audio/id');
    // The file's own sound comes first.
    _command(['set', 'aid', '1']);
    _command(_seekInPlace);
    // Closed as soon as it is of no use.
    _command(['audio-remove', borrowed]);
  }

  /// Plays the current file [pitch] times higher: that much faster, once a
  /// filter has slowed it down as much. At 1, nothing is done to the sound.
  void _playAt(double pitch) {
    if (pitch == _pitch) return;
    _pitch = pitch;
    final isShifted = pitch != 1;
    unawaited(_set('audio-pitch-correction', isShifted ? 'no' : 'yes'));
    unawaited(_set('af', isShifted ? 'scaletempo:scale=${1 / pitch}' : ''));
    unawaited(_set('speed', '$pitch'));
  }

  /// Without it, mpv takes a sound up again where it left it: seconds of
  /// silence, or a step back.
  static const _seekInPlace = ['seek', '0', 'relative+exact'];

  /// mpv is on another entry of its playlist.
  void _onSlot(int slot) {
    if (slot < 0 || slot >= _order.length || slot == _slot) return;
    _slot = slot;
    _startFile();
    _updatePlaybackEvent();
  }

  void _startFile() {
    _currentIndex = _order.isEmpty ? 0 : _order[_slot];
    _unopened = [..._unopened, _slot];
    _fileLoaded = false;
    _ranOut = false;
    _duration = null;
    _bufferedPosition = Duration.zero;
    _position = _setPosition ?? Duration.zero;
  }

  /// The current file is open: its duration is known and it can be sought.
  void _fileOpened() {
    if (_fileLoaded || !_mediaOpened) return;
    _fileLoaded = true;
    _openedSlot = _slot;
    _unopened = const [];
    if (_duration == null && _player.state.duration > Duration.zero) {
      _updateDuration(_player.state.duration);
    }
    final target = _setPosition;
    _setPosition = null;
    if (target != null && target > Duration.zero) _seekNow(target);
    // It may have changed while mpv was opening the file.
    soundChanged();
    if (_processingState != ProcessingStateMessage.completed) {
      _processingState = ProcessingStateMessage.ready;
    }
    _finishLoad();
  }

  void _finishLoad() {
    final load = _loadCompleter;
    _loadCompleter = null;
    if (load != null) load.complete(_duration);
  }

  void _failLoad(PlatformException error) {
    final load = _loadCompleter;
    _loadCompleter = null;
    if (load != null) load.completeError(error);
  }

  /// mpv reports as errors many things it plays through (a damaged frame, a
  /// file it was only getting ready): only a file it gave up on counts, and
  /// it goes on to the next one by itself.
  void _onError(String error) {
    _logger.warning('mpv: $error');
    if (_deaf) return;
    if (error.startsWith('Could not open/initialize audio device')) {
      _noOutput(error);
      return;
    }
    final path = failedPath(error);
    if (path == null && !isUnreadableFile(error)) return;
    // Named by its path when mpv has one: a file it was only getting ready is
    // not among those it has moved to.
    final slot = path == null
        ? _unopened.firstOrNull ?? _slot
        : _unopened
            .where((slot) => _isPath(_medias[_order[slot]], path))
            .firstOrNull;
    if (slot == null) return;
    _unopened = [
      for (final other in _unopened)
        if (other != slot) other,
    ];
    final failure = PlatformException(
      code: '$kErrorCode',
      message: error,
      details: <String, dynamic>{'index': _order.isEmpty ? 0 : _order[slot]},
    );
    if (_loadCompleter != null) {
      // Asked for this very file: say so, rather than play another.
      _deaf = true;
      _command(['stop']);
      _failLoad(failure);
      return;
    }
    _eventController.addError(failure);
    if (slot == _order.length - 1 &&
        _player.state.playlistMode == PlaylistMode.none) {
      _ranOut = true;
      _processingState = ProcessingStateMessage.completed;
      _updatePlaybackEvent();
    }
  }

  /// Without an output mpv runs through the whole queue in a moment: stopped
  /// here, and opened anew at the next play, when there may be one.
  void _noOutput(String error) {
    // Back to the track that was asked for: mpv has already left it.
    if (_openedSlot < _order.length) _currentIndex = _order[_openedSlot];
    _position = Duration.zero;
    _eventController.addError(PlatformException(
      code: '$kNoOutputCode',
      message: error,
      details: <String, dynamic>{'index': _currentIndex},
    ));
    _processingState = ProcessingStateMessage.idle;
    _updatePlaybackEvent();
    _deaf = true;
    _command(['stop']);
    _finishLoad();
  }

  /// The file named by mpv's « Failed to open … », else null.
  static String? failedPath(String error) =>
      RegExp(r'^Failed to open (.*)\.$', dotAll: true).firstMatch(error)?[1];

  /// Whether [error] says that a file was opened but holds nothing to play.
  static bool isUnreadableFile(String error) =>
      error.startsWith('Failed to recognize file format') ||
      error.startsWith('No video or audio streams selected');

  static bool _isPath(Media media, String path) =>
      path == media.uri || path == _mpvPath(media);

  static String _mpvPath(Media media) => mpvPath(media.uri);

  /// The path mpv is given for [uri]: on Windows, with the prefix without
  /// which it takes no long one.
  static String mpvPath(String uri) {
    final path = _filePath(uri);
    return RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path)
        ? '$_longPath${path.replaceAll('/', r'\')}'
        : path;
  }

  static const _longPath = r'\\?\';

  static String _filePath(String uri) {
    final parsed = Uri.tryParse(uri);
    return parsed != null && parsed.isScheme('file')
        ? parsed.toFilePath()
        : uri;
  }

  /// The way back from [mpvPath].
  static String _plainPath(String path) =>
      path.startsWith(_longPath) ? path.substring(_longPath.length) : path;

  void _updateDuration(Duration duration) {
    final start = _currentMedia?.start;
    final end = _currentMedia?.end;
    if (end != null) duration = end;
    if (start != null) duration -= start;
    _duration = duration;
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream =>
      _eventController.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream =>
      _dataController.stream;

  /// Updates the playback event
  void _updatePlaybackEvent() {
    if (_deaf) return;
    _eventController.add(PlaybackEventMessage(
      processingState: _processingState,
      updateTime: DateTime.now(),
      updatePosition: _position,
      bufferedPosition: _bufferedPosition,
      duration: _duration,
      icyMetadata: null,
      currentIndex: _currentIndex,
      androidAudioSessionId: null,
    ));
  }

  List<int> get _wantedOrder =>
      _shuffling && _shuffleOrder.length == _medias.length
          ? List.of(_shuffleOrder)
          : List.generate(_medias.length, (i) => i);

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _logger.finest('load(${request.toMap()})');
    _failLoad(PlatformException(code: 'abort', message: 'Loading interrupted'));
    final source = request.audioSourceMessage;
    if (source is ConcatenatingAudioSourceMessage) {
      _medias = source.children.map(_convertAudioSourceIntoMediaKit).toList();
      _shuffleOrder = source.shuffleOrder;
    } else {
      _medias = [_convertAudioSourceIntoMediaKit(source)];
      _shuffleOrder = const [0];
    }
    _order = _wantedOrder;
    final index = request.initialIndex ?? (_order.isEmpty ? 0 : _order.first);
    _openedSlot = _slot = _order.contains(index) ? _order.indexOf(index) : 0;
    _setPosition = request.initialPosition;
    _mediaOpened = false;
    _deaf = false;
    _unopened = const [];
    _processingState = ProcessingStateMessage.loading;
    _startFile();
    _updatePlaybackEvent();
    if (_medias.isEmpty) {
      await _player.stop();
      _processingState = ProcessingStateMessage.completed;
      _updatePlaybackEvent();
      return LoadResponse(duration: null);
    }

    final completer = _loadCompleter = Completer<Duration?>();
    // Failing before anyone waits for it is no uncaught error.
    completer.future.ignore();
    // Opened first, unpaused after: see [_resume].
    await _player.open(
        Playlist([for (final i in _order) _medias[i]], index: _slot),
        play: false);
    // Stopped, or asked for something else, meanwhile.
    if (_deaf || _loadCompleter != completer) {
      return LoadResponse(duration: await completer.future);
    }
    _mediaOpened = true;
    if (_player.state.duration > Duration.zero) _fileOpened();
    if (_playing) await _resume();
    _updatePlaybackEvent();
    return LoadResponse(duration: await completer.future);
  }

  /// Unpauses mpv.
  ///
  /// [Player.play] alone does not always: it hands mpv one byte where mpv
  /// reads four, and « not paused » arrives as « paused » whenever the other
  /// three are not zero. The same order as text has no such trap.
  Future<void> _resume() async {
    await _player.play();
    if (_playing && !_deaf) await _set('pause', 'no');
  }

  Future<void> _set(String property, String value) =>
      _native.setProperty(property, value, waitForInitialization: false);

  void _seekNow(Duration position) {
    final start = _currentMedia?.start ?? Duration.zero;
    unawaited(_player.seek(position + start).catchError((Object error) {
      // The player was released before the seek got its turn.
      _logger.warning('seek: $error');
    }, test: (error) => error is AssertionError));
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    _playing = true;
    if (_mediaOpened && !_deaf) await _resume();
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    _playing = false;
    if (_mediaOpened && !_deaf) await _player.pause();
    return PauseResponse();
  }

  /// mpv's volume is a cube (50 is an eighth of the power), just_audio's is
  /// the plain gain Android applies: fades and levelling count on the latter.
  static double mpvVolume(double gain) =>
      gain <= 0 ? 0 : 100.0 * math.pow(gain, 1 / 3);

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    await _player.setVolume(mpvVolume(request.volume));
    return SetVolumeResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) {
    return _player.setRate(request.speed).then((_) => SetSpeedResponse());
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) =>
      _player.setPitch(request.pitch).then((_) => SetPitchResponse());

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    await _player.setPlaylistMode(switch (request.loopMode) {
      LoopModeMessage.off => PlaylistMode.none,
      LoopModeMessage.one => PlaylistMode.single,
      LoopModeMessage.all => PlaylistMode.loop,
    });
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
      SetShuffleModeRequest request) async {
    _shuffling = request.shuffleMode != ShuffleModeMessage.none;
    _arrange(_medias, _currentIndex);
    return SetShuffleModeResponse();
  }

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
      SetShuffleOrderRequest request) async {
    final source = request.audioSourceMessage;
    if (source is ConcatenatingAudioSourceMessage) {
      _shuffleOrder = source.shuffleOrder;
      _arrange(_medias, _currentIndex);
    }
    return SetShuffleOrderResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _logger.finest('seek(${request.toMap()})');
    if (_deaf || !_mediaOpened) return SeekResponse();
    final position = request.position ?? Duration.zero;
    final slot = request.index == null ? _slot : _order.indexOf(request.index!);
    if (slot < 0) return SeekResponse();
    if (_processingState == ProcessingStateMessage.completed) {
      _processingState = ProcessingStateMessage.buffering;
    }
    if (slot != _slot || _ranOut) {
      _setPosition = position;
      _slot = slot;
      _unopened = const [];
      _startFile();
      _updatePlaybackEvent();
      await _set('playlist-pos', '$slot');
    } else if (_fileLoaded) {
      _position = position;
      _updatePlaybackEvent();
      await _player.seek(position + (_currentMedia?.start ?? Duration.zero));
      if (_processingState == ProcessingStateMessage.buffering) {
        _processingState = ProcessingStateMessage.ready;
      }
    } else {
      _setPosition = _position = position;
    }
    // mpv pauses itself at the end of the queue.
    if (_playing && !_deaf) await _set('pause', 'no');
    _updatePlaybackEvent();
    return SeekResponse();
  }

  /// Gives mpv [medias] in the wanted order, the file being played — now
  /// [current], or null when it is gone — going on untouched.
  void _arrange(List<Media> medias, int? current) {
    final before = [for (final i in _order) _medias[i]];
    _medias = medias;
    _order = _wantedOrder;
    final after = [for (final i in _order) medias[i]];
    final kept = current != null && !_ranOut && before.isNotEmpty;
    final slot = current != null && current < medias.length
        ? _order.indexOf(current)
        : math.min(_slot, math.max(0, after.length - 1));
    if (!_mediaOpened || _deaf) return;

    final unchanged = kept &&
        slot == _slot &&
        before.length == after.length &&
        Iterable<int>.generate(after.length)
            .every((i) => identical(before[i], after[i]));
    if (!unchanged) {
      _command(['playlist-clear']);
      _append([
        for (final (i, media) in after.indexed)
          if (!kept || i != slot) media,
      ]);
      if (kept) {
        if (slot > 0) _command(['playlist-move', '0', '${slot + 1}']);
      } else if (!_ranOut) {
        _command(['playlist-remove', 'current']);
      }
      _native.current = after;
      _native.state = _native.state
          .copyWith(playlist: Playlist(after, index: math.max(0, slot)));
    }
    _slot = slot;
    _openedSlot = slot;
    if (kept) {
      _currentIndex = current;
      _unopened = _fileLoaded ? const [] : [slot];
    } else if (after.isNotEmpty && !_ranOut) {
      _unopened = const [];
      _startFile();
      unawaited(_set('playlist-pos', '$slot'));
    }
    _updatePlaybackEvent();
  }

  /// Runs [command] to its end before returning, unlike [NativePlayer.command]:
  /// a change of the playlist takes several, each counting on the one before.
  void _command(List<String> command) {
    using((arena) {
      final arguments = arena<Pointer<Utf8>>(command.length + 1);
      for (final (i, argument) in command.indexed) {
        arguments[i] = argument.toNativeUtf8(allocator: arena);
      }
      arguments[command.length] = nullptr;
      final code = _native.mpv.mpv_command(_native.ctx, arguments.cast());
      if (code < 0) _logger.warning('${command.first}: error $code');
    });
  }

  /// The value of [property] right now, '' when it has none.
  String _get(String property) => using((arena) {
        final name = property.toNativeUtf8(allocator: arena);
        final value =
            _native.mpv.mpv_get_property_string(_native.ctx, name.cast());
        if (value == nullptr) return '';
        try {
          return value.cast<Utf8>().toDartString();
        } finally {
          _native.mpv.mpv_free(value.cast());
        }
      });

  /// Adds files at the end of mpv's playlist, in one go however many.
  void _append(List<Media> medias) {
    if (medias.isEmpty) return;
    final folder = Directory.systemTemp.createTempSync('playlist');
    try {
      final list = File('${folder.path}${Platform.pathSeparator}list.txt')
        ..writeAsStringSync([for (final m in medias) _mpvPath(m)].join('\n'));
      _command(['loadlist', list.path, 'append']);
    } finally {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException catch (error) {
        // Left to the system's own cleaning of temporary files.
        _logger.warning('playlist: $error');
      }
    }
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
      ConcatenatingInsertAllRequest request) async {
    final added =
        request.children.map(_convertAudioSourceIntoMediaKit).toList();
    final wasEmpty = _medias.isEmpty;
    _shuffleOrder = request.shuffleOrder;
    _arrange(
      [..._medias]..insertAll(request.index, added),
      wasEmpty
          ? null
          : _currentIndex + (request.index <= _currentIndex ? added.length : 0),
    );
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
      ConcatenatingRemoveRangeRequest request) async {
    final (start, end) = (request.startIndex, request.endIndex);
    _shuffleOrder = request.shuffleOrder;
    _arrange(
      [..._medias]..removeRange(start, end),
      _currentIndex < start
          ? _currentIndex
          : _currentIndex >= end
              ? _currentIndex - (end - start)
              : null,
    );
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
      ConcatenatingMoveRequest request) async {
    final (from, to) = (request.currentIndex, request.newIndex);
    _shuffleOrder = request.shuffleOrder;
    final medias = [..._medias];
    medias.insert(to, medias.removeAt(from));
    final current = _currentIndex;
    _arrange(
      medias,
      current == from
          ? to
          : current - (from < current ? 1 : 0) + _shift(from, to, current),
    );
    return ConcatenatingMoveResponse();
  }

  /// One place further when the moved file lands at or before [current].
  static int _shift(int from, int to, int current) =>
      to <= current - (from < current ? 1 : 0) ? 1 : 0;

  /// Release the resources used by this player.
  Future<void> release() async {
    _logger.info('releasing player resources');
    _mediaOpened = false;
    _deaf = true;
    _failLoad(PlatformException(code: 'abort', message: 'Loading interrupted'));
    await _player.dispose();
    // cancel all stream subscriptions
    for (final StreamSubscription subscription in _streamSubscriptions) {
      unawaited(subscription.cancel());
    }
    _streamSubscriptions.clear();
  }

  /// Converts an [AudioSourceMessage] into a [Media] for playback
  Media _convertAudioSourceIntoMediaKit(AudioSourceMessage audioSource) {
    switch (audioSource) {
      case final UriAudioSourceMessage uriSource:
        return Media(uriSource.uri, httpHeaders: audioSource.headers);

      // removed because it doesn't seem to be actually working.
      // Related media-kit issue: https://github.com/media-kit/media-kit/issues/28
      // case final SilenceAudioSourceMessage silenceSource:
      //   // from https://github.com/bleonard252/just_audio_mpv/blob/main/lib/src/mpv_player.dart#L137
      //   return Media(
      //     'av://lavfi:anullsrc=d=${silenceSource.duration.inMilliseconds}ms',
      //     extras: {'overrideDuration': silenceSource.duration},
      //   );

      case final ClippingAudioSourceMessage clippingSource:
        return Media(clippingSource.child.uri,
            start: clippingSource.start, end: clippingSource.end);

      default:
        throw UnsupportedError(
            '${audioSource.runtimeType} is currently not supported');
    }
  }
}
