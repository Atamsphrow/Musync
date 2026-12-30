/// PC : karaoké activé, toute la suite de la file se prépare, un morceau après
/// l'autre, sans attendre qu'on y arrive.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musync/features/karaoke/data/generated_lyrics_store.dart';
import 'package:musync/features/karaoke/data/instrumental_cache.dart';
import 'package:musync/features/karaoke/data/karaoke_models.dart';
import 'package:musync/features/karaoke/data/karaoke_process.dart';
import 'package:musync/features/karaoke/engine/worker_messages.dart';
import 'package:musync/features/karaoke/providers/karaoke_provider.dart';
import 'package:musync/features/library/data/models/song.dart';
import 'package:musync/features/player/providers/player_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_shell_harness.dart';
import 'helpers/karaoke_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late QueuePlayer player;
  late List<FakeWorker> workers;
  late ProviderContainer container;

  /// The queue, of so many songs that last so long.
  void start(int count, {Duration each = const Duration(minutes: 4)}) {
    player = QueuePlayer([
      for (final song in demoSongs(count))
        song.copyWith(duration: each.inMilliseconds),
    ]);
    workers = [];
    container = ProviderContainer(
      overrides: [
        audioPlayerServiceProvider.overrideWithValue(player),
        karaokeFolderProvider.overrideWith((ref) async => folder),
        instrumentalCacheProvider.overrideWith(
          // Three songs of ten bytes, not a fourth one.
          (ref) async => InstrumentalCache(folder, limit: 30),
        ),
        generatedLyricsStoreProvider.overrideWith(
          (ref) async => GeneratedLyricsStore(folder),
        ),
        karaokeProcessStarterProvider.overrideWithValue(() async {
          workers.add(FakeWorker());
          return workers.last;
        }),
      ],
    );
    addTearDown(container.dispose);
    container.listen(karaokeProvider, (_, _) {});
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('suite');
    installModel(folder, KaraokeModel.voice);
  });
  tearDown(() => folder.deleteSync(recursive: true));

  Future<void> settle() => settleKaraoke(container);
  KaraokeNotifier karaoke() => container.read(karaokeProvider.notifier);
  QueuePreparation? seen() => container.read(karaokeProvider).preparation;

  /// The place in the queue it began with of each song worked on, in order.
  List<int> worked() => [
    for (final worker in workers) _placeOf(worker.voiceJob.song),
  ];

  Future<void> toggle() async {
    karaoke().toggle();
    await settle();
  }

  /// The work under way is done, whichever song it is for.
  Future<void> finish() async {
    workers.last
      ..open()
      ..finish();
    await settle();
  }

  Future<void> play(Song song) async {
    player.change(song, playing: true);
    await settle();
  }

  /// Changes the queue, and leaves time for it to be noticed.
  Future<void> reorder(void Function() change) async {
    change();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await settle();
  }

  test('jusqu’à la fin de la file, sans changer de morceau', () async {
    start(5);
    await play(player.songs[1]);
    await toggle();
    expect(seen(), (ready: 0, failed: 0, total: 4, share: 0, isWhole: true));
    for (final ready in [1, 2, 3]) {
      await finish();
      expect(seen()!.ready, ready);
    }
    expect(worked(), [2, 3, 4, 5]);
    await finish();
    expect(seen(), (ready: 4, failed: 0, total: 4, share: 1, isWhole: true));
    // Those before will not be heard again.
    expect(worked(), [2, 3, 4, 5]);
  });

  test('le travail d’avance va au bout quand le morceau change', () async {
    start(4);
    await toggle();
    await finish();
    await finish();
    workers.last.open(count: 5);
    await play(player.songs[1]);
    expect(worked(), [1, 2, 3]);
    expect(workers.last.isRunning, isTrue);
    expect(container.read(karaokeProvider).isVoiceGone, isTrue);
    expect(seen()!.total, 3);
    await finish();
    expect(worked(), [1, 2, 3, 4]);
  });

  test('seul le dernier morceau : rien à préparer', () async {
    start(3);
    await play(player.songs[2]);
    await toggle();
    expect(worked(), [3]);
    expect(seen(), isNull);
  });

  test('deux heures d’avance, puis la suite à mesure qu’on écoute', () async {
    start(4, each: const Duration(minutes: 50));
    await toggle();
    await finish();
    await finish();
    expect(worked(), [1, 2]);
    expect(seen(), (ready: 2, failed: 0, total: 2, share: 1, isWhole: false));
    await play(player.songs[1]);
    expect(worked(), [1, 2, 3]);
    await finish();
    expect(worked(), [1, 2, 3]);
    await play(player.songs[2]);
    expect(worked(), [1, 2, 3, 4]);
    expect(seen(), (ready: 1, failed: 0, total: 2, share: 0.5, isWhole: true));
  });

  test('ce qui va être joué ne s’efface pas pour faire de la place', () async {
    start(5);
    // Eleven bytes each: there is no room for three of them.
    Future<void> finishBig() async {
      workers.last.open();
      workers.last.files.instrumental.writeAsStringSync('musique');
      workers.last.finish();
      await settle();
    }

    final cache = await container.read(instrumentalCacheProvider.future);
    await play(player.songs[1]);
    await toggle();
    await finishBig();
    await finishBig();
    await finishBig();
    expect(worked(), [2, 3, 4, 5]);
    final [_, second, third, fourth, _] = player.songs;
    expect([second, third, fourth].where(cache.has), hasLength(3));
    // Once heard, they leave their place to the others.
    await play(fourth);
    await reorder(() => player.playLast(player.songs.first));
    await finishBig();
    expect(cache.has(second), isFalse);
    expect(cache.has(fourth), isTrue);
  });

  group('la file change :', () {
    test('ce qui vient tout de suite passe avant la suite', () async {
      start(5);
      await toggle();
      await finish();
      await finish();
      workers.last.open(count: 5);
      final [_, second, third, fourth, fifth] = [...player.songs];
      await reorder(() => player.playAfter(fifth));
      expect(worked(), [1, 2, 3, 5]);
      expect(workers[2].isRunning, isFalse);
      await finish();
      // The others again, in their order; those that are ready stay so.
      expect(worked(), [1, 2, 3, 5, 3]);
      expect(player.songs.skip(1), [fifth, second, third, fourth]);
    });

    test('le reste peut attendre que le travail en cours finisse', () async {
      start(5);
      await toggle();
      await finish();
      await finish();
      workers.last.open(count: 5);
      final third = player.songs[2];
      await reorder(() => player.playLast(third));
      expect(worked(), [1, 2, 3]);
      expect(workers.last.isRunning, isTrue);
      await finish();
      expect(worked(), [1, 2, 3, 4]);
    });

    test('un morceau retiré n’est plus à préparer', () async {
      start(4);
      await toggle();
      await finish();
      await finish();
      final third = player.songs[2];
      await reorder(() {
        player.playLast(third);
        player.songs.removeLast();
      });
      expect(workers[2].isRunning, isFalse);
      expect(worked(), [1, 2, 3, 4]);
      expect(seen()!.total, 3);
    });
  });

  test('arrêtée, il reste le morceau suivant ; K la relance', () async {
    start(5);
    await toggle();
    await finish();
    await finish();
    workers.last.open(count: 5);
    karaoke().stopPreparing();
    await settle();
    expect(workers.last.isRunning, isFalse);
    expect(workers.last.files.instrumental.existsSync(), isFalse);
    expect(seen(), isNull);
    await play(player.songs[1]);
    await finish();
    expect(worked(), [1, 2, 3, 3], reason: 'un seul d’avance');
    await toggle();
    expect(seen(), isNull);
    await toggle();
    expect(worked(), [1, 2, 3, 3, 4]);
    expect(seen()!.ready, 2);
  });

  test('les instrumentaux supprimés ne sont pas refaits aussitôt', () async {
    start(5);
    await toggle();
    await finish();
    await finish();
    await finish();
    workers.last.open(count: 5);
    final cache = await container.read(instrumentalCacheProvider.future);
    await karaoke().clearInstrumentals();
    await settle();
    expect(player.songs.where(cache.has), player.songs.take(2));
    expect(workers.last.isRunning, isFalse);
    expect(worked(), [1, 2, 3, 4]);
    expect(seen(), isNull);
  });

  test('des paroles demandées ailleurs passent avant la suite', () async {
    installModel(folder, KaraokeModel.lightLyrics);
    start(5);
    await toggle();
    // Nothing to write but what is asked for.
    player.songs.forEach(karaoke().cancelLyrics);
    await settle();
    await finish();
    await finish();
    workers.last.open(count: 5);
    karaoke().writeLyrics(player.songs[4]);
    await settle();
    expect(worked(), [1, 2, 3, 5]);
    expect(workers.last.lyrics, isNotNull);
    // Asked for, they are not left for the next song.
    workers.last.open(count: 5);
    await reorder(() => player.playAfter(player.songs[3]));
    expect(workers.last.isRunning, isTrue);
    expect(worked(), [1, 2, 3, 5]);
  });

  test('la carte s’essaie jusqu’au bout, sauf si on attend', () async {
    start(4);
    await toggle();
    workers.last
      ..open()
      ..finishVoice()
      ..say(const TryingCard('GeForce GTX 960M'));
    await settle();
    await reorder(() => player.playLast(player.songs[1]));
    expect(workers.single.isRunning, isTrue);
    await play(player.songs[1]);
    expect(workers.first.isRunning, isFalse);
    expect(worked(), [1, 3]);
  });
}

/// The files of the songs are numbered from 0.
int _placeOf(String path) =>
    int.parse(RegExp(r'(\d+)\.mp3').firstMatch(path)!.group(1)!) + 1;
