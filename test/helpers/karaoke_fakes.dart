/// PC : un faux lecteur et un faux processus de calcul, pour les tests du
/// karaoké.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:just_audio/just_audio.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/model_store.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/library/data/models/song.dart';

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
  Song? get nextSong =>
      currentIndex + 1 < songs.length ? songs[currentIndex + 1] : null;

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

  void finish() {
    files.voice.writeAsStringSync('voix');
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

/// Files of the right size, with nothing in them.
void installModel(ModelStore store, KaraokeModel model) {
  for (final file in model.files) {
    final empty = File(store.pathOf(model, file))..createSync(recursive: true);
    empty.openSync(mode: FileMode.write)
      ..truncateSync(file.size)
      ..closeSync();
  }
}
