/// PC : le mode « Karaoké » — ce que le lecteur entend, et sur quel morceau
/// travaille le processus de calcul.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_shell_harness.dart';
import 'helpers/karaoke_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late QueuePlayer player;
  late List<FakeWorker> workers;
  late ProviderContainer container;
  late bool canStart;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('karaoke');
    installModel(folder, KaraokeModel.voice);
    player = QueuePlayer(demoSongs(3));
    workers = [];
    canStart = true;
    container = ProviderContainer(
      overrides: [
        audioPlayerServiceProvider.overrideWithValue(player),
        karaokeFolderProvider.overrideWith((ref) async => folder),
        generatedLyricsStoreProvider.overrideWith(
          (ref) async => GeneratedLyricsStore(folder),
        ),
        karaokeProcessStarterProvider.overrideWithValue(() async {
          if (!canStart) throw const ProcessException('musync', []);
          workers.add(FakeWorker());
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

  Future<void> settle() => settleKaraoke(container);
  KaraokeState state() => container.read(karaokeProvider);
  KaraokeNotifier karaoke() => container.read(karaokeProvider.notifier);
  String? soundOf(Song song) => JustAudioMediaKit.soundOf!(song.filePath);

  test('l’instrumental prend la place dès que la voix est partie', () async {
    expect(soundOf(player.song!), isNull);
    karaoke().toggle();
    await settle();
    final worker = workers.single;
    expect(worker.voiceJob.song, player.song!.filePath);
    expect(p.basename(worker.voiceJob.model), 'demucs.onnx');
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

  test('la file change : c’est le nouveau suivant qui se prépare', () async {
    karaoke().toggle();
    await settle();
    final [_, second, third] = [...player.songs];
    Future<void> playAfter(Song song) async {
      player.playAfter(song);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await settle();
    }

    // While the song being played is worked on, it goes on.
    await playAfter(third);
    expect(workers, hasLength(1));
    expect(workers.single.isRunning, isTrue);
    workers.single
      ..open()
      ..finish();
    await settle();
    expect(workers.last.voiceJob.song, third.filePath);

    // While the wrong one is.
    await playAfter(second);
    expect(workers, hasLength(3));
    expect(workers[1].isRunning, isFalse);
    expect(workers.last.voiceJob.song, second.filePath);

    // The player goes through another one: nothing is lost for so little.
    player.playAfter(third);
    await playAfter(second);
    expect(workers, hasLength(3));
    expect(workers.last.isRunning, isTrue);
    workers.last
      ..open()
      ..finish();
    await settle();
    expect(workers, hasLength(3));

    // And while nothing is left to do.
    await playAfter(third);
    expect(workers, hasLength(4));
    expect(workers.last.voiceJob.song, third.filePath);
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
    final told = WorkerOrder.decode(workers.single.orders.last);
    expect((told as ListeningPosition).position, const Duration(minutes: 2));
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
    expect(workers.last.voiceJob.song, next.filePath);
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
    expect(workers.last.voiceJob.song, player.songs[2].filePath);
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
    expect(workers.last.voiceJob.song, player.songs[2].filePath);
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
    expect(workers.last.voiceJob.song, player.songs[1].filePath);
    karaoke().toggle();
    expect(state().failure, isNull);
    karaoke().toggle();
    await settle();
    expect(workers.last.voiceJob.song, player.song!.filePath);

    canStart = false;
    player.change(player.songs[2], playing: true);
    await settle();
    expect(state().failure, contains('Journal'));
  });

  test('un modèle abîmé est à télécharger à nouveau', () async {
    final models = container.read(karaokeModelsProvider.notifier);
    await container.read(karaokeModelsProvider.future);
    final store = await container.read(modelStoreProvider.future);
    expect(store.has(KaraokeModel.voice), isTrue);
    karaoke().toggle();
    await settle();
    final isOver = Completer<void>();
    container.listen(karaokeProvider, (_, state) {
      final isSaid = state.failure?.contains('abîmé') ?? false;
      if (isSaid && !state.isOn && !isOver.isCompleted) isOver.complete();
    });
    workers.single.say(const WorkFailed(.model, 'protobuf parsing failed'));
    await isOver.future;
    expect(store.has(KaraokeModel.voice), isFalse);
    expect(models.state.requireValue[KaraokeModel.voice], isA<ModelMissing>());
  }, timeout: const Timeout(Duration(minutes: 2)));
}
