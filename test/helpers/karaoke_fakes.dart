/// PC : un faux lecteur et un faux processus de calcul, pour les tests du
/// karaoké.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/model_store.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:path/path.dart' as p;

import '../desktop_shell_harness.dart';

/// Plays the first of [songs], from its beginning.
class QueuePlayer extends FakePlayer {
  QueuePlayer(List<Song> songs) : super(songs: songs, song: songs.first);

  Duration at = Duration.zero;
  final _jumps = StreamController<PositionDiscontinuity>.broadcast();

  @override
  Duration get position => at;
  @override
  Stream<PositionDiscontinuity> get positionDiscontinuityStream =>
      _jumps.stream;
  @override
  Song? get nextSong => songsToCome.firstOrNull;
  @override
  List<Song> get songsToCome => [...songs.skip(currentIndex + 1)];
  final _toCome = StreamController<List<Song>>.broadcast();
  @override
  Stream<List<Song>> get songsToComeStream => _toCome.stream;

  /// « Lire ensuite » : [song] now comes after the one being played.
  void playAfter(Song song) => _reorder(() {
    songs
      ..remove(song)
      ..insert(currentIndex + 1, song);
  });

  /// [song] is now the last one.
  void playLast(Song song) => _reorder(() {
    songs
      ..remove(song)
      ..add(song);
  });

  void _reorder(void Function() change) {
    change();
    _toCome.add(songsToCome);
  }

  @override
  Future<void> seekTo(Duration position) async {
    at = position;
    _jumps.add(
      PositionDiscontinuity(
        PositionDiscontinuityReason.seek,
        PlaybackEvent(),
        PlaybackEvent(),
      ),
    );
  }
}

/// The worker's process, saying what the test wants it to.
class FakeWorker implements Process {
  FakeWorker() {
    _input.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(orders.add);
  }

  final orders = <String>[];
  final _input = StreamController<List<int>>();
  final _output = StreamController<List<int>>();
  final _exit = Completer<int>();

  WorkerJob get _job => WorkerJob.decode(orders.first);
  RemoveVoiceJob get voiceJob => _job as RemoveVoiceJob;
  WriteLyricsJob get lyricsJob => _job as WriteLyricsJob;

  /// The lyrics it is to write, as it was last told.
  LyricsBrief? get lyrics => orders
      .skip(1)
      .map(WorkerOrder.decode)
      .whereType<LyricsOrder>()
      .fold(switch (_job) {
        RemoveVoiceJob(:final lyrics) => lyrics,
        WriteLyricsJob(:final lyrics) => lyrics,
      }, (_, order) => order.brief);
  InstrumentalFiles get files =>
      InstrumentalFiles(voiceJob.folder, voiceJob.name);
  bool get isRunning => !_exit.isCompleted;

  void say(WorkerEvent event) =>
      _output.add(utf8.encode('${event.encode()}\n'));

  /// Four minutes, of which [count] segments are done.
  void open({int count = 0}) {
    files.instrumental.writeAsStringSync('son');
    say(const InstrumentalOpened(length: 240 * 44100, segment: 343980));
    for (var i = 0; i < count; i++) {
      say(SegmentDone(i, const Duration(seconds: 2)));
    }
  }

  /// The voice is apart: what comes next is about the lyrics, if they are to
  /// be written.
  void finishVoice() => files.voice.writeAsStringSync('voix');

  void finish() {
    finishVoice();
    say(const WorkFinished());
  }

  @override
  late final IOSink stdin = IOSink(_input.sink);
  @override
  Stream<List<int>> get stdout => _output.stream;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode => _exit.future;
  @override
  int get pid => 1;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (_exit.isCompleted) return false;
    _exit.complete(-1);
    unawaited(_output.close());
    return true;
  }
}

/// Downloads what the test wants it to, when it wants it to.
class FakeModelStore extends ModelStore {
  FakeModelStore(this.karaoke)
    : super(
        Directory(p.join(karaoke.path, 'modeles')),
        MockClient((_) => throw UnimplementedError()),
      );

  final Directory karaoke;

  /// What was asked for, in order.
  final List<KaraokeModel> asked = [];
  late void Function(int received) receive;
  late void Function() cut;
  late Completer<void> _end;

  @override
  Future<void> download(
    KaraokeModel model, {
    required void Function(int received) onProgress,
    required void Function() onCut,
    required Future<void> cancelled,
  }) async {
    asked.add(model);
    receive = onProgress;
    cut = onCut;
    final end = _end = Completer<void>();
    await Future.any([end.future, cancelled]);
    if (!end.isCompleted) throw http.RequestAbortedException();
    installModel(karaoke, model);
  }

  void finish() => _end.complete();
  void fail(Exception error) => _end.completeError(error);
}

/// Lets files, processes and streams have their say, however slow the
/// computer is.
Future<void> settleKaraoke(ProviderContainer container) async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await container.read(karaokeProvider.notifier).settled;
  }
}

/// Files of the right size, with nothing in them, in the karaoke's [folder].
void installModel(Directory folder, KaraokeModel model) {
  for (final file in model.files) {
    final empty = File(p.join(folder.path, 'modeles', model.name, file.name))
      ..createSync(recursive: true);
    empty.openSync(mode: FileMode.write)
      ..truncateSync(file.size)
      ..closeSync();
  }
}
