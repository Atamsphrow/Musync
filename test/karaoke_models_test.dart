/// PC : les modèles du karaoké se téléchargent l'un après l'autre, et ce qui
/// les attend commence dès qu'ils sont là.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/data/model_store.dart';
import 'package:musync/features/karaoke/providers/karaoke_models_provider.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_shell_harness.dart';
import 'helpers/karaoke_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late QueuePlayer player;
  late FakeModelStore store;
  late List<FakeWorker> workers;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('karaoke');
    player = QueuePlayer(demoSongs(3));
    store = FakeModelStore(folder);
    workers = [];
    container = ProviderContainer(
      overrides: [
        audioPlayerServiceProvider.overrideWithValue(player),
        karaokeFolderProvider.overrideWith((ref) async => folder),
        modelStoreProvider.overrideWith((ref) async => store),
        generatedLyricsStoreProvider.overrideWith(
          (ref) async => GeneratedLyricsStore(folder),
        ),
        karaokeProcessStarterProvider.overrideWithValue(() async {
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
  KaraokeModelsNotifier models() =>
      container.read(karaokeModelsProvider.notifier);
  ModelStatus? statusOf(KaraokeModel model) =>
      container.read(karaokeModelsProvider).valueOrNull?[model];

  Future<void> download(List<KaraokeModel> wanted) async {
    for (final model in wanted) {
      models().download(model).ignore();
    }
    await settle();
  }

  test('l’un après l’autre, et chacun dit où il en est', () async {
    await download([.voice, .lightLyrics, .voice]);
    expect(store.asked, [KaraokeModel.voice]);
    expect(statusOf(.lightLyrics), isA<ModelDownloading>());
    store.receive(5000000);
    expect((statusOf(.voice)! as ModelDownloading).received, 5000000);
    store.finish();
    await settle();
    expect(statusOf(.voice), isA<ModelReady>());
    expect(store.asked, [KaraokeModel.voice, KaraokeModel.lightLyrics]);
    store.fail(const FileSystemException('no space left'));
    await settle();
    final failed = statusOf(.lightLyrics)! as ModelFailed;
    expect(failed.message, contains('place'));

    await download([.lightLyrics]);
    store.finish();
    await settle();
    expect(statusOf(.lightLyrics), isA<ModelReady>());
  });

  test('connexion coupée : rien n’est abandonné, et il le dit', () async {
    await download([.voice, .lightLyrics]);
    karaoke()
      ..toggle()
      ..writeLyrics(player.currentSong!);
    store.receive(5000000);
    store.cut();
    await settle();
    final cut = statusOf(.voice)! as ModelDownloading;
    expect((cut.received, cut.isCut), (5000000, true));
    expect(state().isOn, isTrue);
    expect(state().lyrics, isA<AwaitingModel>());

    // Asked again, from where it was; then more comes in.
    store.receive(5000000);
    expect((statusOf(.voice)! as ModelDownloading).isCut, isTrue);
    store.receive(6000000);
    final back = statusOf(.voice)! as ModelDownloading;
    expect((back.received, back.isCut), (6000000, false));
    store.cut();
    models().cancel(.voice);
    store.cut();
    expect(statusOf(.voice), isA<ModelMissing>());
  });

  test('annulé, même avant son tour, il peut être repris', () async {
    await download([.voice, .lightLyrics]);
    models().cancel(.lightLyrics);
    expect(statusOf(.lightLyrics), isA<ModelMissing>());
    models().cancel(.voice);
    // Asked for again before the first one has let go.
    await download([.voice]);
    expect(statusOf(.voice), isA<ModelDownloading>());
    expect(store.asked, [KaraokeModel.voice, KaraokeModel.voice]);
    store.finish();
    await settle();
    expect(statusOf(.voice), isA<ModelReady>());
    expect(store.asked, hasLength(2));
  });

  test('la voix part dès que son modèle est là', () async {
    await download([.voice]);
    karaoke().toggle();
    await settle();
    expect(state().isOn, isTrue);
    expect(workers, isEmpty);
    store.finish();
    await settle();
    expect(workers.single.voiceJob.song, player.song!.filePath);
  });

  test('si le modèle ne vient pas, la voix reste', () async {
    await download([.voice]);
    karaoke().toggle();
    models().cancel(.voice);
    await settle();
    expect(state().isOn, isFalse);
    await download([.voice]);
    karaoke().toggle();
    store.fail(const ModelDownloadException('code 503'));
    await settle();
    expect(state().isOn, isFalse);
    expect((statusOf(.voice)! as ModelFailed).message, contains('serveur'));

    // Deleted while in use: the same.
    await download([.voice]);
    karaoke().toggle();
    await settle();
    store.finish();
    await settle();
    expect(workers.single.isRunning, isTrue);
    await models().delete(.voice);
    await settle();
    expect(state().isOn, isFalse);
    expect(workers.single.isRunning, isFalse);
  });

  test('les paroles demandées attendent les leurs', () async {
    await download([.voice, .lightLyrics]);
    karaoke().writeLyrics(player.currentSong!);
    await settle();
    expect(state().lyrics, isA<AwaitingModel>());
    store.finish();
    await settle();
    // Nothing to be heard without the voice: it can wait.
    expect(state().lyrics, isA<AwaitingModel>());
    expect(workers, isEmpty);
    store.finish();
    await settle();
    expect(state().lyrics, isA<SeparatingVoice>());
    expect(workers, hasLength(1));

    models().cancel(.lightLyrics);
    await models().delete(.lightLyrics);
    await settle();
    expect(state().lyrics, isNull);
    expect(workers.single.isRunning, isFalse);
  });
}
