/// PC : « Sans la voix » — ce que le lecteur entend, et sur quel morceau
/// travaille le processus de calcul.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/instrumental_files.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:path/path.dart' as p;

import 'desktop_shell_harness.dart';

class _Player extends FakePlayer {
  _Player() : super(songs: demoSongs(3)) {
    song = songs.first;
  }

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
class _FakeWorker implements Process {
  _FakeWorker() {
    _input.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(orders.add);
  }

  final orders = <String>[];
  final _input = StreamController<List<int>>();
  final _output = StreamController<List<int>>();
  final _exit = Completer<int>();

  RemoveVoiceJob get job => WorkerJob.decode(orders.first) as RemoveVoiceJob;
  InstrumentalFiles get files => InstrumentalFiles(job.folder, job.name);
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late _Player player;
  late List<_FakeWorker> workers;
  late ProviderContainer container;
  late bool canStart;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('karaoke');
    player = _Player();
    workers = [];
    canStart = true;
    container = ProviderContainer(
      overrides: [
        audioPlayerServiceProvider.overrideWithValue(player),
        karaokeFolderProvider.overrideWith((ref) async => folder),
        karaokeProcessStarterProvider.overrideWithValue(() async {
          if (!canStart) throw const ProcessException('musync', []);
          workers.add(_FakeWorker());
          return workers.last;
        }),
      ],
    );
    container.listen(karaokeProvider, (_, _) {});
  });
  tearDown(() {
    container.dispose();
    folder.deleteSync(recursive: true);
  });

  /// Lets files, processes and streams have their say.
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 60));
  KaraokeState state() => container.read(karaokeProvider);
  KaraokeNotifier karaoke() => container.read(karaokeProvider.notifier);
  String? soundOf(Song song) => JustAudioMediaKit.soundOf!(song.filePath);

  test('l’instrumental prend la place dès que la voix est partie', () async {
    expect(soundOf(player.song!), isNull);
    karaoke().toggle();
    await settle();
    final worker = workers.single;
    expect(worker.job.song, player.song!.filePath);
    expect(p.basename(worker.job.model), 'demucs.onnx');
    expect(worker.orders, hasLength(greaterThan(1)));
    expect(state().isOn, isTrue);
    expect(state().isVoiceGone, isFalse);

    worker.open();
    await settle();
    expect(soundOf(player.song!), isNull);
    expect(state().progress, 0);
    expect(state().wait, isNotNull);
    worker.say(const SegmentDone(0, Duration(seconds: 2)));
    await settle();
    expect(state().isVoiceGone, isTrue);
    expect(state().wait, isNull);
    expect(soundOf(player.song!), worker.files.instrumental.path);

    // The voice comes back at once, and goes again at once.
    karaoke().toggle();
    await settle();
    expect(soundOf(player.song!), isNull);
    expect(worker.isRunning, isTrue);
    karaoke().toggle();
    await settle();
    expect(soundOf(player.song!), worker.files.instrumental.path);
    expect(workers, hasLength(1));
  });

  test('un saut devant le travail rend la voix le temps qu’il suive', () async {
    karaoke().toggle();
    await settle();
    workers.single.open(count: 5);
    await settle();
    expect(state().isVoiceGone, isTrue);
    await player.seekTo(const Duration(minutes: 2));
    await settle();
    expect(state().isVoiceGone, isFalse);
    expect(soundOf(player.song!), isNull);
    final told = ListeningPosition.decode(workers.single.orders.last);
    expect(told.position, const Duration(minutes: 2));
    for (var i = 20; i < 23; i++) {
      workers.single.say(SegmentDone(i, const Duration(seconds: 2)));
    }
    await settle();
    expect(state().isVoiceGone, isTrue);
  });

  test('le morceau suivant est prêt dès sa première note', () async {
    karaoke().toggle();
    await settle();
    workers.single
      ..open()
      ..finish();
    await settle();
    expect(state().isVoiceGone, isTrue);
    expect(state().progress, isNull);
    expect(workers, hasLength(2));
    expect(workers.first.isRunning, isFalse);
    final next = player.songs[1];
    expect(workers.last.job.song, next.filePath);
    // Half done, it is not what a song that starts by itself is heard through.
    workers.last.open(count: 20);
    await settle();
    expect(soundOf(next), isNull);
    workers.last.finish();
    await settle();
    expect(soundOf(next), workers.last.files.instrumental.path);
    expect(workers, hasLength(2), reason: 'un seul d’avance');
    player.change(next, playing: true);
    await settle();
    expect(state().isVoiceGone, isTrue);
    expect(workers.last.job.song, player.songs[2].filePath);
  });

  test('le travail d’avance sert au morceau quand il commence', () async {
    karaoke().toggle();
    await settle();
    workers.single
      ..open()
      ..finish();
    await settle();
    workers.last.open(count: 10);
    await settle();
    player.change(player.songs[1], playing: true);
    await settle();
    expect(workers, hasLength(2));
    expect(workers.last.isRunning, isTrue);
    expect(state().isVoiceGone, isTrue);
    expect(soundOf(player.song!), workers.last.files.instrumental.path);
  });

  test('un autre morceau : le travail en cours est abandonné', () async {
    karaoke().toggle();
    await settle();
    workers.single.open(count: 5);
    await settle();
    final files = workers.single.files;
    player.change(player.songs[2], playing: true);
    await settle();
    expect(workers.first.isRunning, isFalse);
    expect(files.instrumental.existsSync(), isFalse);
    expect(workers.last.job.song, player.songs[2].filePath);
    expect(state().isVoiceGone, isFalse);
    // Off, nothing more is made for the songs to come.
    karaoke().toggle();
    player.change(player.songs[1], playing: true);
    await settle();
    expect(workers, hasLength(2));
    expect(workers.last.isRunning, isFalse);
  });

  test('une panne est dite, et pas retentée sans qu’on le demande', () async {
    karaoke().toggle();
    await settle();
    workers.single
      ..open(count: 5)
      ..say(const WorkFailed(.memory, 'bad allocation'));
    await settle();
    expect(state().failure, contains('mémoire'));
    expect(state().isVoiceGone, isFalse);
    expect(soundOf(player.song!), isNull);
    // On to the next one; this one is left alone.
    expect(workers, hasLength(2));
    expect(workers.last.job.song, player.songs[1].filePath);
    karaoke().toggle();
    expect(state().failure, isNull);
    karaoke().toggle();
    await settle();
    expect(workers.last.job.song, player.song!.filePath);

    canStart = false;
    player.change(player.songs[2], playing: true);
    await settle();
    expect(state().failure, contains('Journal'));
  });

  test('un modèle abîmé est à télécharger à nouveau', () async {
    final models = container.read(karaokeModelsProvider.notifier);
    await container.read(karaokeModelsProvider.future);
    final store = await container.read(modelStoreProvider.future);
    final file = File(
      store.pathOf(KaraokeModel.voice, KaraokeModel.voice.files.single),
    )..createSync(recursive: true);
    file.openSync(mode: FileMode.write)
      ..truncateSync(KaraokeModel.voice.size)
      ..closeSync();
    expect(store.has(KaraokeModel.voice), isTrue);
    karaoke().toggle();
    await settle();
    workers.single.say(const WorkFailed(.model, 'protobuf parsing failed'));
    for (var i = 0; i < 100 && store.has(KaraokeModel.voice); i++) {
      await settle();
    }
    await settle();
    expect(state().failure, contains('abîmé'));
    expect(
      models.state.requireValue[KaraokeModel.voice],
      isA<ModelMissing>(),
    );
  });
}
